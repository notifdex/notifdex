import Foundation
import NotifdexArchive
import NotifdexConnectors
import NotifdexCore
import UIKit

/// Structured outcome for an optimistic native API reply attempt (#347).
public enum NativeReplySendOutcome: Equatable, Sendable {
    case sent(message: ArchiveMessage, receipt: NativeReplyReceipt)
    case failed(outboxEntry: ReplyOutboxEntry, errorCode: ConnectorErrorCode)
}

/// Non-PII user-facing error copy and provider display names for reply composers.
public enum ReplyErrorPresentation {
    public static func providerDisplayName(for providerID: String) -> String {
        switch providerID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "github":
            return "GitHub"
        case "whatsapp":
            return "WhatsApp"
        case "linkedin":
            return "LinkedIn"
        case "instagram":
            return "Instagram"
        case "wechat", "weixin":
            return "WeChat"
        case "x", "twitter":
            return "X"
        case "messages", "imessage", "sms":
            return "Messages"
        case "mail", "email", "gmail":
            return "Mail"
        default:
            let trimmed = providerID.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "App" : trimmed.capitalized
        }
    }

    public static func copyAndOpenLabel(for target: HandoffReplyTarget) -> String {
        let label = target.displayLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if label.lowercased().hasPrefix("copy & ") {
            return label
        }
        if label.lowercased().hasPrefix("open in ") {
            return "Copy & \(label)"
        }
        if !label.isEmpty {
            return target.requiresClipboardHandoff ? "Copy & \(label)" : label
        }
        return "Copy & Open in \(providerDisplayName(for: target.providerID))"
    }

    public static func userMessage(
        for code: ConnectorErrorCode,
        providerDisplayName: String
    ) -> String {
        switch code {
        case .forbidden:
            return "\(providerDisplayName) denied reply permission (HTTP 403). Your token may be missing write scope — use Copy & Open in \(providerDisplayName) instead."
        case .unauthorized, .tokenMissing, .tokenExpired:
            return "\(providerDisplayName) rejected the stored credential. Reconnect your account in Settings or use Copy & Open."
        case .rateLimited, .deviceAuthSlowDown:
            return "\(providerDisplayName) rate limit reached. Wait a moment and tap Retry."
        case .networkUnavailable, .timeout:
            return "Could not reach \(providerDisplayName). Check your connection and tap Retry."
        case .serverError, .invalidResponse:
            return "\(providerDisplayName) returned an unexpected response. Tap Retry or use Copy & Open."
        case .storageError:
            return "Local archive storage could not be updated. Tap Retry."
        case .unsupportedCapability:
            return "Native replies are not enabled for \(providerDisplayName). Use Copy & Open instead."
        case .cancelled:
            return "Reply sending was cancelled. Tap Retry when ready."
        case .deviceAuthPending, .deviceAuthExpired, .deviceAuthDenied, .unknown:
            return "Could not send reply via \(providerDisplayName). Tap Retry or use Copy & Open."
        }
    }
}

/// Opens deep-link URLs on explicit user tap with automatic fallback when the primary app scheme fails.
public enum IOSDeepLinkLauncher {
    @MainActor
    public static func open(
        primary: URL,
        fallback: URL?,
        completion: (@MainActor (Bool) -> Void)? = nil
    ) {
        UIApplication.shared.open(primary, options: [:]) { opened in
            if opened {
                completion?(true)
            } else if let fallback, fallback != primary {
                UIApplication.shared.open(fallback, options: [:]) { fallbackOpened in
                    completion?(fallbackOpened)
                }
            } else {
                completion?(false)
            }
        }
    }
}

/// Lazy, off-main-actor reply, handoff, on-device drafting, and writing-style coordinator backed by `ArchiveStore`.
///
/// Cold-launch invariant: zero SQLite I/O occurs during `init`. All database access runs on a
/// private background queue with static reverse-DNS labeling (`com.notifdex.ios.archive.reply.db`).
public final class ArchiveReplyCoordinator: @unchecked Sendable {
    public let changeBus: StoreChangeBus

    private let sharedRepository: ArchiveRepository?
    private let storeFactory: (@Sendable () throws -> ArchiveStore)?
    private let dbQueue: DispatchQueue?
    private let stateLock = NSLock()
    private var openedStore: ArchiveStore?
    private var nativeProvidersByID: [String: any NativeReplyConnector]
    private var handoffProvidersByID: [String: any HandoffReplyProvider]
    private var draftEngine: ReplyDraftEngine

    public var isStoreOpened: Bool {
        if let sharedRepository {
            return sharedRepository.isStoreOpened
        }
        return stateLock.withLock { openedStore != nil }
    }

    /// Shares `archiveRepository`'s single lazy `ArchiveStore` and background `dbQueue` without opening a second handle.
    public init(
        archiveRepository: ArchiveRepository,
        nativeProviders: [String: any NativeReplyConnector] = [:],
        handoffProviders: [String: any HandoffReplyProvider] = [:],
        draftEngine: ReplyDraftEngine = ReplyDraftEngine.makeOnDeviceGroundedEngine()
    ) {
        self.sharedRepository = archiveRepository
        self.storeFactory = nil
        self.dbQueue = nil
        self.changeBus = archiveRepository.changeBus
        self.nativeProvidersByID = Self.normalizeProviderMap(nativeProviders)
        self.handoffProvidersByID = Self.normalizeProviderMap(handoffProviders)
        self.draftEngine = draftEngine
    }

    public init(
        databaseURL: URL,
        changeBus: StoreChangeBus,
        nativeProviders: [String: any NativeReplyConnector] = [:],
        handoffProviders: [String: any HandoffReplyProvider] = [:],
        draftEngine: ReplyDraftEngine = ReplyDraftEngine.makeOnDeviceGroundedEngine()
    ) {
        self.sharedRepository = nil
        self.storeFactory = {
            let parent = databaseURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            return try ArchiveStore(databaseURL: databaseURL)
        }
        self.dbQueue = DispatchQueue(
            label: "com.notifdex.ios.archive.reply.db",
            qos: .userInitiated,
            attributes: .concurrent
        )
        self.changeBus = changeBus
        self.nativeProvidersByID = Self.normalizeProviderMap(nativeProviders)
        self.handoffProvidersByID = Self.normalizeProviderMap(handoffProviders)
        self.draftEngine = draftEngine
    }

    public init(
        storeFactory: @escaping @Sendable () throws -> ArchiveStore,
        changeBus: StoreChangeBus,
        nativeProviders: [String: any NativeReplyConnector] = [:],
        handoffProviders: [String: any HandoffReplyProvider] = [:],
        draftEngine: ReplyDraftEngine = ReplyDraftEngine.makeOnDeviceGroundedEngine()
    ) {
        self.sharedRepository = nil
        self.storeFactory = storeFactory
        self.dbQueue = DispatchQueue(
            label: "com.notifdex.ios.archive.reply.db",
            qos: .userInitiated,
            attributes: .concurrent
        )
        self.changeBus = changeBus
        self.nativeProvidersByID = Self.normalizeProviderMap(nativeProviders)
        self.handoffProvidersByID = Self.normalizeProviderMap(handoffProviders)
        self.draftEngine = draftEngine
    }

    public func registerNativeConnector(_ connector: any NativeReplyConnector) {
        let key = ArchiveHandleNormalizer.normalize(connector.providerID)
        guard !key.isEmpty else { return }
        stateLock.withLock { nativeProvidersByID[key] = connector }
    }

    public func registerHandoffProvider(_ provider: any HandoffReplyProvider) {
        let key = ArchiveHandleNormalizer.normalize(provider.providerID)
        guard !key.isEmpty else { return }
        stateLock.withLock { handoffProvidersByID[key] = provider }
    }

    public func setDraftEngine(_ engine: ReplyDraftEngine) {
        stateLock.withLock { draftEngine = engine }
    }

    public func nativeConnector(for providerID: String) -> (any NativeReplyConnector)? {
        let key = ArchiveHandleNormalizer.normalize(providerID)
        return stateLock.withLock { nativeProvidersByID[key] }
    }

    public func closeStore() {
        if let sharedRepository {
            sharedRepository.closeStore()
            return
        }
        let store: ArchiveStore? = stateLock.withLock {
            defer { openedStore = nil }
            return openedStore
        }
        store?.close()
    }

    // MARK: - Route Resolution

    public func connectedAccounts(providerID: String? = nil) async throws -> [ConnectorAccount] {
        try await performStoreRead { store in
            try store.listAccounts(providerID: providerID)
        }
    }

    public func resolveReplyRoutePlan(
        appID: String,
        conversation: ArchiveConversation? = nil,
        personHandles: [ContactChannelHandle] = [],
        preferredChannel: CommunicationChannel? = nil,
        threadWebURL: URL? = nil,
        nativeProviders: [String: any NativeReplyConnector]? = nil,
        handoffProviders: [String: any HandoffReplyProvider]? = nil
    ) async throws -> ReplyRoutePlan {
        let accounts = try await connectedAccounts()
        let (resolvedNative, resolvedHandoff): (
            [String: any NativeReplyConnector],
            [String: any HandoffReplyProvider]
        ) = stateLock.withLock {
            (
                nativeProviders.map(Self.normalizeProviderMap) ?? nativeProvidersByID,
                handoffProviders.map(Self.normalizeProviderMap) ?? handoffProvidersByID
            )
        }
        let router = ReplyRouter(
            nativeProviders: resolvedNative,
            handoffProviders: resolvedHandoff
        )
        return router.resolve(
            appID: appID,
            conversation: conversation,
            connectedAccounts: accounts,
            personHandles: personHandles,
            preferredChannel: preferredChannel,
            threadWebURL: threadWebURL
        )
    }

    // MARK: - Optimistic Native Reply & Idempotent Retry

    public func sendNativeReply(
        draft: NativeReplyDraft,
        senderHandle: String = "self",
        connector: any NativeReplyConnector
    ) async throws -> NativeReplySendOutcome {
        _ = try await performStoreWrite { store in
            try store.insertOptimisticReply(
                conversationID: draft.conversationID,
                accountID: draft.accountID,
                providerID: connector.providerID,
                senderHandle: senderHandle,
                bodyPlain: draft.bodyPlain,
                clientIdempotencyKey: draft.clientIdempotencyKey
            )
        }
        changeBus.publish([.archive])

        do {
            let receipt = try await connector.sendReply(draft)
            let confirmed = try await performStoreWrite { store in
                try store.confirmSentReply(
                    clientIdempotencyKey: draft.clientIdempotencyKey,
                    providerMessageID: receipt.providerMessageID,
                    sentAt: receipt.sentAt
                )
            }
            changeBus.publish([.archive])
            return .sent(message: confirmed, receipt: receipt)
        } catch {
            let errorCode = Self.classifyErrorCode(error)
            let failedEntry = try await performStoreWrite { store in
                try store.markReplyFailed(
                    clientIdempotencyKey: draft.clientIdempotencyKey,
                    errorCode: errorCode
                )
            }
            changeBus.publish([.archive])
            return .failed(outboxEntry: failedEntry, errorCode: errorCode)
        }
    }

    public func sendNativeReply(
        draft: NativeReplyDraft,
        providerID: String,
        senderHandle: String = "self"
    ) async throws -> NativeReplySendOutcome {
        guard let connector = nativeConnector(for: providerID) else {
            throw ConnectorError(code: .unsupportedCapability, context: "native_reply_connector_missing")
        }
        return try await sendNativeReply(draft: draft, senderHandle: senderHandle, connector: connector)
    }

    public func retryFailedReply(
        clientIdempotencyKey: String,
        accountID: String,
        providerThreadID: String,
        connector: any NativeReplyConnector
    ) async throws -> NativeReplySendOutcome {
        let prepared = try await performStoreWrite { store in
            try store.prepareReplyRetry(clientIdempotencyKey: clientIdempotencyKey)
        }
        changeBus.publish([.archive])

        let retryDraft = NativeReplyDraft(
            accountID: accountID,
            conversationID: prepared.message.conversationID,
            providerThreadID: providerThreadID,
            bodyPlain: prepared.message.bodyPlain,
            clientIdempotencyKey: prepared.outboxEntry.clientIdempotencyKey
        )

        do {
            let receipt = try await connector.sendReply(retryDraft)
            let confirmed = try await performStoreWrite { store in
                try store.confirmSentReply(
                    clientIdempotencyKey: prepared.outboxEntry.clientIdempotencyKey,
                    providerMessageID: receipt.providerMessageID,
                    sentAt: receipt.sentAt
                )
            }
            changeBus.publish([.archive])
            return .sent(message: confirmed, receipt: receipt)
        } catch {
            let errorCode = Self.classifyErrorCode(error)
            let failedEntry = try await performStoreWrite { store in
                try store.markReplyFailed(
                    clientIdempotencyKey: prepared.outboxEntry.clientIdempotencyKey,
                    errorCode: errorCode
                )
            }
            changeBus.publish([.archive])
            return .failed(outboxEntry: failedEntry, errorCode: errorCode)
        }
    }

    public func retryFailedReply(
        clientIdempotencyKey: String,
        accountID: String,
        providerID: String,
        providerThreadID: String
    ) async throws -> NativeReplySendOutcome {
        guard let connector = nativeConnector(for: providerID) else {
            throw ConnectorError(code: .unsupportedCapability, context: "native_reply_connector_missing")
        }
        return try await retryFailedReply(
            clientIdempotencyKey: clientIdempotencyKey,
            accountID: accountID,
            providerThreadID: providerThreadID,
            connector: connector
        )
    }

    // MARK: - Handoff Journaling

    @discardableResult
    public func recordHandoffReply(
        conversationID: String,
        accountID: String? = nil,
        appID: String,
        providerThreadID: String? = nil,
        subject: String = "",
        senderHandle: String = "self",
        bodyPlain: String,
        sourceTier: ArchiveSourceTier = .notificationObserved,
        sentAt: Date = Date(),
        observationID: Int64? = nil,
        participants: [ArchiveParticipant] = []
    ) async throws -> ArchiveMessage {
        let message = try await performStoreWrite { store in
            try store.recordHandoffReply(
                conversationID: conversationID,
                accountID: accountID,
                appID: appID,
                providerThreadID: providerThreadID,
                subject: subject,
                senderHandle: senderHandle,
                bodyPlain: bodyPlain,
                sourceTier: sourceTier,
                sentAt: sentAt,
                observationID: observationID,
                participants: participants
            )
        }
        changeBus.publish([.archive])
        return message
    }

    // MARK: - On-Device Reply Drafting

    public func generateReplyDrafts(
        context: ReplyDraftContext,
        engine: ReplyDraftEngine? = nil
    ) async throws -> ReplyDraftResult {
        let resolvedEngine = engine ?? stateLock.withLock { draftEngine }
        return try await Task.detached(priority: .userInitiated) {
            try await resolvedEngine.generateDrafts(context: context)
        }.value
    }

    /// Assembles bounded archive thread history, saved writing-style profiles, and
    /// `<<<UNTRUSTED_ARCHIVE_CONTENT>>>`-isolated prompt framing via `DraftContextAssembler`,
    /// then runs on-device draft synthesis off-main-actor with zero cloud egress.
    public func generateGroundedReplyDrafts(
        request: DraftAssemblyRequest,
        engine: ReplyDraftEngine? = nil
    ) async throws -> ReplyDraftResult {
        let assembled = try await performStoreRead { store in
            try DraftContextAssembler(store: store).assemble(request: request)
        }
        return try await generateReplyDrafts(context: assembled, engine: engine)
    }

    /// Loads saved global and optional person writing-style overrides, grounds in bounded archive
    /// history with `<<<UNTRUSTED_ARCHIVE_CONTENT>>>` framing via `DraftContextAssembler`, and runs
    /// on-device draft synthesis.
    public func generateStyledReplyDrafts(
        baseContext: ReplyDraftContext,
        conversationID: String? = nil,
        observationID: Int64? = nil,
        personID: String? = nil,
        engine: ReplyDraftEngine? = nil
    ) async throws -> ReplyDraftResult {
        let (_, result) = try await assembleAndGenerateStyledReplyDrafts(
            baseContext: baseContext,
            conversationID: conversationID,
            observationID: observationID,
            personID: personID,
            engine: engine
        )
        return result
    }

    /// Assembles the grounded `ReplyDraftContext` (with deterministic `provenance`) and generates
    /// on-device reply drafts in one step so callers such as `ForYouScreen` can surface exact provenance captions.
    public func assembleAndGenerateStyledReplyDrafts(
        baseContext: ReplyDraftContext,
        conversationID: String? = nil,
        observationID: Int64? = nil,
        personID: String? = nil,
        engine: ReplyDraftEngine? = nil
    ) async throws -> (context: ReplyDraftContext, result: ReplyDraftResult) {
        let request = DraftAssemblyRequest(
            appID: baseContext.appID,
            conversationID: conversationID,
            observationID: observationID,
            personID: personID,
            conversationSubject: baseContext.conversationSubject,
            notificationTitle: baseContext.notificationTitle,
            notificationBody: baseContext.notificationBody,
            senderDisplayName: baseContext.senderDisplayName,
            senderHandle: baseContext.senderHandle,
            personNotes: baseContext.personNotes
        )

        let assembled: ReplyDraftContext = try await performStoreRead { store in
            let storedGlobal = try store.writingStyleProfile(scopeKey: WritingStyleProfile.globalScopeKey)?.styleNotes
            let storedPerson: String?
            if let personID, !personID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                storedPerson = try store.writingStyleProfile(
                    scopeKey: WritingStyleProfile.personScopeKey(personID: personID)
                )?.styleNotes
            } else {
                storedPerson = nil
            }

            let resolvedGlobal = (baseContext.globalStyleNotes?.isEmpty == false)
                ? baseContext.globalStyleNotes
                : storedGlobal
            let resolvedPerson = (baseContext.personStyleNotes?.isEmpty == false)
                ? baseContext.personStyleNotes
                : storedPerson

            if conversationID != nil || observationID != nil {
                let grounded = try DraftContextAssembler(store: store).assemble(request: request)
                let mergedMessages = grounded.recentMessages.isEmpty
                    ? baseContext.recentMessages
                    : grounded.recentMessages
                if grounded.globalStyleNotes == resolvedGlobal
                    && grounded.personStyleNotes == resolvedPerson
                    && grounded.recentMessages == mergedMessages {
                    return grounded
                }
                return DraftContextAssembler.assemble(
                    request: request,
                    conversationSubject: grounded.conversationSubject ?? baseContext.conversationSubject,
                    recentMessages: mergedMessages,
                    globalStyleNotes: resolvedGlobal,
                    personStyleNotes: resolvedPerson
                )
            }

            return DraftContextAssembler.assemble(
                request: request,
                conversationSubject: baseContext.conversationSubject,
                recentMessages: baseContext.recentMessages,
                globalStyleNotes: resolvedGlobal,
                personStyleNotes: resolvedPerson
            )
        }
        let result = try await generateReplyDrafts(context: assembled, engine: engine)
        return (assembled, result)
    }

    // MARK: - Writing Style Profiles & Outbox Queries

    public func writingStyleProfile(scopeKey: String) async throws -> WritingStyleProfile? {
        try await performStoreRead { store in
            try store.writingStyleProfile(scopeKey: scopeKey)
        }
    }

    @discardableResult
    public func saveWritingStyleProfile(
        scopeKey: String,
        styleNotes: String
    ) async throws -> WritingStyleProfile {
        let trimmedNotes = styleNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        let profile = WritingStyleProfile(
            scopeKey: scopeKey,
            styleNotes: trimmedNotes,
            updatedAt: Date()
        )
        try await performStoreWrite { store in
            try store.upsertWritingStyleProfile(profile)
        }
        changeBus.publish([.archive])
        return profile
    }

    public func deleteWritingStyleProfile(scopeKey: String) async throws {
        try await performStoreWrite { store in
            try store.deleteWritingStyleProfile(scopeKey: scopeKey)
        }
        changeBus.publish([.archive])
    }

    public func pendingOutboxEntries(conversationID: String) async throws -> [ReplyOutboxEntry] {
        try await performStoreRead { store in
            try store.outboxEntries(conversationID: conversationID)
        }
    }

    // MARK: - Private Helpers

    private func resolveStore() throws -> ArchiveStore {
        try stateLock.withLock {
            if let openedStore {
                return openedStore
            }
            guard let storeFactory else {
                throw ArchiveDatabaseError.databaseClosed
            }
            let created = try storeFactory()
            openedStore = created
            return created
        }
    }

    private func performStoreRead<T: Sendable>(
        _ block: @escaping @Sendable (ArchiveStore) throws -> T
    ) async throws -> T {
        if let sharedRepository {
            return try await sharedRepository.performStoreRead(block)
        }
        guard let dbQueue else {
            throw ArchiveDatabaseError.databaseClosed
        }
        return try await withCheckedThrowingContinuation { continuation in
            dbQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: ArchiveDatabaseError.databaseClosed)
                    return
                }
                do {
                    let store = try self.resolveStore()
                    continuation.resume(returning: try block(store))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func performStoreWrite<T: Sendable>(
        _ block: @escaping @Sendable (ArchiveStore) throws -> T
    ) async throws -> T {
        if let sharedRepository {
            return try await sharedRepository.performStoreWrite(block)
        }
        guard let dbQueue else {
            throw ArchiveDatabaseError.databaseClosed
        }
        return try await withCheckedThrowingContinuation { continuation in
            dbQueue.async(flags: .barrier) { [weak self] in
                guard let self else {
                    continuation.resume(throwing: ArchiveDatabaseError.databaseClosed)
                    return
                }
                do {
                    let store = try self.resolveStore()
                    continuation.resume(returning: try block(store))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func normalizeProviderMap<T>(_ map: [String: T]) -> [String: T] {
        var normalized: [String: T] = [:]
        for (key, value) in map {
            let cleanKey = ArchiveHandleNormalizer.normalize(key)
            if !cleanKey.isEmpty {
                normalized[cleanKey] = value
            }
        }
        return normalized
    }

    public static func classifyErrorCode(_ error: Error) -> ConnectorErrorCode {
        if let connectorError = error as? ConnectorError {
            return connectorError.code
        }
        if error is ArchiveDatabaseError {
            return .storageError
        }
        if error is CancellationError {
            return .cancelled
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut:
                return .timeout
            case .cancelled:
                return .cancelled
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .dataNotAllowed:
                return .networkUnavailable
            default:
                return .networkUnavailable
            }
        }
        return .unknown
    }
}

// MARK: - ArchiveRepository Convenience Forwarding

public extension ArchiveRepository {
    /// Resolves a capability-driven `ReplyRoutePlan` using this repository's locally connected accounts.
    func resolveReplyRoutePlan(
        appID: String,
        conversation: ArchiveConversation? = nil,
        personHandles: [ContactChannelHandle] = [],
        preferredChannel: CommunicationChannel? = nil,
        threadWebURL: URL? = nil,
        nativeProviders: [String: any NativeReplyConnector] = [:],
        handoffProviders: [String: any HandoffReplyProvider] = [:]
    ) async throws -> ReplyRoutePlan {
        let accounts = try await connectedAccounts()
        let router = ReplyRouter(
            nativeProviders: nativeProviders,
            handoffProviders: handoffProviders
        )
        return router.resolve(
            appID: appID,
            conversation: conversation,
            connectedAccounts: accounts,
            personHandles: personHandles,
            preferredChannel: preferredChannel,
            threadWebURL: threadWebURL
        )
    }

    /// Runs on-device reply draft synthesis off-main-actor with zero external network egress.
    func generateReplyDrafts(
        context: ReplyDraftContext,
        engine: ReplyDraftEngine = ReplyDraftEngine()
    ) async throws -> ReplyDraftResult {
        try await Task.detached(priority: .userInitiated) {
            try await engine.generateDrafts(context: context)
        }.value
    }

    func sendNativeReply(
        draft: NativeReplyDraft,
        senderHandle: String = "self",
        connector: any NativeReplyConnector,
        using replyCoordinator: ArchiveReplyCoordinator
    ) async throws -> NativeReplySendOutcome {
        try await replyCoordinator.sendNativeReply(
            draft: draft,
            senderHandle: senderHandle,
            connector: connector
        )
    }

    func retryFailedReply(
        clientIdempotencyKey: String,
        accountID: String,
        providerThreadID: String,
        connector: any NativeReplyConnector,
        using replyCoordinator: ArchiveReplyCoordinator
    ) async throws -> NativeReplySendOutcome {
        try await replyCoordinator.retryFailedReply(
            clientIdempotencyKey: clientIdempotencyKey,
            accountID: accountID,
            providerThreadID: providerThreadID,
            connector: connector
        )
    }

    @discardableResult
    func recordHandoffReply(
        conversationID: String,
        accountID: String? = nil,
        appID: String,
        providerThreadID: String? = nil,
        subject: String = "",
        senderHandle: String = "self",
        bodyPlain: String,
        observationID: Int64? = nil,
        participants: [ArchiveParticipant] = [],
        using replyCoordinator: ArchiveReplyCoordinator
    ) async throws -> ArchiveMessage {
        try await replyCoordinator.recordHandoffReply(
            conversationID: conversationID,
            accountID: accountID,
            appID: appID,
            providerThreadID: providerThreadID,
            subject: subject,
            senderHandle: senderHandle,
            bodyPlain: bodyPlain,
            observationID: observationID,
            participants: participants
        )
    }

    func writingStyleProfile(
        scopeKey: String,
        using replyCoordinator: ArchiveReplyCoordinator
    ) async throws -> WritingStyleProfile? {
        try await replyCoordinator.writingStyleProfile(scopeKey: scopeKey)
    }

    @discardableResult
    func saveWritingStyleProfile(
        scopeKey: String,
        styleNotes: String,
        using replyCoordinator: ArchiveReplyCoordinator
    ) async throws -> WritingStyleProfile {
        try await replyCoordinator.saveWritingStyleProfile(scopeKey: scopeKey, styleNotes: styleNotes)
    }

    func deleteWritingStyleProfile(
        scopeKey: String,
        using replyCoordinator: ArchiveReplyCoordinator
    ) async throws {
        try await replyCoordinator.deleteWritingStyleProfile(scopeKey: scopeKey)
    }

    func pendingOutboxEntries(
        conversationID: String,
        using replyCoordinator: ArchiveReplyCoordinator
    ) async throws -> [ReplyOutboxEntry] {
        try await replyCoordinator.pendingOutboxEntries(conversationID: conversationID)
    }
}
