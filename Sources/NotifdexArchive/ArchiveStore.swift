import Foundation
import CSQLite

/// High-level local-only Archive Plane repository backed by `archive.sqlite`.
/// Safe for concurrent reads alongside serialized writes. Never syncs to CloudKit and never stores credentials.
public final class ArchiveStore: @unchecked Sendable {
    public let database: ArchiveDatabase

    public var isReadOnly: Bool { database.isReadOnly }

    public init(
        path: String,
        readOnly: Bool = false,
        readPoolSize: Int = 4,
        busyTimeoutMs: Int32 = 5000
    ) throws {
        self.database = try ArchiveDatabase(
            path: path,
            readOnly: readOnly,
            readPoolSize: readPoolSize,
            busyTimeoutMs: busyTimeoutMs
        )
    }

    public convenience init(
        databaseURL: URL,
        readOnly: Bool = false,
        readPoolSize: Int = 4,
        busyTimeoutMs: Int32 = 5000
    ) throws {
        try self.init(
            path: databaseURL.path,
            readOnly: readOnly,
            readPoolSize: readPoolSize,
            busyTimeoutMs: busyTimeoutMs
        )
    }

    public static func inMemory() throws -> ArchiveStore {
        try ArchiveStore(path: ":memory:", readOnly: false, readPoolSize: 1)
    }

    public func schemaVersion() throws -> Int32 {
        try database.schemaVersion()
    }

    public func close() {
        database.close()
    }

    // MARK: - Connector Accounts

    public func upsertAccount(_ account: ConnectorAccount) throws {
        guard !account.accountID.isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "account_id")
        }
        guard !account.providerID.isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "provider_id")
        }
        guard !account.accountHandle.isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "account_handle")
        }
        let capabilitiesJSON = try encodeCapabilities(account.enabledCapabilities)

        try database.write(operation: "upsert_account") { db in
            let sql = """
            INSERT INTO connector_accounts (
                account_id, provider_id, account_handle, enabled_capabilities, last_sync_at, last_error_code
            ) VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(account_id) DO UPDATE SET
                provider_id = excluded.provider_id,
                account_handle = excluded.account_handle,
                enabled_capabilities = excluded.enabled_capabilities,
                last_sync_at = excluded.last_sync_at,
                last_error_code = excluded.last_error_code
            """
            let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "upsert_account")
            defer { sqlite3_finalize(stmt) }
            ArchiveDatabase.bindText(stmt, index: 1, value: account.accountID)
            ArchiveDatabase.bindText(stmt, index: 2, value: account.providerID)
            ArchiveDatabase.bindText(stmt, index: 3, value: account.accountHandle)
            ArchiveDatabase.bindText(stmt, index: 4, value: capabilitiesJSON)
            ArchiveDatabase.bindDouble(stmt, index: 5, value: account.lastSyncAt?.timeIntervalSince1970)
            ArchiveDatabase.bindText(stmt, index: 6, value: account.lastErrorCode?.rawValue)
            try ArchiveDatabase.stepDone(db, statement: stmt, operation: "upsert_account")
        }
    }

    public func listAccounts(providerID: String? = nil) throws -> [ConnectorAccount] {
        try database.read { db in
            let sql: String
            if providerID != nil {
                sql = """
                SELECT account_id, provider_id, account_handle, enabled_capabilities, last_sync_at, last_error_code
                FROM connector_accounts
                WHERE provider_id = ?
                ORDER BY provider_id ASC, account_handle ASC, account_id ASC
                """
            } else {
                sql = """
                SELECT account_id, provider_id, account_handle, enabled_capabilities, last_sync_at, last_error_code
                FROM connector_accounts
                ORDER BY provider_id ASC, account_handle ASC, account_id ASC
                """
            }
            let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "list_accounts")
            defer { sqlite3_finalize(stmt) }
            if let providerID {
                ArchiveDatabase.bindText(stmt, index: 1, value: providerID)
            }
            var accounts: [ConnectorAccount] = []
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    accounts.append(Self.decodeAccountRow(stmt))
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    throw ArchiveDatabaseError.stepFailed(
                        operation: "list_accounts",
                        sqliteCode: sqlite3_errcode(db),
                        extendedCode: sqlite3_extended_errcode(db)
                    )
                }
            }
            return accounts
        }
    }

    public func account(id accountID: String) throws -> ConnectorAccount? {
        try database.read { db in
            let sql = """
            SELECT account_id, provider_id, account_handle, enabled_capabilities, last_sync_at, last_error_code
            FROM connector_accounts
            WHERE account_id = ?
            LIMIT 1
            """
            let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "get_account")
            defer { sqlite3_finalize(stmt) }
            ArchiveDatabase.bindText(stmt, index: 1, value: accountID)
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                return Self.decodeAccountRow(stmt)
            } else if rc == SQLITE_DONE {
                return nil
            } else {
                throw ArchiveDatabaseError.stepFailed(
                    operation: "get_account",
                    sqliteCode: sqlite3_errcode(db),
                    extendedCode: sqlite3_extended_errcode(db)
                )
            }
        }
    }

    public func account(providerID: String, accountHandle: String) throws -> ConnectorAccount? {
        try database.read { db in
            let sql = """
            SELECT account_id, provider_id, account_handle, enabled_capabilities, last_sync_at, last_error_code
            FROM connector_accounts
            WHERE provider_id = ? AND account_handle = ?
            LIMIT 1
            """
            let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "get_account_by_handle")
            defer { sqlite3_finalize(stmt) }
            ArchiveDatabase.bindText(stmt, index: 1, value: providerID)
            ArchiveDatabase.bindText(stmt, index: 2, value: accountHandle)
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                return Self.decodeAccountRow(stmt)
            } else if rc == SQLITE_DONE {
                return nil
            } else {
                throw ArchiveDatabaseError.stepFailed(
                    operation: "get_account_by_handle",
                    sqliteCode: sqlite3_errcode(db),
                    extendedCode: sqlite3_extended_errcode(db)
                )
            }
        }
    }

    public func updateAccountSyncState(
        accountID: String,
        lastSyncAt: Date?,
        lastErrorCode: ConnectorErrorCode?
    ) throws {
        try database.write(operation: "update_account_sync_state") { db in
            try Self.updateAccountSyncStateInTx(
                db: db,
                accountID: accountID,
                lastSyncAt: lastSyncAt,
                lastErrorCode: lastErrorCode
            )
        }
    }

    /// Enables or disables a single `ConnectorCapability` on an existing `connector_accounts` row
    /// and returns the updated `ConnectorAccount`.
    @discardableResult
    public func setAccountCapability(
        _ capability: ConnectorCapability,
        enabled: Bool,
        accountID: String
    ) throws -> ConnectorAccount {
        let trimmedID = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "account_id")
        }

        return try database.write(operation: "set_account_capability") { db in
            guard let existing = try Self.loadAccount(db: db, accountID: trimmedID) else {
                throw ArchiveDatabaseError.invalidArgument(field: "account_id")
            }

            var updatedSet = Set(existing.enabledCapabilities)
            if enabled {
                updatedSet.insert(capability)
            } else {
                updatedSet.remove(capability)
            }
            let sortedCapabilities = updatedSet.sorted { $0.rawValue < $1.rawValue }
            let capabilitiesJSON = try self.encodeCapabilities(sortedCapabilities)

            let sql = """
            UPDATE connector_accounts
            SET enabled_capabilities = ?
            WHERE account_id = ?
            """
            let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "set_account_capability")
            defer { sqlite3_finalize(stmt) }
            ArchiveDatabase.bindText(stmt, index: 1, value: capabilitiesJSON)
            ArchiveDatabase.bindText(stmt, index: 2, value: trimmedID)
            try ArchiveDatabase.stepDone(db, statement: stmt, operation: "set_account_capability")

            return ConnectorAccount(
                accountID: existing.accountID,
                providerID: existing.providerID,
                accountHandle: existing.accountHandle,
                enabledCapabilities: sortedCapabilities,
                lastSyncAt: existing.lastSyncAt,
                lastErrorCode: existing.lastErrorCode
            )
        }
    }

    public func deleteAccount(id accountID: String) throws {
        try database.write(operation: "delete_account") { db in
            let sql = "DELETE FROM connector_accounts WHERE account_id = ?"
            let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "delete_account")
            defer { sqlite3_finalize(stmt) }
            ArchiveDatabase.bindText(stmt, index: 1, value: accountID)
            try ArchiveDatabase.stepDone(db, statement: stmt, operation: "delete_account")
        }
    }

    // MARK: - Conversations

    public func upsertConversation(_ conversation: ArchiveConversation) throws {
        try database.write(operation: "upsert_conversation") { db in
            try Self.upsertConversationInTx(db: db, conversation: conversation)
        }
    }

    public func listConversations(
        accountID: String? = nil,
        appID: String? = nil,
        limit: Int = 50
    ) throws -> [ArchiveConversationSummary] {
        let clampedLimit = max(1, min(limit, 500))
        return try database.read { db in
            var clauses: [String] = []
            var bindings: [String] = []
            if let accountID, !accountID.isEmpty {
                clauses.append("c.account_id = ?")
                bindings.append(accountID)
            }
            if let appID, !appID.isEmpty {
                clauses.append("c.app_id = ?")
                bindings.append(appID)
            }
            let whereClause = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
            let sql = """
            SELECT
                c.conversation_id,
                c.account_id,
                c.app_id,
                c.provider_thread_id,
                c.subject,
                c.last_message_at,
                c.is_group,
                (SELECT COUNT(*) FROM archive_messages m WHERE m.conversation_id = c.conversation_id) AS msg_count,
                (SELECT m.body_plain FROM archive_messages m WHERE m.conversation_id = c.conversation_id ORDER BY m.sent_at DESC, m.message_id DESC LIMIT 1) AS latest_body,
                (SELECT m.sender_handle FROM archive_messages m WHERE m.conversation_id = c.conversation_id ORDER BY m.sent_at DESC, m.message_id DESC LIMIT 1) AS latest_sender
            FROM archive_conversations c
            \(whereClause)
            ORDER BY c.last_message_at DESC, c.conversation_id ASC
            LIMIT ?
            """
            let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "list_conversations")
            defer { sqlite3_finalize(stmt) }
            var idx: Int32 = 1
            for value in bindings {
                ArchiveDatabase.bindText(stmt, index: idx, value: value)
                idx += 1
            }
            sqlite3_bind_int(stmt, idx, Int32(clampedLimit))

            var rawRows: [(ArchiveConversation, Int, String?, String?)] = []
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    let conv = Self.decodeConversationRow(stmt)
                    let count = Int(sqlite3_column_int(stmt, 7))
                    let preview = ArchiveDatabase.columnOptionalText(stmt, index: 8)
                    let sender = ArchiveDatabase.columnOptionalText(stmt, index: 9)
                    rawRows.append((conv, count, preview, sender))
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    throw ArchiveDatabaseError.stepFailed(
                        operation: "list_conversations",
                        sqliteCode: sqlite3_errcode(db),
                        extendedCode: sqlite3_extended_errcode(db)
                    )
                }
            }

            let convIDs = rawRows.map { $0.0.conversationID }
            let participantsByConv = try Self.loadParticipantsByConversation(db: db, conversationIDs: convIDs)
            return rawRows.map { row in
                ArchiveConversationSummary(
                    conversation: row.0,
                    messageCount: row.1,
                    latestMessagePreview: row.2,
                    latestSenderHandle: row.3,
                    participants: participantsByConv[row.0.conversationID] ?? []
                )
            }
        }
    }

    public func conversation(id conversationID: String) throws -> ArchiveConversation? {
        try database.read { db in
            try Self.loadConversation(db: db, conversationID: conversationID)
        }
    }

    public func conversation(accountID: String, providerThreadID: String) throws -> ArchiveConversation? {
        try database.read { db in
            let sql = """
            SELECT conversation_id, account_id, app_id, provider_thread_id, subject, last_message_at, is_group
            FROM archive_conversations
            WHERE account_id = ? AND provider_thread_id = ?
            LIMIT 1
            """
            let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "get_conversation_by_provider_thread")
            defer { sqlite3_finalize(stmt) }
            ArchiveDatabase.bindText(stmt, index: 1, value: accountID)
            ArchiveDatabase.bindText(stmt, index: 2, value: providerThreadID)
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                return Self.decodeConversationRow(stmt)
            } else if rc == SQLITE_DONE {
                return nil
            } else {
                throw ArchiveDatabaseError.stepFailed(
                    operation: "get_conversation_by_provider_thread",
                    sqliteCode: sqlite3_errcode(db),
                    extendedCode: sqlite3_extended_errcode(db)
                )
            }
        }
    }

    // MARK: - Messages

    public func upsertMessages(_ messages: [ArchiveMessage]) throws {
        guard !messages.isEmpty else { return }
        try database.write(operation: "upsert_messages") { db in
            try Self.upsertMessagesInTx(db: db, messages: messages)
        }
    }

    /// Returns up to `limit` most recent messages for a conversation, ordered chronologically (`sentAt ASC`).
    public func messages(conversationID: String, limit: Int = 100) throws -> [ArchiveMessage] {
        try database.read { db in
            try Self.loadMessages(db: db, conversationID: conversationID, limit: limit)
        }
    }

    // MARK: - Participants

    public func upsertParticipants(_ participants: [ArchiveParticipant]) throws {
        guard !participants.isEmpty else { return }
        try database.write(operation: "upsert_participants") { db in
            try Self.upsertParticipantsInTx(db: db, participants: participants)
        }
    }

    public func participants(conversationID: String) throws -> [ArchiveParticipant] {
        try database.read { db in
            let map = try Self.loadParticipantsByConversation(db: db, conversationIDs: [conversationID])
            return map[conversationID] ?? []
        }
    }

    // MARK: - Cross-Conversation Timeline

    /// Returns recent archive messages across conversations matching any of `normalizedHandles`
    /// (matched against `archive_participants.normalized_handle` or `archive_messages.sender_handle`),
    /// ordered newest-first (`sentAt DESC`).
    public func timelineMessages(normalizedHandles: [String], limit: Int = 50) throws -> [ArchiveTimelineItem] {
        let normalized = Array(Set(normalizedHandles.map(ArchiveHandleNormalizer.normalize).filter { !$0.isEmpty })).sorted()
        guard !normalized.isEmpty else { return [] }
        let clampedLimit = max(1, min(limit, 500))

        return try database.read { db in
            let placeholders = Array(repeating: "?", count: normalized.count).joined(separator: ", ")
            let sql = """
            SELECT
                m.message_id,
                m.conversation_id,
                m.provider_message_id,
                m.source_tier,
                m.direction,
                m.sender_handle,
                m.body_plain,
                m.body_html_ref,
                m.sent_at,
                m.send_state,
                c.conversation_id,
                c.account_id,
                c.app_id,
                c.provider_thread_id,
                c.subject,
                c.last_message_at,
                c.is_group
            FROM archive_messages m
            INNER JOIN archive_conversations c ON c.conversation_id = m.conversation_id
            WHERE lower(m.sender_handle) IN (\(placeholders))
               OR EXISTS (
                   SELECT 1 FROM archive_participants p
                   WHERE p.conversation_id = m.conversation_id
                     AND p.normalized_handle IN (\(placeholders))
               )
            ORDER BY m.sent_at DESC, m.message_id DESC
            LIMIT ?
            """
            let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "timeline_messages")
            defer { sqlite3_finalize(stmt) }
            var idx: Int32 = 1
            for handle in normalized {
                ArchiveDatabase.bindText(stmt, index: idx, value: handle)
                idx += 1
            }
            for handle in normalized {
                ArchiveDatabase.bindText(stmt, index: idx, value: handle)
                idx += 1
            }
            sqlite3_bind_int(stmt, idx, Int32(clampedLimit))

            var rows: [(ArchiveMessage, ArchiveConversation)] = []
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    let message = Self.decodeMessageRow(stmt, offset: 0)
                    let conversation = Self.decodeConversationRow(stmt, offset: 10)
                    rows.append((message, conversation))
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    throw ArchiveDatabaseError.stepFailed(
                        operation: "timeline_messages",
                        sqliteCode: sqlite3_errcode(db),
                        extendedCode: sqlite3_extended_errcode(db)
                    )
                }
            }

            let convIDs = Array(Set(rows.map { $0.1.conversationID }))
            let participantsByConv = try Self.loadParticipantsByConversation(db: db, conversationIDs: convIDs)
            return rows.map { message, conversation in
                ArchiveTimelineItem(
                    message: message,
                    conversation: conversation,
                    participants: participantsByConv[conversation.conversationID] ?? []
                )
            }
        }
    }

    // MARK: - Cursors

    public func cursor(accountID: String, scope: String) throws -> ConnectorCursor? {
        try syncCheckpoint(accountID: accountID, scope: scope)
    }

    public func syncCheckpoint(accountID: String, scope: String) throws -> ConnectorCursor? {
        try database.read { db in
            let sql = """
            SELECT account_id, scope, cursor_token, updated_at
            FROM connector_cursors
            WHERE account_id = ? AND scope = ?
            LIMIT 1
            """
            let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "get_cursor")
            defer { sqlite3_finalize(stmt) }
            ArchiveDatabase.bindText(stmt, index: 1, value: accountID)
            ArchiveDatabase.bindText(stmt, index: 2, value: scope)
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                return ConnectorCursor(
                    accountID: ArchiveDatabase.columnText(stmt, index: 0),
                    scope: ArchiveDatabase.columnText(stmt, index: 1),
                    cursorToken: ArchiveDatabase.columnText(stmt, index: 2),
                    updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3))
                )
            } else if rc == SQLITE_DONE {
                return nil
            } else {
                throw ArchiveDatabaseError.stepFailed(
                    operation: "get_cursor",
                    sqliteCode: sqlite3_errcode(db),
                    extendedCode: sqlite3_extended_errcode(db)
                )
            }
        }
    }

    public func upsertCursor(_ cursor: ConnectorCursor) throws {
        try database.write(operation: "upsert_cursor") { db in
            try Self.upsertCursorInTx(db: db, cursor: cursor)
        }
    }

    public func deleteCursor(accountID: String, scope: String) throws {
        try database.write(operation: "delete_cursor") { db in
            let sql = "DELETE FROM connector_cursors WHERE account_id = ? AND scope = ?"
            let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "delete_cursor")
            defer { sqlite3_finalize(stmt) }
            ArchiveDatabase.bindText(stmt, index: 1, value: accountID)
            ArchiveDatabase.bindText(stmt, index: 2, value: scope)
            try ArchiveDatabase.stepDone(db, statement: stmt, operation: "delete_cursor")
        }
    }

    // MARK: - Observation Archive Links & Thread Assembly

    public func upsertObservationLink(_ link: ObservationArchiveLink) throws {
        try database.write(operation: "upsert_observation_link") { db in
            try Self.upsertObservationLinkInTx(db: db, link: link)
        }
    }

    public func links(observationID: Int64) throws -> [ObservationArchiveLink] {
        try database.read { db in
            let sql = """
            SELECT observation_id, archive_message_id, conversation_id, match_method, confidence
            FROM observation_archive_links
            WHERE observation_id = ?
            ORDER BY confidence DESC, archive_message_id ASC
            """
            let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "get_observation_links")
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, observationID)

            var results: [ObservationArchiveLink] = []
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    results.append(Self.decodeLinkRow(stmt))
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    throw ArchiveDatabaseError.stepFailed(
                        operation: "get_observation_links",
                        sqliteCode: sqlite3_errcode(db),
                        extendedCode: sqlite3_extended_errcode(db)
                    )
                }
            }
            return results
        }
    }

    public func thread(forObservationID observationID: Int64, maxMessages: Int = 50) throws -> ArchiveThread? {
        try database.read { db in
            let linkSQL = """
            SELECT observation_id, archive_message_id, conversation_id, match_method, confidence
            FROM observation_archive_links
            WHERE observation_id = ?
            ORDER BY confidence DESC, archive_message_id ASC
            LIMIT 1
            """
            let stmt = try ArchiveDatabase.prepare(db, sql: linkSQL, operation: "thread_for_observation_link")
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, observationID)
            let rc = sqlite3_step(stmt)
            guard rc == SQLITE_ROW else {
                if rc == SQLITE_DONE { return nil }
                throw ArchiveDatabaseError.stepFailed(
                    operation: "thread_for_observation_link",
                    sqliteCode: sqlite3_errcode(db),
                    extendedCode: sqlite3_extended_errcode(db)
                )
            }
            let topLink = Self.decodeLinkRow(stmt)
            guard let conversation = try Self.loadConversation(db: db, conversationID: topLink.conversationID) else {
                return nil
            }
            let messages = try Self.loadMessages(db: db, conversationID: conversation.conversationID, limit: maxMessages)
            let participantsMap = try Self.loadParticipantsByConversation(db: db, conversationIDs: [conversation.conversationID])
            return ArchiveThread(
                conversation: conversation,
                messages: messages,
                participants: participantsMap[conversation.conversationID] ?? [],
                matchedLink: topLink
            )
        }
    }

    public func thread(forConversationID conversationID: String, maxMessages: Int = 50) throws -> ArchiveThread? {
        try database.read { db in
            guard let conversation = try Self.loadConversation(db: db, conversationID: conversationID) else {
                return nil
            }
            let messages = try Self.loadMessages(db: db, conversationID: conversationID, limit: maxMessages)
            let participantsMap = try Self.loadParticipantsByConversation(db: db, conversationIDs: [conversationID])
            return ArchiveThread(
                conversation: conversation,
                messages: messages,
                participants: participantsMap[conversationID] ?? [],
                matchedLink: nil
            )
        }
    }

    // MARK: - Atomic Sync Batch Persistence

    /// Persists conversations, messages, participants, optional sync checkpoint, and account sync timestamp in one transaction.
    public func applySyncBatch(
        accountID: String,
        conversations: [ArchiveConversation],
        messages: [ArchiveMessage],
        participants: [ArchiveParticipant],
        checkpoint: ConnectorCursor?,
        syncedAt: Date = Date()
    ) throws {
        try applySyncBatch(
            accountID: accountID,
            conversations: conversations,
            messages: messages,
            participants: participants,
            cursor: checkpoint,
            syncedAt: syncedAt
        )
    }

    /// Persists conversations, messages, participants, optional cursor, and account sync timestamp in one transaction.
    public func applySyncBatch(
        accountID: String,
        conversations: [ArchiveConversation],
        messages: [ArchiveMessage],
        participants: [ArchiveParticipant],
        cursor: ConnectorCursor? = nil,
        syncedAt: Date = Date()
    ) throws {
        try database.write(operation: "apply_sync_batch") { db in
            for conversation in conversations {
                try Self.upsertConversationInTx(db: db, conversation: conversation)
            }
            if !messages.isEmpty {
                try Self.upsertMessagesInTx(db: db, messages: messages)
            }
            if !participants.isEmpty {
                try Self.upsertParticipantsInTx(db: db, participants: participants)
            }
            if let cursor {
                try Self.upsertCursorInTx(db: db, cursor: cursor)
            }
            try Self.updateAccountSyncStateInTx(
                db: db,
                accountID: accountID,
                lastSyncAt: syncedAt,
                lastErrorCode: nil
            )
        }
    }

    // MARK: - Writing Style Profiles (#351)

    /// Returns the persisted writing style profile for `scopeKey` (`"global"` or `"person:<id>"`), if any.
    public func writingStyleProfile(scopeKey: String) throws -> WritingStyleProfile? {
        let trimmed = scopeKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return try database.read { db in
            let sql = """
            SELECT scope_key, style_notes, updated_at
            FROM writing_style_profiles
            WHERE scope_key = ?
            LIMIT 1
            """
            let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "get_writing_style_profile")
            defer { sqlite3_finalize(stmt) }
            ArchiveDatabase.bindText(stmt, index: 1, value: trimmed)
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                return Self.decodeWritingStyleProfileRow(stmt)
            } else if rc == SQLITE_DONE {
                return nil
            } else {
                throw ArchiveDatabaseError.stepFailed(
                    operation: "get_writing_style_profile",
                    sqliteCode: sqlite3_errcode(db),
                    extendedCode: sqlite3_extended_errcode(db)
                )
            }
        }
    }

    /// Lists all saved writing style profiles sorted by `scopeKey ASC`.
    public func listWritingStyleProfiles() throws -> [WritingStyleProfile] {
        try database.read { db in
            let sql = """
            SELECT scope_key, style_notes, updated_at
            FROM writing_style_profiles
            ORDER BY scope_key ASC
            """
            let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "list_writing_style_profiles")
            defer { sqlite3_finalize(stmt) }
            var profiles: [WritingStyleProfile] = []
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    profiles.append(Self.decodeWritingStyleProfileRow(stmt))
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    throw ArchiveDatabaseError.stepFailed(
                        operation: "list_writing_style_profiles",
                        sqliteCode: sqlite3_errcode(db),
                        extendedCode: sqlite3_extended_errcode(db)
                    )
                }
            }
            return profiles
        }
    }

    /// Inserts or updates a writing style profile keyed by `profile.scopeKey`.
    public func upsertWritingStyleProfile(_ profile: WritingStyleProfile) throws {
        let trimmedScope = profile.scopeKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedScope.isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "scope_key")
        }
        try database.write(operation: "upsert_writing_style_profile") { db in
            let sql = """
            INSERT INTO writing_style_profiles (scope_key, style_notes, updated_at)
            VALUES (?, ?, ?)
            ON CONFLICT(scope_key) DO UPDATE SET
                style_notes = excluded.style_notes,
                updated_at = excluded.updated_at
            """
            let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "upsert_writing_style_profile")
            defer { sqlite3_finalize(stmt) }
            ArchiveDatabase.bindText(stmt, index: 1, value: trimmedScope)
            ArchiveDatabase.bindText(stmt, index: 2, value: profile.styleNotes)
            sqlite3_bind_double(stmt, 3, profile.updatedAt.timeIntervalSince1970)
            try ArchiveDatabase.stepDone(db, statement: stmt, operation: "upsert_writing_style_profile")
        }
    }

    /// Deletes a writing style profile by `scopeKey`.
    public func deleteWritingStyleProfile(scopeKey: String) throws {
        let trimmedScope = scopeKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedScope.isEmpty else { return }
        try database.write(operation: "delete_writing_style_profile") { db in
            let sql = "DELETE FROM writing_style_profiles WHERE scope_key = ?"
            let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "delete_writing_style_profile")
            defer { sqlite3_finalize(stmt) }
            ArchiveDatabase.bindText(stmt, index: 1, value: trimmedScope)
            try ArchiveDatabase.stepDone(db, statement: stmt, operation: "delete_writing_style_profile")
        }
    }

    // MARK: - Reply Outbox & Optimistic Native Replies (#347)

    /// Inserts an optimistic outbound message (`sendState == .sending`, `direction == .outbound`,
    /// `sourceTier == .officialAPI`) and its corresponding `reply_outbox` row atomically.
    ///
    /// Strictly idempotent on `clientIdempotencyKey`:
    /// - If an active outbox row already exists for `clientIdempotencyKey`, returns the existing
    ///   `OptimisticReplyRecord` without duplicating.
    /// - If a previously confirmed message with deterministic ID `outbox::<clientIdempotencyKey>`
    ///   already exists, returns it without inserting a duplicate.
    ///
    /// Outbox lifecycle:
    /// 1. `insertOptimisticReply` -> creates `archive_messages` (`.sending`) + `reply_outbox` row.
    /// 2. On failure: `markReplyFailed` -> marks message `.failed`, increments `retry_count`, stores non-PII `last_error_code`.
    /// 3. On retry: `prepareReplyRetry` -> transitions message back to `.sending`, preserving `clientIdempotencyKey` and `messageID`.
    /// 4. On confirmation: `confirmSentReply` -> updates `providerMessageID`/`sentAt`, marks `.synced`, and removes the completed `reply_outbox` row.
    public func insertOptimisticReply(
        conversationID: String,
        accountID: String?,
        providerID: String,
        senderHandle: String,
        bodyPlain: String,
        clientIdempotencyKey: String,
        sentAt: Date = Date()
    ) throws -> OptimisticReplyRecord {
        let trimmedConvID = conversationID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedProviderID = providerID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = clientIdempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAccountID = accountID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveAccountID = (trimmedAccountID?.isEmpty == false) ? trimmedAccountID : nil

        guard !trimmedConvID.isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "conversation_id")
        }
        guard !trimmedProviderID.isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "provider_id")
        }
        guard !trimmedKey.isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "client_idempotency_key")
        }
        guard !bodyPlain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "body_plain")
        }

        let deterministicMessageID = Self.optimisticMessageID(forClientIdempotencyKey: trimmedKey)
        let pendingProviderMessageID = "pending::\(trimmedKey)"

        return try database.write(operation: "insert_optimistic_reply") { db in
            if let existingOutbox = try Self.loadOutboxEntry(db: db, clientIdempotencyKey: trimmedKey),
               let existingMessage = try Self.loadMessage(db: db, messageID: existingOutbox.messageID) {
                return OptimisticReplyRecord(message: existingMessage, outboxEntry: existingOutbox)
            }

            if let alreadyConfirmed = try Self.loadMessage(db: db, messageID: deterministicMessageID) {
                let settledEntry = ReplyOutboxEntry(
                    clientIdempotencyKey: trimmedKey,
                    messageID: alreadyConfirmed.messageID,
                    conversationID: alreadyConfirmed.conversationID,
                    accountID: effectiveAccountID,
                    providerID: trimmedProviderID,
                    retryCount: 0,
                    lastErrorCode: nil,
                    createdAt: alreadyConfirmed.sentAt,
                    updatedAt: alreadyConfirmed.sentAt
                )
                return OptimisticReplyRecord(message: alreadyConfirmed, outboxEntry: settledEntry)
            }

            let message = ArchiveMessage(
                messageID: deterministicMessageID,
                conversationID: trimmedConvID,
                providerMessageID: pendingProviderMessageID,
                sourceTier: .officialAPI,
                direction: .outbound,
                senderHandle: senderHandle,
                bodyPlain: bodyPlain,
                bodyHTMLRef: nil,
                sentAt: sentAt,
                sendState: .sending
            )
            try Self.upsertMessagesInTx(db: db, messages: [message])

            let outboxSQL = """
            INSERT INTO reply_outbox (
                client_idempotency_key, message_id, conversation_id, account_id,
                provider_id, retry_count, last_error_code, created_at, updated_at
            ) VALUES (?, ?, ?, ?, ?, 0, NULL, ?, ?)
            """
            let outboxStmt = try ArchiveDatabase.prepare(db, sql: outboxSQL, operation: "insert_reply_outbox")
            defer { sqlite3_finalize(outboxStmt) }
            let epoch = sentAt.timeIntervalSince1970
            ArchiveDatabase.bindText(outboxStmt, index: 1, value: trimmedKey)
            ArchiveDatabase.bindText(outboxStmt, index: 2, value: deterministicMessageID)
            ArchiveDatabase.bindText(outboxStmt, index: 3, value: trimmedConvID)
            ArchiveDatabase.bindText(outboxStmt, index: 4, value: effectiveAccountID)
            ArchiveDatabase.bindText(outboxStmt, index: 5, value: trimmedProviderID)
            sqlite3_bind_double(outboxStmt, 6, epoch)
            sqlite3_bind_double(outboxStmt, 7, epoch)
            try ArchiveDatabase.stepDone(db, statement: outboxStmt, operation: "insert_reply_outbox")

            let entry = ReplyOutboxEntry(
                clientIdempotencyKey: trimmedKey,
                messageID: deterministicMessageID,
                conversationID: trimmedConvID,
                accountID: effectiveAccountID,
                providerID: trimmedProviderID,
                retryCount: 0,
                lastErrorCode: nil,
                createdAt: sentAt,
                updatedAt: sentAt
            )
            return OptimisticReplyRecord(message: message, outboxEntry: entry)
        }
    }

    /// Marks an optimistic reply as `.synced`, replaces its temporary `providerMessageID` with the
    /// server-acknowledged `providerMessageID`, updates `sentAt` and `last_message_at`, and deletes
    /// the completed `reply_outbox` row so `reply_outbox` contains only active/unconfirmed replies.
    ///
    /// If a concurrent history sync already persisted the same `(conversation_id, provider_message_id)`,
    /// deduplicates cleanly by removing the temporary optimistic row and returning the synced row.
    public func confirmSentReply(
        clientIdempotencyKey: String,
        providerMessageID: String,
        sentAt: Date = Date()
    ) throws -> ArchiveMessage {
        let trimmedKey = clientIdempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedProviderMessageID = providerMessageID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "client_idempotency_key")
        }
        guard !trimmedProviderMessageID.isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "provider_message_id")
        }

        let deterministicMessageID = Self.optimisticMessageID(forClientIdempotencyKey: trimmedKey)

        return try database.write(operation: "confirm_sent_reply") { db in
            guard let outboxEntry = try Self.loadOutboxEntry(db: db, clientIdempotencyKey: trimmedKey) else {
                if let alreadySynced = try Self.loadMessage(db: db, messageID: deterministicMessageID),
                   alreadySynced.sendState == .synced {
                    return alreadySynced
                }
                throw ArchiveDatabaseError.invalidArgument(field: "client_idempotency_key")
            }

            let sentEpoch = sentAt.timeIntervalSince1970

            // Handle sync race: if history sync already stored the canonical provider_message_id in this conversation.
            if let existingCanonical = try Self.loadMessage(
                db: db,
                conversationID: outboxEntry.conversationID,
                providerMessageID: trimmedProviderMessageID
            ), existingCanonical.messageID != outboxEntry.messageID {
                let deleteMsgSQL = "DELETE FROM archive_messages WHERE message_id = ?"
                let deleteMsgStmt = try ArchiveDatabase.prepare(db, sql: deleteMsgSQL, operation: "dedup_optimistic_reply")
                defer { sqlite3_finalize(deleteMsgStmt) }
                ArchiveDatabase.bindText(deleteMsgStmt, index: 1, value: outboxEntry.messageID)
                try ArchiveDatabase.stepDone(db, statement: deleteMsgStmt, operation: "dedup_optimistic_reply")

                let deleteOutboxSQL = "DELETE FROM reply_outbox WHERE client_idempotency_key = ?"
                let deleteOutboxStmt = try ArchiveDatabase.prepare(db, sql: deleteOutboxSQL, operation: "delete_confirmed_outbox")
                defer { sqlite3_finalize(deleteOutboxStmt) }
                ArchiveDatabase.bindText(deleteOutboxStmt, index: 1, value: trimmedKey)
                try ArchiveDatabase.stepDone(db, statement: deleteOutboxStmt, operation: "delete_confirmed_outbox")

                try Self.bumpConversationLastMessageAtInTx(
                    db: db,
                    conversationID: outboxEntry.conversationID,
                    epoch: max(sentEpoch, existingCanonical.sentAt.timeIntervalSince1970)
                )
                return existingCanonical
            }

            let updateMsgSQL = """
            UPDATE archive_messages
            SET provider_message_id = ?, sent_at = ?, send_state = 'synced'
            WHERE message_id = ?
            """
            let updateMsgStmt = try ArchiveDatabase.prepare(db, sql: updateMsgSQL, operation: "confirm_sent_reply_message")
            defer { sqlite3_finalize(updateMsgStmt) }
            ArchiveDatabase.bindText(updateMsgStmt, index: 1, value: trimmedProviderMessageID)
            sqlite3_bind_double(updateMsgStmt, 2, sentEpoch)
            ArchiveDatabase.bindText(updateMsgStmt, index: 3, value: outboxEntry.messageID)
            try ArchiveDatabase.stepDone(db, statement: updateMsgStmt, operation: "confirm_sent_reply_message")

            let deleteOutboxSQL = "DELETE FROM reply_outbox WHERE client_idempotency_key = ?"
            let deleteOutboxStmt = try ArchiveDatabase.prepare(db, sql: deleteOutboxSQL, operation: "delete_confirmed_outbox")
            defer { sqlite3_finalize(deleteOutboxStmt) }
            ArchiveDatabase.bindText(deleteOutboxStmt, index: 1, value: trimmedKey)
            try ArchiveDatabase.stepDone(db, statement: deleteOutboxStmt, operation: "delete_confirmed_outbox")

            try Self.bumpConversationLastMessageAtInTx(
                db: db,
                conversationID: outboxEntry.conversationID,
                epoch: sentEpoch
            )

            guard let confirmed = try Self.loadMessage(db: db, messageID: outboxEntry.messageID) else {
                throw ArchiveDatabaseError.invalidArgument(field: "message_id")
            }
            return confirmed
        }
    }

    /// Marks an in-flight optimistic reply as `.failed`, increments `retry_count`, and stores a
    /// strictly non-PII `ConnectorErrorCode` in `reply_outbox.last_error_code`.
    public func markReplyFailed(
        clientIdempotencyKey: String,
        errorCode: ConnectorErrorCode,
        failedAt: Date = Date()
    ) throws -> ReplyOutboxEntry {
        let trimmedKey = clientIdempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "client_idempotency_key")
        }

        return try database.write(operation: "mark_reply_failed") { db in
            guard let existing = try Self.loadOutboxEntry(db: db, clientIdempotencyKey: trimmedKey) else {
                throw ArchiveDatabaseError.invalidArgument(field: "client_idempotency_key")
            }

            let updateMsgSQL = "UPDATE archive_messages SET send_state = 'failed' WHERE message_id = ?"
            let updateMsgStmt = try ArchiveDatabase.prepare(db, sql: updateMsgSQL, operation: "mark_reply_failed_message")
            defer { sqlite3_finalize(updateMsgStmt) }
            ArchiveDatabase.bindText(updateMsgStmt, index: 1, value: existing.messageID)
            try ArchiveDatabase.stepDone(db, statement: updateMsgStmt, operation: "mark_reply_failed_message")

            let updateOutboxSQL = """
            UPDATE reply_outbox
            SET retry_count = retry_count + 1, last_error_code = ?, updated_at = ?
            WHERE client_idempotency_key = ?
            """
            let updateOutboxStmt = try ArchiveDatabase.prepare(db, sql: updateOutboxSQL, operation: "mark_reply_failed_outbox")
            defer { sqlite3_finalize(updateOutboxStmt) }
            ArchiveDatabase.bindText(updateOutboxStmt, index: 1, value: errorCode.rawValue)
            sqlite3_bind_double(updateOutboxStmt, 2, failedAt.timeIntervalSince1970)
            ArchiveDatabase.bindText(updateOutboxStmt, index: 3, value: trimmedKey)
            try ArchiveDatabase.stepDone(db, statement: updateOutboxStmt, operation: "mark_reply_failed_outbox")

            guard let updated = try Self.loadOutboxEntry(db: db, clientIdempotencyKey: trimmedKey) else {
                throw ArchiveDatabaseError.invalidArgument(field: "client_idempotency_key")
            }
            return updated
        }
    }

    /// Transitions a `.failed` optimistic reply back to `.sending` while preserving its exact
    /// `clientIdempotencyKey`, `messageID`, and accumulated `retryCount` (never duplicates rows).
    public func prepareReplyRetry(
        clientIdempotencyKey: String,
        retriedAt: Date = Date()
    ) throws -> OptimisticReplyRecord {
        let trimmedKey = clientIdempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "client_idempotency_key")
        }

        return try database.write(operation: "prepare_reply_retry") { db in
            guard let existing = try Self.loadOutboxEntry(db: db, clientIdempotencyKey: trimmedKey) else {
                throw ArchiveDatabaseError.invalidArgument(field: "client_idempotency_key")
            }

            let updateMsgSQL = "UPDATE archive_messages SET send_state = 'sending' WHERE message_id = ?"
            let updateMsgStmt = try ArchiveDatabase.prepare(db, sql: updateMsgSQL, operation: "prepare_reply_retry_message")
            defer { sqlite3_finalize(updateMsgStmt) }
            ArchiveDatabase.bindText(updateMsgStmt, index: 1, value: existing.messageID)
            try ArchiveDatabase.stepDone(db, statement: updateMsgStmt, operation: "prepare_reply_retry_message")

            let updateOutboxSQL = "UPDATE reply_outbox SET updated_at = ? WHERE client_idempotency_key = ?"
            let updateOutboxStmt = try ArchiveDatabase.prepare(db, sql: updateOutboxSQL, operation: "prepare_reply_retry_outbox")
            defer { sqlite3_finalize(updateOutboxStmt) }
            sqlite3_bind_double(updateOutboxStmt, 1, retriedAt.timeIntervalSince1970)
            ArchiveDatabase.bindText(updateOutboxStmt, index: 2, value: trimmedKey)
            try ArchiveDatabase.stepDone(db, statement: updateOutboxStmt, operation: "prepare_reply_retry_outbox")

            guard let updatedEntry = try Self.loadOutboxEntry(db: db, clientIdempotencyKey: trimmedKey),
                  let updatedMessage = try Self.loadMessage(db: db, messageID: existing.messageID) else {
                throw ArchiveDatabaseError.invalidArgument(field: "client_idempotency_key")
            }
            return OptimisticReplyRecord(message: updatedMessage, outboxEntry: updatedEntry)
        }
    }

    /// Returns the active (unconfirmed `.sending` or `.failed`) outbox row for `clientIdempotencyKey`, or `nil` once confirmed.
    public func outboxEntry(clientIdempotencyKey: String) throws -> ReplyOutboxEntry? {
        let trimmedKey = clientIdempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return nil }
        return try database.read { db in
            try Self.loadOutboxEntry(db: db, clientIdempotencyKey: trimmedKey)
        }
    }

    /// Returns all active (unconfirmed) outbox rows for a conversation, ordered oldest-first (`created_at ASC`).
    public func outboxEntries(conversationID: String) throws -> [ReplyOutboxEntry] {
        let trimmedConvID = conversationID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedConvID.isEmpty else { return [] }
        return try database.read { db in
            let sql = """
            SELECT
                client_idempotency_key, message_id, conversation_id, account_id,
                provider_id, retry_count, last_error_code, created_at, updated_at
            FROM reply_outbox
            WHERE conversation_id = ?
            ORDER BY created_at ASC, client_idempotency_key ASC
            """
            let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "list_outbox_entries_by_conversation")
            defer { sqlite3_finalize(stmt) }
            ArchiveDatabase.bindText(stmt, index: 1, value: trimmedConvID)

            var entries: [ReplyOutboxEntry] = []
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    entries.append(Self.decodeOutboxEntryRow(stmt))
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    throw ArchiveDatabaseError.stepFailed(
                        operation: "list_outbox_entries_by_conversation",
                        sqliteCode: sqlite3_errcode(db),
                        extendedCode: sqlite3_extended_errcode(db)
                    )
                }
            }
            return entries
        }
    }

    /// Lists all active (unconfirmed) outbox rows, optionally filtered by `providerID`, ordered oldest-first.
    public func listPendingOutboxEntries(providerID: String? = nil) throws -> [ReplyOutboxEntry] {
        let trimmedProvider = providerID?.trimmingCharacters(in: .whitespacesAndNewlines)
        return try database.read { db in
            let sql: String
            if let trimmedProvider, !trimmedProvider.isEmpty {
                sql = """
                SELECT
                    client_idempotency_key, message_id, conversation_id, account_id,
                    provider_id, retry_count, last_error_code, created_at, updated_at
                FROM reply_outbox
                WHERE provider_id = ?
                ORDER BY created_at ASC, client_idempotency_key ASC
                """
            } else {
                sql = """
                SELECT
                    client_idempotency_key, message_id, conversation_id, account_id,
                    provider_id, retry_count, last_error_code, created_at, updated_at
                FROM reply_outbox
                ORDER BY created_at ASC, client_idempotency_key ASC
                """
            }
            let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "list_pending_outbox_entries")
            defer { sqlite3_finalize(stmt) }
            if let trimmedProvider, !trimmedProvider.isEmpty {
                ArchiveDatabase.bindText(stmt, index: 1, value: trimmedProvider)
            }

            var entries: [ReplyOutboxEntry] = []
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    entries.append(Self.decodeOutboxEntryRow(stmt))
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    throw ArchiveDatabaseError.stepFailed(
                        operation: "list_pending_outbox_entries",
                        sqliteCode: sqlite3_errcode(db),
                        extendedCode: sqlite3_extended_errcode(db)
                    )
                }
            }
            return entries
        }
    }

    // MARK: - Handoff Reply Journaling (#347 / #352)

    /// Records an unconfirmed outbound handoff reply (e.g., copy-draft + open in WhatsApp/Messages/GitHub web).
    /// Reuses an existing conversation if `conversationID` already exists; otherwise creates a local handoff
    /// conversation (and a local placeholder `connector_accounts` row if `accountID` is absent) atomically.
    /// When `observationID` and/or `participants` are provided, also links the observation and attributes
    /// normalized conversation participants inside the same transaction so both Inbox threads and People
    /// timelines surface the handoff turn immediately.
    public func recordHandoffReply(
        conversationID: String,
        accountID: String? = nil,
        appID: String,
        providerThreadID: String? = nil,
        subject: String = "",
        senderHandle: String = "self",
        bodyPlain: String,
        sourceTier: ArchiveSourceTier = .notificationObserved,
        sentAt: Date = Date(),
        observationID: Int64? = nil,
        participants: [ArchiveParticipant] = []
    ) throws -> ArchiveMessage {
        let trimmedConvID = conversationID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAppID = appID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedConvID.isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "conversation_id")
        }
        guard !trimmedAppID.isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "app_id")
        }
        guard !bodyPlain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "body_plain")
        }

        let normalizedAppKey = trimmedAppID.lowercased()
        let trimmedAccount = accountID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveAccountID = (trimmedAccount?.isEmpty == false)
            ? trimmedAccount!
            : "local::handoff::\(normalizedAppKey)"
        let trimmedThreadID = providerThreadID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveThreadID = (trimmedThreadID?.isEmpty == false)
            ? trimmedThreadID!
            : "handoff::\(trimmedConvID)"

        var deduplicatedParticipants: [String: ArchiveParticipant] = [:]
        for participant in participants {
            let normalizedHandle = ArchiveHandleNormalizer.normalize(participant.normalizedHandle)
            guard !normalizedHandle.isEmpty else { continue }
            let candidate = ArchiveParticipant(
                conversationID: trimmedConvID,
                normalizedHandle: normalizedHandle,
                displayName: participant.displayName
            )
            if let existing = deduplicatedParticipants[normalizedHandle] {
                if existing.displayName.isEmpty && !candidate.displayName.isEmpty {
                    deduplicatedParticipants[normalizedHandle] = candidate
                }
            } else {
                deduplicatedParticipants[normalizedHandle] = candidate
            }
        }
        let normalizedParticipants = deduplicatedParticipants
            .sorted { $0.key < $1.key }
            .map(\.value)

        return try database.write(operation: "record_handoff_reply") { db in
            if try Self.loadConversation(db: db, conversationID: trimmedConvID) == nil {
                try Self.ensureHandoffAccountExistsInTx(
                    db: db,
                    accountID: effectiveAccountID,
                    providerID: normalizedAppKey
                )
                let conversation = ArchiveConversation(
                    conversationID: trimmedConvID,
                    accountID: effectiveAccountID,
                    appID: trimmedAppID,
                    providerThreadID: effectiveThreadID,
                    subject: subject,
                    lastMessageAt: sentAt,
                    isGroup: false
                )
                try Self.upsertConversationInTx(db: db, conversation: conversation)
            }

            let messageID = "handoff::\(UUID().uuidString.lowercased())"
            let message = ArchiveMessage(
                messageID: messageID,
                conversationID: trimmedConvID,
                providerMessageID: messageID,
                sourceTier: sourceTier,
                direction: .outboundHandoffUnconfirmed,
                senderHandle: senderHandle,
                bodyPlain: bodyPlain,
                bodyHTMLRef: nil,
                sentAt: sentAt,
                sendState: .synced
            )
            try Self.upsertMessagesInTx(db: db, messages: [message])

            if let observationID {
                try Self.upsertObservationLinkInTx(
                    db: db,
                    link: ObservationArchiveLink(
                        observationID: observationID,
                        archiveMessageID: message.messageID,
                        conversationID: trimmedConvID,
                        matchMethod: .manual,
                        confidence: .exact
                    )
                )
            }

            if !normalizedParticipants.isEmpty {
                try Self.upsertParticipantsInTx(db: db, participants: normalizedParticipants)
            }

            return message
        }
    }

    /// Upgrades a previously journaled `.outboundHandoffUnconfirmed` message into a confirmed
    /// `.outbound` / `.synced` / `.localBridge` message when a passive local collector or export
    /// observes the real sent turn within `±windowSeconds`.
    ///
    /// Matching criteria:
    /// - Existing `archive_messages` row has `direction = 'outbound_handoff_unconfirmed'`
    /// - `ABS(sent_at - sentAt) <= windowSeconds`
    /// - Normalized trimmed/whitespace-collapsed `body_plain` matches
    /// - Owning conversation's `app_id` matches `appID` (case-insensitive)
    /// - Either `conversation_id == confirmedConversationID` OR the handoff conversation's
    ///   `archive_participants` overlaps `participantHandles` (normalized via `ArchiveHandleNormalizer`)
    ///
    /// Handles `UNIQUE (conversation_id, provider_message_id)` collisions cleanly by migrating
    /// `observation_archive_links` onto the existing canonical message and deleting the superseded
    /// unconfirmed handoff row. Removes now-empty synthetic `handoff::` conversations safely.
    @discardableResult
    public func upgradeHandoffMessageIfMatched(
        appID: String,
        participantHandles: [String],
        bodyPlain: String,
        confirmedProviderMessageID: String,
        confirmedConversationID: String,
        sentAt: Date,
        windowSeconds: TimeInterval = 600
    ) throws -> Bool {
        let trimmedAppID = appID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedProviderMessageID = confirmedProviderMessageID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedConfirmedConvID = confirmedConversationID.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedTargetBody = Self.normalizeHandoffBody(bodyPlain)

        guard !trimmedAppID.isEmpty,
              !trimmedProviderMessageID.isEmpty,
              !trimmedConfirmedConvID.isEmpty,
              !normalizedTargetBody.isEmpty,
              windowSeconds >= 0 else {
            return false
        }

        let inputHandleKeys = Self.participantMatchKeys(from: participantHandles)
        let confirmedEpoch = sentAt.timeIntervalSince1970

        return try database.write(operation: "upgrade_handoff_message") { db in
            guard try Self.loadConversation(db: db, conversationID: trimmedConfirmedConvID) != nil else {
                return false
            }

            let querySQL = """
            SELECT
                m.message_id, m.conversation_id, m.provider_message_id, m.source_tier, m.direction,
                m.sender_handle, m.body_plain, m.body_html_ref, m.sent_at, m.send_state
            FROM archive_messages m
            INNER JOIN archive_conversations c ON c.conversation_id = m.conversation_id
            WHERE m.direction = 'outbound_handoff_unconfirmed'
              AND lower(c.app_id) = lower(?)
              AND ABS(m.sent_at - ?) <= ?
            ORDER BY ABS(m.sent_at - ?) ASC, m.sent_at DESC, m.message_id ASC
            """
            let stmt = try ArchiveDatabase.prepare(db, sql: querySQL, operation: "find_handoff_candidates")
            defer { sqlite3_finalize(stmt) }
            ArchiveDatabase.bindText(stmt, index: 1, value: trimmedAppID)
            sqlite3_bind_double(stmt, 2, confirmedEpoch)
            sqlite3_bind_double(stmt, 3, windowSeconds)
            sqlite3_bind_double(stmt, 4, confirmedEpoch)

            var bodyMatchedCandidates: [ArchiveMessage] = []
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    let candidate = Self.decodeMessageRow(stmt, offset: 0)
                    if Self.normalizeHandoffBody(candidate.bodyPlain) == normalizedTargetBody {
                        bodyMatchedCandidates.append(candidate)
                    }
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    throw ArchiveDatabaseError.stepFailed(
                        operation: "find_handoff_candidates",
                        sqliteCode: sqlite3_errcode(db),
                        extendedCode: sqlite3_extended_errcode(db)
                    )
                }
            }

            guard !bodyMatchedCandidates.isEmpty else {
                return false
            }

            let candidateConvIDs = Array(Set(bodyMatchedCandidates.map(\.conversationID)))
            let participantsByConv = try Self.loadParticipantsByConversation(db: db, conversationIDs: candidateConvIDs)

            var matched: ArchiveMessage?
            for candidate in bodyMatchedCandidates {
                if candidate.conversationID == trimmedConfirmedConvID {
                    matched = candidate
                    break
                }
                if !inputHandleKeys.isEmpty {
                    let storedHandles = (participantsByConv[candidate.conversationID] ?? []).map(\.normalizedHandle)
                    let storedKeys = Self.participantMatchKeys(from: storedHandles)
                    if !storedKeys.isDisjoint(with: inputHandleKeys) {
                        matched = candidate
                        break
                    }
                }
            }

            guard let matched else {
                return false
            }

            let oldConversationID = matched.conversationID

            // Handle UNIQUE (conversation_id, provider_message_id) cleanly if canonical row already exists.
            if let existingCanonical = try Self.loadMessage(
                db: db,
                conversationID: trimmedConfirmedConvID,
                providerMessageID: trimmedProviderMessageID
            ), existingCanonical.messageID != matched.messageID {
                let existingLinks = try Self.loadObservationLinks(db: db, archiveMessageID: matched.messageID)
                for link in existingLinks {
                    let migrated = ObservationArchiveLink(
                        observationID: link.observationID,
                        archiveMessageID: existingCanonical.messageID,
                        conversationID: trimmedConfirmedConvID,
                        matchMethod: link.matchMethod,
                        confidence: link.confidence
                    )
                    try Self.upsertObservationLinkPreservingMaxConfidenceInTx(db: db, link: migrated)
                }

                let deleteSQL = "DELETE FROM archive_messages WHERE message_id = ?"
                let deleteStmt = try ArchiveDatabase.prepare(db, sql: deleteSQL, operation: "delete_superseded_handoff")
                defer { sqlite3_finalize(deleteStmt) }
                ArchiveDatabase.bindText(deleteStmt, index: 1, value: matched.messageID)
                try ArchiveDatabase.stepDone(db, statement: deleteStmt, operation: "delete_superseded_handoff")

                try Self.bumpConversationLastMessageAtInTx(
                    db: db,
                    conversationID: trimmedConfirmedConvID,
                    epoch: max(confirmedEpoch, existingCanonical.sentAt.timeIntervalSince1970)
                )
            } else {
                let updateMsgSQL = """
                UPDATE archive_messages
                SET conversation_id = ?,
                    provider_message_id = ?,
                    direction = 'outbound',
                    send_state = 'synced',
                    source_tier = 'local_bridge',
                    sent_at = ?
                WHERE message_id = ?
                """
                let updateMsgStmt = try ArchiveDatabase.prepare(db, sql: updateMsgSQL, operation: "upgrade_handoff_row")
                defer { sqlite3_finalize(updateMsgStmt) }
                ArchiveDatabase.bindText(updateMsgStmt, index: 1, value: trimmedConfirmedConvID)
                ArchiveDatabase.bindText(updateMsgStmt, index: 2, value: trimmedProviderMessageID)
                sqlite3_bind_double(updateMsgStmt, 3, confirmedEpoch)
                ArchiveDatabase.bindText(updateMsgStmt, index: 4, value: matched.messageID)
                try ArchiveDatabase.stepDone(db, statement: updateMsgStmt, operation: "upgrade_handoff_row")

                let updateLinksSQL = """
                UPDATE observation_archive_links
                SET conversation_id = ?
                WHERE archive_message_id = ?
                """
                let updateLinksStmt = try ArchiveDatabase.prepare(db, sql: updateLinksSQL, operation: "repoint_handoff_links")
                defer { sqlite3_finalize(updateLinksStmt) }
                ArchiveDatabase.bindText(updateLinksStmt, index: 1, value: trimmedConfirmedConvID)
                ArchiveDatabase.bindText(updateLinksStmt, index: 2, value: matched.messageID)
                try ArchiveDatabase.stepDone(db, statement: updateLinksStmt, operation: "repoint_handoff_links")

                try Self.bumpConversationLastMessageAtInTx(
                    db: db,
                    conversationID: trimmedConfirmedConvID,
                    epoch: confirmedEpoch
                )
            }

            // Safely remove now-empty synthetic `handoff::` conversation so no orphan stub remains.
            if oldConversationID != trimmedConfirmedConvID && oldConversationID.hasPrefix("handoff::") {
                try Self.cleanupEmptySyntheticHandoffConversationInTx(db: db, conversationID: oldConversationID)
            }

            return true
        }
    }

    // MARK: - Private Transaction & Query Helpers

    private static func loadAccount(db: OpaquePointer, accountID: String) throws -> ConnectorAccount? {
        let sql = """
        SELECT account_id, provider_id, account_handle, enabled_capabilities, last_sync_at, last_error_code
        FROM connector_accounts
        WHERE account_id = ?
        LIMIT 1
        """
        let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "load_account")
        defer { sqlite3_finalize(stmt) }
        ArchiveDatabase.bindText(stmt, index: 1, value: accountID)
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW {
            return decodeAccountRow(stmt)
        } else if rc == SQLITE_DONE {
            return nil
        } else {
            throw ArchiveDatabaseError.stepFailed(
                operation: "load_account",
                sqliteCode: sqlite3_errcode(db),
                extendedCode: sqlite3_extended_errcode(db)
            )
        }
    }

    private static func upsertObservationLinkInTx(db: OpaquePointer, link: ObservationArchiveLink) throws {
        guard !link.archiveMessageID.isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "archive_message_id")
        }
        guard !link.conversationID.isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "conversation_id")
        }
        guard !link.matchMethod.rawValue.isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "match_method")
        }
        let sql = """
        INSERT INTO observation_archive_links (
            observation_id, archive_message_id, conversation_id, match_method, confidence
        ) VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(observation_id, archive_message_id) DO UPDATE SET
            conversation_id = excluded.conversation_id,
            match_method = excluded.match_method,
            confidence = excluded.confidence
        """
        let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "upsert_observation_link")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, link.observationID)
        ArchiveDatabase.bindText(stmt, index: 2, value: link.archiveMessageID)
        ArchiveDatabase.bindText(stmt, index: 3, value: link.conversationID)
        ArchiveDatabase.bindText(stmt, index: 4, value: link.matchMethod.rawValue)
        sqlite3_bind_double(stmt, 5, link.confidence.score)
        try ArchiveDatabase.stepDone(db, statement: stmt, operation: "upsert_observation_link")
    }

    private static func updateAccountSyncStateInTx(
        db: OpaquePointer,
        accountID: String,
        lastSyncAt: Date?,
        lastErrorCode: ConnectorErrorCode?
    ) throws {
        let sql = """
        UPDATE connector_accounts
        SET last_sync_at = ?, last_error_code = ?
        WHERE account_id = ?
        """
        let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "update_account_sync_state")
        defer { sqlite3_finalize(stmt) }
        ArchiveDatabase.bindDouble(stmt, index: 1, value: lastSyncAt?.timeIntervalSince1970)
        ArchiveDatabase.bindText(stmt, index: 2, value: lastErrorCode?.rawValue)
        ArchiveDatabase.bindText(stmt, index: 3, value: accountID)
        try ArchiveDatabase.stepDone(db, statement: stmt, operation: "update_account_sync_state")
    }

    private static func upsertConversationInTx(db: OpaquePointer, conversation: ArchiveConversation) throws {
        guard !conversation.conversationID.isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "conversation_id")
        }
        guard !conversation.accountID.isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "account_id")
        }
        guard !conversation.appID.isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "app_id")
        }
        guard !conversation.providerThreadID.isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "provider_thread_id")
        }

        let sql = """
        INSERT INTO archive_conversations (
            conversation_id, account_id, app_id, provider_thread_id, subject, last_message_at, is_group
        ) VALUES (?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(conversation_id) DO UPDATE SET
            account_id = excluded.account_id,
            app_id = excluded.app_id,
            provider_thread_id = excluded.provider_thread_id,
            subject = excluded.subject,
            last_message_at = MAX(archive_conversations.last_message_at, excluded.last_message_at),
            is_group = excluded.is_group
        """
        let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "upsert_conversation")
        defer { sqlite3_finalize(stmt) }
        ArchiveDatabase.bindText(stmt, index: 1, value: conversation.conversationID)
        ArchiveDatabase.bindText(stmt, index: 2, value: conversation.accountID)
        ArchiveDatabase.bindText(stmt, index: 3, value: conversation.appID)
        ArchiveDatabase.bindText(stmt, index: 4, value: conversation.providerThreadID)
        ArchiveDatabase.bindText(stmt, index: 5, value: conversation.subject)
        sqlite3_bind_double(stmt, 6, conversation.lastMessageAt.timeIntervalSince1970)
        sqlite3_bind_int(stmt, 7, conversation.isGroup ? 1 : 0)
        try ArchiveDatabase.stepDone(db, statement: stmt, operation: "upsert_conversation")
    }

    private static func upsertMessagesInTx(db: OpaquePointer, messages: [ArchiveMessage]) throws {
        let sql = """
        INSERT INTO archive_messages (
            message_id, conversation_id, provider_message_id, source_tier, direction,
            sender_handle, body_plain, body_html_ref, sent_at, send_state
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(conversation_id, provider_message_id) DO UPDATE SET
            source_tier = excluded.source_tier,
            direction = excluded.direction,
            sender_handle = excluded.sender_handle,
            body_plain = excluded.body_plain,
            body_html_ref = excluded.body_html_ref,
            sent_at = excluded.sent_at,
            send_state = excluded.send_state
        """
        let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "upsert_messages")
        defer { sqlite3_finalize(stmt) }

        var maxTimestampByConversation: [String: Double] = [:]

        for message in messages {
            guard !message.messageID.isEmpty else {
                throw ArchiveDatabaseError.invalidArgument(field: "message_id")
            }
            guard !message.conversationID.isEmpty else {
                throw ArchiveDatabaseError.invalidArgument(field: "conversation_id")
            }
            guard !message.providerMessageID.isEmpty else {
                throw ArchiveDatabaseError.invalidArgument(field: "provider_message_id")
            }

            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            ArchiveDatabase.bindText(stmt, index: 1, value: message.messageID)
            ArchiveDatabase.bindText(stmt, index: 2, value: message.conversationID)
            ArchiveDatabase.bindText(stmt, index: 3, value: message.providerMessageID)
            ArchiveDatabase.bindText(stmt, index: 4, value: message.sourceTier.rawValue)
            ArchiveDatabase.bindText(stmt, index: 5, value: message.direction.rawValue)
            ArchiveDatabase.bindText(stmt, index: 6, value: message.senderHandle)
            ArchiveDatabase.bindText(stmt, index: 7, value: message.bodyPlain)
            ArchiveDatabase.bindText(stmt, index: 8, value: message.bodyHTMLRef)
            let sentEpoch = message.sentAt.timeIntervalSince1970
            sqlite3_bind_double(stmt, 9, sentEpoch)
            ArchiveDatabase.bindText(stmt, index: 10, value: message.sendState.rawValue)
            try ArchiveDatabase.stepDone(db, statement: stmt, operation: "upsert_messages")

            if let existing = maxTimestampByConversation[message.conversationID] {
                if sentEpoch > existing {
                    maxTimestampByConversation[message.conversationID] = sentEpoch
                }
            } else {
                maxTimestampByConversation[message.conversationID] = sentEpoch
            }
        }

        if !maxTimestampByConversation.isEmpty {
            let updateSQL = """
            UPDATE archive_conversations
            SET last_message_at = MAX(last_message_at, ?)
            WHERE conversation_id = ?
            """
            let updateStmt = try ArchiveDatabase.prepare(db, sql: updateSQL, operation: "bump_conversation_last_message_at")
            defer { sqlite3_finalize(updateStmt) }
            for (convID, epoch) in maxTimestampByConversation {
                sqlite3_reset(updateStmt)
                sqlite3_clear_bindings(updateStmt)
                sqlite3_bind_double(updateStmt, 1, epoch)
                ArchiveDatabase.bindText(updateStmt, index: 2, value: convID)
                try ArchiveDatabase.stepDone(db, statement: updateStmt, operation: "bump_conversation_last_message_at")
            }
        }
    }

    private static func upsertParticipantsInTx(db: OpaquePointer, participants: [ArchiveParticipant]) throws {
        let sql = """
        INSERT INTO archive_participants (conversation_id, normalized_handle, display_name)
        VALUES (?, ?, ?)
        ON CONFLICT(conversation_id, normalized_handle) DO UPDATE SET
            display_name = CASE
                WHEN length(excluded.display_name) > 0 THEN excluded.display_name
                ELSE archive_participants.display_name
            END
        """
        let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "upsert_participants")
        defer { sqlite3_finalize(stmt) }

        for participant in participants {
            let normalizedHandle = ArchiveHandleNormalizer.normalize(participant.normalizedHandle)
            guard !participant.conversationID.isEmpty else {
                throw ArchiveDatabaseError.invalidArgument(field: "conversation_id")
            }
            guard !normalizedHandle.isEmpty else {
                throw ArchiveDatabaseError.invalidArgument(field: "normalized_handle")
            }
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            ArchiveDatabase.bindText(stmt, index: 1, value: participant.conversationID)
            ArchiveDatabase.bindText(stmt, index: 2, value: normalizedHandle)
            ArchiveDatabase.bindText(stmt, index: 3, value: participant.displayName)
            try ArchiveDatabase.stepDone(db, statement: stmt, operation: "upsert_participants")
        }
    }

    private static func upsertCursorInTx(db: OpaquePointer, cursor: ConnectorCursor) throws {
        guard !cursor.accountID.isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "account_id")
        }
        guard !cursor.scope.isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "scope")
        }
        let sql = """
        INSERT INTO connector_cursors (account_id, scope, cursor_token, updated_at)
        VALUES (?, ?, ?, ?)
        ON CONFLICT(account_id, scope) DO UPDATE SET
            cursor_token = excluded.cursor_token,
            updated_at = excluded.updated_at
        """
        let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "upsert_cursor")
        defer { sqlite3_finalize(stmt) }
        ArchiveDatabase.bindText(stmt, index: 1, value: cursor.accountID)
        ArchiveDatabase.bindText(stmt, index: 2, value: cursor.scope)
        ArchiveDatabase.bindText(stmt, index: 3, value: cursor.cursorToken)
        sqlite3_bind_double(stmt, 4, cursor.updatedAt.timeIntervalSince1970)
        try ArchiveDatabase.stepDone(db, statement: stmt, operation: "upsert_cursor")
    }

    private static func loadConversation(db: OpaquePointer, conversationID: String) throws -> ArchiveConversation? {
        let sql = """
        SELECT conversation_id, account_id, app_id, provider_thread_id, subject, last_message_at, is_group
        FROM archive_conversations
        WHERE conversation_id = ?
        LIMIT 1
        """
        let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "load_conversation")
        defer { sqlite3_finalize(stmt) }
        ArchiveDatabase.bindText(stmt, index: 1, value: conversationID)
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW {
            return decodeConversationRow(stmt)
        } else if rc == SQLITE_DONE {
            return nil
        } else {
            throw ArchiveDatabaseError.stepFailed(
                operation: "load_conversation",
                sqliteCode: sqlite3_errcode(db),
                extendedCode: sqlite3_extended_errcode(db)
            )
        }
    }

    private static func loadMessages(db: OpaquePointer, conversationID: String, limit: Int) throws -> [ArchiveMessage] {
        let clampedLimit = max(1, min(limit, 1000))
        let sql = """
        SELECT
            message_id, conversation_id, provider_message_id, source_tier, direction,
            sender_handle, body_plain, body_html_ref, sent_at, send_state
        FROM (
            SELECT
                message_id, conversation_id, provider_message_id, source_tier, direction,
                sender_handle, body_plain, body_html_ref, sent_at, send_state
            FROM archive_messages
            WHERE conversation_id = ?
            ORDER BY sent_at DESC, message_id DESC
            LIMIT ?
        )
        ORDER BY sent_at ASC, message_id ASC
        """
        let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "load_messages")
        defer { sqlite3_finalize(stmt) }
        ArchiveDatabase.bindText(stmt, index: 1, value: conversationID)
        sqlite3_bind_int(stmt, 2, Int32(clampedLimit))

        var messages: [ArchiveMessage] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                messages.append(decodeMessageRow(stmt, offset: 0))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw ArchiveDatabaseError.stepFailed(
                    operation: "load_messages",
                    sqliteCode: sqlite3_errcode(db),
                    extendedCode: sqlite3_extended_errcode(db)
                )
            }
        }
        return messages
    }

    private static func loadParticipantsByConversation(
        db: OpaquePointer,
        conversationIDs: [String]
    ) throws -> [String: [ArchiveParticipant]] {
        let uniqueIDs = Array(Set(conversationIDs)).sorted()
        guard !uniqueIDs.isEmpty else { return [:] }
        let placeholders = Array(repeating: "?", count: uniqueIDs.count).joined(separator: ", ")
        let sql = """
        SELECT conversation_id, normalized_handle, display_name
        FROM archive_participants
        WHERE conversation_id IN (\(placeholders))
        ORDER BY conversation_id ASC, normalized_handle ASC
        """
        let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "load_participants")
        defer { sqlite3_finalize(stmt) }
        for (offset, id) in uniqueIDs.enumerated() {
            ArchiveDatabase.bindText(stmt, index: Int32(offset + 1), value: id)
        }

        var map: [String: [ArchiveParticipant]] = [:]
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                let convID = ArchiveDatabase.columnText(stmt, index: 0)
                let handle = ArchiveDatabase.columnText(stmt, index: 1)
                let displayName = ArchiveDatabase.columnText(stmt, index: 2)
                map[convID, default: []].append(
                    ArchiveParticipant(conversationID: convID, normalizedHandle: handle, displayName: displayName)
                )
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw ArchiveDatabaseError.stepFailed(
                    operation: "load_participants",
                    sqliteCode: sqlite3_errcode(db),
                    extendedCode: sqlite3_extended_errcode(db)
                )
            }
        }
        return map
    }

    // MARK: - Row Decoders

    private func encodeCapabilities(_ capabilities: [ConnectorCapability]) throws -> String {
        let rawValues = capabilities.map(\.rawValue)
        let data = try JSONEncoder().encode(rawValues)
        return String(data: data, encoding: .utf8) ?? "[]"
    }

    private static func decodeCapabilities(_ json: String) -> [ConnectorCapability] {
        guard let data = json.data(using: .utf8),
              let raw = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return raw.compactMap(ConnectorCapability.init(rawValue:))
    }

    private static func decodeAccountRow(_ stmt: OpaquePointer) -> ConnectorAccount {
        let accountID = ArchiveDatabase.columnText(stmt, index: 0)
        let providerID = ArchiveDatabase.columnText(stmt, index: 1)
        let accountHandle = ArchiveDatabase.columnText(stmt, index: 2)
        let capabilities = decodeCapabilities(ArchiveDatabase.columnText(stmt, index: 3))
        let lastSyncAt = ArchiveDatabase.columnOptionalDouble(stmt, index: 4).map { Date(timeIntervalSince1970: $0) }
        let lastErrorCode = ArchiveDatabase.columnOptionalText(stmt, index: 5).flatMap(ConnectorErrorCode.init(rawValue:))
        return ConnectorAccount(
            accountID: accountID,
            providerID: providerID,
            accountHandle: accountHandle,
            enabledCapabilities: capabilities,
            lastSyncAt: lastSyncAt,
            lastErrorCode: lastErrorCode
        )
    }

    private static func decodeConversationRow(_ stmt: OpaquePointer, offset: Int32 = 0) -> ArchiveConversation {
        ArchiveConversation(
            conversationID: ArchiveDatabase.columnText(stmt, index: offset + 0),
            accountID: ArchiveDatabase.columnText(stmt, index: offset + 1),
            appID: ArchiveDatabase.columnText(stmt, index: offset + 2),
            providerThreadID: ArchiveDatabase.columnText(stmt, index: offset + 3),
            subject: ArchiveDatabase.columnText(stmt, index: offset + 4),
            lastMessageAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, offset + 5)),
            isGroup: sqlite3_column_int(stmt, offset + 6) != 0
        )
    }

    private static func decodeMessageRow(_ stmt: OpaquePointer, offset: Int32 = 0) -> ArchiveMessage {
        let tier = ArchiveSourceTier(rawValue: ArchiveDatabase.columnText(stmt, index: offset + 3)) ?? .officialAPI
        let direction = ArchiveMessageDirection(rawValue: ArchiveDatabase.columnText(stmt, index: offset + 4)) ?? .inbound
        let sendState = ArchiveSendState(rawValue: ArchiveDatabase.columnText(stmt, index: offset + 9)) ?? .synced
        return ArchiveMessage(
            messageID: ArchiveDatabase.columnText(stmt, index: offset + 0),
            conversationID: ArchiveDatabase.columnText(stmt, index: offset + 1),
            providerMessageID: ArchiveDatabase.columnText(stmt, index: offset + 2),
            sourceTier: tier,
            direction: direction,
            senderHandle: ArchiveDatabase.columnText(stmt, index: offset + 5),
            bodyPlain: ArchiveDatabase.columnText(stmt, index: offset + 6),
            bodyHTMLRef: ArchiveDatabase.columnOptionalText(stmt, index: offset + 7),
            sentAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, offset + 8)),
            sendState: sendState
        )
    }

    private static func decodeLinkRow(_ stmt: OpaquePointer) -> ObservationArchiveLink {
        ObservationArchiveLink(
            observationID: sqlite3_column_int64(stmt, 0),
            archiveMessageID: ArchiveDatabase.columnText(stmt, index: 1),
            conversationID: ArchiveDatabase.columnText(stmt, index: 2),
            matchMethod: ArchiveLinkMatchMethod(rawValue: ArchiveDatabase.columnText(stmt, index: 3)),
            confidence: ArchiveLinkConfidence(sqlite3_column_double(stmt, 4))
        )
    }

    private static func optimisticMessageID(forClientIdempotencyKey key: String) -> String {
        "outbox::\(key)"
    }

    private static func bumpConversationLastMessageAtInTx(
        db: OpaquePointer,
        conversationID: String,
        epoch: Double
    ) throws {
        let sql = """
        UPDATE archive_conversations
        SET last_message_at = MAX(last_message_at, ?)
        WHERE conversation_id = ?
        """
        let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "bump_conversation_last_message_at")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, epoch)
        ArchiveDatabase.bindText(stmt, index: 2, value: conversationID)
        try ArchiveDatabase.stepDone(db, statement: stmt, operation: "bump_conversation_last_message_at")
    }

    private static func ensureHandoffAccountExistsInTx(
        db: OpaquePointer,
        accountID: String,
        providerID: String
    ) throws {
        let existsSQL = "SELECT 1 FROM connector_accounts WHERE account_id = ? LIMIT 1"
        let existsStmt = try ArchiveDatabase.prepare(db, sql: existsSQL, operation: "check_handoff_account")
        defer { sqlite3_finalize(existsStmt) }
        ArchiveDatabase.bindText(existsStmt, index: 1, value: accountID)
        let rc = sqlite3_step(existsStmt)
        if rc == SQLITE_ROW {
            return
        }
        guard rc == SQLITE_DONE else {
            throw ArchiveDatabaseError.stepFailed(
                operation: "check_handoff_account",
                sqliteCode: sqlite3_errcode(db),
                extendedCode: sqlite3_extended_errcode(db)
            )
        }

        let insertSQL = """
        INSERT INTO connector_accounts (
            account_id, provider_id, account_handle, enabled_capabilities, last_sync_at, last_error_code
        ) VALUES (?, ?, ?, ?, NULL, NULL)
        """
        let insertStmt = try ArchiveDatabase.prepare(db, sql: insertSQL, operation: "insert_handoff_account")
        defer { sqlite3_finalize(insertStmt) }
        ArchiveDatabase.bindText(insertStmt, index: 1, value: accountID)
        ArchiveDatabase.bindText(insertStmt, index: 2, value: providerID)
        ArchiveDatabase.bindText(insertStmt, index: 3, value: "local:\(accountID)")
        ArchiveDatabase.bindText(insertStmt, index: 4, value: "[\"handoff_reply\"]")
        try ArchiveDatabase.stepDone(db, statement: insertStmt, operation: "insert_handoff_account")
    }

    private static func loadMessage(db: OpaquePointer, messageID: String) throws -> ArchiveMessage? {
        let sql = """
        SELECT
            message_id, conversation_id, provider_message_id, source_tier, direction,
            sender_handle, body_plain, body_html_ref, sent_at, send_state
        FROM archive_messages
        WHERE message_id = ?
        LIMIT 1
        """
        let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "load_message_by_id")
        defer { sqlite3_finalize(stmt) }
        ArchiveDatabase.bindText(stmt, index: 1, value: messageID)
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW {
            return decodeMessageRow(stmt, offset: 0)
        } else if rc == SQLITE_DONE {
            return nil
        } else {
            throw ArchiveDatabaseError.stepFailed(
                operation: "load_message_by_id",
                sqliteCode: sqlite3_errcode(db),
                extendedCode: sqlite3_extended_errcode(db)
            )
        }
    }

    private static func loadMessage(
        db: OpaquePointer,
        conversationID: String,
        providerMessageID: String
    ) throws -> ArchiveMessage? {
        let sql = """
        SELECT
            message_id, conversation_id, provider_message_id, source_tier, direction,
            sender_handle, body_plain, body_html_ref, sent_at, send_state
        FROM archive_messages
        WHERE conversation_id = ? AND provider_message_id = ?
        LIMIT 1
        """
        let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "load_message_by_provider_id")
        defer { sqlite3_finalize(stmt) }
        ArchiveDatabase.bindText(stmt, index: 1, value: conversationID)
        ArchiveDatabase.bindText(stmt, index: 2, value: providerMessageID)
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW {
            return decodeMessageRow(stmt, offset: 0)
        } else if rc == SQLITE_DONE {
            return nil
        } else {
            throw ArchiveDatabaseError.stepFailed(
                operation: "load_message_by_provider_id",
                sqliteCode: sqlite3_errcode(db),
                extendedCode: sqlite3_extended_errcode(db)
            )
        }
    }

    private static func loadOutboxEntry(db: OpaquePointer, clientIdempotencyKey: String) throws -> ReplyOutboxEntry? {
        let sql = """
        SELECT
            client_idempotency_key, message_id, conversation_id, account_id,
            provider_id, retry_count, last_error_code, created_at, updated_at
        FROM reply_outbox
        WHERE client_idempotency_key = ?
        LIMIT 1
        """
        let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "load_outbox_entry")
        defer { sqlite3_finalize(stmt) }
        ArchiveDatabase.bindText(stmt, index: 1, value: clientIdempotencyKey)
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW {
            return decodeOutboxEntryRow(stmt)
        } else if rc == SQLITE_DONE {
            return nil
        } else {
            throw ArchiveDatabaseError.stepFailed(
                operation: "load_outbox_entry",
                sqliteCode: sqlite3_errcode(db),
                extendedCode: sqlite3_extended_errcode(db)
            )
        }
    }

    private static func decodeWritingStyleProfileRow(_ stmt: OpaquePointer) -> WritingStyleProfile {
        WritingStyleProfile(
            scopeKey: ArchiveDatabase.columnText(stmt, index: 0),
            styleNotes: ArchiveDatabase.columnText(stmt, index: 1),
            updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2))
        )
    }

    private static func decodeOutboxEntryRow(_ stmt: OpaquePointer) -> ReplyOutboxEntry {
        let errorCode = ArchiveDatabase.columnOptionalText(stmt, index: 6)
            .flatMap(ConnectorErrorCode.init(rawValue:))
        return ReplyOutboxEntry(
            clientIdempotencyKey: ArchiveDatabase.columnText(stmt, index: 0),
            messageID: ArchiveDatabase.columnText(stmt, index: 1),
            conversationID: ArchiveDatabase.columnText(stmt, index: 2),
            accountID: ArchiveDatabase.columnOptionalText(stmt, index: 3),
            providerID: ArchiveDatabase.columnText(stmt, index: 4),
            retryCount: Int(sqlite3_column_int(stmt, 5)),
            lastErrorCode: errorCode,
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 7)),
            updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 8))
        )
    }

    private static func normalizeHandoffBody(_ body: String) -> String {
        body
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func participantMatchKeys(from handles: [String]) -> Set<String> {
        var keys = Set<String>()
        for raw in handles {
            let normalized = ArchiveHandleNormalizer.normalize(raw)
            guard !normalized.isEmpty else { continue }
            keys.insert(normalized)
            if let colonIdx = normalized.firstIndex(of: ":") {
                var bare = String(normalized[normalized.index(after: colonIdx)...])
                if bare.hasPrefix("@") {
                    bare.removeFirst()
                }
                if !bare.isEmpty {
                    keys.insert(bare)
                }
            } else if normalized.hasPrefix("@") {
                let bare = String(normalized.dropFirst())
                if !bare.isEmpty {
                    keys.insert(bare)
                }
            }
        }
        return keys
    }

    private static func loadObservationLinks(
        db: OpaquePointer,
        archiveMessageID: String
    ) throws -> [ObservationArchiveLink] {
        let sql = """
        SELECT observation_id, archive_message_id, conversation_id, match_method, confidence
        FROM observation_archive_links
        WHERE archive_message_id = ?
        ORDER BY observation_id ASC
        """
        let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "load_links_by_message")
        defer { sqlite3_finalize(stmt) }
        ArchiveDatabase.bindText(stmt, index: 1, value: archiveMessageID)

        var links: [ObservationArchiveLink] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                links.append(decodeLinkRow(stmt))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw ArchiveDatabaseError.stepFailed(
                    operation: "load_links_by_message",
                    sqliteCode: sqlite3_errcode(db),
                    extendedCode: sqlite3_extended_errcode(db)
                )
            }
        }
        return links
    }

    private static func upsertObservationLinkPreservingMaxConfidenceInTx(
        db: OpaquePointer,
        link: ObservationArchiveLink
    ) throws {
        let sql = """
        INSERT INTO observation_archive_links (
            observation_id, archive_message_id, conversation_id, match_method, confidence
        ) VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(observation_id, archive_message_id) DO UPDATE SET
            conversation_id = excluded.conversation_id,
            confidence = MAX(observation_archive_links.confidence, excluded.confidence)
        """
        let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "migrate_observation_link")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, link.observationID)
        ArchiveDatabase.bindText(stmt, index: 2, value: link.archiveMessageID)
        ArchiveDatabase.bindText(stmt, index: 3, value: link.conversationID)
        ArchiveDatabase.bindText(stmt, index: 4, value: link.matchMethod.rawValue)
        sqlite3_bind_double(stmt, 5, link.confidence.score)
        try ArchiveDatabase.stepDone(db, statement: stmt, operation: "migrate_observation_link")
    }

    private static func cleanupEmptySyntheticHandoffConversationInTx(
        db: OpaquePointer,
        conversationID: String
    ) throws {
        let countSQL = """
        SELECT
            (SELECT COUNT(*) FROM archive_messages WHERE conversation_id = ?) +
            (SELECT COUNT(*) FROM observation_archive_links WHERE conversation_id = ?)
        """
        let countStmt = try ArchiveDatabase.prepare(db, sql: countSQL, operation: "count_synthetic_handoff_refs")
        defer { sqlite3_finalize(countStmt) }
        ArchiveDatabase.bindText(countStmt, index: 1, value: conversationID)
        ArchiveDatabase.bindText(countStmt, index: 2, value: conversationID)
        let rc = sqlite3_step(countStmt)
        guard rc == SQLITE_ROW else {
            throw ArchiveDatabaseError.stepFailed(
                operation: "count_synthetic_handoff_refs",
                sqliteCode: sqlite3_errcode(db),
                extendedCode: sqlite3_extended_errcode(db)
            )
        }
        let remaining = sqlite3_column_int64(countStmt, 0)
        guard remaining == 0 else { return }

        let deleteSQL = "DELETE FROM archive_conversations WHERE conversation_id = ?"
        let deleteStmt = try ArchiveDatabase.prepare(db, sql: deleteSQL, operation: "delete_empty_synthetic_handoff")
        defer { sqlite3_finalize(deleteStmt) }
        ArchiveDatabase.bindText(deleteStmt, index: 1, value: conversationID)
        try ArchiveDatabase.stepDone(db, statement: deleteStmt, operation: "delete_empty_synthetic_handoff")
    }
}
