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
        guard !link.archiveMessageID.isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "archive_message_id")
        }
        guard !link.conversationID.isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "conversation_id")
        }
        guard !link.matchMethod.rawValue.isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "match_method")
        }

        try database.write(operation: "upsert_observation_link") { db in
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

    // MARK: - Private Transaction & Query Helpers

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
}
