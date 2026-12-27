import Foundation
import NotifdexArchive

/// Wave 2 read-only official Linear connector implementing `ArchiveSource` and `HistorySyncConnector`.
/// Uses strictly query-only GraphQL reads (`viewer`, `issues`, `issue`) with API keys loaded from `TokenStoreProtocol`.
/// Zero write operations, zero `UserDefaults`, zero direct SQLite access, and zero PII in errors or logs.
public final class LinearConnector: HistorySyncConnector, Sendable {
    public static let providerIdentifier = "linear"
    public static let appIdentifier = "Linear"

    public let providerID: String = LinearConnector.providerIdentifier
    public let displayName: String = "Linear"
    public let sourceTier: ArchiveSourceTier = .officialAPI
    public let capabilities: Set<ConnectorCapability> = [.historyRead, .threadHydration]

    public let configuration: LinearConnectorConfiguration
    public let tokenStore: any TokenStoreProtocol
    private let apiClient: LinearAPIClient
    private let nowProvider: @Sendable () -> Date

    public init(
        tokenStore: any TokenStoreProtocol,
        apiClient: LinearAPIClient,
        configuration: LinearConnectorConfiguration = .default,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.tokenStore = tokenStore
        self.apiClient = apiClient
        self.configuration = configuration
        self.nowProvider = nowProvider
    }

    public convenience init(
        tokenStore: any TokenStoreProtocol,
        session: URLSession = .shared,
        configuration: LinearConnectorConfiguration = .default,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        let client = LinearAPIClient(
            session: session,
            apiURL: configuration.apiURL,
            nowProvider: nowProvider
        )
        self.init(
            tokenStore: tokenStore,
            apiClient: client,
            configuration: configuration,
            nowProvider: nowProvider
        )
    }

    // MARK: - API Key Validation

    /// Validates a Linear Personal API Key using the strictly read-only `viewer` GraphQL query.
    public func validateAPIKey(_ apiKey: String) async throws -> LinearAuthenticatedUser {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ConnectorError(code: .tokenMissing, context: "linear_api_key_empty")
        }
        return try await apiClient.fetchViewer(apiKey: trimmed)
    }

    // MARK: - HistorySyncConnector

    /// Performs bounded initial backfill (default: 30 days, max 200 issues) or incremental `updatedAt` sync.
    public func syncIncremental(accountID: String, cursor: ConnectorCursor?) async throws -> HistorySyncBatch {
        let trimmedAccountID = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAccountID.isEmpty else {
            throw ConnectorError(code: .tokenMissing, context: "linear_empty_account_id")
        }

        let apiKey = try loadAPIKey(forAccountID: trimmedAccountID)
        let now = nowProvider()
        let existingPayload = cursor.flatMap { LinearSyncCursorPayload.decode(from: $0.cursorToken) }

        let sinceISO8601: String
        let initialCutoffDate: Date?
        if let storedUpdatedAt = existingPayload?.updatedAtISO8601,
           LinearJSONDecoder.parseISO8601(storedUpdatedAt) != nil {
            sinceISO8601 = storedUpdatedAt
            initialCutoffDate = nil
        } else if let priorDate = existingPayload?.lastSyncedAt ?? cursor?.updatedAt {
            sinceISO8601 = LinearJSONDecoder.formatISO8601(priorDate)
            initialCutoffDate = nil
        } else {
            let cutoff = now.addingTimeInterval(-TimeInterval(configuration.initialBackfillDays) * 86_400)
            sinceISO8601 = LinearJSONDecoder.formatISO8601(cutoff)
            initialCutoffDate = cutoff
        }

        // Fetch viewer once per sync so outbound vs. inbound classification is deterministic.
        let viewer = try await apiClient.fetchViewer(apiKey: apiKey)

        var selectedIssues: [LinearIssueDTO] = []
        var seenIssueIDs = Set<String>()
        var hasMore = false
        var afterCursor: String? = nil

        while true {
            if Task.isCancelled {
                throw ConnectorError(code: .cancelled, context: "linear_sync")
            }

            let remainingCapacity = configuration.maxIssuesPerSync - selectedIssues.count
            let pageLimit = max(1, min(configuration.pageSize, remainingCapacity + 1))

            let connection = try await apiClient.fetchIssuesUpdatedSince(
                apiKey: apiKey,
                sinceISO8601: sinceISO8601,
                first: pageLimit,
                after: afterCursor,
                commentsFirst: configuration.commentsPerIssue
            )

            for issue in connection.nodes {
                if let cutoff = initialCutoffDate, issue.updatedAt < cutoff {
                    continue
                }
                guard seenIssueIDs.insert(issue.id).inserted else {
                    continue
                }
                if selectedIssues.count >= configuration.maxIssuesPerSync {
                    hasMore = true
                    break
                }
                selectedIssues.append(issue)
            }

            if hasMore {
                break
            }

            guard let pageInfo = connection.pageInfo,
                  pageInfo.hasNextPage,
                  let nextEndCursor = pageInfo.endCursor,
                  !nextEndCursor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                break
            }

            if selectedIssues.count >= configuration.maxIssuesPerSync {
                hasMore = true
                break
            }

            afterCursor = nextEndCursor
        }

        var conversations: [ArchiveConversation] = []
        var messages: [ArchiveMessage] = []
        var participants: [ArchiveParticipant] = []
        conversations.reserveCapacity(selectedIssues.count)

        var latestUpdatedAt: Date? = nil
        for issue in selectedIssues {
            let hydrated = Self.normalizeIssue(
                accountID: trimmedAccountID,
                viewer: viewer,
                issue: issue
            )
            conversations.append(hydrated.conversation)
            messages.append(contentsOf: hydrated.messages)
            participants.append(contentsOf: hydrated.participants)

            if let currentMax = latestUpdatedAt {
                latestUpdatedAt = max(currentMax, issue.updatedAt)
            } else {
                latestUpdatedAt = issue.updatedAt
            }
        }

        let nextUpdatedAtISO: String
        if let latestUpdatedAt {
            nextUpdatedAtISO = LinearJSONDecoder.formatISO8601(latestUpdatedAt)
        } else if let preserved = existingPayload?.updatedAtISO8601 {
            nextUpdatedAtISO = preserved
        } else {
            nextUpdatedAtISO = LinearJSONDecoder.formatISO8601(now)
        }

        let nextPayload = LinearSyncCursorPayload(
            updatedAtISO8601: nextUpdatedAtISO,
            lastSyncedAt: now
        )
        let nextCursor = ConnectorCursor(
            accountID: trimmedAccountID,
            scope: cursor?.scope ?? configuration.cursorScope,
            cursorToken: nextPayload.encodeToCursorToken(),
            updatedAt: now
        )

        return HistorySyncBatch(
            conversations: conversations,
            messages: messages,
            participants: participants,
            nextCursor: nextCursor,
            hasMore: hasMore,
            fetchedAt: now
        )
    }

    /// Hydrates a single Linear issue and its comments on demand.
    public func hydrateConversation(
        accountID: String,
        providerThreadID: String
    ) async throws -> HydratedConversation {
        let trimmedAccountID = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAccountID.isEmpty else {
            throw ConnectorError(code: .tokenMissing, context: "linear_empty_account_id")
        }
        guard let issueID = Self.extractIssueID(from: providerThreadID) else {
            throw ConnectorError(code: .invalidResponse, context: "linear_invalid_thread_id")
        }

        let apiKey = try loadAPIKey(forAccountID: trimmedAccountID)
        let viewer = try await apiClient.fetchViewer(apiKey: apiKey)
        let issue = try await apiClient.fetchIssue(
            apiKey: apiKey,
            id: issueID,
            commentsFirst: configuration.commentsPerIssue
        )
        return Self.normalizeIssue(accountID: trimmedAccountID, viewer: viewer, issue: issue)
    }

    // MARK: - Normalization Helpers

    static func extractIssueID(from providerThreadID: String) -> String? {
        let trimmed = providerThreadID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let rawID: String
        if trimmed.lowercased().hasPrefix("linear:") {
            rawID = String(trimmed.dropFirst("linear:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            rawID = trimmed
        }
        guard !rawID.isEmpty,
              !rawID.contains(where: { $0.isWhitespace || $0.isNewline }) else {
            return nil
        }
        return rawID
    }

    static func conversationID(accountID: String, issueIdentifier: String, fallbackIssueID: String) -> String {
        let cleanIdentifier = issueIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = cleanIdentifier.isEmpty ? fallbackIssueID.trimmingCharacters(in: .whitespacesAndNewlines) : cleanIdentifier
        return "\(accountID)::linear:\(key)"
    }

    static func providerThreadID(issueID: String) -> String {
        "linear:\(issueID.trimmingCharacters(in: .whitespacesAndNewlines))"
    }

    static func normalizeIssue(
        accountID: String,
        viewer: LinearAuthenticatedUser,
        issue: LinearIssueDTO
    ) -> HydratedConversation {
        let convID = conversationID(
            accountID: accountID,
            issueIdentifier: issue.identifier,
            fallbackIssueID: issue.id
        )
        let threadID = providerThreadID(issueID: issue.id)
        let viewerNormalizedHandle = viewer.normalizedHandle
        let viewerID = viewer.id

        var participantsByHandle: [String: ArchiveParticipant] = [:]

        func preferredHandleRaw(for user: LinearUserDTO?) -> String {
            if let email = user?.email?.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty {
                return email
            }
            if let displayName = user?.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !displayName.isEmpty {
                return displayName
            }
            if let name = user?.name.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                return name
            }
            if let id = user?.id.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
                return id
            }
            return "unknown"
        }

        func preferredDisplayName(for user: LinearUserDTO?, fallback: String) -> String {
            if let name = user?.name.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                return name
            }
            if let displayName = user?.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !displayName.isEmpty {
                return displayName
            }
            if let email = user?.email?.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty {
                return email
            }
            return fallback
        }

        @discardableResult
        func recordParticipant(_ user: LinearUserDTO?) -> String {
            let raw = preferredHandleRaw(for: user)
            let normalizedHandle = ArchiveHandleNormalizer.normalize(provider: providerIdentifier, handle: raw)
            let displayName = preferredDisplayName(for: user, fallback: raw)

            if let existing = participantsByHandle[normalizedHandle] {
                if existing.displayName.isEmpty && !displayName.isEmpty {
                    participantsByHandle[normalizedHandle] = ArchiveParticipant(
                        conversationID: convID,
                        normalizedHandle: normalizedHandle,
                        displayName: displayName
                    )
                }
            } else {
                participantsByHandle[normalizedHandle] = ArchiveParticipant(
                    conversationID: convID,
                    normalizedHandle: normalizedHandle,
                    displayName: displayName
                )
            }
            return normalizedHandle
        }

        func classifyDirection(user: LinearUserDTO?, senderHandle: String) -> ArchiveMessageDirection {
            if let userID = user?.id.trimmingCharacters(in: .whitespacesAndNewlines),
               !userID.isEmpty,
               userID == viewerID {
                return .outbound
            }
            if senderHandle.caseInsensitiveCompare(viewerNormalizedHandle) == .orderedSame {
                return .outbound
            }
            return .inbound
        }

        // Record assignee as a participant even if they have not commented yet.
        if let assignee = issue.assignee {
            recordParticipant(assignee)
        }

        let commentNodes = issue.comments?.nodes ?? []
        var normalizedMessages: [ArchiveMessage] = []
        normalizedMessages.reserveCapacity(1 + commentNodes.count)

        // 1. Opening issue description message
        let creatorHandle = recordParticipant(issue.creator)
        let openingProviderMessageID = "issue:\(issue.id)"
        normalizedMessages.append(
            ArchiveMessage(
                messageID: "\(convID)::\(openingProviderMessageID)",
                conversationID: convID,
                providerMessageID: openingProviderMessageID,
                sourceTier: .officialAPI,
                direction: classifyDirection(user: issue.creator, senderHandle: creatorHandle),
                senderHandle: creatorHandle,
                bodyPlain: issue.description ?? "",
                bodyHTMLRef: nil,
                sentAt: issue.createdAt,
                sendState: .synced
            )
        )

        // 2. Issue comments
        for comment in commentNodes {
            let commenterHandle = recordParticipant(comment.user)
            let providerMessageID = "comment:\(comment.id)"
            normalizedMessages.append(
                ArchiveMessage(
                    messageID: "\(convID)::\(providerMessageID)",
                    conversationID: convID,
                    providerMessageID: providerMessageID,
                    sourceTier: .officialAPI,
                    direction: classifyDirection(user: comment.user, senderHandle: commenterHandle),
                    senderHandle: commenterHandle,
                    bodyPlain: comment.body,
                    bodyHTMLRef: nil,
                    sentAt: comment.createdAt,
                    sendState: .synced
                )
            )
        }

        normalizedMessages.sort { lhs, rhs in
            if lhs.sentAt != rhs.sentAt {
                return lhs.sentAt < rhs.sentAt
            }
            return lhs.providerMessageID < rhs.providerMessageID
        }

        let sortedParticipants = participantsByHandle.values.sorted {
            $0.normalizedHandle < $1.normalizedHandle
        }

        let latestMessageDate = max(
            normalizedMessages.map(\.sentAt).max() ?? issue.updatedAt,
            issue.updatedAt
        )
        let trimmedTitle = issue.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let subject = trimmedTitle.isEmpty ? issue.identifier : trimmedTitle

        let conversation = ArchiveConversation(
            conversationID: convID,
            accountID: accountID,
            appID: appIdentifier,
            providerThreadID: threadID,
            subject: subject,
            lastMessageAt: latestMessageDate,
            isGroup: sortedParticipants.count > 2
        )

        return HydratedConversation(
            conversation: conversation,
            messages: normalizedMessages,
            participants: sortedParticipants
        )
    }

    private func loadAPIKey(forAccountID accountID: String) throws -> String {
        let loaded: String?
        do {
            loaded = try tokenStore.loadToken(forAccountID: accountID)
        } catch {
            throw ConnectorError(code: .storageError, context: "linear_token_load")
        }
        guard let key = loaded?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            throw ConnectorError(code: .tokenMissing, context: "linear_token_missing")
        }
        return key
    }
}
