import XCTest
import Foundation
import CSQLite
import NotifdexArchive
#if os(macOS)
@testable import NotifdexLocalCollectors
#endif

final class WhatsAppDesktopDBReaderTests: XCTestCase {
    #if os(macOS)

    // MARK: - Synthetic Fixture Helper

    private final class SyntheticWhatsAppDB {
        let directoryURL: URL
        let dbURL: URL
        private(set) var db: OpaquePointer?

        init(includeGroupMemberTable: Bool = true, enableWAL: Bool = false) throws {
            self.directoryURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("notifdex-wadb-test-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            self.dbURL = directoryURL.appendingPathComponent("ChatStorage.sqlite")

            var handle: OpaquePointer?
            let rc = sqlite3_open_v2(dbURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
            guard rc == SQLITE_OK, let opened = handle else {
                throw LocalCollectorError(code: .openFailed, sqliteCode: rc, context: "test_open_wadb")
            }
            self.db = opened

            if enableWAL {
                try exec("PRAGMA journal_mode = WAL;")
            }

            try exec("""
            CREATE TABLE ZWACHATSESSION (
                Z_PK INTEGER PRIMARY KEY,
                ZCONTACTJID TEXT NOT NULL,
                ZPARTNERNAME TEXT,
                ZSESSIONTYPE INTEGER
            );
            CREATE TABLE ZWAMESSAGE (
                Z_PK INTEGER PRIMARY KEY,
                ZCHATSESSION INTEGER NOT NULL,
                ZISFROMME INTEGER NOT NULL,
                ZMESSAGEDATE REAL NOT NULL,
                ZTEXT TEXT,
                ZSTANZAID TEXT,
                ZFROMJID TEXT,
                ZPUSHNAME TEXT,
                ZGROUPMEMBER INTEGER
            );
            """)

            if includeGroupMemberTable {
                try exec("""
                CREATE TABLE ZWAGROUPMEMBER (
                    Z_PK INTEGER PRIMARY KEY,
                    ZCHATSESSION INTEGER NOT NULL,
                    ZMEMBERJID TEXT NOT NULL,
                    ZCONTACTNAME TEXT
                );
                """)
            }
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

        func insertChatSession(pk: Int64, contactJID: String, partnerName: String? = nil, sessionType: Int32 = 0) throws {
            guard let db else { return }
            var stmt: OpaquePointer?
            let sql = "INSERT INTO ZWACHATSESSION (Z_PK, ZCONTACTJID, ZPARTNERNAME, ZSESSIONTYPE) VALUES (?, ?, ?, ?)"
            XCTAssertEqual(sqlite3_prepare_v2(db, sql, -1, &stmt, nil), SQLITE_OK)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, pk)
            ReadOnlySQLiteSnapshot.bindText(stmt!, index: 2, value: contactJID)
            ReadOnlySQLiteSnapshot.bindText(stmt!, index: 3, value: partnerName)
            sqlite3_bind_int(stmt, 4, sessionType)
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        }

        func insertGroupMember(pk: Int64, chatSession: Int64, memberJID: String, contactName: String? = nil) throws {
            guard let db else { return }
            var stmt: OpaquePointer?
            let sql = "INSERT INTO ZWAGROUPMEMBER (Z_PK, ZCHATSESSION, ZMEMBERJID, ZCONTACTNAME) VALUES (?, ?, ?, ?)"
            XCTAssertEqual(sqlite3_prepare_v2(db, sql, -1, &stmt, nil), SQLITE_OK)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, pk)
            sqlite3_bind_int64(stmt, 2, chatSession)
            ReadOnlySQLiteSnapshot.bindText(stmt!, index: 3, value: memberJID)
            ReadOnlySQLiteSnapshot.bindText(stmt!, index: 4, value: contactName)
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        }

        func insertMessage(
            pk: Int64,
            chatSession: Int64,
            isFromMe: Bool,
            date: Date,
            text: String?,
            stanzaID: String? = nil,
            fromJID: String? = nil,
            pushName: String? = nil,
            groupMemberPK: Int64? = nil
        ) throws {
            guard let db else { return }
            var stmt: OpaquePointer?
            let sql = """
            INSERT INTO ZWAMESSAGE (
                Z_PK, ZCHATSESSION, ZISFROMME, ZMESSAGEDATE, ZTEXT, ZSTANZAID, ZFROMJID, ZPUSHNAME, ZGROUPMEMBER
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """
            XCTAssertEqual(sqlite3_prepare_v2(db, sql, -1, &stmt, nil), SQLITE_OK)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, pk)
            sqlite3_bind_int64(stmt, 2, chatSession)
            sqlite3_bind_int(stmt, 3, isFromMe ? 1 : 0)
            sqlite3_bind_double(stmt, 4, date.timeIntervalSince1970 - WhatsAppDesktopDBReader.coreDataEpochOffset)
            ReadOnlySQLiteSnapshot.bindText(stmt!, index: 5, value: text)
            ReadOnlySQLiteSnapshot.bindText(stmt!, index: 6, value: stanzaID)
            ReadOnlySQLiteSnapshot.bindText(stmt!, index: 7, value: fromJID)
            ReadOnlySQLiteSnapshot.bindText(stmt!, index: 8, value: pushName)
            ReadOnlySQLiteSnapshot.bindInt64(stmt!, index: 9, value: groupMemberPK)
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        }
    }

    // MARK: - Tests

    func testJIDNormalizationStripsDomainsAndMultiDeviceSuffix() {
        XCTAssertEqual(
            WhatsAppDesktopDBReader.normalizeWhatsAppJID("15559990000@s.whatsapp.net"),
            "whatsapp:15559990000"
        )
        XCTAssertEqual(
            WhatsAppDesktopDBReader.normalizeWhatsAppJID("15559990000:14@s.whatsapp.net"),
            "whatsapp:15559990000"
        )
        XCTAssertEqual(
            WhatsAppDesktopDBReader.normalizeWhatsAppJID("120363012345678901@g.us"),
            "whatsapp:120363012345678901"
        )
    }

    func testIncrementalZPKCursorCoreDataEpochAndOneToOnePlusGroupParticipants() throws {
        let fixture = try SyntheticWhatsAppDB(includeGroupMemberTable: true)
        let store = try ArchiveStore.inMemory()
        let now = Date()
        let t1 = now.addingTimeInterval(-3600)
        let t2 = now.addingTimeInterval(-2400)
        let t3 = now.addingTimeInterval(-1200)

        // 1:1 session
        try fixture.insertChatSession(
            pk: 1,
            contactJID: "15559990000@s.whatsapp.net",
            partnerName: "Bob",
            sessionType: 0
        )
        // Group session
        try fixture.insertChatSession(
            pk: 2,
            contactJID: "120363098765432100@g.us",
            partnerName: "Weekend Trip",
            sessionType: 1
        )
        try fixture.insertGroupMember(pk: 101, chatSession: 2, memberJID: "15551112222@s.whatsapp.net", contactName: "Carol")
        try fixture.insertGroupMember(pk: 102, chatSession: 2, memberJID: "15553334444@s.whatsapp.net", contactName: "Dave")

        try fixture.insertMessage(
            pk: 10,
            chatSession: 1,
            isFromMe: false,
            date: t1,
            text: "Hey, are we still on for lunch?",
            stanzaID: "WA-10",
            fromJID: "15559990000@s.whatsapp.net"
        )
        try fixture.insertMessage(
            pk: 11,
            chatSession: 1,
            isFromMe: true,
            date: t2,
            text: "Yes, see you at noon!",
            stanzaID: "WA-11"
        )
        try fixture.insertMessage(
            pk: 12,
            chatSession: 2,
            isFromMe: false,
            date: t3,
            text: "Booked the cabin 🏔️",
            stanzaID: "WA-12",
            groupMemberPK: 101
        )

        let reader = WhatsAppDesktopDBReader(databaseURL: fixture.dbURL)
        XCTAssertEqual(reader.providerID, "whatsapp_local")
        XCTAssertEqual(reader.displayName, "WhatsApp Desktop")
        XCTAssertEqual(reader.accessStatus(), .available)

        let first = try reader.collectIncremental(into: store, limit: 100)
        XCTAssertEqual(first.providerID, "whatsapp_local")
        XCTAssertEqual(first.conversationsSynced, 2)
        XCTAssertEqual(first.messagesIngested, 3)
        XCTAssertEqual(first.handoffsUpgraded, 0)
        XCTAssertEqual(first.cursorValue, "12")

        let cursor = try store.cursor(accountID: reader.accountID, scope: "z_pk")
        XCTAssertEqual(cursor?.cursorToken, "12")

        // Verify 1:1 conversation + messages
        let dmConvID = "whatsapp::15559990000@s.whatsapp.net"
        let dmConv = try store.conversation(id: dmConvID)
        XCTAssertNotNil(dmConv)
        XCTAssertEqual(dmConv?.appID, "WhatsApp")
        XCTAssertEqual(dmConv?.isGroup, false)
        XCTAssertEqual(dmConv?.subject, "Bob")

        let dmMessages = try store.messages(conversationID: dmConvID)
        XCTAssertEqual(dmMessages.count, 2)
        XCTAssertEqual(dmMessages[0].direction, .inbound)
        XCTAssertEqual(dmMessages[0].senderHandle, "whatsapp:15559990000")
        XCTAssertEqual(dmMessages[0].sourceTier, .localBridge)
        XCTAssertEqual(dmMessages[0].sendState, .synced)
        XCTAssertEqual(dmMessages[0].sentAt.timeIntervalSince1970, t1.timeIntervalSince1970, accuracy: 0.5)
        XCTAssertEqual(dmMessages[1].direction, .outbound)
        XCTAssertEqual(dmMessages[1].senderHandle, "self")

        let dmParticipants = try store.participants(conversationID: dmConvID)
        XCTAssertEqual(dmParticipants.map(\.normalizedHandle), ["whatsapp:15559990000"])

        // Verify group conversation + ZWAGROUPMEMBER participants + group sender resolution
        let groupConvID = "whatsapp::120363098765432100@g.us"
        let groupConv = try store.conversation(id: groupConvID)
        XCTAssertEqual(groupConv?.isGroup, true)
        XCTAssertEqual(groupConv?.subject, "Weekend Trip")

        let groupParticipants = try store.participants(conversationID: groupConvID)
        XCTAssertEqual(
            Set(groupParticipants.map(\.normalizedHandle)),
            Set(["whatsapp:15551112222", "whatsapp:15553334444"])
        )

        let groupMessages = try store.messages(conversationID: groupConvID)
        XCTAssertEqual(groupMessages.count, 1)
        XCTAssertEqual(groupMessages[0].senderHandle, "whatsapp:15551112222")
        XCTAssertEqual(groupMessages[0].bodyPlain, "Booked the cabin 🏔️")

        // Second pass with no new rows is a no-op.
        let second = try reader.collectIncremental(into: store, limit: 100)
        XCTAssertEqual(second.messagesIngested, 0)
        XCTAssertEqual(second.cursorValue, "12")

        // Insert a new row (Z_PK = 13) -> third pass ingests only Z_PK 13.
        try fixture.insertMessage(
            pk: 13,
            chatSession: 2,
            isFromMe: false,
            date: now.addingTimeInterval(-30),
            text: "Bringing snacks!",
            stanzaID: "WA-13",
            groupMemberPK: 102
        )
        let third = try reader.collectIncremental(into: store, limit: 100)
        XCTAssertEqual(third.messagesIngested, 1)
        XCTAssertEqual(third.cursorValue, "13")
        let updatedGroupMessages = try store.messages(conversationID: groupConvID)
        XCTAssertEqual(updatedGroupMessages.count, 2)
        XCTAssertEqual(updatedGroupMessages[1].senderHandle, "whatsapp:15553334444")
    }

    func testUpgradesPhase2HandoffMessageAndPreservesObservationArchiveLinks() throws {
        let fixture = try SyntheticWhatsAppDB()
        let store = try ArchiveStore.inMemory()
        let handoffTime = Date().addingTimeInterval(-90)
        let confirmedTime = handoffTime.addingTimeInterval(20)

        // Handoff uses E.164 with leading '+' while ChatStorage.sqlite uses bare digits + @s.whatsapp.net.
        let syntheticConvID = "handoff::obs::808"
        let handoffMsg = try store.recordHandoffReply(
            conversationID: syntheticConvID,
            appID: "WhatsApp",
            subject: "Bob",
            senderHandle: "self",
            bodyPlain: "On my way now!",
            sentAt: handoffTime,
            observationID: 808,
            participants: [
                ArchiveParticipant(
                    conversationID: syntheticConvID,
                    normalizedHandle: "whatsapp:+15559990000",
                    displayName: "Bob"
                )
            ]
        )
        XCTAssertEqual(handoffMsg.direction, .outboundHandoffUnconfirmed)

        try fixture.insertChatSession(
            pk: 5,
            contactJID: "15559990000@s.whatsapp.net",
            partnerName: "Bob",
            sessionType: 0
        )
        try fixture.insertMessage(
            pk: 50,
            chatSession: 5,
            isFromMe: true,
            date: confirmedTime,
            text: "On my way now!",
            stanzaID: "WA-CONFIRMED-50"
        )

        let reader = WhatsAppDesktopDBReader(databaseURL: fixture.dbURL)
        let summary = try reader.collectIncremental(into: store, limit: 100)
        XCTAssertEqual(summary.handoffsUpgraded, 1)
        XCTAssertEqual(summary.messagesIngested, 0)
        XCTAssertEqual(summary.cursorValue, "50")

        let confirmedConvID = "whatsapp::15559990000@s.whatsapp.net"
        let msgs = try store.messages(conversationID: confirmedConvID)
        XCTAssertEqual(msgs.count, 1)
        XCTAssertEqual(msgs[0].messageID, handoffMsg.messageID)
        XCTAssertEqual(msgs[0].providerMessageID, "WA-CONFIRMED-50")
        XCTAssertEqual(msgs[0].direction, .outbound)
        XCTAssertEqual(msgs[0].sendState, .synced)
        XCTAssertEqual(msgs[0].sourceTier, .localBridge)

        // Observation 808 link preserved and repointed to confirmed conversation.
        let thread = try store.thread(forObservationID: 808)
        XCTAssertEqual(thread?.conversation.conversationID, confirmedConvID)
        XCTAssertEqual(thread?.matchedLink?.archiveMessageID, handoffMsg.messageID)
        XCTAssertEqual(thread?.matchedLink?.conversationID, confirmedConvID)
        XCTAssertNil(try store.conversation(id: syntheticConvID))
    }

    func testReadsSafelyWithConcurrentWALWriterAndOptionalGroupMemberTableAbsent() throws {
        let fixture = try SyntheticWhatsAppDB(includeGroupMemberTable: false, enableWAL: true)
        let store = try ArchiveStore.inMemory()
        let now = Date()

        try fixture.insertChatSession(pk: 1, contactJID: "15552223333@s.whatsapp.net", partnerName: "Eve", sessionType: 0)
        try fixture.insertMessage(
            pk: 1,
            chatSession: 1,
            isFromMe: false,
            date: now.addingTimeInterval(-60),
            text: "WAL committed WhatsApp row",
            stanzaID: "WA-WAL-1"
        )

        // Open an uncommitted writer transaction concurrently.
        try fixture.exec("BEGIN IMMEDIATE;")
        try fixture.insertMessage(
            pk: 2,
            chatSession: 1,
            isFromMe: false,
            date: now,
            text: "WAL uncommitted row",
            stanzaID: "WA-WAL-2"
        )

        let reader = WhatsAppDesktopDBReader(
            databaseURL: fixture.dbURL,
            openStrategy: .directWithSnapshotFallback,
            busyTimeoutMs: 50
        )
        let first = try reader.collectIncremental(into: store, limit: 100)
        XCTAssertEqual(first.messagesIngested, 1)
        XCTAssertEqual(first.cursorValue, "1")

        try fixture.exec("COMMIT;")
        let second = try reader.collectIncremental(into: store, limit: 100)
        XCTAssertEqual(second.messagesIngested, 1)
        XCTAssertEqual(second.cursorValue, "2")
    }

    func testMissingDatabaseAndSchemaDriftThrowNonPIILocalCollectorErrors() throws {
        let store = try ArchiveStore.inMemory()

        // 1. Missing database
        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-missing-wa-\(UUID().uuidString).sqlite")
        let missingReader = WhatsAppDesktopDBReader(databaseURL: missingURL)
        XCTAssertEqual(missingReader.accessStatus(), .missingDatabase)
        XCTAssertThrowsError(try missingReader.collectIncremental(into: store, limit: 50)) { error in
            guard let collectorError = error as? LocalCollectorError else {
                XCTFail("Expected LocalCollectorError")
                return
            }
            XCTAssertEqual(collectorError.code, .databaseNotFound)
            XCTAssertFalse(collectorError.description.contains(missingURL.lastPathComponent))
        }

        // 2. Schema drift (missing required ZWACHATSESSION table)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-drift-wa-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let driftURL = dir.appendingPathComponent("ChatStorage.sqlite")

        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(driftURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
        XCTAssertEqual(
            sqlite3_exec(
                handle,
                "CREATE TABLE ZWAMESSAGE (Z_PK INTEGER PRIMARY KEY, ZCHATSESSION INTEGER, ZISFROMME INTEGER, ZMESSAGEDATE REAL, ZTEXT TEXT);",
                nil,
                nil,
                nil
            ),
            SQLITE_OK
        )
        sqlite3_close(handle)

        let driftReader = WhatsAppDesktopDBReader(databaseURL: driftURL)
        XCTAssertThrowsError(try driftReader.collectIncremental(into: store, limit: 50)) { error in
            guard let collectorError = error as? LocalCollectorError else {
                XCTFail("Expected LocalCollectorError")
                return
            }
            XCTAssertEqual(collectorError.code, .schemaDrift)
        }
    }
    #endif
}
