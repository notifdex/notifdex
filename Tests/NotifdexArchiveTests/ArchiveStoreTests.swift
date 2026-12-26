import XCTest
import Foundation
import CSQLite
@testable import NotifdexArchive

final class ArchiveStoreTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-archive-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private func makeTempDBPath(_ name: String = "archive.sqlite") -> String {
        tempDir.appendingPathComponent(name).path
    }

    // MARK: - 1. Schema Resource & Zero-Secret Column Invariant

    func testBundledSchemaMatchesEmbeddedAndContainsNoSecretColumns() throws {
        let bundledURL = try XCTUnwrap(ArchiveMigrations.bundledSchemaURL(), "Expected archive-schema.sql bundled via SwiftPM")
        let bundledSQL = try String(contentsOf: bundledURL, encoding: .utf8)
        XCTAssertEqual(
            bundledSQL.trimmingCharacters(in: .whitespacesAndNewlines),
            ArchiveMigrations.embeddedSchemaSQL.trimmingCharacters(in: .whitespacesAndNewlines),
            "Bundled archive-schema.sql and embedded fallback must stay byte-for-byte synchronized"
        )

        let store = try ArchiveStore.inMemory()
        defer { store.close() }

        let expectedTables = [
            "connector_accounts",
            "archive_conversations",
            "archive_messages",
            "archive_participants",
            "connector_cursors",
            "observation_archive_links",
            "writing_style_profiles",
            "reply_outbox"
        ]

        let forbiddenColumnSubstrings = [
            "secret", "password", "access_token", "refresh_token", "oauth_token", "api_key", "private_key"
        ]

        try store.database.read { db in
            for table in expectedTables {
                let stmt = try ArchiveDatabase.prepare(db, sql: "PRAGMA table_info(\(table))", operation: "test_table_info")
                defer { sqlite3_finalize(stmt) }
                var columns: [String] = []
                while sqlite3_step(stmt) == SQLITE_ROW {
                    columns.append(ArchiveDatabase.columnText(stmt, index: 1).lowercased())
                }
                XCTAssertFalse(columns.isEmpty, "Expected table \(table) to exist")
                for col in columns {
                    for forbidden in forbiddenColumnSubstrings {
                        XCTAssertFalse(
                            col.contains(forbidden),
                            "Forbidden secret-like column '\(col)' detected in table '\(table)'"
                        )
                    }
                }
            }
        }
    }

    // MARK: - 2. Migration Idempotency & WAL Configuration

    func testMigrationIdempotencyAndWALConfiguration() throws {
        let dbPath = makeTempDBPath("idempotent.sqlite")
        let store = try ArchiveStore(path: dbPath)
        XCTAssertEqual(try store.schemaVersion(), ArchiveMigrations.currentSchemaVersion)
        XCTAssertEqual(try store.database.journalMode(), "wal")

        let resourceValues = try URL(fileURLWithPath: dbPath).resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(resourceValues.isExcludedFromBackup, true, "archive.sqlite must be excluded from backups")

        // Run migrations again directly on the open writer connection (idempotent no-op).
        try store.database.write(operation: "test_noop") { _ in }
        var rawDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(dbPath, &rawDB, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil), SQLITE_OK)
        defer { if let rawDB { sqlite3_close(rawDB) } }
        try ArchiveMigrations.migrate(database: try XCTUnwrap(rawDB))
        // Force a fresh re-run with user_version reset to 0 to confirm all CREATE IF NOT EXISTS statements are idempotent.
        XCTAssertEqual(sqlite3_exec(rawDB, "PRAGMA user_version = 0", nil, nil, nil), SQLITE_OK)
        try ArchiveMigrations.migrate(database: try XCTUnwrap(rawDB))

        XCTAssertEqual(try store.schemaVersion(), ArchiveMigrations.currentSchemaVersion)
        store.close()

        // Re-opening existing DB succeeds cleanly.
        let reopened = try ArchiveStore(path: dbPath)
        defer { reopened.close() }
        XCTAssertEqual(try reopened.schemaVersion(), ArchiveMigrations.currentSchemaVersion)
    }

    // MARK: - 3. WAL Concurrent Reads & Writes (Zero SQLITE_BUSY)

    func testWALConcurrentReadsAndWritesProduceZeroBusyErrors() async throws {
        let dbPath = makeTempDBPath("concurrent.sqlite")
        let store = try ArchiveStore(path: dbPath, readPoolSize: 4, busyTimeoutMs: 5000)
        defer { store.close() }

        let account = ConnectorAccount(
            accountID: "acct-gh-1",
            providerID: "github",
            accountHandle: "github:octocat",
            enabledCapabilities: [.historyRead, .threadHydration]
        )
        try store.upsertAccount(account)

        let conversation = ArchiveConversation(
            conversationID: "conv-gh-1",
            accountID: account.accountID,
            appID: "github",
            providerThreadID: "notif-100",
            subject: "Fix WAL concurrency",
            lastMessageAt: Date(timeIntervalSince1970: 1_765_000_000),
            isGroup: true
        )
        try store.upsertConversation(conversation)
        try store.upsertParticipants([
            ArchiveParticipant(conversationID: conversation.conversationID, normalizedHandle: "github:octocat", displayName: "Octocat"),
            ArchiveParticipant(conversationID: conversation.conversationID, normalizedHandle: "github:monalisa", displayName: "Mona")
        ])

        try await withThrowingTaskGroup(of: Void.self) { group in
            // 1 writer task inserting 60 messages across rapid transactions.
            group.addTask {
                for index in 0..<60 {
                    let msg = ArchiveMessage(
                        messageID: "msg-\(index)",
                        conversationID: conversation.conversationID,
                        providerMessageID: "gh-comment-\(index)",
                        sourceTier: .officialAPI,
                        direction: index % 2 == 0 ? .inbound : .outbound,
                        senderHandle: index % 2 == 0 ? "github:monalisa" : "github:octocat",
                        bodyPlain: "Concurrent comment #\(index)",
                        sentAt: Date(timeIntervalSince1970: 1_765_000_000 + Double(index))
                    )
                    try store.upsertMessages([msg])
                }
            }

            // 6 concurrent reader tasks hammering listConversations, messages, and timelineMessages.
            for readerIndex in 0..<6 {
                group.addTask {
                    for _ in 0..<40 {
                        _ = try store.listConversations(accountID: account.accountID, limit: 20)
                        _ = try store.messages(conversationID: conversation.conversationID, limit: 50)
                        _ = try store.timelineMessages(
                            normalizedHandles: [readerIndex % 2 == 0 ? "github:octocat" : "github:monalisa"],
                            limit: 30
                        )
                    }
                }
            }

            try await group.waitForAll()
        }

        let storedMessages = try store.messages(conversationID: conversation.conversationID, limit: 100)
        XCTAssertEqual(storedMessages.count, 60)
        XCTAssertEqual(storedMessages.first?.messageID, "msg-0")
        XCTAssertEqual(storedMessages.last?.messageID, "msg-59")
    }

    // MARK: - 4. Read-Only Open Mode

    func testReadOnlyModeReadsCleanlyAndRejectsWrites() throws {
        let dbPath = makeTempDBPath("readonly.sqlite")
        let writable = try ArchiveStore(path: dbPath)
        try writable.upsertAccount(ConnectorAccount(
            accountID: "acct-ro",
            providerID: "github",
            accountHandle: "github:alice"
        ))
        writable.close()

        let readOnly = try ArchiveStore(path: dbPath, readOnly: true)
        defer { readOnly.close() }
        XCTAssertTrue(readOnly.isReadOnly)

        let accounts = try readOnly.listAccounts()
        XCTAssertEqual(accounts.count, 1)
        XCTAssertEqual(accounts.first?.accountHandle, "github:alice")

        XCTAssertThrowsError(try readOnly.upsertAccount(ConnectorAccount(
            accountID: "acct-ro-2",
            providerID: "github",
            accountHandle: "github:bob"
        ))) { error in
            XCTAssertEqual(error as? ArchiveDatabaseError, .readOnlyDatabase(operation: "upsert_account"))
        }

        // Opening a non-existent path read-only must fail without creating a file.
        let missingPath = makeTempDBPath("does-not-exist.sqlite")
        XCTAssertThrowsError(try ArchiveStore(path: missingPath, readOnly: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingPath))
    }

    // MARK: - 5. CRUD, Idempotency, Handles, Observation Links, and Cascade Delete

    func testFullRoundTripIdempotencyHandlesAndObservationLinks() throws {
        let store = try ArchiveStore.inMemory()
        defer { store.close() }

        let t0 = Date(timeIntervalSince1970: 1_765_100_000)
        let t1 = Date(timeIntervalSince1970: 1_765_100_060)
        let t2 = Date(timeIntervalSince1970: 1_765_100_120)

        let account = ConnectorAccount(
            accountID: "acct-1",
            providerID: "github",
            accountHandle: "github:octocat",
            enabledCapabilities: [.historyRead, .handoffReply]
        )
        try store.upsertAccount(account)
        XCTAssertEqual(try store.account(id: "acct-1"), account)
        XCTAssertEqual(try store.account(providerID: "github", accountHandle: "github:octocat"), account)

        try store.updateAccountSyncState(accountID: "acct-1", lastSyncAt: t1, lastErrorCode: .rateLimited)
        let updatedAcct = try XCTUnwrap(try store.account(id: "acct-1"))
        XCTAssertEqual(updatedAcct.lastSyncAt, t1)
        XCTAssertEqual(updatedAcct.lastErrorCode, .rateLimited)

        // Cursor upsert idempotency
        let cursorV1 = ConnectorCursor(accountID: "acct-1", scope: "notifications", cursorToken: "etag-v1", updatedAt: t0)
        let cursorV2 = ConnectorCursor(accountID: "acct-1", scope: "notifications", cursorToken: "etag-v2", updatedAt: t1)
        try store.upsertCursor(cursorV1)
        try store.upsertCursor(cursorV2)
        XCTAssertEqual(try store.cursor(accountID: "acct-1", scope: "notifications"), cursorV2)

        // Conversation + messages + participants via atomic applySyncBatch
        let conv = ArchiveConversation(
            conversationID: "conv-1",
            accountID: "acct-1",
            appID: "github",
            providerThreadID: "pr-432",
            subject: "Archive Plane Pilot",
            lastMessageAt: t0,
            isGroup: true
        )
        let msg1 = ArchiveMessage(
            messageID: "m1",
            conversationID: "conv-1",
            providerMessageID: "gh-1",
            sourceTier: .officialAPI,
            direction: .inbound,
            senderHandle: "github:reviewer",
            bodyPlain: "Looks good, please add WAL test.",
            sentAt: t0
        )
        let msg2 = ArchiveMessage(
            messageID: "m2",
            conversationID: "conv-1",
            providerMessageID: "gh-2",
            sourceTier: .officialAPI,
            direction: .outbound,
            senderHandle: "github:octocat",
            bodyPlain: "Added concurrent WAL stress test.",
            sentAt: t1
        )
        let msg3 = ArchiveMessage(
            messageID: "m3",
            conversationID: "conv-1",
            providerMessageID: "gh-3",
            sourceTier: .officialAPI,
            direction: .outboundHandoffUnconfirmed,
            senderHandle: "github:octocat",
            bodyPlain: "Draft reply via browser handoff.",
            sentAt: t2,
            sendState: .sending
        )

        try store.applySyncBatch(
            accountID: "acct-1",
            conversations: [conv],
            messages: [msg1, msg2, msg3],
            participants: [
                ArchiveParticipant(conversationID: "conv-1", normalizedHandle: "GitHub:Reviewer", displayName: "Reviewer"),
                ArchiveParticipant(conversationID: "conv-1", normalizedHandle: "github:octocat", displayName: "Octocat")
            ],
            cursor: cursorV2,
            syncedAt: t2
        )

        // Confirm lastErrorCode cleared on successful applySyncBatch
        let syncedAcct = try XCTUnwrap(try store.account(id: "acct-1"))
        XCTAssertEqual(syncedAcct.lastSyncAt, t2)
        XCTAssertNil(syncedAcct.lastErrorCode)

        // Re-upserting msg2 with updated body and same (conversation_id, provider_message_id) is idempotent
        let msg2Edited = ArchiveMessage(
            messageID: "m2-reimport",
            conversationID: "conv-1",
            providerMessageID: "gh-2",
            sourceTier: .officialAPI,
            direction: .outbound,
            senderHandle: "github:octocat",
            bodyPlain: "Added concurrent WAL stress test (edited).",
            sentAt: t1
        )
        try store.upsertMessages([msg2Edited])

        let fetchedMessages = try store.messages(conversationID: "conv-1", limit: 10)
        XCTAssertEqual(fetchedMessages.count, 3)
        XCTAssertEqual(fetchedMessages[0].messageID, "m1")
        XCTAssertEqual(fetchedMessages[1].messageID, "m2", "Existing message_id must remain stable on conflict update")
        XCTAssertEqual(fetchedMessages[1].bodyPlain, "Added concurrent WAL stress test (edited).")
        XCTAssertEqual(fetchedMessages[2].direction, .outboundHandoffUnconfirmed)
        XCTAssertEqual(fetchedMessages[2].sendState, .sending)

        // Limit returns the newest N messages in chronological order
        let latestTwo = try store.messages(conversationID: "conv-1", limit: 2)
        XCTAssertEqual(latestTwo.map(\.messageID), ["m2", "m3"])

        // Conversation summary check
        let summaries = try store.listConversations(accountID: "acct-1", appID: "github", limit: 10)
        XCTAssertEqual(summaries.count, 1)
        XCTAssertEqual(summaries[0].messageCount, 3)
        XCTAssertEqual(summaries[0].latestMessagePreview, "Draft reply via browser handoff.")
        XCTAssertEqual(summaries[0].participants.map(\.normalizedHandle), ["github:octocat", "github:reviewer"])

        // Participant handle lookup (`github:<login>`) returns newest-first timeline items
        let timeline = try store.timelineMessages(normalizedHandles: ["GITHUB:REVIEWER"], limit: 10)
        XCTAssertEqual(timeline.count, 3)
        XCTAssertEqual(timeline.first?.message.messageID, "m3")
        XCTAssertEqual(timeline.last?.message.messageID, "m1")

        // Observation <-> archive link round-trips and highest-confidence thread selection
        let lowLink = ObservationArchiveLink(
            observationID: 9001,
            archiveMessageID: "m1",
            conversationID: "conv-1",
            matchMethod: .subjectAndTimestamp,
            confidence: .medium
        )
        let highLink = ObservationArchiveLink(
            observationID: 9001,
            archiveMessageID: "m2",
            conversationID: "conv-1",
            matchMethod: .providerMessageID,
            confidence: .exact
        )
        try store.upsertObservationLink(lowLink)
        try store.upsertObservationLink(highLink)

        let links = try store.links(observationID: 9001)
        XCTAssertEqual(links.count, 2)
        XCTAssertEqual(links[0], highLink)
        XCTAssertEqual(links[1], lowLink)

        let obsThread = try XCTUnwrap(try store.thread(forObservationID: 9001, maxMessages: 50))
        XCTAssertEqual(obsThread.matchedLink, highLink)
        XCTAssertEqual(obsThread.conversation.conversationID, "conv-1")
        XCTAssertEqual(obsThread.messages.count, 3)
        XCTAssertEqual(obsThread.participants.count, 2)

        let directThread = try XCTUnwrap(try store.thread(forConversationID: "conv-1", maxMessages: 2))
        XCTAssertNil(directThread.matchedLink)
        XCTAssertEqual(directThread.messages.map(\.messageID), ["m2", "m3"])

        // Deleting account cascades cleanly across all child tables
        try store.deleteAccount(id: "acct-1")
        XCTAssertNil(try store.account(id: "acct-1"))
        XCTAssertTrue(try store.listConversations().isEmpty)
        XCTAssertTrue(try store.messages(conversationID: "conv-1").isEmpty)
        XCTAssertNil(try store.cursor(accountID: "acct-1", scope: "notifications"))
        XCTAssertTrue(try store.links(observationID: 9001).isEmpty)
    }

    // MARK: - 6. Non-PII Error Surface

    func testForeignKeyViolationProducesNonPIIError() throws {
        let store = try ArchiveStore.inMemory()
        defer { store.close() }

        let sensitiveSubject = "PRIVATE_SALARY_DISCUSSION_12345"
        let orphanConv = ArchiveConversation(
            conversationID: "conv-orphan",
            accountID: "missing-account-id",
            appID: "github",
            providerThreadID: "thread-orphan",
            subject: sensitiveSubject,
            lastMessageAt: Date()
        )

        XCTAssertThrowsError(try store.upsertConversation(orphanConv)) { error in
            let rendered = String(describing: error)
            XCTAssertFalse(rendered.contains(sensitiveSubject))
            XCTAssertFalse(rendered.contains("missing-account-id"))
            if case let ArchiveDatabaseError.stepFailed(op, code, _) = error {
                XCTAssertEqual(op, "upsert_conversation")
                XCTAssertEqual(code, SQLITE_CONSTRAINT)
            } else {
                XCTFail("Expected stepFailed with SQLITE_CONSTRAINT, got \(error)")
            }
        }
    }
}
