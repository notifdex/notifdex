import XCTest
import Foundation
@testable import NotifdexArchive
@testable import NotifdexConnectors

private final class LockedTestState<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ initial: Value) {
        self.value = initial
    }

    func withValue<R>(_ body: (inout Value) -> R) -> R {
        lock.withLock { body(&value) }
    }
}

private final class GitHubMockURLProtocol: URLProtocol {
    static let lock = NSLock()
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    static var recordedRequests: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let currentHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))? = Self.lock.withLock {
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

    static func reset() {
        lock.withLock {
            handler = nil
            recordedRequests = []
        }
    }

    static func snapshotRequests() -> [URLRequest] {
        lock.withLock { recordedRequests }
    }
}

final class GitHubConnectorTests: XCTestCase {
    private let fixedNow = Date(timeIntervalSince1970: 1_766_700_000) // 2025-12-25T22:00:00Z

    override func setUp() {
        super.setUp()
        GitHubMockURLProtocol.reset()
    }

    override func tearDown() {
        GitHubMockURLProtocol.reset()
        super.tearDown()
    }

    private func makeMockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GitHubMockURLProtocol.self]
        return URLSession(configuration: config)
    }

    private func assertAllRequestsWereGET(file: StaticString = #filePath, line: UInt = #line) {
        let requests = GitHubMockURLProtocol.snapshotRequests()
        XCTAssertFalse(requests.isEmpty, "Expected at least one mocked HTTP request", file: file, line: line)
        for request in requests {
            XCTAssertEqual(
                request.httpMethod,
                "GET",
                "Hard read-only violation: non-GET request \(request.httpMethod ?? "nil") to \(request.url?.path ?? "")",
                file: file,
                line: line
            )
        }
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

    // MARK: - 1. Connector Metadata & Reference Parsing

    func testConnectorMetadataAndThreadReferenceParsing() {
        let connector = GitHubConnector(tokenStore: InMemoryTokenStore(), session: makeMockSession())
        XCTAssertEqual(connector.providerID, "github")
        XCTAssertEqual(connector.displayName, "GitHub")
        XCTAssertEqual(connector.sourceTier, .officialAPI)
        XCTAssertEqual(connector.capabilities, [.historyRead, .threadHydration])

        let apiPR = GitHubThreadReference.parse("https://api.github.com/repos/Notifdex/Notifdex/pulls/434")
        XCTAssertEqual(apiPR?.providerThreadID, "github:notifdex/notifdex#434")
        XCTAssertEqual(apiPR?.kind, .pullRequest)
        XCTAssertEqual(apiPR?.conversationID(forAccountID: "acct-gh-1"), "acct-gh-1::github:notifdex/notifdex#434")

        let webIssue = GitHubThreadReference.parse("https://github.com/Octo-Org/App/issues/99")
        XCTAssertEqual(webIssue?.providerThreadID, "github:octo-org/app#99")
        XCTAssertEqual(webIssue?.kind, .issue)

        let canonical = GitHubThreadReference.parse("github:Owner/Repo#7")
        XCTAssertEqual(canonical?.providerThreadID, "github:owner/repo#7")

        XCTAssertNil(GitHubThreadReference.parse("https://github.com/owner/repo/releases/tag/v1.0"))
        XCTAssertNil(GitHubThreadReference.parse("github:../escape#1"))
    }

    // MARK: - 2. Bounded Initial Backfill (30-Day Window + Max Thread Cap + Pagination + Dedup)

    func testBoundedInitialBackfillEnforces30DayWindowAndMaxThreadCap() async throws {
        let tokenStore = InMemoryTokenStore(initialTokens: ["acct-gh-1": "gho_mock_device_token"])
        let now = fixedNow
        let recentDateStr = GitHubJSONDecoder.formatISO8601(now.addingTimeInterval(-3 * 86_400))
        let olderRecentStr = GitHubJSONDecoder.formatISO8601(now.addingTimeInterval(-10 * 86_400))
        let expiredDateStr = GitHubJSONDecoder.formatISO8601(now.addingTimeInterval(-45 * 86_400))

        GitHubMockURLProtocol.lock.withLock {
            GitHubMockURLProtocol.handler = { request in
                let url = try XCTUnwrap(request.url)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer gho_mock_device_token")

                if url.path == "/notifications" {
                    let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
                    let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).compactMap { item in
                        item.value.map { (item.name, $0) }
                    })
                    XCTAssertEqual(query["all"], "true")

                    if query["page"] == "1" {
                        XCTAssertNotNil(query["since"], "Initial backfill must pass bounded since parameter")
                        XCTAssertNil(request.value(forHTTPHeaderField: "If-Modified-Since"))
                        let body = """
                        [
                          {
                            "id": "n-1",
                            "unread": true,
                            "reason": "mention",
                            "updated_at": "\(recentDateStr)",
                            "subject": {
                              "title": "Issue One",
                              "url": "https://api.github.com/repos/notifdex/app/issues/1",
                              "type": "Issue"
                            },
                            "repository": { "full_name": "notifdex/app" }
                          },
                          {
                            "id": "n-1-dup",
                            "unread": false,
                            "reason": "comment",
                            "updated_at": "\(recentDateStr)",
                            "subject": {
                              "title": "Issue One",
                              "url": "https://api.github.com/repos/notifdex/app/issues/1",
                              "type": "Issue"
                            },
                            "repository": { "full_name": "notifdex/app" }
                          },
                          {
                            "id": "n-rel",
                            "unread": false,
                            "reason": "subscribed",
                            "updated_at": "\(recentDateStr)",
                            "subject": {
                              "title": "v1.0.0",
                              "url": "https://api.github.com/repos/notifdex/app/releases/10",
                              "type": "Release"
                            },
                            "repository": { "full_name": "notifdex/app" }
                          }
                        ]
                        """
                        return self.jsonResponse(
                            url: url,
                            headers: [
                                "Last-Modified": "Thu, 25 Dec 2025 22:00:00 GMT",
                                "X-Poll-Interval": "60",
                                "Link": "<https://api.github.com/notifications?all=true&per_page=2&page=2>; rel=\"next\""
                            ],
                            body: body
                        )
                    } else {
                        // Page 2 has one recent issue (#2), one extra recent issue (#3) exceeding cap=2, and one 45-day-old issue (#4).
                        let body = """
                        [
                          {
                            "id": "n-2",
                            "unread": true,
                            "reason": "author",
                            "updated_at": "\(olderRecentStr)",
                            "subject": {
                              "title": "Issue Two",
                              "url": "https://api.github.com/repos/notifdex/app/issues/2",
                              "type": "Issue"
                            },
                            "repository": { "full_name": "notifdex/app" }
                          },
                          {
                            "id": "n-3",
                            "unread": true,
                            "reason": "author",
                            "updated_at": "\(olderRecentStr)",
                            "subject": {
                              "title": "Issue Three Over Cap",
                              "url": "https://api.github.com/repos/notifdex/app/issues/3",
                              "type": "Issue"
                            },
                            "repository": { "full_name": "notifdex/app" }
                          },
                          {
                            "id": "n-4-old",
                            "unread": false,
                            "reason": "subscribed",
                            "updated_at": "\(expiredDateStr)",
                            "subject": {
                              "title": "Old Issue",
                              "url": "https://api.github.com/repos/notifdex/app/issues/4",
                              "type": "Issue"
                            },
                            "repository": { "full_name": "notifdex/app" }
                          }
                        ]
                        """
                        return self.jsonResponse(url: url, body: body)
                    }
                }

                if url.path == "/user" {
                    return self.jsonResponse(url: url, body: #"{"id":10,"login":"ViewerDev","name":"Viewer Dev"}"#)
                }

                if url.path == "/repos/notifdex/app/issues/1" {
                    return self.jsonResponse(url: url, body: """
                    {"id":101,"number":1,"title":"Issue One","body":"Opening issue 1","user":{"id":20,"login":"alice"},"created_at":"\(recentDateStr)","updated_at":"\(recentDateStr)"}
                    """)
                }
                if url.path == "/repos/notifdex/app/issues/1/comments" {
                    return self.jsonResponse(url: url, body: "[]")
                }
                if url.path == "/repos/notifdex/app/issues/2" {
                    return self.jsonResponse(url: url, body: """
                    {"id":102,"number":2,"title":"Issue Two","body":"Opening issue 2","user":{"id":10,"login":"viewerdev"},"created_at":"\(olderRecentStr)","updated_at":"\(olderRecentStr)"}
                    """)
                }
                if url.path == "/repos/notifdex/app/issues/2/comments" {
                    return self.jsonResponse(url: url, body: "[]")
                }

                XCTFail("Unexpected request path: \(url.path)")
                throw URLError(.unsupportedURL)
            }
        }

        let config = GitHubConnectorConfiguration(
            initialBackfillDays: 30,
            maxThreadsPerSync: 2,
            notificationsPageSize: 2
        )
        let connector = GitHubConnector(
            tokenStore: tokenStore,
            session: makeMockSession(),
            configuration: config,
            nowProvider: { now }
        )

        let batch = try await connector.syncIncremental(accountID: "acct-gh-1", cursor: nil)
        assertAllRequestsWereGET()

        XCTAssertTrue(batch.hasMore, "Expected hasMore=true when threads exceed maxThreadsPerSync")
        XCTAssertEqual(batch.conversations.count, 2)
        XCTAssertEqual(
            batch.conversations.map(\.providerThreadID),
            ["github:notifdex/app#1", "github:notifdex/app#2"]
        )
        XCTAssertEqual(batch.conversations.map(\.appID), ["GitHub", "GitHub"])

        // Verify cursor captured Last-Modified and poll interval
        let nextCursor = try XCTUnwrap(batch.nextCursor)
        XCTAssertEqual(nextCursor.accountID, "acct-gh-1")
        XCTAssertEqual(nextCursor.scope, "notifications")
        let decodedCursor = try XCTUnwrap(GitHubSyncCursorPayload.decode(from: nextCursor.cursorToken))
        XCTAssertEqual(decodedCursor.lastModified, "Thu, 25 Dec 2025 22:00:00 GMT")
        XCTAssertEqual(decodedCursor.pollIntervalSeconds, 60)

        // Verify old notifications (> 30 days) are filtered even when cap is large.
        GitHubMockURLProtocol.reset()
        GitHubMockURLProtocol.lock.withLock {
            GitHubMockURLProtocol.handler = { request in
                let url = try XCTUnwrap(request.url)
                if url.path == "/notifications" {
                    let body = """
                    [
                      {
                        "id": "n-old-only",
                        "unread": false,
                        "reason": "subscribed",
                        "updated_at": "\(expiredDateStr)",
                        "subject": {
                          "title": "Expired Thread",
                          "url": "https://api.github.com/repos/notifdex/app/issues/999",
                          "type": "Issue"
                        },
                        "repository": { "full_name": "notifdex/app" }
                      }
                    ]
                    """
                    return self.jsonResponse(url: url, headers: ["Last-Modified": "Thu, 25 Dec 2025 22:05:00 GMT"], body: body)
                }
                XCTFail("Should not hydrate expired notification thread: \(url.path)")
                throw URLError(.unsupportedURL)
            }
        }
        let emptyBackfill = try await GitHubConnector(
            tokenStore: tokenStore,
            session: makeMockSession(),
            configuration: GitHubConnectorConfiguration(initialBackfillDays: 30, maxThreadsPerSync: 200),
            nowProvider: { now }
        ).syncIncremental(accountID: "acct-gh-1", cursor: nil)
        XCTAssertTrue(emptyBackfill.conversations.isEmpty)
        XCTAssertTrue(emptyBackfill.messages.isEmpty)
        XCTAssertFalse(emptyBackfill.hasMore)
        assertAllRequestsWereGET()
    }

    // MARK: - 3. 304 Not Modified Incremental Cursor Sync

    func testIncrementalSyncHandles304NotModifiedAndPreservesCursor() async throws {
        let tokenStore = InMemoryTokenStore(initialTokens: ["acct-gh-1": "github_pat_mock_123"])
        let existingPayload = GitHubSyncCursorPayload(
            lastModified: "Thu, 25 Dec 2025 21:00:00 GMT",
            lastSyncedAt: fixedNow.addingTimeInterval(-3600),
            pollIntervalSeconds: 60
        )
        let existingCursor = ConnectorCursor(
            accountID: "acct-gh-1",
            scope: "notifications",
            cursorToken: existingPayload.encodeToCursorToken(),
            updatedAt: fixedNow.addingTimeInterval(-3600)
        )

        GitHubMockURLProtocol.lock.withLock {
            GitHubMockURLProtocol.handler = { request in
                let url = try XCTUnwrap(request.url)
                XCTAssertEqual(url.path, "/notifications")
                XCTAssertEqual(
                    request.value(forHTTPHeaderField: "If-Modified-Since"),
                    "Thu, 25 Dec 2025 21:00:00 GMT"
                )
                return self.jsonResponse(
                    url: url,
                    statusCode: 304,
                    headers: ["Last-Modified": "Thu, 25 Dec 2025 21:00:00 GMT", "X-Poll-Interval": "60"],
                    body: ""
                )
            }
        }

        let connector = GitHubConnector(
            tokenStore: tokenStore,
            session: makeMockSession(),
            nowProvider: { self.fixedNow }
        )
        let batch = try await connector.syncIncremental(accountID: "acct-gh-1", cursor: existingCursor)
        assertAllRequestsWereGET()

        XCTAssertTrue(batch.conversations.isEmpty)
        XCTAssertTrue(batch.messages.isEmpty)
        XCTAssertTrue(batch.participants.isEmpty)
        XCTAssertFalse(batch.hasMore)
        XCTAssertEqual(batch.nextCursor, existingCursor)
        XCTAssertEqual(GitHubMockURLProtocol.snapshotRequests().count, 1)
    }

    // MARK: - 4. Viewer-Based Inbound vs Outbound Classification (Issue + Comments + PR Review Comments)

    func testPullRequestHydrationClassifiesInboundVsOutboundAndNormalizesParticipants() async throws {
        let tokenStore = InMemoryTokenStore(initialTokens: ["acct-gh-pr": "ghp_mock_pat_xyz"])
        let userFetchCount = LockedTestState<Int>(0)

        GitHubMockURLProtocol.lock.withLock {
            GitHubMockURLProtocol.handler = { request in
                let url = try XCTUnwrap(request.url)
                switch url.path {
                case "/notifications":
                    let body = """
                    [
                      {
                        "id": "notif-pr-42",
                        "unread": true,
                        "reason": "review_requested",
                        "updated_at": "2025-12-25T21:30:00Z",
                        "subject": {
                          "title": "Add read-only GitHub connector",
                          "url": "https://api.github.com/repos/Notifdex/Notifdex/pulls/42",
                          "type": "PullRequest"
                        },
                        "repository": { "full_name": "Notifdex/Notifdex" }
                      }
                    ]
                    """
                    return self.jsonResponse(url: url, headers: ["Last-Modified": "Thu, 25 Dec 2025 21:30:00 GMT"], body: body)

                case "/user":
                    userFetchCount.withValue { $0 += 1 }
                    return self.jsonResponse(url: url, body: #"{"id":7,"login":"OctoCat","name":"The Octocat"}"#)

                case "/repos/Notifdex/Notifdex/issues/42":
                    let body = """
                    {
                      "id": 90042,
                      "number": 42,
                      "title": "Add read-only GitHub connector",
                      "body": "Initial PR description from reviewer",
                      "user": { "id": 88, "login": "AliceDev" },
                      "created_at": "2025-12-25T20:00:00Z",
                      "updated_at": "2025-12-25T21:30:00Z",
                      "pull_request": { "url": "https://api.github.com/repos/Notifdex/Notifdex/pulls/42" }
                    }
                    """
                    return self.jsonResponse(url: url, body: body)

                case "/repos/Notifdex/Notifdex/issues/42/comments":
                    let body = """
                    [
                      {
                        "id": 5001,
                        "body": "Looks great, checking rate limit headers now.",
                        "user": { "id": 7, "login": "octocat" },
                        "created_at": "2025-12-25T20:15:00Z",
                        "updated_at": "2025-12-25T20:15:00Z"
                      },
                      {
                        "id": 5002,
                        "body": "Added deterministic Retry-After tests!",
                        "user": { "id": 99, "login": "BobReviewer" },
                        "created_at": "2025-12-25T21:00:00Z",
                        "updated_at": "2025-12-25T21:00:00Z"
                      }
                    ]
                    """
                    return self.jsonResponse(url: url, body: body)

                case "/repos/Notifdex/Notifdex/pulls/42/comments":
                    let body = """
                    [
                      {
                        "id": 7001,
                        "body": "Nit: keep GET guard strict here.",
                        "user": { "id": 7, "login": "OCTOCAT" },
                        "path": "Sources/NotifdexConnectors/Providers/GitHub/GitHubAPIClient.swift",
                        "created_at": "2025-12-25T20:30:00Z",
                        "updated_at": "2025-12-25T20:30:00Z"
                      }
                    ]
                    """
                    return self.jsonResponse(url: url, body: body)

                default:
                    XCTFail("Unexpected URL: \(url.absoluteString)")
                    throw URLError(.unsupportedURL)
                }
            }
        }

        let connector = GitHubConnector(
            tokenStore: tokenStore,
            session: makeMockSession(),
            nowProvider: { self.fixedNow }
        )

        let batch = try await connector.syncIncremental(accountID: "acct-gh-pr", cursor: nil)
        assertAllRequestsWereGET()
        XCTAssertEqual(userFetchCount.withValue { $0 }, 1, "GET /user must be fetched once per sync")

        XCTAssertEqual(batch.conversations.count, 1)
        let conv = try XCTUnwrap(batch.conversations.first)
        XCTAssertEqual(conv.appID, "GitHub")
        XCTAssertEqual(conv.providerThreadID, "github:notifdex/notifdex#42")
        XCTAssertEqual(conv.conversationID, "acct-gh-pr::github:notifdex/notifdex#42")
        XCTAssertEqual(conv.subject, "Add read-only GitHub connector")
        XCTAssertTrue(conv.isGroup, "3 distinct participants should mark thread as group")

        // Verify chronological ordering & direction classification across issue + issue comments + PR review comments
        XCTAssertEqual(batch.messages.count, 4)
        XCTAssertEqual(
            batch.messages.map(\.providerMessageID),
            ["issue:90042", "comment:5001", "review_comment:7001", "comment:5002"]
        )
        XCTAssertEqual(
            batch.messages.map(\.direction),
            [.inbound, .outbound, .outbound, .inbound]
        )
        XCTAssertEqual(
            batch.messages.map(\.senderHandle),
            ["github:alicedev", "github:octocat", "github:octocat", "github:bobreviewer"]
        )
        for msg in batch.messages {
            XCTAssertEqual(msg.sourceTier, .officialAPI)
            XCTAssertEqual(msg.sendState, .synced)
        }

        XCTAssertEqual(
            batch.participants.map(\.normalizedHandle),
            ["github:alicedev", "github:bobreviewer", "github:octocat"]
        )
        let viewerParticipant = batch.participants.first { $0.normalizedHandle == "github:octocat" }
        XCTAssertEqual(viewerParticipant?.displayName, "The Octocat")

        // Verify direct ArchiveStore persistence round-trip
        let store = try ArchiveStore.inMemory()
        defer { store.close() }
        try store.upsertAccount(ConnectorAccount(
            accountID: "acct-gh-pr",
            providerID: "github",
            accountHandle: "github:octocat",
            enabledCapabilities: [.historyRead, .threadHydration]
        ))
        try store.applySyncBatch(
            accountID: "acct-gh-pr",
            conversations: batch.conversations,
            messages: batch.messages,
            participants: batch.participants,
            cursor: batch.nextCursor,
            syncedAt: batch.fetchedAt
        )
        let storedThread = try XCTUnwrap(try store.thread(forConversationID: conv.conversationID, maxMessages: 20))
        XCTAssertEqual(storedThread.messages.count, 4)
        XCTAssertEqual(storedThread.participants.count, 3)

        // Also verify direct hydrateConversation using canonical providerThreadID
        let hydratedDirect = try await connector.hydrateConversation(
            accountID: "acct-gh-pr",
            providerThreadID: "github:Notifdex/Notifdex#42"
        )
        XCTAssertEqual(hydratedDirect.messages.count, 4)
        assertAllRequestsWereGET()
    }

    // MARK: - 5. 401 & 403 Token Revocation Graceful Degradation (Zero PII + Local Cache Intact)

    func testTokenRevocationReturnsNonPIIErrorAndPreservesLocalArchiveCache() async throws {
        let secretPAT = "github_pat_SUPER_SECRET_REVOKED_TOKEN_999"
        let tokenStore = InMemoryTokenStore(initialTokens: ["acct-revoked": secretPAT])
        let store = try ArchiveStore.inMemory()
        defer { store.close() }

        // Seed existing cached conversation & message in ArchiveStore before revocation.
        try store.upsertAccount(ConnectorAccount(
            accountID: "acct-revoked",
            providerID: "github",
            accountHandle: "github:octocat",
            enabledCapabilities: [.historyRead, .threadHydration]
        ))
        let cachedConv = ArchiveConversation(
            conversationID: "acct-revoked::github:notifdex/notifdex#10",
            accountID: "acct-revoked",
            appID: "GitHub",
            providerThreadID: "github:notifdex/notifdex#10",
            subject: "Existing local thread",
            lastMessageAt: fixedNow.addingTimeInterval(-600),
            isGroup: false
        )
        let cachedMsg = ArchiveMessage(
            messageID: "acct-revoked::github:notifdex/notifdex#10::issue:10",
            conversationID: cachedConv.conversationID,
            providerMessageID: "issue:10",
            sourceTier: .officialAPI,
            direction: .inbound,
            senderHandle: "github:alice",
            bodyPlain: "Cached archive message that must survive revocation",
            sentAt: fixedNow.addingTimeInterval(-600)
        )
        try store.applySyncBatch(
            accountID: "acct-revoked",
            conversations: [cachedConv],
            messages: [cachedMsg],
            participants: [ArchiveParticipant(conversationID: cachedConv.conversationID, normalizedHandle: "github:alice", displayName: "Alice")],
            syncedAt: fixedNow.addingTimeInterval(-600)
        )

        let connector = GitHubConnector(tokenStore: tokenStore, session: makeMockSession())

        // Case A: 401 Unauthorized
        GitHubMockURLProtocol.lock.withLock {
            GitHubMockURLProtocol.handler = { request in
                return self.jsonResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 401,
                    body: #"{"message":"Bad credentials for user octocat"}"#
                )
            }
        }
        do {
            _ = try await connector.syncIncremental(accountID: "acct-revoked", cursor: nil)
            XCTFail("Expected unauthorized error on 401")
        } catch let error as ConnectorError {
            XCTAssertEqual(error.code, .unauthorized)
            XCTAssertEqual(error.httpStatus, 401)
            XCTAssertFalse(error.description.contains(secretPAT))
            XCTAssertFalse(error.description.contains("octocat"))
            try store.updateAccountSyncState(accountID: "acct-revoked", lastSyncAt: fixedNow, lastErrorCode: error.code)
        }

        // Case B: 403 Forbidden (non-rate-limit token scope revocation)
        GitHubMockURLProtocol.lock.withLock {
            GitHubMockURLProtocol.handler = { request in
                return self.jsonResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 403,
                    headers: ["X-RateLimit-Remaining": "4999"],
                    body: #"{"message":"Resource not accessible by personal access token"}"#
                )
            }
        }
        do {
            _ = try await connector.syncIncremental(accountID: "acct-revoked", cursor: nil)
            XCTFail("Expected forbidden error on 403")
        } catch let error as ConnectorError {
            XCTAssertEqual(error.code, .forbidden)
            XCTAssertEqual(error.httpStatus, 403)
            XCTAssertFalse(error.description.contains(secretPAT))
        }

        assertAllRequestsWereGET()

        // Confirm local archive cache remained intact after 401 & 403
        let preservedThread = try XCTUnwrap(try store.thread(forConversationID: cachedConv.conversationID, maxMessages: 10))
        XCTAssertEqual(preservedThread.messages, [cachedMsg])
        let accountState = try XCTUnwrap(try store.account(id: "acct-revoked"))
        XCTAssertEqual(accountState.lastErrorCode, .unauthorized)

        // Case C: Missing token in TokenStore
        do {
            _ = try await connector.syncIncremental(accountID: "acct-missing", cursor: nil)
            XCTFail("Expected tokenMissing error")
        } catch let error as ConnectorError {
            XCTAssertEqual(error.code, .tokenMissing)
        }
    }

    // MARK: - 6. Rate-Limit Handling (429 Retry-After, 403 X-RateLimit-Remaining: 0 + X-RateLimit-Reset)

    func testRateLimitResponsesExtractRetryAfterAndResetBackoffMetadata() async throws {
        let tokenStore = InMemoryTokenStore(initialTokens: ["acct-rl": "gho_rate_limit_token"])
        let now = fixedNow
        let connector = GitHubConnector(
            tokenStore: tokenStore,
            session: makeMockSession(),
            nowProvider: { now }
        )

        // 1. HTTP 429 with numeric Retry-After
        GitHubMockURLProtocol.lock.withLock {
            GitHubMockURLProtocol.handler = { request in
                return self.jsonResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 429,
                    headers: ["Retry-After": "120"],
                    body: #"{"message":"You have exceeded a secondary rate limit"}"#
                )
            }
        }
        do {
            _ = try await connector.syncIncremental(accountID: "acct-rl", cursor: nil)
            XCTFail("Expected rateLimited error for 429")
        } catch let error as ConnectorError {
            XCTAssertEqual(error.code, .rateLimited)
            XCTAssertEqual(error.httpStatus, 429)
            XCTAssertEqual(error.retryAfterSeconds, 120)
            XCTAssertFalse(error.description.contains("gho_rate_limit_token"))
        }

        // 2. HTTP 403 with X-RateLimit-Remaining: 0 and X-RateLimit-Reset epoch
        let resetEpoch = Int(now.timeIntervalSince1970) + 345
        GitHubMockURLProtocol.lock.withLock {
            GitHubMockURLProtocol.handler = { request in
                return self.jsonResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 403,
                    headers: [
                        "X-RateLimit-Remaining": "0",
                        "X-RateLimit-Reset": "\(resetEpoch)"
                    ],
                    body: #"{"message":"API rate limit exceeded"}"#
                )
            }
        }
        do {
            _ = try await connector.syncIncremental(accountID: "acct-rl", cursor: nil)
            XCTFail("Expected rateLimited error for 403 with X-RateLimit-Remaining: 0")
        } catch let error as ConnectorError {
            XCTAssertEqual(error.code, .rateLimited)
            XCTAssertEqual(error.httpStatus, 403)
            XCTAssertEqual(try XCTUnwrap(error.retryAfterSeconds), 345, accuracy: 0.5)
        }

        // 3. HTTP 429 with HTTP-date Retry-After
        GitHubMockURLProtocol.lock.withLock {
            GitHubMockURLProtocol.handler = { request in
                // fixedNow is 2025-12-25T22:00:00Z -> +90s is 22:01:30 GMT
                return self.jsonResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 429,
                    headers: ["Retry-After": "Thu, 25 Dec 2025 22:01:30 GMT"],
                    body: #"{"message":"Rate limited"}"#
                )
            }
        }
        do {
            _ = try await connector.syncIncremental(accountID: "acct-rl", cursor: nil)
            XCTFail("Expected rateLimited error for HTTP-date Retry-After")
        } catch let error as ConnectorError {
            XCTAssertEqual(error.code, .rateLimited)
            XCTAssertEqual(error.httpStatus, 429)
            XCTAssertEqual(try XCTUnwrap(error.retryAfterSeconds), 90, accuracy: 1.0)
        }

        assertAllRequestsWereGET()
    }
}
