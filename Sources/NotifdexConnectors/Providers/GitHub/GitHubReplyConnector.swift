import Foundation
import NotifdexArchive

/// Thread-safe idempotency coordinator preventing duplicate HTTP `POST` calls for the same
/// `clientIdempotencyKey` (both in-flight coalescing and post-confirmation receipt caching).
private actor GitHubReplyIdempotencyCoordinator {
    private var confirmedReceipts: [String: NativeReplyReceipt] = [:]
    private var inFlightTasks: [String: Task<NativeReplyReceipt, Error>] = [:]

    func execute(
        key: String,
        operation: @escaping @Sendable () async throws -> NativeReplyReceipt
    ) async throws -> NativeReplyReceipt {
        if let cached = confirmedReceipts[key] {
            return cached
        }
        if let existingTask = inFlightTasks[key] {
            return try await existingTask.value
        }

        let task = Task<NativeReplyReceipt, Error> {
            try await operation()
        }
        inFlightTasks[key] = task

        do {
            let receipt = try await task.value
            confirmedReceipts[key] = receipt
            inFlightTasks.removeValue(forKey: key)
            return receipt
        } catch {
            inFlightTasks.removeValue(forKey: key)
            throw error
        }
    }

    func cachedReceipt(forKey key: String) -> NativeReplyReceipt? {
        confirmedReceipts[key]
    }
}

private struct GitHubCreateCommentRequestBody: Encodable, Sendable {
    let body: String
}

private struct GitHubCreatedCommentDTO: Decodable, Sendable {
    let id: Int64
    let createdAt: Date
    let htmlURL: String?

    enum CodingKeys: String, CodingKey {
        case id
        case createdAt = "created_at"
        case htmlURL = "html_url"
    }
}

/// Strictly opt-in human-UI native reply connector for GitHub Issues and Pull Request threads (#347).
///
/// Security & durability invariants:
/// - Issues ONLY `POST /repos/{owner}/{repo}/issues/{number}/comments` (zero other write verbs).
/// - Authenticates via Bearer token fetched on demand from `TokenStoreProtocol` (never cached or logged).
/// - Guarantees client-side idempotency per `clientIdempotencyKey` (in-flight coalescing + confirmed receipt cache).
/// - Emits strictly non-PII `ConnectorError` values (never includes tokens, handles, bodies, or raw HTTP payloads).
/// - Provides privacy-safe GitHub web handoff fallback via `HandoffReplyProvider` (never embeds draft text in URLs).
public final class GitHubReplyConnector: NativeReplyConnector, HandoffReplyProvider, Sendable {
    public static let providerIdentifier = "github"
    public static let appIdentifier = "GitHub"

    public let providerID: String = GitHubReplyConnector.providerIdentifier
    public let displayName: String = "GitHub"
    public let sourceTier: ArchiveSourceTier = .officialAPI
    public let capabilities: Set<ConnectorCapability> = [.nativeReply, .handoffReply]
    public let supportsHandoffReply: Bool = true

    public let apiBaseURL: URL
    private let tokenStore: TokenStoreProtocol
    private let session: URLSession
    private let nowProvider: @Sendable () -> Date
    private let idempotencyCoordinator = GitHubReplyIdempotencyCoordinator()

    public init(
        tokenStore: TokenStoreProtocol,
        session: URLSession = .shared,
        apiBaseURL: URL = GitHubAPIClient.defaultAPIBaseURL,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.tokenStore = tokenStore
        self.session = session
        self.apiBaseURL = apiBaseURL
        self.nowProvider = nowProvider
    }

    // MARK: - NativeReplyConnector

    /// Sends a single comment to a GitHub issue or pull request thread via
    /// `POST /repos/{owner}/{repo}/issues/{number}/comments`.
    public func sendReply(_ draft: NativeReplyDraft) async throws -> NativeReplyReceipt {
        let trimmedBody = draft.bodyPlain.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBody.isEmpty else {
            throw ConnectorError(code: .invalidResponse, context: "github_reply_empty_body")
        }

        let trimmedKey = draft.clientIdempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw ConnectorError(code: .invalidResponse, context: "github_reply_empty_idempotency_key")
        }

        let trimmedAccountID = draft.accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAccountID.isEmpty else {
            throw ConnectorError(code: .tokenMissing, context: "github_reply_token_missing")
        }

        guard let reference = GitHubThreadReference.parse(draft.providerThreadID) else {
            throw ConnectorError(code: .invalidResponse, context: "github_reply_invalid_thread_id")
        }

        return try await idempotencyCoordinator.execute(key: trimmedKey) { [self] in
            let token = try loadToken(forAccountID: trimmedAccountID)
            let endpoint = try commentsEndpointURL(for: reference)
            let request = try makePOSTRequest(url: endpoint, token: token, bodyPlain: draft.bodyPlain)
            let (data, response) = try await performPOST(request)
            try validateHTTPStatus(response)

            guard let decoded = try? GitHubJSONDecoder.make().decode(GitHubCreatedCommentDTO.self, from: data),
                  decoded.id > 0 else {
                throw ConnectorError(
                    code: .invalidResponse,
                    httpStatus: response.statusCode,
                    context: "github_reply_invalid_response"
                )
            }

            let sanitizedWebURL = decoded.htmlURL
                .flatMap(URL.init(string:))
                .flatMap { DeepLinkCatalog.sanitizeWebURL($0) }

            return NativeReplyReceipt(
                providerMessageID: "comment:\(decoded.id)",
                sentAt: decoded.createdAt,
                webURL: sanitizedWebURL
            )
        }
    }

    /// Labeled overload forwarding to `sendReply(_:)` for caller ergonomics.
    public func sendReply(draft: NativeReplyDraft) async throws -> NativeReplyReceipt {
        try await sendReply(draft)
    }

    /// Returns a previously confirmed receipt cached in-memory for `clientIdempotencyKey`, if any.
    public func cachedReceipt(forIdempotencyKey key: String) async -> NativeReplyReceipt? {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return nil }
        return await idempotencyCoordinator.cachedReceipt(forKey: trimmedKey)
    }

    // MARK: - Outbox-Integrated Helpers

    /// Performs an optimistic write -> network send -> confirm/fail lifecycle against `ArchiveStore`.
    ///
    /// - Inserts an optimistic `.sending` message and `reply_outbox` row before issuing the network request.
    /// - If the reply was already confirmed in `ArchiveStore` for the same `clientIdempotencyKey`, returns it
    ///   without issuing another HTTP request.
    /// - On success: confirms the message as `.synced` with the server `providerMessageID` and removes the outbox row.
    /// - On failure: marks the message `.failed`, increments `retryCount`, stores the non-PII `ConnectorErrorCode`,
    ///   and rethrows the error.
    public func sendReplyWithOutbox(
        draft: NativeReplyDraft,
        store: ArchiveStore,
        senderHandle: String,
        now: Date? = nil
    ) async throws -> ArchiveMessage {
        let trimmedBody = draft.bodyPlain.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBody.isEmpty else {
            throw ConnectorError(code: .invalidResponse, context: "github_reply_empty_body")
        }
        let trimmedKey = draft.clientIdempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw ConnectorError(code: .invalidResponse, context: "github_reply_empty_idempotency_key")
        }
        guard GitHubThreadReference.parse(draft.providerThreadID) != nil else {
            throw ConnectorError(code: .invalidResponse, context: "github_reply_invalid_thread_id")
        }

        let timestamp = now ?? nowProvider()
        let optimistic = try store.insertOptimisticReply(
            conversationID: draft.conversationID,
            accountID: draft.accountID,
            providerID: providerID,
            senderHandle: senderHandle,
            bodyPlain: draft.bodyPlain,
            clientIdempotencyKey: trimmedKey,
            sentAt: timestamp
        )

        if optimistic.message.sendState == .synced {
            return optimistic.message
        }

        if optimistic.message.sendState == .failed {
            _ = try store.prepareReplyRetry(clientIdempotencyKey: trimmedKey, retriedAt: timestamp)
        }

        do {
            let receipt = try await sendReply(draft)
            return try store.confirmSentReply(
                clientIdempotencyKey: trimmedKey,
                providerMessageID: receipt.providerMessageID,
                sentAt: receipt.sentAt
            )
        } catch {
            let errorCode = (error as? ConnectorError)?.code ?? .unknown
            _ = try? store.markReplyFailed(
                clientIdempotencyKey: trimmedKey,
                errorCode: errorCode,
                failedAt: now ?? nowProvider()
            )
            throw error
        }
    }

    /// Retries a previously failed outbox entry while preserving its exact `clientIdempotencyKey` and
    /// `messageID` so retries never create duplicate rows in `archive_messages`.
    public func retryReplyWithOutbox(
        clientIdempotencyKey: String,
        accountID: String? = nil,
        providerThreadID: String? = nil,
        store: ArchiveStore,
        now: Date? = nil
    ) async throws -> ArchiveMessage {
        let trimmedKey = clientIdempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw ConnectorError(code: .invalidResponse, context: "github_reply_empty_idempotency_key")
        }

        guard try store.outboxEntry(clientIdempotencyKey: trimmedKey) != nil else {
            throw ConnectorError(code: .invalidResponse, context: "github_reply_outbox_missing")
        }

        let timestamp = now ?? nowProvider()
        let record = try store.prepareReplyRetry(clientIdempotencyKey: trimmedKey, retriedAt: timestamp)

        let conversation = try store.thread(forConversationID: record.outboxEntry.conversationID, maxMessages: 1)?.conversation

        let explicitAccountID = accountID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedAccountID = (explicitAccountID?.isEmpty == false ? explicitAccountID : nil)
            ?? record.outboxEntry.accountID
            ?? conversation?.accountID

        guard let effectiveAccountID = resolvedAccountID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !effectiveAccountID.isEmpty else {
            let error = ConnectorError(code: .tokenMissing, context: "github_reply_token_missing")
            _ = try? store.markReplyFailed(
                clientIdempotencyKey: trimmedKey,
                errorCode: error.code,
                failedAt: now ?? nowProvider()
            )
            throw error
        }

        let explicitThreadID = providerThreadID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedThreadID = (explicitThreadID?.isEmpty == false ? explicitThreadID : nil)
            ?? conversation?.providerThreadID

        guard let effectiveThreadID = resolvedThreadID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !effectiveThreadID.isEmpty else {
            let error = ConnectorError(code: .invalidResponse, context: "github_reply_invalid_thread_id")
            _ = try? store.markReplyFailed(
                clientIdempotencyKey: trimmedKey,
                errorCode: error.code,
                failedAt: now ?? nowProvider()
            )
            throw error
        }

        let draft = NativeReplyDraft(
            accountID: effectiveAccountID,
            conversationID: record.outboxEntry.conversationID,
            providerThreadID: effectiveThreadID,
            bodyPlain: record.message.bodyPlain,
            clientIdempotencyKey: trimmedKey
        )

        do {
            let receipt = try await sendReply(draft)
            return try store.confirmSentReply(
                clientIdempotencyKey: trimmedKey,
                providerMessageID: receipt.providerMessageID,
                sentAt: receipt.sentAt
            )
        } catch {
            let errorCode = (error as? ConnectorError)?.code ?? .unknown
            _ = try? store.markReplyFailed(
                clientIdempotencyKey: trimmedKey,
                errorCode: errorCode,
                failedAt: now ?? nowProvider()
            )
            throw error
        }
    }

    // MARK: - HandoffReplyProvider

    /// Returns a privacy-safe GitHub web handoff target for fallback when the user lacks write scopes or is offline.
    /// Security invariant: `draftText` is never embedded in the returned URLs (`requiresClipboardHandoff == true`).
    public func draftHandoffTarget(
        conversation: ArchiveConversation,
        draftText: String?
    ) -> HandoffReplyTarget? {
        _ = draftText
        let hasExactThread = GitHubThreadReference.parse(conversation.providerThreadID)?.htmlURL != nil
        let urls = DeepLinkCatalog.gitHubURLs(providerThreadID: conversation.providerThreadID)
        return HandoffReplyTarget(
            providerID: providerID,
            destinationURL: urls.primary,
            fallbackURL: urls.fallback,
            supportsPrefilledDraft: false,
            requiresClipboardHandoff: true,
            displayLabel: "Open in GitHub",
            precision: hasExactThread ? .exactConversation : .appInbox
        )
    }

    // MARK: - Private Transport & Error Mapping

    private func loadToken(forAccountID accountID: String) throws -> String {
        let loaded: String?
        do {
            loaded = try tokenStore.loadToken(forAccountID: accountID)
        } catch {
            throw ConnectorError(code: .storageError, context: "github_reply_token_load")
        }
        guard let token = loaded?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty else {
            throw ConnectorError(code: .tokenMissing, context: "github_reply_token_missing")
        }
        return token
    }

    private func commentsEndpointURL(for reference: GitHubThreadReference) throws -> URL {
        let cleanOwner = reference.owner.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRepo = reference.repo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanOwner.isEmpty,
              !cleanRepo.isEmpty,
              cleanOwner != ".", cleanOwner != "..",
              cleanRepo != ".", cleanRepo != "..",
              !cleanOwner.contains("/"), !cleanRepo.contains("/"),
              reference.number > 0 else {
            throw ConnectorError(code: .invalidResponse, context: "github_reply_invalid_thread_id")
        }

        return apiBaseURL
            .appendingPathComponent("repos")
            .appendingPathComponent(cleanOwner)
            .appendingPathComponent(cleanRepo)
            .appendingPathComponent("issues")
            .appendingPathComponent("\(reference.number)")
            .appendingPathComponent("comments")
    }

    private func makePOSTRequest(url: URL, token: String, bodyPlain: String) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue(GitHubAPIClient.apiVersionHeaderValue, forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Notifdex", forHTTPHeaderField: "User-Agent")

        let encoder = JSONEncoder()
        guard let payloadData = try? encoder.encode(GitHubCreateCommentRequestBody(body: bodyPlain)) else {
            throw ConnectorError(code: .invalidResponse, context: "github_reply_encode_failed")
        }
        request.httpBody = payloadData
        return request
    }

    private func performPOST(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard request.httpMethod == "POST" else {
            throw ConnectorError(code: .unsupportedCapability, context: "github_reply_method_violation")
        }
        do {
            let (data, rawResponse) = try await session.data(for: request)
            guard let httpResponse = rawResponse as? HTTPURLResponse else {
                throw ConnectorError(code: .invalidResponse, context: "github_reply_non_http_response")
            }
            return (data, httpResponse)
        } catch let error as ConnectorError {
            throw error
        } catch let urlError as URLError {
            switch urlError.code {
            case .cancelled:
                throw ConnectorError(code: .cancelled, context: "github_reply_cancelled")
            case .timedOut:
                throw ConnectorError(code: .timeout, context: "github_reply_timeout")
            default:
                throw ConnectorError(code: .networkUnavailable, context: "github_reply_network_unavailable")
            }
        } catch {
            if Task.isCancelled {
                throw ConnectorError(code: .cancelled, context: "github_reply_cancelled")
            }
            throw ConnectorError(code: .networkUnavailable, context: "github_reply_network_unavailable")
        }
    }

    private func validateHTTPStatus(_ response: HTTPURLResponse) throws {
        let status = response.statusCode
        guard !(200...299).contains(status) else { return }

        switch status {
        case 401:
            throw ConnectorError(
                code: .unauthorized,
                httpStatus: status,
                context: "github_reply_unauthorized"
            )
        case 403:
            let remaining = GitHubAPIClient.headerValue(response, named: "X-RateLimit-Remaining")?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let explicitRetryAfter = parseExplicitRetryAfterHeader(response)
            if remaining == "0" || explicitRetryAfter != nil {
                throw ConnectorError(
                    code: .rateLimited,
                    httpStatus: status,
                    retryAfterSeconds: explicitRetryAfter ?? parseRateLimitResetDelta(response),
                    context: "github_reply_rate_limited"
                )
            }
            // Non-rate-limited 403 indicates token lacks `repo` / `public_repo` comment write scope.
            throw ConnectorError(
                code: .forbidden,
                httpStatus: status,
                context: "github_reply_scope_required"
            )
        case 429:
            let retryAfter = parseExplicitRetryAfterHeader(response) ?? parseRateLimitResetDelta(response)
            throw ConnectorError(
                code: .rateLimited,
                httpStatus: status,
                retryAfterSeconds: retryAfter,
                context: "github_reply_rate_limited"
            )
        case 500...599:
            throw ConnectorError(
                code: .serverError,
                httpStatus: status,
                context: "github_reply_server_error"
            )
        default:
            throw ConnectorError(
                code: .invalidResponse,
                httpStatus: status,
                context: "github_reply_http_error"
            )
        }
    }

    private func parseExplicitRetryAfterHeader(_ response: HTTPURLResponse) -> TimeInterval? {
        guard let retryHeader = GitHubAPIClient.headerValue(response, named: "Retry-After")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !retryHeader.isEmpty else {
            return nil
        }
        if let seconds = Double(retryHeader), seconds >= 0 {
            return seconds
        }
        if let httpDate = Self.parseHTTPDate(retryHeader) {
            return max(0, httpDate.timeIntervalSince(nowProvider()))
        }
        return nil
    }

    private func parseRateLimitResetDelta(_ response: HTTPURLResponse) -> TimeInterval? {
        guard let resetHeader = GitHubAPIClient.headerValue(response, named: "X-RateLimit-Reset")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              let resetEpoch = Double(resetHeader) else {
            return nil
        }
        return max(0, resetEpoch - nowProvider().timeIntervalSince1970)
    }

    private static func parseHTTPDate(_ value: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: value)
    }
}
