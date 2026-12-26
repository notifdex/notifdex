import XCTest
import Foundation
@testable import NotifdexArchive
@testable import NotifdexConnectors

private final class ReplyMockURLProtocol: URLProtocol {
    static let lock = NSLock()
    static var handler: ((URLRequest, Data?) throws -> (HTTPURLResponse, Data))?
    static var recordedRequests: [(request: URLRequest, body: Data?)] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let bodyData = Self.extractBody(from: request)
        let currentHandler: ((URLRequest, Data?) throws -> (HTTPURLResponse, Data))? = Self.lock.withLock {
            Self.recordedRequests.append((request: request, body: bodyData))
            return Self.handler
        }

        guard let currentHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        do {
            let (response, data) = try currentHandler(request, bodyData)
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

    static func snapshotRequests() -> [(request: URLRequest, body: Data?)] {
        lock.withLock { recordedRequests }
    }

    private static func extractBody(from request: URLRequest) -> Data? {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let read = stream.read(buffer, maxLength: bufferSize)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

private final class AtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int = 0

    func increment() -> Int {
        lock.withLock {
            value += 1
            return value
        }
    }

    var current: Int {
        lock.withLock { value }
    }
}

final class ReplyConnectorTests: XCTestCase {
    private let fixedNow = Date(timeIntervalSince1970: 1_766_800_000)

    override func setUp() {
        super.setUp()
        ReplyMockURLProtocol.reset()
    }

    override func tearDown() {
        ReplyMockURLProtocol.reset()
        super.tearDown()
    }

    private func makeMockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ReplyMockURLProtocol.self]
        return URLSession(configuration: config)
    }

    private func jsonResponse(
        url: URL,
        statusCode: Int = 201,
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

    private func makeSeededGitHubStore() throws -> (store: ArchiveStore, conversation: ArchiveConversation) {
        let store = try ArchiveStore.inMemory()
        try store.upsertAccount(ConnectorAccount(
            accountID: "acct-gh-1",
            providerID: "github",
            accountHandle: "github:octocat",
            enabledCapabilities: [.historyRead, .threadHydration, .nativeReply, .handoffReply]
        ))

        let conversation = ArchiveConversation(
            conversationID: "acct-gh-1::github:notifdex/notifdex#434",
            accountID: "acct-gh-1",
            appID: "GitHub",
            providerThreadID: "github:notifdex/notifdex#434",
            subject: "Unified reply plane",
            lastMessageAt: fixedNow.addingTimeInterval(-300),
            isGroup: false
        )

        try store.applySyncBatch(
            accountID: "acct-gh-1",
            conversations: [conversation],
            messages: [],
            participants: [
                ArchiveParticipant(
                    conversationID: conversation.conversationID,
                    normalizedHandle: "github:octocat",
                    displayName: "Octocat"
                )
            ],
            syncedAt: fixedNow.addingTimeInterval(-300)
        )
        return (store, conversation)
    }

    // MARK: - 1. GitHub Reply Happy Path (Optimistic Outbox -> POST -> Synced)

    func testGitHubReplyWithOutboxHappyPathPostsCommentAndConfirmsSynced() async throws {
        let (store, conversation) = try makeSeededGitHubStore()
        defer { store.close() }

        let tokenStore = InMemoryTokenStore(initialTokens: ["acct-gh-1": "gho_secret_reply_token_123"])
        let connector = GitHubReplyConnector(
            tokenStore: tokenStore,
            session: makeMockSession(),
            nowProvider: { [fixedNow] in fixedNow }
        )

        XCTAssertEqual(connector.providerID, "github")
        XCTAssertEqual(connector.displayName, "GitHub")
        XCTAssertEqual(connector.sourceTier, .officialAPI)
        XCTAssertEqual(connector.capabilities, [.nativeReply, .handoffReply])
        XCTAssertTrue(connector.supportsHandoffReply)

        let idempotencyKey = "idem-happy-001"
        let serverCreatedAtStr = "2025-12-27T01:47:00Z"

        ReplyMockURLProtocol.lock.withLock {
            ReplyMockURLProtocol.handler = { request, bodyData in
                let url = try XCTUnwrap(request.url)
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(url.path, "/repos/notifdex/notifdex/issues/434/comments")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer gho_secret_reply_token_123")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/vnd.github+json")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-GitHub-Api-Version"), "2022-11-28")

                let payloadData = try XCTUnwrap(bodyData)
                let decoded = try XCTUnwrap(try JSONSerialization.jsonObject(with: payloadData) as? [String: String])
                XCTAssertEqual(decoded["body"], "Looks good to ship!")

                // Confirm the optimistic `.sending` row exists in SQLite BEFORE the server responds.
                let pendingOutbox = try store.outboxEntry(clientIdempotencyKey: idempotencyKey)
                XCTAssertNotNil(pendingOutbox)
                let thread = try XCTUnwrap(try store.thread(forConversationID: conversation.conversationID))
                XCTAssertEqual(thread.messages.count, 1)
                XCTAssertEqual(thread.messages[0].sendState, .sending)

                let responseJSON = """
                {
                  "id": 987654321,
                  "created_at": "\(serverCreatedAtStr)",
                  "html_url": "https://github.com/notifdex/notifdex/issues/434#issuecomment-987654321"
                }
                """
                return self.jsonResponse(url: url, statusCode: 201, body: responseJSON)
            }
        }

        let draft = NativeReplyDraft(
            accountID: "acct-gh-1",
            conversationID: conversation.conversationID,
            providerThreadID: conversation.providerThreadID,
            bodyPlain: "Looks good to ship!",
            clientIdempotencyKey: idempotencyKey
        )

        let confirmed = try await connector.sendReplyWithOutbox(
            draft: draft,
            store: store,
            senderHandle: "github:octocat",
            now: fixedNow
        )

        XCTAssertEqual(confirmed.sendState, .synced)
        XCTAssertEqual(confirmed.providerMessageID, "comment:987654321")
        XCTAssertEqual(confirmed.direction, .outbound)
        XCTAssertEqual(confirmed.sourceTier, .officialAPI)
        XCTAssertEqual(confirmed.bodyPlain, "Looks good to ship!")
        XCTAssertEqual(confirmed.sentAt, GitHubJSONDecoder.parseISO8601(serverCreatedAtStr))

        // Outbox is cleared after confirmation and exactly one message row remains.
        XCTAssertNil(try store.outboxEntry(clientIdempotencyKey: idempotencyKey))
        XCTAssertTrue(try store.listPendingOutboxEntries(providerID: "github").isEmpty)
        let finalThread = try XCTUnwrap(try store.thread(forConversationID: conversation.conversationID))
        XCTAssertEqual(finalThread.messages.count, 1)
        XCTAssertEqual(finalThread.messages[0].providerMessageID, "comment:987654321")

        let cached = await connector.cachedReceipt(forIdempotencyKey: idempotencyKey)
        XCTAssertEqual(cached?.providerMessageID, "comment:987654321")
        XCTAssertEqual(
            cached?.webURL?.absoluteString,
            "https://github.com/notifdex/notifdex/issues/434#issuecomment-987654321"
        )
    }

    // MARK: - 2. Failure (500 & 429) + Retry Without Duplicates

    func testGitHubReplyServerErrorAndRateLimitRetryWithoutDuplicateMessages() async throws {
        let (store, conversation) = try makeSeededGitHubStore()
        defer { store.close() }

        let tokenStore = InMemoryTokenStore(initialTokens: ["acct-gh-1": "gho_retry_token"])
        let connector = GitHubReplyConnector(
            tokenStore: tokenStore,
            session: makeMockSession(),
            nowProvider: { [fixedNow] in fixedNow }
        )

        let attemptCounter = AtomicCounter()
        ReplyMockURLProtocol.lock.withLock {
            ReplyMockURLProtocol.handler = { request, _ in
                let url = try XCTUnwrap(request.url)
                let attempt = attemptCounter.increment()
                if attempt == 1 {
                    return self.jsonResponse(url: url, statusCode: 500, body: #"{"message":"Internal Server Error"}"#)
                } else if attempt == 2 {
                    return self.jsonResponse(
                        url: url,
                        statusCode: 429,
                        headers: ["Retry-After": "12"],
                        body: #"{"message":"Rate limit exceeded"}"#
                    )
                } else {
                    let body = """
                    {
                      "id": 555001,
                      "created_at": "2025-12-27T01:50:00Z",
                      "html_url": "https://github.com/notifdex/notifdex/issues/434#issuecomment-555001"
                    }
                    """
                    return self.jsonResponse(url: url, statusCode: 201, body: body)
                }
            }
        }

        let key = "idem-retry-500-429"
        let draft = NativeReplyDraft(
            accountID: "acct-gh-1",
            conversationID: conversation.conversationID,
            providerThreadID: conversation.providerThreadID,
            bodyPlain: "Retrying after transient failure.",
            clientIdempotencyKey: key
        )

        // Attempt 1: HTTP 500 -> marks `.failed` with retryCount == 1 & `.serverError`.
        do {
            _ = try await connector.sendReplyWithOutbox(
                draft: draft,
                store: store,
                senderHandle: "github:octocat",
                now: fixedNow
            )
            XCTFail("Expected serverError on HTTP 500")
        } catch let error as ConnectorError {
            XCTAssertEqual(error.code, .serverError)
            XCTAssertEqual(error.httpStatus, 500)
            XCTAssertFalse(error.description.contains("gho_retry_token"))
            XCTAssertFalse(error.description.contains("Retrying after transient failure"))
        }

        let failedOutbox1 = try XCTUnwrap(try store.outboxEntry(clientIdempotencyKey: key))
        XCTAssertEqual(failedOutbox1.retryCount, 1)
        XCTAssertEqual(failedOutbox1.lastErrorCode, .serverError)
        let threadAfterFail1 = try XCTUnwrap(try store.thread(forConversationID: conversation.conversationID))
        XCTAssertEqual(threadAfterFail1.messages.count, 1)
        XCTAssertEqual(threadAfterFail1.messages[0].sendState, .failed)

        // Attempt 2: Retry hits HTTP 429 -> marks `.failed` with retryCount == 2 & `.rateLimited`.
        do {
            _ = try await connector.retryReplyWithOutbox(
                clientIdempotencyKey: key,
                accountID: "acct-gh-1",
                providerThreadID: conversation.providerThreadID,
                store: store,
                now: fixedNow.addingTimeInterval(5)
            )
            XCTFail("Expected rateLimited on HTTP 429")
        } catch let error as ConnectorError {
            XCTAssertEqual(error.code, .rateLimited)
            XCTAssertEqual(error.httpStatus, 429)
            XCTAssertEqual(error.retryAfterSeconds, 12)
        }

        let failedOutbox2 = try XCTUnwrap(try store.outboxEntry(clientIdempotencyKey: key))
        XCTAssertEqual(failedOutbox2.retryCount, 2)
        XCTAssertEqual(failedOutbox2.lastErrorCode, .rateLimited)

        // Attempt 3: Retry succeeds -> leaves EXACTLY ONE synced message row and clears outbox.
        let confirmed = try await connector.retryReplyWithOutbox(
            clientIdempotencyKey: key,
            accountID: "acct-gh-1",
            providerThreadID: conversation.providerThreadID,
            store: store,
            now: fixedNow.addingTimeInterval(20)
        )

        XCTAssertEqual(confirmed.sendState, .synced)
        XCTAssertEqual(confirmed.providerMessageID, "comment:555001")
        XCTAssertNil(try store.outboxEntry(clientIdempotencyKey: key))

        let finalThread = try XCTUnwrap(try store.thread(forConversationID: conversation.conversationID))
        XCTAssertEqual(finalThread.messages.count, 1, "Retries must never duplicate rows in archive_messages")
        XCTAssertEqual(finalThread.messages[0].messageID, confirmed.messageID)
        XCTAssertEqual(finalThread.messages[0].providerMessageID, "comment:555001")
        XCTAssertEqual(finalThread.messages[0].sendState, .synced)
    }

    // MARK: - 3. Duplicate Idempotency Key Returns Cached Receipt Without Second POST

    func testDuplicateIdempotencyKeyAfterConfirmationNeverFiresSecondPOST() async throws {
        let tokenStore = InMemoryTokenStore(initialTokens: ["acct-gh-1": "gho_idempotent_token"])
        let connector = GitHubReplyConnector(
            tokenStore: tokenStore,
            session: makeMockSession(),
            nowProvider: { [fixedNow] in fixedNow }
        )

        let postCounter = AtomicCounter()
        ReplyMockURLProtocol.lock.withLock {
            ReplyMockURLProtocol.handler = { request, _ in
                let url = try XCTUnwrap(request.url)
                _ = postCounter.increment()
                let body = """
                {
                  "id": 777888,
                  "created_at": "2025-12-27T02:00:00Z",
                  "html_url": "https://github.com/notifdex/notifdex/issues/434#issuecomment-777888"
                }
                """
                return self.jsonResponse(url: url, statusCode: 201, body: body)
            }
        }

        let draft = NativeReplyDraft(
            accountID: "acct-gh-1",
            conversationID: "acct-gh-1::github:notifdex/notifdex#434",
            providerThreadID: "github:notifdex/notifdex#434",
            bodyPlain: "Ship it!",
            clientIdempotencyKey: "idem-dedup-777"
        )

        let firstReceipt = try await connector.sendReply(draft)
        let secondReceipt = try await connector.sendReply(draft: draft)

        XCTAssertEqual(firstReceipt, secondReceipt)
        XCTAssertEqual(firstReceipt.providerMessageID, "comment:777888")
        XCTAssertEqual(postCounter.current, 1, "Duplicate idempotency key must not issue a second HTTP POST")
        XCTAssertEqual(ReplyMockURLProtocol.snapshotRequests().count, 1)
    }

    func testConcurrentInFlightSameIdempotencyKeyCoalescesToSinglePOST() async throws {
        let tokenStore = InMemoryTokenStore(initialTokens: ["acct-gh-1": "gho_inflight_token"])
        let connector = GitHubReplyConnector(
            tokenStore: tokenStore,
            session: makeMockSession(),
            nowProvider: { [fixedNow] in fixedNow }
        )

        let postCounter = AtomicCounter()
        ReplyMockURLProtocol.lock.withLock {
            ReplyMockURLProtocol.handler = { request, _ in
                let url = try XCTUnwrap(request.url)
                _ = postCounter.increment()
                Thread.sleep(forTimeInterval: 0.05)
                let body = """
                {
                  "id": 909090,
                  "created_at": "2025-12-27T02:05:00Z",
                  "html_url": "https://github.com/notifdex/notifdex/issues/434#issuecomment-909090"
                }
                """
                return self.jsonResponse(url: url, statusCode: 201, body: body)
            }
        }

        let draft = NativeReplyDraft(
            accountID: "acct-gh-1",
            conversationID: "acct-gh-1::github:notifdex/notifdex#434",
            providerThreadID: "github:notifdex/notifdex#434",
            bodyPlain: "Concurrent send check",
            clientIdempotencyKey: "idem-concurrent-909"
        )

        async let first = connector.sendReply(draft)
        async let second = connector.sendReply(draft)
        let (receipt1, receipt2) = try await (first, second)

        XCTAssertEqual(receipt1, receipt2)
        XCTAssertEqual(receipt1.providerMessageID, "comment:909090")
        XCTAssertEqual(postCounter.current, 1, "Concurrent calls with same idempotency key must coalesce into one POST")
    }

    func testSendReplyWithOutboxAcrossRestartSkipsDuplicatePOSTForAlreadyConfirmedKey() async throws {
        let (store, conversation) = try makeSeededGitHubStore()
        defer { store.close() }

        let tokenStore = InMemoryTokenStore(initialTokens: ["acct-gh-1": "gho_restart_token"])
        let postCounter = AtomicCounter()
        ReplyMockURLProtocol.lock.withLock {
            ReplyMockURLProtocol.handler = { request, _ in
                let url = try XCTUnwrap(request.url)
                _ = postCounter.increment()
                let body = """
                {
                  "id": 314159,
                  "created_at": "2025-12-27T02:10:00Z",
                  "html_url": "https://github.com/notifdex/notifdex/issues/434#issuecomment-314159"
                }
                """
                return self.jsonResponse(url: url, statusCode: 201, body: body)
            }
        }

        let draft = NativeReplyDraft(
            accountID: "acct-gh-1",
            conversationID: conversation.conversationID,
            providerThreadID: conversation.providerThreadID,
            bodyPlain: "Persisted across restart",
            clientIdempotencyKey: "idem-restart-314"
        )

        let connector1 = GitHubReplyConnector(
            tokenStore: tokenStore,
            session: makeMockSession(),
            nowProvider: { [fixedNow] in fixedNow }
        )
        let confirmed1 = try await connector1.sendReplyWithOutbox(
            draft: draft,
            store: store,
            senderHandle: "github:octocat",
            now: fixedNow
        )

        // Fresh connector instance (empty in-memory cache) should see `.synced` row in SQLite and skip POST.
        let connector2 = GitHubReplyConnector(
            tokenStore: tokenStore,
            session: makeMockSession(),
            nowProvider: { [fixedNow] in fixedNow }
        )
        let confirmed2 = try await connector2.sendReplyWithOutbox(
            draft: draft,
            store: store,
            senderHandle: "github:octocat",
            now: fixedNow.addingTimeInterval(60)
        )

        XCTAssertEqual(confirmed1, confirmed2)
        XCTAssertEqual(postCounter.current, 1)
    }

    // MARK: - 4. Validation, Missing Token, 401, 403 Scope Required, 403 Rate Limited & Web Handoff Fallback

    func testValidationMissingToken401403AndGitHubWebHandoffFallback() async throws {
        let tokenStore = InMemoryTokenStore()
        let connector = GitHubReplyConnector(
            tokenStore: tokenStore,
            session: makeMockSession(),
            nowProvider: { [fixedNow] in fixedNow }
        )

        // 4a. Empty / whitespace-only body rejected before any network call.
        do {
            _ = try await connector.sendReply(NativeReplyDraft(
                accountID: "acct-gh-1",
                conversationID: "conv-1",
                providerThreadID: "github:notifdex/notifdex#434",
                bodyPlain: "   \n\t  ",
                clientIdempotencyKey: "idem-empty-body"
            ))
            XCTFail("Expected invalidResponse for whitespace-only body")
        } catch let error as ConnectorError {
            XCTAssertEqual(error.code, .invalidResponse)
            XCTAssertEqual(error.context, "github_reply_empty_body")
        }
        XCTAssertTrue(ReplyMockURLProtocol.snapshotRequests().isEmpty)

        // 4b. Missing token rejected before any network call.
        do {
            _ = try await connector.sendReply(NativeReplyDraft(
                accountID: "acct-gh-missing",
                conversationID: "conv-1",
                providerThreadID: "github:notifdex/notifdex#434",
                bodyPlain: "Hello",
                clientIdempotencyKey: "idem-missing-token"
            ))
            XCTFail("Expected tokenMissing")
        } catch let error as ConnectorError {
            XCTAssertEqual(error.code, .tokenMissing)
            XCTAssertEqual(error.context, "github_reply_token_missing")
            XCTAssertFalse(error.description.contains("acct-gh-missing"))
        }
        XCTAssertTrue(ReplyMockURLProtocol.snapshotRequests().isEmpty)

        try tokenStore.saveToken("gho_secret_401_403_token", forAccountID: "acct-gh-1")

        // 4c. HTTP 401 Unauthorized -> strictly non-PII `.unauthorized`.
        ReplyMockURLProtocol.lock.withLock {
            ReplyMockURLProtocol.handler = { request, _ in
                let url = try XCTUnwrap(request.url)
                return self.jsonResponse(
                    url: url,
                    statusCode: 401,
                    body: #"{"message":"Bad credentials for octocat"}"#
                )
            }
        }
        do {
            _ = try await connector.sendReply(NativeReplyDraft(
                accountID: "acct-gh-1",
                conversationID: "conv-1",
                providerThreadID: "github:notifdex/notifdex#434",
                bodyPlain: "Private draft text",
                clientIdempotencyKey: "idem-401"
            ))
            XCTFail("Expected unauthorized on HTTP 401")
        } catch let error as ConnectorError {
            XCTAssertEqual(error.code, .unauthorized)
            XCTAssertEqual(error.httpStatus, 401)
            XCTAssertEqual(error.context, "github_reply_unauthorized")
            XCTAssertFalse(error.description.contains("gho_secret_401_403_token"))
            XCTAssertFalse(error.description.contains("octocat"))
            XCTAssertFalse(error.description.contains("Private draft text"))
        }

        // 4d. HTTP 403 (with normal non-zero rate-limit headers) -> `.forbidden` with `github_reply_scope_required`.
        ReplyMockURLProtocol.lock.withLock {
            ReplyMockURLProtocol.handler = { request, _ in
                let url = try XCTUnwrap(request.url)
                return self.jsonResponse(
                    url: url,
                    statusCode: 403,
                    headers: [
                        "X-RateLimit-Remaining": "4990",
                        "X-RateLimit-Reset": "\(Int(self.fixedNow.timeIntervalSince1970 + 1800))"
                    ],
                    body: #"{"message":"Resource not accessible by integration"}"#
                )
            }
        }
        do {
            _ = try await connector.sendReply(NativeReplyDraft(
                accountID: "acct-gh-1",
                conversationID: "conv-1",
                providerThreadID: "github:notifdex/notifdex#434",
                bodyPlain: "Secret comment body",
                clientIdempotencyKey: "idem-403-scope"
            ))
            XCTFail("Expected forbidden on HTTP 403 scope error")
        } catch let error as ConnectorError {
            XCTAssertEqual(error.code, .forbidden)
            XCTAssertEqual(error.httpStatus, 403)
            XCTAssertEqual(error.context, "github_reply_scope_required")
            XCTAssertFalse(error.description.contains("Secret comment body"))
        }

        // 4e. HTTP 403 with X-RateLimit-Remaining: 0 -> `.rateLimited` with retryAfterSeconds.
        ReplyMockURLProtocol.lock.withLock {
            ReplyMockURLProtocol.handler = { request, _ in
                let url = try XCTUnwrap(request.url)
                return self.jsonResponse(
                    url: url,
                    statusCode: 403,
                    headers: [
                        "X-RateLimit-Remaining": "0",
                        "X-RateLimit-Reset": "\(Int(self.fixedNow.timeIntervalSince1970 + 90))"
                    ],
                    body: #"{"message":"API rate limit exceeded"}"#
                )
            }
        }
        do {
            _ = try await connector.sendReply(NativeReplyDraft(
                accountID: "acct-gh-1",
                conversationID: "conv-1",
                providerThreadID: "github:notifdex/notifdex#434",
                bodyPlain: "Rate limited body",
                clientIdempotencyKey: "idem-403-ratelimit"
            ))
            XCTFail("Expected rateLimited on 403 with X-RateLimit-Remaining: 0")
        } catch let error as ConnectorError {
            XCTAssertEqual(error.code, .rateLimited)
            XCTAssertEqual(error.httpStatus, 403)
            XCTAssertEqual(error.retryAfterSeconds, 90)
        }

        // 4f. Graceful GitHub web handoff fallback (never embeds draftText, requires clipboard handoff).
        let conversation = ArchiveConversation(
            conversationID: "acct-gh-1::github:notifdex/notifdex#434",
            accountID: "acct-gh-1",
            appID: "GitHub",
            providerThreadID: "github:notifdex/notifdex#434",
            subject: "Unified reply plane",
            lastMessageAt: fixedNow
        )
        let secretDraft = "SUPER_SECRET_DRAFT_BODY_DO_NOT_LEAK"
        let handoff = try XCTUnwrap(connector.draftHandoffTarget(conversation: conversation, draftText: secretDraft))
        XCTAssertEqual(handoff.providerID, "github")
        XCTAssertEqual(handoff.destinationURL.absoluteString, "https://github.com/notifdex/notifdex/issues/434")
        XCTAssertEqual(handoff.fallbackURL?.absoluteString, "https://github.com/notifications")
        XCTAssertFalse(handoff.supportsPrefilledDraft)
        XCTAssertTrue(handoff.requiresClipboardHandoff)
        XCTAssertFalse(handoff.destinationURL.absoluteString.contains(secretDraft))
        XCTAssertFalse(handoff.fallbackURL?.absoluteString.contains(secretDraft) ?? false)

        // Verify ReplyRouter falls back cleanly to GitHub web handoff when account lacks `.nativeReply`.
        let readOnlyAccount = ConnectorAccount(
            accountID: "acct-gh-1",
            providerID: "github",
            accountHandle: "github:octocat",
            enabledCapabilities: [.historyRead]
        )
        let router = ReplyRouter(nativeConnectors: [connector], handoffProviders: [connector])
        let routePlan = router.resolve(
            appID: "GitHub",
            conversation: conversation,
            connectedAccounts: [readOnlyAccount]
        )
        XCTAssertFalse(routePlan.canReplyNatively)
        XCTAssertEqual(routePlan.mode, .handoffDeepLink(target: handoff))
    }

    // MARK: - 5. ClosedAppsHandoffProvider Across All 9 Closed Channels + Journaling

    func testClosedAppsHandoffProviderAllNineChannelsFallbacksZeroDraftLeakAndJournaling() throws {
        let secretDraft = "CONFIDENTIAL_DRAFT_99123_NEVER_IN_URL"
        let allProviders = ClosedAppsHandoffProvider.allProviders()

        // Ensure GitHub is NOT registered as a closed consumer app.
        XCTAssertNil(ClosedAppsHandoffProvider(channel: .github))
        XCTAssertNil(ClosedAppsHandoffProvider.provider(forAppID: "GitHub"))
        XCTAssertNil(allProviders["github"])

        struct ChannelCase {
            let appID: String
            let expectedProviderID: String
            let threadID: String
            let expectedPrimary: String
            let expectedFallback: String?
            let expectedClipboard: Bool
        }

        let cases: [ChannelCase] = [
            ChannelCase(
                appID: "Messages",
                expectedProviderID: "messages",
                threadID: "sms:+15551234567",
                expectedPrimary: "sms:+15551234567",
                expectedFallback: nil,
                expectedClipboard: true
            ),
            ChannelCase(
                appID: "Phone",
                expectedProviderID: "phone",
                threadID: "tel:+15551234567",
                expectedPrimary: "tel:+15551234567",
                expectedFallback: nil,
                expectedClipboard: false
            ),
            ChannelCase(
                appID: "FaceTime",
                expectedProviderID: "facetime_video",
                threadID: "facetime:+15551234567",
                expectedPrimary: "facetime:+15551234567",
                expectedFallback: nil,
                expectedClipboard: false
            ),
            ChannelCase(
                appID: "FaceTime Audio",
                expectedProviderID: "facetime_audio",
                threadID: "facetime-audio:+15551234567",
                expectedPrimary: "facetime-audio:+15551234567",
                expectedFallback: nil,
                expectedClipboard: false
            ),
            ChannelCase(
                appID: "WhatsApp",
                expectedProviderID: "whatsapp",
                threadID: "whatsapp:+1 (555) 123-4567",
                expectedPrimary: "whatsapp://send?phone=15551234567",
                expectedFallback: "https://wa.me/15551234567",
                expectedClipboard: true
            ),
            ChannelCase(
                appID: "Mail",
                expectedProviderID: "mail",
                threadID: "mailto:alice@example.com",
                expectedPrimary: "mailto:alice@example.com",
                expectedFallback: nil,
                expectedClipboard: true
            ),
            ChannelCase(
                appID: "LinkedIn",
                expectedProviderID: "linkedin",
                threadID: "linkedin:alice-dev",
                expectedPrimary: "https://www.linkedin.com/in/alice-dev",
                expectedFallback: "https://www.linkedin.com/messaging/",
                expectedClipboard: true
            ),
            ChannelCase(
                appID: "Instagram",
                expectedProviderID: "instagram",
                threadID: "instagram:@alice_photos",
                expectedPrimary: "instagram://user?username=alice_photos",
                expectedFallback: "https://www.instagram.com/alice_photos/",
                expectedClipboard: true
            ),
            ChannelCase(
                appID: "X",
                expectedProviderID: "x",
                threadID: "x:@alice_x",
                expectedPrimary: "twitter://user?screen_name=alice_x",
                expectedFallback: "https://x.com/alice_x",
                expectedClipboard: true
            ),
            ChannelCase(
                appID: "WeChat",
                expectedProviderID: "wechat",
                threadID: "wechat:alice_wx",
                expectedPrimary: "weixin://",
                expectedFallback: "https://www.wechat.com/",
                expectedClipboard: true
            )
        ]

        let router = ReplyRouter(handoffProviders: allProviders)

        for item in cases {
            let provider = try XCTUnwrap(
                ClosedAppsHandoffProvider.provider(forAppID: item.appID),
                "Missing ClosedAppsHandoffProvider for \(item.appID)"
            )
            XCTAssertEqual(provider.providerID, item.expectedProviderID)
            XCTAssertEqual(provider.sourceTier, .notificationObserved)
            XCTAssertEqual(provider.capabilities, [.handoffReply])
            XCTAssertTrue(provider.supportsHandoffReply)
            XCTAssertNotNil(allProviders[item.expectedProviderID], "allProviders() missing \(item.expectedProviderID)")

            let conversation = ArchiveConversation(
                conversationID: "local::\(item.expectedProviderID)::1",
                accountID: "local::handoff::\(item.expectedProviderID)",
                appID: item.appID,
                providerThreadID: item.threadID,
                subject: "Conversation on \(item.appID)",
                lastMessageAt: fixedNow
            )

            let target = try XCTUnwrap(
                provider.draftHandoffTarget(conversation: conversation, draftText: secretDraft),
                "Expected handoff target for \(item.appID)"
            )
            XCTAssertEqual(target.providerID, item.expectedProviderID)
            XCTAssertEqual(target.destinationURL.absoluteString, item.expectedPrimary)
            XCTAssertEqual(target.fallbackURL?.absoluteString, item.expectedFallback)
            XCTAssertEqual(target.requiresClipboardHandoff, item.expectedClipboard)
            XCTAssertFalse(target.supportsPrefilledDraft)
            XCTAssertFalse(
                target.destinationURL.absoluteString.contains(secretDraft),
                "Draft text leaked into primary URL for \(item.appID)"
            )
            XCTAssertFalse(
                target.fallbackURL?.absoluteString.contains(secretDraft) ?? false,
                "Draft text leaked into fallback URL for \(item.appID)"
            )

            // Verify ReplyRouter resolves this closed app using the registered providers.
            let plan = router.resolve(appID: item.appID, conversation: conversation)
            XCTAssertFalse(plan.canReplyNatively)
            XCTAssertEqual(plan.handoffTarget, target)
        }

        // Verify WhatsApp generic fallback when no phone number is known.
        let waProvider = try XCTUnwrap(ClosedAppsHandoffProvider.provider(forAppID: "\u{200E}WhatsApp\u{200E}"))
        let genericWAConv = ArchiveConversation(
            conversationID: "local::wa::generic",
            accountID: "local::handoff::whatsapp",
            appID: "WhatsApp",
            providerThreadID: "handoff::local::wa::generic",
            subject: "Family Chat",
            lastMessageAt: fixedNow
        )
        let genericWATarget = try XCTUnwrap(waProvider.draftHandoffTarget(conversation: genericWAConv, draftText: secretDraft))
        XCTAssertEqual(genericWATarget.destinationURL.absoluteString, "whatsapp://")
        XCTAssertEqual(genericWATarget.fallbackURL?.absoluteString, "https://web.whatsapp.com/")
        XCTAssertFalse(genericWATarget.destinationURL.absoluteString.contains(secretDraft))

        // Verify `.outboundHandoffUnconfirmed` journaling in `ArchiveStore`.
        let store = try ArchiveStore.inMemory()
        defer { store.close() }

        let journaled = try waProvider.recordHandoff(
            store: store,
            conversationID: "handoff-conv-wa-1",
            appID: "WhatsApp",
            providerThreadID: "whatsapp:+15551234567",
            subject: "Alice",
            senderHandle: "self",
            bodyPlain: "On my way in 10 mins!",
            sentAt: fixedNow
        )

        XCTAssertEqual(journaled.direction, .outboundHandoffUnconfirmed)
        XCTAssertEqual(journaled.sourceTier, .notificationObserved)
        XCTAssertEqual(journaled.sendState, .synced)
        XCTAssertEqual(journaled.bodyPlain, "On my way in 10 mins!")

        let persistedThread = try XCTUnwrap(try store.thread(forConversationID: "handoff-conv-wa-1"))
        XCTAssertEqual(persistedThread.conversation.appID, "WhatsApp")
        XCTAssertEqual(persistedThread.messages.count, 1)
        XCTAssertEqual(persistedThread.messages[0].direction, .outboundHandoffUnconfirmed)
        XCTAssertEqual(persistedThread.messages[0].bodyPlain, "On my way in 10 mins!")

        // Verify static helper works for another closed app (WeChat).
        let weChatJournaled = try ClosedAppsHandoffProvider.recordHandoff(
            store: store,
            conversationID: "handoff-conv-wechat-1",
            appID: "WeChat",
            providerThreadID: "wechat:alice_wx",
            subject: "Alice WeChat",
            senderHandle: "self",
            bodyPlain: "See you tomorrow!",
            sentAt: fixedNow.addingTimeInterval(60)
        )
        XCTAssertEqual(weChatJournaled.direction, .outboundHandoffUnconfirmed)
        XCTAssertEqual(weChatJournaled.sourceTier, .notificationObserved)
    }
}
