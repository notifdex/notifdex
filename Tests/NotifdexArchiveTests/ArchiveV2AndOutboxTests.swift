import XCTest
import Foundation
import CSQLite
@testable import NotifdexArchive

final class ArchiveV2AndOutboxTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-archive-v2-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private func makeTempDBPath(_ name: String) -> String {
        tempDir.appendingPathComponent(name).path
    }

    private func seedAccountAndConversation(in store: ArchiveStore) throws -> (ConnectorAccount, ArchiveConversation) {
        let account = ConnectorAccount(
            accountID: "acct-gh-reply",
            providerID: "github",
            accountHandle: "github:octocat",
            enabledCapabilities: [.historyRead, .threadHydration, .nativeReply]
        )
        try store.upsertAccount(account)

        let conversation = ArchiveConversation(
            conversationID: "acct-gh-reply::github:notifdex/notifdex#347",
            accountID: account.accountID,
            appID: "GitHub",
            providerThreadID: "github:notifdex/notifdex#347",
            subject: "In-app replies",
            lastMessageAt: Date(timeIntervalSince1970: 1_766_000_000),
            isGroup: false
        )
        try store.upsertConversation(conversation)
        return (account, conversation)
    }

    // MARK: - 1. Fresh v2 Schema & v1 -> v2 In-Place Migration

    func testFreshDatabaseInitializesToSchemaVersion2() throws {
        let dbPath = makeTempDBPath("fresh-v2.sqlite")
        let store = try ArchiveStore(path: dbPath)
        defer { store.close() }

        XCTAssertEqual(ArchiveMigrations.currentSchemaVersion, 2)
        XCTAssertEqual(try store.schemaVersion(), 2)
        XCTAssertTrue(try store.listWritingStyleProfiles().isEmpty)
        XCTAssertTrue(try store.listPendingOutboxEntries().isEmpty)
    }

    func testV1ToV2MigrationPreservesExistingRowsAndIsIdempotent() throws {
        let dbPath = makeTempDBPath("v1-upgrade.sqlite")

        // Build a genuine v1 SQLite database with pre-existing rows across all v1 tables.
        var rawDB: OpaquePointer?
        XCTAssertEqual(
            sqlite3_open_v2(dbPath, &rawDB, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil),
            SQLITE_OK
        )
        let db = try XCTUnwrap(rawDB)

        let v1SetupSQL = """
        PRAGMA foreign_keys = ON;
        CREATE TABLE connector_accounts (
            account_id TEXT PRIMARY KEY CHECK (length(account_id) > 0),
            provider_id TEXT NOT NULL CHECK (length(provider_id) > 0),
            account_handle TEXT NOT NULL CHECK (length(account_handle) > 0),
            enabled_capabilities TEXT NOT NULL DEFAULT '[]',
            last_sync_at REAL,
            last_error_code TEXT,
            UNIQUE (provider_id, account_handle)
        );
        CREATE TABLE archive_conversations (
            conversation_id TEXT PRIMARY KEY CHECK (length(conversation_id) > 0),
            account_id TEXT NOT NULL REFERENCES connector_accounts(account_id) ON DELETE CASCADE,
            app_id TEXT NOT NULL CHECK (length(app_id) > 0),
            provider_thread_id TEXT NOT NULL CHECK (length(provider_thread_id) > 0),
            subject TEXT NOT NULL DEFAULT '',
            last_message_at REAL NOT NULL DEFAULT 0,
            is_group INTEGER NOT NULL DEFAULT 0 CHECK (is_group IN (0, 1)),
            UNIQUE (account_id, provider_thread_id)
        );
        CREATE TABLE archive_messages (
            message_id TEXT PRIMARY KEY CHECK (length(message_id) > 0),
            conversation_id TEXT NOT NULL REFERENCES archive_conversations(conversation_id) ON DELETE CASCADE,
            provider_message_id TEXT NOT NULL CHECK (length(provider_message_id) > 0),
            source_tier TEXT NOT NULL CHECK (source_tier IN ('official_api', 'local_bridge', 'notification_observed', 'user_export')),
            direction TEXT NOT NULL CHECK (direction IN ('inbound', 'outbound', 'outbound_handoff_unconfirmed')),
            sender_handle TEXT NOT NULL,
            body_plain TEXT NOT NULL,
            body_html_ref TEXT,
            sent_at REAL NOT NULL,
            send_state TEXT NOT NULL DEFAULT 'synced' CHECK (send_state IN ('synced', 'sending', 'failed')),
            UNIQUE (conversation_id, provider_message_id)
        );
        CREATE TABLE archive_participants (
            conversation_id TEXT NOT NULL REFERENCES archive_conversations(conversation_id) ON DELETE CASCADE,
            normalized_handle TEXT NOT NULL CHECK (length(normalized_handle) > 0),
            display_name TEXT NOT NULL DEFAULT '',
            PRIMARY KEY (conversation_id, normalized_handle)
        );
        CREATE TABLE connector_cursors (
            account_id TEXT NOT NULL REFERENCES connector_accounts(account_id) ON DELETE CASCADE,
            scope TEXT NOT NULL CHECK (length(scope) > 0),
            cursor_token TEXT NOT NULL,
            updated_at REAL NOT NULL,
            PRIMARY KEY (account_id, scope)
        );
        CREATE TABLE observation_archive_links (
            observation_id INTEGER NOT NULL,
            archive_message_id TEXT NOT NULL REFERENCES archive_messages(message_id) ON DELETE CASCADE,
            conversation_id TEXT NOT NULL REFERENCES archive_conversations(conversation_id) ON DELETE CASCADE,
            match_method TEXT NOT NULL CHECK (length(match_method) > 0),
            confidence REAL NOT NULL CHECK (confidence >= 0.0 AND confidence <= 1.0),
            PRIMARY KEY (observation_id, archive_message_id)
        );
        INSERT INTO connector_accounts VALUES ('acct-v1', 'github', 'github:alice', '["history_read"]', 1765000000, NULL);
        INSERT INTO archive_conversations VALUES ('conv-v1', 'acct-v1', 'GitHub', 'github:org/repo#1', 'Legacy v1 thread', 1765000100, 0);
        INSERT INTO archive_messages VALUES ('msg-v1', 'conv-v1', 'issue:1', 'official_api', 'inbound', 'github:bob', 'Preserved v1 body', NULL, 1765000100, 'synced');
        INSERT INTO archive_participants VALUES ('conv-v1', 'github:bob', 'Bob');
        INSERT INTO connector_cursors VALUES ('acct-v1', 'notifications', 'cursor-v1', 1765000100);
        INSERT INTO observation_archive_links VALUES (77, 'msg-v1', 'conv-v1', 'provider_message_id', 1.0);
        PRAGMA user_version = 1;
        """
        XCTAssertEqual(sqlite3_exec(db, v1SetupSQL, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        // Open with ArchiveStore -> automatically migrates v1 -> v2 in place.
        let store = try ArchiveStore(path: dbPath)
        defer { store.close() }

        XCTAssertEqual(try store.schemaVersion(), 2)

        // Verify every v1 row is untouched.
        let account = try XCTUnwrap(try store.account(id: "acct-v1"))
        XCTAssertEqual(account.accountHandle, "github:alice")
        let conv = try XCTUnwrap(try store.conversation(id: "conv-v1"))
        XCTAssertEqual(conv.subject, "Legacy v1 thread")
        let messages = try store.messages(conversationID: "conv-v1")
        XCTAssertEqual(messages.map(\.bodyPlain), ["Preserved v1 body"])
        XCTAssertEqual(try store.participants(conversationID: "conv-v1").map(\.normalizedHandle), ["github:bob"])
        XCTAssertEqual(try store.cursor(accountID: "acct-v1", scope: "notifications")?.cursorToken, "cursor-v1")
        XCTAssertEqual(try store.links(observationID: 77).count, 1)

        // Verify new v2 tables are operational immediately after upgrade.
        let style = WritingStyleProfile(
            scopeKey: WritingStyleProfile.globalScopeKey,
            styleNotes: "Concise and direct.",
            updatedAt: Date(timeIntervalSince1970: 1_766_100_000)
        )
        try store.upsertWritingStyleProfile(style)
        XCTAssertEqual(try store.writingStyleProfile(scopeKey: WritingStyleProfile.globalScopeKey), style)

        // Re-running migrate(database:) at v2 is a clean no-op.
        var reopenRaw: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(dbPath, &reopenRaw, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil), SQLITE_OK)
        defer { if let reopenRaw { sqlite3_close(reopenRaw) } }
        try ArchiveMigrations.migrate(database: try XCTUnwrap(reopenRaw))
        XCTAssertEqual(try store.schemaVersion(), 2)
        XCTAssertEqual(try store.writingStyleProfile(scopeKey: WritingStyleProfile.globalScopeKey), style)
    }

    // MARK: - 2. Writing Style Profiles CRUD

    func testWritingStyleProfilesGlobalAndPerPersonCRUD() throws {
        let store = try ArchiveStore.inMemory()
        defer { store.close() }

        let t0 = Date(timeIntervalSince1970: 1_766_000_000)
        let t1 = Date(timeIntervalSince1970: 1_766_000_060)

        let globalKey = WritingStyleProfile.globalScopeKey
        let personKey = WritingStyleProfile.personScopeKey(personID: "person-42")
        XCTAssertEqual(globalKey, "global")
        XCTAssertEqual(personKey, "person:person-42")
        XCTAssertEqual(WritingStyleProfile.personScopeKey(personID: "person:42"), "person:42")

        let globalProfile = WritingStyleProfile(
            scopeKey: globalKey,
            styleNotes: "Warm, concise, avoid exclamation marks.",
            updatedAt: t0
        )
        let personProfile = WritingStyleProfile(
            scopeKey: personKey,
            styleNotes: "Formal tone, include explicit next steps.",
            updatedAt: t0
        )

        try store.upsertWritingStyleProfile(globalProfile)
        try store.upsertWritingStyleProfile(personProfile)

        XCTAssertEqual(try store.writingStyleProfile(scopeKey: globalKey), globalProfile)
        XCTAssertEqual(try store.writingStyleProfile(scopeKey: personKey), personProfile)
        XCTAssertEqual(try store.listWritingStyleProfiles().map(\.scopeKey), [globalKey, personKey])

        // Update existing profile
        let updatedGlobal = WritingStyleProfile(
            scopeKey: globalKey,
            styleNotes: "Brief and friendly.",
            updatedAt: t1
        )
        try store.upsertWritingStyleProfile(updatedGlobal)
        XCTAssertEqual(try store.writingStyleProfile(scopeKey: globalKey), updatedGlobal)

        // Delete per-person profile; global remains intact
        try store.deleteWritingStyleProfile(scopeKey: personKey)
        XCTAssertNil(try store.writingStyleProfile(scopeKey: personKey))
        XCTAssertEqual(try store.listWritingStyleProfiles(), [updatedGlobal])

        // Reject empty scope key
        XCTAssertThrowsError(try store.upsertWritingStyleProfile(
            WritingStyleProfile(scopeKey: "   ", styleNotes: "invalid", updatedAt: t1)
        )) { error in
            XCTAssertEqual(error as? ArchiveDatabaseError, .invalidArgument(field: "scope_key"))
        }
    }

    // MARK: - 3. Optimistic Reply Outbox Lifecycle & Idempotency

    func testOptimisticReplyIdempotencyAndConfirmLifecycle() throws {
        let store = try ArchiveStore.inMemory()
        defer { store.close() }

        let (account, conv) = try seedAccountAndConversation(in: store)
        let tSend = Date(timeIntervalSince1970: 1_766_000_200)
        let tConfirmed = Date(timeIntervalSince1970: 1_766_000_205)
        let idempotencyKey = "idem-reply-001"

        let first = try store.insertOptimisticReply(
            conversationID: conv.conversationID,
            accountID: account.accountID,
            providerID: account.providerID,
            senderHandle: account.accountHandle,
            bodyPlain: "Looks good, merging shortly.",
            clientIdempotencyKey: idempotencyKey,
            sentAt: tSend
        )
        XCTAssertEqual(first.message.direction, .outbound)
        XCTAssertEqual(first.message.sendState, .sending)
        XCTAssertEqual(first.message.sourceTier, .officialAPI)
        XCTAssertEqual(first.outboxEntry.retryCount, 0)
        XCTAssertNil(first.outboxEntry.lastErrorCode)

        // Calling insertOptimisticReply again with the exact same clientIdempotencyKey must NOT duplicate.
        let duplicateAttempt = try store.insertOptimisticReply(
            conversationID: conv.conversationID,
            accountID: account.accountID,
            providerID: account.providerID,
            senderHandle: account.accountHandle,
            bodyPlain: "Different body ignored for same key",
            clientIdempotencyKey: idempotencyKey,
            sentAt: tConfirmed
        )
        XCTAssertEqual(duplicateAttempt, first)
        XCTAssertEqual(try store.messages(conversationID: conv.conversationID).count, 1)
        XCTAssertEqual(try store.outboxEntries(conversationID: conv.conversationID), [first.outboxEntry])
        XCTAssertEqual(try store.outboxEntry(clientIdempotencyKey: idempotencyKey), first.outboxEntry)
        XCTAssertEqual(try store.conversation(id: conv.conversationID)?.lastMessageAt, tSend)

        // Confirm sent reply
        let confirmed = try store.confirmSentReply(
            clientIdempotencyKey: idempotencyKey,
            providerMessageID: "comment:987654",
            sentAt: tConfirmed
        )
        XCTAssertEqual(confirmed.messageID, first.message.messageID)
        XCTAssertEqual(confirmed.providerMessageID, "comment:987654")
        XCTAssertEqual(confirmed.sendState, .synced)
        XCTAssertEqual(confirmed.sentAt, tConfirmed)
        XCTAssertEqual(try store.conversation(id: conv.conversationID)?.lastMessageAt, tConfirmed)

        // Completed outbox row is removed after confirmation
        XCTAssertNil(try store.outboxEntry(clientIdempotencyKey: idempotencyKey))
        XCTAssertTrue(try store.outboxEntries(conversationID: conv.conversationID).isEmpty)

        // Re-confirming or re-inserting with the same key remains idempotent with zero duplicates
        let confirmedAgain = try store.confirmSentReply(
            clientIdempotencyKey: idempotencyKey,
            providerMessageID: "comment:987654",
            sentAt: tConfirmed
        )
        XCTAssertEqual(confirmedAgain, confirmed)
        let reinsertedAfterConfirm = try store.insertOptimisticReply(
            conversationID: conv.conversationID,
            accountID: account.accountID,
            providerID: account.providerID,
            senderHandle: account.accountHandle,
            bodyPlain: "Looks good, merging shortly.",
            clientIdempotencyKey: idempotencyKey,
            sentAt: tConfirmed
        )
        XCTAssertEqual(reinsertedAfterConfirm.message, confirmed)
        XCTAssertEqual(try store.messages(conversationID: conv.conversationID).count, 1)
    }

    func testConfirmSentReplyDeduplicatesWhenHistorySyncRacedAhead() throws {
        let store = try ArchiveStore.inMemory()
        defer { store.close() }

        let (account, conv) = try seedAccountAndConversation(in: store)
        let tSend = Date(timeIntervalSince1970: 1_766_001_000)
        let tSynced = Date(timeIntervalSince1970: 1_766_001_002)
        let key = "idem-race-001"

        _ = try store.insertOptimisticReply(
            conversationID: conv.conversationID,
            accountID: account.accountID,
            providerID: account.providerID,
            senderHandle: account.accountHandle,
            bodyPlain: "Race condition test reply.",
            clientIdempotencyKey: key,
            sentAt: tSend
        )

        // Simulate background GitHub sync arriving with the canonical comment before confirmSentReply runs.
        let canonical = ArchiveMessage(
            messageID: "\(conv.conversationID)::comment:555",
            conversationID: conv.conversationID,
            providerMessageID: "comment:555",
            sourceTier: .officialAPI,
            direction: .outbound,
            senderHandle: account.accountHandle,
            bodyPlain: "Race condition test reply.",
            sentAt: tSynced,
            sendState: .synced
        )
        try store.upsertMessages([canonical])
        XCTAssertEqual(try store.messages(conversationID: conv.conversationID).count, 2)

        // Confirming collapses the temporary optimistic message cleanly without constraint failure.
        let result = try store.confirmSentReply(
            clientIdempotencyKey: key,
            providerMessageID: "comment:555",
            sentAt: tSynced
        )
        XCTAssertEqual(result, canonical)
        XCTAssertNil(try store.outboxEntry(clientIdempotencyKey: key))
        XCTAssertEqual(try store.messages(conversationID: conv.conversationID), [canonical])
    }

    func testReplyFailureAndRetryPreserveIdempotencyKeyWithoutDuplicatingMessages() throws {
        let store = try ArchiveStore.inMemory()
        defer { store.close() }

        let (account, conv) = try seedAccountAndConversation(in: store)
        let t0 = Date(timeIntervalSince1970: 1_766_002_000)
        let t1 = Date(timeIntervalSince1970: 1_766_002_010)
        let t2 = Date(timeIntervalSince1970: 1_766_002_020)
        let t3 = Date(timeIntervalSince1970: 1_766_002_030)
        let key = "idem-retry-001"

        let initial = try store.insertOptimisticReply(
            conversationID: conv.conversationID,
            accountID: account.accountID,
            providerID: account.providerID,
            senderHandle: account.accountHandle,
            bodyPlain: "Will retry if offline.",
            clientIdempotencyKey: key,
            sentAt: t0
        )

        // First failure
        let failed1 = try store.markReplyFailed(
            clientIdempotencyKey: key,
            errorCode: .networkUnavailable,
            failedAt: t1
        )
        XCTAssertEqual(failed1.retryCount, 1)
        XCTAssertEqual(failed1.lastErrorCode, .networkUnavailable)
        XCTAssertEqual(try store.messages(conversationID: conv.conversationID).first?.sendState, .failed)

        // Prepare retry -> transitions back to .sending with same messageID and key
        let retryRecord = try store.prepareReplyRetry(clientIdempotencyKey: key, retriedAt: t2)
        XCTAssertEqual(retryRecord.message.messageID, initial.message.messageID)
        XCTAssertEqual(retryRecord.message.sendState, .sending)
        XCTAssertEqual(retryRecord.outboxEntry.clientIdempotencyKey, key)
        XCTAssertEqual(retryRecord.outboxEntry.retryCount, 1)
        XCTAssertEqual(try store.messages(conversationID: conv.conversationID).count, 1)

        // Second failure increments retryCount to 2
        let failed2 = try store.markReplyFailed(
            clientIdempotencyKey: key,
            errorCode: .rateLimited,
            failedAt: t3
        )
        XCTAssertEqual(failed2.retryCount, 2)
        XCTAssertEqual(failed2.lastErrorCode, .rateLimited)
        XCTAssertEqual(try store.listPendingOutboxEntries(providerID: "github").count, 1)
        XCTAssertEqual(try store.messages(conversationID: conv.conversationID).count, 1)
    }

    // MARK: - 4. Handoff Reply Journaling

    func testRecordHandoffReplyCreatesConversationWhenMissingAndReusesExisting() throws {
        let store = try ArchiveStore.inMemory()
        defer { store.close() }

        let t0 = Date(timeIntervalSince1970: 1_766_003_000)
        let t1 = Date(timeIntervalSince1970: 1_766_003_120)

        // 1. Brand-new handoff conversation for an app with zero connected API accounts (WhatsApp)
        let firstHandoff = try store.recordHandoffReply(
            conversationID: "handoff::whatsapp::+15550199",
            accountID: nil,
            appID: "WhatsApp",
            providerThreadID: "whatsapp:+15550199",
            subject: "Alex Rivera",
            senderHandle: "self",
            bodyPlain: "On my way!",
            sentAt: t0
        )
        XCTAssertEqual(firstHandoff.direction, .outboundHandoffUnconfirmed)
        XCTAssertEqual(firstHandoff.sendState, .synced)
        XCTAssertEqual(firstHandoff.sourceTier, .notificationObserved)

        let createdConv = try XCTUnwrap(try store.conversation(id: "handoff::whatsapp::+15550199"))
        XCTAssertEqual(createdConv.appID, "WhatsApp")
        XCTAssertEqual(createdConv.lastMessageAt, t0)

        // 2. Second handoff message into the same conversation reuses it and bumps lastMessageAt
        let secondHandoff = try store.recordHandoffReply(
            conversationID: "handoff::whatsapp::+15550199",
            accountID: nil,
            appID: "WhatsApp",
            providerThreadID: "whatsapp:+15550199",
            subject: "Alex Rivera",
            senderHandle: "self",
            bodyPlain: "Parked outside.",
            sentAt: t1
        )
        XCTAssertNotEqual(secondHandoff.messageID, firstHandoff.messageID)
        XCTAssertEqual(try store.messages(conversationID: createdConv.conversationID).count, 2)
        XCTAssertEqual(try store.conversation(id: createdConv.conversationID)?.lastMessageAt, t1)

        // 3. Handoff into an existing synced GitHub conversation keeps original account intact
        let (account, syncedConv) = try seedAccountAndConversation(in: store)
        let ghHandoff = try store.recordHandoffReply(
            conversationID: syncedConv.conversationID,
            accountID: account.accountID,
            appID: "GitHub",
            providerThreadID: syncedConv.providerThreadID,
            subject: syncedConv.subject,
            senderHandle: account.accountHandle,
            bodyPlain: "Opening PR in browser to leave inline review.",
            sentAt: t1
        )
        XCTAssertEqual(ghHandoff.direction, .outboundHandoffUnconfirmed)
        XCTAssertEqual(try store.conversation(id: syncedConv.conversationID)?.accountID, account.accountID)
        XCTAssertEqual(try store.conversation(id: syncedConv.conversationID)?.lastMessageAt, t1)
    }

    // MARK: - 5. Explicit Account Capability Opt-In

    func testSetAccountCapabilityTogglesNativeReplyPersistsAndValidatesAccountID() throws {
        let store = try ArchiveStore.inMemory()
        defer { store.close() }

        let syncedAt = Date(timeIntervalSince1970: 1_766_004_000)
        let phase1Account = ConnectorAccount(
            accountID: "github:42",
            providerID: "github",
            accountHandle: "github:octocat",
            enabledCapabilities: [.historyRead, .threadHydration],
            lastSyncAt: syncedAt,
            lastErrorCode: nil
        )
        try store.upsertAccount(phase1Account)

        // Enable .nativeReply without disturbing existing capabilities or sync metadata.
        let enabled = try store.setAccountCapability(.nativeReply, enabled: true, accountID: phase1Account.accountID)
        XCTAssertTrue(enabled.enabledCapabilities.contains(.nativeReply))
        XCTAssertTrue(enabled.enabledCapabilities.contains(.historyRead))
        XCTAssertTrue(enabled.enabledCapabilities.contains(.threadHydration))
        XCTAssertEqual(enabled.lastSyncAt, syncedAt)

        // Idempotent repeat enable does not duplicate capabilities.
        let enabledAgain = try store.setAccountCapability(.nativeReply, enabled: true, accountID: phase1Account.accountID)
        XCTAssertEqual(enabledAgain.enabledCapabilities, enabled.enabledCapabilities)
        XCTAssertEqual(try store.account(id: phase1Account.accountID)?.enabledCapabilities, enabled.enabledCapabilities)

        // Disable .nativeReply returns cleanly to read-only capabilities.
        let disabled = try store.setAccountCapability(.nativeReply, enabled: false, accountID: phase1Account.accountID)
        XCTAssertFalse(disabled.enabledCapabilities.contains(.nativeReply))
        XCTAssertEqual(Set(disabled.enabledCapabilities), Set([.historyRead, .threadHydration]))
        XCTAssertEqual(try store.account(id: phase1Account.accountID)?.enabledCapabilities, disabled.enabledCapabilities)

        // Empty or unknown account ID throws invalidArgument.
        XCTAssertThrowsError(try store.setAccountCapability(.nativeReply, enabled: true, accountID: "")) { error in
            XCTAssertEqual(error as? ArchiveDatabaseError, .invalidArgument(field: "account_id"))
        }
        XCTAssertThrowsError(try store.setAccountCapability(.nativeReply, enabled: true, accountID: "github:missing")) { error in
            XCTAssertEqual(error as? ArchiveDatabaseError, .invalidArgument(field: "account_id"))
        }
    }
}
