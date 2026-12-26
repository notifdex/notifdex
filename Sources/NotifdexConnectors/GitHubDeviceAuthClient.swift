import Foundation
import NotifdexArchive

/// Response from `POST https://github.com/login/device/code`.
public struct GitHubDeviceCodeResponse: Codable, Equatable, Sendable {
    public let deviceCode: String
    public let userCode: String
    public let verificationURI: URL
    public let expiresIn: Int
    public let interval: Int

    public init(
        deviceCode: String,
        userCode: String,
        verificationURI: URL,
        expiresIn: Int,
        interval: Int
    ) {
        self.deviceCode = deviceCode
        self.userCode = userCode
        self.verificationURI = verificationURI
        self.expiresIn = expiresIn
        self.interval = interval
    }

    enum CodingKeys: String, CodingKey {
        case deviceCode = "device_code"
        case userCode = "user_code"
        case verificationURI = "verification_uri"
        case expiresIn = "expires_in"
        case interval
    }
}

/// Authorized token payload returned by `POST https://github.com/login/oauth/access_token`.
/// Security invariant: store `accessToken` ONLY in `KeychainTokenStore`; never log or persist in SQLite.
public struct GitHubAccessTokenResponse: Codable, Equatable, Sendable {
    public let accessToken: String
    public let tokenType: String
    public let scope: String

    public init(accessToken: String, tokenType: String, scope: String) {
        self.accessToken = accessToken
        self.tokenType = tokenType
        self.scope = scope
    }

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case tokenType = "token_type"
        case scope
    }
}

/// Single poll outcome for GitHub OAuth 2.0 Device Flow.
public enum GitHubDeviceTokenPollResult: Equatable, Sendable {
    case authorized(GitHubAccessTokenResponse)
    case authorizationPending
    case slowDown(suggestedIntervalSeconds: Int?)
    case expiredToken
    case accessDenied
}

/// Authenticated GitHub user identity returned by `GET https://api.github.com/user`.
public struct GitHubAuthenticatedUser: Equatable, Sendable {
    public let id: Int64
    public let login: String
    public let name: String?
    public let avatarURL: URL?

    public var normalizedHandle: String {
        ArchiveHandleNormalizer.normalize(provider: "github", handle: login)
    }

    public init(id: Int64, login: String, name: String? = nil, avatarURL: URL? = nil) {
        self.id = id
        self.login = login
        self.name = name
        self.avatarURL = avatarURL
    }
}

/// Official GitHub OAuth 2.0 Device Flow (public `client_id` only, no client secret)
/// and Fine-Grained Personal Access Token validation client.
/// All network calls route through an injectable `URLSession` for deterministic offline testing.
public final class GitHubDeviceAuthClient: Sendable {
    public static let defaultOAuthBaseURL = URL(string: "https://github.com")!
    public static let defaultAPIBaseURL = URL(string: "https://api.github.com")!
    public static let defaultScopes = ["notifications", "read:user"]
    public static let deviceGrantType = "urn:ietf:params:oauth:grant-type:device_code"

    private let session: URLSession
    private let oauthBaseURL: URL
    private let apiBaseURL: URL
    private let sleepHandler: @Sendable (TimeInterval) async throws -> Void

    public init(
        session: URLSession = .shared,
        oauthBaseURL: URL = GitHubDeviceAuthClient.defaultOAuthBaseURL,
        apiBaseURL: URL = GitHubDeviceAuthClient.defaultAPIBaseURL,
        sleepHandler: (@Sendable (TimeInterval) async throws -> Void)? = nil
    ) {
        self.session = session
        self.oauthBaseURL = oauthBaseURL
        self.apiBaseURL = apiBaseURL
        self.sleepHandler = sleepHandler ?? { seconds in
            let clamped = max(0, seconds)
            let nanos = UInt64(clamped * 1_000_000_000)
            try await Task.sleep(nanoseconds: nanos)
        }
    }

    /// Initiates GitHub OAuth 2.0 Device Authorization using a public `client_id` only.
    public func requestDeviceCode(
        clientID: String,
        scopes: [String] = GitHubDeviceAuthClient.defaultScopes
    ) async throws -> GitHubDeviceCodeResponse {
        let trimmedClientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedClientID.isEmpty else {
            throw ConnectorError(code: .unauthorized, context: "github_device_code_empty_client_id")
        }

        let endpoint = oauthBaseURL.appendingPathComponent("login/device/code")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("Notifdex", forHTTPHeaderField: "User-Agent")

        var formFields: [(String, String)] = [("client_id", trimmedClientID)]
        let scopeString = scopes.filter { !$0.isEmpty }.joined(separator: " ")
        if !scopeString.isEmpty {
            formFields.append(("scope", scopeString))
        }
        request.httpBody = Self.encodeFormURLEncoded(formFields)

        let (data, response) = try await performRequest(request, context: "github_device_code")
        try Self.validateHTTPStatus(response, context: "github_device_code")

        guard let decoded = try? JSONDecoder().decode(GitHubDeviceCodeResponse.self, from: data),
              !decoded.deviceCode.isEmpty,
              !decoded.userCode.isEmpty else {
            throw ConnectorError(code: .invalidResponse, httpStatus: response.statusCode, context: "github_device_code")
        }
        return decoded
    }

    /// Executes a single device token poll against `POST https://github.com/login/oauth/access_token`.
    public func pollAccessTokenOnce(
        clientID: String,
        deviceCode: String
    ) async throws -> GitHubDeviceTokenPollResult {
        let trimmedClientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDeviceCode = deviceCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedClientID.isEmpty, !trimmedDeviceCode.isEmpty else {
            throw ConnectorError(code: .unauthorized, context: "github_device_poll_empty_input")
        }

        let endpoint = oauthBaseURL.appendingPathComponent("login/oauth/access_token")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("Notifdex", forHTTPHeaderField: "User-Agent")
        request.httpBody = Self.encodeFormURLEncoded([
            ("client_id", trimmedClientID),
            ("device_code", trimmedDeviceCode),
            ("grant_type", Self.deviceGrantType)
        ])

        let (data, response) = try await performRequest(request, context: "github_device_poll")
        try Self.validateHTTPStatus(response, context: "github_device_poll")

        struct RawPollEnvelope: Decodable {
            let access_token: String?
            let token_type: String?
            let scope: String?
            let error: String?
            let interval: Int?
        }

        guard let envelope = try? JSONDecoder().decode(RawPollEnvelope.self, from: data) else {
            throw ConnectorError(code: .invalidResponse, httpStatus: response.statusCode, context: "github_device_poll")
        }

        if let token = envelope.access_token, !token.isEmpty {
            return .authorized(
                GitHubAccessTokenResponse(
                    accessToken: token,
                    tokenType: envelope.token_type ?? "bearer",
                    scope: envelope.scope ?? ""
                )
            )
        }

        switch envelope.error {
        case "authorization_pending":
            return .authorizationPending
        case "slow_down":
            return .slowDown(suggestedIntervalSeconds: envelope.interval)
        case "expired_token":
            return .expiredToken
        case "access_denied":
            return .accessDenied
        case "incorrect_client_credentials", "incorrect_device_code":
            throw ConnectorError(code: .unauthorized, httpStatus: response.statusCode, context: "github_device_poll")
        case "unsupported_grant_type":
            throw ConnectorError(code: .invalidResponse, httpStatus: response.statusCode, context: "github_device_poll")
        default:
            throw ConnectorError(code: .invalidResponse, httpStatus: response.statusCode, context: "github_device_poll")
        }
    }

    /// Polls GitHub's device flow endpoint until the user authorizes, denies, expires, or the task is cancelled.
    /// Automatically backs off on `slow_down` per RFC 8628 (+5s or server-suggested interval).
    public func pollUntilAuthorized(
        clientID: String,
        deviceCode: GitHubDeviceCodeResponse,
        maxAttempts: Int = 120
    ) async throws -> GitHubAccessTokenResponse {
        let clampedAttempts = max(1, maxAttempts)
        var currentInterval = TimeInterval(max(1, deviceCode.interval))
        let deadline = Date().addingTimeInterval(TimeInterval(max(1, deviceCode.expiresIn)))

        for _ in 0..<clampedAttempts {
            if Task.isCancelled {
                throw ConnectorError(code: .cancelled, context: "github_device_poll")
            }
            if Date() >= deadline {
                throw ConnectorError(code: .deviceAuthExpired, context: "github_device_poll")
            }

            do {
                try await sleepHandler(currentInterval)
            } catch {
                throw ConnectorError(code: .cancelled, context: "github_device_poll")
            }

            if Task.isCancelled {
                throw ConnectorError(code: .cancelled, context: "github_device_poll")
            }

            let pollResult = try await pollAccessTokenOnce(clientID: clientID, deviceCode: deviceCode.deviceCode)
            switch pollResult {
            case let .authorized(token):
                return token
            case .authorizationPending:
                continue
            case let .slowDown(suggested):
                if let suggested, suggested > Int(currentInterval) {
                    currentInterval = TimeInterval(suggested)
                } else {
                    currentInterval += 5.0
                }
            case .expiredToken:
                throw ConnectorError(code: .deviceAuthExpired, context: "github_device_poll")
            case .accessDenied:
                throw ConnectorError(code: .deviceAuthDenied, context: "github_device_poll")
            }
        }

        throw ConnectorError(code: .deviceAuthExpired, context: "github_device_poll_max_attempts")
    }

    /// Validates a GitHub Fine-Grained PAT or OAuth token via `GET https://api.github.com/user`.
    /// Returns the authenticated user's `login` and metadata, or a strictly non-PII `ConnectorError` on 401/403/429.
    public func validatePersonalAccessToken(_ token: String) async throws -> GitHubAuthenticatedUser {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ConnectorError(code: .tokenMissing, context: "github_validate_pat")
        }

        let endpoint = apiBaseURL.appendingPathComponent("user")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.setValue("Bearer \(trimmed)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Notifdex", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await performRequest(request, context: "github_validate_pat")
        try Self.validateHTTPStatus(response, context: "github_validate_pat")

        struct RawGitHubUser: Decodable {
            let id: Int64
            let login: String
            let name: String?
            let avatar_url: String?
        }

        guard let raw = try? JSONDecoder().decode(RawGitHubUser.self, from: data),
              !raw.login.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ConnectorError(code: .invalidResponse, httpStatus: response.statusCode, context: "github_validate_pat")
        }

        return GitHubAuthenticatedUser(
            id: raw.id,
            login: raw.login,
            name: raw.name,
            avatarURL: raw.avatar_url.flatMap(URL.init(string:))
        )
    }

    // MARK: - Private Transport & Error Mapping

    private func performRequest(_ request: URLRequest, context: String) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, rawResponse) = try await session.data(for: request)
            guard let httpResponse = rawResponse as? HTTPURLResponse else {
                throw ConnectorError(code: .invalidResponse, context: context)
            }
            return (data, httpResponse)
        } catch let error as ConnectorError {
            throw error
        } catch let urlError as URLError {
            switch urlError.code {
            case .cancelled:
                throw ConnectorError(code: .cancelled, context: context)
            case .timedOut:
                throw ConnectorError(code: .timeout, context: context)
            default:
                throw ConnectorError(code: .networkUnavailable, context: context)
            }
        } catch {
            if Task.isCancelled {
                throw ConnectorError(code: .cancelled, context: context)
            }
            throw ConnectorError(code: .networkUnavailable, context: context)
        }
    }

    private static func validateHTTPStatus(_ response: HTTPURLResponse, context: String) throws {
        let status = response.statusCode
        guard !(200...299).contains(status) else { return }

        let retryAfter = parseRetryAfter(response)
        switch status {
        case 401:
            throw ConnectorError(code: .unauthorized, httpStatus: status, context: context)
        case 403:
            let remaining = headerValue(response, named: "X-RateLimit-Remaining")
            if remaining == "0" || retryAfter != nil {
                throw ConnectorError(
                    code: .rateLimited,
                    httpStatus: status,
                    retryAfterSeconds: retryAfter,
                    context: context
                )
            }
            throw ConnectorError(code: .forbidden, httpStatus: status, context: context)
        case 429:
            throw ConnectorError(
                code: .rateLimited,
                httpStatus: status,
                retryAfterSeconds: retryAfter,
                context: context
            )
        case 500...599:
            throw ConnectorError(code: .serverError, httpStatus: status, context: context)
        default:
            throw ConnectorError(code: .invalidResponse, httpStatus: status, context: context)
        }
    }

    private static func headerValue(_ response: HTTPURLResponse, named name: String) -> String? {
        for (key, value) in response.allHeaderFields {
            if let keyStr = key as? String, keyStr.caseInsensitiveCompare(name) == .orderedSame {
                return "\(value)"
            }
        }
        return nil
    }

    private static func parseRetryAfter(_ response: HTTPURLResponse) -> TimeInterval? {
        if let retryHeader = headerValue(response, named: "Retry-After"),
           let seconds = Double(retryHeader.trimmingCharacters(in: .whitespacesAndNewlines)),
           seconds >= 0 {
            return seconds
        }
        if let resetHeader = headerValue(response, named: "X-RateLimit-Reset"),
           let resetEpoch = Double(resetHeader.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return max(0, resetEpoch - Date().timeIntervalSince1970)
        }
        return nil
    }

    private static func encodeFormURLEncoded(_ pairs: [(String, String)]) -> Data? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=%")
        let encoded = pairs.map { key, value -> String in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        return encoded.data(using: .utf8)
    }
}
