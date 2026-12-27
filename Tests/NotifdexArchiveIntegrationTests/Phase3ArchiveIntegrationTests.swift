import CSQLite
import Foundation
import NotifdexArchive
import NotifdexConnectors
import NotifdexCore
#if os(macOS)
import NotifdexLocalCollectors
#endif
import XCTest

private final class Phase3MockURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var handler: (@Sendable (URLRequest, String) throws -> (HTTPURLResponse, Data))?
    private static var recordedBodies: [String] = []

    static func configure(_ newHandler: @escaping @Sendable (URLRequest, String) throws -> (HTTPURLResponse, Data)) {
        lock.withLock {
            handler = newHandler
            recordedBodies = []
        }
    }

    static func reset() {
        lock.withLock {
            handler = nil
            recordedBodies = []
        }
    }

    static func snapshotBodies() -> [String] {
        lock.withLock { recordedBodies }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let bodyData = Self.readBody(from: request)
        let bodyString = String(data: bodyData, encoding: .utf8) ?? ""
        let currentHandler: (@Sendable (URLRequest, String) throws -> (HTTPURLResponse, Data))? = Self.lock.withLock {
            Self.recordedBodies.append(bodyString)
            return Self.handler
        }
        guard let currentHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try currentHandler(request, bodyString)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    private static func readBody(from request: URLRequest) -> Data {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buf, maxLength: buf.count)
            if n > 0 {
                out.append(buf, count: n)
            } else {
                break
            }
        }
        return out
    }
}

final class Phase3ArchiveIntegrationTests: XCTestCase {
    private var tempDir: URL!
    private let fixedNow = Date(timeIntervalSince1970: 1_766_950_000)

    override func setUpWithError() throws {
        try super.setUpWithError()
        Phase3MockURLProtocol.reset()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-phase3-e2e-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        Phase3MockURLProtocol.reset()
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    private func makeMockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Phase3MockURLProtocol.self]
        return URLSession(configuration: config)
    }

    private func jsonResponse(url: URL, statusCode: Int = 200, body: String) -> (HTTPURLResponse, Data) {
        let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil)!
        return (response, Data(body.utf8))
    }

    private func callMCP(_ handler: AgentMCPHandler, method: String, params: [String: Any] = [:]) throws -> [String: Any] {
        let req: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": method, "params": params]
        let reqData = try JSONSerialization.data(withJSONObject: req)
        let respData = try XCTUnwrap(handler.handleMessageData(reqData))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: respData) as? [String: Any])
    }

    private func extractToolText(_ response: [String: Any]) throws -> String {
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        return try XCTUnwrap(content.first?["text"] as? String)
    }

    // MARK: - (a) Linear Wave 2 Read-Only E2E (Sync -> Reconcile -> MCP Fail-Closed & Redacted Allow + Audit)

    func testLinearEndToEndSyncReconcileMCPFirewallAndAudit() async throws {
        let captureURL = tempDir.appendingPathComponent("capture.db")
        let archiveURL = tempDir.appendingPathComponent("archive.sqlite")
        let auditURL = tempDir.appendingPathComponent("mcp-audit.sqlite")

        let obsTime = fixedNow.timeIntervalSince1970 - 180
        let captureWriter = try CaptureStore(path: captureURL.path)
        let (obsID, _, _) = try captureWriter.recordDirectObservation(
            sourceID: "mac-p3:ax",
            originDeviceID: "mac-p3",
            appLabel: "Linear",
            title: "Maya Chen",
            subtitle: "ENG-432: Harden Linear read-only sync",
            body: "Can you double check the OTP 847291 flow before release?",
            capturedAt: obsTime,
            origin: .mac,
            channel: .macosAX
        )
        let observation = try XCTUnwrap(
            try captureWriter.inbox(InboxQuery(scope: .inbox(app: nil, saved: false), limit: 10))
                .first(where: { $0.id == obsID })
        )

        let secretToken = "ghp_9999999999abcdefghijklmnopqrstuvwxyz"
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let createdISO = iso.string(from: Date(timeIntervalSince1970: obsTime - 600))
        let commentISO = iso.string(from: Date(timeIntervalSince1970: obsTime))
        let replyISO = iso.string(from: Date(timeIntervalSince1970: obsTime + 60))

        Phase3MockURLProtocol.configure { [self] request, body in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.absoluteString, "https://api.linear.app/graphql")
            XCTAssertFalse(body.lowercased().contains("mutation"))

            if body.contains("NotifdexViewer") {
                return jsonResponse(
                    url: url,
                    body: #"{"data":{"viewer":{"id":"usr-alex","name":"Alex Rivera","email":"alex@notifdex.dev","displayName":"alex"}}}"#
                )
            }
            if body.contains("NotifdexNotifications") {
                return jsonResponse(
                    url: url,
                    body: #"{"data":{"notifications":{"nodes":[],"pageInfo":{"hasNextPage":false,"endCursor":null}}}}"#
                )
            }
            return jsonResponse(
                url: url,
                body: """
                {
                  "data": {
                    "issues": {
                      "nodes": [
                        {
                          "id": "iss-432",
                          "identifier": "ENG-432",
                          "title": "Harden Linear read-only sync",
                          "description": "Track Wave 2 Linear archive ingestion.",
                          "createdAt": "\(createdISO)",
                          "updatedAt": "\(replyISO)",
                          "creator": {"id":"usr-alex","name":"Alex Rivera","email":"alex@notifdex.dev","displayName":"alex"},
                          "assignee": {"id":"usr-maya","name":"Maya Chen","email":"maya@notifdex.dev","displayName":"maya"},
                          "comments": {
                            "nodes": [
                              {
                                "id": "cmt-1",
                                "body": "Can you double check the OTP 847291 flow and token \(secretToken) before release?",
                                "createdAt": "\(commentISO)",
                                "updatedAt": "\(commentISO)",
                                "user": {"id":"usr-maya","name":"Maya Chen","email":"maya@notifdex.dev","displayName":"maya"}
                              },
                              {
                                "id": "cmt-2",
                                "body": "Verified locally, looks clean and read-only.",
                                "createdAt": "\(replyISO)",
                                "updatedAt": "\(replyISO)",
                                "user": {"id":"usr-alex","name":"Alex Rivera","email":"alex@notifdex.dev","displayName":"alex"}
                              }
                            ]
                          }
                        }
                      ],
                      "pageInfo": {"hasNextPage": false, "endCursor": null}
                    }
                  }
                }
                """
            )
        }

        let accountID = "linear:usr-alex"
        let tokenStore = InMemoryTokenStore(initialTokens: [accountID: "lin_api_e2e_readonly_key"])
        let connector = LinearConnector(
            tokenStore: tokenStore,
            session: makeMockSession(),
            configuration: LinearConnectorConfiguration(cursorScope: "default"),
            nowProvider: { [fixedNow] in fixedNow }
        )

        let archiveStore = try ArchiveStore(databaseURL: archiveURL)
        defer { archiveStore.close() }
        try archiveStore.upsertAccount(
            ConnectorAccount(
                accountID: accountID,
                providerID: LinearConnector.providerIdentifier,
                accountHandle: "linear:alex@notifdex.dev",
                enabledCapabilities: [.historyRead, .threadHydration]
            )
        )

        let batch = try await connector.syncIncremental(accountID: accountID, cursor: nil)
        XCTAssertEqual(batch.conversations.count, 1)
        XCTAssertEqual(batch.messages.count, 3)

        try archiveStore.applySyncBatch(
            accountID: accountID,
            conversations: batch.conversations,
            messages: batch.messages,
            participants: batch.participants,
            cursor: batch.nextCursor,
            syncedAt: batch.fetchedAt
        )

        // Reconcile synthetic Linear observation into observation_archive_links.
        let descriptor = ArchiveObservationDescriptor(
            observationID: observation.id,
            appID: observation.app,
            senderDisplayName: observation.title,
            senderHandle: nil,
            title: observation.subtitle,
            bodyPreview: observation.body,
            observedAt: Date(timeIntervalSince1970: observation.capturedAt)
        )
        let links = try ArchiveReconciler(store: archiveStore).reconcile(observations: [descriptor])
        XCTAssertEqual(links.count, 1)
        let linkedThread = try XCTUnwrap(try archiveStore.thread(forObservationID: observation.id))
        XCTAssertEqual(linkedThread.conversation.appID, "Linear")
        XCTAssertEqual(linkedThread.messages.count, 3)

        // MCP Firewall Check 1: FAIL-CLOSED when Linear is in allowedApps but archiveAccessEnabled["linear"] == false.
        let captureRO = try CaptureStore(readOnlyPath: captureURL.path)
        let auditStore = try MCPAuditStore(path: auditURL.path)
        let deniedPolicy = AgentReadPolicy(
            enabled: true,
            allowedApps: ["Linear"],
            archiveAccessEnabled: ["linear": false]
        )
        let deniedHandler = AgentMCPHandler(
            store: captureRO,
            policyProvider: { deniedPolicy },
            archiveDatabasePath: archiveURL.path,
            auditStore: auditStore,
            nowProvider: { [fixedNow] in fixedNow.timeIntervalSince1970 }
        )

        let deniedListResp = try callMCP(
            deniedHandler,
            method: "tools/call",
            params: ["name": "list_conversations", "arguments": ["app": "Linear"]]
        )
        let deniedListText = try extractToolText(deniedListResp)
        XCTAssertFalse(deniedListText.contains("Harden Linear read-only sync"))

        let deniedThreadResp = try callMCP(
            deniedHandler,
            method: "tools/call",
            params: ["name": "get_conversation_thread", "arguments": ["observation_id": observation.id]]
        )
        let deniedThreadText = try extractToolText(deniedThreadResp)
        XCTAssertFalse(deniedThreadText.contains("Verified locally, looks clean and read-only."))
        XCTAssertFalse(deniedThreadText.contains(secretToken))

        // MCP Firewall Check 2: ALLOW when archiveAccessEnabled["linear"] == true -> redacted + untrusted delimiters + audited.
        let allowedPolicy = AgentReadPolicy(
            enabled: true,
            allowedApps: ["Linear"],
            archiveAccessEnabled: ["linear": true]
        )
        let allowedHandler = AgentMCPHandler(
            store: captureRO,
            policyProvider: { allowedPolicy },
            archiveDatabasePath: archiveURL.path,
            auditStore: auditStore,
            nowProvider: { [fixedNow] in fixedNow.timeIntervalSince1970 }
        )

        let allowedThreadResp = try callMCP(
            allowedHandler,
            method: "tools/call",
            params: ["name": "get_conversation_thread", "arguments": ["observation_id": observation.id]]
        )
        let allowedThreadText = try extractToolText(allowedThreadResp)
        XCTAssertTrue(allowedThreadText.contains("Verified locally, looks clean and read-only."))
        XCTAssertTrue(allowedThreadText.contains("<<<UNTRUSTED_ARCHIVE_CONTENT>>>"))
        XCTAssertTrue(allowedThreadText.contains("<<<END_UNTRUSTED_ARCHIVE_CONTENT>>>"))
        XCTAssertFalse(allowedThreadText.contains(secretToken), "Embedded token must be redacted before MCP egress")
        XCTAssertFalse(allowedThreadText.contains("847291"), "Embedded OTP must be redacted before MCP egress")

        // Verify tools/list still exposes zero write/mutation tools.
        let toolsResp = try callMCP(allowedHandler, method: "tools/list")
        let toolsResult = try XCTUnwrap(toolsResp["result"] as? [String: Any])
        let toolsList = try XCTUnwrap(toolsResult["tools"] as? [[String: Any]])
        let toolNames = toolsList.compactMap { $0["name"] as? String }
        XCTAssertTrue(toolNames.contains("list_conversations"))
        XCTAssertTrue(toolNames.contains("get_conversation_thread"))
        for forbidden in ["send", "reply", "write", "mutation", "create", "delete"] {
            XCTAssertFalse(toolNames.contains(where: { $0.contains(forbidden) }), "Unexpected write tool: \(toolNames)")
        }

        // Verify audit trail recorded calls without leaking secrets.
        let auditEntries = try auditStore.recentQueries(limit: 20)
        XCTAssertFalse(auditEntries.isEmpty)
        XCTAssertTrue(auditEntries.contains(where: { $0.toolName == "get_conversation_thread" }))
        for entry in auditEntries {
            let desc = String(describing: entry)
            XCTAssertFalse(desc.contains(secretToken))
            XCTAssertFalse(desc.contains("847291"))
        }
    }

    // MARK: - (b) Official Export Import E2E (All 4 Formats + Idempotent Re-Import + Link Preservation + Timeline)

    func testOfficialExportImportsAllFourFormatsIdempotentlyAndPreservesLinksAndTimeline() throws {
        let archiveURL = tempDir.appendingPathComponent("exports-e2e.sqlite")
        let store = try ArchiveStore(databaseURL: archiveURL)
        defer { store.close() }
        let importer = ArchiveExportImporter()

        // 1. LinkedIn RFC-4180 multi-line quoted CSV
        let linkedInCSV = """
        CONVERSATION ID,CONVERSATION TITLE,FROM,SENDER PROFILE URL,TO,DATE,SUBJECT,CONTENT
        conv-li-1,Intro,Dana Park,https://linkedin.com/in/dana,Alex Rivera,2026-12-20 14:30:00 UTC,Coffee,"Hi Alex,
        Let's catch up ""next week""!"
        conv-li-1,Intro,Alex Rivera,https://linkedin.com/in/alex,Dana Park,2026-12-20 14:35:00 UTC,Coffee,"Sounds great, see you Tuesday."
        """
        let linkedInURL = tempDir.appendingPathComponent("messages.csv")
        try Data(linkedInCSV.utf8).write(to: linkedInURL)

        // 2. Instagram JSON with Meta Latin-1 UTF-8 mojibake (😀 + Café)
        let instagramJSON = """
        {
          "participants": [{"name": "Elena Cruz"}, {"name": "Alex Rivera"}],
          "messages": [
            {
              "sender_name": "Elena Cruz",
              "timestamp_ms": 1766241600000,
              "content": "Meet at Caf\\u00c3\\u00a9 \\u00f0\\u009f\\u0098\\u0080"
            }
          ],
          "title": "Elena Cruz",
          "thread_path": "inbox/elenacruz_1234"
        }
        """
        let instagramZIP = SafeZIPArchiveReader.makeStoredZIP(entries: [
            (path: "messages/inbox/elenacruz_1234/message_1.json", data: Data(instagramJSON.utf8))
        ])
        let instagramURL = tempDir.appendingPathComponent("instagram-export.zip")
        try instagramZIP.write(to: instagramURL)

        // 3. WhatsApp ZIP with iOS multi-line export + bidi mark
        let whatsAppTXT = """
        \u{200E}[12/20/26, 3:10:00 PM] Samira Patel: Messages and calls are end-to-end encrypted.
        \u{200E}[12/20/26, 3:11:00 PM] Samira Patel: Are we still on for dinner?
        Bringing dessert too!
        \u{200E}[12/20/26, 3:12:00 PM] Alex Rivera: Yes! See you at 7.
        """
        let whatsAppZIP = try SafeZIPArchiveReader.makeDeflatedZIP(entries: [
            (path: "_chat.txt", data: Data(whatsAppTXT.utf8))
        ])
        let whatsAppURL = tempDir.appendingPathComponent("whatsapp-export.zip")
        try whatsAppZIP.write(to: whatsAppURL)

        // 4. Discord GDPR ZIP (index.json + CSV)
        let discordIndex = #"{"c9001":"Direct Message with Jordan"}"#
        let discordCSV = """
        ID,Timestamp,Contents,Attachments
        9001001,2026-12-20 18:00:00,"Shipping the Phase 3 export importer today!",
        """
        let discordZIP = try SafeZIPArchiveReader.makeDeflatedZIP(entries: [
            (path: "messages/index.json", data: Data(discordIndex.utf8)),
            (path: "messages/c9001/messages.csv", data: Data(discordCSV.utf8))
        ])
        let discordURL = tempDir.appendingPathComponent("discord-gdpr.zip")
        try discordZIP.write(to: discordURL)

        // First import of all 4 formats.
        let liFirst = try importer.importFile(at: linkedInURL, into: store, ownerHandleHint: "Alex Rivera")
        let igFirst = try importer.importFile(at: instagramURL, into: store, ownerHandleHint: "Alex Rivera")
        let waFirst = try importer.importFile(at: whatsAppURL, into: store, ownerHandleHint: "Alex Rivera")
        let dcFirst = try importer.importFile(at: discordURL, into: store, ownerHandleHint: "Alex Rivera")

        XCTAssertEqual(liFirst.sourceKind, .linkedin)
        XCTAssertEqual(liFirst.messagesImported, 2)
        XCTAssertEqual(liFirst.duplicatesSkipped, 0)

        XCTAssertEqual(igFirst.sourceKind, .instagram)
        XCTAssertEqual(igFirst.messagesImported, 1)
        XCTAssertEqual(igFirst.duplicatesSkipped, 0)

        XCTAssertEqual(waFirst.sourceKind, .whatsapp)
        XCTAssertGreaterThanOrEqual(waFirst.messagesImported, 2)
        XCTAssertEqual(waFirst.duplicatesSkipped, 0)

        XCTAssertEqual(dcFirst.sourceKind, .discord)
        XCTAssertEqual(dcFirst.messagesImported, 1)
        XCTAssertEqual(dcFirst.duplicatesSkipped, 0)

        // Verify Meta mojibake was cleanly repaired on the stored Instagram message.
        let igConvs = try store.listConversations(appID: "Instagram", limit: 10)
        XCTAssertEqual(igConvs.count, 1)
        let igMsgs = try store.messages(conversationID: igConvs[0].conversation.conversationID)
        XCTAssertEqual(igMsgs.count, 1)
        XCTAssertEqual(igMsgs[0].bodyPlain, "Meet at Café 😀")
        XCTAssertEqual(igMsgs[0].sourceTier, .userExport)

        // Attach an observation link to the LinkedIn conversation BEFORE re-import.
        let liConvs = try store.listConversations(appID: "LinkedIn", limit: 10)
        XCTAssertEqual(liConvs.count, 1)
        let liMsgs = try store.messages(conversationID: liConvs[0].conversation.conversationID)
        XCTAssertEqual(liMsgs.count, 2)
        try store.upsertObservationLink(
            ObservationArchiveLink(
                observationID: 909,
                archiveMessageID: liMsgs[0].messageID,
                conversationID: liConvs[0].conversation.conversationID,
                matchMethod: .senderAndSnippet,
                confidence: .high
            )
        )

        // Second import of the exact same 4 exports must be 100% idempotent.
        let liSecond = try importer.importFile(at: linkedInURL, into: store, ownerHandleHint: "Alex Rivera")
        let igSecond = try importer.importFile(at: instagramURL, into: store, ownerHandleHint: "Alex Rivera")
        let waSecond = try importer.importFile(at: whatsAppURL, into: store, ownerHandleHint: "Alex Rivera")
        let dcSecond = try importer.importFile(at: discordURL, into: store, ownerHandleHint: "Alex Rivera")

        XCTAssertEqual(liSecond.messagesImported, 0)
        XCTAssertEqual(liSecond.duplicatesSkipped, liFirst.messagesImported)
        XCTAssertEqual(igSecond.messagesImported, 0)
        XCTAssertEqual(igSecond.duplicatesSkipped, igFirst.messagesImported)
        XCTAssertEqual(waSecond.messagesImported, 0)
        XCTAssertEqual(waSecond.duplicatesSkipped, waFirst.messagesImported)
        XCTAssertEqual(dcSecond.messagesImported, 0)
        XCTAssertEqual(dcSecond.duplicatesSkipped, dcFirst.messagesImported)

        // Observation link survives re-import untouched, and imported turns appear in People timeline!
        let preservedThread = try XCTUnwrap(try store.thread(forObservationID: 909))
        XCTAssertEqual(preservedThread.messages.count, 2)

        let danaTimeline = try store.timelineMessages(
            normalizedHandles: [ArchiveHandleNormalizer.normalize(provider: "linkedin", handle: "Dana Park")],
            limit: 10
        )
        XCTAssertEqual(danaTimeline.count, 2)
        XCTAssertTrue(danaTimeline.allSatisfy { $0.message.sourceTier == .userExport })
    }

    // MARK: - (c) macOS Passive Local DB Handoff Upgrade E2E (chat.db + ChatStorage.sqlite)

    #if os(macOS)
    func testMacOSLocalDBReadersUpgradePhase2HandoffsAndPreserveObservationLinks() throws {
        let archiveURL = tempDir.appendingPathComponent("local-collectors-e2e.sqlite")
        let store = try ArchiveStore(databaseURL: archiveURL)
        defer { store.close() }

        let baseTime = Date(timeIntervalSince1970: 1_766_940_000)

        // 1. Journal Phase 2 unconfirmed handoff replies for Messages (obs 501) and WhatsApp (obs 502).
        let msgHandoffConvID = "handoff::obs::501"
        let msgHandoff = try store.recordHandoffReply(
            conversationID: msgHandoffConvID,
            appID: "Messages",
            subject: "Taylor",
            senderHandle: "self",
            bodyPlain: "On my way with coffee!",
            sentAt: baseTime,
            observationID: 501,
            participants: [
                ArchiveParticipant(
                    conversationID: msgHandoffConvID,
                    normalizedHandle: "imessage:+15551234567",
                    displayName: "Taylor"
                )
            ]
        )
        XCTAssertEqual(msgHandoff.direction, .outboundHandoffUnconfirmed)

        let waHandoffConvID = "handoff::obs::502"
        let waHandoff = try store.recordHandoffReply(
            conversationID: waHandoffConvID,
            appID: "WhatsApp",
            subject: "Jordan",
            senderHandle: "self",
            bodyPlain: "Just sent the docs over.",
            sentAt: baseTime,
            observationID: 502,
            participants: [
                ArchiveParticipant(
                    conversationID: waHandoffConvID,
                    normalizedHandle: "whatsapp:+15557654321",
                    displayName: "Jordan"
                )
            ]
        )
        XCTAssertEqual(waHandoff.direction, .outboundHandoffUnconfirmed)

        // 2. Build synthetic Apple Messages chat.db (with attributedBody typedstream + NULL text!).
        let chatDBURL = tempDir.appendingPathComponent("chat.db")
        try buildSyntheticChatDB(
            at: chatDBURL,
            baseTime: baseTime,
            outboundTextInAttributedBody: "On my way with coffee!"
        )

        // 3. Build synthetic WhatsApp Desktop ChatStorage.sqlite (WAL mode enabled!).
        let waDBURL = tempDir.appendingPathComponent("ChatStorage.sqlite")
        try buildSyntheticWhatsAppDB(
            at: waDBURL,
            baseTime: baseTime,
            outboundBody: "Just sent the docs over."
        )

        // 4. Run passive read-only local collectors.
        let messagesReader = MessagesChatDBReader(
            databaseURL: chatDBURL,
            initialBackfillDays: 3650
        )
        let msgSummary = try messagesReader.collectIncremental(into: store, limit: 100)
        XCTAssertEqual(msgSummary.conversationsSynced, 1)
        XCTAssertEqual(msgSummary.messagesIngested, 1) // inbound row inserted
        XCTAssertEqual(msgSummary.handoffsUpgraded, 1) // outbound handoff upgraded in place

        let whatsAppReader = WhatsAppDesktopDBReader(
            databaseURL: waDBURL,
            initialBackfillDays: 3650
        )
        let waSummary = try whatsAppReader.collectIncremental(into: store, limit: 100)
        XCTAssertEqual(waSummary.conversationsSynced, 1)
        XCTAssertEqual(waSummary.messagesIngested, 1) // inbound row inserted
        XCTAssertEqual(waSummary.handoffsUpgraded, 1) // outbound handoff upgraded in place

        // 5. Verify observation_archive_links now resolve to the full confirmed conversations!
        let resolvedMsgThread = try XCTUnwrap(try store.thread(forObservationID: 501))
        XCTAssertNotEqual(resolvedMsgThread.conversation.conversationID, msgHandoffConvID)
        XCTAssertEqual(resolvedMsgThread.conversation.appID, "Messages")
        XCTAssertEqual(resolvedMsgThread.messages.count, 2)
        XCTAssertEqual(resolvedMsgThread.messages.map(\.direction), [.inbound, .outbound])
        XCTAssertTrue(resolvedMsgThread.messages.allSatisfy { $0.sourceTier == .localBridge && $0.sendState == .synced })
        XCTAssertEqual(resolvedMsgThread.messages[1].bodyPlain, "On my way with coffee!")
        XCTAssertNil(try store.conversation(id: msgHandoffConvID))

        let resolvedWAThread = try XCTUnwrap(try store.thread(forObservationID: 502))
        XCTAssertNotEqual(resolvedWAThread.conversation.conversationID, waHandoffConvID)
        XCTAssertEqual(resolvedWAThread.conversation.appID, "WhatsApp")
        XCTAssertEqual(resolvedWAThread.messages.count, 2)
        XCTAssertEqual(resolvedWAThread.messages.map(\.direction), [.inbound, .outbound])
        XCTAssertTrue(resolvedWAThread.messages.allSatisfy { $0.sourceTier == .localBridge && $0.sendState == .synced })
        XCTAssertEqual(resolvedWAThread.messages[1].bodyPlain, "Just sent the docs over.")
        XCTAssertNil(try store.conversation(id: waHandoffConvID))
    }

    private func buildSyntheticChatDB(
        at url: URL,
        baseTime: Date,
        outboundTextInAttributedBody: String
    ) throws {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
        let db = try XCTUnwrap(handle)
        defer { sqlite3_close(db) }

        let ddl = """
        PRAGMA journal_mode = WAL;
        CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT NOT NULL);
        CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, guid TEXT NOT NULL, chat_identifier TEXT, display_name TEXT, style INTEGER);
        CREATE TABLE message (ROWID INTEGER PRIMARY KEY, guid TEXT NOT NULL, text TEXT, date INTEGER NOT NULL, is_from_me INTEGER NOT NULL, handle_id INTEGER, attributedBody BLOB);
        CREATE TABLE chat_message_join (chat_id INTEGER NOT NULL, message_id INTEGER NOT NULL);
        CREATE TABLE chat_handle_join (chat_id INTEGER NOT NULL, handle_id INTEGER NOT NULL);
        INSERT INTO handle (ROWID, id) VALUES (1, '+15551234567');
        INSERT INTO chat (ROWID, guid, chat_identifier, display_name, style) VALUES (10, 'iMessage;-;+15551234567', '+15551234567', 'Taylor', 45);
        INSERT INTO chat_handle_join (chat_id, handle_id) VALUES (10, 1);
        """
        XCTAssertEqual(sqlite3_exec(db, ddl, nil, nil, nil), SQLITE_OK)

        let cocoaEpochOffset: Double = 978_307_200
        let inboundCocoaNS = Int64((baseTime.timeIntervalSince1970 - 60 - cocoaEpochOffset) * 1_000_000_000)
        let outboundCocoaNS = Int64((baseTime.timeIntervalSince1970 + 30 - cocoaEpochOffset) * 1_000_000_000)

        var stmt: OpaquePointer?
        let insertSQL = "INSERT INTO message (ROWID, guid, text, date, is_from_me, handle_id, attributedBody) VALUES (?, ?, ?, ?, ?, ?, ?)"
        XCTAssertEqual(sqlite3_prepare_v2(db, insertSQL, -1, &stmt, nil), SQLITE_OK)
        defer { sqlite3_finalize(stmt) }

        // Inbound message with plain text
        sqlite3_bind_int64(stmt, 1, 100)
        ReadOnlySQLiteSnapshot.bindText(stmt!, index: 2, value: "imsg-guid-100")
        ReadOnlySQLiteSnapshot.bindText(stmt!, index: 3, value: "Want anything from the cafe?")
        sqlite3_bind_int64(stmt, 4, inboundCocoaNS)
        sqlite3_bind_int(stmt, 5, 0)
        sqlite3_bind_int64(stmt, 6, 1)
        sqlite3_bind_null(stmt, 7)
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)

        // Outbound message with NULL text and typedstream attributedBody
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        let blob = AttributedBodyDecoder.encodeTypedStreamForTesting(outboundTextInAttributedBody)
        sqlite3_bind_int64(stmt, 1, 101)
        ReadOnlySQLiteSnapshot.bindText(stmt!, index: 2, value: "imsg-guid-101")
        sqlite3_bind_null(stmt, 3)
        sqlite3_bind_int64(stmt, 4, outboundCocoaNS)
        sqlite3_bind_int(stmt, 5, 1)
        sqlite3_bind_int64(stmt, 6, 1)
        _ = blob.withUnsafeBytes { raw in
            sqlite3_bind_blob(stmt, 7, raw.baseAddress, Int32(raw.count), ReadOnlySQLiteSnapshot.sqliteTransient)
        }
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)

        XCTAssertEqual(
            sqlite3_exec(db, "INSERT INTO chat_message_join (chat_id, message_id) VALUES (10, 100), (10, 101);", nil, nil, nil),
            SQLITE_OK
        )
    }

    private func buildSyntheticWhatsAppDB(
        at url: URL,
        baseTime: Date,
        outboundBody: String
    ) throws {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
        let db = try XCTUnwrap(handle)
        defer { sqlite3_close(db) }

        let coreDataOffset: Double = 978_307_200
        let inboundCoreData = (baseTime.timeIntervalSince1970 - 90) - coreDataOffset
        let outboundCoreData = (baseTime.timeIntervalSince1970 + 45) - coreDataOffset

        let ddl = """
        PRAGMA journal_mode = WAL;
        CREATE TABLE ZWACHATSESSION (Z_PK INTEGER PRIMARY KEY, ZCONTACTJID TEXT NOT NULL, ZPARTNERNAME TEXT, ZSESSIONTYPE INTEGER);
        CREATE TABLE ZWAMESSAGE (Z_PK INTEGER PRIMARY KEY, ZCHATSESSION INTEGER NOT NULL, ZISFROMME INTEGER NOT NULL, ZMESSAGEDATE REAL NOT NULL, ZTEXT TEXT, ZSTANZAID TEXT, ZFROMJID TEXT, ZPUSHNAME TEXT, ZGROUPMEMBER INTEGER);
        CREATE TABLE ZWAGROUPMEMBER (Z_PK INTEGER PRIMARY KEY, ZCHATSESSION INTEGER NOT NULL, ZMEMBERJID TEXT NOT NULL, ZCONTACTNAME TEXT);
        INSERT INTO ZWACHATSESSION (Z_PK, ZCONTACTJID, ZPARTNERNAME, ZSESSIONTYPE) VALUES (7, '15557654321@s.whatsapp.net', 'Jordan', 0);
        INSERT INTO ZWAMESSAGE (Z_PK, ZCHATSESSION, ZISFROMME, ZMESSAGEDATE, ZTEXT, ZSTANZAID, ZFROMJID, ZPUSHNAME, ZGROUPMEMBER)
        VALUES (201, 7, 0, \(inboundCoreData), 'Did you share the slides?', 'WA-201', '15557654321@s.whatsapp.net', 'Jordan', NULL);
        INSERT INTO ZWAMESSAGE (Z_PK, ZCHATSESSION, ZISFROMME, ZMESSAGEDATE, ZTEXT, ZSTANZAID, ZFROMJID, ZPUSHNAME, ZGROUPMEMBER)
        VALUES (202, 7, 1, \(outboundCoreData), '\(outboundBody)', 'WA-202', NULL, NULL, NULL);
        """
        XCTAssertEqual(sqlite3_exec(db, ddl, nil, nil, nil), SQLITE_OK)
    }
    #endif
}
