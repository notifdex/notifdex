import Foundation
import NotifdexArchive
import NotifdexConnectors
import NotifdexCore
import SQLite3
import XCTest

private final class IntegrationMockURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?
    private static var recordedRequests: [URLRequest] = []

    static func configure(_ newHandler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)) {
        lock.withLock {
            handler = newHandler
            recordedRequests = []
        }
    }

    static func reset() {
        lock.withLock {
            handler = nil
            recordedRequests = []
        }
    }

    static func snapshotRequests() -> [URLRequest] {
        lock.withLock { recordedRequests }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let currentHandler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))? = Self.lock.withLock {
            Self.recordedRequests.append(request)
            return Self.handler
        }
        guard let currentHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try currentHandler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int

    init(_ initial: Int = 0) {
        self.value = initial
    }

    func increment() -> Int {
        lock.withLock {
            value += 1
            return value
        }
    }

    func current() -> Int {
        lock.withLock { value }
    }
}

final class ArchivePlaneIntegrationTests: XCTestCase {
    private var tempDir: URL!
    private let fixedNow = Date(timeIntervalSince1970: 1_766_700_000)

    override func setUpWithError() throws {
        try super.setUpWithError()
        IntegrationMockURLProtocol.reset()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-archive-e2e-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        IntegrationMockURLProtocol.reset()
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    private func makeMockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [IntegrationMockURLProtocol.self]
        return URLSession(configuration: config)
    }

    private func jsonResponse(
        url: URL,
        statusCode: Int = 200,
        headers: [String: String]? = nil,
        body: String
    ) -> (HTTPURLResponse, Data) {
        let response = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: headers
        )!
        return (response, Data(body.utf8))
    }

    private func callMCP(_ handler: AgentMCPHandler, method: String, params: [String: Any]) throws -> [String: Any] {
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

    // MARK: - 1. Full End-to-End: GitHubConnector -> ArchiveStore -> ArchiveReconciler -> MCP Firewall + Audit

    func testEndToEndGitHubSyncReconcileMCPFirewallAndZeroPIIAudit() async throws {
        let captureURL = tempDir.appendingPathComponent("capture.db")
        let archiveURL = tempDir.appendingPathComponent("archive.sqlite")
        let auditURL = tempDir.appendingPathComponent("mcp-audit.sqlite")

        // 1. Seed a real CaptureStore observation in capture.db (separate from archive.sqlite).
        let captureWriter = try CaptureStore(path: captureURL.path)
        let obsTime = fixedNow.timeIntervalSince1970 - 120
        let (obsID, _, _) = try captureWriter.recordDirectObservation(
            sourceID: "mac-e2e:notificationcenter",
            originDeviceID: "mac-e2e",
            appLabel: "GitHub",
            title: "monalisa",
            subtitle: "Fix archive firewall redaction (#432)",
            body: "Please verify the thread redaction works on login code 654321",
            capturedAt: obsTime,
            origin: .mac,
            channel: .macosAX
        )
        let inboxEntries = try captureWriter.inbox(InboxQuery(scope: .inbox(app: nil, saved: false), limit: 10))
        let observation = try XCTUnwrap(inboxEntries.first(where: { $0.id == obsID }))

        // 2. Mock GitHub GET-only REST API responses with an embedded PAT + OTP code inside comment body.
        let secretPAT = "ghp_1234567890abcdefghijklmnopqrstuvwxyz"
        let otpCode = "654321"
        let iso = ISO8601DateFormatter()
        let updatedISO = iso.string(from: Date(timeIntervalSince1970: obsTime))
        let createdISO = iso.string(from: Date(timeIntervalSince1970: obsTime - 600))
        let replyISO = iso.string(from: Date(timeIntervalSince1970: obsTime + 30))

        IntegrationMockURLProtocol.configure { [self] request in
            XCTAssertEqual(request.httpMethod, "GET", "GitHubConnector must be strictly GET-only")
            let url = try XCTUnwrap(request.url)
            switch url.path {
            case "/user":
                return jsonResponse(url: url, body: #"{"id":1001,"login":"octocat","name":"The Octocat"}"#)
            case "/notifications":
                let body = """
                [
                  {
                    "id": "notif-432",
                    "unread": true,
                    "reason": "mention",
                    "updated_at": "\(updatedISO)",
                    "subject": {
                      "title": "Fix archive firewall redaction (#432)",
                      "url": "https://api.github.com/repos/notifdex/notifdex/pulls/432",
                      "latest_comment_url": "https://api.github.com/repos/notifdex/notifdex/issues/comments/9001",
                      "type": "PullRequest"
                    },
                    "repository": {
                      "full_name": "notifdex/notifdex"
                    }
                  }
                ]
                """
                return jsonResponse(
                    url: url,
                    headers: ["Last-Modified": "Fri, 25 Dec 2026 19:00:00 GMT", "X-Poll-Interval": "60"],
                    body: body
                )
            case "/repos/notifdex/notifdex/issues/432":
                let body = """
                {
                  "id": 43200,
                  "number": 432,
                  "title": "Fix archive firewall redaction (#432)",
                  "body": "Tracking archive plane redaction tests.",
                  "created_at": "\(createdISO)",
                  "updated_at": "\(updatedISO)",
                  "html_url": "https://github.com/notifdex/notifdex/pull/432",
                  "user": { "id": 1001, "login": "octocat" },
                  "pull_request": { "url": "https://api.github.com/repos/notifdex/notifdex/pulls/432" }
                }
                """
                return jsonResponse(url: url, body: body)
            case "/repos/notifdex/notifdex/issues/432/comments":
                let body = """
                [
                  {
                    "id": 9001,
                    "body": "Please verify the thread redaction works on login code \(otpCode) and token \(secretPAT)",
                    "created_at": "\(updatedISO)",
                    "updated_at": "\(updatedISO)",
                    "html_url": "https://github.com/notifdex/notifdex/pull/432#issuecomment-9001",
                    "user": { "id": 2002, "login": "monalisa" }
                  },
                  {
                    "id": 9002,
                    "body": "Confirmed outbound reply from octocat — safe summary text.",
                    "created_at": "\(replyISO)",
                    "updated_at": "\(replyISO)",
                    "html_url": "https://github.com/notifdex/notifdex/pull/432#issuecomment-9002",
                    "user": { "id": 1001, "login": "octocat" }
                  }
                ]
                """
                return jsonResponse(url: url, body: body)
            case "/repos/notifdex/notifdex/pulls/432/comments":
                return jsonResponse(url: url, body: "[]")
            default:
                return jsonResponse(url: url, statusCode: 404, body: #"{"message":"Not Found"}"#)
            }
        }

        // 3. Connect account, run aligned-scope GitHubConnector.syncIncremental, persist into archive.sqlite.
        let accountID = "github:1001"
        let alignedCursorScope = "default"
        let tokenStore = InMemoryTokenStore(initialTokens: [accountID: "gho_valid_sync_token"])
        let connector = GitHubConnector(
            tokenStore: tokenStore,
            session: makeMockSession(),
            configuration: GitHubConnectorConfiguration(cursorScope: alignedCursorScope),
            nowProvider: { [fixedNow] in fixedNow }
        )

        let archiveStore = try ArchiveStore(databaseURL: archiveURL)
        defer { archiveStore.close() }
        try archiveStore.upsertAccount(ConnectorAccount(
            accountID: accountID,
            providerID: "github",
            accountHandle: "github:octocat",
            enabledCapabilities: [.historyRead, .threadHydration]
        ))

        let batch = try await connector.syncIncremental(accountID: accountID, cursor: nil)
        XCTAssertEqual(batch.conversations.count, 1)
        XCTAssertEqual(batch.messages.count, 3)
        XCTAssertEqual(batch.nextCursor?.scope, alignedCursorScope)

        try archiveStore.applySyncBatch(
            accountID: accountID,
            conversations: batch.conversations,
            messages: batch.messages,
            participants: batch.participants,
            cursor: batch.nextCursor,
            syncedAt: batch.fetchedAt
        )

        // 4. Reconcile read-only observation descriptor into observation_archive_links without mutating capture.db.
        let descriptor = ArchiveObservationDescriptor(
            observationID: observation.id,
            appID: observation.app,
            senderDisplayName: observation.title,
            senderHandle: nil,
            title: observation.subtitle,
            bodyPreview: observation.body,
            observedAt: Date(timeIntervalSince1970: observation.capturedAt)
        )
        let reconciler = ArchiveReconciler(store: archiveStore)
        let links = try reconciler.reconcile(observations: [descriptor])
        XCTAssertEqual(links.count, 1, "Expected synthetic GitHub observation to link to synced archive message")

        let linkedThread = try XCTUnwrap(try archiveStore.thread(forObservationID: observation.id))
        XCTAssertEqual(linkedThread.messages.count, 3)

        // Confirm capture.db observation was NOT mutated by reconciliation.
        let entriesAfterReconcile = try captureWriter.inbox(InboxQuery(scope: .inbox(app: nil, saved: false), limit: 10))
        XCTAssertEqual(entriesAfterReconcile.count, 1)
        XCTAssertEqual(entriesAfterReconcile[0].id, observation.id)
        XCTAssertEqual(entriesAfterReconcile[0].body, observation.body)

        // 5. MCP Firewall Check A: FAIL-CLOSED when GitHub is in allowedApps but archiveAccessEnabled["github"] is absent/false!
        let captureRO = try CaptureStore(readOnlyPath: captureURL.path)
        let auditStore = try MCPAuditStore(path: auditURL.path)

        let deniedPolicy = AgentReadPolicy(
            enabled: true,
            allowedApps: ["GitHub"],
            archiveAccessEnabled: [:]
        )
        let deniedHandler = AgentMCPHandler(
            store: captureRO,
            policyProvider: { deniedPolicy },
            archiveDatabasePath: archiveURL.path,
            auditStore: auditStore,
            nowProvider: { [fixedNow] in fixedNow.timeIntervalSince1970 }
        )

        let deniedListResp = try callMCP(deniedHandler, method: "tools/call", params: [
            "name": "list_conversations",
            "arguments": ["provider_id": "github"]
        ])
        XCTAssertEqual((deniedListResp["result"] as? [String: Any])?["isError"] as? Bool, true)

        let deniedThreadResp = try callMCP(deniedHandler, method: "tools/call", params: [
            "name": "get_conversation_thread",
            "arguments": ["observation_id": "obs_\(observation.id)"]
        ])
        XCTAssertEqual((deniedThreadResp["result"] as? [String: Any])?["isError"] as? Bool, true)
        let deniedErrText = try extractToolText(deniedThreadResp)
        XCTAssertFalse(deniedErrText.contains(secretPAT))
        XCTAssertFalse(deniedErrText.contains("monalisa"))

        // 6. MCP Firewall Check B: ALLOWED when archiveAccessEnabled["github"] = true; redacts PAT+OTP, wraps untrusted text, logs zero-PII audit!
        var allowedPolicy = deniedPolicy
        allowedPolicy.setArchiveAccessEnabled(true, forProvider: "github")
        let allowedHandler = AgentMCPHandler(
            store: captureRO,
            policyProvider: { allowedPolicy },
            archiveDatabasePath: archiveURL.path,
            auditStore: auditStore,
            nowProvider: { [fixedNow] in fixedNow.timeIntervalSince1970 }
        )

        let listResp = try callMCP(allowedHandler, method: "tools/call", params: [
            "name": "list_conversations",
            "arguments": ["provider_id": "github", "limit": 10]
        ])
        XCTAssertEqual((listResp["result"] as? [String: Any])?["isError"] as? Bool, false)
        let listPage = try JSONDecoder().decode(AgentArchiveConversationPage.self, from: Data(extractToolText(listResp).utf8))
        XCTAssertEqual(listPage.items.count, 1)
        XCTAssertTrue(listPage.untrustedArchiveContent)

        let threadResp = try callMCP(allowedHandler, method: "tools/call", params: [
            "name": "get_conversation_thread",
            "arguments": ["observation_id": "obs_\(observation.id)", "max_messages": 20, "max_chars": 8000]
        ])
        XCTAssertEqual((threadResp["result"] as? [String: Any])?["isError"] as? Bool, false)
        let rawThreadJSON = try extractToolText(threadResp)

        // Secret PAT & OTP code must NEVER leak through MCP output!
        XCTAssertFalse(rawThreadJSON.contains(secretPAT), "PAT token must be redacted by ArchiveContentFirewall")
        XCTAssertFalse(rawThreadJSON.contains(otpCode), "OTP code must be redacted/blocked by ArchiveContentFirewall")
        XCTAssertTrue(rawThreadJSON.contains("<<<UNTRUSTED_ARCHIVE_CONTENT>>>"))
        XCTAssertTrue(rawThreadJSON.contains("<<<END_UNTRUSTED_ARCHIVE_CONTENT>>>"))

        let decodedThread = try JSONDecoder().decode(AgentArchiveThread.self, from: Data(rawThreadJSON.utf8))
        XCTAssertEqual(decodedThread.matchedObservationID, observation.id)
        XCTAssertEqual(decodedThread.providerID, "github")
        XCTAssertTrue(decodedThread.untrustedArchiveContent)
        XCTAssertFalse(decodedThread.messages.isEmpty)

        // Verify MCPAuditStore recorded entries with ZERO PII (no token, no message text, no handle).
        let auditEntries = try auditStore.recentQueries(limit: 50)
        XCTAssertGreaterThanOrEqual(auditEntries.count, 4, "Expected both denied and allowed archive MCP audit entries")
        let auditBlob = String(describing: auditEntries)
        XCTAssertFalse(auditBlob.contains(secretPAT))
        XCTAssertFalse(auditBlob.contains(otpCode))
        XCTAssertFalse(auditBlob.contains("Confirmed outbound reply"))
        XCTAssertFalse(auditBlob.contains("monalisa"))
    }

    // MARK: - 2. Aligned Cursor Scope 304 Not Modified & 401 Token Revocation Preserves Local Cache

    func testAlignedCursorScope304NotModifiedAnd401PreservesCachedThreads() async throws {
        let archiveURL = tempDir.appendingPathComponent("archive-cursor.sqlite")
        let archiveStore = try ArchiveStore(databaseURL: archiveURL)
        defer { archiveStore.close() }

        let accountID = "github:2002"
        let alignedScope = "default"
        try archiveStore.upsertAccount(ConnectorAccount(
            accountID: accountID,
            providerID: "github",
            accountHandle: "github:octocat",
            enabledCapabilities: [.historyRead, .threadHydration]
        ))

        let tokenStore = InMemoryTokenStore(initialTokens: [accountID: "gho_live_token"])
        let tokenRevoked = LockedFlag(0)
        let lastModifiedHeader = "Fri, 25 Dec 2026 19:15:00 GMT"
        let recentISO = ISO8601DateFormatter().string(from: fixedNow.addingTimeInterval(-60))

        IntegrationMockURLProtocol.configure { [self] request in
            let url = try XCTUnwrap(request.url)
            if tokenRevoked.current() > 0 {
                return jsonResponse(url: url, statusCode: 401, body: #"{"message":"Bad credentials"}"#)
            }
            if url.path == "/user" {
                return jsonResponse(url: url, body: #"{"id":2002,"login":"octocat"}"#)
            }
            if url.path == "/notifications" {
                if request.value(forHTTPHeaderField: "If-Modified-Since") == lastModifiedHeader {
                    return jsonResponse(url: url, statusCode: 304, headers: ["Last-Modified": lastModifiedHeader], body: "")
                }
                let body = """
                [
                  {
                    "id": "notif-77",
                    "unread": true,
                    "reason": "assign",
                    "updated_at": "\(recentISO)",
                    "subject": {
                      "title": "Keep local cache on 401",
                      "url": "https://api.github.com/repos/notifdex/notifdex/issues/77",
                      "latest_comment_url": null,
                      "type": "Issue"
                    },
                    "repository": { "full_name": "notifdex/notifdex" }
                  }
                ]
                """
                return jsonResponse(url: url, headers: ["Last-Modified": lastModifiedHeader], body: body)
            }
            if url.path == "/repos/notifdex/notifdex/issues/77" {
                let body = """
                {
                  "id": 7700,
                  "number": 77,
                  "title": "Keep local cache on 401",
                  "body": "Cached thread must survive token revocation.",
                  "created_at": "\(recentISO)",
                  "updated_at": "\(recentISO)",
                  "html_url": "https://github.com/notifdex/notifdex/issues/77",
                  "user": { "id": 2002, "login": "octocat" }
                }
                """
                return jsonResponse(url: url, body: body)
            }
            if url.path == "/repos/notifdex/notifdex/issues/77/comments" {
                return jsonResponse(url: url, body: "[]")
            }
            return jsonResponse(url: url, statusCode: 404, body: #"{"message":"Not Found"}"#)
        }

        let connector = GitHubConnector(
            tokenStore: tokenStore,
            session: makeMockSession(),
            configuration: GitHubConnectorConfiguration(cursorScope: alignedScope),
            nowProvider: { [fixedNow] in fixedNow }
        )

        // Sync 1: initial backfill writes cursor under aligned scope "default".
        let batch1 = try await connector.syncIncremental(accountID: accountID, cursor: nil)
        XCTAssertEqual(batch1.conversations.count, 1)
        XCTAssertEqual(batch1.nextCursor?.scope, alignedScope)
        try archiveStore.applySyncBatch(
            accountID: accountID,
            conversations: batch1.conversations,
            messages: batch1.messages,
            participants: batch1.participants,
            cursor: batch1.nextCursor,
            syncedAt: batch1.fetchedAt
        )

        // Read cursor back using the SAME aligned scope ("default").
        let savedCursor = try XCTUnwrap(try archiveStore.cursor(accountID: accountID, scope: alignedScope))
        XCTAssertEqual(savedCursor.scope, alignedScope)

        // Sync 2: sends If-Modified-Since and handles 304 Not Modified cleanly with 0 duplicate writes.
        let batch2 = try await connector.syncIncremental(accountID: accountID, cursor: savedCursor)
        XCTAssertTrue(batch2.conversations.isEmpty)
        XCTAssertTrue(batch2.messages.isEmpty)
        let sawIfModifiedSince = IntegrationMockURLProtocol.snapshotRequests().contains {
            $0.url?.path == "/notifications" && $0.value(forHTTPHeaderField: "If-Modified-Since") == lastModifiedHeader
        }
        XCTAssertTrue(sawIfModifiedSince, "Second sync must send If-Modified-Since from persisted aligned cursor")

        // Sync 3: 401 token revocation fails cleanly with non-PII error AND preserves all cached threads!
        _ = tokenRevoked.increment()
        do {
            _ = try await connector.syncIncremental(accountID: accountID, cursor: savedCursor)
            XCTFail("Expected 401 unauthorized error")
        } catch let error as ConnectorError {
            XCTAssertEqual(error.code, .unauthorized)
            XCTAssertEqual(error.httpStatus, 401)
            try archiveStore.updateAccountSyncState(
                accountID: accountID,
                lastSyncAt: batch1.fetchedAt,
                lastErrorCode: error.code
            )
        }

        let accountAfter401 = try XCTUnwrap(try archiveStore.account(id: accountID))
        XCTAssertEqual(accountAfter401.lastErrorCode, .unauthorized)
        let cachedConversations = try archiveStore.listConversations(accountID: accountID)
        XCTAssertEqual(cachedConversations.count, 1, "401 revocation must NEVER wipe local cached archive conversations")
        let cachedThread = try XCTUnwrap(try archiveStore.thread(forConversationID: cachedConversations[0].conversation.conversationID))
        XCTAssertEqual(cachedThread.messages.count, 1)
        XCTAssertEqual(cachedThread.messages[0].bodyPlain, "Cached thread must survive token revocation.")
    }

    // MARK: - 3. Strict Physical Separation: capture.db vs archive.sqlite

    func testCaptureDBAndArchiveSQLiteRemainPhysicallyIsolated() throws {
        let captureURL = tempDir.appendingPathComponent("capture.db")
        let archiveURL = tempDir.appendingPathComponent("archive.sqlite")

        let captureStore = try CaptureStore(path: captureURL.path)
        let archiveStore = try ArchiveStore(databaseURL: archiveURL)
        defer { archiveStore.close() }

        XCTAssertNotEqual(captureURL.path, archiveURL.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: captureURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: archiveURL.path))

        // Verify table sets directly in both SQLite files to prove complete schema isolation.
        func listUserTables(at path: String) throws -> Set<String> {
            var db: OpaquePointer?
            XCTAssertEqual(sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
            defer { if let db { sqlite3_close(db) } }
            var stmt: OpaquePointer?
            XCTAssertEqual(
                sqlite3_prepare_v2(db, "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'", -1, &stmt, nil),
                SQLITE_OK
            )
            defer { if let stmt { sqlite3_finalize(stmt) } }
            var tables = Set<String>()
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let cStr = sqlite3_column_text(stmt, 0) {
                    tables.insert(String(cString: cStr))
                }
            }
            return tables
        }

        let archiveTables = try listUserTables(at: archiveURL.path)
        let captureTables = try listUserTables(at: captureURL.path)

        XCTAssertFalse(archiveTables.contains("observations"))
        XCTAssertFalse(archiveTables.contains("people"))
        XCTAssertFalse(archiveTables.contains("sync_devices"))
        XCTAssertTrue(archiveTables.contains("connector_accounts"))
        XCTAssertTrue(archiveTables.contains("archive_messages"))

        XCTAssertTrue(captureTables.contains("observations"))
        XCTAssertFalse(captureTables.contains("connector_accounts"))
        XCTAssertFalse(captureTables.contains("archive_messages"))
        XCTAssertFalse(captureTables.contains("observation_archive_links"))

        // capture.db remains completely untouched and archive.sqlite is excluded from backup.
        let captureInbox = try captureStore.inbox(InboxQuery(scope: .inbox(app: nil, saved: false), limit: 10))
        XCTAssertTrue(captureInbox.isEmpty)
        let backupExcluded = try archiveURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        XCTAssertEqual(backupExcluded, true)
    }

    // MARK: - 4. Regression: Subtitle-Bearing GitHub Observations Reconcile When Body Is Non-Empty

    func testLiveReconciliationPreservesSubtitleWhenBodyIsNonEmpty() throws {
        let captureURL = tempDir.appendingPathComponent("capture-subtitle.db")
        let archiveURL = tempDir.appendingPathComponent("archive-subtitle.sqlite")

        let captureStore = try CaptureStore(path: captureURL.path)
        let archiveStore = try ArchiveStore(databaseURL: archiveURL)
        defer { archiveStore.close() }

        let accountID = "github:3003"
        try archiveStore.upsertAccount(ConnectorAccount(
            accountID: accountID,
            providerID: "github",
            accountHandle: "github:octocat",
            enabledCapabilities: [.historyRead, .threadHydration]
        ))

        let conversationID = "\(accountID)::github:notifdex/notifdex#438"
        let messageSentAt = fixedNow.addingTimeInterval(-90)
        try archiveStore.applySyncBatch(
            accountID: accountID,
            conversations: [
                ArchiveConversation(
                    conversationID: conversationID,
                    accountID: accountID,
                    appID: "GitHub",
                    providerThreadID: "github:notifdex/notifdex#438",
                    subject: "Phase 1 Archive Plane convergence and guardrails",
                    lastMessageAt: messageSentAt,
                    isGroup: true
                )
            ],
            messages: [
                ArchiveMessage(
                    messageID: "\(conversationID)::comment:8801",
                    conversationID: conversationID,
                    providerMessageID: "comment:8801",
                    sourceTier: .officialAPI,
                    direction: .inbound,
                    senderHandle: "github:monalisa",
                    bodyPlain: "Please preserve subtitle metadata during live reconciliation.",
                    sentAt: messageSentAt
                )
            ],
            participants: [
                ArchiveParticipant(
                    conversationID: conversationID,
                    normalizedHandle: "github:monalisa",
                    displayName: "Monalisa Octo"
                )
            ],
            syncedAt: fixedNow
        )

        // Seed two realistic subtitle-bearing GitHub observations with non-empty bodies:
        // 1) App-titled notification whose subtitle holds the PR subject + non-empty body snippet.
        let (obs1ID, _, _) = try captureStore.recordDirectObservation(
            sourceID: "mac-e2e:notificationcenter",
            originDeviceID: "mac-e2e",
            appLabel: "GitHub",
            title: "GitHub Notifications",
            subtitle: "Phase 1 Archive Plane convergence and guardrails",
            body: "Please preserve subtitle metadata during live reconciliation.",
            capturedAt: messageSentAt.addingTimeInterval(15).timeIntervalSince1970,
            origin: .mac,
            channel: .macosAX
        )
        // 2) Sender-titled notification whose subtitle holds repo#number + non-empty paraphrased body.
        let (obs2ID, _, _) = try captureStore.recordDirectObservation(
            sourceID: "mac-e2e:notificationcenter",
            originDeviceID: "mac-e2e",
            appLabel: "GitHub",
            title: "monalisa",
            subtitle: "notifdex/notifdex#438",
            body: "Requested your review on this pull request.",
            capturedAt: messageSentAt.addingTimeInterval(25).timeIntervalSince1970,
            origin: .mac,
            channel: .macosAX
        )

        let entries = try captureStore.inbox(InboxQuery(scope: .inbox(app: nil, saved: false), limit: 20))
        // Construct descriptors using the exact live reconciliation mapping used on macOS & iOS.
        let descriptors = entries.map { entry in
            ArchiveObservationDescriptor(
                observationID: entry.id,
                appID: entry.app,
                senderDisplayName: entry.title,
                senderHandle: nil,
                title: ArchiveObservationDescriptor.combinedTitle(
                    title: entry.title,
                    subtitle: entry.subtitle
                ),
                bodyPreview: entry.body.isEmpty ? entry.subtitle : entry.body,
                observedAt: Date(timeIntervalSince1970: entry.capturedAt)
            )
        }

        let reconciler = ArchiveReconciler(store: archiveStore)
        let links = try reconciler.reconcile(observations: descriptors)
        XCTAssertEqual(links.count, 2, "Both subtitle-bearing observations must reconcile into observation_archive_links")

        let link1 = try XCTUnwrap(try archiveStore.links(observationID: obs1ID).first)
        XCTAssertEqual(link1.conversationID, conversationID)
        XCTAssertEqual(link1.archiveMessageID, "\(conversationID)::comment:8801")

        let link2 = try XCTUnwrap(try archiveStore.links(observationID: obs2ID).first)
        XCTAssertEqual(link2.conversationID, conversationID)
        XCTAssertEqual(link2.archiveMessageID, "\(conversationID)::comment:8801")

        XCTAssertNotNil(try archiveStore.thread(forObservationID: obs1ID))
        XCTAssertNotNil(try archiveStore.thread(forObservationID: obs2ID))
    }
}
