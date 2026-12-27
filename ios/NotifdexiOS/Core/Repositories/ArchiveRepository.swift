import Foundation
import NotifdexArchive
import NotifdexConnectors
import NotifdexCore

/// Async, local-only Archive Plane repository backed by `ArchiveStore` (WAL SQLite).
///
/// Cold-launch invariant: `ArchiveStore` is opened LAZILY on the first async read/write on a
/// dedicated background queue. Constructing `ArchiveRepository` performs zero SQLite I/O.
/// Security invariant: connector credentials are written strictly to `TokenStoreProtocol`
/// (device-local Apple Keychain in production) and never stored in SQLite or `UserDefaults`.
public final class ArchiveRepository: @unchecked Sendable {
    public static let githubProviderID = "github"
    public static let defaultCursorScope = "default"

    public let changeBus: StoreChangeBus

    private let storeFactory: @Sendable () throws -> ArchiveStore
    private let tokenStore: any TokenStoreProtocol
    private let githubAuthClient: GitHubDeviceAuthClient
    private let dbQueue = DispatchQueue(
        label: "com.notifdex.ios.archive.db",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private let stateLock = NSLock()
    private var openedStore: ArchiveStore?
    private var connectorsByProvider: [String: any HistorySyncConnector]
    private var onSyncBatchReconcile: (@Sendable (HistorySyncBatch) async -> Void)?
    private var onExportImportReconcile: (@Sendable (OfficialExportImportSummary) async -> Void)?
    private var pendingDeviceCodes: [String: GitHubDeviceCodeResponse] = [:]

    /// Resolves the default local-only `archive.sqlite` path alongside `notifdex-core.db`.
    public static func defaultArchiveDatabaseURL(alongside coreDatabaseURL: URL) -> URL {
        coreDatabaseURL
            .deletingLastPathComponent()
            .appendingPathComponent("archive.sqlite")
    }

    /// Whether the underlying `ArchiveStore` has been lazily opened yet (useful for cold-launch checks).
    public var isStoreOpened: Bool {
        stateLock.withLock { openedStore != nil }
    }

    public init(
        databaseURL: URL,
        changeBus: StoreChangeBus,
        tokenStore: any TokenStoreProtocol = KeychainTokenStore(),
        githubAuthClient: GitHubDeviceAuthClient = GitHubDeviceAuthClient(),
        connectors: [String: any HistorySyncConnector] = [:],
        onSyncBatchReconcile: (@Sendable (HistorySyncBatch) async -> Void)? = nil
    ) {
        self.storeFactory = {
            let parent = databaseURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            return try ArchiveStore(databaseURL: databaseURL)
        }
        self.changeBus = changeBus
        self.tokenStore = tokenStore
        self.githubAuthClient = githubAuthClient
        self.connectorsByProvider = Self.normalizeConnectorMap(connectors)
        self.onSyncBatchReconcile = onSyncBatchReconcile
    }

    public init(
        storeFactory: @escaping @Sendable () throws -> ArchiveStore,
        changeBus: StoreChangeBus,
        tokenStore: any TokenStoreProtocol = KeychainTokenStore(),
        githubAuthClient: GitHubDeviceAuthClient = GitHubDeviceAuthClient(),
        connectors: [String: any HistorySyncConnector] = [:],
        onSyncBatchReconcile: (@Sendable (HistorySyncBatch) async -> Void)? = nil
    ) {
        self.storeFactory = storeFactory
        self.changeBus = changeBus
        self.tokenStore = tokenStore
        self.githubAuthClient = githubAuthClient
        self.connectorsByProvider = Self.normalizeConnectorMap(connectors)
        self.onSyncBatchReconcile = onSyncBatchReconcile
    }

    /// Registers or replaces a `HistorySyncConnector` for its normalized `providerID`.
    public func registerConnector(_ connector: any HistorySyncConnector) {
        let key = ArchiveHandleNormalizer.normalize(connector.providerID)
        guard !key.isEmpty else { return }
        stateLock.withLock {
            connectorsByProvider[key] = connector
        }
    }

    /// Installs or replaces the optional reconciliation hook invoked after each persisted sync batch.
    public func setReconcileHandler(_ handler: (@Sendable (HistorySyncBatch) async -> Void)?) {
        stateLock.withLock {
            onSyncBatchReconcile = handler
        }
    }

    /// Installs or replaces the optional read-only reconciliation hook invoked after an official export import succeeds.
    public func setExportImportReconcileHandler(
        _ handler: (@Sendable (OfficialExportImportSummary) async -> Void)?
    ) {
        stateLock.withLock {
            onExportImportReconcile = handler
        }
    }

    func runExportImportReconcileIfConfigured(summary: OfficialExportImportSummary) async {
        guard summary.conversationsImported > 0 || summary.messagesImported > 0 else { return }
        let hook: (@Sendable (OfficialExportImportSummary) async -> Void)? = stateLock.withLock {
            onExportImportReconcile
        }
        if let hook {
            await hook(summary)
        }
    }

    /// Closes the lazily opened `ArchiveStore` if present.
    public func closeStore() {
        let store: ArchiveStore? = stateLock.withLock {
            defer { openedStore = nil }
            return openedStore
        }
        store?.close()
    }

    /// Reconciles read-only observation descriptors against the local archive store without mutating observations.
    @discardableResult
    public func reconcileObservations(
        _ descriptors: [ArchiveObservationDescriptor],
        configuration: ArchiveReconcilerConfiguration = ArchiveReconcilerConfiguration()
    ) async throws -> [ObservationArchiveLink] {
        guard !descriptors.isEmpty else { return [] }
        return try await performStoreWrite { store in
            let reconciler = ArchiveReconciler(store: store, configuration: configuration)
            return try reconciler.reconcile(observations: descriptors)
        }
    }

    // MARK: - Handle Normalization Helpers

    /// Extracts deduplicated archive lookup handles from a person's saved `PersonIdentity` entries.
    public static func normalizedArchiveHandles(from identities: [PersonIdentity]) -> [String] {
        var result = Set<String>()
        for identity in identities {
            let trimmedIdentifier = identity.identifier.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedIdentifier.isEmpty else { continue }
            let normalizedProvider = canonicalProviderID(for: identity.platform)
            if !normalizedProvider.isEmpty {
                result.insert(ArchiveHandleNormalizer.normalize(provider: normalizedProvider, handle: trimmedIdentifier))
            }
            let rawNormalized = ArchiveHandleNormalizer.normalize(trimmedIdentifier)
            if !rawNormalized.isEmpty {
                result.insert(rawNormalized)
            }
        }
        return result.sorted()
    }

    /// Extracts deduplicated archive lookup handles from grouped `PersonChannelGroup` entries.
    public static func normalizedArchiveHandles(from channelGroups: [PersonChannelGroup]) -> [String] {
        let identities = channelGroups.flatMap { $0.handles.map(\.identity) }
        return normalizedArchiveHandles(from: identities)
    }

    /// Derives canonical `ArchiveParticipant` entries from a person's saved `ContactChannelHandle`s
    /// so closed-app handoff replies are attributed to the contact on People timelines.
    public static func handoffParticipants(
        conversationID: String,
        appID: String,
        personHandles: [ContactChannelHandle],
        displayName: String = ""
    ) -> [ArchiveParticipant] {
        guard !personHandles.isEmpty else { return [] }
        let targetProvider = canonicalProviderID(for: appID)
        let matching = personHandles.filter { canonicalProviderID(for: $0.platform) == targetProvider }
        let selected = matching.isEmpty ? personHandles : matching
        var seen = Set<String>()
        var participants: [ArchiveParticipant] = []
        for handle in selected {
            let trimmedIdentifier = handle.identifier.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedIdentifier.isEmpty else { continue }
            let provider = canonicalProviderID(for: handle.platform)
            let normalized = provider.isEmpty
                ? ArchiveHandleNormalizer.normalize(trimmedIdentifier)
                : ArchiveHandleNormalizer.normalize(provider: provider, handle: trimmedIdentifier)
            guard !normalized.isEmpty, seen.insert(normalized).inserted else { continue }
            participants.append(
                ArchiveParticipant(
                    conversationID: conversationID,
                    normalizedHandle: normalized,
                    displayName: displayName
                )
            )
        }
        return participants
    }

    private static func canonicalProviderID(for platform: String) -> String {
        let lowered = platform.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch lowered {
        case "github", "gh":
            return githubProviderID
        case "x", "twitter":
            return "x"
        case "gmail", "mail", "email":
            return "email"
        default:
            return lowered
        }
    }

    // MARK: - Read Queries

    /// Looks up the archived 2-way conversation thread linked to a stringified observation identifier.
    public func threadForObservation(
        _ observationID: String,
        maxMessages: Int = 50
    ) async throws -> ArchiveThread? {
        let trimmed = observationID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let numericID = Int64(trimmed) else { return nil }
        return try await threadForObservation(numericID, maxMessages: maxMessages)
    }

    /// Looks up the archived 2-way conversation thread linked to an `Int64` observation identifier.
    public func threadForObservation(
        _ observationID: Int64,
        maxMessages: Int = 50
    ) async throws -> ArchiveThread? {
        try await performStoreRead { store in
            try store.thread(forObservationID: observationID, maxMessages: maxMessages)
        }
    }

    /// Looks up a hydrated conversation thread directly by `conversationID`.
    public func threadForConversation(
        _ conversationID: String,
        maxMessages: Int = 50
    ) async throws -> ArchiveThread? {
        let trimmed = conversationID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return try await performStoreRead { store in
            try store.thread(forConversationID: trimmed, maxMessages: maxMessages)
        }
    }

    /// Returns recent inbound + outbound archived messages matched to any of `handles`, newest-first.
    public func timelineForHandles(
        _ handles: [String],
        limit: Int = 50
    ) async throws -> [ArchiveTimelineItem] {
        let normalized = Array(
            Set(handles.map(ArchiveHandleNormalizer.normalize).filter { !$0.isEmpty })
        ).sorted()
        guard !normalized.isEmpty else { return [] }
        return try await performStoreRead { store in
            try store.timelineMessages(normalizedHandles: normalized, limit: limit)
        }
    }

    /// Lists locally connected archive accounts, optionally filtered by `providerID`.
    public func connectedAccounts(providerID: String? = nil) async throws -> [ConnectorAccount] {
        try await performStoreRead { store in
            try store.listAccounts(providerID: providerID)
        }
    }

    // MARK: - GitHub Authentication (PAT & OAuth 2.0 Device Flow)

    /// Validates a GitHub Fine-Grained PAT, stores it strictly in `TokenStoreProtocol`,
    /// upserts the local `ConnectorAccount`, and publishes `.archive` on `StoreChangeBus`.
    @discardableResult
    public func connectGitHubWithPAT(_ token: String) async throws -> ConnectorAccount {
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else {
            throw ConnectorError(code: .tokenMissing, context: "github_pat_empty")
        }
        let user = try await githubAuthClient.validatePersonalAccessToken(trimmedToken)
        return try await persistConnectedGitHubAccount(user: user, accessToken: trimmedToken)
    }

    /// Initiates GitHub OAuth 2.0 Device Authorization using a public `client_id`.
    public func startGitHubDeviceAuth(
        clientID: String,
        scopes: [String] = GitHubDeviceAuthClient.defaultScopes
    ) async throws -> GitHubDeviceCodeResponse {
        let response = try await githubAuthClient.requestDeviceCode(clientID: clientID, scopes: scopes)
        stateLock.withLock {
            pendingDeviceCodes[response.deviceCode] = response
        }
        return response
    }

    /// Polls GitHub's OAuth 2.0 Device Flow until authorized, saves the token in `TokenStoreProtocol`,
    /// upserts the `ConnectorAccount`, and publishes `.archive`.
    @discardableResult
    public func completeGitHubDeviceAuth(
        clientID: String,
        deviceCode: String
    ) async throws -> ConnectorAccount {
        let trimmedCode = deviceCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCode.isEmpty else {
            throw ConnectorError(code: .unauthorized, context: "github_device_code_empty")
        }
        let cached: GitHubDeviceCodeResponse? = stateLock.withLock {
            pendingDeviceCodes.removeValue(forKey: trimmedCode)
        }
        let response = cached ?? GitHubDeviceCodeResponse(
            deviceCode: trimmedCode,
            userCode: "",
            verificationURI: GitHubDeviceAuthClient.defaultOAuthBaseURL.appendingPathComponent("login/device"),
            expiresIn: 900,
            interval: 5
        )
        return try await completeGitHubDeviceAuth(clientID: clientID, response: response)
    }

    /// Polls GitHub's OAuth 2.0 Device Flow using an explicit `GitHubDeviceCodeResponse`.
    @discardableResult
    public func completeGitHubDeviceAuth(
        clientID: String,
        response: GitHubDeviceCodeResponse,
        maxAttempts: Int = 120
    ) async throws -> ConnectorAccount {
        defer {
            stateLock.withLock {
                _ = pendingDeviceCodes.removeValue(forKey: response.deviceCode)
            }
        }
        let tokenResponse = try await githubAuthClient.pollUntilAuthorized(
            clientID: clientID,
            deviceCode: response,
            maxAttempts: maxAttempts
        )
        let user = try await githubAuthClient.validatePersonalAccessToken(tokenResponse.accessToken)
        return try await persistConnectedGitHubAccount(user: user, accessToken: tokenResponse.accessToken)
    }

    // MARK: - Incremental Sync & Disconnect

    /// Runs an incremental sync pass for `accountID`, persists the batch atomically, invokes the
    /// optional reconcile hook, and emits `.archive`. On failure, records a non-PII error code on
    /// the account WITHOUT deleting any locally cached conversations or messages.
    @discardableResult
    public func triggerIncrementalSync(
        accountID: String,
        cursorScope: String = ArchiveRepository.defaultCursorScope
    ) async throws -> HistorySyncBatch? {
        let trimmedID = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else { return nil }

        guard let account = try await performStoreRead({ store in
            try store.account(id: trimmedID)
        }) else {
            return nil
        }

        let providerKey = ArchiveHandleNormalizer.normalize(account.providerID)
        let connector: (any HistorySyncConnector)? = stateLock.withLock {
            connectorsByProvider[providerKey]
        }
        guard let connector else {
            try? await performStoreWrite { store in
                try store.updateAccountSyncState(
                    accountID: account.accountID,
                    lastSyncAt: account.lastSyncAt,
                    lastErrorCode: .unsupportedCapability
                )
            }
            changeBus.publish([.archive])
            throw ConnectorError(code: .unsupportedCapability, context: "connector_not_registered")
        }

        let existingCheckpoint = try await performStoreRead { store in
            try store.syncCheckpoint(accountID: account.accountID, scope: cursorScope)
        }

        do {
            let batch = try await connector.syncIncremental(
                accountID: account.accountID,
                checkpoint: existingCheckpoint
            )
            try await performStoreWrite { store in
                try store.applySyncBatch(
                    accountID: account.accountID,
                    conversations: batch.conversations,
                    messages: batch.messages,
                    participants: batch.participants,
                    checkpoint: batch.nextCursor,
                    syncedAt: batch.fetchedAt
                )
            }
            let reconcileHook: (@Sendable (HistorySyncBatch) async -> Void)? = stateLock.withLock {
                onSyncBatchReconcile
            }
            if let reconcileHook {
                await reconcileHook(batch)
            }
            changeBus.publish([.archive])
            return batch
        } catch {
            let code = Self.classifyErrorCode(error)
            try? await performStoreWrite { store in
                try store.updateAccountSyncState(
                    accountID: account.accountID,
                    lastSyncAt: account.lastSyncAt,
                    lastErrorCode: code
                )
            }
            changeBus.publish([.archive])
            throw error
        }
    }

    /// Explicitly enables or disables `.nativeReply` on an existing connected account and publishes `.archive`.
    @discardableResult
    public func setNativeReplyEnabled(
        _ enabled: Bool,
        accountID: String
    ) async throws -> ConnectorAccount {
        let trimmedID = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "account_id")
        }
        let updated = try await performStoreWrite { store in
            try store.setAccountCapability(.nativeReply, enabled: enabled, accountID: trimmedID)
        }
        changeBus.publish([.archive])
        return updated
    }

    /// Disconnects `accountID` by removing its Keychain credential and local connector record
    /// without mutating captured notifications in `CaptureStore`.
    public func disconnectAccount(accountID: String) async throws {
        let trimmedID = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else { return }

        try tokenStore.deleteToken(forAccountID: trimmedID)
        try await performStoreWrite { store in
            try store.deleteAccount(id: trimmedID)
        }
        changeBus.publish([.archive])
    }

    // MARK: - Private Helpers

    private func persistConnectedGitHubAccount(
        user: GitHubAuthenticatedUser,
        accessToken: String
    ) async throws -> ConnectorAccount {
        let normalizedHandle = user.normalizedHandle
        let existing = try await performStoreRead { store in
            try store.account(providerID: Self.githubProviderID, accountHandle: normalizedHandle)
        }
        let accountID = existing?.accountID ?? "\(Self.githubProviderID):\(user.id)"

        // Persist secret strictly in Keychain/TokenStore BEFORE recording account metadata in SQLite.
        try tokenStore.saveToken(accessToken, forAccountID: accountID)

        let registeredCapabilities: [ConnectorCapability] = stateLock.withLock {
            if let connector = connectorsByProvider[Self.githubProviderID] {
                return Array(connector.capabilities)
            }
            return [.historyRead, .threadHydration, .handoffReply]
        }
        var effectiveCapabilities = Set(registeredCapabilities)
        // Preserve explicit opt-in if reconnecting an account that already enabled in-app replies; new accounts default OFF.
        if let existing, existing.enabledCapabilities.contains(.nativeReply) {
            effectiveCapabilities.insert(.nativeReply)
        }
        let sortedCapabilities = effectiveCapabilities.sorted { $0.rawValue < $1.rawValue }

        let account = ConnectorAccount(
            accountID: accountID,
            providerID: Self.githubProviderID,
            accountHandle: normalizedHandle,
            enabledCapabilities: sortedCapabilities,
            lastSyncAt: existing?.lastSyncAt,
            lastErrorCode: nil
        )

        do {
            try await performStoreWrite { store in
                try store.upsertAccount(account)
            }
        } catch {
            // Roll back credential only if this was a brand-new account that failed to persist.
            if existing == nil {
                try? tokenStore.deleteToken(forAccountID: accountID)
            }
            throw error
        }

        changeBus.publish([.archive])
        return account
    }

    private func resolveStore() throws -> ArchiveStore {
        try stateLock.withLock {
            if let openedStore {
                return openedStore
            }
            let created = try storeFactory()
            openedStore = created
            return created
        }
    }

    func performStoreRead<T: Sendable>(
        _ block: @escaping @Sendable (ArchiveStore) throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            dbQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: ArchiveDatabaseError.databaseClosed)
                    return
                }
                do {
                    let store = try self.resolveStore()
                    let result = try block(store)
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func performStoreWrite<T: Sendable>(
        _ block: @escaping @Sendable (ArchiveStore) throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            dbQueue.async(flags: .barrier) { [weak self] in
                guard let self else {
                    continuation.resume(throwing: ArchiveDatabaseError.databaseClosed)
                    return
                }
                do {
                    let store = try self.resolveStore()
                    let result = try block(store)
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func normalizeConnectorMap(
        _ connectors: [String: any HistorySyncConnector]
    ) -> [String: any HistorySyncConnector] {
        var map: [String: any HistorySyncConnector] = [:]
        for (key, value) in connectors {
            let normalized = ArchiveHandleNormalizer.normalize(key)
            if !normalized.isEmpty {
                map[normalized] = value
            }
        }
        return map
    }

    private static func classifyErrorCode(_ error: Error) -> ConnectorErrorCode {
        if let connectorError = error as? ConnectorError {
            return connectorError.code
        }
        if error is ArchiveDatabaseError {
            return .storageError
        }
        if error is CancellationError {
            return .cancelled
        }
        return .unknown
    }
}
