import XCTest
import Foundation
import CSQLite
import NotifdexArchive
#if os(macOS)
@testable import NotifdexLocalCollectors
#endif

final class MessagesChatDBReaderTests: XCTestCase {
    #if os(macOS)

    // MARK: - Synthetic Fixture Helper

    private final class SyntheticChatDB {
        let directoryURL: URL
        let dbURL: URL
        private(set) var db: OpaquePointer?

        init(includeAttributedBody: Bool = true, enableWAL: Bool = false) throws {
            self.directoryURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("notifdex-chatdb-test-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            self.dbURL = directoryURL.appendingPathComponent("chat.db")

            var handle: OpaquePointer?
            let rc = sqlite3_open_v2(dbURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
            guard rc == SQLITE_OK, let opened = handle else {
                throw LocalCollectorError(code: .openFailed, sqliteCode: rc, context: "test_open_chatdb")
            }
            self.db = opened

            if enableWAL {
                try exec("PRAGMA journal_mode = WAL;")
            }

            let attributedCol = includeAttributedBody ? ", attributedBody BLOB" : ""
            try exec("""
            CREATE TABLE handle (
                ROWID INTEGER PRIMARY KEY,
                id TEXT NOT NULL
            );
            CREATE TABLE chat (
                ROWID INTEGER PRIMARY KEY,
                guid TEXT NOT NULL,
                chat_identifier TEXT,
                display_name TEXT,
                style INTEGER
            );
            CREATE TABLE message (
                ROWID INTEGER PRIMARY KEY,
                guid TEXT NOT NULL,
                text TEXT,
                date INTEGER NOT NULL,
                is_from_me INTEGER NOT NULL,
                handle_id INTEGER\(attributedCol)
            );
            CREATE TABLE chat_message_join (
                chat_id INTEGER NOT NULL,
                message_id INTEGER NOT NULL
            );
            CREATE TABLE chat_handle_join (
                chat_id INTEGER NOT NULL,
                handle_id INTEGER NOT NULL
            );
            """)
        }

        deinit {
            close()
            try? FileManager.default.removeItem(at: directoryURL)
        }

        func close() {
            if let db {
                sqlite3_close(db)
                self.db = nil
            }
        }

        func exec(_ sql: String) throws {
            guard let db else { return }
            let rc = sqlite3_exec(db, sql, nil, nil, nil)
            XCTAssertEqual(rc, SQLITE_OK, "SQL failed with code \(rc)")
        }

        func insertHandle(rowID: Int64, id: String) throws {
            guard let db else { return }
            var stmt: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(db, "INSERT INTO handle (ROWID, id) VALUES (?, ?)", -1, &stmt, nil), SQLITE_OK)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, rowID)
            ReadOnlySQLiteSnapshot.bindText(stmt!, index: 2, value: id)
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        }

        func insertChat(rowID: Int64, guid: String, identifier: String, displayName: String? = nil, style: Int32 = 45) throws {
            guard let db else { return }
            var stmt: OpaquePointer?
            let sql = "INSERT INTO chat (ROWID, guid, chat_identifier, display_name, style) VALUES (?, ?, ?, ?, ?)"
            XCTAssertEqual(sqlite3_prepare_v2(db, sql, -1, &stmt, nil), SQLITE_OK)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, rowID)
            ReadOnlySQLiteSnapshot.bindText(stmt!, index: 2, value: guid)
            ReadOnlySQLiteSnapshot.bindText(stmt!, index: 3, value: identifier)
            ReadOnlySQLiteSnapshot.bindText(stmt!, index: 4, value: displayName)
            sqlite3_bind_int(stmt, 5, style)
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        }

        func linkChatHandle(chatID: Int64, handleID: Int64) throws {
            try exec("INSERT INTO chat_handle_join (chat_id, handle_id) VALUES (\(chatID), \(handleID));")
        }

        func insertMessage(
            rowID: Int64,
            guid: String,
            text: String?,
            attributedBody: Data? = nil,
            rawDate: Int64,
            isFromMe: Bool,
            handleID: Int64,
            chatID: Int64,
            hasAttributedBodyColumn: Bool = true
        ) throws {
            guard let db else { return }
            var stmt: OpaquePointer?
            let sql = hasAttributedBodyColumn
                ? "INSERT INTO message (ROWID, guid, text, attributedBody, date, is_from_me, handle_id) VALUES (?, ?, ?, ?, ?, ?, ?)"
                : "INSERT INTO message (ROWID, guid, text, date, is_from_me, handle_id) VALUES (?, ?, ?, ?, ?, ?)"
            XCTAssertEqual(sqlite3_prepare_v2(db, sql, -1, &stmt, nil), SQLITE_OK)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, rowID)
            ReadOnlySQLiteSnapshot.bindText(stmt!, index: 2, value: guid)
            ReadOnlySQLiteSnapshot.bindText(stmt!, index: 3, value: text)
            if hasAttributedBodyColumn {
                if let blob = attributedBody {
                    let bindRC: Int32 = blob.withUnsafeBytes { rawBuf in
                        sqlite3_bind_blob(stmt, 4, rawBuf.baseAddress, Int32(blob.count), ReadOnlySQLiteSnapshot.sqliteTransient)
                    }
                    XCTAssertEqual(bindRC, SQLITE_OK)
                } else {
                    sqlite3_bind_null(stmt, 4)
                }
                sqlite3_bind_int64(stmt, 5, rawDate)
                sqlite3_bind_int(stmt, 6, isFromMe ? 1 : 0)
                sqlite3_bind_int64(stmt, 7, handleID)
            } else {
                sqlite3_bind_int64(stmt, 4, rawDate)
                sqlite3_bind_int(stmt, 5, isFromMe ? 1 : 0)
                sqlite3_bind_int64(stmt, 6, handleID)
            }
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
            try exec("INSERT INTO chat_message_join (chat_id, message_id) VALUES (\(chatID), \(rowID));")
        }

        static func cocoaNanoseconds(from date: Date) -> Int64 {
            Int64((date.timeIntervalSince1970 - MessagesChatDBReader.cocoaEpochOffset) * 1_000_000_000.0)
        }

        static func cocoaSeconds(from date: Date) -> Int64 {
            Int64(date.timeIntervalSince1970 - MessagesChatDBReader.cocoaEpochOffset)
        }
    }

    // MARK: - Tests

    func testIncrementalRowIDCursorTimestampsAndAttributedBodyFallback() throws {
        let fixture = try SyntheticChatDB()
        let store = try ArchiveStore.inMemory()
        let now = Date()
        let t1 = now.addingTimeInterval(-3600)
        let t2 = now.addingTimeInterval(-1800)
        let t3 = now.addingTimeInterval(-600)

        try fixture.insertHandle(rowID: 1, id: "+15551234567")
        try fixture.insertHandle(rowID: 2, id: "alice@example.com")
        try fixture.insertChat(rowID: 10, guid: "iMessage;-;+15551234567", identifier: "+15551234567")
        try fixture.linkChatHandle(chatID: 10, handleID: 1)

        // Row 1: standard text + nanosecond Cocoa timestamp
        try fixture.insertMessage(
            rowID: 1,
            guid: "msg-guid-1",
            text: "Hey there from nanosecond timestamp",
            rawDate: SyntheticChatDB.cocoaNanoseconds(from: t1),
            isFromMe: false,
            handleID: 1,
            chatID: 10
        )

        // Row 2: NULL text + typedstream attributedBody + legacy second-precision Cocoa timestamp
        let typedBlob = AttributedBodyDecoder.encodeTypedStreamForTesting("Decoded from typedstream 🎉")
        try fixture.insertMessage(
            rowID: 2,
            guid: "msg-guid-2",
            text: nil,
            attributedBody: typedBlob,
            rawDate: SyntheticChatDB.cocoaSeconds(from: t2),
            isFromMe: true,
            handleID: 0,
            chatID: 10
        )

        // Row 3: empty text + NSKeyedArchiver attributedBody
        let keyedBlob = try AttributedBodyDecoder.encodeKeyedArchiveForTesting("Decoded from keyed archive")
        try fixture.insertMessage(
            rowID: 3,
            guid: "msg-guid-3",
            text: "   ",
            attributedBody: keyedBlob,
            rawDate: SyntheticChatDB.cocoaNanoseconds(from: t3),
            isFromMe: false,
            handleID: 1,
            chatID: 10
        )

        let reader = MessagesChatDBReader(databaseURL: fixture.dbURL)
        XCTAssertEqual(reader.providerID, "imessage")
        XCTAssertEqual(reader.displayName, "Apple Messages")
        XCTAssertEqual(reader.accessStatus(), .available)

        // First run ingests all 3 rows and sets cursor = "3".
        let first = try reader.collectIncremental(into: store, limit: 100)
        XCTAssertEqual(first.providerID, "imessage")
        XCTAssertEqual(first.conversationsSynced, 1)
        XCTAssertEqual(first.messagesIngested, 3)
        XCTAssertEqual(first.handoffsUpgraded, 0)
        XCTAssertEqual(first.cursorValue, "3")

        let cursorAfterFirst = try store.cursor(accountID: reader.accountID, scope: "rowid")
        XCTAssertEqual(cursorAfterFirst?.cursorToken, "3")

        let convID = "imessage::iMessage;-;+15551234567"
        let messages = try store.messages(conversationID: convID)
        XCTAssertEqual(messages.count, 3)

        XCTAssertEqual(messages[0].bodyPlain, "Hey there from nanosecond timestamp")
        XCTAssertEqual(messages[0].direction, .inbound)
        XCTAssertEqual(messages[0].sourceTier, .localBridge)
        XCTAssertEqual(messages[0].sendState, .synced)
        XCTAssertEqual(messages[0].senderHandle, "imessage:+15551234567")
        XCTAssertEqual(messages[0].sentAt.timeIntervalSince1970, t1.timeIntervalSince1970, accuracy: 1.0)

        XCTAssertEqual(messages[1].bodyPlain, "Decoded from typedstream 🎉")
        XCTAssertEqual(messages[1].direction, .outbound)
        XCTAssertEqual(messages[1].senderHandle, "self")
        XCTAssertEqual(messages[1].sentAt.timeIntervalSince1970, t2.timeIntervalSince1970, accuracy: 1.0)

        XCTAssertEqual(messages[2].bodyPlain, "Decoded from keyed archive")
        XCTAssertEqual(messages[2].direction, .inbound)
        XCTAssertEqual(messages[2].sentAt.timeIntervalSince1970, t3.timeIntervalSince1970, accuracy: 1.0)

        // Second run with no new rows ingests 0 and keeps cursor "3".
        let second = try reader.collectIncremental(into: store, limit: 100)
        XCTAssertEqual(second.messagesIngested, 0)
        XCTAssertEqual(second.conversationsSynced, 0)
        XCTAssertEqual(second.cursorValue, "3")

        // Insert a 4th message and run third time -> ingests ONLY ROWID 4.
        let t4 = now.addingTimeInterval(-60)
        try fixture.insertMessage(
            rowID: 4,
            guid: "msg-guid-4",
            text: "Incremental follow-up",
            rawDate: SyntheticChatDB.cocoaNanoseconds(from: t4),
            isFromMe: false,
            handleID: 1,
            chatID: 10
        )

        let third = try reader.collectIncremental(into: store, limit: 100)
        XCTAssertEqual(third.messagesIngested, 1)
        XCTAssertEqual(third.cursorValue, "4")

        let allMessages = try store.messages(conversationID: convID)
        XCTAssertEqual(allMessages.count, 4)
        XCTAssertEqual(allMessages.last?.bodyPlain, "Incremental follow-up")
    }

    func testUpgradesPhase2HandoffMessageAndPreservesObservationArchiveLinks() throws {
        let fixture = try SyntheticChatDB()
        let store = try ArchiveStore.inMemory()
        let handoffTime = Date().addingTimeInterval(-120)
        let confirmedTime = handoffTime.addingTimeInterval(45)

        // 1. Journal a Phase 2 unconfirmed handoff linked to observation 501.
        let syntheticConvID = "handoff::obs::501"
        let handoffMsg = try store.recordHandoffReply(
            conversationID: syntheticConvID,
            appID: "Messages",
            subject: "Alice",
            senderHandle: "self",
            bodyPlain: "  Sounds good,   see you soon! ",
            sentAt: handoffTime,
            observationID: 501,
            participants: [
                ArchiveParticipant(
                    conversationID: syntheticConvID,
                    normalizedHandle: "messages:+15551234567",
                    displayName: "Alice"
                )
            ]
        )
        XCTAssertEqual(handoffMsg.direction, .outboundHandoffUnconfirmed)

        // 2. Populate synthetic chat.db with the confirmed outbound message plus an inbound reply.
        try fixture.insertHandle(rowID: 1, id: "+15551234567")
        try fixture.insertChat(rowID: 20, guid: "iMessage;-;+15551234567", identifier: "+15551234567")
        try fixture.linkChatHandle(chatID: 20, handleID: 1)

        try fixture.insertMessage(
            rowID: 10,
            guid: "imsg-confirmed-outbound-10",
            text: "Sounds good, see you soon!",
            rawDate: SyntheticChatDB.cocoaNanoseconds(from: confirmedTime),
            isFromMe: true,
            handleID: 0,
            chatID: 20
        )
        try fixture.insertMessage(
            rowID: 11,
            guid: "imsg-inbound-11",
            text: "Great, on my way!",
            rawDate: SyntheticChatDB.cocoaNanoseconds(from: confirmedTime.addingTimeInterval(30)),
            isFromMe: false,
            handleID: 1,
            chatID: 20
        )

        let reader = MessagesChatDBReader(databaseURL: fixture.dbURL)
        let summary = try reader.collectIncremental(into: store, limit: 100)

        // Outbound message upgraded existing handoff (no duplicate insert); inbound message was newly inserted.
        XCTAssertEqual(summary.handoffsUpgraded, 1)
        XCTAssertEqual(summary.messagesIngested, 1)
        XCTAssertEqual(summary.cursorValue, "11")

        let confirmedConvID = "imessage::iMessage;-;+15551234567"
        let msgs = try store.messages(conversationID: confirmedConvID)
        XCTAssertEqual(msgs.count, 2)
        XCTAssertEqual(msgs[0].messageID, handoffMsg.messageID)
        XCTAssertEqual(msgs[0].providerMessageID, "imsg-confirmed-outbound-10")
        XCTAssertEqual(msgs[0].direction, .outbound)
        XCTAssertEqual(msgs[0].sendState, .synced)
        XCTAssertEqual(msgs[0].sourceTier, .localBridge)
        XCTAssertEqual(msgs[1].bodyPlain, "Great, on my way!")

        // Observation 501 link is preserved and now points to the confirmed conversation!
        let thread = try store.thread(forObservationID: 501)
        XCTAssertEqual(thread?.conversation.conversationID, confirmedConvID)
        XCTAssertEqual(thread?.matchedLink?.archiveMessageID, handoffMsg.messageID)
        XCTAssertEqual(thread?.matchedLink?.conversationID, confirmedConvID)

        // Empty synthetic handoff conversation was cleaned up automatically.
        XCTAssertNil(try store.conversation(id: syntheticConvID))
    }

    func testReadsSafelyWithConcurrentWALWriterActive() throws {
        let fixture = try SyntheticChatDB(enableWAL: true)
        let store = try ArchiveStore.inMemory()
        let now = Date()

        try fixture.insertHandle(rowID: 1, id: "+15554443333")
        try fixture.insertChat(rowID: 1, guid: "iMessage;-;+15554443333", identifier: "+15554443333")
        try fixture.linkChatHandle(chatID: 1, handleID: 1)
        try fixture.insertMessage(
            rowID: 1,
            guid: "wal-msg-1",
            text: "Committed WAL message",
            rawDate: SyntheticChatDB.cocoaNanoseconds(from: now.addingTimeInterval(-30)),
            isFromMe: false,
            handleID: 1,
            chatID: 1
        )

        // Keep an active write transaction open on the source DB while collecting via snapshot fallback / temp copy.
        try fixture.exec("BEGIN IMMEDIATE;")
        try fixture.insertMessage(
            rowID: 2,
            guid: "wal-msg-2-uncommitted",
            text: "Uncommitted write in progress",
            rawDate: SyntheticChatDB.cocoaNanoseconds(from: now),
            isFromMe: false,
            handleID: 1,
            chatID: 1
        )

        let reader = MessagesChatDBReader(
            databaseURL: fixture.dbURL,
            openStrategy: .directWithSnapshotFallback,
            busyTimeoutMs: 50
        )
        let summary = try reader.collectIncremental(into: store, limit: 100)
        XCTAssertEqual(summary.messagesIngested, 1)
        XCTAssertEqual(summary.cursorValue, "1")

        // Now commit the active writer transaction and verify the next incremental pass picks up row 2.
        try fixture.exec("COMMIT;")
        let second = try reader.collectIncremental(into: store, limit: 100)
        XCTAssertEqual(second.messagesIngested, 1)
        XCTAssertEqual(second.cursorValue, "2")
    }

    func testDegradesGracefullyWithoutOptionalAttributedBodyColumn() throws {
        let fixture = try SyntheticChatDB(includeAttributedBody: false)
        let store = try ArchiveStore.inMemory()

        try fixture.insertHandle(rowID: 1, id: "bob@example.com")
        try fixture.insertChat(rowID: 5, guid: "iMessage;-;bob@example.com", identifier: "bob@example.com")
        try fixture.linkChatHandle(chatID: 5, handleID: 1)
        try fixture.insertMessage(
            rowID: 1,
            guid: "legacy-1",
            text: "Legacy schema without attributedBody column",
            rawDate: SyntheticChatDB.cocoaSeconds(from: Date().addingTimeInterval(-60)),
            isFromMe: false,
            handleID: 1,
            chatID: 5,
            hasAttributedBodyColumn: false
        )

        let reader = MessagesChatDBReader(databaseURL: fixture.dbURL)
        let summary = try reader.collectIncremental(into: store, limit: 100)
        XCTAssertEqual(summary.messagesIngested, 1)
        XCTAssertEqual(summary.conversationsSynced, 1)
    }

    func testGroupChatSetsIsGroupAndNormalizesAllParticipants() throws {
        let fixture = try SyntheticChatDB()
        let store = try ArchiveStore.inMemory()
        let now = Date()

        try fixture.insertHandle(rowID: 1, id: "+15551110001")
        try fixture.insertHandle(rowID: 2, id: "Carol@Example.COM")
        try fixture.insertChat(
            rowID: 30,
            guid: "iMessage;+;chat987654",
            identifier: "chat987654",
            displayName: "Design Sync",
            style: 43
        )
        try fixture.linkChatHandle(chatID: 30, handleID: 1)
        try fixture.linkChatHandle(chatID: 30, handleID: 2)
        try fixture.insertMessage(
            rowID: 1,
            guid: "group-msg-1",
            text: "Sharing the updated mockups",
            rawDate: SyntheticChatDB.cocoaNanoseconds(from: now.addingTimeInterval(-120)),
            isFromMe: false,
            handleID: 2,
            chatID: 30
        )

        let reader = MessagesChatDBReader(databaseURL: fixture.dbURL)
        let summary = try reader.collectIncremental(into: store, limit: 100)
        XCTAssertEqual(summary.conversationsSynced, 1)
        XCTAssertEqual(summary.messagesIngested, 1)

        let convID = "imessage::iMessage;+;chat987654"
        let conv = try store.conversation(id: convID)
        XCTAssertEqual(conv?.isGroup, true)
        XCTAssertEqual(conv?.subject, "Design Sync")
        XCTAssertEqual(conv?.appID, "Messages")

        let participants = try store.participants(conversationID: convID)
        XCTAssertEqual(
            Set(participants.map(\.normalizedHandle)),
            Set(["imessage:+15551110001", "imessage:carol@example.com"])
        )

        let msgs = try store.messages(conversationID: convID)
        XCTAssertEqual(msgs.count, 1)
        XCTAssertEqual(msgs[0].senderHandle, "imessage:carol@example.com")
    }

    func testMissingDatabaseAndSchemaDriftThrowNonPIILocalCollectorErrors() throws {
        let store = try ArchiveStore.inMemory()

        // 1. Missing database
        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-missing-chat-\(UUID().uuidString).db")
        let missingReader = MessagesChatDBReader(databaseURL: missingURL)
        XCTAssertEqual(missingReader.accessStatus(), .missingDatabase)
        XCTAssertThrowsError(try missingReader.collectIncremental(into: store, limit: 50)) { error in
            guard let collectorError = error as? LocalCollectorError else {
                XCTFail("Expected LocalCollectorError")
                return
            }
            XCTAssertEqual(collectorError.code, .databaseNotFound)
            XCTAssertFalse(collectorError.description.contains(missingURL.lastPathComponent))
        }

        // 2. Schema drift (missing required column `is_from_me`)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-drift-chat-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let driftURL = dir.appendingPathComponent("chat.db")

        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(driftURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
        XCTAssertEqual(
            sqlite3_exec(handle, "CREATE TABLE message (ROWID INTEGER PRIMARY KEY, guid TEXT, text TEXT, date INTEGER);", nil, nil, nil),
            SQLITE_OK
        )
        sqlite3_close(handle)

        let driftReader = MessagesChatDBReader(databaseURL: driftURL)
        XCTAssertThrowsError(try driftReader.collectIncremental(into: store, limit: 50)) { error in
            guard let collectorError = error as? LocalCollectorError else {
                XCTFail("Expected LocalCollectorError")
                return
            }
            XCTAssertEqual(collectorError.code, .schemaDrift)
        }
    }

    func testLocalCollectorNonPIIErrorCodeMapping() {
        let fdaError = LocalCollectorError(code: .fullDiskAccessDenied, context: "probe_database")
        XCTAssertEqual(
            LocalCollectorError.nonPIIErrorCode(from: fdaError),
            LocalCollectorErrorCode.fullDiskAccessDenied.rawValue
        )

        let driftError = LocalCollectorError(code: .schemaDrift, context: "messages_columns")
        XCTAssertEqual(
            LocalCollectorError.nonPIIErrorCode(from: driftError),
            LocalCollectorErrorCode.schemaDrift.rawValue
        )

        let lockedError = LocalCollectorError(code: .databaseLocked, sqliteCode: 5, context: "query_messages")
        XCTAssertEqual(
            LocalCollectorError.nonPIIErrorCode(from: lockedError),
            LocalCollectorErrorCode.databaseLocked.rawValue
        )

        let arbitraryPIIError = NSError(
            domain: "com.notifdex.test",
            code: 42,
            userInfo: [
                NSLocalizedDescriptionKey: "Failed reading /Users/alice/Library/Messages/chat.db for +14155550199"
            ]
        )
        let fallbackCode = LocalCollectorError.nonPIIErrorCode(from: arbitraryPIIError)
        XCTAssertEqual(fallbackCode, "sync_failed")
        XCTAssertFalse(fallbackCode.contains("alice"))
        XCTAssertFalse(fallbackCode.contains("chat.db"))
        XCTAssertFalse(fallbackCode.contains("14155550199"))
    }
    #endif
}
