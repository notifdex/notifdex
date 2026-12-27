import XCTest
import Foundation
@testable import NotifdexArchive

final class ExportImporterTests: XCTestCase {

    // MARK: - LinkedIn Official Export

    func testLinkedInMultiLineQuotedCSVAndDirectionInference() throws {
        let csv = """
        \u{FEFF}Conversation ID,From,To,Date,Subject,Content
        conv-li-1,"Alice Rivera","Bob Chen",2026-03-14 15:30:45 UTC,"Intro, Q2","Hi Bob,
        Let's review the ""Q2 roadmap"", shall we?"
        conv-li-1,"Bob Chen","Alice Rivera",2026-03-14T16:05:00Z,"Re: Intro, Q2","Sounds great, Alice!
        Line two with, commas, and ""quotes""."
        conv-li-2,"Carol Patel","Alice Rivera, Bob Chen",2026-03-15 09:00:00 UTC,"Team Sync","Group kickoff at 10am"
        """

        let zipData = try SafeZIPArchiveReader.makeDeflatedZIP(entries: [
            (path: "Connections.csv", data: Data("First Name,Last Name,Email\nBob,Chen,bob@example.com\n".utf8)),
            (path: "export/messages.csv", data: Data(csv.utf8))
        ])
        let zipURL = try writeTempFile(data: zipData, ext: "zip")
        defer { try? FileManager.default.removeItem(at: zipURL) }

        let store = try ArchiveStore.inMemory()
        let importer = ArchiveExportImporter()

        let summary = try importer.importFile(
            at: zipURL,
            into: store,
            ownerHandleHint: "alice rivera"
        )

        XCTAssertEqual(summary.sourceKind, .linkedin)
        XCTAssertEqual(summary.conversationsImported, 2)
        XCTAssertEqual(summary.messagesImported, 3)
        XCTAssertEqual(summary.duplicatesSkipped, 0)

        let accounts = try store.listAccounts(providerID: "linkedin_export")
        XCTAssertEqual(accounts.count, 1)
        XCTAssertEqual(accounts[0].enabledCapabilities, [.historyRead])
        XCTAssertEqual(accounts[0].accountHandle, "linkedin:alice rivera")

        let convs = try store.listConversations(appID: "LinkedIn")
        XCTAssertEqual(convs.count, 2)

        guard let dmSummary = convs.first(where: { $0.conversation.providerThreadID == "conv-li-1" }),
              let groupSummary = convs.first(where: { $0.conversation.providerThreadID == "conv-li-2" }) else {
            XCTFail("Expected both LinkedIn conversations")
            return
        }

        XCTAssertEqual(dmSummary.conversation.appID, "LinkedIn")
        XCTAssertEqual(dmSummary.conversation.subject, "Intro, Q2")
        XCTAssertFalse(dmSummary.conversation.isGroup)
        XCTAssertTrue(groupSummary.conversation.isGroup)

        let dmMessages = try store.messages(conversationID: dmSummary.conversation.conversationID)
        XCTAssertEqual(dmMessages.count, 2)

        XCTAssertEqual(dmMessages[0].sourceTier, .userExport)
        XCTAssertEqual(dmMessages[0].direction, .outbound)
        XCTAssertEqual(dmMessages[0].senderHandle, "linkedin:alice rivera")
        XCTAssertEqual(dmMessages[0].bodyPlain, "Hi Bob,\nLet's review the \"Q2 roadmap\", shall we?")

        XCTAssertEqual(dmMessages[1].sourceTier, .userExport)
        XCTAssertEqual(dmMessages[1].direction, .inbound)
        XCTAssertEqual(dmMessages[1].senderHandle, "linkedin:bob chen")
        XCTAssertEqual(dmMessages[1].bodyPlain, "Sounds great, Alice!\nLine two with, commas, and \"quotes\".")
    }

    // MARK: - Instagram Official Export & Meta Mojibake Repair

    func testInstagramFixMetaMojibakeRepairsLatin1UTF8AndPreservesValidUnicode() {
        // Mojibake emoji: 😀 (UTF-8: F0 9F 98 80)
        XCTAssertEqual(InstagramExportParser.fixMetaMojibake("\u{00f0}\u{009f}\u{0098}\u{0080}"), "😀")
        // Mojibake accented text: Café (UTF-8: 43 61 66 C3 A9)
        XCTAssertEqual(InstagramExportParser.fixMetaMojibake("Caf\u{00c3}\u{00a9}"), "Café")
        // Combined accented + emoji mojibake
        XCTAssertEqual(
            InstagramExportParser.fixMetaMojibake("R\u{00c3}\u{00a9}sum\u{00c3}\u{00a9} ready \u{00f0}\u{009f}\u{008e}\u{0089}"),
            "Résumé ready 🎉"
        )

        // Already-valid non-mojibake Unicode MUST remain intact.
        XCTAssertEqual(InstagramExportParser.fixMetaMojibake("Café"), "Café")
        XCTAssertEqual(InstagramExportParser.fixMetaMojibake("😀"), "😀")
        XCTAssertEqual(InstagramExportParser.fixMetaMojibake("Hello 日本語 — naïve über Café 🎉"), "Hello 日本語 — naïve über Café 🎉")
        XCTAssertEqual(InstagramExportParser.fixMetaMojibake("Plain ASCII message"), "Plain ASCII message")
        XCTAssertEqual(InstagramExportParser.fixMetaMojibake(""), "")
    }

    func testInstagramDYIJSONImportWithMultiPartThreadAndMojibake() throws {
        let part1JSON = #"""
        {
          "participants": [
            { "name": "Caf\u00c3\u00a9 Owner" },
            { "name": "Jordan" }
          ],
          "messages": [
            {
              "sender_name": "Caf\u00c3\u00a9 Owner",
              "timestamp_ms": 1765000020000,
              "content": "See you at the Caf\u00c3\u00a9 \u00f0\u009f\u0098\u0080"
            }
          ],
          "title": "Caf\u00c3\u00a9 Owner",
          "thread_path": "inbox/cafeowner_98765"
        }
        """#

        let part2JSON = #"""
        {
          "participants": [
            { "name": "Caf\u00c3\u00a9 Owner" },
            { "name": "Jordan" }
          ],
          "messages": [
            {
              "sender_name": "Jordan",
              "timestamp_ms": 1765000005000,
              "content": "Are you open today?"
            }
          ],
          "title": "Caf\u00c3\u00a9 Owner",
          "thread_path": "inbox/cafeowner_98765"
        }
        """#

        let zipData = try SafeZIPArchiveReader.makeDeflatedZIP(entries: [
            (path: "messages/inbox/cafeowner_98765/message_1.json", data: Data(part1JSON.utf8)),
            (path: "messages/inbox/cafeowner_98765/message_2.json", data: Data(part2JSON.utf8))
        ])

        let zipURL = try writeTempFile(data: zipData, ext: "zip")
        defer { try? FileManager.default.removeItem(at: zipURL) }

        let store = try ArchiveStore.inMemory()
        let importer = ArchiveExportImporter()
        let summary = try importer.importFile(
            at: zipURL,
            into: store,
            ownerHandleHint: "Jordan"
        )

        XCTAssertEqual(summary.sourceKind, .instagram)
        XCTAssertEqual(summary.conversationsImported, 1)
        XCTAssertEqual(summary.messagesImported, 2)
        XCTAssertEqual(summary.duplicatesSkipped, 0)

        let convs = try store.listConversations(appID: "Instagram")
        XCTAssertEqual(convs.count, 1)
        XCTAssertEqual(convs[0].conversation.subject, "Café Owner")
        XCTAssertEqual(convs[0].conversation.providerThreadID, "inbox/cafeowner_98765")

        let participantHandles = Set(convs[0].participants.map(\.normalizedHandle))
        XCTAssertTrue(participantHandles.contains("instagram:café owner"))
        XCTAssertTrue(participantHandles.contains("instagram:jordan"))

        let messages = try store.messages(conversationID: convs[0].conversation.conversationID)
        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual(messages[0].direction, .outbound)
        XCTAssertEqual(messages[0].senderHandle, "instagram:jordan")
        XCTAssertEqual(messages[0].bodyPlain, "Are you open today?")
        XCTAssertEqual(messages[0].sourceTier, .userExport)

        XCTAssertEqual(messages[1].direction, .inbound)
        XCTAssertEqual(messages[1].senderHandle, "instagram:café owner")
        XCTAssertEqual(messages[1].bodyPlain, "See you at the Café 😀")
        XCTAssertEqual(messages[1].sourceTier, .userExport)
    }

    // MARK: - WhatsApp Official Export (iOS & Android, Standalone .txt & .zip)

    func testWhatsAppiOSFormatInsideZIPWithBidiMarksMultiLineAndSystemNotice() throws {
        let chatText = [
            "\u{200E}[3/15/26, 2:29:00\u{202F}PM] \u{200E}Messages and calls are end-to-end encrypted. No one outside of this chat can read them.",
            "\u{200E}[3/15/26, 2:30:10\u{202F}PM] Maya: Hey! Are we still on for dinner?",
            "Here is the address: 123 Main St",
            "Let me know when you leave.",
            "[3/15/26, 2:31:05\u{00A0}PM] Alex: Yes! Leaving in 10 mins.",
            "[3/15/26, 2:32:00 PM] Maya changed the group icon"
        ].joined(separator: "\n")

        let zipData = try SafeZIPArchiveReader.makeDeflatedZIP(entries: [
            (path: "WhatsApp Chat with Maya/_chat.txt", data: Data(chatText.utf8)),
            (path: "WhatsApp Chat with Maya/00000001-PHOTO.jpg", data: Data([0xFF, 0xD8, 0xFF, 0xE0]))
        ])

        let zipURL = try writeTempFile(data: zipData, ext: "zip")
        defer { try? FileManager.default.removeItem(at: zipURL) }

        let store = try ArchiveStore.inMemory()
        let importer = ArchiveExportImporter()
        let summary = try importer.importFile(at: zipURL, into: store, ownerHandleHint: "Alex")

        XCTAssertEqual(summary.sourceKind, .whatsapp)
        XCTAssertEqual(summary.conversationsImported, 1)
        XCTAssertEqual(summary.messagesImported, 2)
        XCTAssertEqual(summary.duplicatesSkipped, 0)

        let convs = try store.listConversations(appID: "WhatsApp")
        XCTAssertEqual(convs.count, 1)
        XCTAssertEqual(convs[0].conversation.subject, "Maya")

        let messages = try store.messages(conversationID: convs[0].conversation.conversationID)
        XCTAssertEqual(messages.count, 2)

        XCTAssertEqual(messages[0].senderHandle, "whatsapp:maya")
        XCTAssertEqual(messages[0].direction, .inbound)
        XCTAssertEqual(messages[0].sourceTier, .userExport)
        XCTAssertEqual(
            messages[0].bodyPlain,
            "Hey! Are we still on for dinner?\nHere is the address: 123 Main St\nLet me know when you leave."
        )

        XCTAssertEqual(messages[1].senderHandle, "whatsapp:alex")
        XCTAssertEqual(messages[1].direction, .outbound)
        XCTAssertEqual(messages[1].bodyPlain, "Yes! Leaving in 10 mins.")
    }

    func testWhatsAppAndroidFormatStandaloneTextFileWith24HourAnd12HourVariants() throws {
        let androidChat = [
            "25/12/2025, 14:29 - Messages and calls are end-to-end encrypted.",
            "25/12/2025, 14:30 - Priya: Merry Christmas!",
            "Hope you're having a great day.",
            "\u{200F}25/12/2025, 14:35 - Sam: You too! Catch up soon."
        ].joined(separator: "\r\n")

        let txtURL = try writeTempFile(data: Data(androidChat.utf8), fileName: "WhatsApp Chat with Priya.txt")
        defer { try? FileManager.default.removeItem(at: txtURL) }

        let store = try ArchiveStore.inMemory()
        let importer = ArchiveExportImporter()
        let summary = try importer.importFile(at: txtURL, into: store, ownerHandleHint: "Sam")

        XCTAssertEqual(summary.sourceKind, .whatsapp)
        XCTAssertEqual(summary.conversationsImported, 1)
        XCTAssertEqual(summary.messagesImported, 2)

        let convs = try store.listConversations(appID: "WhatsApp")
        XCTAssertEqual(convs.count, 1)
        XCTAssertEqual(convs[0].conversation.subject, "Priya")

        let messages = try store.messages(conversationID: convs[0].conversation.conversationID)
        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual(messages[0].senderHandle, "whatsapp:priya")
        XCTAssertEqual(messages[0].direction, .inbound)
        XCTAssertEqual(messages[0].bodyPlain, "Merry Christmas!\nHope you're having a great day.")
        XCTAssertEqual(messages[1].senderHandle, "whatsapp:sam")
        XCTAssertEqual(messages[1].direction, .outbound)
        XCTAssertEqual(messages[1].bodyPlain, "You too! Catch up soon.")

        // Verify 25/12/2025 was parsed unambiguously as Dec 25, 2025 14:30 UTC.
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: messages[0].sentAt)
        XCTAssertEqual(comps.year, 2025)
        XCTAssertEqual(comps.month, 12)
        XCTAssertEqual(comps.day, 25)
        XCTAssertEqual(comps.hour, 14)
        XCTAssertEqual(comps.minute, 30)
    }

    // MARK: - Discord GDPR Package (index.json + CSV & JSON channels)

    func testDiscordGDPRPackageWithIndexJSONCSVAndJSONChannels() throws {
        let indexJSON = """
        {
          "111111111111111111": "Direct Message with elena",
          "222222222222222222": "engineering in Notifdex HQ",
          "333333333333333333": null
        }
        """

        let dmCSV = """
        ID,Timestamp,Contents,Attachments
        900000000000000001,2026-04-01 12:00:00,"Hey Elena,
        here is the ""draft""!",
        900000000000000002,2026-04-01 12:05:30,"",https://cdn.discordapp.com/attachments/1/2/spec.pdf
        """

        let guildJSON = """
        [
          {
            "ID": 900000000000000010,
            "Timestamp": "2026-04-01 13:00:00",
            "Contents": "Shipping Phase 3 today!",
            "Attachments": ""
          },
          {
            "ID": "900000000000000011",
            "Timestamp": "2026-04-01T13:15:00Z",
            "Contents": "All tests green.",
            "Attachments": ""
          }
        ]
        """

        let zipData = try SafeZIPArchiveReader.makeDeflatedZIP(entries: [
            (path: "messages/index.json", data: Data(indexJSON.utf8)),
            (path: "messages/c111111111111111111/messages.csv", data: Data(dmCSV.utf8)),
            (path: "messages/c222222222222222222/messages.json", data: Data(guildJSON.utf8))
        ])

        let zipURL = try writeTempFile(data: zipData, ext: "zip")
        defer { try? FileManager.default.removeItem(at: zipURL) }

        let store = try ArchiveStore.inMemory()
        let importer = ArchiveExportImporter()
        let summary = try importer.importFile(at: zipURL, into: store, ownerHandleHint: "devuser")

        XCTAssertEqual(summary.sourceKind, .discord)
        XCTAssertEqual(summary.conversationsImported, 2)
        XCTAssertEqual(summary.messagesImported, 4)
        XCTAssertEqual(summary.duplicatesSkipped, 0)

        let convs = try store.listConversations(appID: "Discord")
        XCTAssertEqual(convs.count, 2)

        guard let dmConv = convs.first(where: { $0.conversation.providerThreadID == "111111111111111111" }),
              let guildConv = convs.first(where: { $0.conversation.providerThreadID == "222222222222222222" }) else {
            XCTFail("Expected both Discord channels")
            return
        }

        XCTAssertEqual(dmConv.conversation.subject, "Direct Message with elena")
        XCTAssertFalse(dmConv.conversation.isGroup)
        XCTAssertTrue(dmConv.participants.map(\.normalizedHandle).contains("discord:elena"))
        XCTAssertTrue(dmConv.participants.map(\.normalizedHandle).contains("discord:devuser"))

        XCTAssertEqual(guildConv.conversation.subject, "engineering in Notifdex HQ")
        XCTAssertTrue(guildConv.conversation.isGroup)

        let dmMsgs = try store.messages(conversationID: dmConv.conversation.conversationID)
        XCTAssertEqual(dmMsgs.count, 2)
        XCTAssertEqual(dmMsgs[0].providerMessageID, "900000000000000001")
        XCTAssertEqual(dmMsgs[0].direction, .outbound)
        XCTAssertEqual(dmMsgs[0].sourceTier, .userExport)
        XCTAssertEqual(dmMsgs[0].bodyPlain, "Hey Elena,\nhere is the \"draft\"!")
        XCTAssertEqual(dmMsgs[1].providerMessageID, "900000000000000002")
        XCTAssertEqual(dmMsgs[1].bodyPlain, "https://cdn.discordapp.com/attachments/1/2/spec.pdf")

        let guildMsgs = try store.messages(conversationID: guildConv.conversation.conversationID)
        XCTAssertEqual(guildMsgs.count, 2)
        XCTAssertEqual(guildMsgs[0].providerMessageID, "900000000000000010")
        XCTAssertEqual(guildMsgs[0].direction, .outbound)
        XCTAssertEqual(guildMsgs[1].providerMessageID, "900000000000000011")
        XCTAssertEqual(guildMsgs[1].direction, .outbound)
    }

    // MARK: - Idempotent Re-Import & Observation Link Preservation

    func testIdempotentReImportProducesZeroDuplicatesAndPreservesObservationArchiveLinks() throws {
        let csv = """
        CONVERSATION ID,FROM,TO,DATE,SUBJECT,CONTENT
        conv-idem-1,Alice,Bob,2026-05-01 10:00:00 UTC,Sync,Message one
        conv-idem-1,Bob,Alice,2026-05-01 10:05:00 UTC,Sync,Message two
        conv-idem-1,Alice,Bob,2026-05-01 10:10:00 UTC,Sync,Message three
        """
        let csvURL = try writeTempFile(data: Data(csv.utf8), fileName: "messages.csv")
        defer { try? FileManager.default.removeItem(at: csvURL) }

        let store = try ArchiveStore.inMemory()
        let importer = ArchiveExportImporter()

        // First import
        let first = try importer.importFile(at: csvURL, into: store, ownerHandleHint: "Alice")
        XCTAssertEqual(first.sourceKind, .linkedin)
        XCTAssertEqual(first.conversationsImported, 1)
        XCTAssertEqual(first.messagesImported, 3)
        XCTAssertEqual(first.duplicatesSkipped, 0)

        let convs = try store.listConversations(appID: "LinkedIn")
        XCTAssertEqual(convs.count, 1)
        let convID = convs[0].conversation.conversationID
        let initialMessages = try store.messages(conversationID: convID)
        XCTAssertEqual(initialMessages.count, 3)

        // Attach a pre-existing observation_archive_link to message #2.
        let linkedMessage = initialMessages[1]
        let existingLink = ObservationArchiveLink(
            observationID: 9001,
            archiveMessageID: linkedMessage.messageID,
            conversationID: convID,
            matchMethod: .senderAndSnippet,
            confidence: .high
        )
        try store.upsertObservationLink(existingLink)

        // Second import of the EXACT same file
        let second = try importer.importFile(at: csvURL, into: store, ownerHandleHint: "Alice")
        XCTAssertEqual(second.sourceKind, .linkedin)
        XCTAssertEqual(second.conversationsImported, 0)
        XCTAssertEqual(second.messagesImported, 0)
        XCTAssertEqual(second.duplicatesSkipped, 3)

        // Zero duplicate rows in archive_messages
        let afterReimportMessages = try store.messages(conversationID: convID)
        XCTAssertEqual(afterReimportMessages.count, 3)
        XCTAssertEqual(afterReimportMessages.map(\.messageID), initialMessages.map(\.messageID))

        // Pre-existing observation_archive_links row MUST be completely preserved!
        let preservedLinks = try store.links(observationID: 9001)
        XCTAssertEqual(preservedLinks, [existingLink])
        let thread = try store.thread(forObservationID: 9001)
        XCTAssertEqual(thread?.conversation.conversationID, convID)
        XCTAssertEqual(thread?.matchedLink, existingLink)

        // Incremental export (same 3 messages + 1 new message)
        let incrementalCSV = csv + "\nconv-idem-1,Bob,Alice,2026-05-01 10:15:00 UTC,Sync,Message four\n"
        let incrementalURL = try writeTempFile(data: Data(incrementalCSV.utf8), fileName: "messages.csv")
        defer { try? FileManager.default.removeItem(at: incrementalURL) }

        let third = try importer.importFile(at: incrementalURL, into: store, ownerHandleHint: "Alice")
        XCTAssertEqual(third.conversationsImported, 1)
        XCTAssertEqual(third.messagesImported, 1)
        XCTAssertEqual(third.duplicatesSkipped, 3)
        XCTAssertEqual(try store.messages(conversationID: convID).count, 4)
        XCTAssertEqual(try store.links(observationID: 9001), [existingLink])
    }

    // MARK: - Security Guardrails End-to-End (Zip-Slip & Oversized Archive Rejection)

    func testImporterRejectsZipSlipEndToEnd() throws {
        let evilCSV = "CONVERSATION ID,FROM,TO,DATE,SUBJECT,CONTENT\nc1,A,B,2026-01-01 00:00:00 UTC,Hi,Payload\n"
        let maliciousZIP = SafeZIPArchiveReader.makeStoredZIP(entries: [
            (path: "../evil.csv", data: Data(evilCSV.utf8))
        ])
        let zipURL = try writeTempFile(data: maliciousZIP, ext: "zip")
        defer { try? FileManager.default.removeItem(at: zipURL) }

        let store = try ArchiveStore.inMemory()
        let importer = ArchiveExportImporter()

        XCTAssertThrowsError(try importer.importFile(at: zipURL, into: store)) { error in
            XCTAssertEqual(error as? OfficialExportImportError, .zipSlipDetected)
        }
        XCTAssertTrue(try store.listConversations().isEmpty)
    }

    func testImporterRejectsOversizedArchiveAndOversizedEntryEndToEnd() throws {
        let smallLimitReader = SafeZIPArchiveReader(
            maxTotalUncompressedBytes: 500,
            maxEntryUncompressedBytes: 300,
            maxEntryCount: 10
        )
        let importer = ArchiveExportImporter(zipReader: smallLimitReader)
        let store = try ArchiveStore.inMemory()

        // 1. Entry exceeds maxEntryUncompressedBytes (300 bytes)
        let bigEntryPayload = Data(String(repeating: "A", count: 400).utf8)
        let bigEntryZIP = try SafeZIPArchiveReader.makeDeflatedZIP(entries: [
            (path: "messages.csv", data: bigEntryPayload)
        ])
        let bigEntryURL = try writeTempFile(data: bigEntryZIP, ext: "zip")
        defer { try? FileManager.default.removeItem(at: bigEntryURL) }

        XCTAssertThrowsError(try importer.importFile(at: bigEntryURL, into: store)) { error in
            XCTAssertEqual(error as? OfficialExportImportError, .entryTooLarge)
        }

        // 2. Total archive exceeds maxTotalUncompressedBytes (500 bytes) across two valid entries
        let part1 = Data(String(repeating: "X", count: 280).utf8)
        let part2 = Data(String(repeating: "Y", count: 280).utf8)
        let bigTotalZIP = SafeZIPArchiveReader.makeStoredZIP(entries: [
            (path: "part1.txt", data: part1),
            (path: "part2.txt", data: part2)
        ])
        let bigTotalURL = try writeTempFile(data: bigTotalZIP, ext: "zip")
        defer { try? FileManager.default.removeItem(at: bigTotalURL) }

        XCTAssertThrowsError(try importer.importFile(at: bigTotalURL, into: store)) { error in
            XCTAssertEqual(error as? OfficialExportImportError, .archiveTooLarge)
        }

        // 3. Standalone oversized CSV file
        let bigCSVURL = try writeTempFile(data: bigEntryPayload, ext: "csv")
        defer { try? FileManager.default.removeItem(at: bigCSVURL) }

        XCTAssertThrowsError(try importer.importFile(at: bigCSVURL, into: store)) { error in
            XCTAssertEqual(error as? OfficialExportImportError, .entryTooLarge)
        }
    }

    func testImporterRejectsUnsupportedFileExtensionAndMismatchedSourceHint() throws {
        let store = try ArchiveStore.inMemory()
        let importer = ArchiveExportImporter()

        let pdfURL = try writeTempFile(data: Data("%PDF-1.7".utf8), ext: "pdf")
        defer { try? FileManager.default.removeItem(at: pdfURL) }

        XCTAssertThrowsError(try importer.importFile(at: pdfURL, into: store)) { error in
            XCTAssertEqual(error as? OfficialExportImportError, .unsupportedFormat)
        }

        let linkedInCSV = "CONVERSATION ID,FROM,TO,DATE,SUBJECT,CONTENT\nc1,Alice,Bob,2026-01-01 00:00:00 UTC,Sub,Hello\n"
        let csvURL = try writeTempFile(data: Data(linkedInCSV.utf8), ext: "csv")
        defer { try? FileManager.default.removeItem(at: csvURL) }

        XCTAssertThrowsError(
            try importer.importFile(at: csvURL, into: store, sourceKindHint: .discord)
        ) { error in
            XCTAssertEqual(error as? OfficialExportImportError, .unsupportedFormat)
        }
    }

    func testWhatsAppCoversEuropeanIOSAndUS12HourAndroidFormats() throws {
        let euroIOS = [
            "[25/12/2025, 14:30:05] Clara: Bonjour!",
            "[25/12/2025, 14:31:00] Lucas: Salut Clara!"
        ].joined(separator: "\n")

        let usAndroid = [
            "3/15/26, 9:05\u{202F}AM - Dana: Morning!",
            "3/15/26, 12:15\u{202F}PM - Omar: Good afternoon!"
        ].joined(separator: "\n")

        let parser = WhatsAppExportParser()

        let euroBatch = try parser.parse(
            files: [OfficialExportFileEntry(relativePath: "_chat.txt", data: Data(euroIOS.utf8))],
            ownerHandleHint: "Lucas"
        )
        XCTAssertEqual(euroBatch.messages.count, 2)
        XCTAssertEqual(euroBatch.messages[0].direction, .inbound)
        XCTAssertEqual(euroBatch.messages[1].direction, .outbound)

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let euroComps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: euroBatch.messages[0].sentAt)
        XCTAssertEqual(euroComps.year, 2025)
        XCTAssertEqual(euroComps.month, 12)
        XCTAssertEqual(euroComps.day, 25)
        XCTAssertEqual(euroComps.hour, 14)
        XCTAssertEqual(euroComps.minute, 30)
        XCTAssertEqual(euroComps.second, 5)

        let androidBatch = try parser.parse(
            files: [OfficialExportFileEntry(relativePath: "WhatsApp Chat with Dana.txt", data: Data(usAndroid.utf8))],
            ownerHandleHint: "Omar"
        )
        XCTAssertEqual(androidBatch.messages.count, 2)
        XCTAssertEqual(androidBatch.messages[0].direction, .inbound)
        XCTAssertEqual(androidBatch.messages[1].direction, .outbound)
        let noonComps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: androidBatch.messages[1].sentAt)
        XCTAssertEqual(noonComps.year, 2026)
        XCTAssertEqual(noonComps.month, 3)
        XCTAssertEqual(noonComps.day, 15)
        XCTAssertEqual(noonComps.hour, 12)
        XCTAssertEqual(noonComps.minute, 15)
    }

    func testAllFourParsersAreIdempotentOnReImportAndNonOverlappingDetection() throws {
        let store = try ArchiveStore.inMemory()
        let importer = ArchiveExportImporter()

        let linkedInEntries = [
            OfficialExportFileEntry(
                relativePath: "messages.csv",
                data: Data("CONVERSATION ID,FROM,TO,DATE,SUBJECT,CONTENT\nc1,Alice,Bob,2026-06-01 10:00:00 UTC,Sub,Hello LinkedIn\n".utf8)
            )
        ]
        let instagramEntries = [
            OfficialExportFileEntry(
                relativePath: "messages/inbox/t1/message_1.json",
                data: Data(#"{"participants":[{"name":"Alice"},{"name":"Bob"}],"messages":[{"sender_name":"Bob","timestamp_ms":1780000000000,"content":"Caf\u00c3\u00a9 \u00f0\u009f\u0098\u0080"}],"title":"Bob","thread_path":"inbox/t1"}"#.utf8)
            )
        ]
        let whatsAppEntries = [
            OfficialExportFileEntry(
                relativePath: "_chat.txt",
                data: Data("[6/1/26, 10:00:00 AM] Bob: Hello WhatsApp\n".utf8)
            )
        ]
        let discordEntries = [
            OfficialExportFileEntry(
                relativePath: "messages/index.json",
                data: Data(#"{"555":"Direct Message with bob"}"#.utf8)
            ),
            OfficialExportFileEntry(
                relativePath: "messages/c555/messages.csv",
                data: Data("ID,Timestamp,Contents,Attachments\n777001,2026-06-01 10:00:00,Hello Discord,\n".utf8)
            )
        ]

        // Cross-detection guard: LinkedIn CSV != Discord CSV.
        XCTAssertTrue(LinkedInExportParser().canParse(files: linkedInEntries))
        XCTAssertFalse(DiscordExportParser().canParse(files: linkedInEntries))
        XCTAssertTrue(DiscordExportParser().canParse(files: discordEntries))
        XCTAssertFalse(LinkedInExportParser().canParse(files: discordEntries))

        for (kind, entries) in [
            (OfficialExportSourceKind.linkedin, linkedInEntries),
            (OfficialExportSourceKind.instagram, instagramEntries),
            (OfficialExportSourceKind.whatsapp, whatsAppEntries),
            (OfficialExportSourceKind.discord, discordEntries)
        ] {
            let first = try importer.importEntries(entries, into: store, ownerHandleHint: "Alice")
            XCTAssertEqual(first.sourceKind, kind)
            XCTAssertEqual(first.messagesImported, 1, "First import for \(kind)")
            XCTAssertEqual(first.duplicatesSkipped, 0, "First import duplicates for \(kind)")

            let second = try importer.importEntries(entries, into: store, ownerHandleHint: "Alice")
            XCTAssertEqual(second.sourceKind, kind)
            XCTAssertEqual(second.messagesImported, 0, "Second import for \(kind)")
            XCTAssertEqual(second.duplicatesSkipped, 1, "Second import duplicates for \(kind)")
        }

        // Empty entries & zip-slip path on importEntries
        XCTAssertThrowsError(try importer.importEntries([], into: store)) { error in
            XCTAssertEqual(error as? OfficialExportImportError, .emptyExport)
        }
        XCTAssertThrowsError(
            try importer.importEntries([OfficialExportFileEntry(relativePath: "../escape.csv", data: Data())], into: store)
        ) { error in
            XCTAssertEqual(error as? OfficialExportImportError, .zipSlipDetected)
        }
    }

    // MARK: - Helpers

    private func writeTempFile(data: Data, ext: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-export-test-\(UUID().uuidString).\(ext)")
        try data.write(to: url)
        return url
    }

    private func writeTempFile(data: Data, fileName: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-export-dir-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(fileName)
        try data.write(to: url)
        return url
    }
}
