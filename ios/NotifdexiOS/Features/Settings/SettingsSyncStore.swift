import Foundation
import Observation
import UIKit
import class NotifdexCore.CloudKitSyncTransport
import enum NotifdexCore.PrivacyCloudKitAccountStatus
import enum NotifdexCore.PrivacyDriftEvaluator
import enum NotifdexCore.PrivacyPolicyCodec
import enum NotifdexCore.PrivacyPolicyProjection
import enum NotifdexCore.PrivacyPosturePreset
import enum NotifdexCore.StorageCleanupPeriod
import struct NotifdexCore.AutoCleanupPolicy
import struct NotifdexCore.AutoCleanupRunStatus
import struct NotifdexCore.CustomHideRule
import struct NotifdexCore.InboxFilter
import struct NotifdexCore.PrivacyDriftReport
import struct NotifdexCore.PrivacyPolicySpec
import struct NotifdexCore.PrivacyRuntimeStatus
import struct NotifdexCore.SelectiveCleanupCounts
import struct NotifdexCore.StorageCleanupPreview
import struct NotifdexCore.StorageProtectionOptions
import struct NotifdexCore.StorageUsageReport
import struct NotifdexCore.SyncDeviceRecord

/// Feature-scoped observable store for Capture settings, execution logs, opt-in CloudKit sync,
/// Privacy Control Center runtime status, and Storage & Cleanup maintenance.
///
/// - Executes zero SQLite queries while inactive (`isActive == false`).
/// - Loads Shortcuts execution logs strictly on demand when Capture Setup / Diagnostics opens.
/// - Loads storage usage reports and cleanup previews strictly on demand when Storage opens.
/// - Subscribes to `StoreChangeBus` for `.sync`, `.settings`, and `.rules` domains only.
@MainActor
@Observable
public final class SettingsSyncStore {
    public private(set) var settings: CaptureSettingsState = CaptureSettingsState(deviceID: "initializing")
    public private(set) var stats: CaptureStats = CaptureStats()
    public private(set) var executionLogs: [IntentExecutionLogEntry] = []
    public private(set) var isSyncPaired: Bool = false
    public private(set) var autoSyncEnabled: Bool = true
    public private(set) var syncDevices: [SyncDeviceRecord] = []
    public var localPrunedBefore: Double? = nil
    public private(set) var hideRules: [InboxFilter] = []
    public private(set) var customHideRules: [CustomHideRule] = []

    public private(set) var isSyncing: Bool = false
    public private(set) var lastSyncSummary: String? = nil
    public private(set) var lastSyncedAt: Date? = nil
    public private(set) var lastSyncError: String? = nil

    public var cloudKitEntitled: Bool = false
    public var cloudKitAccountStatus: PrivacyCloudKitAccountStatus = .notProbed
    public private(set) var privacyProbedAt: Date? = nil
    public private(set) var isProbingPrivacyStatus: Bool = false
    var pendingPrivacyPlan: IOSPrivacyChangePlanPresentation? = nil

    public private(set) var storageReport: StorageUsageReport? = nil
    public private(set) var storagePreview: StorageCleanupPreview? = nil
    public private(set) var selectiveCounts: SelectiveCleanupCounts? = nil
    public var selectedCleanupPeriod: StorageCleanupPeriod = .olderThan90Days
    public var cleanupProtectionOptions: StorageProtectionOptions = .all
    public var autoCleanupPolicy: AutoCleanupPolicy = .disabled
    public var autoCleanupStatus: AutoCleanupRunStatus = AutoCleanupRunStatus(lastRunAt: nil, lastRemovedCount: 0)
    public private(set) var storageBusy: Bool = false
    public private(set) var storageResultMessage: String? = nil

    public private(set) var isActive: Bool = false
    public private(set) var isLoadingCoreState: Bool = false
    public private(set) var isDiagnosticsActive: Bool = false
    public private(set) var isStorageActive: Bool = false
    public private(set) var hasLoadedCoreState: Bool = false
    public private(set) var hasLoadedExecutionLogs: Bool = false
    public private(set) var isDirty: Bool = true
    public private(set) var areLogsDirty: Bool = true
    public private(set) var isStorageDirty: Bool = true
    public private(set) var errorMessage: String? = nil
    public private(set) var lastToastMessage: String? = nil

    public let repository: SettingsSyncRepository
    private let changeBus: StoreChangeBus
    let isScreenshotDemo: Bool
    var onToast: ((String) -> Void)?
    var onSyncStateChanged: (() -> Void)?

    @ObservationIgnored private var busTask: Task<Void, Never>?
    @ObservationIgnored private var coreReloadTask: Task<Void, Never>?
    @ObservationIgnored private var logsReloadTask: Task<Void, Never>?
    @ObservationIgnored private var privacyProbeTask: Task<Void, Never>?
    @ObservationIgnored private var coreReloadGeneration: UInt64 = 0
    @ObservationIgnored private var logsReloadGeneration: UInt64 = 0

    public init(
        repository: SettingsSyncRepository,
        changeBus: StoreChangeBus,
        isScreenshotDemo: Bool = false
    ) {
        self.repository = repository
        self.changeBus = changeBus
        self.isScreenshotDemo = isScreenshotDemo
        startObservingChangeBus()
    }

    public convenience init(service: CaptureService, isScreenshotDemo: Bool = false) {
        self.init(
            repository: service.settingsSyncRepository,
            changeBus: service.changeBus,
            isScreenshotDemo: isScreenshotDemo
        )
    }

    deinit {
        busTask?.cancel()
        coreReloadTask?.cancel()
        logsReloadTask?.cancel()
        privacyProbeTask?.cancel()
    }

    // MARK: - Derived State

    public var skippedAppSuggestions: [SkippedAppSuggestion] {
        settings.skippedAppSuggestions(from: executionLogs)
    }

    public var databaseFileSizeDescription: String {
        if let report = storageReport {
            return report.formattedTotalSize
        }
        let bytes = repository.databaseFileSizeBytes()
        guard bytes > 0 else { return "Not created yet" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    public var deviceFamilyName: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
    }

    public var localSyncDeviceRecord: SyncDeviceRecord? {
        syncDevices.first(where: { $0.deviceID == settings.deviceID })
    }

    public var pairedWatchDevices: [SyncDeviceRecord] {
        syncDevices.filter { $0.platform == .watch && $0.status == .paired }
    }

    public var privacyPolicySpec: PrivacyPolicySpec {
        PrivacyPolicyProjection.projectIOS(
            paused: settings.paused,
            enabledAppLabels: settings.apps.filter(\.enabled).map(\.name),
            syncPaired: isSyncPaired,
            autoSyncEnabled: autoSyncEnabled,
            localPrunedBefore: localPrunedBefore,
            platform: .iOS,
            autoCleanupPolicy: autoCleanupPolicy
        )
    }

    public var activePrivacyPreset: PrivacyPosturePreset {
        PrivacyPolicyProjection.classifiedPreset(for: privacyPolicySpec)
    }

    public var privacyPolicyDigest: String {
        PrivacyPolicyCodec.contentDigest(privacyPolicySpec)
    }

    public var privacyRuntimeStatus: PrivacyRuntimeStatus {
        let localDevice = localSyncDeviceRecord
        return PrivacyRuntimeStatus(
            probedAt: privacyProbedAt?.timeIntervalSince1970 ?? Date().timeIntervalSince1970,
            platform: .iOS,
            captureReady: !settings.paused,
            capturePaused: settings.paused,
            verifiedShortcutsAppCount: settings.verifiedAppLabels.count,
            databaseBytes: storageReport?.totalBytes ?? repository.databaseFileSizeBytes(),
            observationCount: storageReport?.observationCount ?? stats.totalCount,
            localPrunedBefore: localPrunedBefore,
            watchAppGroupSnapshotPresent: nil,
            cloudKitEntitled: cloudKitEntitled,
            cloudKitAccountStatus: cloudKitAccountStatus,
            localDeviceID: settings.deviceID,
            localDevicePaired: isSyncPaired,
            localDeviceRevokedAt: localDevice?.revokedAt,
            localDeviceLastSyncedAt: localDevice?.lastSyncedAt ?? lastSyncedAt?.timeIntervalSince1970,
            autoSyncActive: isSyncPaired && autoSyncEnabled && cloudKitEntitled,
            syncDevices: syncDevices,
            lastSyncError: lastSyncError
        )
    }

    public var privacyDriftReport: PrivacyDriftReport {
        PrivacyDriftEvaluator.evaluate(spec: privacyPolicySpec, status: privacyRuntimeStatus)
    }

    public func capturedCount(for app: CaptureAppConfig) -> Int {
        stats.countByApp.reduce(0) { partial, entry in
            app.matches(appLabel: entry.key) ? partial + entry.value : partial
        }
    }

    public func automationStatus(for app: CaptureAppConfig) -> AppAutomationStatus {
        let matchingCount = capturedCount(for: app)
        let latestCapture = stats.lastCapturedByApp.reduce(nil as Double?) { current, entry in
            guard app.matches(appLabel: entry.key) else { return current }
            guard let current else { return entry.value }
            return max(current, entry.value)
        }
        if !app.enabled { return .paused(count: matchingCount) }
        if settings.isVerified(app: app) {
            return .active(lastCapturedAt: latestCapture ?? 0, count: matchingCount)
        }
        return .awaitingShortcut
    }

    // MARK: - Activation & Lazy Loading

    public func setActive(_ active: Bool) {
        isActive = active
        if active && (isDirty || !hasLoadedCoreState) && !isLoadingCoreState {
            scheduleCoreReload()
        }
    }

    public func markDirty() {
        isDirty = true
        areLogsDirty = true
        isStorageDirty = true
    }

    public func reloadIfNeeded() {
        guard isActive, isDirty || !hasLoadedCoreState, !isLoadingCoreState else { return }
        scheduleCoreReload()
    }

    public func setDiagnosticsActive(_ active: Bool) {
        isDiagnosticsActive = active
        if active && (areLogsDirty || !hasLoadedExecutionLogs) {
            scheduleLogsReload()
        }
    }

    public func setStorageActive(_ active: Bool) {
        isStorageActive = active
        if active && (isStorageDirty || storageReport == nil) {
            Task { await refreshStorageUsage() }
        }
    }

    /// Loads capture settings, app stats, and sync/rules state without triggering `.logs` or `.storage` reads.
    public func reloadCoreState() async {
        scheduleCoreReload()
        while let active = coreReloadTask {
            await active.value
            if coreReloadTask == active { break }
        }
    }

    private func performCoreReload() async {
        coreReloadGeneration &+= 1
        let generation = coreReloadGeneration
        isLoadingCoreState = true
        defer {
            if coreReloadGeneration == generation {
                isLoadingCoreState = false
            }
        }
        do {
            let snapshot = try await repository.fetchSnapshot(logLimit: 1)
            guard !Task.isCancelled, coreReloadGeneration == generation else { return }
            settings = snapshot.settings
            stats = snapshot.stats
            isSyncPaired = snapshot.isSyncPaired
            autoSyncEnabled = snapshot.autoSyncEnabled
            syncDevices = snapshot.syncDevices
            localPrunedBefore = snapshot.localPrunedBefore
            hideRules = snapshot.hideRules
            customHideRules = snapshot.customHideRules
            hasLoadedCoreState = true
            isDirty = false
            errorMessage = nil
            onSyncStateChanged?()
        } catch {
            guard !Task.isCancelled, coreReloadGeneration == generation else { return }
            errorMessage = error.localizedDescription
        }
    }

    func applyLightweightSyncFlags(_ flags: LightweightSyncFlags) {
        isSyncPaired = flags.isSyncPaired
        autoSyncEnabled = flags.autoSyncEnabled
        settings.paused = flags.capturePaused
    }

    /// Lazily loads recent Shortcuts execution logs strictly when Capture Setup or Diagnostics is open.
    public func loadExecutionLogs(limit: Int = 50) async {
        scheduleLogsReload(limit: limit)
        while let active = logsReloadTask {
            await active.value
            if logsReloadTask == active { break }
        }
    }

    private func performLogsReload(limit: Int) async {
        logsReloadGeneration &+= 1
        let generation = logsReloadGeneration
        do {
            let logs = try await repository.fetchExecutionLogs(limit: limit)
            guard !Task.isCancelled, logsReloadGeneration == generation else { return }
            executionLogs = logs
            hasLoadedExecutionLogs = true
            areLogsDirty = false
            errorMessage = nil
        } catch {
            guard !Task.isCancelled, logsReloadGeneration == generation else { return }
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Capture Settings Mutations

    public func setPaused(_ paused: Bool) async {
        do {
            settings = try await repository.updateSettings { $0.paused = paused }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func toggleApp(id: String) async {
        do {
            settings = try await repository.updateSettings { state in
                guard let idx = state.apps.firstIndex(where: { $0.id == id }) else { return }
                state.apps[idx].enabled.toggle()
                if state.apps[idx].enabled {
                    let matched = state.apps[idx]
                    state.dismissedSkippedAppLabels.removeAll { matched.matches(appLabel: $0) }
                }
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func addCustomApp(name: String) async {
        do {
            settings = try await repository.addCustomApp(name: name)
            lastToastMessage = "Added \(CaptureNormalizer.normalizeAppLabel(name))."
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func removeCustomApp(_ app: CaptureAppConfig) async {
        do {
            settings = try await repository.removeCustomApp(id: app.id)
            lastToastMessage = "Removed \(app.name) from Capture."
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func resetCaptureAppsToDefaults() async {
        do {
            settings = try await repository.resetCaptureAppsToDefaults()
            lastToastMessage = "Restored default Capture apps."
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func enableSkippedApp(_ suggestion: SkippedAppSuggestion) async {
        do {
            settings = try await repository.enableOrAddApp(named: suggestion.appLabel)
            lastToastMessage = "Enabled \(suggestion.appLabel) capture."
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func dismissSkippedApp(_ suggestion: SkippedAppSuggestion) async {
        do {
            settings = try await repository.dismissSkippedAppSuggestion(appLabel: suggestion.appLabel)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func clearExecutionLogs() async {
        do {
            try await repository.clearExecutionLogs()
            executionLogs = []
            areLogsDirty = false
            lastToastMessage = "Cleared Shortcuts execution log."
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Opt-In CloudKit Sync & Privacy

    public func enableCloudKitSync(displayName: String = UIDevice.current.name) async {
        do {
            try await repository.enableAndPairLocalSync(displayName: displayName)
            lastToastMessage = "iPhone paired for opt-in iCloud Sync."
            await reloadCoreState()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func setAutoSyncEnabled(_ enabled: Bool) async {
        do {
            try await repository.setAutoSyncEnabled(enabled)
            await reloadCoreState()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func revokeSyncDevice(_ deviceID: String) async {
        do {
            try await repository.revokeSyncDevice(deviceID)
            if deviceID == settings.deviceID {
                lastSyncError = nil
            }
            lastToastMessage = "Device revoked from sync. Local data preserved."
            await reloadCoreState()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func refreshPrivacyRuntimeStatus() {
        if isScreenshotDemo {
            cloudKitEntitled = true
            cloudKitAccountStatus = .available
            privacyProbedAt = Date()
            return
        }
        privacyProbeTask?.cancel()
        isProbingPrivacyStatus = true
        privacyProbeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isProbingPrivacyStatus = false }
            let prunedBefore = try? await self.repository.fetchLocalPrunedBeforeTimestamp()
            #if canImport(CloudKit)
            let transport = CloudKitSyncTransport()
            let entitled = transport.hasCloudKitEntitlement()
            let accountStatus: PrivacyCloudKitAccountStatus = entitled
                ? await transport.accountStatus()
                : .unentitled
            #else
            let entitled = false
            let accountStatus: PrivacyCloudKitAccountStatus = .unentitled
            #endif
            guard !Task.isCancelled else { return }
            self.localPrunedBefore = prunedBefore
            self.cloudKitEntitled = entitled
            self.cloudKitAccountStatus = accountStatus
            self.privacyProbedAt = Date()
        }
    }

    public func exportIOSPrivacyPolicyJSON() throws -> String {
        try PrivacyPolicyCodec.encodeCanonicalJSONString(privacyPolicySpec, prettyPrinted: true)
    }

    // MARK: - Storage Usage & Cleanup (Lazy)

    public func refreshStorageUsage() async {
        guard !storageBusy else { return }
        storageBusy = true
        defer { storageBusy = false }
        let period = selectedCleanupPeriod
        let protection = cleanupProtectionOptions
        do {
            async let reportTask = repository.storageUsageReport()
            async let previewTask = repository.previewStorageCleanup(period: period, protection: protection)
            async let countsTask = repository.selectiveCleanupCounts()
            async let policyTask = repository.autoCleanupPolicy()
            async let autoStatusTask = repository.lastAutoCleanupStatus()
            let (report, preview, counts, policy, autoStatus) = try await (
                reportTask, previewTask, countsTask, policyTask, autoStatusTask
            )
            storageReport = report
            storagePreview = preview
            selectiveCounts = counts
            autoCleanupPolicy = policy
            autoCleanupStatus = autoStatus
            isStorageDirty = false
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func refreshStoragePreview(
        for period: StorageCleanupPeriod,
        protection: StorageProtectionOptions? = nil
    ) async {
        let activeProtection = protection ?? cleanupProtectionOptions
        do {
            let preview = try await repository.previewStorageCleanup(period: period, protection: activeProtection)
            guard selectedCleanupPeriod == period, cleanupProtectionOptions == activeProtection else { return }
            storagePreview = preview
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func executeStorageCleanup(
        _ period: StorageCleanupPeriod,
        protection: StorageProtectionOptions? = nil
    ) async {
        guard !storageBusy else { return }
        storageBusy = true
        storageResultMessage = nil
        defer { storageBusy = false }
        let effectiveProtection = period.isClearAll ? .none : (protection ?? cleanupProtectionOptions)
        do {
            let outcome = try await repository.performStorageCleanup(period: period, protection: effectiveProtection)
            let integrityNote = outcome.integrityOK ? "Integrity verified." : "Integrity warning."
            let msg = "Removed \(outcome.removedObservations) alert(s), reclaimed \(outcome.formattedReclaimedBytes). \(integrityNote)"
            storageResultMessage = msg
            lastToastMessage = msg
            storageBusy = false
            await refreshStorageUsage()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Automatic Scheduled Cleanup (Issue #333)

    public struct AutoCleanupConfirmation: Equatable {
        public let proposedPolicy: AutoCleanupPolicy
        public let preview: StorageCleanupPreview
        public let isInitialEnable: Bool
    }

    public var lastAutoCleanupStatusText: String? {
        guard let lastRunAt = autoCleanupStatus.lastRunAt else { return nil }
        let formatted = Date(timeIntervalSince1970: lastRunAt).formatted(date: .abbreviated, time: .shortened)
        let count = autoCleanupStatus.lastRemovedCount
        if count == 0 {
            return "\(formatted) · nothing to remove"
        }
        return "\(formatted) · \(count.formatted()) removed"
    }

    public func refreshAutoCleanupState() async {
        do {
            async let policyTask = repository.autoCleanupPolicy()
            async let statusTask = repository.lastAutoCleanupStatus()
            let (policy, status) = try await (policyTask, statusTask)
            autoCleanupPolicy = policy
            autoCleanupStatus = status
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func proposeAutoCleanup(
        enabled: Bool? = nil,
        period: StorageCleanupPeriod? = nil,
        protection: StorageProtectionOptions? = nil,
        onConfirm: @escaping (AutoCleanupConfirmation) -> Void
    ) {
        guard !storageBusy else { return }
        let current = autoCleanupPolicy
        let resolvedPeriod = (period ?? current.period).isClearAll ? .olderThan30Days : (period ?? current.period)
        let proposed = AutoCleanupPolicy(
            enabled: enabled ?? current.enabled,
            period: resolvedPeriod,
            protection: protection ?? current.protection,
            updatedAt: current.updatedAt,
            originDeviceID: current.originDeviceID
        )
        let isInitialEnable = !current.enabled && proposed.enabled
        guard proposed.isMoreDestructive(than: current) else {
            Task { await commitAutoCleanupPolicy(proposed, runImmediately: false) }
            return
        }
        Task {
            do {
                let preview = try await repository.previewStorageCleanup(
                    period: proposed.period,
                    protection: proposed.protection
                )
                if preview.removableObservationCount > 0 {
                    onConfirm(AutoCleanupConfirmation(
                        proposedPolicy: proposed,
                        preview: preview,
                        isInitialEnable: isInitialEnable
                    ))
                } else {
                    await commitAutoCleanupPolicy(proposed, runImmediately: true)
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    public func commitAutoCleanupPolicy(_ policy: AutoCleanupPolicy, runImmediately: Bool) async {
        guard !storageBusy else { return }
        storageBusy = true
        storageResultMessage = nil
        do {
            let saved = try await repository.saveAutoCleanupPolicy(
                enabled: policy.enabled,
                period: policy.period,
                protection: policy.protection
            )
            autoCleanupPolicy = saved
            if runImmediately && saved.enabled {
                let execution = try await repository.runAutomaticCleanupIfNeeded(force: true)
                if let result = execution.result, result.removedObservations > 0 {
                    let msg = "Automatic cleanup removed \(result.removedObservations) alert(s) and reclaimed \(result.formattedReclaimedBytes)."
                    storageResultMessage = msg
                    lastToastMessage = msg
                }
            }
            autoCleanupStatus = try await repository.lastAutoCleanupStatus()
            storageBusy = false
            onSyncStateChanged?()
            await refreshStorageUsage()
        } catch {
            storageBusy = false
            errorMessage = error.localizedDescription
        }
    }

    public func runAutomaticCleanupIfDue(afterSyncSettle: Bool) async {
        guard !storageBusy else { return }
        if afterSyncSettle && isSyncPaired {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
        }
        guard !Task.isCancelled, !storageBusy else { return }
        do {
            let execution = try await repository.runAutomaticCleanupIfNeeded(force: false)
            autoCleanupPolicy = execution.policy
            autoCleanupStatus = try await repository.lastAutoCleanupStatus()
            if execution.ran, let result = execution.result, result.removedObservations > 0 {
                onSyncStateChanged?()
            }
        } catch {
            // Non-fatal background check; surface only on explicit user actions.
        }
    }

    func clearError() {
        errorMessage = nil
    }

    func updateSyncProgress(isSyncing: Bool) {
        self.isSyncing = isSyncing
    }

    func recordSyncResult(syncedAt: Date?, summary: String?, error: String?) {
        self.lastSyncedAt = syncedAt
        self.lastSyncSummary = summary
        self.lastSyncError = error
        if let error {
            self.errorMessage = "CloudKit sync: \(error)"
        } else {
            self.errorMessage = nil
        }
    }

    func setStorageBusy(_ busy: Bool) {
        self.storageBusy = busy
    }

    func setStorageResultMessage(_ message: String?) {
        self.storageResultMessage = message
        if let message {
            self.lastToastMessage = message
            self.onToast?(message)
        }
    }

    func setError(_ message: String?) {
        self.errorMessage = message
    }

    // MARK: - StoreChangeBus Subscription

    private func startObservingChangeBus() {
        let stream = changeBus.events(matching: [.sync, .settings, .rules])
        busTask = Task { @MainActor [weak self] in
            for await domains in stream {
                guard let self, !Task.isCancelled else { break }
                self.isDirty = true
                self.isStorageDirty = true
                if !domains.isDisjoint(with: [.settings]) {
                    self.areLogsDirty = true
                }
                if self.isActive {
                    self.scheduleCoreReload()
                }
                if self.isDiagnosticsActive && self.areLogsDirty {
                    self.scheduleLogsReload()
                }
                if self.isStorageActive {
                    await self.refreshStorageUsage()
                }
            }
        }
    }

    private func scheduleCoreReload() {
        coreReloadTask?.cancel()
        isLoadingCoreState = true
        coreReloadTask = Task { @MainActor [weak self] in
            await self?.performCoreReload()
        }
    }

    private func scheduleLogsReload(limit: Int = 50) {
        logsReloadTask?.cancel()
        logsReloadTask = Task { @MainActor [weak self] in
            await self?.performLogsReload(limit: limit)
        }
    }
}
