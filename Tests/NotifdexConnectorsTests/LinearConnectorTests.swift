import XCTest
import Foundation
@testable import NotifdexArchive
@testable import NotifdexConnectors

private final class LinearMockURLProtocol: URLProtocol {
    struct RecordedRequest: Sendable {
        let method: String?
        let url: URL?
        let authorization: String?
        let contentType: String?
        let bodyString: String
    }

    static let lock = NSLock()
    static var handler: ((URLRequest, String) throws -> (HTTPURLResponse, Data))?
    static var recordedRequests: [RecordedRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let bodyData = Self.extractBody(from: request)
        let bodyString = String(data: bodyData, encoding: .utf8) ?? ""
        let recorded = RecordedRequest(
            method: request.httpMethod,
            url: request.url,
            authorization: request.value(forHTTPHeaderField: "Authorization"),
            contentType: request.value(forHTTPHeaderField: "Content-Type"),
            bodyString: bodyString
        )

        let currentHandler: ((URLRequest, String) throws -> (HTTPURLResponse, Data))? = Self.lock.withLock {
            Self.recordedRequests.append(recorded)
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

    static func reset() {
        lock.withLock {
            handler = nil
            recordedRequests = []
        }
    }

    static func snapshotRequests() -> [RecordedRequest] {
        lock.withLock { recordedRequests }
    }

    private static func extractBody(from request: URLRequest) -> Data {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else {
            return Data()
        }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count > 0 {
                data.append(buffer, count: count)
            } else {
                break
            }
        }
        return data
    }
}

final class LinearConnectorTests: XCTestCase {
    private let fixedNow = Date(timeIntervalSince1970: 1_766_700_000) // 2025-12-25T22:00:00Z

    override func setUp() {
        super.setUp()
        LinearMockURLProtocol.reset()
    }

    override func tearDown() {
        LinearMockURLProtocol.reset()
        super.tearDown()
    }

    private func makeMockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LinearMockURLProtocol.self]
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

    private func assertAllRequestsWereReadOnlyGraphQL(
        expectedAPIKey: String? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let requests = LinearMockURLProtocol.snapshotRequests()
        XCTAssertFalse(requests.isEmpty, "Expected at least one mocked GraphQL request", file: file, line: line)
        for req in requests {
            XCTAssertEqual(req.method, "POST", file: file, line: line)
            XCTAssertEqual(req.url?.absoluteString, "https://api.linear.app/graphql", file: file, line: line)
            XCTAssertEqual(req.contentType, "application/json", file: file, line: line)
            if let expectedAPIKey {
                XCTAssertEqual(req.authorization, expectedAPIKey, file: file, line: line)
            }
            XCTAssertFalse(
                req.bodyString.lowercased().contains("mutation"),
                "Hard read-only violation: outgoing GraphQL payload contained mutation: \(req.bodyString)",
                file: file,
                line: line
            )
        }
    }

    // MARK: - 1. Metadata & Validate API Key

    func testConnectorMetadataAndValidateAPIKey() async throws {
        let tokenStore = InMemoryTokenStore()
        let connector = LinearConnector(
            tokenStore: tokenStore,
            session: makeMockSession(),
            nowProvider: { self.fixedNow }
        )

        XCTAssertEqual(connector.providerID, "linear")
        XCTAssertEqual(connector.displayName, "Linear")
        XCTAssertEqual(connector.sourceTier, .officialAPI)
        XCTAssertEqual(connector.capabilities, [.historyRead, .threadHydration])

        LinearMockURLProtocol.lock.withLock {
            LinearMockURLProtocol.handler = { request, body in
                XCTAssertTrue(body.contains("NotifdexViewer"))
                return self.jsonResponse(
                    url: try XCTUnwrap(request.url),
                    body: """
                    {
                      "data": {
                        "viewer": {
                          "id": "usr-viewer-1",
                          "name": "Alex Rivera",
                          "email": "Alex@Notifdex.dev",
                          "displayName": "alexr"
                        }
                      }
                    }
                    """
                )
            }
        }

        let user = try await connector.validateAPIKey("  lin_api_test_key_123  ")
        XCTAssertEqual(user.id, "usr-viewer-1")
        XCTAssertEqual(user.name, "Alex Rivera")
        XCTAssertEqual(user.email, "Alex@Notifdex.dev")
        XCTAssertEqual(user.displayName, "alexr")
        XCTAssertEqual(user.normalizedHandle, "linear:alex@notifdex.dev")
        assertAllRequestsWereReadOnlyGraphQL(expectedAPIKey: "lin_api_test_key_123")

        // Empty API key fails fast without making a network request.
        LinearMockURLProtocol.reset()
        do {
            _ = try await connector.validateAPIKey("   ")
            XCTFail("Expected tokenMissing error for blank API key")
        } catch let error as ConnectorError {
            XCTAssertEqual(error.code, .tokenMissing)
        }
        XCTAssertTrue(LinearMockURLProtocol.snapshotRequests().isEmpty)
    }

    // MARK: - 2. Strict Query-Only Runtime Guard

    func testStrictQueryOnlyGuardRejectsMutationsAndSubscriptionsBeforeNetwork() async throws {
        let client = LinearAPIClient(session: makeMockSession(), nowProvider: { self.fixedNow })

        XCTAssertTrue(LinearAPIClient.isStrictlyReadOnlyQuery("query Viewer { viewer { id } }"))
        XCTAssertTrue(LinearAPIClient.isStrictlyReadOnlyQuery("{ viewer { id } }"))
        XCTAssertFalse(LinearAPIClient.isStrictlyReadOnlyQuery("mutation CreateIssue { issueCreate(input: {}) { success } }"))
        XCTAssertFalse(LinearAPIClient.isStrictlyReadOnlyQuery("query A { viewer { id } } mutation B { issueDelete(id: \"1\") { success } }"))
        XCTAssertFalse(LinearAPIClient.isStrictlyReadOnlyQuery("subscription OnIssue { issueUpdates { id } }"))
        XCTAssertFalse(LinearAPIClient.isStrictlyReadOnlyQuery("   "))

        do {
            let _: LinearViewerDataDTO = try await client.executeReadOnlyQuery(
                apiKey: "lin_api_readonly_test",
                query: "mutation { commentCreate(input: { issueId: \"1\", body: \"hi\" }) { success } }",
                variables: [:],
                context: "test_guard"
            )
            XCTFail("Expected unsupportedCapability for mutation payload")
        } catch let error as ConnectorError {
            XCTAssertEqual(error.code, .unsupportedCapability)
        }

        XCTAssertTrue(
            LinearMockURLProtocol.snapshotRequests().isEmpty,
            "Query-only runtime guard must block non-query payloads before hitting URLSession"
        )
    }

    // MARK: - 3. Bounded 30-Day / Max-Issues Backfill + Incremental updatedAt Cursor

    func testBoundedBackfillAndIncrementalUpdatedAtCursor() async throws {
        let tokenStore = InMemoryTokenStore(initialTokens: ["linear:usr-1": "lin_api_sync_key"])
        let now = fixedNow
        let twoDaysAgo = LinearJSONDecoder.formatISO8601(now.addingTimeInterval(-2 * 86_400))
        let oneDayAgo = LinearJSONDecoder.formatISO8601(now.addingTimeInterval(-1 * 86_400))
        let expired45DaysAgo = LinearJSONDecoder.formatISO8601(now.addingTimeInterval(-45 * 86_400))

        LinearMockURLProtocol.lock.withLock {
            LinearMockURLProtocol.handler = { request, body in
                let url = try XCTUnwrap(request.url)
                if body.contains("NotifdexViewer") {
                    return self.jsonResponse(
                        url: url,
                        body: """
                        {"data":{"viewer":{"id":"usr-1","name":"Viewer One","email":"viewer@team.dev","displayName":"viewer1"}}}
                        """
                    )
                }

                if body.contains("\"after\":\"cursor-page-1\"") {
                    return self.jsonResponse(
                        url: url,
                        body: """
                        {
                          "data": {
                            "issues": {
                              "nodes": [
                                {
                                  "id": "iss-2",
                                  "identifier": "ENG-2",
                                  "title": "Second issue",
                                  "description": "Details for ENG-2",
                                  "createdAt": "\(twoDaysAgo)",
                                  "updatedAt": "\(oneDayAgo)",
                                  "creator": {"id":"usr-1","name":"Viewer One","email":"viewer@team.dev"},
                                  "assignee": null,
                                  "comments": {"nodes":[]}
                                },
                                {
                                  "id": "iss-3-over-cap",
                                  "identifier": "ENG-3",
                                  "title": "Over cap issue",
                                  "description": "Should trigger hasMore",
                                  "createdAt": "\(twoDaysAgo)",
                                  "updatedAt": "\(oneDayAgo)",
                                  "creator": {"id":"usr-2","name":"Peer Dev","displayName":"peerdev"},
                                  "assignee": null,
                                  "comments": {"nodes":[]}
                                }
                              ],
                              "pageInfo": {"hasNextPage": false, "endCursor": null}
                            }
                          }
                        }
                        """
                    )
                }

                // First page: one recent issue + one expired 45-day issue that must be filtered during initial backfill.
                return self.jsonResponse(
                    url: url,
                    body: """
                    {
                      "data": {
                        "issues": {
                          "nodes": [
                            {
                              "id": "iss-1",
                              "identifier": "ENG-1",
                              "title": "First issue",
                              "description": "Details for ENG-1",
                              "createdAt": "\(twoDaysAgo)",
                              "updatedAt": "\(twoDaysAgo)",
                              "creator": {"id":"usr-2","name":"Peer Dev","displayName":"peerdev"},
                              "assignee": null,
                              "comments": {"nodes":[]}
                            },
                            {
                              "id": "iss-old",
                              "identifier": "ENG-0",
                              "title": "Expired issue",
                              "description": "Older than 30 days",
                              "createdAt": "\(expired45DaysAgo)",
                              "updatedAt": "\(expired45DaysAgo)",
                              "creator": {"id":"usr-2","name":"Peer Dev","displayName":"peerdev"},
                              "assignee": null,
                              "comments": {"nodes":[]}
                            }
                          ],
                          "pageInfo": {"hasNextPage": true, "endCursor": "cursor-page-1"}
                        }
                      }
                    }
                    """
                )
            }
        }

        let config = LinearConnectorConfiguration(
            initialBackfillDays: 30,
            maxIssuesPerSync: 2,
            pageSize: 2
        )
        let connector = LinearConnector(
            tokenStore: tokenStore,
            session: makeMockSession(),
            configuration: config,
            nowProvider: { now }
        )

        let batch = try await connector.syncIncremental(accountID: "linear:usr-1", cursor: nil)
        assertAllRequestsWereReadOnlyGraphQL(expectedAPIKey: "lin_api_sync_key")

        XCTAssertTrue(batch.hasMore)
        XCTAssertEqual(batch.conversations.count, 2)
        XCTAssertEqual(
            batch.conversations.map(\.conversationID),
            ["linear:usr-1::linear:ENG-1", "linear:usr-1::linear:ENG-2"]
        )
        XCTAssertEqual(
            batch.conversations.map(\.providerThreadID),
            ["linear:iss-1", "linear:iss-2"]
        )
        XCTAssertEqual(batch.conversations.map(\.appID), ["Linear", "Linear"])

        let nextCursor = try XCTUnwrap(batch.nextCursor)
        let decodedCursor = try XCTUnwrap(LinearSyncCursorPayload.decode(from: nextCursor.cursorToken))
        XCTAssertEqual(decodedCursor.updatedAtISO8601, oneDayAgo)

        // Incremental pass should pass the persisted updatedAt cursor as `$since`.
        LinearMockURLProtocol.reset()
        LinearMockURLProtocol.lock.withLock {
            LinearMockURLProtocol.handler = { request, body in
                let url = try XCTUnwrap(request.url)
                if body.contains("NotifdexViewer") {
                    return self.jsonResponse(
                        url: url,
                        body: #"{"data":{"viewer":{"id":"usr-1","name":"Viewer One","email":"viewer@team.dev"}}}"#
                    )
                }
                XCTAssertTrue(body.contains(oneDayAgo), "Incremental query must pass persisted updatedAt cursor")
                return self.jsonResponse(
                    url: url,
                    body: #"{"data":{"issues":{"nodes":[],"pageInfo":{"hasNextPage":false,"endCursor":null}}}}"#
                )
            }
        }

        let incrementalBatch = try await connector.syncIncremental(accountID: "linear:usr-1", cursor: nextCursor)
        XCTAssertTrue(incrementalBatch.conversations.isEmpty)
        XCTAssertFalse(incrementalBatch.hasMore)
        let preservedPayload = try XCTUnwrap(
            incrementalBatch.nextCursor.flatMap { LinearSyncCursorPayload.decode(from: $0.cursorToken) }
        )
        XCTAssertEqual(preservedPayload.updatedAtISO8601, oneDayAgo)
        assertAllRequestsWereReadOnlyGraphQL(expectedAPIKey: "lin_api_sync_key")
    }

    // MARK: - 4. Viewer-Based Inbound/Outbound Classification, Participant Normalization & Hydration

    func testIssueNormalizationClassifiesDirectionsNormalizesParticipantsAndHydrates() async throws {
        let tokenStore = InMemoryTokenStore(initialTokens: ["linear:v1": "lin_api_hydrate_key"])

        LinearMockURLProtocol.lock.withLock {
            LinearMockURLProtocol.handler = { request, body in
                let url = try XCTUnwrap(request.url)
                if body.contains("NotifdexViewer") {
                    return self.jsonResponse(
                        url: url,
                        body: """
                        {"data":{"viewer":{"id":"v1","name":"Jordan Lee","email":"Jordan@Notifdex.io","displayName":"jlee"}}}
                        """
                    )
                }
                XCTAssertTrue(body.contains("NotifdexSingleIssue"))
                return self.jsonResponse(
                    url: url,
                    body: """
                    {
                      "data": {
                        "issue": {
                          "id": "issue-uuid-42",
                          "identifier": "PROD-42",
                          "title": "Ship Wave 2 Linear Sync",
                          "description": "Implement strictly read-only GraphQL issue sync.",
                          "url": "https://linear.app/notifdex/issue/PROD-42",
                          "createdAt": "2025-12-25T18:00:00.000Z",
                          "updatedAt": "2025-12-25T20:00:00.000Z",
                          "creator": {"id":"u-alice","name":"Alice Chen","email":"Alice@Notifdex.io","displayName":"achen"},
                          "assignee": {"id":"u-bob","name":"Bob Smith","email":null,"displayName":"BobS"},
                          "comments": {
                            "nodes": [
                              {
                                "id": "c-1",
                                "body": "On it! Adding offline URLProtocol tests now.",
                                "createdAt": "2025-12-25T19:00:00.000Z",
                                "updatedAt": "2025-12-25T19:00:00.000Z",
                                "user": {"id":"v1","name":"Jordan Lee","email":"jordan@notifdex.io","displayName":"jlee"}
                              },
                              {
                                "id": "c-2",
                                "body": "Looks solid, zero writes verified.",
                                "createdAt": "2025-12-25T20:00:00.000Z",
                                "updatedAt": "2025-12-25T20:00:00.000Z",
                                "user": {"id":"u-carol","name":"Carol Wu","email":null,"displayName":null}
                              }
                            ],
                            "pageInfo": {"hasNextPage": false, "endCursor": null}
                          }
                        }
                      }
                    }
                    """
                )
            }
        }

        let connector = LinearConnector(
            tokenStore: tokenStore,
            session: makeMockSession(),
            nowProvider: { self.fixedNow }
        )

        let hydrated = try await connector.hydrateConversation(
            accountID: "linear:v1",
            providerThreadID: "linear:issue-uuid-42"
        )
        assertAllRequestsWereReadOnlyGraphQL(expectedAPIKey: "lin_api_hydrate_key")

        XCTAssertEqual(hydrated.conversation.appID, "Linear")
        XCTAssertEqual(hydrated.conversation.conversationID, "linear:v1::linear:PROD-42")
        XCTAssertEqual(hydrated.conversation.providerThreadID, "linear:issue-uuid-42")
        XCTAssertEqual(hydrated.conversation.subject, "Ship Wave 2 Linear Sync")
        XCTAssertTrue(hydrated.conversation.isGroup)

        XCTAssertEqual(hydrated.messages.count, 3)
        XCTAssertEqual(
            hydrated.messages.map(\.providerMessageID),
            ["issue:issue-uuid-42", "comment:c-1", "comment:c-2"]
        )
        XCTAssertEqual(
            hydrated.messages.map(\.direction),
            [.inbound, .outbound, .inbound]
        )
        XCTAssertEqual(
            hydrated.messages.map(\.senderHandle),
            ["linear:alice@notifdex.io", "linear:jordan@notifdex.io", "linear:carol wu"]
        )
        for msg in hydrated.messages {
            XCTAssertEqual(msg.sourceTier, .officialAPI)
            XCTAssertEqual(msg.sendState, .synced)
        }

        // Creator (email), Assignee (displayName fallback), Viewer commenter (email), Carol commenter (name fallback)
        XCTAssertEqual(
            hydrated.participants.map(\.normalizedHandle),
            ["linear:alice@notifdex.io", "linear:bobs", "linear:carol wu", "linear:jordan@notifdex.io"]
        )
    }

    // MARK: - 5. 401 / 403 / 429 / GraphQL Non-PII Error Handling

    func testHTTPErrorsAndGraphQLErrorsStripPIIAndHonorRetryAfter() async throws {
        let secretKey = "lin_api_SUPER_SECRET_KEY_NEVER_LOG_999"
        let tokenStore = InMemoryTokenStore(initialTokens: ["linear:err": secretKey])
        let connector = LinearConnector(
            tokenStore: tokenStore,
            session: makeMockSession(),
            nowProvider: { self.fixedNow }
        )

        // 401 Unauthorized
        LinearMockURLProtocol.lock.withLock {
            LinearMockURLProtocol.handler = { request, _ in
                self.jsonResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 401,
                    body: #"{"errors":[{"message":"Authentication failed for secretuser@example.com"}]}"#
                )
            }
        }
        do {
            _ = try await connector.syncIncremental(accountID: "linear:err", cursor: nil)
            XCTFail("Expected unauthorized")
        } catch let error as ConnectorError {
            XCTAssertEqual(error.code, .unauthorized)
            XCTAssertEqual(error.httpStatus, 401)
            XCTAssertFalse(error.description.contains(secretKey))
            XCTAssertFalse(error.description.contains("secretuser@example.com"))
        }

        // 403 Forbidden
        LinearMockURLProtocol.lock.withLock {
            LinearMockURLProtocol.handler = { request, _ in
                self.jsonResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 403,
                    body: #"{"errors":[{"message":"Forbidden workspace private-acme"}]}"#
                )
            }
        }
        do {
            _ = try await connector.syncIncremental(accountID: "linear:err", cursor: nil)
            XCTFail("Expected forbidden")
        } catch let error as ConnectorError {
            XCTAssertEqual(error.code, .forbidden)
            XCTAssertEqual(error.httpStatus, 403)
            XCTAssertFalse(error.description.contains("private-acme"))
        }

        // 429 Rate Limited with Retry-After
        LinearMockURLProtocol.lock.withLock {
            LinearMockURLProtocol.handler = { request, _ in
                self.jsonResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 429,
                    headers: ["Retry-After": "75"],
                    body: #"{"errors":[{"message":"Rate limit exceeded for alice@example.com"}]}"#
                )
            }
        }
        do {
            _ = try await connector.syncIncremental(accountID: "linear:err", cursor: nil)
            XCTFail("Expected rateLimited")
        } catch let error as ConnectorError {
            XCTAssertEqual(error.code, .rateLimited)
            XCTAssertEqual(error.httpStatus, 429)
            XCTAssertEqual(error.retryAfterSeconds, 75)
            XCTAssertFalse(error.description.contains("alice@example.com"))
            XCTAssertFalse(error.description.contains(secretKey))
        }

        // HTTP 200 with GraphQL AUTHENTICATION_ERROR extension must map to .unauthorized with zero PII
        LinearMockURLProtocol.lock.withLock {
            LinearMockURLProtocol.handler = { request, _ in
                self.jsonResponse(
                    url: try XCTUnwrap(request.url),
                    statusCode: 200,
                    body: #"{"data":null,"errors":[{"message":"Invalid token for bob@secret.org","extensions":{"code":"AUTHENTICATION_ERROR"}}]}"#
                )
            }
        }
        do {
            _ = try await connector.validateAPIKey(secretKey)
            XCTFail("Expected unauthorized from GraphQL error extension")
        } catch let error as ConnectorError {
            XCTAssertEqual(error.code, .unauthorized)
            XCTAssertFalse(error.description.contains("bob@secret.org"))
            XCTAssertFalse(error.description.contains(secretKey))
        }

        assertAllRequestsWereReadOnlyGraphQL(expectedAPIKey: secretKey)
    }
}
