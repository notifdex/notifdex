import Foundation
import NotifdexArchive

/// Strictly query-only Linear GraphQL client (`POST https://api.linear.app/graphql`).
/// Hard invariants:
/// - Executes ONLY read-only GraphQL `query` documents; rejects any non-query operation before sending.
/// - Zero non-GraphQL write endpoints and zero credential/PII leakage in errors or logs.
/// - All network requests route through an injectable `URLSession` for deterministic offline tests.
public final class LinearAPIClient: Sendable {
    public static let defaultAPIURL = URL(string: "https://api.linear.app/graphql")!

    public let apiURL: URL
    private let session: URLSession
    private let nowProvider: @Sendable () -> Date

    public init(
        session: URLSession = .shared,
        apiURL: URL = LinearAPIClient.defaultAPIURL,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.session = session
        self.apiURL = apiURL
        self.nowProvider = nowProvider
    }

    // MARK: - Read-Only GraphQL Operations

    /// Fetches the authenticated Linear viewer to validate an API key and classify outbound vs. inbound messages.
    public func fetchViewer(apiKey: String) async throws -> LinearAuthenticatedUser {
        let response: LinearViewerDataDTO = try await executeReadOnlyQuery(
            apiKey: apiKey,
            query: Self.viewerQuery,
            variables: [:],
            context: "linear_viewer"
        )
        guard let viewer = response.viewer,
              !viewer.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ConnectorError(code: .invalidResponse, context: "linear_viewer_missing")
        }
        return LinearAuthenticatedUser(
            id: viewer.id,
            name: viewer.name,
            email: viewer.email,
            displayName: viewer.displayName
        )
    }

    /// Fetches a bounded page of Linear issues updated on or after `sinceISO8601`, including nested comments.
    public func fetchIssuesUpdatedSince(
        apiKey: String,
        sinceISO8601: String,
        first: Int = 50,
        after: String? = nil,
        commentsFirst: Int = 50
    ) async throws -> LinearIssueConnectionDTO {
        let clampedFirst = max(1, min(first, 100))
        let clampedComments = max(1, min(commentsFirst, 100))
        var variables: [String: GraphQLVariableValue] = [
            "since": .string(sinceISO8601),
            "first": .int(clampedFirst),
            "commentsFirst": .int(clampedComments)
        ]
        if let after, !after.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            variables["after"] = .string(after)
        }
        let response: LinearIssuesDataDTO = try await executeReadOnlyQuery(
            apiKey: apiKey,
            query: Self.issuesUpdatedSinceQuery,
            variables: variables,
            context: "linear_issues"
        )
        return response.issues
    }

    /// Fetches a single Linear issue and its comments by Linear issue ID.
    public func fetchIssue(
        apiKey: String,
        id: String,
        commentsFirst: Int = 50
    ) async throws -> LinearIssueDTO {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else {
            throw ConnectorError(code: .invalidResponse, context: "linear_issue_empty_id")
        }
        let clampedComments = max(1, min(commentsFirst, 100))
        let response: LinearSingleIssueDataDTO = try await executeReadOnlyQuery(
            apiKey: apiKey,
            query: Self.singleIssueQuery,
            variables: [
                "id": .string(trimmedID),
                "commentsFirst": .int(clampedComments)
            ],
            context: "linear_issue"
        )
        guard let issue = response.issue else {
            throw ConnectorError(code: .invalidResponse, httpStatus: 404, context: "linear_issue_not_found")
        }
        return issue
    }

    // MARK: - Strict Read-Only Query Guard

    /// Validates that a GraphQL document contains strictly read-only `query` / `fragment` definitions.
    /// Rejects empty documents, unbalanced braces, or any non-query top-level operation keyword.
    public static func isStrictlyReadOnlyQuery(_ query: String) -> Bool {
        let scalars = Array(query.unicodeScalars)
        let count = scalars.count
        var index = 0
        var braceDepth = 0
        var parenDepth = 0
        var sawSelectionSet = false
        var expectingDefinitionStart = true

        func isWhitespaceOrComma(_ s: UnicodeScalar) -> Bool {
            s == " " || s == "\t" || s == "\n" || s == "\r" || s == "," || s == "\u{FEFF}"
        }

        func isIdentifierStart(_ s: UnicodeScalar) -> Bool {
            let v = s.value
            return (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || v == 95
        }

        func isIdentifierPart(_ s: UnicodeScalar) -> Bool {
            let v = s.value
            return isIdentifierStart(s) || (v >= 48 && v <= 57)
        }

        while index < count {
            let scalar = scalars[index]

            if isWhitespaceOrComma(scalar) {
                index += 1
                continue
            }

            // Skip `#` line comments.
            if scalar == "#" {
                while index < count && scalars[index] != "\n" && scalars[index] != "\r" {
                    index += 1
                }
                continue
            }

            // Skip quoted strings and triple-quoted block strings.
            if scalar == "\"" {
                if index + 2 < count && scalars[index + 1] == "\"" && scalars[index + 2] == "\"" {
                    index += 3
                    while index < count {
                        if scalars[index] == "\\" && index + 3 < count
                            && scalars[index + 1] == "\"" && scalars[index + 2] == "\"" && scalars[index + 3] == "\"" {
                            index += 4
                            continue
                        }
                        if index + 2 < count && scalars[index] == "\""
                            && scalars[index + 1] == "\"" && scalars[index + 2] == "\"" {
                            index += 3
                            break
                        }
                        index += 1
                    }
                } else {
                    index += 1
                    while index < count {
                        if scalars[index] == "\\" {
                            index += 2
                            continue
                        }
                        if scalars[index] == "\"" {
                            index += 1
                            break
                        }
                        index += 1
                    }
                }
                continue
            }

            if scalar == "(" {
                parenDepth += 1
                index += 1
                continue
            }
            if scalar == ")" {
                parenDepth -= 1
                if parenDepth < 0 { return false }
                index += 1
                continue
            }
            if scalar == "{" {
                if braceDepth == 0 && parenDepth == 0 {
                    sawSelectionSet = true
                    expectingDefinitionStart = false
                }
                braceDepth += 1
                index += 1
                continue
            }
            if scalar == "}" {
                braceDepth -= 1
                if braceDepth < 0 { return false }
                if braceDepth == 0 && parenDepth == 0 {
                    expectingDefinitionStart = true
                }
                index += 1
                continue
            }

            if braceDepth == 0 && parenDepth == 0 {
                if expectingDefinitionStart {
                    guard isIdentifierStart(scalar) else {
                        return false
                    }
                    let start = index
                    while index < count && isIdentifierPart(scalars[index]) {
                        index += 1
                    }
                    let keyword = String(String.UnicodeScalarView(scalars[start..<index])).lowercased()
                    guard keyword == "query" || keyword == "fragment" else {
                        return false
                    }
                    expectingDefinitionStart = false
                    continue
                }
            }

            index += 1
        }

        return sawSelectionSet && braceDepth == 0 && parenDepth == 0
    }

    // MARK: - Internal Transport & Error Mapping

    enum GraphQLVariableValue: Encodable, Sendable {
        case string(String)
        case int(Int)

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case let .string(value):
                try container.encode(value)
            case let .int(value):
                try container.encode(value)
            }
        }
    }

    private struct GraphQLRequestPayload: Encodable {
        let query: String
        let variables: [String: GraphQLVariableValue]
    }

    func executeReadOnlyQuery<DataType: Decodable & Sendable>(
        apiKey: String,
        query: String,
        variables: [String: GraphQLVariableValue],
        context: String
    ) async throws -> DataType {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw ConnectorError(code: .tokenMissing, context: context)
        }

        guard Self.isStrictlyReadOnlyQuery(query) else {
            throw ConnectorError(code: .unsupportedCapability, context: "linear_readonly_query_only")
        }

        let payload = GraphQLRequestPayload(query: query, variables: variables)
        let bodyData: Data
        do {
            bodyData = try JSONEncoder().encode(payload)
        } catch {
            throw ConnectorError(code: .invalidResponse, context: "\(context)_encode")
        }

        var request = URLRequest(url: apiURL)
        request.httpMethod = "POST"
        request.setValue(trimmedKey, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Notifdex", forHTTPHeaderField: "User-Agent")
        request.httpBody = bodyData

        let (data, response) = try await performRequest(request, context: context)
        try validateHTTPStatus(response, context: context)

        let envelope: LinearGraphQLResponseDTO<DataType>
        do {
            envelope = try LinearJSONDecoder.make().decode(LinearGraphQLResponseDTO<DataType>.self, from: data)
        } catch {
            throw ConnectorError(code: .invalidResponse, httpStatus: response.statusCode, context: context)
        }

        if let errors = envelope.errors, !errors.isEmpty {
            if let mappedError = mapGraphQLErrors(errors, httpStatus: response.statusCode, context: context) {
                if envelope.data == nil || mappedError.code == .unauthorized
                    || mappedError.code == .forbidden || mappedError.code == .rateLimited {
                    throw mappedError
                }
            }
        }

        guard let decodedData = envelope.data else {
            throw ConnectorError(code: .invalidResponse, httpStatus: response.statusCode, context: context)
        }
        return decodedData
    }

    private func performRequest(_ request: URLRequest, context: String) async throws -> (Data, HTTPURLResponse) {
        guard request.httpMethod == "POST", request.url == apiURL else {
            throw ConnectorError(code: .unsupportedCapability, context: "linear_endpoint_guard")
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

    /// Maps GraphQL error extensions to strictly non-PII `ConnectorError` values (never includes `error.message`).
    private func mapGraphQLErrors(
        _ errors: [LinearGraphQLErrorDTO],
        httpStatus: Int,
        context: String
    ) -> ConnectorError? {
        for err in errors {
            let code = err.extensions?.code?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let extStatus = err.extensions?.statusCode
            if code == "AUTHENTICATION_ERROR" || code == "UNAUTHENTICATED" || extStatus == 401 {
                return ConnectorError(code: .unauthorized, httpStatus: extStatus ?? 401, context: context)
            }
            if code == "FORBIDDEN" || extStatus == 403 {
                return ConnectorError(code: .forbidden, httpStatus: extStatus ?? 403, context: context)
            }
            if code == "RATELIMITED" || code == "RATE_LIMITED" || extStatus == 429 {
                return ConnectorError(code: .rateLimited, httpStatus: extStatus ?? 429, context: context)
            }
            if code == "INTERNAL_SERVER_ERROR" || (extStatus.map { (500...599).contains($0) } ?? false) {
                return ConnectorError(code: .serverError, httpStatus: extStatus ?? httpStatus, context: context)
            }
        }
        return ConnectorError(code: .invalidResponse, httpStatus: httpStatus, context: "\(context)_graphql_error")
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
        if let resetHeader = Self.headerValue(response, named: "X-RateLimit-Requests-Reset")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           let resetValue = Double(resetHeader) {
            let resetSeconds = resetValue > 10_000_000_000 ? (resetValue / 1000.0) : resetValue
            return max(0, resetSeconds - nowProvider().timeIntervalSince1970)
        }
        return nil
    }

    private static func headerValue(_ response: HTTPURLResponse, named name: String) -> String? {
        for (key, value) in response.allHeaderFields {
            if let keyStr = key as? String, keyStr.caseInsensitiveCompare(name) == .orderedSame {
                return "\(value)"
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

    // MARK: - Static Read-Only GraphQL Documents

    private static let viewerQuery = """
    query NotifdexViewer {
      viewer {
        id
        name
        email
        displayName
      }
    }
    """

    private static let issuesUpdatedSinceQuery = """
    query NotifdexIssuesUpdatedSince($since: DateTimeOrDuration!, $first: Int!, $after: String, $commentsFirst: Int!) {
      issues(filter: { updatedAt: { gte: $since } }, first: $first, after: $after) {
        nodes {
          id
          identifier
          title
          description
          url
          createdAt
          updatedAt
          creator {
            id
            name
            email
            displayName
          }
          assignee {
            id
            name
            email
            displayName
          }
          comments(first: $commentsFirst) {
            nodes {
              id
              body
              createdAt
              updatedAt
              user {
                id
                name
                email
                displayName
              }
            }
            pageInfo {
              hasNextPage
              endCursor
            }
          }
        }
        pageInfo {
          hasNextPage
          endCursor
        }
      }
    }
    """

    private static let singleIssueQuery = """
    query NotifdexSingleIssue($id: String!, $commentsFirst: Int!) {
      issue(id: $id) {
        id
        identifier
        title
        description
        url
        createdAt
        updatedAt
        creator {
          id
          name
          email
          displayName
        }
        assignee {
          id
          name
          email
          displayName
        }
        comments(first: $commentsFirst) {
          nodes {
            id
            body
            createdAt
            updatedAt
            user {
              id
              name
              email
              displayName
            }
          }
          pageInfo {
            hasNextPage
            endCursor
          }
        }
      }
    }
    """
}
