import Foundation
import NotifdexArchive

/// Read-only official GitHub connector implementing `ArchiveSource` and `HistorySyncConnector`.
/// Supports GitHub OAuth Device Flow tokens and Fine-Grained PATs loaded via `TokenStoreProtocol`.
/// Strictly read-only (`GET` only) with zero PII or credential leakage in errors or logs.
public final class GitHubConnector: HistorySyncConnector, Sendable {
    public static let providerIdentifier = "github"
    public static let appIdentifier = "GitHub"

    public let providerID: String = GitHubConnector.providerIdentifier
    public let displayName: String = "GitHub"
    public let sourceTier: ArchiveSourceTier = .officialAPI
    public let capabilities: Set<ConnectorCapability> = [.historyRead, .threadHydration]

    public let configuration: GitHubConnectorConfiguration
    private let tokenStore: TokenStoreProtocol
    private let apiClient: GitHubAPIClient
    private let nowProvider: @Sendable () -> Date

    public init(
        tokenStore: TokenStoreProtocol,
        apiClient: GitHubAPIClient,
        configuration: GitHubConnectorConfiguration = .default,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.tokenStore = tokenStore
        self.apiClient = apiClient
        self.configuration = configuration
        self.nowProvider = nowProvider
    }

    public convenience init(
        tokenStore: TokenStoreProtocol,
        session: URLSession = .shared,
        configuration: GitHubConnectorConfiguration = .default,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        let client = GitHubAPIClient(
            session: session,
            apiBaseURL: configuration.apiBaseURL,
            nowProvider: nowProvider
        )
        self.init(
            tokenStore: tokenStore,
            apiClient: client,
            configuration: configuration,
            nowProvider: nowProvider
        )
    }

    // MARK: - HistorySyncConnector

    /// Performs bounded initial backfill (default: last 30 days, max 200 threads) or incremental sync
    /// using `If-Modified-Since` / `Last-Modified` persisted inside `ConnectorCursor`.
    /// HTTP `304 Not Modified` returns an empty `HistorySyncBatch` while preserving the existing cursor.
    public func syncIncremental(accountID: String, cursor: ConnectorCursor?) async throws -> HistorySyncBatch {
        let trimmedAccountID = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAccountID.isEmpty else {
            throw ConnectorError(code: .tokenMissing, context: "github_empty_account_id")
        }

        let token = try loadToken(forAccountID: trimmedAccountID)
        let now = nowProvider()
        let existingPayload = cursor.flatMap { GitHubSyncCursorPayload.decode(from: $0.cursorToken) }

        let initialCutoffDate: Date?
        let requestSince: Date?
        let requestIfModifiedSince: String?

        if let existingPayload {
            initialCutoffDate = nil
            requestIfModifiedSince = existingPayload.lastModified
            requestSince = (existingPayload.lastModified == nil)
                ? (existingPayload.lastSyncedAt ?? cursor?.updatedAt)
                : nil
        } else {
            let cutoff = now.addingTimeInterval(-TimeInterval(configuration.initialBackfillDays) * 86_400)
            initialCutoffDate = cutoff
            requestSince = cutoff
            requestIfModifiedSince = nil
        }

        // Fetch notifications across bounded pages.
        var selectedThreads: [(reference: GitHubThreadReference, notification: GitHubNotificationDTO)] = []
        var seenThreadIDs = Set<String>()
        var hasMore = false
        var firstPageLastModified: String?
        var latestPollInterval: Int?
        var nextPageURL: URL?
        var currentPageNumber = 1

        while true {
            if Task.isCancelled {
                throw ConnectorError(code: .cancelled, context: "github_sync")
            }

            let page = try await apiClient.fetchNotificationsPage(
                token: token,
                since: currentPageNumber == 1 ? requestSince : nil,
                ifModifiedSince: currentPageNumber == 1 ? requestIfModifiedSince : nil,
                page: currentPageNumber,
                perPage: configuration.notificationsPageSize,
                pageURL: nextPageURL
            )

            if currentPageNumber == 1 {
                firstPageLastModified = page.lastModified
                latestPollInterval = page.pollIntervalSeconds
            }

            // 304 Not Modified: return empty batch while preserving existing cursor.
            if page.notModified {
                let preservedCursor: ConnectorCursor?
                if let cursor {
                    preservedCursor = cursor
                } else if let lastModified = page.lastModified {
                    let payload = GitHubSyncCursorPayload(
                        lastModified: lastModified,
                        lastSyncedAt: now,
                        pollIntervalSeconds: page.pollIntervalSeconds
                    )
                    preservedCursor = ConnectorCursor(
                        accountID: trimmedAccountID,
                        scope: configuration.cursorScope,
                        cursorToken: payload.encodeToCursorToken(),
                        updatedAt: now
                    )
                } else {
                    preservedCursor = nil
                }
                return HistorySyncBatch(
                    conversations: [],
                    messages: [],
                    participants: [],
                    nextCursor: preservedCursor,
                    hasMore: false,
                    fetchedAt: now
                )
            }

            var hitCutoff = false
            for notification in page.notifications {
                if let cutoff = initialCutoffDate, notification.updatedAt < cutoff {
                    hitCutoff = true
                    continue
                }

                guard let ref = Self.threadReference(for: notification) else {
                    continue
                }
                guard seenThreadIDs.insert(ref.providerThreadID).inserted else {
                    continue
                }

                if selectedThreads.count >= configuration.maxThreadsPerSync {
                    hasMore = true
                    break
                }
                selectedThreads.append((reference: ref, notification: notification))
            }

            if hasMore || hitCutoff {
                break
            }
            guard let candidateNextURL = page.nextPageURL else {
                break
            }
            nextPageURL = candidateNextURL
            currentPageNumber += 1
        }

        // Verify viewer once per sync pass so every message is accurately classified as outbound vs. inbound.
        var conversations: [ArchiveConversation] = []
        var messages: [ArchiveMessage] = []
        var participants: [ArchiveParticipant] = []

        if !selectedThreads.isEmpty {
            let viewer = try await apiClient.fetchAuthenticatedUser(token: token)
            conversations.reserveCapacity(selectedThreads.count)

            for item in selectedThreads {
                if Task.isCancelled {
                    throw ConnectorError(code: .cancelled, context: "github_sync_hydrate")
                }
                do {
                    let hydrated = try await hydrateThread(
                        accountID: trimmedAccountID,
                        token: token,
                        viewer: viewer,
                        reference: item.reference,
                        fallbackUpdatedAt: item.notification.updatedAt
                    )
                    conversations.append(hydrated.conversation)
                    messages.append(contentsOf: hydrated.messages)
                    participants.append(contentsOf: hydrated.participants)
                } catch let error as ConnectorError where error.httpStatus == 404 {
                    // Thread was deleted or became inaccessible mid-sync; skip gracefully without failing entire batch.
                    continue
                }
            }
        }

        let nextCursorPayload = GitHubSyncCursorPayload(
            lastModified: firstPageLastModified ?? existingPayload?.lastModified,
            lastSyncedAt: now,
            pollIntervalSeconds: latestPollInterval ?? existingPayload?.pollIntervalSeconds
        )
        let nextCursor = ConnectorCursor(
            accountID: trimmedAccountID,
            scope: cursor?.scope ?? configuration.cursorScope,
            cursorToken: nextCursorPayload.encodeToCursorToken(),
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

    /// Hydrates a single GitHub issue or pull request thread on demand.
    public func hydrateConversation(
        accountID: String,
        providerThreadID: String
    ) async throws -> HydratedConversation {
        let trimmedAccountID = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAccountID.isEmpty else {
            throw ConnectorError(code: .tokenMissing, context: "github_empty_account_id")
        }
        guard let reference = GitHubThreadReference.parse(providerThreadID) else {
            throw ConnectorError(code: .invalidResponse, context: "github_invalid_thread_id")
        }

        let token = try loadToken(forAccountID: trimmedAccountID)
        let viewer = try await apiClient.fetchAuthenticatedUser(token: token)
        return try await hydrateThread(
            accountID: trimmedAccountID,
            token: token,
            viewer: viewer,
            reference: reference,
            fallbackUpdatedAt: nowProvider()
        )
    }

    // MARK: - Normalization & Thread Hydration

    private func hydrateThread(
        accountID: String,
        token: String,
        viewer: GitHubAuthenticatedUser,
        reference: GitHubThreadReference,
        fallbackUpdatedAt: Date
    ) async throws -> HydratedConversation {
        let issue = try await apiClient.fetchIssue(
            token: token,
            owner: reference.owner,
            repo: reference.repo,
            number: reference.number
        )

        let issueComments = try await apiClient.fetchIssueComments(
            token: token,
            owner: reference.owner,
            repo: reference.repo,
            number: reference.number,
            perPage: configuration.commentsPageSize,
            maxPages: configuration.maxCommentPagesPerThread
        )

        let isPullRequest = reference.kind == .pullRequest || issue.pullRequest != nil
        let reviewComments: [GitHubPullRequestReviewCommentDTO]
        if isPullRequest {
            reviewComments = try await apiClient.fetchPullRequestReviewComments(
                token: token,
                owner: reference.owner,
                repo: reference.repo,
                number: reference.number,
                perPage: configuration.commentsPageSize,
                maxPages: configuration.maxCommentPagesPerThread
            )
        } else {
            reviewComments = []
        }

        return Self.normalizeThread(
            accountID: accountID,
            reference: GitHubThreadReference(
                owner: reference.owner,
                repo: reference.repo,
                number: reference.number,
                kind: isPullRequest ? .pullRequest : .issue
            ),
            viewer: viewer,
            issue: issue,
            issueComments: issueComments,
            reviewComments: reviewComments,
            fallbackUpdatedAt: fallbackUpdatedAt
        )
    }

    private func loadToken(forAccountID accountID: String) throws -> String {
        let loaded: String?
        do {
            loaded = try tokenStore.loadToken(forAccountID: accountID)
        } catch {
            throw ConnectorError(code: .storageError, context: "github_token_load")
        }
        guard let token = loaded?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty else {
            throw ConnectorError(code: .tokenMissing, context: "github_token_missing")
        }
        return token
    }

    static func threadReference(for notification: GitHubNotificationDTO) -> GitHubThreadReference? {
        let subjectType = notification.subject.type.lowercased()
        let hintKind: GitHubThreadKind
        switch subjectType {
        case "pullrequest":
            hintKind = .pullRequest
        case "issue":
            hintKind = .issue
        default:
            return nil
        }

        if let subjectURL = notification.subject.url,
           let parsed = GitHubThreadReference.parse(subjectURL, hintKind: hintKind) {
            return parsed
        }
        return nil
    }

    static func normalizeThread(
        accountID: String,
        reference: GitHubThreadReference,
        viewer: GitHubAuthenticatedUser,
        issue: GitHubIssueDTO,
        issueComments: [GitHubIssueCommentDTO],
        reviewComments: [GitHubPullRequestReviewCommentDTO],
        fallbackUpdatedAt: Date
    ) -> HydratedConversation {
        let conversationID = reference.conversationID(forAccountID: accountID)
        let viewerNormalizedHandle = viewer.normalizedHandle
        let viewerDisplayName = viewer.name?.trimmingCharacters(in: .whitespacesAndNewlines)

        var participantsByHandle: [String: ArchiveParticipant] = [:]

        func recordParticipant(_ user: GitHubUserDTO?) -> String {
            let rawLogin = user?.login.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let login = rawLogin.isEmpty ? "ghost" : rawLogin
            let normalizedHandle = ArchiveHandleNormalizer.normalize(provider: providerIdentifier, handle: login)

            let candidateName: String
            if let explicitName = user?.name?.trimmingCharacters(in: .whitespacesAndNewlines), !explicitName.isEmpty {
                candidateName = explicitName
            } else if normalizedHandle == viewerNormalizedHandle, let viewerDisplayName, !viewerDisplayName.isEmpty {
                candidateName = viewerDisplayName
            } else {
                candidateName = login
            }

            if let existing = participantsByHandle[normalizedHandle] {
                if existing.displayName.caseInsensitiveCompare(login) == .orderedSame
                    && candidateName.caseInsensitiveCompare(login) != .orderedSame {
                    participantsByHandle[normalizedHandle] = ArchiveParticipant(
                        conversationID: conversationID,
                        normalizedHandle: normalizedHandle,
                        displayName: candidateName
                    )
                }
            } else {
                participantsByHandle[normalizedHandle] = ArchiveParticipant(
                    conversationID: conversationID,
                    normalizedHandle: normalizedHandle,
                    displayName: candidateName
                )
            }
            return normalizedHandle
        }

        func classifyDirection(senderHandle: String) -> ArchiveMessageDirection {
            senderHandle.caseInsensitiveCompare(viewerNormalizedHandle) == .orderedSame ? .outbound : .inbound
        }

        var normalizedMessages: [ArchiveMessage] = []
        normalizedMessages.reserveCapacity(1 + issueComments.count + reviewComments.count)

        // 1. Opening issue / PR message
        let issueSenderHandle = recordParticipant(issue.user)
        let openingProviderMessageID = "issue:\(issue.id)"
        normalizedMessages.append(
            ArchiveMessage(
                messageID: "\(conversationID)::\(openingProviderMessageID)",
                conversationID: conversationID,
                providerMessageID: openingProviderMessageID,
                sourceTier: .officialAPI,
                direction: classifyDirection(senderHandle: issueSenderHandle),
                senderHandle: issueSenderHandle,
                bodyPlain: issue.body ?? "",
                bodyHTMLRef: nil,
                sentAt: issue.createdAt,
                sendState: .synced
            )
        )

        // 2. Issue / PR conversation comments
        for comment in issueComments {
            let senderHandle = recordParticipant(comment.user)
            let providerMessageID = "comment:\(comment.id)"
            normalizedMessages.append(
                ArchiveMessage(
                    messageID: "\(conversationID)::\(providerMessageID)",
                    conversationID: conversationID,
                    providerMessageID: providerMessageID,
                    sourceTier: .officialAPI,
                    direction: classifyDirection(senderHandle: senderHandle),
                    senderHandle: senderHandle,
                    bodyPlain: comment.body ?? "",
                    bodyHTMLRef: nil,
                    sentAt: comment.createdAt,
                    sendState: .synced
                )
            )
        }

        // 3. Pull request inline review comments
        for reviewComment in reviewComments {
            let senderHandle = recordParticipant(reviewComment.user)
            let providerMessageID = "review_comment:\(reviewComment.id)"
            normalizedMessages.append(
                ArchiveMessage(
                    messageID: "\(conversationID)::\(providerMessageID)",
                    conversationID: conversationID,
                    providerMessageID: providerMessageID,
                    sourceTier: .officialAPI,
                    direction: classifyDirection(senderHandle: senderHandle),
                    senderHandle: senderHandle,
                    bodyPlain: reviewComment.body ?? "",
                    bodyHTMLRef: nil,
                    sentAt: reviewComment.createdAt,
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

        let latestMessageDate = normalizedMessages.map(\.sentAt).max() ?? max(issue.updatedAt, fallbackUpdatedAt)
        let trimmedSubject = issue.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let subject = trimmedSubject.isEmpty ? "\(reference.owner)/\(reference.repo)#\(reference.number)" : trimmedSubject

        let conversation = ArchiveConversation(
            conversationID: conversationID,
            accountID: accountID,
            appID: appIdentifier,
            providerThreadID: reference.providerThreadID,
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
}
