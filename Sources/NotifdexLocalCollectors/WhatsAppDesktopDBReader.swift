#if os(macOS)
import Foundation
import CSQLite
import NotifdexArchive

/// Passive, strictly read-only macOS local database collector for WhatsApp Desktop (`ChatStorage.sqlite`).
///
/// Guarantees:
/// - Opens `ChatStorage.sqlite` exclusively via `ReadOnlySQLiteSnapshot` (`SQLITE_OPEN_READONLY`, WAL-safe).
/// - Detects schema drift across WhatsApp Desktop updates cleanly with non-PII `LocalCollectorError(.schemaDrift)`.
/// - Tracks incremental progress via `ArchiveStore` cursor (`scope = "z_pk"`).
/// - Supports both 1:1 chats and group chats (`ZWAGROUPMEMBER`, degrading cleanly if optional table is absent).
/// - Upgrades matching Phase 2 `.outboundHandoffUnconfirmed` rows to confirmed `.outbound` without duplicates.
public struct WhatsAppDesktopDBReader: LocalDBCollector, Sendable {
    public static let defaultProviderID = "whatsapp_local"
    public static let defaultDisplayName = "WhatsApp Desktop"
    public static let handleProviderPrefix = "whatsapp"
    public static let appID = "WhatsApp"
    public static let cursorScope = "z_pk"
    public static let defaultAccountID = "local::whatsapp"
    public static let defaultAccountHandle = "local:whatsapp"
    public static let coreDataEpochOffset: TimeInterval = 978_307_200.0

    public static var defaultDatabaseURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Group Containers/group.net.whatsapp.WhatsApp.shared/ChatStorage.sqlite")
    }

    public let providerID: String
    public let displayName: String
    public let databaseURL: URL
    public let accountID: String
    public let accountHandle: String
    public let initialBackfillDays: Int
    public let maxInitialMessages: Int
    public let openStrategy: ReadOnlySQLiteSnapshot.OpenStrategy
    public let busyTimeoutMs: Int32

    public init(
        databaseURL: URL = WhatsAppDesktopDBReader.defaultDatabaseURL,
        accountID: String = WhatsAppDesktopDBReader.defaultAccountID,
        accountHandle: String = WhatsAppDesktopDBReader.defaultAccountHandle,
        initialBackfillDays: Int = 30,
        maxInitialMessages: Int = 500,
        openStrategy: ReadOnlySQLiteSnapshot.OpenStrategy = .directWithSnapshotFallback,
        busyTimeoutMs: Int32 = 3000
    ) {
        self.providerID = Self.defaultProviderID
        self.displayName = Self.defaultDisplayName
        self.databaseURL = databaseURL
        self.accountID = accountID
        self.accountHandle = accountHandle
        self.initialBackfillDays = initialBackfillDays
        self.maxInitialMessages = max(1, maxInitialMessages)
        self.openStrategy = openStrategy
        self.busyTimeoutMs = max(0, busyTimeoutMs)
    }

    public func accessStatus() -> LocalDBAccessStatus {
        LocalDBAccessProbe.probe(databaseURL: databaseURL)
    }

    /// Converts a WhatsApp Desktop Core Data epoch timestamp (`ZMESSAGEDATE`) to a standard `Date`.
    public static func coreDataTimestampToDate(_ rawValue: Double) -> Date {
        Date(timeIntervalSince1970: rawValue + coreDataEpochOffset)
    }

    /// Strips WhatsApp JID domain suffixes (`@s.whatsapp.net`, `@g.us`, `@lid`, `@c.us`) and
    /// optional multi-device `:deviceID` suffixes, then normalizes via `ArchiveHandleNormalizer`.
    public static func normalizeWhatsAppJID(_ rawJID: String) -> String {
        let cleaned = stripJIDDomain(rawJID)
        guard !cleaned.isEmpty else { return "" }
        return ArchiveHandleNormalizer.normalize(provider: handleProviderPrefix, handle: cleaned)
    }

    /// Strips WhatsApp JID domain suffix for clean display fallback or handle normalization.
    public static func stripJIDDomain(_ rawJID: String) -> String {
        var value = rawJID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return "" }

        let lowered = value.lowercased()
        let isUserJID = lowered.hasSuffix("@s.whatsapp.net")
            || lowered.hasSuffix("@c.us")
            || lowered.hasSuffix("@lid")

        for suffix in ["@s.whatsapp.net", "@g.us", "@c.us", "@lid"] {
            if value.lowercased().hasSuffix(suffix) {
                value = String(value.dropLast(suffix.count))
                break
            }
        }

        // WhatsApp multi-device user JIDs may include a `:device` suffix (e.g. `15551234567:12`).
        if isUserJID, let colonIndex = value.firstIndex(of: ":") {
            value = String(value[..<colonIndex])
        }

        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func collectIncremental(into store: ArchiveStore, limit: Int = 500) throws -> LocalDBCollectionSummary {
        let clampedLimit = max(1, limit)
        let now = Date()

        let existingAccount = try store.account(id: accountID)
        if existingAccount == nil {
            try store.upsertAccount(
                ConnectorAccount(
                    accountID: accountID,
                    providerID: providerID,
                    accountHandle: accountHandle,
                    enabledCapabilities: [.historyRead]
                )
            )
        }

        let existingCursor = try store.cursor(accountID: accountID, scope: Self.cursorScope)
        let lastZPK = existingCursor.flatMap { Int64($0.cursorToken) }

        let extracted = try ReadOnlySQLiteSnapshot.withSnapshot(
            at: databaseURL,
            strategy: openStrategy,
            busyTimeoutMs: busyTimeoutMs
        ) { snapshot -> ExtractedBatch in
            let schema = try verifySchema(snapshot: snapshot)
            let rows = try fetchMessageRows(
                snapshot: snapshot,
                schema: schema,
                lastZPK: lastZPK,
                limit: clampedLimit,
                now: now
            )
            let sessionIDs = Array(Set(rows.map(\.chatSessionPK))).sorted()
            let groupMembersBySession = try fetchGroupMembers(
                snapshot: snapshot,
                schema: schema,
                sessionIDs: sessionIDs
            )
            return ExtractedBatch(rows: rows, groupMembersBySession: groupMembersBySession)
        }

        guard !extracted.rows.isEmpty else {
            try store.updateAccountSyncState(accountID: accountID, lastSyncAt: now, lastErrorCode: nil)
            return LocalDBCollectionSummary(
                providerID: providerID,
                conversationsSynced: 0,
                messagesIngested: 0,
                handoffsUpgraded: 0,
                cursorValue: existingCursor?.cursorToken,
                collectedAt: now
            )
        }

        var maxProcessedZPK = lastZPK ?? 0
        var conversationsByID: [String: ArchiveConversation] = [:]
        var participantsByConv: [String: [String: ArchiveParticipant]] = [:]
        var candidateMessages: [PreparedMessage] = []
        var seenMessageKeys: Set<String> = []

        for row in extracted.rows {
            if row.zPK > maxProcessedZPK {
                maxProcessedZPK = row.zPK
            }

            guard let rawText = row.text else { continue }
            let trimmedBody = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedBody.isEmpty else { continue }

            let providerThreadID = resolvedThreadID(contactJID: row.contactJID, chatSessionPK: row.chatSessionPK)
            let conversationID = "whatsapp::\(providerThreadID)"

            let providerMessageID = resolvedMessageID(stanzaID: row.stanzaID, zPK: row.zPK)
            let dedupeKey = "\(conversationID)\u{001F}\(providerMessageID)"
            guard seenMessageKeys.insert(dedupeKey).inserted else {
                continue
            }

            let sentAt = Self.coreDataTimestampToDate(row.messageDate)
            let direction: ArchiveMessageDirection = (row.isFromMe == 1) ? .outbound : .inbound

            let sessionGroupMembers = extracted.groupMembersBySession[row.chatSessionPK] ?? []
            let isGroup = isGroupConversation(
                contactJID: row.contactJID,
                sessionType: row.sessionType,
                groupMemberCount: sessionGroupMembers.count
            )

            // Populate participants for this conversation.
            if !sessionGroupMembers.isEmpty {
                for member in sessionGroupMembers {
                    let normalized = Self.normalizeWhatsAppJID(member.memberJID)
                    guard !normalized.isEmpty else { continue }
                    let display = member.displayName.isEmpty ? Self.stripJIDDomain(member.memberJID) : member.displayName
                    upsertParticipantEntry(
                        conversationID: conversationID,
                        normalizedHandle: normalized,
                        displayName: display,
                        into: &participantsByConv
                    )
                }
            }

            if !isGroup, let contactJID = row.contactJID {
                let normalized = Self.normalizeWhatsAppJID(contactJID)
                if !normalized.isEmpty {
                    let display = nonEmpty(row.partnerName) ?? Self.stripJIDDomain(contactJID)
                    upsertParticipantEntry(
                        conversationID: conversationID,
                        normalizedHandle: normalized,
                        displayName: display,
                        into: &participantsByConv
                    )
                }
            }

            let senderHandle: String
            if direction == .outbound {
                senderHandle = "self"
            } else {
                let resolvedRawJID = nonEmpty(row.groupMemberJID)
                    ?? nonEmpty(row.fromJID)
                    ?? (!isGroup ? nonEmpty(row.contactJID) : nil)
                if let resolvedRawJID {
                    let normalized = Self.normalizeWhatsAppJID(resolvedRawJID)
                    senderHandle = normalized.isEmpty ? "\(Self.handleProviderPrefix):unknown" : normalized
                    if !normalized.isEmpty {
                        let display = nonEmpty(row.groupMemberName)
                            ?? nonEmpty(row.pushName)
                            ?? (!isGroup ? nonEmpty(row.partnerName) : nil)
                            ?? Self.stripJIDDomain(resolvedRawJID)
                        upsertParticipantEntry(
                            conversationID: conversationID,
                            normalizedHandle: normalized,
                            displayName: display,
                            into: &participantsByConv
                        )
                    }
                } else {
                    senderHandle = "\(Self.handleProviderPrefix):unknown"
                }
            }

            // If a group chat had no `ZWAGROUPMEMBER` rows and no inbound senders yet, keep the group JID participant.
            if (participantsByConv[conversationID]?.isEmpty ?? true), let contactJID = row.contactJID {
                let normalized = Self.normalizeWhatsAppJID(contactJID)
                if !normalized.isEmpty {
                    let display = nonEmpty(row.partnerName) ?? Self.stripJIDDomain(contactJID)
                    upsertParticipantEntry(
                        conversationID: conversationID,
                        normalizedHandle: normalized,
                        displayName: display,
                        into: &participantsByConv
                    )
                }
            }

            let subject = nonEmpty(row.partnerName)
                ?? nonEmpty(row.contactJID.map(Self.stripJIDDomain))
                ?? providerThreadID

            if let existing = conversationsByID[conversationID] {
                conversationsByID[conversationID] = ArchiveConversation(
                    conversationID: existing.conversationID,
                    accountID: existing.accountID,
                    appID: existing.appID,
                    providerThreadID: existing.providerThreadID,
                    subject: existing.subject.isEmpty ? subject : existing.subject,
                    lastMessageAt: max(existing.lastMessageAt, sentAt),
                    isGroup: existing.isGroup || isGroup
                )
            } else {
                conversationsByID[conversationID] = ArchiveConversation(
                    conversationID: conversationID,
                    accountID: accountID,
                    appID: Self.appID,
                    providerThreadID: providerThreadID,
                    subject: subject,
                    lastMessageAt: sentAt,
                    isGroup: isGroup
                )
            }

            let message = ArchiveMessage(
                messageID: "whatsapp::\(providerMessageID)",
                conversationID: conversationID,
                providerMessageID: providerMessageID,
                sourceTier: .localBridge,
                direction: direction,
                senderHandle: senderHandle,
                bodyPlain: rawText,
                bodyHTMLRef: nil,
                sentAt: sentAt,
                sendState: .synced
            )
            candidateMessages.append(PreparedMessage(message: message, contactJID: row.contactJID))
        }

        let conversations = conversationsByID.values.sorted { $0.conversationID < $1.conversationID }
        let participants = participantsByConv.values
            .flatMap { $0.values }
            .sorted { lhs, rhs in
                if lhs.conversationID != rhs.conversationID {
                    return lhs.conversationID < rhs.conversationID
                }
                return lhs.normalizedHandle < rhs.normalizedHandle
            }

        // Persist confirmed conversations and participants first so handoff upgrades can validate
        // `confirmedConversationID` and migrate `observation_archive_links` safely.
        if !conversations.isEmpty || !participants.isEmpty {
            try store.applySyncBatch(
                accountID: accountID,
                conversations: conversations,
                messages: [],
                participants: participants,
                cursor: nil,
                syncedAt: now
            )
        }

        var messagesToInsert: [ArchiveMessage] = []
        var handoffsUpgraded = 0

        for prepared in candidateMessages {
            let msg = prepared.message
            if msg.direction == .outbound {
                let storedHandles = participantsByConv[msg.conversationID].map { Array($0.keys) } ?? []
                let matchHandles = expandedMatchHandles(
                    normalizedHandles: storedHandles,
                    contactJID: prepared.contactJID
                )
                let upgraded = try store.upgradeHandoffMessageIfMatched(
                    appID: Self.appID,
                    participantHandles: matchHandles,
                    bodyPlain: msg.bodyPlain,
                    confirmedProviderMessageID: msg.providerMessageID,
                    confirmedConversationID: msg.conversationID,
                    sentAt: msg.sentAt
                )
                if upgraded {
                    handoffsUpgraded += 1
                    continue
                }
            }
            messagesToInsert.append(msg)
        }

        let cursorToken = String(maxProcessedZPK)
        let nextCursor = ConnectorCursor(
            accountID: accountID,
            scope: Self.cursorScope,
            cursorToken: cursorToken,
            updatedAt: now
        )

        try store.applySyncBatch(
            accountID: accountID,
            conversations: [],
            messages: messagesToInsert,
            participants: [],
            cursor: nextCursor,
            syncedAt: now
        )

        return LocalDBCollectionSummary(
            providerID: providerID,
            conversationsSynced: conversations.count,
            messagesIngested: messagesToInsert.count,
            handoffsUpgraded: handoffsUpgraded,
            cursorValue: cursorToken,
            collectedAt: now
        )
    }

    // MARK: - Schema Verification & Queries

    private struct SchemaCapabilities {
        let hasStanzaID: Bool
        let hasFromJID: Bool
        let hasPushName: Bool
        let hasMessageGroupMemberFK: Bool
        let hasPartnerName: Bool
        let hasSessionType: Bool
        let hasGroupMemberTable: Bool
        let groupMemberHasPK: Bool
        let groupMemberNameColumn: String?
    }

    private struct RawMessageRow {
        let zPK: Int64
        let chatSessionPK: Int64
        let isFromMe: Int32
        let messageDate: Double
        let text: String?
        let stanzaID: String?
        let fromJID: String?
        let pushName: String?
        let contactJID: String?
        let partnerName: String?
        let sessionType: Int32?
        let groupMemberJID: String?
        let groupMemberName: String?
    }

    private struct GroupMemberRow {
        let memberJID: String
        let displayName: String
    }

    private struct ExtractedBatch {
        let rows: [RawMessageRow]
        let groupMembersBySession: [Int64: [GroupMemberRow]]
    }

    private struct PreparedMessage {
        let message: ArchiveMessage
        let contactJID: String?
    }

    private func verifySchema(snapshot: ReadOnlySQLiteSnapshot) throws -> SchemaCapabilities {
        let requiredTables: [(name: String, requiredColumns: Set<String>)] = [
            ("ZWAMESSAGE", ["Z_PK", "ZCHATSESSION", "ZISFROMME", "ZMESSAGEDATE", "ZTEXT"]),
            ("ZWACHATSESSION", ["Z_PK", "ZCONTACTJID"])
        ]

        for entry in requiredTables {
            guard try snapshot.tableExists(entry.name) else {
                throw LocalCollectorError(
                    code: .schemaDrift,
                    context: "whatsapp_missing_table_\(entry.name.lowercased())"
                )
            }
            guard try snapshot.hasRequiredColumns(entry.requiredColumns, inTable: entry.name, caseInsensitive: true) else {
                throw LocalCollectorError(
                    code: .schemaDrift,
                    context: "whatsapp_missing_columns_\(entry.name.lowercased())"
                )
            }
        }

        let msgCols = Set(try snapshot.tableColumns(table: "ZWAMESSAGE").map { $0.uppercased() })
        let chatCols = Set(try snapshot.tableColumns(table: "ZWACHATSESSION").map { $0.uppercased() })

        var hasGroupMemberTable = false
        var groupMemberHasPK = false
        var groupMemberNameColumn: String?
        if try snapshot.tableExists("ZWAGROUPMEMBER"),
           try snapshot.hasRequiredColumns(["ZCHATSESSION", "ZMEMBERJID"], inTable: "ZWAGROUPMEMBER", caseInsensitive: true) {
            hasGroupMemberTable = true
            let gmCols = Set(try snapshot.tableColumns(table: "ZWAGROUPMEMBER").map { $0.uppercased() })
            groupMemberHasPK = gmCols.contains("Z_PK")
            if gmCols.contains("ZCONTACTNAME") {
                groupMemberNameColumn = "ZCONTACTNAME"
            } else if gmCols.contains("ZFIRSTNAME") {
                groupMemberNameColumn = "ZFIRSTNAME"
            }
        }

        return SchemaCapabilities(
            hasStanzaID: msgCols.contains("ZSTANZAID"),
            hasFromJID: msgCols.contains("ZFROMJID"),
            hasPushName: msgCols.contains("ZPUSHNAME"),
            hasMessageGroupMemberFK: msgCols.contains("ZGROUPMEMBER"),
            hasPartnerName: chatCols.contains("ZPARTNERNAME"),
            hasSessionType: chatCols.contains("ZSESSIONTYPE"),
            hasGroupMemberTable: hasGroupMemberTable,
            groupMemberHasPK: groupMemberHasPK,
            groupMemberNameColumn: groupMemberNameColumn
        )
    }

    private func fetchMessageRows(
        snapshot: ReadOnlySQLiteSnapshot,
        schema: SchemaCapabilities,
        lastZPK: Int64?,
        limit: Int,
        now: Date
    ) throws -> [RawMessageRow] {
        let stanzaExpr = schema.hasStanzaID ? "m.ZSTANZAID" : "NULL"
        let fromJIDExpr = schema.hasFromJID ? "m.ZFROMJID" : "NULL"
        let pushNameExpr = schema.hasPushName ? "m.ZPUSHNAME" : "NULL"
        let partnerNameExpr = schema.hasPartnerName ? "c.ZPARTNERNAME" : "NULL"
        let sessionTypeExpr = schema.hasSessionType ? "c.ZSESSIONTYPE" : "NULL"

        let canJoinGroupMember = schema.hasGroupMemberTable && schema.groupMemberHasPK && schema.hasMessageGroupMemberFK
        let gmJIDExpr = canJoinGroupMember ? "gm.ZMEMBERJID" : "NULL"
        let gmNameExpr: String
        if canJoinGroupMember, let nameCol = schema.groupMemberNameColumn {
            gmNameExpr = "gm.\(nameCol)"
        } else {
            gmNameExpr = "NULL"
        }
        let gmJoinClause = canJoinGroupMember
            ? "LEFT JOIN ZWAGROUPMEMBER gm ON gm.Z_PK = m.ZGROUPMEMBER"
            : ""

        let baseSelect = """
        SELECT
            m.Z_PK,
            m.ZCHATSESSION,
            m.ZISFROMME,
            m.ZMESSAGEDATE,
            m.ZTEXT,
            \(stanzaExpr),
            \(fromJIDExpr),
            \(pushNameExpr),
            c.ZCONTACTJID,
            \(partnerNameExpr),
            \(sessionTypeExpr),
            \(gmJIDExpr),
            \(gmNameExpr)
        FROM ZWAMESSAGE m
        INNER JOIN ZWACHATSESSION c ON c.Z_PK = m.ZCHATSESSION
        \(gmJoinClause)
        """

        if let lastZPK {
            let sql = """
            \(baseSelect)
            WHERE m.Z_PK > ?
            ORDER BY m.Z_PK ASC
            LIMIT ?
            """
            return try snapshot.query(
                sql: sql,
                context: "whatsapp_fetch_incremental",
                bind: { stmt in
                    ReadOnlySQLiteSnapshot.bindInt64(stmt, index: 1, value: lastZPK)
                    ReadOnlySQLiteSnapshot.bindInt32(stmt, index: 2, value: Int32(limit))
                },
                decode: decodeRawMessageRow
            )
        } else {
            let initialLimit = max(1, min(limit, maxInitialMessages))
            let rows: [RawMessageRow]
            if initialBackfillDays > 0 {
                let cutoffUnix = now.timeIntervalSince1970 - (Double(initialBackfillDays) * 86_400.0)
                let cutoffCoreData = cutoffUnix - Self.coreDataEpochOffset
                let sql = """
                \(baseSelect)
                WHERE m.ZMESSAGEDATE >= ?
                ORDER BY m.Z_PK DESC
                LIMIT ?
                """
                rows = try snapshot.query(
                    sql: sql,
                    context: "whatsapp_fetch_initial_backfill",
                    bind: { stmt in
                        ReadOnlySQLiteSnapshot.bindDouble(stmt, index: 1, value: cutoffCoreData)
                        ReadOnlySQLiteSnapshot.bindInt32(stmt, index: 2, value: Int32(initialLimit))
                    },
                    decode: decodeRawMessageRow
                )
            } else {
                let sql = """
                \(baseSelect)
                ORDER BY m.Z_PK DESC
                LIMIT ?
                """
                rows = try snapshot.query(
                    sql: sql,
                    context: "whatsapp_fetch_initial_unbounded",
                    bind: { stmt in
                        ReadOnlySQLiteSnapshot.bindInt32(stmt, index: 1, value: Int32(initialLimit))
                    },
                    decode: decodeRawMessageRow
                )
            }
            return rows.sorted { $0.zPK < $1.zPK }
        }
    }

    private func decodeRawMessageRow(_ stmt: OpaquePointer) -> RawMessageRow {
        let sessionType: Int32? = sqlite3_column_type(stmt, 10) == SQLITE_NULL
            ? nil
            : ReadOnlySQLiteSnapshot.columnInt32(stmt, index: 10)
        return RawMessageRow(
            zPK: ReadOnlySQLiteSnapshot.columnInt64(stmt, index: 0),
            chatSessionPK: ReadOnlySQLiteSnapshot.columnInt64(stmt, index: 1),
            isFromMe: ReadOnlySQLiteSnapshot.columnInt32(stmt, index: 2),
            messageDate: ReadOnlySQLiteSnapshot.columnDouble(stmt, index: 3),
            text: ReadOnlySQLiteSnapshot.columnOptionalText(stmt, index: 4),
            stanzaID: ReadOnlySQLiteSnapshot.columnOptionalText(stmt, index: 5),
            fromJID: ReadOnlySQLiteSnapshot.columnOptionalText(stmt, index: 6),
            pushName: ReadOnlySQLiteSnapshot.columnOptionalText(stmt, index: 7),
            contactJID: ReadOnlySQLiteSnapshot.columnOptionalText(stmt, index: 8),
            partnerName: ReadOnlySQLiteSnapshot.columnOptionalText(stmt, index: 9),
            sessionType: sessionType,
            groupMemberJID: ReadOnlySQLiteSnapshot.columnOptionalText(stmt, index: 11),
            groupMemberName: ReadOnlySQLiteSnapshot.columnOptionalText(stmt, index: 12)
        )
    }

    private func fetchGroupMembers(
        snapshot: ReadOnlySQLiteSnapshot,
        schema: SchemaCapabilities,
        sessionIDs: [Int64]
    ) throws -> [Int64: [GroupMemberRow]] {
        guard schema.hasGroupMemberTable, !sessionIDs.isEmpty else { return [:] }

        let nameExpr = schema.groupMemberNameColumn ?? "NULL"
        var result: [Int64: [GroupMemberRow]] = [:]
        let chunkSize = 200
        var offset = 0

        while offset < sessionIDs.count {
            let end = min(offset + chunkSize, sessionIDs.count)
            let chunk = Array(sessionIDs[offset..<end])
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
            let sql = """
            SELECT ZCHATSESSION, ZMEMBERJID, \(nameExpr)
            FROM ZWAGROUPMEMBER
            WHERE ZCHATSESSION IN (\(placeholders))
            ORDER BY ZCHATSESSION ASC, ZMEMBERJID ASC
            """
            let rows: [(Int64, String, String)] = try snapshot.query(
                sql: sql,
                context: "whatsapp_fetch_group_members",
                bind: { stmt in
                    for (idx, sessionID) in chunk.enumerated() {
                        ReadOnlySQLiteSnapshot.bindInt64(stmt, index: Int32(idx + 1), value: sessionID)
                    }
                },
                decode: { stmt in
                    (
                        ReadOnlySQLiteSnapshot.columnInt64(stmt, index: 0),
                        ReadOnlySQLiteSnapshot.columnText(stmt, index: 1),
                        ReadOnlySQLiteSnapshot.columnOptionalText(stmt, index: 2) ?? ""
                    )
                }
            )
            for (sessionID, jid, name) in rows {
                let trimmedJID = jid.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedJID.isEmpty else { continue }
                result[sessionID, default: []].append(
                    GroupMemberRow(
                        memberJID: trimmedJID,
                        displayName: name.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                )
            }
            offset = end
        }
        return result
    }

    // MARK: - Normalization & Participant Helpers

    private func isGroupConversation(contactJID: String?, sessionType: Int32?, groupMemberCount: Int) -> Bool {
        if let contactJID, contactJID.lowercased().hasSuffix("@g.us") {
            return true
        }
        if sessionType == 1 {
            return true
        }
        return groupMemberCount > 1
    }

    private func resolvedThreadID(contactJID: String?, chatSessionPK: Int64) -> String {
        if let jid = nonEmpty(contactJID) {
            return jid
        }
        return "session-\(chatSessionPK)"
    }

    private func resolvedMessageID(stanzaID: String?, zPK: Int64) -> String {
        if let stanza = nonEmpty(stanzaID) {
            return stanza
        }
        return "z_pk-\(zPK)"
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private func upsertParticipantEntry(
        conversationID: String,
        normalizedHandle: String,
        displayName: String,
        into map: inout [String: [String: ArchiveParticipant]]
    ) {
        if let existing = map[conversationID]?[normalizedHandle] {
            if existing.displayName.isEmpty && !displayName.isEmpty {
                map[conversationID]?[normalizedHandle] = ArchiveParticipant(
                    conversationID: conversationID,
                    normalizedHandle: normalizedHandle,
                    displayName: displayName
                )
            }
        } else {
            map[conversationID, default: [:]][normalizedHandle] = ArchiveParticipant(
                conversationID: conversationID,
                normalizedHandle: normalizedHandle,
                displayName: displayName
            )
        }
    }

    private func expandedMatchHandles(normalizedHandles: [String], contactJID: String?) -> [String] {
        var keys = Set<String>()
        for handle in normalizedHandles {
            addPhoneVariants(handle, into: &keys)
        }
        if let contactJID = nonEmpty(contactJID) {
            let normalized = Self.normalizeWhatsAppJID(contactJID)
            addPhoneVariants(normalized, into: &keys)
        }
        return Array(keys).sorted()
    }

    private func addPhoneVariants(_ normalizedHandle: String, into set: inout Set<String>) {
        guard !normalizedHandle.isEmpty else { return }
        set.insert(normalizedHandle)
        guard let colonIdx = normalizedHandle.firstIndex(of: ":") else { return }
        let prefix = String(normalizedHandle[..<colonIdx])
        let bare = String(normalizedHandle[normalizedHandle.index(after: colonIdx)...])
        if bare.hasPrefix("+") {
            let digits = String(bare.dropFirst())
            if !digits.isEmpty, digits.allSatisfy(\.isNumber) {
                set.insert("\(prefix):\(digits)")
            }
        } else if !bare.isEmpty, bare.allSatisfy(\.isNumber) {
            set.insert("\(prefix):+\(bare)")
        }
    }
}
#endif
