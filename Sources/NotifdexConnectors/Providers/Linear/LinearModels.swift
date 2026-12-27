import Foundation
import NotifdexArchive

/// Authenticated Linear viewer returned by the read-only `viewer` GraphQL query.
public struct LinearAuthenticatedUser: Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let email: String?
    public let displayName: String?
    public let normalizedHandle: String

    public init(
        id: String,
        name: String,
        email: String? = nil,
        displayName: String? = nil,
        normalizedHandle: String? = nil
    ) {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedEmail = email?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDisplayName = displayName?.trimmingCharacters(in: .whitespacesAndNewlines)

        self.id = trimmedID
        self.name = trimmedName
        self.email = (trimmedEmail?.isEmpty == false) ? trimmedEmail : nil
        self.displayName = (trimmedDisplayName?.isEmpty == false) ? trimmedDisplayName : nil

        if let explicitHandle = normalizedHandle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicitHandle.isEmpty {
            self.normalizedHandle = ArchiveHandleNormalizer.normalize(
                provider: LinearConnector.providerIdentifier,
                handle: explicitHandle
            )
        } else {
            let preferredRaw = self.email ?? self.displayName ?? (trimmedName.isEmpty ? trimmedID : trimmedName)
            self.normalizedHandle = ArchiveHandleNormalizer.normalize(
                provider: LinearConnector.providerIdentifier,
                handle: preferredRaw
            )
        }
    }
}

/// Configuration for `LinearConnector` bounded backfill and read-only pagination.
public struct LinearConnectorConfiguration: Equatable, Sendable {
    public static let `default` = LinearConnectorConfiguration()

    public let initialBackfillDays: Int
    public let maxIssuesPerSync: Int
    public let pageSize: Int
    public let commentsPerIssue: Int
    public let apiURL: URL
    public let cursorScope: String

    public init(
        initialBackfillDays: Int = 30,
        maxIssuesPerSync: Int = 200,
        pageSize: Int = 50,
        commentsPerIssue: Int = 50,
        apiURL: URL = LinearAPIClient.defaultAPIURL,
        cursorScope: String = "default"
    ) {
        self.initialBackfillDays = max(1, initialBackfillDays)
        self.maxIssuesPerSync = max(1, maxIssuesPerSync)
        self.pageSize = max(1, min(pageSize, 100))
        self.commentsPerIssue = max(1, min(commentsPerIssue, 100))
        self.apiURL = apiURL
        let trimmedScope = cursorScope.trimmingCharacters(in: .whitespacesAndNewlines)
        self.cursorScope = trimmedScope.isEmpty ? "default" : trimmedScope
    }
}

/// Opaque, strictly non-PII cursor payload persisted inside `ConnectorCursor.cursorToken`.
/// Never stores API keys, emails, names, titles, or issue text.
public struct LinearSyncCursorPayload: Codable, Equatable, Sendable {
    public let updatedAtISO8601: String?
    public let lastSyncedAt: Date?

    public init(
        updatedAtISO8601: String? = nil,
        lastSyncedAt: Date? = nil
    ) {
        let trimmed = updatedAtISO8601?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.updatedAtISO8601 = (trimmed?.isEmpty == false) ? trimmed : nil
        self.lastSyncedAt = lastSyncedAt
    }

    public func encodeToCursorToken() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(self),
              let token = String(data: data, encoding: .utf8) else {
            return updatedAtISO8601 ?? ""
        }
        return token
    }

    public static func decode(from cursorToken: String) -> LinearSyncCursorPayload? {
        let trimmed = cursorToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8) {
            let decoder = LinearJSONDecoder.make()
            if let payload = try? decoder.decode(LinearSyncCursorPayload.self, from: data) {
                return payload
            }
        }
        // Fallback when a raw ISO-8601 timestamp was persisted directly.
        if LinearJSONDecoder.parseISO8601(trimmed) != nil {
            return LinearSyncCursorPayload(updatedAtISO8601: trimmed, lastSyncedAt: nil)
        }
        return nil
    }
}

// MARK: - Linear Read-Only GraphQL DTOs

public struct LinearGraphQLErrorExtensionsDTO: Decodable, Equatable, Sendable {
    public let code: String?
    public let statusCode: Int?

    public init(code: String? = nil, statusCode: Int? = nil) {
        self.code = code
        self.statusCode = statusCode
    }
}

public struct LinearGraphQLErrorDTO: Decodable, Equatable, Sendable {
    public let message: String?
    public let extensions: LinearGraphQLErrorExtensionsDTO?

    public init(message: String? = nil, extensions: LinearGraphQLErrorExtensionsDTO? = nil) {
        self.message = message
        self.extensions = extensions
    }
}

public struct LinearGraphQLResponseDTO<DataType: Decodable & Sendable>: Decodable, Sendable {
    public let data: DataType?
    public let errors: [LinearGraphQLErrorDTO]?

    public init(data: DataType? = nil, errors: [LinearGraphQLErrorDTO]? = nil) {
        self.data = data
        self.errors = errors
    }
}

public struct LinearUserDTO: Decodable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let email: String?
    public let displayName: String?

    public init(
        id: String,
        name: String,
        email: String? = nil,
        displayName: String? = nil
    ) {
        self.id = id
        self.name = name
        self.email = email
        self.displayName = displayName
    }
}

public struct LinearViewerDataDTO: Decodable, Equatable, Sendable {
    public let viewer: LinearUserDTO?

    public init(viewer: LinearUserDTO?) {
        self.viewer = viewer
    }
}

public struct LinearPageInfoDTO: Decodable, Equatable, Sendable {
    public let hasNextPage: Bool
    public let endCursor: String?

    public init(hasNextPage: Bool, endCursor: String? = nil) {
        self.hasNextPage = hasNextPage
        self.endCursor = endCursor
    }
}

public struct LinearCommentDTO: Decodable, Equatable, Sendable {
    public let id: String
    public let body: String
    public let createdAt: Date
    public let updatedAt: Date?
    public let user: LinearUserDTO?

    public init(
        id: String,
        body: String,
        createdAt: Date,
        updatedAt: Date? = nil,
        user: LinearUserDTO? = nil
    ) {
        self.id = id
        self.body = body
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.user = user
    }
}

public struct LinearCommentConnectionDTO: Decodable, Equatable, Sendable {
    public let nodes: [LinearCommentDTO]
    public let pageInfo: LinearPageInfoDTO?

    public init(nodes: [LinearCommentDTO], pageInfo: LinearPageInfoDTO? = nil) {
        self.nodes = nodes
        self.pageInfo = pageInfo
    }
}

public struct LinearIssueDTO: Decodable, Equatable, Sendable {
    public let id: String
    public let identifier: String
    public let title: String
    public let description: String?
    public let url: String?
    public let createdAt: Date
    public let updatedAt: Date
    public let creator: LinearUserDTO?
    public let assignee: LinearUserDTO?
    public let comments: LinearCommentConnectionDTO?

    public init(
        id: String,
        identifier: String,
        title: String,
        description: String? = nil,
        url: String? = nil,
        createdAt: Date,
        updatedAt: Date,
        creator: LinearUserDTO? = nil,
        assignee: LinearUserDTO? = nil,
        comments: LinearCommentConnectionDTO? = nil
    ) {
        self.id = id
        self.identifier = identifier
        self.title = title
        self.description = description
        self.url = url
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.creator = creator
        self.assignee = assignee
        self.comments = comments
    }
}

public struct LinearIssueConnectionDTO: Decodable, Equatable, Sendable {
    public let nodes: [LinearIssueDTO]
    public let pageInfo: LinearPageInfoDTO?

    public init(nodes: [LinearIssueDTO], pageInfo: LinearPageInfoDTO? = nil) {
        self.nodes = nodes
        self.pageInfo = pageInfo
    }
}

public struct LinearIssuesDataDTO: Decodable, Equatable, Sendable {
    public let issues: LinearIssueConnectionDTO

    public init(issues: LinearIssueConnectionDTO) {
        self.issues = issues
    }
}

public struct LinearSingleIssueDataDTO: Decodable, Equatable, Sendable {
    public let issue: LinearIssueDTO?

    public init(issue: LinearIssueDTO?) {
        self.issue = issue
    }
}

/// ISO-8601 JSON decoder supporting both fractional-second and whole-second Linear timestamps.
enum LinearJSONDecoder {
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
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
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
