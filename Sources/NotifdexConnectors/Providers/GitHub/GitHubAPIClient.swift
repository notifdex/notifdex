import Foundation
import NotifdexArchive

/// Strictly read-only GitHub REST API v3 client (`GET` only).
/// Hard invariants:
/// - Zero mutating HTTP requests anywhere in this client.
/// - Zero PII or secret tokens in logs or thrown `ConnectorError` values.
/// - All network requests route through an injectable `URLSession` for deterministic offline tests.
public final class GitHubAPIClient: Sendable {
    public static let defaultAPIBaseURL = URL(string: "https://api.github.com")!
    public static let apiVersionHeaderValue = "2022-11-28"

    public let apiBaseURL: URL
    private let session: URLSession
    private let nowProvider: @Sendable () -> Date

    public init(
        session: URLSession = .shared,
        apiBaseURL: URL = GitHubAPIClient.defaultAPIBaseURL,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.session = session
        self.apiBaseURL = apiBaseURL
        self.nowProvider = nowProvider
    }

    // MARK: - Authenticated Viewer

    /// Fetches the authenticated viewer via `GET /user` to classify outbound vs. inbound messages.
    public func fetchAuthenticatedUser(token: String) async throws -> GitHubAuthenticatedUser {
        let trimmedToken = try validatedToken(token, context: "github_user")
        let endpoint = apiBaseURL.appendingPathComponent("user")
        let request = makeGETRequest(url: endpoint, token: trimmedToken, ifModifiedSince: nil)
        let (data, response) = try await performGET(request, context: "github_user")
        try validateHTTPStatus(response, context: "github_user")

        guard let raw = try? GitHubJSONDecoder.make().decode(GitHubUserDTO.self, from: data),
              !raw.login.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ConnectorError(code: .invalidResponse, httpStatus: response.statusCode, context: "github_user")
        }

        return GitHubAuthenticatedUser(
            id: raw.id,
            login: raw.login,
            name: raw.name,
            avatarURL: raw.avatarURL.flatMap(URL.init(string:))
        )
    }

    // MARK: - Notifications

    /// Fetches a single page from `GET /notifications`.
    /// Returns `GitHubNotificationsPage(notifications: [], notModified: true, ...)` on HTTP `304 Not Modified`.
    public func fetchNotificationsPage(
        token: String,
        since: Date? = nil,
        ifModifiedSince: String? = nil,
        page: Int = 1,
        perPage: Int = 50,
        pageURL: URL? = nil
    ) async throws -> GitHubNotificationsPage {
        let trimmedToken = try validatedToken(token, context: "github_notifications")

        let endpoint: URL
        if let pageURL {
            guard isSameOriginAsAPIBase(pageURL) else {
                throw ConnectorError(code: .invalidResponse, context: "github_notifications_next_origin")
            }
            endpoint = pageURL
        } else {
            var components = URLComponents(
                url: apiBaseURL.appendingPathComponent("notifications"),
                resolvingAgainstBaseURL: false
            )
            var queryItems: [URLQueryItem] = [
                URLQueryItem(name: "all", value: "true"),
                URLQueryItem(name: "per_page", value: "\(max(1, min(perPage, 50)))"),
                URLQueryItem(name: "page", value: "\(max(1, page))")
            ]
            if let since {
                queryItems.append(URLQueryItem(name: "since", value: GitHubJSONDecoder.formatISO8601(since)))
            }
            components?.queryItems = queryItems
            guard let builtURL = components?.url else {
                throw ConnectorError(code: .invalidResponse, context: "github_notifications_url")
            }
            endpoint = builtURL
        }

        let request = makeGETRequest(
            url: endpoint,
            token: trimmedToken,
            ifModifiedSince: pageURL == nil ? ifModifiedSince : nil
        )
        let (data, response) = try await performGET(request, context: "github_notifications")

        let lastModified = Self.headerValue(response, named: "Last-Modified")
        let pollInterval = Self.headerValue(response, named: "X-Poll-Interval").flatMap {
            Int($0.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        if response.statusCode == 304 {
            return GitHubNotificationsPage(
                notifications: [],
                notModified: true,
                lastModified: lastModified ?? ifModifiedSince,
                nextPageURL: nil,
                pollIntervalSeconds: pollInterval
            )
        }

        try validateHTTPStatus(response, context: "github_notifications")

        guard let items = try? GitHubJSONDecoder.make().decode([GitHubNotificationDTO].self, from: data) else {
            throw ConnectorError(code: .invalidResponse, httpStatus: response.statusCode, context: "github_notifications")
        }

        let nextURL = Self.parseNextLinkURL(from: Self.headerValue(response, named: "Link"))
            .flatMap { isSameOriginAsAPIBase($0) ? $0 : nil }

        return GitHubNotificationsPage(
            notifications: items,
            notModified: false,
            lastModified: lastModified,
            nextPageURL: nextURL,
            pollIntervalSeconds: pollInterval
        )
    }

    // MARK: - Issue & Pull Request Thread Hydration

    /// Fetches an issue or pull request opening payload via `GET /repos/{owner}/{repo}/issues/{number}`.
    public func fetchIssue(
        token: String,
        owner: String,
        repo: String,
        number: Int
    ) async throws -> GitHubIssueDTO {
        let trimmedToken = try validatedToken(token, context: "github_issue")
        let endpoint = try repoResourceURL(owner: owner, repo: repo, resource: "issues", number: number, suffix: nil)
        let request = makeGETRequest(url: endpoint, token: trimmedToken, ifModifiedSince: nil)
        let (data, response) = try await performGET(request, context: "github_issue")
        try validateHTTPStatus(response, context: "github_issue")

        guard let issue = try? GitHubJSONDecoder.make().decode(GitHubIssueDTO.self, from: data) else {
            throw ConnectorError(code: .invalidResponse, httpStatus: response.statusCode, context: "github_issue")
        }
        return issue
    }

    /// Fetches issue/PR conversation comments via `GET /repos/{owner}/{repo}/issues/{number}/comments`.
    public func fetchIssueComments(
        token: String,
        owner: String,
        repo: String,
        number: Int,
        perPage: Int = 100,
        maxPages: Int = 5
    ) async throws -> [GitHubIssueCommentDTO] {
        let trimmedToken = try validatedToken(token, context: "github_issue_comments")
        let baseURL = try repoResourceURL(owner: owner, repo: repo, resource: "issues", number: number, suffix: "comments")
        return try await fetchPaginatedCollection(
            token: trimmedToken,
            baseURL: baseURL,
            perPage: perPage,
            maxPages: maxPages,
            context: "github_issue_comments"
        )
    }

    /// Fetches pull request inline review comments via `GET /repos/{owner}/{repo}/pulls/{number}/comments`.
    public func fetchPullRequestReviewComments(
        token: String,
        owner: String,
        repo: String,
        number: Int,
        perPage: Int = 100,
        maxPages: Int = 5
    ) async throws -> [GitHubPullRequestReviewCommentDTO] {
        let trimmedToken = try validatedToken(token, context: "github_pr_review_comments")
        let baseURL = try repoResourceURL(owner: owner, repo: repo, resource: "pulls", number: number, suffix: "comments")
        return try await fetchPaginatedCollection(
            token: trimmedToken,
            baseURL: baseURL,
            perPage: perPage,
            maxPages: maxPages,
            context: "github_pr_review_comments"
        )
    }

    // MARK: - Private Read-Only Transport Helpers

    private func fetchPaginatedCollection<Element: Decodable>(
        token: String,
        baseURL: URL,
        perPage: Int,
        maxPages: Int,
        context: String
    ) async throws -> [Element] {
        let clampedPerPage = max(1, min(perPage, 100))
        let clampedMaxPages = max(1, maxPages)

        var collected: [Element] = []
        var nextURL: URL? = buildPagedURL(baseURL: baseURL, page: 1, perPage: clampedPerPage)

        for _ in 0..<clampedMaxPages {
            guard let currentURL = nextURL else { break }
            let request = makeGETRequest(url: currentURL, token: token, ifModifiedSince: nil)
            let (data, response) = try await performGET(request, context: context)
            try validateHTTPStatus(response, context: context)

            guard let pageItems = try? GitHubJSONDecoder.make().decode([Element].self, from: data) else {
                throw ConnectorError(code: .invalidResponse, httpStatus: response.statusCode, context: context)
            }
            collected.append(contentsOf: pageItems)

            if let candidateNext = Self.parseNextLinkURL(from: Self.headerValue(response, named: "Link")),
               isSameOriginAsAPIBase(candidateNext) {
                nextURL = candidateNext
            } else {
                nextURL = nil
            }
        }

        return collected
    }

    private func buildPagedURL(baseURL: URL, page: Int, perPage: Int) -> URL? {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "per_page", value: "\(perPage)"),
            URLQueryItem(name: "page", value: "\(page)")
        ]
        return components?.url
    }

    private func repoResourceURL(
        owner: String,
        repo: String,
        resource: String,
        number: Int,
        suffix: String?
    ) throws -> URL {
        let cleanOwner = owner.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRepo = repo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanOwner.isEmpty,
              !cleanRepo.isEmpty,
              cleanOwner != ".", cleanOwner != "..",
              cleanRepo != ".", cleanRepo != "..",
              !cleanOwner.contains("/"), !cleanRepo.contains("/"),
              number > 0 else {
            throw ConnectorError(code: .invalidResponse, context: "github_invalid_repo_ref")
        }

        var url = apiBaseURL
            .appendingPathComponent("repos")
            .appendingPathComponent(cleanOwner)
            .appendingPathComponent(cleanRepo)
            .appendingPathComponent(resource)
            .appendingPathComponent("\(number)")
        if let suffix {
            url = url.appendingPathComponent(suffix)
        }
        return url
    }

    private func validatedToken(_ token: String, context: String) throws -> String {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ConnectorError(code: .tokenMissing, context: context)
        }
        return trimmed
    }

    private func makeGETRequest(url: URL, token: String, ifModifiedSince: String?) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue(Self.apiVersionHeaderValue, forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Notifdex", forHTTPHeaderField: "User-Agent")
        if let ifModifiedSince, !ifModifiedSince.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            request.setValue(ifModifiedSince, forHTTPHeaderField: "If-Modified-Since")
        }
        return request
    }

    private func performGET(_ request: URLRequest, context: String) async throws -> (Data, HTTPURLResponse) {
        guard request.httpMethod == "GET" else {
            throw ConnectorError(code: .unsupportedCapability, context: "github_readonly_violation")
        }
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

    private func validateHTTPStatus(_ response: HTTPURLResponse, context: String) throws {
        let status = response.statusCode
        guard !(200...299).contains(status) else { return }

        let retryAfter = parseRetryAfter(response)
        switch status {
        case 401:
            throw ConnectorError(code: .unauthorized, httpStatus: status, context: context)
        case 403:
            let remaining = Self.headerValue(response, named: "X-RateLimit-Remaining")?
                .trimmingCharacters(in: .whitespacesAndNewlines)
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

    private func parseRetryAfter(_ response: HTTPURLResponse) -> TimeInterval? {
        if let retryHeader = Self.headerValue(response, named: "Retry-After")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !retryHeader.isEmpty {
            if let seconds = Double(retryHeader), seconds >= 0 {
                return seconds
            }
            if let httpDate = Self.parseHTTPDate(retryHeader) {
                return max(0, httpDate.timeIntervalSince(nowProvider()))
            }
        }
        if let resetHeader = Self.headerValue(response, named: "X-RateLimit-Reset")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           let resetEpoch = Double(resetHeader) {
            return max(0, resetEpoch - nowProvider().timeIntervalSince1970)
        }
        return nil
    }

    private func isSameOriginAsAPIBase(_ candidate: URL) -> Bool {
        guard let baseScheme = apiBaseURL.scheme?.lowercased(),
              let candidateScheme = candidate.scheme?.lowercased(),
              let baseHost = apiBaseURL.host?.lowercased(),
              let candidateHost = candidate.host?.lowercased() else {
            return false
        }
        return baseScheme == candidateScheme
            && baseHost == candidateHost
            && apiBaseURL.port == candidate.port
    }

    static func headerValue(_ response: HTTPURLResponse, named name: String) -> String? {
        for (key, value) in response.allHeaderFields {
            if let keyStr = key as? String, keyStr.caseInsensitiveCompare(name) == .orderedSame {
                return "\(value)"
            }
        }
        return nil
    }

    static func parseNextLinkURL(from linkHeader: String?) -> URL? {
        guard let linkHeader, !linkHeader.isEmpty else { return nil }
        for part in linkHeader.split(separator: ",") {
            let segments = part.split(separator: ";").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard segments.count >= 2 else { continue }
            let isNext = segments.dropFirst().contains { segment in
                segment.lowercased().replacingOccurrences(of: " ", with: "") == "rel=\"next\""
            }
            guard isNext else { continue }
            var urlToken = segments[0]
            if urlToken.hasPrefix("<") && urlToken.hasSuffix(">") {
                urlToken = String(urlToken.dropFirst().dropLast())
            }
            if let url = URL(string: urlToken) {
                return url
            }
        }
        return nil
    }

    private static func parseHTTPDate(_ value: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: value)
    }
}
