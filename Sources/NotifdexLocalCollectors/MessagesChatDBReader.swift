#if os(macOS)
import Foundation
import CSQLite
import NotifdexArchive

/// Passive, strictly read-only macOS local database collector for Apple Messages (`~/Library/Messages/chat.db`).
///
/// Guarantees:
/// - Opens `chat.db` exclusively via `ReadOnlySQLiteSnapshot` (`SQLITE_OPEN_READONLY`, WAL-safe).
/// - Detects schema drift across macOS releases cleanly with non-PII `LocalCollectorError(.schemaDrift)`.
/// - Decodes `message.attributedBody` via `AttributedBodyDecoder` when `message.text` is NULL or empty.
/// - Tracks incremental progress via `ArchiveStore` cursor (`scope = "rowid"`).
/// - Upgrades matching Phase 2 `.outboundHandoffUnconfirmed` rows to confirmed `.outbound` without duplicates.
public struct MessagesChatDBReader: LocalDBCollector, Sendable {
    public static let defaultProviderID = "imessage"
    public static let defaultDisplayName = "Apple Messages"
    public static let appID = "Messages"
    public static let cursorScope = "rowid"
    public static let defaultAccountID = "local::imessage"
    public static let defaultAccountHandle = "local:imessage"
    public static let cocoaEpochOffset: TimeInterval = 978_307_200.0
    public static let nanosecondThreshold: Int64 = 1_000_000_000_000

    public static var defaultDatabaseURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Messages/chat.db")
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
        databaseURL: URL = MessagesChatDBReader.defaultDatabaseURL,
        accountID: String = MessagesChatDBReader.defaultAccountID,
        accountHandle: String = MessagesChatDBReader.defaultAccountHandle,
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

    /// Converts an Apple Messages Cocoa-epoch timestamp (nanoseconds on modern macOS, or seconds on legacy schemas)
    /// to a standard `Date`.
    public static func cocoaTimestampToDate(_ rawValue: Int64) -> Date {
        let secondsSinceCocoaEpoch: TimeInterval
        if rawValue >= nanosecondThreshold || rawValue <= -nanosecondThreshold {
            secondsSinceCocoaEpoch = Double(rawValue) / 1_000_000_000.0
        } else {
            secondsSinceCocoaEpoch = Double(rawValue)
        }
        return Date(timeIntervalSince1970: secondsSinceCocoaEpoch + cocoaEpochOffset)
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
        let lastRowID = existingCursor.flatMap { Int64($0.cursorToken) }

        let extracted = try ReadOnlySQLiteSnapshot.withSnapshot(
            at: databaseURL,
            strategy: openStrategy,
            busyTimeoutMs: busyTimeoutMs
        ) { snapshot -> ExtractedBatch in
            let schema = try verifySchema(snapshot: snapshot)
            let rows = try fetchMessageRows(
                snapshot: snapshot,
                schema: schema,
                lastRowID: lastRowID,
                limit: clampedLimit,
                now: now
            )
            let chatIDs = Array(Set(rows.map(\.chatRowID))).sorted()
            let participantsByChat = try fetchChatParticipants(snapshot: snapshot, chatIDs: chatIDs)
            return ExtractedBatch(rows: rows, participantsByChat: participantsByChat)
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

        var maxProcessedRowID = lastRowID ?? 0
        var conversationsByID: [String: ArchiveConversation] = [:]
        var participantsByConv: [String: [String: ArchiveParticipant]] = [:]
        var candidateMessages: [PreparedMessage] = []
        var seenMessageKeys: Set<String> = []

        for row in extracted.rows {
            if row.rowID > maxProcessedRowID {
                maxProcessedRowID = row.rowID
            }

            let bodyPlain = resolveBodyText(text: row.text, attributedBody: row.attributedBody)
            guard !bodyPlain.isEmpty else {
                continue
            }

            let providerThreadID = resolvedThreadID(
                chatGUID: row.chatGUID,
                chatIdentifier: row.chatIdentifier,
                chatRowID: row.chatRowID
            )
            let conversationID = "imessage::\(providerThreadID)"

            let providerMessageID = resolvedMessageID(guid: row.messageGUID, rowID: row.rowID)
            let dedupeKey = "\(conversationID)\u{001F}\(providerMessageID)"
            guard seenMessageKeys.insert(dedupeKey).inserted else {
                continue
            }

            let sentAt = Self.cocoaTimestampToDate(row.rawDate)
            let direction: ArchiveMessageDirection = (row.isFromMe == 1) ? .outbound : .inbound

            let chatHandles = extracted.participantsByChat[row.chatRowID] ?? []
            for rawHandle in chatHandles {
                let normalized = ArchiveHandleNormalizer.normalize(provider: providerID, handle: rawHandle)
                guard !normalized.isEmpty else { continue }
                if participantsByConv[conversationID]?[normalized] == nil {
                    participantsByConv[conversationID, default: [:]][normalized] = ArchiveParticipant(
                        conversationID: conversationID,
                        normalizedHandle: normalized,
                        displayName: rawHandle
                    )
                }
            }

            // Ensure 1:1 chat identifier or message sender handle is represented as a participant when join table is sparse.
            if let senderRaw = row.handleID?.trimmingCharacters(in: .whitespacesAndNewlines), !senderRaw.isEmpty {
                let normalized = ArchiveHandleNormalizer.normalize(provider: providerID, handle: senderRaw)
                if !normalized.isEmpty, participantsByConv[conversationID]?[normalized] == nil {
                    participantsByConv[conversationID, default: [:]][normalized] = ArchiveParticipant(
                        conversationID: conversationID,
                        normalizedHandle: normalized,
                        displayName: senderRaw
                    )
                }
            } else if let chatIdent = row.chatIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !chatIdent.isEmpty,
                      (participantsByConv[conversationID]?.isEmpty ?? true) {
                let normalized = ArchiveHandleNormalizer.normalize(provider: providerID, handle: chatIdent)
                if !normalized.isEmpty {
                    participantsByConv[conversationID, default: [:]][normalized] = ArchiveParticipant(
                        conversationID: conversationID,
                        normalizedHandle: normalized,
                        displayName: chatIdent
                    )
                }
            }

            let convParticipantsCount = participantsByConv[conversationID]?.count ?? 0
            let isGroup = (row.chatStyle == 43) || (convParticipantsCount > 1)
            let subject = resolvedSubject(
                displayName: row.chatDisplayName,
                chatIdentifier: row.chatIdentifier,
                fallbackHandle: chatHandles.first ?? row.handleID,
                fallbackThreadID: providerThreadID
            )

            if let existing = conversationsByID[conversationID] {
                let latestDate = max(existing.lastMessageAt, sentAt)
                conversationsByID[conversationID] = ArchiveConversation(
                    conversationID: existing.conversationID,
                    accountID: existing.accountID,
                    appID: existing.appID,
                    providerThreadID: existing.providerThreadID,
                    subject: existing.subject.isEmpty ? subject : existing.subject,
                    lastMessageAt: latestDate,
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

            let senderHandle: String
            if direction == .outbound {
                senderHandle = "self"
            } else if let rawSender = row.handleID?.trimmingCharacters(in: .whitespacesAndNewlines), !rawSender.isEmpty {
                senderHandle = ArchiveHandleNormalizer.normalize(provider: providerID, handle: rawSender)
            } else if let firstChatHandle = chatHandles.first {
                senderHandle = ArchiveHandleNormalizer.normalize(provider: providerID, handle: firstChatHandle)
            } else {
                senderHandle = "\(providerID):unknown"
            }

            let message = ArchiveMessage(
                messageID: "imessage::\(providerMessageID)",
                conversationID: conversationID,
                providerMessageID: providerMessageID,
                sourceTier: .localBridge,
                direction: direction,
                senderHandle: senderHandle,
                bodyPlain: bodyPlain,
                bodyHTMLRef: nil,
                sentAt: sentAt,
                sendState: .synced
            )
            candidateMessages.append(PreparedMessage(message: message, chatIdentifier: row.chatIdentifier))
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
                    chatIdentifier: prepared.chatIdentifier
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

        let cursorToken = String(maxProcessedRowID)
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
        let hasAttributedBody: Bool
        let hasChatIdentifier: Bool
        let hasDisplayName: Bool
        let hasChatStyle: Bool
    }

    private struct RawMessageRow {
        let rowID: Int64
        let messageGUID: String?
        let text: String?
        let attributedBody: Data?
        let rawDate: Int64
        let isFromMe: Int32
        let handleID: String?
        let chatRowID: Int64
        let chatGUID: String?
        let chatIdentifier: String?
        let chatDisplayName: String?
        let chatStyle: Int32?
    }

    private struct ExtractedBatch {
        let rows: [RawMessageRow]
        let participantsByChat: [Int64: [String]]
    }

    private struct PreparedMessage {
        let message: ArchiveMessage
        let chatIdentifier: String?
    }

    private func verifySchema(snapshot: ReadOnlySQLiteSnapshot) throws -> SchemaCapabilities {
        let requiredTables: [(name: String, requiredColumns: Set<String>)] = [
            ("message", ["guid", "text", "date", "is_from_me", "handle_id"]),
            ("chat", ["guid"]),
            ("chat_message_join", ["chat_id", "message_id"]),
            ("handle", ["id"]),
            ("chat_handle_join", ["chat_id", "handle_id"])
        ]

        for entry in requiredTables {
            guard try snapshot.tableExists(entry.name) else {
                throw LocalCollectorError(
                    code: .schemaDrift,
                    context: "messages_missing_table_\(entry.name)"
                )
            }
            guard try snapshot.hasRequiredColumns(entry.requiredColumns, inTable: entry.name, caseInsensitive: true) else {
                throw LocalCollectorError(
                    code: .schemaDrift,
                    context: "messages_missing_columns_\(entry.name)"
                )
            }
        }

        let messageCols = Set(try snapshot.tableColumns(table: "message").map { $0.lowercased() })
        let chatCols = Set(try snapshot.tableColumns(table: "chat").map { $0.lowercased() })

        return SchemaCapabilities(
            hasAttributedBody: messageCols.contains("attributedbody"),
            hasChatIdentifier: chatCols.contains("chat_identifier"),
            hasDisplayName: chatCols.contains("display_name"),
            hasChatStyle: chatCols.contains("style")
        )
    }

    private func fetchMessageRows(
        snapshot: ReadOnlySQLiteSnapshot,
        schema: SchemaCapabilities,
        lastRowID: Int64?,
        limit: Int,
        now: Date
    ) throws -> [RawMessageRow] {
        let attributedBodyExpr = schema.hasAttributedBody ? "m.attributedBody" : "NULL"
        let chatIdentExpr = schema.hasChatIdentifier ? "c.chat_identifier" : "NULL"
        let displayNameExpr = schema.hasDisplayName ? "c.display_name" : "NULL"
        let chatStyleExpr = schema.hasChatStyle ? "c.style" : "NULL"

        let baseSelect = """
        SELECT
            m.ROWID,
            m.guid,
            m.text,
            \(attributedBodyExpr),
            m.date,
            m.is_from_me,
            h.id,
            c.ROWID,
            c.guid,
            \(chatIdentExpr),
            \(displayNameExpr),
            \(chatStyleExpr)
        FROM message m
        INNER JOIN chat_message_join cmj ON cmj.message_id = m.ROWID
        INNER JOIN chat c ON c.ROWID = cmj.chat_id
        LEFT JOIN handle h ON h.ROWID = m.handle_id
        """

        if let lastRowID {
            let sql = """
            \(baseSelect)
            WHERE m.ROWID > ?
            ORDER BY m.ROWID ASC
            LIMIT ?
            """
            return try snapshot.query(
                sql: sql,
                context: "messages_fetch_incremental",
                bind: { stmt in
                    ReadOnlySQLiteSnapshot.bindInt64(stmt, index: 1, value: lastRowID)
                    ReadOnlySQLiteSnapshot.bindInt32(stmt, index: 2, value: Int32(limit))
                },
                decode: decodeRawMessageRow
            )
        } else {
            let initialLimit = max(1, min(limit, maxInitialMessages))
            let rows: [RawMessageRow]
            if initialBackfillDays > 0 {
                let cutoffUnix = now.timeIntervalSince1970 - (Double(initialBackfillDays) * 86_400.0)
                let cutoffCocoaSeconds = cutoffUnix - Self.cocoaEpochOffset
                let sql = """
                \(baseSelect)
                WHERE (
                    CASE
                        WHEN m.date >= 1000000000000 OR m.date <= -1000000000000
                            THEN (CAST(m.date AS REAL) / 1000000000.0)
                        ELSE CAST(m.date AS REAL)
                    END
                ) >= ?
                ORDER BY m.ROWID DESC
                LIMIT ?
                """
                rows = try snapshot.query(
                    sql: sql,
                    context: "messages_fetch_initial_backfill",
                    bind: { stmt in
                        ReadOnlySQLiteSnapshot.bindDouble(stmt, index: 1, value: cutoffCocoaSeconds)
                        ReadOnlySQLiteSnapshot.bindInt32(stmt, index: 2, value: Int32(initialLimit))
                    },
                    decode: decodeRawMessageRow
                )
            } else {
                let sql = """
                \(baseSelect)
                ORDER BY m.ROWID DESC
                LIMIT ?
                """
                rows = try snapshot.query(
                    sql: sql,
                    context: "messages_fetch_initial_unbounded",
                    bind: { stmt in
                        ReadOnlySQLiteSnapshot.bindInt32(stmt, index: 1, value: Int32(initialLimit))
                    },
                    decode: decodeRawMessageRow
                )
            }
            return rows.sorted { $0.rowID < $1.rowID }
        }
    }

    private func decodeRawMessageRow(_ stmt: OpaquePointer) -> RawMessageRow {
        let styleVal: Int32? = sqlite3_column_type(stmt, 11) == SQLITE_NULL
            ? nil
            : ReadOnlySQLiteSnapshot.columnInt32(stmt, index: 11)
        return RawMessageRow(
            rowID: ReadOnlySQLiteSnapshot.columnInt64(stmt, index: 0),
            messageGUID: ReadOnlySQLiteSnapshot.columnOptionalText(stmt, index: 1),
            text: ReadOnlySQLiteSnapshot.columnOptionalText(stmt, index: 2),
            attributedBody: ReadOnlySQLiteSnapshot.columnBlob(stmt, index: 3),
            rawDate: ReadOnlySQLiteSnapshot.columnInt64(stmt, index: 4),
            isFromMe: ReadOnlySQLiteSnapshot.columnInt32(stmt, index: 5),
            handleID: ReadOnlySQLiteSnapshot.columnOptionalText(stmt, index: 6),
            chatRowID: ReadOnlySQLiteSnapshot.columnInt64(stmt, index: 7),
            chatGUID: ReadOnlySQLiteSnapshot.columnOptionalText(stmt, index: 8),
            chatIdentifier: ReadOnlySQLiteSnapshot.columnOptionalText(stmt, index: 9),
            chatDisplayName: ReadOnlySQLiteSnapshot.columnOptionalText(stmt, index: 10),
            chatStyle: styleVal
        )
    }

    private func fetchChatParticipants(
        snapshot: ReadOnlySQLiteSnapshot,
        chatIDs: [Int64]
    ) throws -> [Int64: [String]] {
        guard !chatIDs.isEmpty else { return [:] }

        var result: [Int64: [String]] = [:]
        // Chunk IN-clause binds safely to stay well below SQLite variable limits.
        let chunkSize = 200
        var offset = 0
        while offset < chatIDs.count {
            let end = min(offset + chunkSize, chatIDs.count)
            let chunk = Array(chatIDs[offset..<end])
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
            let sql = """
            SELECT chj.chat_id, h.id
            FROM chat_handle_join chj
            INNER JOIN handle h ON h.ROWID = chj.handle_id
            WHERE chj.chat_id IN (\(placeholders))
            ORDER BY chj.chat_id ASC, h.id ASC
            """
            let pairs: [(Int64, String)] = try snapshot.query(
                sql: sql,
                context: "messages_fetch_chat_participants",
                bind: { stmt in
                    for (idx, chatID) in chunk.enumerated() {
                        ReadOnlySQLiteSnapshot.bindInt64(stmt, index: Int32(idx + 1), value: chatID)
                    }
                },
                decode: { stmt in
                    (
                        ReadOnlySQLiteSnapshot.columnInt64(stmt, index: 0),
                        ReadOnlySQLiteSnapshot.columnText(stmt, index: 1)
                    )
                }
            )
            for (chatID, handle) in pairs {
                let trimmed = handle.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                result[chatID, default: []].append(trimmed)
            }
            offset = end
        }
        return result
    }

    // MARK: - Formatting & Normalization Helpers

    private func resolveBodyText(text: String?, attributedBody: Data?) -> String {
        if let text {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return text
            }
        }
        if let decoded = AttributedBodyDecoder.decode(attributedBody) {
            let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return decoded
            }
        }
        return ""
    }

    private func resolvedThreadID(chatGUID: String?, chatIdentifier: String?, chatRowID: Int64) -> String {
        if let guid = chatGUID?.trimmingCharacters(in: .whitespacesAndNewlines), !guid.isEmpty {
            return guid
        }
        if let ident = chatIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines), !ident.isEmpty {
            return ident
        }
        return "chat-\(chatRowID)"
    }

    private func resolvedMessageID(guid: String?, rowID: Int64) -> String {
        if let guid = guid?.trimmingCharacters(in: .whitespacesAndNewlines), !guid.isEmpty {
            return guid
        }
        return "rowid-\(rowID)"
    }

    private func resolvedSubject(
        displayName: String?,
        chatIdentifier: String?,
        fallbackHandle: String?,
        fallbackThreadID: String
    ) -> String {
        if let name = displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if let ident = chatIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines), !ident.isEmpty {
            return ident
        }
        if let handle = fallbackHandle?.trimmingCharacters(in: .whitespacesAndNewlines), !handle.isEmpty {
            return handle
        }
        return fallbackThreadID
    }

    private func expandedMatchHandles(normalizedHandles: [String], chatIdentifier: String?) -> [String] {
        var keys = Set<String>()
        for handle in normalizedHandles {
            addPhoneVariants(handle, into: &keys)
        }
        if let chatIdent = chatIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines), !chatIdent.isEmpty {
            let normalized = ArchiveHandleNormalizer.normalize(provider: providerID, handle: chatIdent)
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
