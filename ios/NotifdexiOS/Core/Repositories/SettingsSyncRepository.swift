import Foundation
import NotifdexCore

public struct SettingsSyncSnapshot: @unchecked Sendable {
    public let settings: CaptureSettingsState
    public let stats: CaptureStats
    public let executionLogs: [IntentExecutionLogEntry]
    public let isSyncPaired: Bool
    public let autoSyncEnabled: Bool
    public let syncDevices: [SyncDeviceRecord]
    public let localPrunedBefore: Double?
    public let hideRules: [InboxFilter]
    public let customHideRules: [CustomHideRule]

    public init(
        settings: CaptureSettingsState,
        stats: CaptureStats,
        executionLogs: [IntentExecutionLogEntry],
        isSyncPaired: Bool,
        autoSyncEnabled: Bool,
        syncDevices: [SyncDeviceRecord],
        localPrunedBefore: Double?,
        hideRules: [InboxFilter],
        customHideRules: [CustomHideRule]
    ) {
        self.settings = settings
        self.stats = stats
        self.executionLogs = executionLogs
        self.isSyncPaired = isSyncPaired
        self.autoSyncEnabled = autoSyncEnabled
        self.syncDevices = syncDevices
        self.localPrunedBefore = localPrunedBefore
        self.hideRules = hideRules
        self.customHideRules = customHideRules
    }
}

public struct LightweightSyncFlags: Sendable, Equatable {
    public let isSyncPaired: Bool
    public let autoSyncEnabled: Bool
    public let capturePaused: Bool

    public init(isSyncPaired: Bool, autoSyncEnabled: Bool, capturePaused: Bool) {
        self.isSyncPaired = isSyncPaired
        self.autoSyncEnabled = autoSyncEnabled
        self.capturePaused = capturePaused
    }
}

/// Async domain repository for Capture settings, execution telemetry logs, opt-in CloudKit sync state,
/// storage usage/cleanup, privacy runtime status, and manual test captures.
public final class SettingsSyncRepository: @unchecked Sendable {
    private let coordinator: DatabaseCoordinator
    private let ingestService: CaptureIngestService
    private let changeBus: StoreChangeBus

    public init(
        coordinator: DatabaseCoordinator,
        ingestService: CaptureIngestService,
        changeBus: StoreChangeBus
    ) {
        self.coordinator = coordinator
        self.ingestService = ingestService
        self.changeBus = changeBus
    }

    // MARK: - Queries

    public func fetchSnapshot(logLimit: Int = 50) async throws -> SettingsSyncSnapshot {
        try await coordinator.readWithLegacy(domain: .settings) { store, legacyStore in
            let settings = try legacyStore.loadOrCreateSettings()
            let stats = try Self.computeStats(from: store)
            let logs = try legacyStore.fetchExecutionLogs(limit: logLimit)
            let isSyncPaired = try store.canDeviceSync(settings.deviceID)
            let autoSyncEnabled = try store.isAutoSyncEnabled()
            let syncDevices = try store.syncDevices()
            let localPrunedBefore = try store.localPrunedBeforeTimestamp()
            let hideRules = try store.inboxFilters()
            let customHideRules = try store.customHideRules()
            return SettingsSyncSnapshot(
                settings: settings,
                stats: stats,
                executionLogs: logs,
                isSyncPaired: isSyncPaired,
                autoSyncEnabled: autoSyncEnabled,
                syncDevices: syncDevices,
                localPrunedBefore: localPrunedBefore,
                hideRules: hideRules,
                customHideRules: customHideRules
            )
        }
    }

    public func fetchSettings() async throws -> CaptureSettingsState {
        try await coordinator.readWithLegacy(domain: .settings) { _, legacyStore in
            try legacyStore.loadOrCreateSettings()
        }
    }

    /// Lightweight off-main-thread read of sync pairing, auto-sync, and capture-pause flags
    /// used on scene activation without loading stats, logs, or hide rules.
    public func fetchLightweightSyncFlags() async throws -> LightweightSyncFlags {
        try await coordinator.readWithLegacy(domain: .sync) { store, legacyStore in
            let settings = try legacyStore.loadOrCreateSettings()
            let isSyncPaired = try store.canDeviceSync(settings.deviceID)
            let autoSyncEnabled = try store.isAutoSyncEnabled()
            return LightweightSyncFlags(
                isSyncPaired: isSyncPaired,
                autoSyncEnabled: autoSyncEnabled,
                capturePaused: settings.paused
            )
        }
    }

    public func fetchStats() async throws -> CaptureStats {
        try await coordinator.read(domain: .settings) { store in
            try Self.computeStats(from: store)
        }
    }

    public func fetchExecutionLogs(limit: Int = 50) async throws -> [IntentExecutionLogEntry] {
        try await coordinator.readWithLegacy(domain: .logs) { _, legacyStore in
            try legacyStore.fetchExecutionLogs(limit: limit)
        }
    }

    public func fetchLocalPrunedBeforeTimestamp() async throws -> Double? {
        try await coordinator.read(domain: .sync) { store in
            try store.localPrunedBeforeTimestamp()
        }
    }

    public func databaseFileSizeBytes() -> Int64 {
        let fm = FileManager.default
        let paths = [
            coordinator.coreDatabaseURL.path,
            coordinator.coreDatabaseURL.path + "-wal",
            coordinator.coreDatabaseURL.path + "-shm",
            coordinator.legacyStore.databaseURL.path,
            coordinator.legacyStore.databaseURL.path + "-wal",
            coordinator.legacyStore.databaseURL.path + "-shm"
        ]
        var total: Int64 = 0
        for path in paths {
            if let attrs = try? fm.attributesOfItem(atPath: path),
               let size = attrs[.size] as? Int64 {
                total += size
            }
        }
        return total
    }

    // MARK: - Settings Mutations

    public func updateSettings(
        _ mutate: @escaping @Sendable (inout CaptureSettingsState) throws -> Void
    ) async throws -> CaptureSettingsState {
        let updated = try await coordinator.write { _, legacyStore in
            var state = try legacyStore.loadOrCreateSettings()
            try mutate(&state)
            try legacyStore.saveSettings(state)
            return state
        }
        changeBus.publish([.settings])
        return updated
    }

    public func addCustomApp(name: String) async throws -> CaptureSettingsState {
        let cleaned = CaptureNormalizer.normalizeAppLabel(name)
        guard !cleaned.isEmpty else {
            throw CaptureStoreError("Enter an app name as shown in Notifications.")
        }
        return try await updateSettings { state in
            if state.apps.contains(where: { $0.matches(appLabel: cleaned) }) {
                throw CaptureStoreError("\(cleaned) is already in your capture list.")
            }
            state.apps.append(
                CaptureAppConfig(
                    id: UUID().uuidString,
                    name: cleaned,
                    labels: [cleaned],
                    enabled: true,
                    isBuiltIn: false
                )
            )
            state.dismissedSkippedAppLabels.removeAll {
                CaptureNormalizer.normalizeAppLabel($0).caseInsensitiveCompare(cleaned) == .orderedSame
            }
        }
    }

    @discardableResult
    public func enableOrAddApp(named appLabel: String) async throws -> CaptureSettingsState {
        let cleaned = CaptureNormalizer.normalizeAppLabel(appLabel)
        guard !cleaned.isEmpty else {
            throw CaptureStoreError("Enter an app name as shown in Notifications.")
        }
        return try await updateSettings { state in
            if let idx = state.apps.firstIndex(where: { $0.matches(appLabel: cleaned) }) {
                state.apps[idx].enabled = true
                let matched = state.apps[idx]
                state.dismissedSkippedAppLabels.removeAll { matched.matches(appLabel: $0) }
            } else {
                state.apps.append(
                    CaptureAppConfig(
                        id: UUID().uuidString,
                        name: cleaned,
                        labels: [cleaned],
                        enabled: true,
                        isBuiltIn: false
                    )
                )
                state.dismissedSkippedAppLabels.removeAll {
                    CaptureNormalizer.normalizeAppLabel($0).caseInsensitiveCompare(cleaned) == .orderedSame
                }
            }
        }
    }

    @discardableResult
    public func removeCustomApp(id: String) async throws -> CaptureSettingsState {
        try await updateSettings { state in
            guard let idx = state.apps.firstIndex(where: { $0.id == id }) else {
                throw CaptureStoreError("That app is no longer in your capture list.")
            }
            guard !state.apps[idx].isBuiltIn else {
                throw CaptureStoreError("Built-in apps cannot be removed; toggle them off instead.")
            }
            let removed = state.apps.remove(at: idx)
            state.dismissedSkippedAppLabels.removeAll { removed.matches(appLabel: $0) }
        }
    }

    @discardableResult
    public func resetCaptureAppsToDefaults() async throws -> CaptureSettingsState {
        try await updateSettings { state in
            state.apps = CaptureSettingsState.defaultApps
            state.dismissedSkippedAppLabels = []
        }
    }

    @discardableResult
    public func dismissSkippedAppSuggestion(appLabel: String) async throws -> CaptureSettingsState {
        let cleaned = CaptureNormalizer.normalizeAppLabel(appLabel)
        guard !cleaned.isEmpty else {
            return try await fetchSettings()
        }
        return try await updateSettings { state in
            let canonical = state.appConfig(for: cleaned)?.name ?? cleaned
            if !state.isSkippedAppDismissed(canonical) {
                state.dismissedSkippedAppLabels.append(canonical)
            }
        }
    }

    public func clearExecutionLogs() async throws {
        try await coordinator.write { _, legacyStore in
            try legacyStore.clearExecutionLogs()
        }
        changeBus.publish([.settings])
    }

    // MARK: - Opt-In CloudKit Sync

    public func enableAndPairLocalSync(displayName: String) async throws {
        try await coordinator.write { store, legacyStore in
            let deviceID = try legacyStore.loadOrCreateSettings().deviceID
            try store.pairDevice(deviceID: deviceID, displayName: displayName, platform: .iphone)
        }
        changeBus.publish([.sync])
    }

    public func setAutoSyncEnabled(_ enabled: Bool) async throws {
        try await coordinator.write { store, _ in
            try store.setAutoSyncEnabled(enabled)
        }
        changeBus.publish([.sync])
    }

    public func revokeSyncDevice(_ deviceID: String) async throws {
        try await coordinator.write { store, _ in
            try store.revokeDevice(deviceID)
        }
        changeBus.publish([.sync])
    }

    private struct CoordinatorSyncStoreExecutor: SyncStoreExecutor {
        let coordinator: DatabaseCoordinator

        func performStoreWork<T: Sendable>(
            _ work: @escaping @Sendable (CaptureStore) throws -> T
        ) async throws -> T {
            try await coordinator.write { store, _ in
                try work(store)
            }
        }
    }

    public func resetLocalSyncCursors() async throws {
        try await coordinator.write { store, _ in
            try store.resetLocalSyncCursors()
        }
    }

    public func runSync(using transport: any SyncTransport) async throws -> SyncRunResult {
        let deviceID = try await fetchSettings().deviceID
        let syncCoordinator = HybridSyncCoordinator(
            storeExecutor: CoordinatorSyncStoreExecutor(coordinator: coordinator),
            transport: transport
        )
        let result = try await syncCoordinator.syncNow(localDeviceID: deviceID)
        changeBus.publish(.all, broadcastExternally: false)
        return result
    }

    // MARK: - Manual Test Capture & Sample Alerts

    public func ingestManualTest(_ payload: IncomingNotificationPayload) async throws -> CaptureOutcome {
        try await ingestService.ingestAsync(payload)
    }

    @discardableResult
    public func seedSampleAlerts(at baseDate: Date = Date()) async throws -> Int {
        let samples: [IncomingNotificationPayload] = [
            IncomingNotificationPayload(
                app: "Mail",
                title: "Priya Nair",
                subtitle: "Coffee next week?",
                body: "Are you free Thursday morning to catch up on the launch timeline?",
                receivedAt: baseDate.addingTimeInterval(-900),
                channel: .manualTest,
                sourceMetadata: ["origin_ui": "onboarding_sample"]
            ),
            IncomingNotificationPayload(
                app: "Messages",
                title: "Hannah Park",
                subtitle: nil,
                body: "Just sent over the notes from our run club—let me know what you think.",
                receivedAt: baseDate.addingTimeInterval(-300),
                channel: .manualTest,
                sourceMetadata: ["origin_ui": "onboarding_sample"]
            ),
            IncomingNotificationPayload(
                app: "Messages",
                title: "Marco Rossi",
                subtitle: nil,
                body: "Tile samples arrived early, I can drop them by at 4 PM.",
                receivedAt: baseDate,
                channel: .manualTest,
                sourceMetadata: ["origin_ui": "onboarding_sample"]
            )
        ]

        var insertedCount = 0
        for sample in samples {
            if case .captured = try await ingestService.ingestAsync(sample) {
                insertedCount += 1
            }
        }
        return insertedCount
    }

    // MARK: - Storage Usage & Cleanup

    public func storageUsageReport(at now: Double = Date().timeIntervalSince1970) async throws -> StorageUsageReport {
        let coreURL = coordinator.coreDatabaseURL
        let auxURL = coordinator.legacyStore.databaseURL
        return try await coordinator.read(domain: .storage) { store in
            try store.storageUsageReport(
                databaseURL: coreURL,
                auxiliaryDatabaseURLs: [auxURL],
                at: now
            )
        }
    }

    public func previewStorageCleanup(
        period: StorageCleanupPeriod,
        protection: StorageProtectionOptions = .all,
        now: Double = Date().timeIntervalSince1970
    ) async throws -> StorageCleanupPreview {
        let coreURL = coordinator.coreDatabaseURL
        let auxURL = coordinator.legacyStore.databaseURL
        return try await coordinator.read(domain: .storage) { store in
            try store.previewStorageCleanup(
                period: period,
                protection: protection,
                databaseURL: coreURL,
                auxiliaryDatabaseURLs: [auxURL],
                now: now
            )
        }
    }

    public func selectiveCleanupCounts() async throws -> SelectiveCleanupCounts {
        try await coordinator.read(domain: .storage) { store in
            try store.selectiveCleanupCounts()
        }
    }

    public func previewAppStorageCleanup(
        appLabels: [String],
        includeProtected: Bool = false
    ) async throws -> AppStorageCleanupPreview {
        try await coordinator.read(domain: .storage) { store in
            try store.previewAppStorageCleanup(appLabels: appLabels, includeProtected: includeProtected)
        }
    }

    @discardableResult
    public func performStorageCleanup(
        period: StorageCleanupPeriod,
        protection: StorageProtectionOptions = .all,
        now: Double = Date().timeIntervalSince1970
    ) async throws -> StorageCleanupResult {
        let coreURL = coordinator.coreDatabaseURL
        let auxURL = coordinator.legacyStore.databaseURL
        let result = try await coordinator.write { store, _ in
            try store.performStorageCleanup(
                period: period,
                protection: protection,
                databaseURL: coreURL,
                auxiliaryDatabaseURLs: [auxURL],
                now: now
            )
        }
        coordinator.invalidateReaders()
        changeBus.publish(.all)
        return result
    }

    public func autoCleanupPolicy() async throws -> AutoCleanupPolicy {
        try await coordinator.read(domain: .storage) { store in
            try store.autoCleanupPolicy()
        }
    }

    public func lastAutoCleanupStatus() async throws -> AutoCleanupRunStatus {
        try await coordinator.read(domain: .storage) { store in
            try store.lastAutoCleanupStatus()
        }
    }

    @discardableResult
    public func saveAutoCleanupPolicy(
        enabled: Bool,
        period: StorageCleanupPeriod,
        protection: StorageProtectionOptions,
        at now: Double = Date().timeIntervalSince1970
    ) async throws -> AutoCleanupPolicy {
        let saved = try await coordinator.write { store, _ in
            try store.saveAutoCleanupPolicy(
                enabled: enabled,
                period: period,
                protection: protection,
                at: now
            )
        }
        changeBus.publish(.settings)
        return saved
    }

    @discardableResult
    public func runAutomaticCleanupIfNeeded(
        now: Double = Date().timeIntervalSince1970,
        force: Bool = false
    ) async throws -> AutoCleanupExecutionOutcome {
        let coreURL = coordinator.coreDatabaseURL
        let auxURL = coordinator.legacyStore.databaseURL
        let outcome = try await coordinator.write { store, _ in
            try store.runAutomaticCleanupIfNeeded(
                databaseURL: coreURL,
                auxiliaryDatabaseURLs: [auxURL],
                now: now,
                force: force
            )
        }
        if outcome.ran {
            coordinator.invalidateReaders()
            changeBus.publish(.all)
        }
        return outcome
    }

    @discardableResult
    public func clearAppHistory(
        appLabels: [String],
        includeProtected: Bool = false,
        now: Double = Date().timeIntervalSince1970
    ) async throws -> StorageCleanupResult {
        let coreURL = coordinator.coreDatabaseURL
        let auxURL = coordinator.legacyStore.databaseURL
        let result = try await coordinator.write { store, _ in
            try store.clearAppHistory(
                appLabels: appLabels,
                includeProtected: includeProtected,
                databaseURL: coreURL,
                auxiliaryDatabaseURLs: [auxURL],
                now: now
            )
        }
        coordinator.invalidateReaders()
        changeBus.publish(.all)
        return result
    }

    @discardableResult
    public func clearSampleNotifications(
        now: Double = Date().timeIntervalSince1970
    ) async throws -> StorageCleanupResult {
        let coreURL = coordinator.coreDatabaseURL
        let auxURL = coordinator.legacyStore.databaseURL
        let result = try await coordinator.write { store, _ in
            try store.clearSampleNotifications(
                databaseURL: coreURL,
                auxiliaryDatabaseURLs: [auxURL],
                now: now
            )
        }
        coordinator.invalidateReaders()
        changeBus.publish([.inbox, .followUps, .settings])
        return result
    }

    @discardableResult
    public func clearUserData(
        category: UserDataCleanupCategory,
        now: Double = Date().timeIntervalSince1970
    ) async throws -> UserDataCleanupResult {
        let coreURL = coordinator.coreDatabaseURL
        let auxURL = coordinator.legacyStore.databaseURL
        let result = try await coordinator.write { store, legacyStore in
            let deviceID = try legacyStore.loadOrCreateSettings().deviceID
            return try store.clearUserData(
                category: category,
                originDeviceID: deviceID,
                databaseURL: coreURL,
                auxiliaryDatabaseURLs: [auxURL],
                now: now
            )
        }
        coordinator.invalidateReaders()
        changeBus.publish(.all)
        return result
    }

    @discardableResult
    public func compactDatabase(at now: Double = Date().timeIntervalSince1970) async throws -> StorageCleanupResult {
        let coreURL = coordinator.coreDatabaseURL
        let auxURL = coordinator.legacyStore.databaseURL
        coordinator.invalidateReaders()
        let result = try await coordinator.write { store, _ in
            try store.compactDatabase(
                databaseURL: coreURL,
                auxiliaryDatabaseURLs: [auxURL],
                at: now
            )
        }
        coordinator.invalidateReaders()
        changeBus.publish([.settings])
        return result
    }

    // MARK: - Helpers

    static func computeStats(from store: CaptureStore) throws -> CaptureStats {
        let summaries = try store.appSummaries()
        var total = 0
        var lastCapturedAt: Double?
        var countByApp: [String: Int] = [:]
        var lastCapturedByApp: [String: Double] = [:]
        for summary in summaries {
            total += summary.count
            countByApp[summary.appLabel] = summary.count
            lastCapturedByApp[summary.appLabel] = summary.lastCapturedAt
            if let existing = lastCapturedAt {
                lastCapturedAt = max(existing, summary.lastCapturedAt)
            } else {
                lastCapturedAt = summary.lastCapturedAt
            }
        }
        return CaptureStats(
            totalCount: total,
            lastCapturedAt: lastCapturedAt,
            countByApp: countByApp,
            lastCapturedByApp: lastCapturedByApp
        )
    }
}
