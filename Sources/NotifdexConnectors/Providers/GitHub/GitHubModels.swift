import Foundation
import NotifdexArchive

/// Kind of GitHub thread represented by a notification or conversation.
public enum GitHubThreadKind: String, Codable, Equatable, Hashable, Sendable {
    case issue
    case pullRequest
    case unknown
}

/// Canonical, deterministic reference to a GitHub issue or pull request thread.
public struct GitHubThreadReference: Equatable, Hashable, Sendable {
    public let owner: String
    public let repo: String
    public let number: Int
    public let kind: GitHubThreadKind

    public init(owner: String, repo: String, number: Int, kind: GitHubThreadKind = .unknown) {
        self.owner = owner.trimmingCharacters(in: .whitespacesAndNewlines)
        self.repo = repo.trimmingCharacters(in: .whitespacesAndNewlines)
        self.number = number
        self.kind = kind
    }

    /// Canonical thread identifier stored in `archive_conversations.provider_thread_id`:
    /// `github:<owner>/<repo>#<number>` (lowercased owner/repo).
    public var providerThreadID: String {
        "github:\(owner.lowercased())/\(repo.lowercased())#\(number)"
    }

    /// Deterministic `archive_conversations.conversation_id` scoped to `(accountID, providerThreadID)`.
    public func conversationID(forAccountID accountID: String) -> String {
        let trimmedAccount = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(trimmedAccount)::\(providerThreadID)"
    }

    /// Canonical GitHub web URL for this thread.
    public var htmlURL: URL? {
        let segment = kind == .pullRequest ? "pull" : "issues"
        return URL(string: "https://github.com/\(owner)/\(repo)/\(segment)/\(number)")
    }

    /// Parses a `GitHubThreadReference` from any of:
    /// - `github:owner/repo#42`
    /// - `owner/repo#42`
    /// - `https://api.github.com/repos/owner/repo/issues/42`
    /// - `https://api.github.com/repos/owner/repo/pulls/42`
    /// - `https://github.com/owner/repo/issues/42`
    /// - `https://github.com/owner/repo/pull/42`
    public static func parse(_ raw: String, hintKind: GitHubThreadKind = .unknown) -> GitHubThreadReference? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. URL forms (GitHub API or GitHub web URL)
        if let url = URL(string: trimmed),
           let scheme = url.scheme?.lowercased(),
           scheme == "https" || scheme == "http" {
            let parts = url.pathComponents.filter { $0 != "/" }
            // API form: /repos/{owner}/{repo}/issues/{number} or /repos/{owner}/{repo}/pulls/{number}
            if parts.count >= 5, parts[0].lowercased() == "repos" {
                let owner = parts[1]
                let repo = parts[2]
                let resource = parts[3].lowercased()
                if (resource == "issues" || resource == "pulls"),
                   let number = Int(parts[4]), number > 0,
                   isValidSlug(owner), isValidSlug(repo) {
                    let kind: GitHubThreadKind
                    if hintKind != .unknown {
                        kind = hintKind
                    } else {
                        kind = resource == "pulls" ? .pullRequest : .issue
                    }
                    return GitHubThreadReference(owner: owner, repo: repo, number: number, kind: kind)
                }
            }
            // Web form: /{owner}/{repo}/issues/{number} or /{owner}/{repo}/pull/{number}
            if parts.count >= 4 {
                let owner = parts[0]
                let repo = parts[1]
                let resource = parts[2].lowercased()
                if (resource == "issues" || resource == "pull" || resource == "pulls"),
                   let number = Int(parts[3]), number > 0,
                   isValidSlug(owner), isValidSlug(repo) {
                    let kind: GitHubThreadKind
                    if hintKind != .unknown {
                        kind = hintKind
                    } else {
                        kind = (resource == "pull" || resource == "pulls") ? .pullRequest : .issue
                    }
                    return GitHubThreadReference(owner: owner, repo: repo, number: number, kind: kind)
                }
            }
            return nil
        }

        // 2. Canonical / shorthand forms: `github:owner/repo#42` or `owner/repo#42`
        var body = trimmed
        if body.lowercased().hasPrefix("github:") {
            body = String(body.dropFirst("github:".count))
        }
        if let hashIndex = body.lastIndex(of: "#") {
            let repoPart = String(body[..<hashIndex])
            let numberPart = String(body[body.index(after: hashIndex)...])
            let repoComponents = repoPart.split(separator: "/", omittingEmptySubsequences: false)
            if repoComponents.count == 2,
               let number = Int(numberPart), number > 0 {
                let owner = String(repoComponents[0])
                let repo = String(repoComponents[1])
                if isValidSlug(owner), isValidSlug(repo) {
                    return GitHubThreadReference(owner: owner, repo: repo, number: number, kind: hintKind)
                }
            }
        }

        // 3. Path shorthand: `owner/repo/issues/42` or `owner/repo/pulls/42`
        let slashParts = body.split(separator: "/").map(String.init)
        if slashParts.count == 4,
           let number = Int(slashParts[3]), number > 0,
           isValidSlug(slashParts[0]), isValidSlug(slashParts[1]) {
            let resource = slashParts[2].lowercased()
            if resource == "issues" || resource == "pull" || resource == "pulls" {
                let kind: GitHubThreadKind = hintKind != .unknown
                    ? hintKind
                    : ((resource == "pull" || resource == "pulls") ? .pullRequest : .issue)
                return GitHubThreadReference(owner: slashParts[0], repo: slashParts[1], number: number, kind: kind)
            }
        }

        return nil
    }

    private static func isValidSlug(_ value: String) -> Bool {
        guard !value.isEmpty, value != ".", value != ".." else { return false }
        return !value.contains("/") && !value.contains("\\") && !value.contains("?") && !value.contains("#")
    }
}

/// Configuration for `GitHubConnector` bounded backfill and pagination.
public struct GitHubConnectorConfiguration: Equatable, Sendable {
    public static let `default` = GitHubConnectorConfiguration()

    public let initialBackfillDays: Int
    public let maxThreadsPerSync: Int
    public let notificationsPageSize: Int
    public let commentsPageSize: Int
    public let maxCommentPagesPerThread: Int
    public let apiBaseURL: URL
    public let cursorScope: String

    public init(
        initialBackfillDays: Int = 30,
        maxThreadsPerSync: Int = 200,
        notificationsPageSize: Int = 50,
        commentsPageSize: Int = 100,
        maxCommentPagesPerThread: Int = 5,
        apiBaseURL: URL = GitHubAPIClient.defaultAPIBaseURL,
        cursorScope: String = "notifications"
    ) {
        self.initialBackfillDays = max(1, initialBackfillDays)
        self.maxThreadsPerSync = max(1, maxThreadsPerSync)
        self.notificationsPageSize = max(1, min(notificationsPageSize, 50))
        self.commentsPageSize = max(1, min(commentsPageSize, 100))
        self.maxCommentPagesPerThread = max(1, maxCommentPagesPerThread)
        self.apiBaseURL = apiBaseURL
        self.cursorScope = cursorScope.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "notifications"
            : cursorScope
    }
}

/// Opaque non-PII cursor payload persisted inside `ConnectorCursor.cursorToken`.
/// Never contains tokens, logins, subjects, or message content.
public struct GitHubSyncCursorPayload: Codable, Equatable, Sendable {
    public let lastModified: String?
    public let lastSyncedAt: Date?
    public let pollIntervalSeconds: Int?

    public init(
        lastModified: String? = nil,
        lastSyncedAt: Date? = nil,
        pollIntervalSeconds: Int? = nil
    ) {
        self.lastModified = lastModified
        self.lastSyncedAt = lastSyncedAt
        self.pollIntervalSeconds = pollIntervalSeconds
    }

    public func encodeToCursorToken() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(self),
              let string = String(data: data, encoding: .utf8) else {
            return lastModified ?? ""
        }
        return string
    }

    public static func decode(from cursorToken: String) -> GitHubSyncCursorPayload? {
        let trimmed = cursorToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8) {
            let decoder = GitHubJSONDecoder.make()
            if let payload = try? decoder.decode(GitHubSyncCursorPayload.self, from: data) {
                return payload
            }
        }
        // Fallback for callers that stored a raw HTTP Last-Modified header value directly.
        return GitHubSyncCursorPayload(lastModified: trimmed, lastSyncedAt: nil, pollIntervalSeconds: nil)
    }
}

// MARK: - GitHub REST API v3 Read-Only DTOs

public struct GitHubUserDTO: Decodable, Equatable, Sendable {
    public let id: Int64
    public let login: String
    public let name: String?
    public let avatarURL: String?

    public init(id: Int64, login: String, name: String? = nil, avatarURL: String? = nil) {
        self.id = id
        self.login = login
        self.name = name
        self.avatarURL = avatarURL
    }

    enum CodingKeys: String, CodingKey {
        case id
        case login
        case name
        case avatarURL = "avatar_url"
    }
}

public struct GitHubRepositoryDTO: Decodable, Equatable, Sendable {
    public let id: Int64?
    public let fullName: String
    public let name: String?
    public let owner: GitHubUserDTO?
    public let htmlURL: String?

    public init(
        id: Int64? = nil,
        fullName: String,
        name: String? = nil,
        owner: GitHubUserDTO? = nil,
        htmlURL: String? = nil
    ) {
        self.id = id
        self.fullName = fullName
        self.name = name
        self.owner = owner
        self.htmlURL = htmlURL
    }

    enum CodingKeys: String, CodingKey {
        case id
        case fullName = "full_name"
        case name
        case owner
        case htmlURL = "html_url"
    }
}

public struct GitHubNotificationSubjectDTO: Decodable, Equatable, Sendable {
    public let title: String
    public let url: String?
    public let latestCommentURL: String?
    public let type: String

    public init(title: String, url: String? = nil, latestCommentURL: String? = nil, type: String) {
        self.title = title
        self.url = url
        self.latestCommentURL = latestCommentURL
        self.type = type
    }

    enum CodingKeys: String, CodingKey {
        case title
        case url
        case latestCommentURL = "latest_comment_url"
        case type
    }
}

public struct GitHubNotificationDTO: Decodable, Equatable, Sendable {
    public let id: String
    public let unread: Bool
    public let reason: String
    public let updatedAt: Date
    public let lastReadAt: Date?
    public let subject: GitHubNotificationSubjectDTO
    public let repository: GitHubRepositoryDTO

    public init(
        id: String,
        unread: Bool,
        reason: String,
        updatedAt: Date,
        lastReadAt: Date? = nil,
        subject: GitHubNotificationSubjectDTO,
        repository: GitHubRepositoryDTO
    ) {
        self.id = id
        self.unread = unread
        self.reason = reason
        self.updatedAt = updatedAt
        self.lastReadAt = lastReadAt
        self.subject = subject
        self.repository = repository
    }

    enum CodingKeys: String, CodingKey {
        case id
        case unread
        case reason
        case updatedAt = "updated_at"
        case lastReadAt = "last_read_at"
        case subject
        case repository
    }
}

public struct GitHubPullRequestMarkerDTO: Decodable, Equatable, Sendable {
    public let url: String?
    public let htmlURL: String?

    public init(url: String? = nil, htmlURL: String? = nil) {
        self.url = url
        self.htmlURL = htmlURL
    }

    enum CodingKeys: String, CodingKey {
        case url
        case htmlURL = "html_url"
    }
}

public struct GitHubIssueDTO: Decodable, Equatable, Sendable {
    public let id: Int64
    public let number: Int
    public let title: String
    public let body: String?
    public let state: String?
    public let user: GitHubUserDTO?
    public let createdAt: Date
    public let updatedAt: Date
    public let htmlURL: String?
    public let pullRequest: GitHubPullRequestMarkerDTO?

    public init(
        id: Int64,
        number: Int,
        title: String,
        body: String? = nil,
        state: String? = nil,
        user: GitHubUserDTO? = nil,
        createdAt: Date,
        updatedAt: Date,
        htmlURL: String? = nil,
        pullRequest: GitHubPullRequestMarkerDTO? = nil
    ) {
        self.id = id
        self.number = number
        self.title = title
        self.body = body
        self.state = state
        self.user = user
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.htmlURL = htmlURL
        self.pullRequest = pullRequest
    }

    enum CodingKeys: String, CodingKey {
        case id
        case number
        case title
        case body
        case state
        case user
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case htmlURL = "html_url"
        case pullRequest = "pull_request"
    }
}

public struct GitHubIssueCommentDTO: Decodable, Equatable, Sendable {
    public let id: Int64
    public let body: String?
    public let user: GitHubUserDTO?
    public let createdAt: Date
    public let updatedAt: Date
    public let htmlURL: String?

    public init(
        id: Int64,
        body: String? = nil,
        user: GitHubUserDTO? = nil,
        createdAt: Date,
        updatedAt: Date,
        htmlURL: String? = nil
    ) {
        self.id = id
        self.body = body
        self.user = user
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.htmlURL = htmlURL
    }

    enum CodingKeys: String, CodingKey {
        case id
        case body
        case user
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case htmlURL = "html_url"
    }
}

public struct GitHubPullRequestReviewCommentDTO: Decodable, Equatable, Sendable {
    public let id: Int64
    public let body: String?
    public let user: GitHubUserDTO?
    public let createdAt: Date
    public let updatedAt: Date
    public let path: String?
    public let htmlURL: String?
    public let inReplyToID: Int64?

    public init(
        id: Int64,
        body: String? = nil,
        user: GitHubUserDTO? = nil,
        createdAt: Date,
        updatedAt: Date,
        path: String? = nil,
        htmlURL: String? = nil,
        inReplyToID: Int64? = nil
    ) {
        self.id = id
        self.body = body
        self.user = user
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.path = path
        self.htmlURL = htmlURL
        self.inReplyToID = inReplyToID
    }

    enum CodingKeys: String, CodingKey {
        case id
        case body
        case user
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case path
        case htmlURL = "html_url"
        case inReplyToID = "in_reply_to_id"
    }
}

/// Single page response from `GET /notifications`.
public struct GitHubNotificationsPage: Equatable, Sendable {
    public let notifications: [GitHubNotificationDTO]
    public let notModified: Bool
    public let lastModified: String?
    public let nextPageURL: URL?
    public let pollIntervalSeconds: Int?

    public init(
        notifications: [GitHubNotificationDTO],
        notModified: Bool = false,
        lastModified: String? = nil,
        nextPageURL: URL? = nil,
        pollIntervalSeconds: Int? = nil
    ) {
        self.notifications = notifications
        self.notModified = notModified
        self.lastModified = lastModified
        self.nextPageURL = nextPageURL
        self.pollIntervalSeconds = pollIntervalSeconds
    }
}

/// ISO-8601 JSON decoder supporting both whole-second and fractional-second GitHub timestamps.
enum GitHubJSONDecoder {
    static func make() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { container in
            let single = try container.singleValueContainer()
            let raw = try single.decode(String.self)
            if let date = parseISO8601(raw) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: single,
                debugDescription: "Invalid ISO-8601 timestamp"
            )
        }
        return decoder
    }

    static func formatISO8601(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    static func parseISO8601(_ raw: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let parsed = fractional.date(from: raw) {
            return parsed
        }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: raw)
    }
}
