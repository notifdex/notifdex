import XCTest
import Foundation
@testable import NotifdexArchive
@testable import NotifdexConnectors

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T

    init(_ initial: T) {
        self.storage = initial
    }

    func withValue<R>(_ body: (inout T) -> R) -> R {
        lock.withLock { body(&storage) }
    }
}

private final class MockConnectorURLProtocol: URLProtocol {
    static let lock = NSLock()
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let currentHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))? = Self.lock.withLock { Self.handler }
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

final class ConnectorAuthTests: XCTestCase {
    override func tearDown() {
        MockConnectorURLProtocol.lock.withLock {
            MockConnectorURLProtocol.handler = nil
        }
        super.tearDown()
    }

    private func makeMockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockConnectorURLProtocol.self]
        return URLSession(configuration: config)
    }

    private static func readBody(from request: URLRequest) -> String {
        if let body = request.httpBody, let text = String(data: body, encoding: .utf8) {
            return text
        }
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
            return String(data: data, encoding: .utf8) ?? ""
        }
        return ""
    }

    // MARK: - 1. TokenStoreProtocol & Keychain Validation

    func testInMemoryTokenStoreCRUDAndValidation() throws {
        let store: TokenStoreProtocol = InMemoryTokenStore()
        XCTAssertNil(try store.loadToken(forAccountID: "acct-1"))
        XCTAssertEqual(try store.listAccountIDs(), [])

        try store.saveToken("ghp_initial_secret", forAccountID: "acct-1")
        try store.saveToken("ghp_second_secret", forAccountID: "acct-2")
        XCTAssertEqual(try store.loadToken(forAccountID: "acct-1"), "ghp_initial_secret")
        XCTAssertEqual(try store.listAccountIDs(), ["acct-1", "acct-2"])

        try store.saveToken("ghp_rotated_secret", forAccountID: "acct-1")
        XCTAssertEqual(try store.loadToken(forAccountID: "acct-1"), "ghp_rotated_secret")

        try store.deleteToken(forAccountID: "acct-1")
        XCTAssertNil(try store.loadToken(forAccountID: "acct-1"))
        XCTAssertEqual(try store.listAccountIDs(), ["acct-2"])

        XCTAssertThrowsError(try store.saveToken("x", forAccountID: "   ")) { error in
            XCTAssertEqual(error as? TokenStoreError, .invalidAccountIdentifier)
        }
    }

    func testKeychainTokenStoreRejectsEmptyAccountIdentifierAndFormatsNonPIIErrors() {
        let keychain = KeychainTokenStore(service: "com.notifdex.tests.archive.connectors")
        XCTAssertThrowsError(try keychain.saveToken("secret-never-logged", forAccountID: "")) { error in
            XCTAssertEqual(error as? TokenStoreError, .invalidAccountIdentifier)
            XCTAssertFalse(String(describing: error).contains("secret-never-logged"))
        }
        XCTAssertThrowsError(try keychain.loadToken(forAccountID: "  ")) { error in
            XCTAssertEqual(error as? TokenStoreError, .invalidAccountIdentifier)
        }
        XCTAssertThrowsError(try keychain.deleteToken(forAccountID: "")) { error in
            XCTAssertEqual(error as? TokenStoreError, .invalidAccountIdentifier)
        }
    }

    // MARK: - 2. PKCE S256 & OAuth Callback Parsing

    func testPKCEChallengeMatchesRFC7636VectorAndGeneratesURLSafeRandomChallenges() throws {
        // RFC 7636 Appendix B test vector
        let rfcVerifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        let expectedChallenge = "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        let vector = PKCEChallenge.from(verifier: rfcVerifier)
        XCTAssertEqual(vector.method, "S256")
        XCTAssertEqual(vector.challenge, expectedChallenge)

        let first = try PKCEChallenge.generate()
        let second = try PKCEChallenge.generate()
        XCTAssertNotEqual(first.verifier, second.verifier)
        XCTAssertGreaterThanOrEqual(first.verifier.count, 43)
        XCTAssertLessThanOrEqual(first.verifier.count, 128)
        for forbidden in ["+", "/", "="] {
            XCTAssertFalse(first.verifier.contains(forbidden))
            XCTAssertFalse(first.challenge.contains(forbidden))
        }
        XCTAssertEqual(PKCEChallenge.from(verifier: first.verifier).challenge, first.challenge)
    }

    func testOAuthAuthorizationURLBuilderAndCallbackParser() throws {
        let pkce = PKCEChallenge.from(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        let request = OAuthAuthorizationRequest(
            authorizationEndpoint: URL(string: "https://example.com/oauth/authorize")!,
            clientID: "notifdex-public-client",
            redirectURI: URL(string: "notifdex://oauth/callback")!,
            scopes: ["read:user", "notifications"],
            state: "opaque-state-123",
            pkce: pkce
        )

        let authURL = try request.buildAuthorizationURL()
        let components = try XCTUnwrap(URLComponents(url: authURL, resolvingAgainstBaseURL: false))
        let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).compactMap { item in
            item.value.map { (item.name, $0) }
        })
        XCTAssertEqual(query["response_type"], "code")
        XCTAssertEqual(query["client_id"], "notifdex-public-client")
        XCTAssertEqual(query["state"], "opaque-state-123")
        XCTAssertEqual(query["code_challenge"], pkce.challenge)
        XCTAssertEqual(query["code_challenge_method"], "S256")
        XCTAssertEqual(query["scope"], "read:user notifications")

        let validCallback = URL(string: "notifdex://oauth/callback?code=auth-code-99&state=opaque-state-123")!
        let parsed = try OAuthCallbackResult.parse(callbackURL: validCallback, expectedState: "opaque-state-123")
        XCTAssertEqual(parsed, OAuthCallbackResult(code: "auth-code-99", state: "opaque-state-123"))

        let badStateURL = URL(string: "notifdex://oauth/callback?code=auth-code-99&state=tampered")!
        XCTAssertThrowsError(try OAuthCallbackResult.parse(callbackURL: badStateURL, expectedState: "opaque-state-123")) { error in
            XCTAssertEqual(error as? PKCEOAuthError, .stateMismatch)
        }

        let deniedURL = URL(string: "notifdex://oauth/callback?error=access_denied&state=opaque-state-123")!
        XCTAssertThrowsError(try OAuthCallbackResult.parse(callbackURL: deniedURL, expectedState: "opaque-state-123")) { error in
            XCTAssertEqual(error as? PKCEOAuthError, .authorizationDenied(errorCode: "access_denied"))
        }
    }

    // MARK: - 3. GitHub Device Auth Flow (Mocked URLProtocol)

    func testGitHubDeviceFlowRequestAndPollWithPendingSlowDownAndSuccess() async throws {
        let recordedSleeps = LockedBox<[TimeInterval]>([])
        let pollAttempts = LockedBox<Int>(0)

        MockConnectorURLProtocol.lock.withLock {
            MockConnectorURLProtocol.handler = { request in
                let url = try XCTUnwrap(request.url)
                let body = Self.readBody(from: request)
                XCTAssertFalse(body.contains("client_secret"), "Device flow must use public client_id only")

                if url.path == "/login/device/code" {
                    XCTAssertEqual(request.httpMethod, "POST")
                    XCTAssertTrue(body.contains("client_id=Ov23liPublicClient"))
                    let json = """
                    {
                        "device_code": "dev-code-xyz",
                        "user_code": "ABCD-1234",
                        "verification_uri": "https://github.com/login/device",
                        "expires_in": 900,
                        "interval": 5
                    }
                    """
                    let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                    return (resp, Data(json.utf8))
                }

                if url.path == "/login/oauth/access_token" {
                    XCTAssertTrue(body.contains("device_code=dev-code-xyz"))
                    let attempt = pollAttempts.withValue { count -> Int in
                        count += 1
                        return count
                    }
                    let json: String
                    if attempt == 1 {
                        json = #"{"error":"authorization_pending"}"#
                    } else if attempt == 2 {
                        json = #"{"error":"slow_down","interval":10}"#
                    } else {
                        json = #"{"access_token":"gho_mock_token_123","token_type":"bearer","scope":"notifications,read:user"}"#
                    }
                    let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                    return (resp, Data(json.utf8))
                }

                throw URLError(.unsupportedURL)
            }
        }

        let client = GitHubDeviceAuthClient(
            session: makeMockSession(),
            sleepHandler: { interval in
                recordedSleeps.withValue { $0.append(interval) }
            }
        )

        let codeResponse = try await client.requestDeviceCode(clientID: "Ov23liPublicClient")
        XCTAssertEqual(codeResponse.userCode, "ABCD-1234")
        XCTAssertEqual(codeResponse.interval, 5)

        let token = try await client.pollUntilAuthorized(clientID: "Ov23liPublicClient", deviceCode: codeResponse)
        XCTAssertEqual(token.accessToken, "gho_mock_token_123")
        XCTAssertEqual(token.tokenType, "bearer")
        XCTAssertEqual(token.scope, "notifications,read:user")

        let sleeps = recordedSleeps.withValue { $0 }
        XCTAssertEqual(sleeps, [5, 5, 10], "Expected initial interval 5s then backoff to 10s after slow_down")
    }

    func testGitHubDeviceFlowHandlesExpiredAndDeniedResponses() async throws {
        let client = GitHubDeviceAuthClient(
            session: makeMockSession(),
            sleepHandler: { _ in }
        )
        let device = GitHubDeviceCodeResponse(
            deviceCode: "dev-code-exp",
            userCode: "WXYZ-9999",
            verificationURI: URL(string: "https://github.com/login/device")!,
            expiresIn: 600,
            interval: 1
        )

        MockConnectorURLProtocol.lock.withLock {
            MockConnectorURLProtocol.handler = { request in
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, Data(#"{"error":"expired_token"}"#.utf8))
            }
        }

        do {
            _ = try await client.pollUntilAuthorized(clientID: "Ov23liPublicClient", deviceCode: device)
            XCTFail("Expected deviceAuthExpired error")
        } catch let error as ConnectorError {
            XCTAssertEqual(error.code, .deviceAuthExpired)
        }

        MockConnectorURLProtocol.lock.withLock {
            MockConnectorURLProtocol.handler = { request in
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, Data(#"{"error":"access_denied"}"#.utf8))
            }
        }

        do {
            _ = try await client.pollUntilAuthorized(clientID: "Ov23liPublicClient", deviceCode: device)
            XCTFail("Expected deviceAuthDenied error")
        } catch let error as ConnectorError {
            XCTAssertEqual(error.code, .deviceAuthDenied)
        }
    }

    // MARK: - 4. GitHub Fine-Grained PAT Validation (Mocked URLProtocol)

    func testGitHubPATValidationSuccessAndStructuredHTTPErrors() async throws {
        let client = GitHubDeviceAuthClient(session: makeMockSession())
        let fakeSecretPAT = "github_pat_SENSITIVE_NEVER_LOG_ME_987654"

        // 200 OK
        MockConnectorURLProtocol.lock.withLock {
            MockConnectorURLProtocol.handler = { request in
                XCTAssertEqual(request.url?.absoluteString, "https://api.github.com/user")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(fakeSecretPAT)")
                let json = #"{"id":42,"login":"OctoCat","name":"The Octocat","avatar_url":"https://avatars.githubusercontent.com/u/42"}"#
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, Data(json.utf8))
            }
        }

        let user = try await client.validatePersonalAccessToken(fakeSecretPAT)
        XCTAssertEqual(user.id, 42)
        XCTAssertEqual(user.login, "OctoCat")
        XCTAssertEqual(user.normalizedHandle, "github:octocat")

        // 401 Unauthorized — verify zero token leakage in error description
        MockConnectorURLProtocol.lock.withLock {
            MockConnectorURLProtocol.handler = { request in
                let resp = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
                return (resp, Data(#"{"message":"Bad credentials"}"#.utf8))
            }
        }
        do {
            _ = try await client.validatePersonalAccessToken(fakeSecretPAT)
            XCTFail("Expected 401 unauthorized")
        } catch let error as ConnectorError {
            XCTAssertEqual(error.code, .unauthorized)
            XCTAssertEqual(error.httpStatus, 401)
            XCTAssertFalse(error.description.contains(fakeSecretPAT))
        }

        // 403 Forbidden (permission denied)
        MockConnectorURLProtocol.lock.withLock {
            MockConnectorURLProtocol.handler = { request in
                let resp = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: ["X-RateLimit-Remaining": "4999"])!
                return (resp, Data(#"{"message":"Resource not accessible by personal access token"}"#.utf8))
            }
        }
        do {
            _ = try await client.validatePersonalAccessToken(fakeSecretPAT)
            XCTFail("Expected 403 forbidden")
        } catch let error as ConnectorError {
            XCTAssertEqual(error.code, .forbidden)
            XCTAssertEqual(error.httpStatus, 403)
        }

        // 403 Rate Limited (X-RateLimit-Remaining: 0)
        MockConnectorURLProtocol.lock.withLock {
            MockConnectorURLProtocol.handler = { request in
                let resp = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: ["X-RateLimit-Remaining": "0"])!
                return (resp, Data(#"{"message":"API rate limit exceeded"}"#.utf8))
            }
        }
        do {
            _ = try await client.validatePersonalAccessToken(fakeSecretPAT)
            XCTFail("Expected 403 rateLimited")
        } catch let error as ConnectorError {
            XCTAssertEqual(error.code, .rateLimited)
            XCTAssertEqual(error.httpStatus, 403)
        }

        // 429 Too Many Requests with Retry-After
        MockConnectorURLProtocol.lock.withLock {
            MockConnectorURLProtocol.handler = { request in
                let resp = HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "42"])!
                return (resp, Data(#"{"message":"Too many requests"}"#.utf8))
            }
        }
        do {
            _ = try await client.validatePersonalAccessToken(fakeSecretPAT)
            XCTFail("Expected 429 rateLimited")
        } catch let error as ConnectorError {
            XCTAssertEqual(error.code, .rateLimited)
            XCTAssertEqual(error.httpStatus, 429)
            XCTAssertEqual(error.retryAfterSeconds, 42)
        }

        // Empty token
        do {
            _ = try await client.validatePersonalAccessToken("   ")
            XCTFail("Expected tokenMissing")
        } catch let error as ConnectorError {
            XCTAssertEqual(error.code, .tokenMissing)
        }
    }
}
