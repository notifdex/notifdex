import XCTest
import Foundation
@testable import NotifdexArchive

final class Phase3FoundationTests: XCTestCase {

    // MARK: - SafeZIPArchiveReader Tests

    func testSafeZIPArchiveReaderExtractsStoredAndDeflatedEntries() throws {
        let reader = SafeZIPArchiveReader()
        let firstPayload = Data("From,To,Date,Content\nAlice,Bob,2026-12-20,Hello from LinkedIn!\n".utf8)
        let secondPayload = Data(String(repeating: "Notifdex official export payload line.\n", count: 200).utf8)

        let storedZIP = SafeZIPArchiveReader.makeStoredZIP(entries: [
            (path: "messages.csv", data: firstPayload),
            (path: "nested/folder/chat.txt", data: secondPayload)
        ])
        let storedEntries = try reader.readEntries(from: storedZIP)
        XCTAssertEqual(storedEntries.count, 2)
        XCTAssertEqual(storedEntries[0].relativePath, "messages.csv")
        XCTAssertEqual(storedEntries[0].data, firstPayload)
        XCTAssertEqual(storedEntries[1].relativePath, "nested/folder/chat.txt")
        XCTAssertEqual(storedEntries[1].data, secondPayload)

        let deflatedZIP = try SafeZIPArchiveReader.makeDeflatedZIP(entries: [
            (path: "messages/inbox/thread_1/message_1.json", data: secondPayload),
            (path: "empty.txt", data: Data())
        ])
        let deflatedEntries = try reader.readEntries(from: deflatedZIP)
        XCTAssertEqual(deflatedEntries.count, 2)
        XCTAssertEqual(deflatedEntries[0].relativePath, "messages/inbox/thread_1/message_1.json")
        XCTAssertEqual(deflatedEntries[0].data, secondPayload)
        XCTAssertEqual(deflatedEntries[1].relativePath, "empty.txt")
        XCTAssertEqual(deflatedEntries[1].data, Data())
    }

    func testSafeZIPArchiveReaderRejectsZipSlipPaths() {
        let reader = SafeZIPArchiveReader()
        let maliciousPaths = [
            "../evil.txt",
            "nested/../../evil.txt",
            "/etc/passwd",
            "\\Windows\\System32\\evil.dll",
            "C:evil.txt",
            "good/sub\0evil.txt"
        ]

        for badPath in maliciousPaths {
            let zipData = SafeZIPArchiveReader.makeStoredZIP(entries: [
                (path: badPath, data: Data("pwned".utf8))
            ])
            XCTAssertThrowsError(try reader.readEntries(from: zipData), "Expected zipSlipDetected for \(badPath)") { error in
                XCTAssertEqual(error as? OfficialExportImportError, .zipSlipDetected)
            }
        }
    }

    func testSafeZIPArchiveReaderEnforcesEntrySizeTotalSizeAndEntryCountCaps() throws {
        // 1. maxEntryUncompressedBytes
        let smallEntryReader = SafeZIPArchiveReader(
            maxTotalUncompressedBytes: 10_000,
            maxEntryUncompressedBytes: 100,
            maxEntryCount: 50
        )
        let bigEntryZIP = try SafeZIPArchiveReader.makeDeflatedZIP(entries: [
            (path: "oversized.txt", data: Data(repeating: 0x41, count: 150))
        ])
        XCTAssertThrowsError(try smallEntryReader.readEntries(from: bigEntryZIP)) { error in
            XCTAssertEqual(error as? OfficialExportImportError, .entryTooLarge)
        }

        // 2. maxTotalUncompressedBytes
        let smallTotalReader = SafeZIPArchiveReader(
            maxTotalUncompressedBytes: 250,
            maxEntryUncompressedBytes: 200,
            maxEntryCount: 50
        )
        let bigTotalZIP = SafeZIPArchiveReader.makeStoredZIP(entries: [
            (path: "part1.txt", data: Data(repeating: 0x41, count: 150)),
            (path: "part2.txt", data: Data(repeating: 0x42, count: 150))
        ])
        XCTAssertThrowsError(try smallTotalReader.readEntries(from: bigTotalZIP)) { error in
            XCTAssertEqual(error as? OfficialExportImportError, .archiveTooLarge)
        }

        // 3. maxEntryCount
        let smallCountReader = SafeZIPArchiveReader(
            maxTotalUncompressedBytes: 100_000,
            maxEntryUncompressedBytes: 10_000,
            maxEntryCount: 2
        )
        let tooManyZIP = SafeZIPArchiveReader.makeStoredZIP(entries: [
            (path: "a.txt", data: Data("a".utf8)),
            (path: "b.txt", data: Data("b".utf8)),
            (path: "c.txt", data: Data("c".utf8))
        ])
        XCTAssertThrowsError(try smallCountReader.readEntries(from: tooManyZIP)) { error in
            XCTAssertEqual(error as? OfficialExportImportError, .tooManyEntries)
        }
    }

    func testSafeZIPArchiveReaderRejectsZipBombCompressionRatio() throws {
        // 512 KB of identical zeroes deflates to < 1 KB (ratio > 500x).
        let bombData = Data(repeating: 0x00, count: 512 * 1024)
        let bombZIP = try SafeZIPArchiveReader.makeDeflatedZIP(entries: [
            (path: "bomb.json", data: bombData)
        ])
        let reader = SafeZIPArchiveReader(
            maxTotalUncompressedBytes: 10 * 1024 * 1024,
            maxEntryUncompressedBytes: 10 * 1024 * 1024,
            maxEntryCount: 100,
            maxCompressionRatio: 100.0
        )
        XCTAssertThrowsError(try reader.readEntries(from: bombZIP)) { error in
            XCTAssertEqual(error as? OfficialExportImportError, .entryTooLarge)
        }
    }

    func testOfficialExportSourceKindMetadata() {
        XCTAssertEqual(OfficialExportSourceKind.linkedin.providerID, "linkedin_export")
        XCTAssertEqual(OfficialExportSourceKind.linkedin.appID, "LinkedIn")
        XCTAssertEqual(OfficialExportSourceKind.instagram.providerID, "instagram_export")
        XCTAssertEqual(OfficialExportSourceKind.instagram.appID, "Instagram")
        XCTAssertEqual(OfficialExportSourceKind.whatsapp.providerID, "whatsapp_export")
        XCTAssertEqual(OfficialExportSourceKind.whatsapp.appID, "WhatsApp")
        XCTAssertEqual(OfficialExportSourceKind.discord.providerID, "discord_export")
        XCTAssertEqual(OfficialExportSourceKind.discord.appID, "Discord")
    }

    // MARK: - ArchiveStore.upgradeHandoffMessageIfMatched Tests

    func testUpgradeHandoffMessageMatchesSyntheticConversationAndPreservesObservationLink() throws {
        let store = try ArchiveStore.inMemory()
        let baseDate = Date(timeIntervalSince1970: 1_766_800_000)

        // 1. Journal a synthetic handoff reply linked to observation 42.
        let syntheticConvID = "handoff::obs::42"
        let handoffMsg = try store.recordHandoffReply(
            conversationID: syntheticConvID,
            appID: "Messages",
            subject: "Alice",
            senderHandle: "self",
            bodyPlain: "  Sounds good,\nsee you   at 5!  ",
            sentAt: baseDate,
            observationID: 42,
            participants: [
                ArchiveParticipant(
                    conversationID: syntheticConvID,
                    normalizedHandle: "messages:+15551234567",
                    displayName: "Alice"
                )
            ]
        )
        XCTAssertEqual(handoffMsg.direction, .outboundHandoffUnconfirmed)

        // 2. Local collector creates the real confirmed conversation.
        let confirmedAccount = ConnectorAccount(
            accountID: "local::imessage",
            providerID: "imessage_local",
            accountHandle: "local:imessage",
            enabledCapabilities: [.historyRead]
        )
        try store.upsertAccount(confirmedAccount)
        let confirmedConvID = "imessage::chat::99"
        try store.upsertConversation(
            ArchiveConversation(
                conversationID: confirmedConvID,
                accountID: confirmedAccount.accountID,
                appID: "Messages",
                providerThreadID: "chat99",
                subject: "Alice",
                lastMessageAt: baseDate.addingTimeInterval(-300),
                isGroup: false
            )
        )

        // 3. Upgrade matched handoff within +180s (inside ±600s) with whitespace-normalized body.
        let confirmedSentAt = baseDate.addingTimeInterval(180)
        let upgraded = try store.upgradeHandoffMessageIfMatched(
            appID: "messages", // case-insensitive match
            participantHandles: ["imessage:+15551234567"], // matches via normalized/bare overlap
            bodyPlain: "Sounds good, see you at 5!",
            confirmedProviderMessageID: "guid-imessage-1001",
            confirmedConversationID: confirmedConvID,
            sentAt: confirmedSentAt
        )
        XCTAssertTrue(upgraded)

        // 4. Verify upgraded row state on the confirmed conversation.
        let confirmedMessages = try store.messages(conversationID: confirmedConvID)
        XCTAssertEqual(confirmedMessages.count, 1)
        XCTAssertEqual(confirmedMessages[0].messageID, handoffMsg.messageID)
        XCTAssertEqual(confirmedMessages[0].conversationID, confirmedConvID)
        XCTAssertEqual(confirmedMessages[0].providerMessageID, "guid-imessage-1001")
        XCTAssertEqual(confirmedMessages[0].direction, .outbound)
        XCTAssertEqual(confirmedMessages[0].sendState, .synced)
        XCTAssertEqual(confirmedMessages[0].sourceTier, .localBridge)
        XCTAssertEqual(confirmedMessages[0].sentAt.timeIntervalSince1970, confirmedSentAt.timeIntervalSince1970, accuracy: 0.001)

        // 5. Observation link now resolves to the confirmed conversation!
        let resolvedThread = try store.thread(forObservationID: 42)
        XCTAssertNotNil(resolvedThread)
        XCTAssertEqual(resolvedThread?.conversation.conversationID, confirmedConvID)
        XCTAssertEqual(resolvedThread?.matchedLink?.conversationID, confirmedConvID)
        XCTAssertEqual(resolvedThread?.matchedLink?.archiveMessageID, handoffMsg.messageID)

        // 6. Empty synthetic `handoff::obs::42` conversation was cleaned up automatically.
        XCTAssertNil(try store.conversation(id: syntheticConvID))
    }

    func testUpgradeHandoffMessageHandlesUniqueProviderMessageIDCollisionCleanly() throws {
        let store = try ArchiveStore.inMemory()
        let baseDate = Date(timeIntervalSince1970: 1_766_800_000)

        let syntheticConvID = "handoff::obs::77"
        _ = try store.recordHandoffReply(
            conversationID: syntheticConvID,
            appID: "WhatsApp",
            senderHandle: "self",
            bodyPlain: "On my way",
            sentAt: baseDate,
            observationID: 77,
            participants: [
                ArchiveParticipant(
                    conversationID: syntheticConvID,
                    normalizedHandle: "whatsapp:+15559990000",
                    displayName: "Bob"
                )
            ]
        )

        try store.upsertAccount(
            ConnectorAccount(
                accountID: "local::whatsapp",
                providerID: "whatsapp_local",
                accountHandle: "local:whatsapp"
            )
        )
        let confirmedConvID = "whatsapp::chat::5"
        try store.upsertConversation(
            ArchiveConversation(
                conversationID: confirmedConvID,
                accountID: "local::whatsapp",
                appID: "WhatsApp",
                providerThreadID: "15559990000@s.whatsapp.net",
                subject: "Bob",
                lastMessageAt: baseDate,
                isGroup: false
            )
        )

        // Canonical message was already ingested with the same (conversation_id, provider_message_id).
        let canonicalMessage = ArchiveMessage(
            messageID: "wa::msg::500",
            conversationID: confirmedConvID,
            providerMessageID: "WA-STANZA-500",
            sourceTier: .localBridge,
            direction: .outbound,
            senderHandle: "self",
            bodyPlain: "On my way",
            sentAt: baseDate.addingTimeInterval(30),
            sendState: .synced
        )
        try store.upsertMessages([canonicalMessage])

        let upgraded = try store.upgradeHandoffMessageIfMatched(
            appID: "WhatsApp",
            participantHandles: ["whatsapp:+15559990000"],
            bodyPlain: "On my way",
            confirmedProviderMessageID: "WA-STANZA-500",
            confirmedConversationID: confirmedConvID,
            sentAt: baseDate.addingTimeInterval(30)
        )
        XCTAssertTrue(upgraded)

        // Only the canonical row remains (no duplicates, no UNIQUE constraint violation).
        let confirmedMessages = try store.messages(conversationID: confirmedConvID)
        XCTAssertEqual(confirmedMessages.count, 1)
        XCTAssertEqual(confirmedMessages[0].messageID, "wa::msg::500")

        // Observation 77 link migrated cleanly to the canonical message and confirmed conversation.
        let thread = try store.thread(forObservationID: 77)
        XCTAssertEqual(thread?.conversation.conversationID, confirmedConvID)
        XCTAssertEqual(thread?.matchedLink?.archiveMessageID, "wa::msg::500")
        XCTAssertNil(try store.conversation(id: syntheticConvID))
    }

    func testUpgradeHandoffMessageRejectsOutOfWindowMismatchedBodyAndMismatchedParticipant() throws {
        let store = try ArchiveStore.inMemory()
        let baseDate = Date(timeIntervalSince1970: 1_766_800_000)

        let syntheticConvID = "handoff::obs::88"
        _ = try store.recordHandoffReply(
            conversationID: syntheticConvID,
            appID: "Messages",
            senderHandle: "self",
            bodyPlain: "Let's meet tomorrow",
            sentAt: baseDate,
            observationID: 88,
            participants: [
                ArchiveParticipant(
                    conversationID: syntheticConvID,
                    normalizedHandle: "messages:+15551112222",
                    displayName: "Carol"
                )
            ]
        )

        try store.upsertAccount(
            ConnectorAccount(
                accountID: "local::imessage",
                providerID: "imessage_local",
                accountHandle: "local:imessage"
            )
        )
        let confirmedConvID = "imessage::chat::12"
        try store.upsertConversation(
            ArchiveConversation(
                conversationID: confirmedConvID,
                accountID: "local::imessage",
                appID: "Messages",
                providerThreadID: "chat12",
                subject: "Carol",
                lastMessageAt: baseDate,
                isGroup: false
            )
        )

        // 1. Out of ±600s window (+601s)
        XCTAssertFalse(
            try store.upgradeHandoffMessageIfMatched(
                appID: "Messages",
                participantHandles: ["messages:+15551112222"],
                bodyPlain: "Let's meet tomorrow",
                confirmedProviderMessageID: "guid-1",
                confirmedConversationID: confirmedConvID,
                sentAt: baseDate.addingTimeInterval(601),
                windowSeconds: 600
            )
        )

        // 2. Mismatched body
        XCTAssertFalse(
            try store.upgradeHandoffMessageIfMatched(
                appID: "Messages",
                participantHandles: ["messages:+15551112222"],
                bodyPlain: "Different text",
                confirmedProviderMessageID: "guid-2",
                confirmedConversationID: confirmedConvID,
                sentAt: baseDate.addingTimeInterval(10)
            )
        )

        // 3. Mismatched participant
        XCTAssertFalse(
            try store.upgradeHandoffMessageIfMatched(
                appID: "Messages",
                participantHandles: ["messages:+15559998888"],
                bodyPlain: "Let's meet tomorrow",
                confirmedProviderMessageID: "guid-3",
                confirmedConversationID: confirmedConvID,
                sentAt: baseDate.addingTimeInterval(10)
            )
        )

        // 4. Mismatched appID
        XCTAssertFalse(
            try store.upgradeHandoffMessageIfMatched(
                appID: "WhatsApp",
                participantHandles: ["messages:+15551112222"],
                bodyPlain: "Let's meet tomorrow",
                confirmedProviderMessageID: "guid-4",
                confirmedConversationID: confirmedConvID,
                sentAt: baseDate.addingTimeInterval(10)
            )
        )

        // Original unconfirmed handoff remains untouched.
        let remaining = try store.messages(conversationID: syntheticConvID)
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining[0].direction, .outboundHandoffUnconfirmed)
    }

    func testSafeZIPArchiveReaderRejectsCorruptedCRC32AndReadsFromDiskURL() throws {
        let payload = Data("WhatsApp official export test body".utf8)
        var zipData = SafeZIPArchiveReader.makeStoredZIP(entries: [
            (path: "dir/", data: Data()),
            (path: "dir/_chat.txt", data: payload)
        ])

        let reader = SafeZIPArchiveReader()
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-zip-test-\(UUID().uuidString).zip")
        try zipData.write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let entries = try reader.readEntries(from: tempURL)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].relativePath, "dir/_chat.txt")
        XCTAssertEqual(entries[0].data, payload)

        // Flip a byte inside the stored payload to trigger CRC-32 failure.
        if let range = zipData.range(of: payload) {
            zipData[range.lowerBound] ^= 0xFF
            XCTAssertThrowsError(try reader.readEntries(from: zipData)) { error in
                XCTAssertEqual(error as? OfficialExportImportError, .invalidArchive)
            }
        } else {
            XCTFail("Expected stored payload bytes in archive")
        }
    }

    func testUpgradeHandoffMessageMatchesSameConversationWithoutParticipantsAndPreservesRealConversation() throws {
        let store = try ArchiveStore.inMemory()
        let baseDate = Date(timeIntervalSince1970: 1_766_850_000)

        try store.upsertAccount(
            ConnectorAccount(
                accountID: "local::mail",
                providerID: "apple_mail_local",
                accountHandle: "local:mail"
            )
        )
        let realConvID = "mail::thread::404"
        try store.upsertConversation(
            ArchiveConversation(
                conversationID: realConvID,
                accountID: "local::mail",
                appID: "Mail",
                providerThreadID: "thread-404",
                subject: "Q4 Review",
                lastMessageAt: baseDate.addingTimeInterval(-60),
                isGroup: false
            )
        )

        let handoff = try store.recordHandoffReply(
            conversationID: realConvID,
            accountID: "local::mail",
            appID: "Mail",
            senderHandle: "self",
            bodyPlain: "Sending the slides now.",
            sentAt: baseDate
        )
        XCTAssertEqual(handoff.direction, .outboundHandoffUnconfirmed)

        // Empty participantHandles still matches when conversationID == confirmedConversationID.
        let upgraded = try store.upgradeHandoffMessageIfMatched(
            appID: "Mail",
            participantHandles: [],
            bodyPlain: "Sending the slides now.",
            confirmedProviderMessageID: "rfc822-<msg-404@example.com>",
            confirmedConversationID: realConvID,
            sentAt: baseDate.addingTimeInterval(45)
        )
        XCTAssertTrue(upgraded)

        let msgs = try store.messages(conversationID: realConvID)
        XCTAssertEqual(msgs.count, 1)
        XCTAssertEqual(msgs[0].direction, .outbound)
        XCTAssertEqual(msgs[0].sourceTier, .localBridge)
        XCTAssertEqual(msgs[0].providerMessageID, "rfc822-<msg-404@example.com>")
        XCTAssertNotNil(try store.conversation(id: realConvID))
    }
}
