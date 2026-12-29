#if os(macOS)
import AppKit
import ApplicationServices
import Foundation
import NotifdexArchive
import NotifdexConnectors
import NotifdexCore
import NotifdexLocalCollectors
import NotifdexMac
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

enum MenuBarDeepLink: Equatable {
    case inbox(unreadOnly: Bool, app: String?)
    case today
    case flagged
    case alert(Int64)
    case appearanceStudio
    case settings
    case privacy
}

struct PrivacyAgentPreviewCounts: Equatable, Sendable {
    let allowed: Int
    let redacted: Int
    let blocked: Int
    let evaluatedTotal: Int
}

private struct PrivacyProbeSnapshot: Sendable {
    let now: Double
    let axGranted: Bool
    let fdaGranted: Bool
    let fileSecurity: [PrivacyFileSecurityStatus]
    let mcpInstalled: Bool
    let onDiskDigest: String?
    let auditSummary: PrivacyAuditSummary
    let localDeviceID: String?
    let localPaired: Bool
    let autoSync: Bool
    let devices: [SyncDeviceRecord]
    let prunedBefore: Double?
    let obsCount: Int
    let dbBytes: Int64
    let storageReport: StorageUsageReport?
    let previewCounts: PrivacyAgentPreviewCounts?
    let ckEntitled: Bool
    let ckAccountStatus: PrivacyCloudKitAccountStatus
}

struct PrivacyChangePlanPresentation: Identifiable {
    let id = UUID()
    let title: String
    let subtitle: String?
    let plan: PrivacyChangePlan
    let dryRunDeltaSummary: String?
    let postApplyAction: (() -> Void)?

    var requiresExplicitAcknowledgment: Bool {
        if plan.disclosures.contains(.safeguardDisabledWarning) {
            return true
        }
        if plan.disclosures.contains(.legacyUnrestrictedMigration) && plan.overallDirection == .widening {
            return true
        }
        if plan.wideningChanges.count >= 2 {
            return true
        }
        return false
    }

    var isElevatedRisk: Bool {
        requiresExplicitAcknowledgment
            || plan.irreversibility == .downstreamIrreversible
    }
}

struct PrivacySyncTightenPrompt: Identifiable {
    let id = UUID()
    let targetPreset: PrivacyPosturePreset?
    let hasPreviouslySynced: Bool
    let title: String
    let message: String
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()
    @Published var state = AppCaptureState()
    @Published private var savingCount = 0
    @Published var uiError: String?
    @Published var onboardingDismissed: Bool = UserDefaults.standard.bool(forKey: "notifdex.macos.onboardingDismissed")
    @Published var onboardingIPhoneAcknowledged: Bool = UserDefaults.standard.bool(forKey: "notifdex.macos.onboardingIPhoneAcknowledged")
    @Published var onboardingUpdateCheckDecided: Bool = UserDefaults.standard.bool(forKey: "notifdex.macos.onboardingUpdateCheckDecided")
    @Published var showingOnboardingChecklist = false
    @Published var sidebarCollapsed: Bool = UserDefaults.standard.bool(forKey: "notifdex.macos.sidebarCollapsed")
    @Published var inspectorAvailable = true
    @Published var inspectorToggleRequestID = 0
    @Published var toggleReadRequestID = 0
    private var accessibilityPromptPolicy = AccessibilityPromptPolicy()

    var saving: Bool { savingCount > 0 }
    @Published var loginEnabled = false
    @Published var loginPending = false
    // Keep the form draft in the window's model. The standalone macOS
    // Command Line Tools may lack the SwiftUI State macro plugin.
    @Published var customLabel = ""
    @Published var showingCollectionStatus = false
    @Published var showingKeyboardShortcuts = false
    @Published var activeUtilityModal: UtilityModalKind?
    @Published var settingsTab: SettingsModalTab = .recovery
    @Published var showingRecoveryDiagnostics = false
    @Published var syncPaired = false
    @Published var autoSyncEnabled = true
    @Published var syncDevices: [SyncDeviceRecord] = []
    @Published var syncBusy = false
    @Published var syncMessage: String?
    @Published var syncError: String?
    @Published var lastSyncedAt: Date?
    @Published var syncDataRevision = 0
    @Published var forwardingHealth: MacForwardingHealthReport?
    @Published var storageReport: StorageUsageReport?
    @Published var storagePreview: StorageCleanupPreview?
    @Published var selectedCleanupPeriod: StorageCleanupPeriod = .olderThan90Days
    @Published var cleanupProtectionOptions: StorageProtectionOptions = .all
    @Published var showingCleanupProtectionOptions = false
    @Published var confirmingStorageCleanup: StorageCleanupPreview?
    @Published var autoCleanupPolicy: AutoCleanupPolicy = .disabled
    @Published var autoCleanupStatus: AutoCleanupRunStatus = AutoCleanupRunStatus(lastRunAt: nil, lastRemovedCount: 0)
    @Published var showingAutoCleanupProtectionOptions = false
    @Published var confirmingAutoCleanup: AutoCleanupConfirmationPresentation?
    @Published var showingStorageBreakdown = false
    @Published var storageBusy = false
    @Published var storageResultMessage: String?
    @Published var storageError: String?
    @Published var agentAccessPolicy: AgentReadPolicy = AgentReadPolicy.defaultSecure(enabled: false)
    @Published var agentAccessWorkspaces: [WorkspaceRecord] = []
    @Published var agentAccessStatusMessage: String?
    @Published var agentAccessError: String?
    @Published var archiveAccounts: [ConnectorAccount] = []
    @Published var syncingArchiveAccountIDs: Set<String> = []
    @Published var archiveThreadRefreshRevision: Int = 0
    @Published var localCollectorSources: [MacLocalCollectorSourceState] = MacLocalCollectorSourceState.defaultSources()
    @Published var localCollectorsHasFullDiskAccess: Bool = false
    @Published var syncingLocalCollectorIDs: Set<String> = []
    private var localCollectorLastSummaries: [String: LocalDBCollectionSummary] = [:]
    private var localCollectorLastErrorCodes: [String: String] = [:]
    @Published var pendingAgentsWorkspaceRequestID = 0
    @Published var pendingPrivacyWorkspaceRequestID = 0
    @Published var privacyRuntimeStatus: PrivacyRuntimeStatus = PrivacyRuntimeStatus(platform: .macOS)
    @Published var privacyDriftReport: PrivacyDriftReport = PrivacyDriftReport()
    @Published var privacyProbing = false
    @Published var privacyStatusMessage: String?
    @Published var privacyError: String?
    @Published var privacyPreviewCounts: PrivacyAgentPreviewCounts?
    @Published var localPrunedBefore: Double?
    @Published var localSyncDeviceID: String?
    @Published var pendingPrivacyPlan: PrivacyChangePlanPresentation?
    @Published var pendingPrivacyPlanAcknowledged = false
    @Published var pendingSyncTightenPrompt: PrivacySyncTightenPrompt?
    @Published var pendingDeepLink: MenuBarDeepLink?
    @Published var menuBarCounts = MenuBarCounts()
    @Published var menuBarSnapshot = MenuBarSnapshot()
    @Published var menuBarPopoverOpen = false
    @Published var menuBarBusy = false
    @Published var updateCheckCache: UpdateCheckCache = AppModel.loadUpdateCheckCache()
    @Published var updateCheckInFlight = false
    @Published var updateCheckStatusMessage: String?
    @Published var updateCheckError: String?
    @Published var updateBrewCopied = false
    private let updateChecker = UpdateChecker()
    private let loginQueue = DispatchQueue(label: "com.notifdex.login", qos: .utility)
    let worker: CaptureWorker
    let appearance: AppearanceSettings
    private let databaseURL: URL
    private let archiveBackend: MacArchiveBackend
    private var lastArchiveSyncAttemptAt: Date?
    private var archiveSyncTask: Task<Void, Never>?
    private var sleepObservers: [NSObjectProtocol] = []
    private var activeObserver: NSObjectProtocol?
    private var autoCleanupTimer: Timer?
    private var lastObservedCaptureAt: Date?
    private var autoSyncEngine: AutoSyncEngine?

    init() {
        let smoke = CommandLine.arguments.contains("--smoke-test")
        let directory = smoke
            ? FileManager.default.temporaryDirectory.appendingPathComponent("notifdex-smoke-" + UUID().uuidString)
            : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Notifdex")
        databaseURL = directory.appendingPathComponent("capture.db")
        let archiveURL = smoke
            ? directory.appendingPathComponent("archive.sqlite")
            : AgentAccessSettingsStore.defaultArchiveDatabaseURL()
        archiveBackend = MacArchiveBackend(databaseURL: archiveURL)
        worker = CaptureWorker(directory: directory)
        appearance = AppearanceSettings(directory: directory)
        if smoke {
            sidebarCollapsed = false
            // Exercise real startup/storage without touching user data or navigating UI.
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                var settings = CaptureSettings(sourceID: "synthetic-smoke")
                settings.paused = true
                settings.automaticRecovery = false
                try AppSettingsStore(url: directory.appendingPathComponent("settings.json")).save(settings)
            } catch { smokeTrace("fixture failed: \(error)") }
        }
        start()
        guard !smoke else { return }
        let center = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        sleepObservers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.worker.setSleeping(true) }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.worker.setSleeping(false)
                    self?.triggerAutoSync(.foreground)
                    self?.scheduleDebouncedArchiveSyncIfDue()
                    self?.checkForUpdatesInBackgroundIfDue()
                    self?.runAutomaticCleanupIfDue(afterSyncSettle: true)
                }
            },
            center.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.worker.setScreenLocked(CaptureWorker.systemScreenLocked())
                }
            },
            center.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.worker.setScreenLocked(true) }
            },
            center.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.worker.setScreenLocked(false)
                    self?.triggerAutoSync(.foreground)
                }
            },
            distributed.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.worker.setScreenLocked(true) }
            },
            distributed.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.worker.setScreenLocked(false)
                    self?.triggerAutoSync(.foreground)
                }
            }
        ]
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if AXIsProcessTrusted() && !self.state.permissionGranted {
                    self.state.permissionGranted = true
                }
                self.worker.refreshFullDiskAccess()
                self.triggerAutoSync(.foreground)
                self.scheduleDebouncedArchiveSyncIfDue()
                self.refreshPrivacyStatus()
                self.checkForUpdatesInBackgroundIfDue()
                self.runAutomaticCleanupIfDue(afterSyncSettle: false)
            }
        }
        setupAutoSyncEngine()
        setupAutoCleanupTimer()
        refreshAgentAccess()
        refreshSyncState()
        refreshAutoCleanupState()
        refreshPrivacyStatus()
    }

    func start() {
        worker.start { [weak self] value in
            guard let self else { return }
            let becameReady = value.ready && !self.state.ready
            let totalChanged = value.total != self.state.total
            self.state = value
            if value.ready { smokeTrace("real worker ready") }
            if let savedAt = value.lastSavedAt, savedAt != self.lastObservedCaptureAt {
                self.lastObservedCaptureAt = savedAt
                self.triggerAutoSync(.localCapture)
                self.refreshMenuBarData()
            } else if becameReady || totalChanged {
                self.refreshMenuBarData()
            }
            if becameReady {
                self.refreshAutoCleanupState()
                self.refreshPrivacyStatus()
                self.checkForUpdatesInBackgroundIfDue()
                self.runAutomaticCleanupIfDue(afterSyncSettle: true)
            } else {
                self.recomputePrivacyDriftLocally()
            }
        }
    }

    func change(_ update: @escaping (inout CaptureSettings) throws -> Void, onSuccess: @escaping () -> Void = {}) {
        savingCount += 1
        worker.updateSettings(update) { [weak self] in
            guard let self else { return }
            self.savingCount = max(0, self.savingCount - 1)
            if self.state.error == nil { onSuccess() }
        }
    }

    func permission() {
        let trusted = AXIsProcessTrusted()
        if trusted {
            state.permissionGranted = true
            return
        }
        let action = accessibilityPromptPolicy.nextAction(isTrusted: false)
        if action.shouldTriggerSystemPrompt {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        if action.shouldOpenSystemSettings,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func openNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    var onboardingProgress: MacOnboardingProgress {
        MacOnboardingProgress(
            permissionGranted: state.permissionGranted,
            enabledApps: state.settings?.apps.filter(\.enabled).map(\.name) ?? [],
            totalCaptured: state.total,
            iphoneStepAcknowledged: onboardingIPhoneAcknowledged,
            updateCheckPreferenceDecided: onboardingUpdateCheckDecided || automaticUpdateChecksEnabled,
            dismissed: onboardingDismissed
        )
    }

    var shouldShowOnboardingChecklist: Bool {
        showingOnboardingChecklist || (state.ready && onboardingProgress.shouldShowBanner)
    }

    func dismissOnboarding() {
        onboardingDismissed = true
        showingOnboardingChecklist = false
        UserDefaults.standard.set(true, forKey: "notifdex.macos.onboardingDismissed")
    }

    func reopenOnboarding() {
        onboardingDismissed = false
        showingOnboardingChecklist = true
        UserDefaults.standard.set(false, forKey: "notifdex.macos.onboardingDismissed")
    }

    func acknowledgeIPhoneStep() {
        onboardingIPhoneAcknowledged = true
        UserDefaults.standard.set(true, forKey: "notifdex.macos.onboardingIPhoneAcknowledged")
    }

    func markUpdateCheckOnboardingDecided() {
        onboardingUpdateCheckDecided = true
        if !CommandLine.arguments.contains("--smoke-test") {
            UserDefaults.standard.set(true, forKey: "notifdex.macos.onboardingUpdateCheckDecided")
        }
    }

    func enableAutomaticUpdateChecksFromOnboarding() {
        requestAutomaticUpdateChecksChange(true) { [weak self] in
            self?.markUpdateCheckOnboardingDecided()
        }
    }

    func keepAutomaticUpdateChecksOffFromOnboarding() {
        markUpdateCheckOnboardingDecided()
    }

    func setSidebarCollapsed(_ collapsed: Bool) {
        guard sidebarCollapsed != collapsed else { return }
        sidebarCollapsed = collapsed
        if !CommandLine.arguments.contains("--smoke-test") {
            UserDefaults.standard.set(collapsed, forKey: "notifdex.macos.sidebarCollapsed")
        }
    }

    func toggleSidebar() {
        setSidebarCollapsed(!sidebarCollapsed)
    }

    func toggleInspector() {
        guard inspectorAvailable else { return }
        inspectorToggleRequestID += 1
    }

    func toggleSelectedRead() {
        guard inspectorAvailable else { return }
        toggleReadRequestID += 1
    }

    func setLogin(_ enabled: Bool) {
        guard !loginPending else { return }
        loginPending = true
        loginQueue.async { [weak self] in
            var failure: String?
            do {
                if enabled { try SMAppService.mainApp.register() }
                else { try SMAppService.mainApp.unregister() }
            } catch { failure = "Launch at login: \(error.localizedDescription)" }
            let status = SMAppService.mainApp.status
            let message = failure ?? (status == .requiresApproval
                ? "Approve Notifdex in System Settings → General → Login Items." : nil)
            onAppMainLoop {
                self?.loginEnabled = status == .enabled
                self?.uiError = message
                self?.loginPending = false
            }
        }
    }

    func refreshLoginState() {
        guard !loginPending else { return }
        loginQueue.async { [weak self] in
            let enabled = SMAppService.mainApp.status == .enabled
            onAppMainLoop { self?.loginEnabled = enabled }
        }
    }

    var pauseBinding: Binding<Bool> {
        Binding(get: { self.state.settings?.paused ?? false },
                set: { paused in self.change { $0.paused = paused } })
    }

    var recoveryEnabled: Bool {
        state.recoveryBlocker == nil
    }

    var recoveryPresentation: RecoveryStatusPresentation {
        RecoveryStatusPresentation.describe(
            recovering: state.recovering,
            recoveryStatus: state.recoveryStatus,
            recoveryError: state.recoveryError,
            recoveryBlocker: state.recoveryBlocker,
            mode: state.recoveryMode,
            iosSyncFresh: state.iosSyncFresh
        )
    }

    private func pushIOSSyncFreshnessToWorker() {
        let pairedIOSDevices = syncDevices.filter { device in
            (device.platform == .iphone || device.platform == .ipad) && device.status == .paired
        }
        let hasPairedIOSPeer = syncPaired && !pairedIOSDevices.isEmpty
        let deviceLatest = pairedIOSDevices.compactMap(\.lastSyncedAt).max()
        let latestSync = [lastSyncedAt?.timeIntervalSince1970, deviceLatest].compactMap { $0 }.max()
        worker.updateIOSSyncFreshness(
            IOSSyncFreshness(hasPairedIOSPeer: hasPairedIOSPeer, lastSyncedAt: latestSync)
        )
    }

    func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    func openSystemAnalyticsSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Analytics") {
            NSWorkspace.shared.open(url)
        }
    }

    func openAppleAccountSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preferences.AppleIDPrefPane") {
            NSWorkspace.shared.open(url)
        }
    }

    var enabledAppCount: Int {
        state.settings?.apps.filter(\.enabled).count ?? 0
    }

    func openUtilityModal(_ kind: UtilityModalKind) {
        showingCollectionStatus = false
        showingKeyboardShortcuts = false
        appearance.showingStudio = false
        if kind != .settings || settingsTab != .storage {
            confirmingStorageCleanup = nil
        }
        activeUtilityModal = kind
    }

    func toggleKeyboardShortcuts() {
        if showingKeyboardShortcuts {
            showingKeyboardShortcuts = false
        } else {
            showingCollectionStatus = false
            appearance.showingStudio = false
            activeUtilityModal = nil
            confirmingStorageCleanup = nil
            showingKeyboardShortcuts = true
        }
    }

    func dismissKeyboardShortcuts() {
        showingKeyboardShortcuts = false
    }

    func openSettings(tab: SettingsModalTab) {
        settingsTab = tab
        openUtilityModal(.settings)
    }

    func selectSettingsTab(_ tab: SettingsModalTab) {
        settingsTab = tab
        if tab != .storage {
            confirmingStorageCleanup = nil
        }
    }

    func toggleUtilityModal(_ kind: UtilityModalKind) {
        if activeUtilityModal == kind {
            dismissUtilityModal()
        } else {
            openUtilityModal(kind)
        }
    }

    func dismissUtilityModal() {
        activeUtilityModal = nil
        confirmingStorageCleanup = nil
    }

    func revealDataFolder() {
        NSWorkspace.shared.activateFileViewerSelecting([worker.directory])
    }

    private func setupAutoSyncEngine() {
        #if canImport(CloudKit)
        let path = databaseURL.path
        autoSyncEngine = AutoSyncEngine(
            debounceSeconds: 3.0,
            baseBackoffSeconds: 15.0,
            maxBackoffSeconds: 300.0,
            maxFailureStreak: 5,
            periodicIntervalSeconds: 45.0,
            syncAction: {
                let store = try CaptureStore(path: path)
                let deviceID = try store.localSyncDeviceID()
                let coordinator = HybridSyncCoordinator(store: store, transport: CloudKitSyncTransport())
                return try await coordinator.syncNow(localDeviceID: deviceID)
            },
            onSyncCompleted: { [weak self] result in
                Task { @MainActor in
                    guard let self else { return }
                    self.lastSyncedAt = Date(timeIntervalSince1970: result.syncedAt)
                    self.syncError = nil
                    if result.pushedObservations > 0 || result.pushedHideRules > 0 || result.applied.hasChanges {
                        self.syncMessage = "Synced: pushed \(result.pushedObservations) alerts (\(result.pushedHideRules) rules), pulled \(result.applied.insertedObservations) new alerts & \(result.applied.appliedHideRules) rule updates."
                    } else {
                        self.syncMessage = "Up to date with iCloud."
                    }
                    if result.applied.hasChanges {
                        self.syncDataRevision += 1
                    }
                    if result.applied.appliedAutoCleanupPolicy {
                        self.refreshAutoCleanupState()
                    }
                    self.refreshSyncMetadataOnly()
                }
            },
            onSyncFailed: { [weak self] error in
                Task { @MainActor in
                    self?.syncError = "CloudKit sync: \(error.localizedDescription)"
                }
            },
            onPhaseChanged: { [weak self] phase in
                Task { @MainActor in
                    self?.syncBusy = (phase == .running)
                }
            }
        )
        #endif
    }

    func notifyLocalWorkflowChanged() {
        refreshMenuBarData()
        triggerAutoSync(.localEdit)
    }

    func triggerAutoSync(_ reason: AutoSyncTrigger) {
        guard let engine = autoSyncEngine else { return }
        Task {
            await engine.trigger(reason)
        }
    }

    private func configureAutoSync(paired: Bool, autoEnabled: Bool) {
        #if canImport(CloudKit)
        let entitled = CloudKitSyncTransport().hasCloudKitEntitlement()
        let effectiveAuto = paired && autoEnabled && entitled
        if let engine = autoSyncEngine {
            Task {
                await engine.configure(paired: paired, autoEnabled: effectiveAuto)
            }
        }
        if effectiveAuto {
            Task {
                try? await CloudKitSyncTransport().ensureDatabaseSubscription()
            }
        }
        #endif
    }

    private func refreshSyncMetadataOnly() {
        let path = databaseURL.path
        let enabledApps = state.settings?.allowedLabels ?? []
        loginQueue.async { [weak self] in
            do {
                let store = try CaptureStore(path: path)
                let deviceID = try store.localSyncDeviceID()
                let devices = try store.syncDevices()
                let health = try store.macForwardingHealth(localDeviceID: deviceID, enabledApps: enabledApps)
                onAppMainLoop {
                    self?.syncDevices = devices
                    self?.forwardingHealth = health
                    self?.pushIOSSyncFreshnessToWorker()
                }
            } catch {
                onAppMainLoop { self?.syncError = error.localizedDescription }
            }
        }
    }

    func refreshSyncState() {
        let path = databaseURL.path
        let enabledApps = state.settings?.allowedLabels ?? []
        loginQueue.async { [weak self] in
            do {
                let store = try CaptureStore(path: path)
                let deviceID = try store.localSyncDeviceID()
                let paired = try store.canDeviceSync(deviceID)
                let autoEnabled = try store.isAutoSyncEnabled()
                let devices = try store.syncDevices()
                let health = try store.macForwardingHealth(localDeviceID: deviceID, enabledApps: enabledApps)
                onAppMainLoop {
                    self?.syncPaired = paired
                    self?.autoSyncEnabled = autoEnabled
                    self?.syncDevices = devices
                    self?.forwardingHealth = health
                    self?.configureAutoSync(paired: paired, autoEnabled: autoEnabled)
                    self?.pushIOSSyncFreshnessToWorker()
                    self?.recomputePrivacyDriftLocally()
                }
            } catch {
                onAppMainLoop { self?.syncError = error.localizedDescription }
            }
        }
    }

    func setAutoSyncEnabled(_ enabled: Bool) {
        let path = databaseURL.path
        loginQueue.async { [weak self] in
            do {
                let store = try CaptureStore(path: path)
                try store.setAutoSyncEnabled(enabled)
                let deviceID = try store.localSyncDeviceID()
                let paired = try store.canDeviceSync(deviceID)
                onAppMainLoop {
                    self?.autoSyncEnabled = enabled
                    self?.configureAutoSync(paired: paired, autoEnabled: enabled)
                    self?.recomputePrivacyDriftLocally()
                }
            } catch {
                onAppMainLoop { self?.syncError = error.localizedDescription }
            }
        }
    }

    func enableCloudKitSync() {
        let path = databaseURL.path
        let hostName = Host.current().localizedName ?? "Mac"
        loginQueue.async { [weak self] in
            do {
                let store = try CaptureStore(path: path)
                let deviceID = try store.localSyncDeviceID()
                try store.pairDevice(deviceID: deviceID, displayName: hostName, platform: .mac)
                let autoEnabled = try store.isAutoSyncEnabled()
                let devices = try store.syncDevices()
                onAppMainLoop {
                    self?.syncPaired = true
                    self?.autoSyncEnabled = autoEnabled
                    self?.syncDevices = devices
                    self?.syncError = nil
                    self?.syncMessage = "Mac paired for opt-in iCloud Sync."
                    self?.configureAutoSync(paired: true, autoEnabled: autoEnabled)
                    self?.recomputePrivacyDriftLocally()
                    self?.refreshPrivacyStatus()
                }
            } catch {
                onAppMainLoop { self?.syncError = error.localizedDescription }
            }
        }
    }

    func revokeSyncDevice(_ deviceID: String) {
        let path = databaseURL.path
        loginQueue.async { [weak self] in
            do {
                let store = try CaptureStore(path: path)
                try store.revokeDevice(deviceID)
                let localID = try store.localSyncDeviceID()
                let paired = try store.canDeviceSync(localID)
                let autoEnabled = try store.isAutoSyncEnabled()
                let devices = try store.syncDevices()
                onAppMainLoop {
                    self?.syncPaired = paired
                    self?.syncDevices = devices
                    self?.syncError = nil
                    self?.syncMessage = "Device revoked. Local observations remain intact."
                    self?.configureAutoSync(paired: paired, autoEnabled: autoEnabled)
                    self?.recomputePrivacyDriftLocally()
                    self?.refreshPrivacyStatus()
                }
            } catch {
                onAppMainLoop { self?.syncError = error.localizedDescription }
            }
        }
    }

    func syncNowWithCloudKit() {
        #if canImport(CloudKit)
        syncError = nil
        if let engine = autoSyncEngine {
            Task {
                await engine.trigger(.manual)
            }
            return
        }
        guard !syncBusy else { return }
        syncBusy = true
        let path = databaseURL.path
        let enabledApps = state.settings?.allowedLabels ?? []
        Task {
            defer {
                Task { @MainActor in self.syncBusy = false }
            }
            do {
                let store = try CaptureStore(path: path)
                let deviceID = try store.localSyncDeviceID()
                let coordinator = HybridSyncCoordinator(store: store, transport: CloudKitSyncTransport())
                let result = try await coordinator.syncNow(localDeviceID: deviceID)
                let devices = try store.syncDevices()
                let health = try store.macForwardingHealth(localDeviceID: deviceID, enabledApps: enabledApps)
                await MainActor.run {
                    self.syncDevices = devices
                    self.forwardingHealth = health
                    self.lastSyncedAt = Date(timeIntervalSince1970: result.syncedAt)
                    self.pushIOSSyncFreshnessToWorker()
                    self.syncMessage = "Synced: pushed \(result.pushedObservations) alerts, pulled \(result.applied.insertedObservations) new."
                    self.syncError = nil
                    if result.applied.hasChanges {
                        self.syncDataRevision += 1
                    }
                    if result.applied.appliedAutoCleanupPolicy {
                        self.refreshAutoCleanupState()
                    }
                }
            } catch {
                await MainActor.run {
                    self.syncError = "CloudKit sync: \(error.localizedDescription)"
                }
            }
        }
        #else
        syncError = "CloudKit is unavailable in this build."
        #endif
    }

    // MARK: - Storage Usage & Cleanup (Issue #110)

    private var storageMediaURLs: [URL] {
        [appearance.backdropURL]
    }

    // MARK: - Local Agent Access (Issues #200 / #193)

    private var agentAccessSettingsURL: URL {
        databaseURL.deletingLastPathComponent().appendingPathComponent("agent-access.json")
    }

    var agentAuditDatabaseURL: URL {
        databaseURL.deletingLastPathComponent().appendingPathComponent("mcp-audit.db")
    }

    var agentMCPCommand: String {
        if FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/notifdex-mcp")
            || FileManager.default.isExecutableFile(atPath: "/usr/local/bin/notifdex-mcp") {
            return "notifdex-mcp"
        }
        let bundledHelper = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/notifdex-mcp").path
        if FileManager.default.isExecutableFile(atPath: bundledHelper) {
            return bundledHelper
        }
        return "notifdex-mcp"
    }

    func openAgentsWorkspace() {
        dismissUtilityModal()
        pendingAgentsWorkspaceRequestID += 1
    }

    func openPrivacyWorkspace() {
        dismissUtilityModal()
        pendingPrivacyWorkspaceRequestID += 1
    }

    // MARK: - Privacy Control Plane (Issue #356)

    var currentPrivacySpec: PrivacyPolicySpec {
        PrivacyPolicyProjection.projectMacOS(
            captureSettings: state.settings,
            syncPaired: syncPaired,
            autoSyncEnabled: autoSyncEnabled,
            localPrunedBefore: localPrunedBefore,
            agentPolicy: agentAccessPolicy,
            autoCleanupPolicy: autoCleanupPolicy
        )
    }

    var currentPrivacyPreset: PrivacyPosturePreset {
        PrivacyPolicyProjection.classifiedPreset(for: currentPrivacySpec)
    }

    func recomputePrivacyDriftLocally() {
        var status = privacyRuntimeStatus
        status.captureReady = state.ready
        status.capturePaused = state.settings?.paused ?? false
        status.accessibilityGranted = state.permissionGranted
        status.silentDatabaseRecoveryActive = (state.recoveryMode == .silentDatabase)
        status.captureError = state.error
        status.observationCount = state.total
        status.localDevicePaired = syncPaired
        status.autoSyncActive = syncPaired && autoSyncEnabled && status.cloudKitEntitled
        status.syncDevices = syncDevices
        status.lastSyncError = syncError
        status.localPrunedBefore = localPrunedBefore
        status.agentPolicyInMemoryDigest = PrivacyPolicyCodec.policyDigest(agentAccessPolicy)
        privacyRuntimeStatus = status
        privacyDriftReport = PrivacyDriftEvaluator.evaluate(spec: currentPrivacySpec, status: status)
    }

    func refreshPrivacyStatus() {
        guard !CommandLine.arguments.contains("--smoke-test") else { return }
        guard !privacyProbing else { return }
        privacyProbing = true
        privacyError = nil

        let dir = worker.directory
        let dbURL = databaseURL
        let settingsURL = dir.appendingPathComponent("settings.json")
        let agentURL = agentAccessSettingsURL
        let auditURL = agentAuditDatabaseURL
        let mediaURLs = storageMediaURLs
        let inMemoryPolicy = agentAccessPolicy
        let inMemoryDigest = PrivacyPolicyCodec.policyDigest(inMemoryPolicy)
        let captureReady = state.ready
        let capturePaused = state.settings?.paused ?? false
        let captureError = state.error
        let lastSyncError = syncError
        let bundledHelperPath = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/notifdex-mcp").path

        Task { [weak self] in
            let snap = await Task.detached(priority: .utility) { () -> PrivacyProbeSnapshot in
                let now = Date().timeIntervalSince1970
                let axGranted = AXIsProcessTrusted()
                let fdaGranted = UserNotedRecoveryReader.isReadable()

                let fileTargets: [(String, URL)] = [
                    ("capture.db", dbURL),
                    ("settings.json", settingsURL),
                    ("agent-access.json", agentURL),
                    ("mcp-audit.db", auditURL)
                ]
                let fileSecurity: [PrivacyFileSecurityStatus] = fileTargets.map { name, url in
                    Self.probeFileSecurity(fileName: name, url: url)
                }

                let mcpInstalled = FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/notifdex-mcp")
                    || FileManager.default.isExecutableFile(atPath: "/usr/local/bin/notifdex-mcp")
                    || FileManager.default.isExecutableFile(atPath: bundledHelperPath)

                let onDiskDigest: String?
                if FileManager.default.fileExists(atPath: agentURL.path),
                   let onDiskPolicy = try? AgentAccessSettingsStore(url: agentURL).load() {
                    onDiskDigest = PrivacyPolicyCodec.policyDigest(onDiskPolicy)
                } else {
                    onDiskDigest = inMemoryDigest
                }

                // Audit 7-day summary
                var auditSummary = PrivacyAuditSummary(auditDatabasePresent: FileManager.default.fileExists(atPath: auditURL.path))
                if FileManager.default.fileExists(atPath: auditURL.path),
                   let auditStore = try? MCPAuditStore(path: auditURL.path),
                   let queries = try? auditStore.recentQueries(limit: 200) {
                    let cutoff = now - (7 * 86_400)
                    let recent = queries.filter { $0.occurredAt >= cutoff }
                    var clientsSeen: Set<String> = []
                    var clientNames: [String] = []
                    for q in recent {
                        let trimmed = q.clientName.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty, clientsSeen.insert(trimmed).inserted {
                            clientNames.append(trimmed)
                        }
                    }
                    auditSummary = PrivacyAuditSummary(
                        auditDatabasePresent: true,
                        queryCountLast7Days: recent.count,
                        lastQueryAt: recent.map(\.occurredAt).max(),
                        recentClientNames: Array(clientNames.prefix(5))
                    )
                }

                // Store probes (sync, storage, localPrunedBefore, live agent preview counts)
                var localDeviceID: String?
                var localPaired = false
                var autoSync = true
                var devices: [SyncDeviceRecord] = []
                var prunedBefore: Double?
                var obsCount = 0
                var dbBytes: Int64 = 0
                var storageReportResult: StorageUsageReport?
                var previewCounts: PrivacyAgentPreviewCounts?

                if let store = try? CaptureStore(path: dbURL.path) {
                    localDeviceID = try? store.localSyncDeviceID()
                    if let devID = localDeviceID {
                        localPaired = (try? store.canDeviceSync(devID)) ?? false
                    }
                    autoSync = (try? store.isAutoSyncEnabled()) ?? true
                    devices = (try? store.syncDevices()) ?? []
                    prunedBefore = try? store.localPrunedBeforeTimestamp()
                    obsCount = (try? store.observationCount()) ?? 0
                    if let report = try? store.storageUsageReport(databaseURL: dbURL, mediaFileURLs: mediaURLs) {
                        storageReportResult = report
                        dbBytes = report.totalBytes
                    }
                    let readService = NotifdexReadService(store: store, policy: inMemoryPolicy)
                    if let evaluated = try? readService.previewRecent(limit: 150) {
                        var allowed = 0
                        var redacted = 0
                        var blocked = 0
                        for item in evaluated {
                            switch item.decision {
                            case .allowed(let payload):
                                if !payload.redactions.isEmpty || !payload.hiddenFields.isEmpty {
                                    redacted += 1
                                } else {
                                    allowed += 1
                                }
                            case .blocked:
                                blocked += 1
                            }
                        }
                        previewCounts = PrivacyAgentPreviewCounts(
                            allowed: allowed,
                            redacted: redacted,
                            blocked: blocked,
                            evaluatedTotal: evaluated.count
                        )
                    }
                }

                // CloudKit entitlement + account status probe
                let transport = CloudKitSyncTransport()
                let ckEntitled = transport.hasCloudKitEntitlement()
                let ckAccountStatus: PrivacyCloudKitAccountStatus
                if ckEntitled {
                    ckAccountStatus = await transport.accountStatus()
                } else {
                    ckAccountStatus = .unentitled
                }

                return PrivacyProbeSnapshot(
                    now: now,
                    axGranted: axGranted,
                    fdaGranted: fdaGranted,
                    fileSecurity: fileSecurity,
                    mcpInstalled: mcpInstalled,
                    onDiskDigest: onDiskDigest,
                    auditSummary: auditSummary,
                    localDeviceID: localDeviceID,
                    localPaired: localPaired,
                    autoSync: autoSync,
                    devices: devices,
                    prunedBefore: prunedBefore,
                    obsCount: obsCount,
                    dbBytes: dbBytes,
                    storageReport: storageReportResult,
                    previewCounts: previewCounts,
                    ckEntitled: ckEntitled,
                    ckAccountStatus: ckAccountStatus
                )
            }.value

            guard let self else { return }
            self.privacyProbing = false
            self.localSyncDeviceID = snap.localDeviceID
            self.localPrunedBefore = snap.prunedBefore
            self.syncPaired = snap.localPaired
            self.autoSyncEnabled = snap.autoSync
            self.syncDevices = snap.devices
            if let storageReportResult = snap.storageReport {
                self.storageReport = storageReportResult
            }
            self.privacyPreviewCounts = snap.previewCounts
            self.state.permissionGranted = snap.axGranted

            let localRecord = snap.localDeviceID.flatMap { id in snap.devices.first(where: { $0.deviceID == id }) }
            let silentActive = snap.fdaGranted && (self.state.settings?.silentDatabaseRecoveryEnabled ?? true)
            let status = PrivacyRuntimeStatus(
                probedAt: snap.now,
                platform: .macOS,
                captureReady: captureReady,
                capturePaused: capturePaused,
                accessibilityGranted: snap.axGranted,
                fullDiskAccessGranted: snap.fdaGranted,
                silentDatabaseRecoveryActive: silentActive,
                verifiedShortcutsAppCount: nil,
                captureError: captureError,
                databaseBytes: snap.dbBytes,
                observationCount: snap.obsCount,
                localPrunedBefore: snap.prunedBefore,
                fileSecurity: snap.fileSecurity,
                watchAppGroupSnapshotPresent: nil,
                cloudKitEntitled: snap.ckEntitled,
                cloudKitAccountStatus: snap.ckAccountStatus,
                localDeviceID: snap.localDeviceID,
                localDevicePaired: snap.localPaired,
                localDeviceRevokedAt: localRecord?.revokedAt,
                localDeviceLastSyncedAt: localRecord?.lastSyncedAt ?? self.lastSyncedAt?.timeIntervalSince1970,
                autoSyncActive: snap.localPaired && snap.autoSync && snap.ckEntitled,
                syncDevices: snap.devices,
                lastSyncError: lastSyncError,
                mcpBinaryInstalled: snap.mcpInstalled,
                agentPolicyOnDiskDigest: snap.onDiskDigest,
                agentPolicyInMemoryDigest: inMemoryDigest,
                agentAuditSummary: snap.auditSummary
            )
            self.privacyRuntimeStatus = status
            self.privacyDriftReport = PrivacyDriftEvaluator.evaluate(
                spec: self.currentPrivacySpec,
                status: status,
                now: snap.now
            )
        }
    }

    private nonisolated static func probeFileSecurity(fileName: String, url: URL) -> PrivacyFileSecurityStatus {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            return PrivacyFileSecurityStatus(fileName: fileName, exists: false, posixPermissions: nil)
        }
        let attrs = try? fm.attributesOfItem(atPath: url.path)
        let mode = (attrs?[.posixPermissions] as? NSNumber)?.uint16Value
        return PrivacyFileSecurityStatus(fileName: fileName, exists: true, posixPermissions: mode)
    }

    func requestPrivacyChange(
        to proposed: PrivacyPolicySpec,
        title: String,
        subtitle: String? = nil,
        forcePreview: Bool = false,
        onApplied: (() -> Void)? = nil
    ) {
        let current = currentPrivacySpec
        let plan = PrivacyPolicyPlanner.plan(
            current: current,
            proposed: proposed,
            hasPreviouslySynced: privacyRuntimeStatus.hasPreviouslySynced
        )
        if plan.isEmpty {
            privacyStatusMessage = "No privacy boundary changes to apply."
            onApplied?()
            return
        }

        if plan.requiresConfirmation || forcePreview {
            let deltaSummary = computeDryRunDeltaSummary(current: current, proposed: proposed)
            pendingPrivacyPlanAcknowledged = false
            pendingPrivacyPlan = PrivacyChangePlanPresentation(
                title: title,
                subtitle: subtitle,
                plan: plan,
                dryRunDeltaSummary: deltaSummary,
                postApplyAction: onApplied
            )
        } else {
            applyPrivacySpec(proposed)
            onApplied?()
        }
    }

    private func computeDryRunDeltaSummary(
        current: PrivacyPolicySpec,
        proposed: PrivacyPolicySpec
    ) -> String? {
        guard current.localAgent != proposed.localAgent,
              let currentAgent = current.localAgent?.toAgentReadPolicy(),
              let proposedAgent = proposed.localAgent?.toAgentReadPolicy(),
              let store = try? CaptureStore(path: databaseURL.path) else {
            return nil
        }
        let beforeItems = (try? NotifdexReadService(store: store, policy: currentAgent).previewRecent(limit: 150)) ?? []
        let afterItems = (try? NotifdexReadService(store: store, policy: proposedAgent).previewRecent(limit: 150)) ?? []
        let beforeVisible = currentAgent.enabled ? beforeItems.filter(\.decision.isAllowed).count : 0
        let afterVisible = proposedAgent.enabled ? afterItems.filter(\.decision.isAllowed).count : 0
        if beforeVisible == afterVisible {
            return nil
        }
        return "Recent alerts readable by local AI (last 150): \(beforeVisible) → \(afterVisible)"
    }

    func requestAgentAccessChange(
        _ updated: AgentReadPolicy,
        title: String = "Review Local AI Access Change",
        onApplied: (() -> Void)? = nil
    ) {
        var proposed = currentPrivacySpec
        proposed.localAgent = LocalAgentPrivacySpec(from: updated)
        requestPrivacyChange(to: proposed, title: title, onApplied: onApplied)
    }

    func requestEnableCloudKitSync() {
        var proposed = currentPrivacySpec
        proposed.cloudKitSync.enabled = true
        proposed.cloudKitSync.autoSyncEnabled = true
        requestPrivacyChange(
            to: proposed,
            title: "Enable Private Apple iCloud Sync?",
            subtitle: "Syncs selected Notifdex data across your paired Apple devices via your private iCloud container."
        )
    }

    func requestAutoSyncChange(_ enabled: Bool) {
        var proposed = currentPrivacySpec
        proposed.cloudKitSync.autoSyncEnabled = enabled
        requestPrivacyChange(
            to: proposed,
            title: enabled ? "Enable Automatic iCloud Sync?" : "Switch iCloud Sync to Manual Only"
        )
    }

    func requestSilentDatabaseRecoveryChange(_ enabled: Bool) {
        var proposed = currentPrivacySpec
        proposed.capture.silentDatabaseRecoveryEnabled = enabled
        requestPrivacyChange(
            to: proposed,
            title: enabled ? "Enable Silent Background Recovery?" : "Pause Silent Background Recovery"
        )
    }

    func requestAutomaticUpdateChecksChange(_ enabled: Bool, onApplied: (() -> Void)? = nil) {
        var proposed = currentPrivacySpec
        proposed.updateChecks = UpdateCheckPrivacySpec(enabled: enabled)
        requestPrivacyChange(
            to: proposed,
            title: enabled ? "Enable Automatic Update Checks?" : "Turn Off Automatic Update Checks",
            subtitle: enabled
                ? "Checks GitHub Releases anonymously at most once per day for newer Notifdex versions."
                : "Stops automatic background checks. You can still check manually anytime.",
            onApplied: { [weak self] in
                self?.markUpdateCheckOnboardingDecided()
                onApplied?()
            }
        )
    }

    func requestOpenFullDiskAccessSettings() {
        let current = currentPrivacySpec
        var proposed = current
        proposed.capture.silentDatabaseRecoveryEnabled = true
        let change = PrivacyPolicyChange(
            id: "capture.fullDiskAccess.osGrant",
            gate: .capture,
            field: "macos.fullDiskAccess",
            title: "Grant macOS Full Disk Access",
            beforeSummary: privacyRuntimeStatus.fullDiskAccessGranted == true ? "Granted" : "Not granted",
            afterSummary: "Open System Settings → Full Disk Access",
            direction: .widening,
            irreversibility: .reversible,
            requiresExplicitConsent: true,
            disclosures: [.fullDiskAccessScope]
        )
        let plan = PrivacyChangePlan(
            currentSpec: current,
            proposedSpec: proposed,
            changes: [change]
        )
        pendingPrivacyPlanAcknowledged = false
        pendingPrivacyPlan = PrivacyChangePlanPresentation(
            title: "Review Full Disk Access Scope",
            subtitle: "macOS Full Disk Access is an optional OS privilege for silent missed-alert recovery.",
            plan: plan,
            dryRunDeltaSummary: nil,
            postApplyAction: { [weak self] in
                self?.openFullDiskAccessSettings()
            }
        )
    }

    func requestPreset(_ preset: PrivacyPosturePreset) {
        guard preset != .custom else { return }
        let current = currentPrivacySpec
        let proposed = PrivacyPolicyProjection.applyingPreset(preset, to: current)

        // If switching away from active CloudKit Sync, let the user choose Pause Auto-Sync vs Revoke This Mac.
        if current.cloudKitSync.enabled && !proposed.cloudKitSync.enabled {
            pendingSyncTightenPrompt = PrivacySyncTightenPrompt(
                targetPreset: preset,
                hasPreviouslySynced: privacyRuntimeStatus.hasPreviouslySynced,
                title: "Turn off Private Apple iCloud Sync?",
                message: "Choose whether to pause automatic background sync (keeping this Mac paired for manual sync) or revoke this Mac from iCloud Sync. Your local archive stays intact."
            )
            return
        }

        requestPrivacyChange(
            to: proposed,
            title: "Switch Privacy Posture to \(preset.displayTitle)?",
            subtitle: preset.shortSubtitle
        )
    }

    func requestTurnOffSyncPrompt() {
        guard syncPaired else { return }
        pendingSyncTightenPrompt = PrivacySyncTightenPrompt(
            targetPreset: nil,
            hasPreviouslySynced: privacyRuntimeStatus.hasPreviouslySynced,
            title: "Pause or Revoke iCloud Sync?",
            message: "Pausing stops background sync while keeping this Mac paired. Revoking stops all sync on this Mac while keeping your local archive intact."
        )
    }

    func resolveSyncTightenChoice(revokeDevice: Bool) {
        guard let prompt = pendingSyncTightenPrompt else { return }
        pendingSyncTightenPrompt = nil

        var proposed = currentPrivacySpec
        if let preset = prompt.targetPreset {
            proposed = PrivacyPolicyProjection.applyingPreset(preset, to: proposed)
        } else {
            proposed.cloudKitSync.enabled = false
        }

        if !revokeDevice {
            proposed.cloudKitSync.enabled = true
            proposed.cloudKitSync.autoSyncEnabled = false
        }

        requestPrivacyChange(
            to: proposed,
            title: prompt.targetPreset.map { "Switch Privacy Posture to \($0.displayTitle)?" } ?? "Update iCloud Sync"
        )
    }

    func confirmPendingPrivacyPlan() {
        guard let presentation = pendingPrivacyPlan else { return }
        let proposed = presentation.plan.proposedSpec
        let postApply = presentation.postApplyAction
        pendingPrivacyPlan = nil
        pendingPrivacyPlanAcknowledged = false
        applyPrivacySpec(proposed)
        postApply?()
    }

    func cancelPendingPrivacyPlan() {
        pendingPrivacyPlan = nil
        pendingPrivacyPlanAcknowledged = false
    }

    func applyPrivacySpec(_ proposed: PrivacyPolicySpec) {
        let current = currentPrivacySpec
        privacyError = nil

        if current.capture != proposed.capture || current.updateChecks != proposed.updateChecks {
            let shouldCheckUpdatesNow = (proposed.updateChecks?.enabled == true) && (current.updateChecks?.enabled != true)
            change { settings in
                settings = PrivacyPolicyProjection.apply(proposed, to: settings)
            } onSuccess: { [weak self] in
                self?.refreshPrivacyStatus()
                if shouldCheckUpdatesNow {
                    self?.checkForUpdatesInBackgroundIfDue()
                }
            }
        }

        if current.cloudKitSync.enabled != proposed.cloudKitSync.enabled {
            if proposed.cloudKitSync.enabled {
                enableCloudKitSync()
                if !proposed.cloudKitSync.autoSyncEnabled {
                    setAutoSyncEnabled(false)
                }
            } else if let devID = localSyncDeviceID {
                revokeSyncDevice(devID)
            } else {
                // Fetch local device ID and revoke
                let path = databaseURL.path
                loginQueue.async { [weak self] in
                    if let store = try? CaptureStore(path: path),
                       let devID = try? store.localSyncDeviceID() {
                        onAppMainLoop {
                            self?.revokeSyncDevice(devID)
                        }
                    }
                }
            }
        } else if current.cloudKitSync.enabled && current.cloudKitSync.autoSyncEnabled != proposed.cloudKitSync.autoSyncEnabled {
            setAutoSyncEnabled(proposed.cloudKitSync.autoSyncEnabled)
        }

        if let proposedAgent = proposed.localAgent, current.localAgent != proposedAgent {
            updateAgentAccess(proposedAgent.toAgentReadPolicy())
        }

        privacyStatusMessage = "Privacy posture updated."
        recomputePrivacyDriftLocally()
        refreshPrivacyStatus()
    }

    func reconcilePrivacyDrift(_ action: PrivacyReconciliationAction) {
        privacyError = nil
        switch action {
        case .none:
            break
        case .openAccessibilitySettings:
            permission()
        case .openFullDiskAccessSettings:
            openFullDiskAccessSettings()
        case .openAppsSettings:
            openUtilityModal(.apps)
        case .disableSync:
            var proposed = currentPrivacySpec
            proposed.cloudKitSync.enabled = false
            applyPrivacySpec(proposed)
        case .retryCloudKitProbe:
            refreshPrivacyStatus()
        case .openSystemSettings:
            openAppleAccountSettings()
        case .syncNow:
            syncNowWithCloudKit()
        case .revokePeer(let deviceID):
            revokeSyncDevice(deviceID)
            privacyStatusMessage = "Revoked stale peer device."
            refreshPrivacyStatus()
        case .hardenFilePermissions(let fileName):
            hardenFilePermissions(fileName: fileName)
        case .reloadAgentPolicyFromDisk:
            refreshAgentAccess()
            privacyStatusMessage = "Reloaded agent-access.json from disk."
            refreshPrivacyStatus()
        case .rewriteAgentPolicyToDisk:
            updateAgentAccess(agentAccessPolicy)
            privacyStatusMessage = "Rewrote in-app Local AI policy to agent-access.json (0600)."
            refreshPrivacyStatus()
        case .migrateAgentPolicyToV2Allowlist:
            var updated = agentAccessPolicy
            updated.schemaVersion = AgentReadPolicy.currentSchemaVersion
            updated.allowedApps = []
            updateAgentAccess(updated)
            privacyStatusMessage = "Migrated to v2 default-deny allowlist (0 apps allowed)."
            refreshPrivacyStatus()
        case .disableLocalAgentAccess:
            var updated = agentAccessPolicy
            updated.enabled = false
            updateAgentAccess(updated)
            privacyStatusMessage = "Disabled Local AI / MCP access (rules preserved)."
            refreshPrivacyStatus()
        case .openAgentsWorkspace:
            openAgentsWorkspace()
        }
    }

    private func hardenFilePermissions(fileName: String) {
        let dir = worker.directory
        let targets: [URL]
        if fileName == "capture.db" {
            targets = [
                dir.appendingPathComponent("capture.db"),
                dir.appendingPathComponent("capture.db-wal"),
                dir.appendingPathComponent("capture.db-shm")
            ]
        } else {
            targets = [dir.appendingPathComponent(fileName)]
        }

        do {
            for url in targets where FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: url.path)
            }
            privacyStatusMessage = "Hardened \(fileName) permissions to owner-only (0600)."
            refreshPrivacyStatus()
        } catch {
            privacyError = "Could not update permissions on \(fileName): \(error.localizedDescription)"
        }
    }

    func refreshAgentAccess() {
        let store = AgentAccessSettingsStore(url: agentAccessSettingsURL)
        do {
            agentAccessPolicy = try store.load()
            agentAccessError = nil
        } catch {
            agentAccessError = "Could not load agent-access.json: \(error.localizedDescription)"
        }
        worker.withStore({ db in
            try db.workspaces()
        }, completion: { [weak self] result in
            if case .success(let workspaces) = result {
                self?.agentAccessWorkspaces = workspaces
            }
        })
    }

    func updateAgentAccess(_ policy: AgentReadPolicy) {
        let store = AgentAccessSettingsStore(url: agentAccessSettingsURL)
        do {
            try store.save(policy)
            agentAccessPolicy = policy
            agentAccessError = nil
            agentAccessStatusMessage = policy.enabled
                ? "Read-only agent access enabled (saved to agent-access.json)."
                : "Local agent access disabled."
            recomputePrivacyDriftLocally()
            refreshPrivacyStatus()
        } catch {
            agentAccessError = "Could not save agent-access.json: \(error.localizedDescription)"
        }
    }

    func copyAgentMCPConfig() {
        let bundledHelper = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/notifdex-mcp").path
        let command = FileManager.default.isExecutableFile(atPath: bundledHelper)
            ? bundledHelper
            : "notifdex-mcp"
        let snippet = """
        {
          "mcpServers": {
            "notifdex": {
              "command": "\(command)",
              "args": []
            }
          }
        }
        """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(snippet, forType: .string)
        agentAccessStatusMessage = "Copied MCP config snippet to clipboard."
    }

    func copyAgentCLICommand() {
        let bundledHelper = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/notifdex").path
        let command = FileManager.default.isExecutableFile(atPath: bundledHelper)
            ? "\"\(bundledHelper)\" status --json"
            : "notifdex status --json"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        agentAccessStatusMessage = "Copied CLI test command to clipboard."
    }

    func refreshStorageUsage() {
        guard !storageBusy else { return }
        storageBusy = true
        storageError = nil
        let dbURL = databaseURL
        let mediaURLs = storageMediaURLs
        let period = selectedCleanupPeriod
        let protection = cleanupProtectionOptions
        worker.withStore({ store in
            let report = try store.storageUsageReport(databaseURL: dbURL, mediaFileURLs: mediaURLs)
            let preview = try store.previewStorageCleanup(
                period: period,
                protection: protection,
                databaseURL: dbURL,
                mediaFileURLs: mediaURLs
            )
            let policy = try store.autoCleanupPolicy()
            let autoStatus = try store.lastAutoCleanupStatus()
            return (report, preview, policy, autoStatus)
        }, completion: { [weak self] result in
            guard let self else { return }
            self.storageBusy = false
            switch result {
            case .success(let quad):
                self.storageReport = quad.0
                self.storagePreview = quad.1
                self.autoCleanupPolicy = quad.2
                self.autoCleanupStatus = quad.3
                self.recomputePrivacyDriftLocally()
            case .failure(let error):
                self.storageError = error.localizedDescription
            }
        })
    }

    // MARK: - Automatic Scheduled Cleanup (Issue #333)

    struct AutoCleanupConfirmationPresentation: Identifiable {
        let id = UUID()
        let proposedPolicy: AutoCleanupPolicy
        let preview: StorageCleanupPreview
        let isInitialEnable: Bool
    }

    var lastAutoCleanupStatusText: String? {
        guard let lastRunAt = autoCleanupStatus.lastRunAt else { return nil }
        let date = Date(timeIntervalSince1970: lastRunAt)
        let formatted = date.formatted(date: .abbreviated, time: .shortened)
        let count = autoCleanupStatus.lastRemovedCount
        if count == 0 {
            return "Last automatic cleanup: \(formatted) · nothing to remove"
        }
        return "Last automatic cleanup: \(formatted) · \(count.formatted()) notification\(count == 1 ? "" : "s") removed"
    }

    private func setupAutoCleanupTimer() {
        autoCleanupTimer?.invalidate()
        autoCleanupTimer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.runAutomaticCleanupIfDue(afterSyncSettle: false)
            }
        }
    }

    func refreshAutoCleanupState() {
        worker.withStore({ store in
            let policy = try store.autoCleanupPolicy()
            let status = try store.lastAutoCleanupStatus()
            return (policy, status)
        }, completion: { [weak self] result in
            guard let self else { return }
            if case .success(let pair) = result {
                self.autoCleanupPolicy = pair.0
                self.autoCleanupStatus = pair.1
                self.recomputePrivacyDriftLocally()
            }
        })
    }

    func proposeAutoCleanupChange(
        enabled: Bool? = nil,
        period: StorageCleanupPeriod? = nil,
        protection: StorageProtectionOptions? = nil
    ) {
        guard !storageBusy else { return }
        let current = autoCleanupPolicy
        let proposed = AutoCleanupPolicy(
            enabled: enabled ?? current.enabled,
            period: (period ?? current.period).isClearAll ? .olderThan30Days : (period ?? current.period),
            protection: protection ?? current.protection,
            updatedAt: current.updatedAt,
            originDeviceID: current.originDeviceID
        )
        let isDestructive = proposed.isMoreDestructive(than: current)
        guard isDestructive else {
            commitAutoCleanupPolicy(proposed, runImmediately: false)
            return
        }

        storageBusy = true
        storageError = nil
        let dbURL = databaseURL
        let mediaURLs = storageMediaURLs
        let isInitialEnable = !current.enabled && proposed.enabled
        worker.withStore({ store in
            try store.previewStorageCleanup(
                period: proposed.period,
                protection: proposed.protection,
                databaseURL: dbURL,
                mediaFileURLs: mediaURLs
            )
        }, completion: { [weak self] result in
            guard let self else { return }
            self.storageBusy = false
            switch result {
            case .success(let preview):
                if preview.removableObservationCount > 0 {
                    self.confirmingAutoCleanup = AutoCleanupConfirmationPresentation(
                        proposedPolicy: proposed,
                        preview: preview,
                        isInitialEnable: isInitialEnable
                    )
                } else {
                    self.commitAutoCleanupPolicy(proposed, runImmediately: true)
                }
            case .failure(let error):
                self.storageError = error.localizedDescription
            }
        })
    }

    func commitAutoCleanupPolicy(_ policy: AutoCleanupPolicy, runImmediately: Bool) {
        guard !storageBusy else { return }
        storageBusy = true
        storageError = nil
        storageResultMessage = nil
        let dbURL = databaseURL
        let mediaURLs = storageMediaURLs
        let activePeriod = selectedCleanupPeriod
        let activeProtection = cleanupProtectionOptions
        worker.withStore({ store in
            let saved = try store.saveAutoCleanupPolicy(
                enabled: policy.enabled,
                period: policy.period,
                protection: policy.protection
            )
            let execution: AutoCleanupExecutionOutcome?
            if runImmediately && saved.enabled {
                execution = try store.runAutomaticCleanupIfNeeded(
                    databaseURL: dbURL,
                    mediaFileURLs: mediaURLs,
                    force: true
                )
            } else {
                execution = nil
            }
            let status = try store.lastAutoCleanupStatus()
            let report = try store.storageUsageReport(databaseURL: dbURL, mediaFileURLs: mediaURLs)
            let preview = try store.previewStorageCleanup(
                period: activePeriod,
                protection: activeProtection,
                databaseURL: dbURL,
                mediaFileURLs: mediaURLs
            )
            return (saved, execution, status, report, preview)
        }, completion: { [weak self] result in
            guard let self else { return }
            self.storageBusy = false
            switch result {
            case .success(let tuple):
                self.autoCleanupPolicy = tuple.0
                self.autoCleanupStatus = tuple.2
                self.storageReport = tuple.3
                self.storagePreview = tuple.4
                self.recomputePrivacyDriftLocally()
                if let outcome = tuple.1?.result, outcome.removedObservations > 0 {
                    self.syncDataRevision += 1
                    self.storageResultMessage = "Automatic cleanup removed \(outcome.removedObservations.formatted()) alert(s) and reclaimed \(outcome.formattedReclaimedBytes)."
                }
                self.triggerAutoSync(.localEdit)
            case .failure(let error):
                self.storageError = error.localizedDescription
            }
        })
    }

    func runAutomaticCleanupIfDue(afterSyncSettle: Bool) {
        guard !CommandLine.arguments.contains("--smoke-test") else { return }
        guard state.ready, !storageBusy else { return }
        let delaySeconds: UInt64 = (afterSyncSettle && syncPaired) ? 4 : 0
        let dbURL = databaseURL
        let mediaURLs = storageMediaURLs
        Task { @MainActor [weak self] in
            if delaySeconds > 0 {
                try? await Task.sleep(nanoseconds: delaySeconds * 1_000_000_000)
            }
            guard let self, self.state.ready, !self.storageBusy else { return }
            self.worker.withStore({ store in
                let execution = try store.runAutomaticCleanupIfNeeded(
                    databaseURL: dbURL,
                    mediaFileURLs: mediaURLs,
                    force: false
                )
                let status = try store.lastAutoCleanupStatus()
                return (execution, status)
            }, completion: { [weak self] result in
                guard let self else { return }
                if case .success(let pair) = result {
                    self.autoCleanupPolicy = pair.0.policy
                    self.autoCleanupStatus = pair.1
                    self.recomputePrivacyDriftLocally()
                    if pair.0.ran, let cleanupResult = pair.0.result, cleanupResult.removedObservations > 0 {
                        self.syncDataRevision += 1
                        self.triggerAutoSync(.localEdit)
                    }
                }
            })
        }
    }

    func refreshStoragePreview(
        for period: StorageCleanupPeriod,
        protection: StorageProtectionOptions? = nil
    ) {
        let dbURL = databaseURL
        let mediaURLs = storageMediaURLs
        let activeProtection = protection ?? cleanupProtectionOptions
        worker.withStore({ store in
            try store.previewStorageCleanup(
                period: period,
                protection: activeProtection,
                databaseURL: dbURL,
                mediaFileURLs: mediaURLs
            )
        }, completion: { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let preview):
                if self.selectedCleanupPeriod == period && self.cleanupProtectionOptions == activeProtection {
                    self.storagePreview = preview
                }
            case .failure(let error):
                self.storageError = error.localizedDescription
            }
        })
    }

    func requestCleanupConfirmation(for period: StorageCleanupPeriod) {
        guard !storageBusy else { return }
        storageBusy = true
        storageError = nil
        let dbURL = databaseURL
        let mediaURLs = storageMediaURLs
        let protection = period.isClearAll ? .none : cleanupProtectionOptions
        worker.withStore({ store in
            try store.previewStorageCleanup(
                period: period,
                protection: protection,
                databaseURL: dbURL,
                mediaFileURLs: mediaURLs
            )
        }, completion: { [weak self] result in
            guard let self else { return }
            self.storageBusy = false
            switch result {
            case .success(let preview):
                self.confirmingStorageCleanup = preview
            case .failure(let error):
                self.storageError = error.localizedDescription
            }
        })
    }

    func executeStorageCleanup(_ period: StorageCleanupPeriod, protection: StorageProtectionOptions? = nil) {
        guard !storageBusy else { return }
        storageBusy = true
        storageError = nil
        storageResultMessage = nil
        let dbURL = databaseURL
        let mediaURLs = storageMediaURLs
        let activePeriod = selectedCleanupPeriod
        let effectiveProtection = period.isClearAll ? .none : (protection ?? cleanupProtectionOptions)
        let activeProtection = cleanupProtectionOptions
        worker.withStore({ store in
            let outcome = try store.performStorageCleanup(
                period: period,
                protection: effectiveProtection,
                databaseURL: dbURL,
                mediaFileURLs: mediaURLs
            )
            let report = try store.storageUsageReport(databaseURL: dbURL, mediaFileURLs: mediaURLs)
            let preview = try store.previewStorageCleanup(
                period: activePeriod,
                protection: activeProtection,
                databaseURL: dbURL,
                mediaFileURLs: mediaURLs
            )
            return (outcome, report, preview)
        }, completion: { [weak self] result in
            guard let self else { return }
            self.storageBusy = false
            switch result {
            case .success(let triple):
                let outcome = triple.0
                self.storageReport = triple.1
                self.storagePreview = triple.2
                self.syncDataRevision += 1
                let integrityNote = outcome.integrityOK ? "Database integrity verified." : "Warning: integrity check reported issues."
                self.storageResultMessage = "Removed \(outcome.removedObservations.formatted()) alert(s), reclaimed \(outcome.formattedReclaimedBytes). \(integrityNote)"
            case .failure(let error):
                self.storageError = error.localizedDescription
            }
        })
    }

    func compactStorageDatabase() {
        guard !storageBusy else { return }
        storageBusy = true
        storageError = nil
        storageResultMessage = nil
        let dbURL = databaseURL
        let mediaURLs = storageMediaURLs
        let activePeriod = selectedCleanupPeriod
        let activeProtection = cleanupProtectionOptions
        worker.withStore({ store in
            let outcome = try store.compactDatabase(databaseURL: dbURL, mediaFileURLs: mediaURLs)
            let report = try store.storageUsageReport(databaseURL: dbURL, mediaFileURLs: mediaURLs)
            let preview = try store.previewStorageCleanup(
                period: activePeriod,
                protection: activeProtection,
                databaseURL: dbURL,
                mediaFileURLs: mediaURLs
            )
            return (outcome, report, preview)
        }, completion: { [weak self] result in
            guard let self else { return }
            self.storageBusy = false
            switch result {
            case .success(let triple):
                let outcome = triple.0
                self.storageReport = triple.1
                self.storagePreview = triple.2
                self.storageResultMessage = outcome.vacuumPerformed
                    ? "Compacted database and reclaimed \(outcome.formattedReclaimedBytes). Database integrity verified."
                    : "Database was busy during compaction; no data was lost. Try again shortly."
            case .failure(let error):
                self.storageError = error.localizedDescription
            }
        })
    }

    // MARK: - Menu Bar Summary & Actions

    var menuBarHealthSeverity: MenuBarHealthSeverity {
        if state.ready && !state.permissionGranted {
            return .error
        }
        if state.settings?.paused == true || syncError != nil {
            return .warning
        }
        return .healthy
    }

    var menuBarHealthVisibility: MenuBarHealthVisibility {
        let hasObservedIPhone = (forwardingHealth?.macForwardedAlertCount ?? 0) > 0
            || (forwardingHealth?.iosOnlyAlertCount ?? 0) > 0
        return MenuBarHealthVisibility(
            syncPaired: syncPaired,
            hasSyncedBefore: lastSyncedAt != nil,
            hasSyncError: syncError != nil,
            hasObservedIPhoneForwarding: hasObservedIPhone,
            agentAccessEnabled: agentAccessPolicy.enabled
        )
    }

    var menuBarReadout: MenuBarReadout {
        MenuBarReadout.resolve(
            preferences: appearance.menuBarPreferences,
            counts: menuBarCounts,
            healthSeverity: menuBarHealthSeverity
        )
    }

    func refreshMenuBarData() {
        guard state.ready else { return }
        if menuBarPopoverOpen {
            refreshMenuBarSnapshot()
        } else {
            refreshMenuBarCounts()
        }
    }

    func refreshMenuBarCounts() {
        guard state.ready else { return }
        worker.withStore({ store in
            try store.menuBarCounts()
        }, completion: { [weak self] result in
            guard let self else { return }
            if case .success(let counts) = result {
                self.menuBarCounts = counts
            }
        })
    }

    func refreshMenuBarSnapshot() {
        guard state.ready else { return }
        worker.withStore({ store in
            try store.menuBarSnapshot(recentLimit: 8, topAppLimit: 4)
        }, completion: { [weak self] result in
            guard let self else { return }
            if case .success(let snapshot) = result {
                self.menuBarCounts = snapshot.counts
                self.menuBarSnapshot = snapshot
            }
        })
    }

    func toggleMenuBarAlertRead(_ item: MenuBarAlertItem) {
        let ids = item.observationIDs
        let nextRead = !item.isRead
        worker.withStore({ store in
            try store.setRead(ids, read: nextRead)
            return try store.menuBarSnapshot(recentLimit: 8, topAppLimit: 4)
        }, completion: { [weak self] result in
            guard let self else { return }
            if case .success(let snapshot) = result {
                self.menuBarCounts = snapshot.counts
                self.menuBarSnapshot = snapshot
                self.syncDataRevision += 1
                self.triggerAutoSync(.localEdit)
            }
        })
    }

    func toggleMenuBarAlertFlag(_ item: MenuBarAlertItem) {
        let ids = item.observationIDs
        let nextFlag = !item.isFlagged
        worker.withStore({ store in
            try store.setFlag(ids, flagged: nextFlag)
            return try store.menuBarSnapshot(recentLimit: 8, topAppLimit: 4)
        }, completion: { [weak self] result in
            guard let self else { return }
            if case .success(let snapshot) = result {
                self.menuBarCounts = snapshot.counts
                self.menuBarSnapshot = snapshot
                self.syncDataRevision += 1
                self.triggerAutoSync(.localEdit)
            }
        })
    }

    func markAllMenuBarRead() {
        guard state.ready, menuBarCounts.unread > 0, !menuBarBusy else { return }
        menuBarBusy = true
        worker.withStore({ store in
            let transitioned = try store.markAllMenuBarUnreadRead()
            let snapshot = try store.menuBarSnapshot(recentLimit: 8, topAppLimit: 4)
            return (transitioned, snapshot)
        }, completion: { [weak self] result in
            guard let self else { return }
            self.menuBarBusy = false
            if case .success(let (transitioned, snapshot)) = result {
                self.menuBarCounts = snapshot.counts
                self.menuBarSnapshot = snapshot
                if !transitioned.isEmpty {
                    self.syncDataRevision += 1
                    self.triggerAutoSync(.localEdit)
                }
            }
        })
    }

    func openFromMenuBar(_ link: MenuBarDeepLink) {
        AppDelegate.shared?.closeMenuBarPopover()
        AppDelegate.shared?.showAppCenter()
        if case .appearanceStudio = link {
            openSettings(tab: .appearance)
        } else if case .settings = link {
            openUtilityModal(.settings)
        } else {
            pendingDeepLink = link
        }
    }

    // MARK: - Software Updates (Issue #368)

    private static let updateCheckCacheDefaultsKey = "notifdex.macos.updateCheckCache"

    private static func loadUpdateCheckCache() -> UpdateCheckCache {
        guard !CommandLine.arguments.contains("--smoke-test"),
              let data = UserDefaults.standard.data(forKey: updateCheckCacheDefaultsKey),
              let decoded = try? JSONDecoder().decode(UpdateCheckCache.self, from: data) else {
            return UpdateCheckCache()
        }
        return decoded
    }

    private func persistUpdateCheckCache(_ cache: UpdateCheckCache) {
        updateCheckCache = cache
        guard !CommandLine.arguments.contains("--smoke-test") else { return }
        if let data = try? JSONEncoder().encode(cache) {
            UserDefaults.standard.set(data, forKey: Self.updateCheckCacheDefaultsKey)
        }
    }

    var currentAppVersion: SemanticVersion {
        if let raw = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
           let parsed = SemanticVersion(raw) {
            return parsed
        }
        return SemanticVersion(major: 0, minor: 0, patch: 0)
    }

    var currentAppVersionDisplay: String {
        if let raw = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
           !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "v\(raw)"
        }
        return "dev"
    }

    var automaticUpdateChecksEnabled: Bool {
        state.settings?.automaticUpdateChecksEnabled ?? false
    }

    var visibleAvailableUpdate: UpdateRelease? {
        UpdateChecker.visibleAvailableUpdate(
            currentVersion: currentAppVersion,
            latestRelease: updateCheckCache.latestRelease,
            dismissedTag: updateCheckCache.dismissedTag
        )
    }

    var latestAvailableUpdate: UpdateRelease? {
        guard let latest = updateCheckCache.latestRelease,
              UpdateChecker.isUpdateAvailable(currentVersion: currentAppVersion, latestRelease: latest) else {
            return nil
        }
        return latest
    }

    var hasAvailableUpdateBadge: Bool {
        visibleAvailableUpdate != nil
    }

    func checkForUpdatesInBackgroundIfDue() {
        guard !CommandLine.arguments.contains("--smoke-test"),
              !updateCheckInFlight,
              state.ready,
              automaticUpdateChecksEnabled else {
            return
        }
        let currentVersion = currentAppVersion
        let cache = updateCheckCache
        let checker = updateChecker
        guard UpdateChecker.shouldPerformBackgroundCheck(
            automaticChecksEnabled: true,
            lastCheckedAt: cache.lastCheckedAt
        ) else {
            return
        }

        updateCheckInFlight = true
        Task { [weak self] in
            defer {
                Task { @MainActor in
                    self?.updateCheckInFlight = false
                }
            }
            if let (_, updatedCache) = try? await checker.checkForUpdates(
                currentVersion: currentVersion,
                cache: cache,
                automaticChecksEnabled: true,
                manual: false
            ) {
                await MainActor.run {
                    self?.persistUpdateCheckCache(updatedCache)
                }
            }
        }
    }

    func checkForUpdatesManually() {
        guard !updateCheckInFlight else { return }
        updateCheckInFlight = true
        updateCheckError = nil
        updateCheckStatusMessage = "Checking GitHub Releases…"

        let currentVersion = currentAppVersion
        let cache = updateCheckCache
        let autoEnabled = automaticUpdateChecksEnabled
        let checker = updateChecker

        Task { [weak self] in
            do {
                let (result, rawUpdatedCache) = try await checker.checkForUpdates(
                    currentVersion: currentVersion,
                    cache: cache,
                    automaticChecksEnabled: autoEnabled,
                    manual: true
                )
                await MainActor.run {
                    guard let self else { return }
                    var updatedCache = rawUpdatedCache
                    switch result {
                    case .updateAvailable(let release):
                        // Manual check un-dismisses the release so the user can act on it.
                        if updatedCache.dismissedTag == release.tagName {
                            updatedCache.dismissedTag = nil
                        }
                        self.persistUpdateCheckCache(updatedCache)
                        self.updateCheckStatusMessage = "Update available: \(release.tagName)"
                    case .notModified(let cached):
                        if let cached, cached.version > currentVersion {
                            if updatedCache.dismissedTag == cached.tagName {
                                updatedCache.dismissedTag = nil
                            }
                            self.persistUpdateCheckCache(updatedCache)
                            self.updateCheckStatusMessage = "Update available: \(cached.tagName)"
                        } else {
                            self.persistUpdateCheckCache(updatedCache)
                            self.updateCheckStatusMessage = "You're up to date (\(self.currentAppVersionDisplay))."
                        }
                    case .upToDate:
                        self.persistUpdateCheckCache(updatedCache)
                        self.updateCheckStatusMessage = "You're up to date (\(self.currentAppVersionDisplay))."
                    case .skippedByPolicy:
                        self.updateCheckStatusMessage = nil
                    }
                    self.updateCheckInFlight = false
                }
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    self.updateCheckStatusMessage = nil
                    self.updateCheckError = error.localizedDescription
                    self.updateCheckInFlight = false
                }
            }
        }
    }

    func dismissAvailableUpdate() {
        guard let release = visibleAvailableUpdate else { return }
        var cache = updateCheckCache
        cache.dismissedTag = release.tagName
        persistUpdateCheckCache(cache)
    }

    func copyBrewUpgradeCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(UpdateChecker.brewUpgradeCommand, forType: .string)
        updateBrewCopied = true
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            await MainActor.run {
                self?.updateBrewCopied = false
            }
        }
    }

    func openLatestReleasePage() {
        let url = visibleAvailableUpdate?.htmlURL
            ?? latestAvailableUpdate?.htmlURL
            ?? UpdateChecker.releasesPageURL
        NSWorkspace.shared.open(url)
    }

    // MARK: - Local Archive Plane (Phase 1 Read-Only Connectors)

    func refreshArchiveAccounts() {
        let backend = archiveBackend
        Task { [weak self] in
            let accounts = (try? await backend.listAccountsIfDatabaseExists()) ?? []
            await MainActor.run {
                self?.archiveAccounts = accounts
            }
        }
    }

    func refreshArchiveAccountsAsync() async {
        let accounts = (try? await archiveBackend.listAccountsIfDatabaseExists()) ?? []
        archiveAccounts = accounts
    }

    nonisolated func loadArchiveThread(forObservationID observationID: Int64) async throws -> ArchiveThread? {
        try await archiveBackend.thread(forObservationID: observationID, maxMessages: 50)
    }

    func isMCPArchiveAccessEnabled(forProvider providerID: String) -> Bool {
        agentAccessPolicy.isArchiveAccessEnabled(forProvider: providerID)
    }

    func setMCPArchiveAccess(_ enabled: Bool, forProvider providerID: String) {
        var updated = agentAccessPolicy
        updated.setArchiveAccessEnabled(enabled, forProvider: providerID)
        updateAgentAccess(updated)
    }

    func connectGitHubArchiveAccount(pat: String) async throws -> ConnectorAccount {
        let account = try await archiveBackend.connectGitHubWithPAT(pat)
        await refreshArchiveAccountsAsync()
        return account
    }

    func connectLinearArchiveAccount(apiKey: String) async throws -> ConnectorAccount {
        let account = try await archiveBackend.connectLinearWithAPIKey(apiKey)
        await refreshArchiveAccountsAsync()
        return account
    }

    @discardableResult
    func importOfficialArchiveExport(
        url: URL,
        ownerHandleHint: String? = nil
    ) async throws -> OfficialExportImportSummary {
        let summary = try await archiveBackend.importOfficialExport(
            url: url,
            ownerHandleHint: ownerHandleHint
        )
        if summary.conversationsImported > 0 || summary.messagesImported > 0 {
            let descriptors = await fetchRecentObservationDescriptorsReadOnly(limit: 200)
            if !descriptors.isEmpty {
                _ = try? await archiveBackend.reconcileObservations(descriptors)
            }
        }
        await refreshArchiveAccountsAsync()
        notifyArchiveThreadChanged()
        return summary
    }

    // MARK: - Phase 3 Tier 2 Passive macOS Local DB Collectors

    private static func localCollectorEnabledDefaultsKey(providerID: String) -> String {
        "notifdex.macos.localCollector.\(ArchiveHandleNormalizer.normalize(providerID)).enabled"
    }

    func isLocalCollectorEnabled(providerID: String) -> Bool {
        UserDefaults.standard.bool(forKey: Self.localCollectorEnabledDefaultsKey(providerID: providerID))
    }

    func refreshLocalCollectorsStatus() {
        Task { [weak self] in
            await self?.refreshLocalCollectorsStatusAsync()
        }
    }

    func refreshLocalCollectorsStatusAsync() async {
        let probe = await archiveBackend.probeLocalCollectors()
        localCollectorsHasFullDiskAccess = probe.hasFDA

        let descriptors: [(providerID: String, displayName: String, dbLabel: String)] = [
            (MacLocalCollectorSourceState.messagesProviderID, "Apple Messages", "chat.db"),
            (MacLocalCollectorSourceState.whatsAppLocalProviderID, "WhatsApp Desktop", "ChatStorage.sqlite")
        ]

        localCollectorSources = descriptors.map { item in
            let availability = Self.mapLocalAvailability(probe.statuses[item.providerID] ?? .missingDatabase)
            let summary = localCollectorLastSummaries[item.providerID]
            let errorCode = localCollectorLastErrorCodes[item.providerID]
            return MacLocalCollectorSourceState(
                providerID: item.providerID,
                displayName: item.displayName,
                databaseLabel: item.dbLabel,
                isEnabled: isLocalCollectorEnabled(providerID: item.providerID),
                availability: availability,
                lastSyncAt: summary?.collectedAt,
                lastConversationsSynced: summary?.conversationsSynced,
                lastMessagesIngested: summary?.messagesIngested,
                lastHandoffsUpgraded: summary?.handoffsUpgraded,
                lastErrorCode: errorCode
            )
        }
    }

    func setLocalCollectorEnabled(_ enabled: Bool, providerID: String) async throws {
        let normalizedID = ArchiveHandleNormalizer.normalize(providerID)
        UserDefaults.standard.set(enabled, forKey: Self.localCollectorEnabledDefaultsKey(providerID: normalizedID))
        await refreshLocalCollectorsStatusAsync()
        if enabled {
            if let source = localCollectorSources.first(where: { $0.providerID == normalizedID }),
               source.availability == .available {
                _ = try await syncLocalCollector(providerID: normalizedID)
            }
        }
    }

    @discardableResult
    func syncLocalCollector(providerID: String) async throws -> String? {
        let normalizedID = ArchiveHandleNormalizer.normalize(providerID)
        syncingLocalCollectorIDs.insert(normalizedID)
        defer { syncingLocalCollectorIDs.remove(normalizedID) }

        do {
            let summary = try await archiveBackend.collectLocalSource(providerID: normalizedID, limit: 500)
            localCollectorLastSummaries[normalizedID] = summary
            localCollectorLastErrorCodes.removeValue(forKey: normalizedID)

            if summary.conversationsSynced > 0 || summary.messagesIngested > 0 || summary.handoffsUpgraded > 0 {
                let descriptors = await fetchRecentObservationDescriptorsReadOnly(limit: 200)
                if !descriptors.isEmpty {
                    _ = try? await archiveBackend.reconcileObservations(descriptors)
                }
            }

            await refreshArchiveAccountsAsync()
            await refreshLocalCollectorsStatusAsync()
            notifyArchiveThreadChanged()

            var parts: [String] = [
                "\(summary.conversationsSynced) conversations",
                "\(summary.messagesIngested) new messages"
            ]
            if summary.handoffsUpgraded > 0 {
                parts.append("\(summary.handoffsUpgraded) handoffs confirmed")
            }
            return "Synced " + parts.joined(separator: " · ") + "."
        } catch let error as LocalCollectorError {
            localCollectorLastErrorCodes[normalizedID] = error.code.rawValue
            await refreshLocalCollectorsStatusAsync()
            throw error
        } catch {
            localCollectorLastErrorCodes[normalizedID] = LocalCollectorErrorCode.queryFailed.rawValue
            await refreshLocalCollectorsStatusAsync()
            throw error
        }
    }

    private static func mapLocalAvailability(_ status: LocalDBAccessStatus) -> MacLocalCollectorAvailability {
        switch status {
        case .available: return .available
        case .missingDatabase: return .missingDatabase
        case .fullDiskAccessDenied: return .fullDiskAccessDenied
        case .unreadable: return .unreadable
        }
    }

    func startGitHubArchiveDeviceAuth(clientID: String) async throws -> GitHubDeviceCodeResponse {
        try await archiveBackend.startGitHubDeviceAuth(clientID: clientID)
    }

    func completeGitHubArchiveDeviceAuth(
        clientID: String,
        response: GitHubDeviceCodeResponse
    ) async throws -> ConnectorAccount {
        let account = try await archiveBackend.completeGitHubDeviceAuth(clientID: clientID, response: response)
        await refreshArchiveAccountsAsync()
        return account
    }

    func notifyArchiveThreadChanged() {
        archiveThreadRefreshRevision &+= 1
    }

    @discardableResult
    func setArchiveNativeReplyEnabled(_ enabled: Bool, accountID: String) async throws -> ConnectorAccount {
        let updated = try await archiveBackend.setNativeReplyEnabled(enabled, accountID: accountID)
        await refreshArchiveAccountsAsync()
        notifyArchiveThreadChanged()
        return updated
    }

    func syncArchiveAccount(accountID: String) async throws {
        syncingArchiveAccountIDs.insert(accountID)
        defer { syncingArchiveAccountIDs.remove(accountID) }

        do {
            let batch = try await archiveBackend.syncAccount(accountID: accountID)
            if let batch, !batch.conversations.isEmpty || !batch.messages.isEmpty {
                let descriptors = await fetchRecentObservationDescriptorsReadOnly(limit: 200)
                if !descriptors.isEmpty {
                    _ = try? await archiveBackend.reconcileObservations(descriptors)
                }
            }
            await refreshArchiveAccountsAsync()
            notifyArchiveThreadChanged()
        } catch {
            await refreshArchiveAccountsAsync()
            throw error
        }
    }

    func disconnectArchiveAccount(accountID: String) async throws {
        try await archiveBackend.disconnectAccount(accountID: accountID)
        await refreshArchiveAccountsAsync()
    }

    // MARK: - Phase 2 Unified Reply, Drafting & Writing Style (#347, #351, #352)

    func resolveReplyRoutePlan(
        appID: String,
        conversation: ArchiveConversation? = nil,
        personHandles: [ContactChannelHandle] = [],
        preferredChannel: CommunicationChannel? = nil,
        threadWebURL: URL? = nil
    ) async -> ReplyRoutePlan {
        await archiveBackend.resolveReplyRoutePlan(
            appID: appID,
            conversation: conversation,
            personHandles: personHandles,
            preferredChannel: preferredChannel,
            threadWebURL: threadWebURL
        )
    }

    func loadPendingFailedOutboxEntry(conversationID: String) async -> ReplyOutboxEntry? {
        await archiveBackend.pendingFailedOutboxEntry(conversationID: conversationID)
    }

    func generateGroundedReplyDrafts(
        request: DraftAssemblyRequest,
        fallbackContext: ReplyDraftContext
    ) async throws -> ReplyDraftResult {
        try await archiveBackend.generateGroundedReplyDrafts(
            request: request,
            fallbackContext: fallbackContext
        )
    }

    func generateGroundedReplyDraftsWithContext(
        request: DraftAssemblyRequest,
        fallbackContext: ReplyDraftContext
    ) async throws -> (context: ReplyDraftContext, result: ReplyDraftResult) {
        try await archiveBackend.generateGroundedReplyDraftsWithContext(
            request: request,
            fallbackContext: fallbackContext
        )
    }

    func sendNativeReply(
        draft: NativeReplyDraft,
        providerID: String,
        senderHandle: String = "self"
    ) async throws -> MacNativeReplyOutcome {
        try await archiveBackend.sendNativeReply(
            draft: draft,
            providerID: providerID,
            senderHandle: senderHandle
        )
    }

    func retryFailedReply(
        clientIdempotencyKey: String,
        accountID: String,
        providerID: String,
        providerThreadID: String
    ) async throws -> MacNativeReplyOutcome {
        try await archiveBackend.retryFailedReply(
            clientIdempotencyKey: clientIdempotencyKey,
            accountID: accountID,
            providerID: providerID,
            providerThreadID: providerThreadID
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
        participants: [ArchiveParticipant] = []
    ) async throws -> ArchiveMessage {
        try await archiveBackend.recordHandoffReply(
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

    /// Reads saved `PersonNote` records for `personID` read-only off-main-actor for on-device draft grounding (#351).
    func loadPersonNotesSummaryReadOnly(personID: String, limit: Int = 5) async -> String? {
        let trimmedID = personID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else { return nil }
        let clampedLimit = max(1, min(limit, 20))
        return await withCheckedContinuation { continuation in
            worker.withStore({ db in
                let notes = try db.personNotes(for: trimmedID)
                let formatted = notes.prefix(clampedLimit).compactMap { note -> String? in
                    let title = note.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    let body = note.body.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !title.isEmpty && !body.isEmpty { return "\(title): \(body)" }
                    if !body.isEmpty { return body }
                    if !title.isEmpty { return title }
                    return nil
                }.joined(separator: "\n")
                return formatted.isEmpty ? nil : formatted
            }, completion: { result in
                switch result {
                case .success(let summary):
                    continuation.resume(returning: summary)
                case .failure:
                    continuation.resume(returning: nil)
                }
            })
        }
    }

    func loadWritingStyleProfile(scopeKey: String) async throws -> WritingStyleProfile? {
        try await archiveBackend.writingStyleProfile(scopeKey: scopeKey)
    }

    @discardableResult
    func saveWritingStyleProfile(scopeKey: String, styleNotes: String) async throws -> WritingStyleProfile {
        try await archiveBackend.saveWritingStyleProfile(scopeKey: scopeKey, styleNotes: styleNotes)
    }

    func deleteWritingStyleProfile(scopeKey: String) async throws {
        try await archiveBackend.deleteWritingStyleProfile(scopeKey: scopeKey)
    }

    func scheduleDebouncedArchiveSyncIfDue(debounceSeconds: TimeInterval = 300) {
        let anyLocalEnabled = isLocalCollectorEnabled(providerID: MacLocalCollectorSourceState.messagesProviderID)
            || isLocalCollectorEnabled(providerID: MacLocalCollectorSourceState.whatsAppLocalProviderID)
        guard archiveBackend.databaseFileExists || anyLocalEnabled else { return }
        let now = Date()
        if let last = lastArchiveSyncAttemptAt, now.timeIntervalSince(last) < debounceSeconds {
            return
        }
        lastArchiveSyncAttemptAt = now
        let backend = archiveBackend
        let messagesOptedIn = isLocalCollectorEnabled(providerID: MacLocalCollectorSourceState.messagesProviderID)
        let whatsAppOptedIn = isLocalCollectorEnabled(providerID: MacLocalCollectorSourceState.whatsAppLocalProviderID)
        archiveSyncTask?.cancel()
        archiveSyncTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            if let accounts = try? await backend.listAccountsIfDatabaseExists(), !accounts.isEmpty {
                let syncableProviders: Set<String> = [
                    MacArchiveBackend.githubProviderID,
                    MacArchiveBackend.linearProviderID
                ]
                for account in accounts where syncableProviders.contains(ArchiveHandleNormalizer.normalize(account.providerID)) {
                    guard !Task.isCancelled else { return }
                    try? await self?.syncArchiveAccount(accountID: account.accountID)
                }
            }
            if messagesOptedIn || whatsAppOptedIn {
                let probe = await backend.probeLocalCollectors()
                if messagesOptedIn && probe.statuses[MacLocalCollectorSourceState.messagesProviderID] == .available {
                    guard !Task.isCancelled else { return }
                    _ = try? await self?.syncLocalCollector(providerID: MacLocalCollectorSourceState.messagesProviderID)
                }
                if whatsAppOptedIn && probe.statuses[MacLocalCollectorSourceState.whatsAppLocalProviderID] == .available {
                    guard !Task.isCancelled else { return }
                    _ = try? await self?.syncLocalCollector(providerID: MacLocalCollectorSourceState.whatsAppLocalProviderID)
                }
            }
        }
    }

    private func fetchRecentObservationDescriptorsReadOnly(limit: Int) async -> [ArchiveObservationDescriptor] {
        await withCheckedContinuation { continuation in
            worker.withStore({ db in
                let entries = try db.inbox(InboxQuery(scope: .inbox(app: nil, saved: false), limit: limit))
                return entries.map { entry in
                    ArchiveObservationDescriptor(
                        observationID: entry.id,
                        appID: entry.app,
                        senderDisplayName: entry.title,
                        senderHandle: nil,
                        title: ArchiveObservationDescriptor.combinedTitle(
                            title: entry.title,
                            subtitle: entry.subtitle
                        ),
                        bodyPreview: entry.body.isEmpty ? entry.subtitle : entry.body,
                        observedAt: Date(timeIntervalSince1970: entry.capturedAt)
                    )
                }
            }, completion: { result in
                switch result {
                case .success(let descriptors):
                    continuation.resume(returning: descriptors)
                case .failure:
                    continuation.resume(returning: [])
                }
            })
        }
    }
}

/// Off-main-actor lazy SQLite + Keychain coordinator for the macOS local Archive Plane.
/// Never opens `archive.sqlite` on app startup and never touches `CaptureStore` or CloudKit.
private final class MacArchiveBackend: @unchecked Sendable {
    static let githubProviderID = "github"
    static let linearProviderID = LinearConnector.providerIdentifier
    static let cursorScope = "default"

    let databaseURL: URL
    private let tokenStore: KeychainTokenStore
    private let githubAuthClient: GitHubDeviceAuthClient
    private let githubConnector: GitHubConnector
    private let linearConnector: LinearConnector
    private let githubReplyConnector: GitHubReplyConnector
    private let exportImporter: ArchiveExportImporter
    private let messagesReader: MessagesChatDBReader
    private let whatsAppReader: WhatsAppDesktopDBReader
    private let replyRouter: ReplyRouter
    private let draftEngine: ReplyDraftEngine
    private let queue = DispatchQueue(
        label: "com.notifdex.macos.archive.db",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private let lock = NSLock()
    private var openedStore: ArchiveStore?

    init(databaseURL: URL) {
        self.databaseURL = databaseURL
        let store = KeychainTokenStore()
        self.tokenStore = store
        self.githubAuthClient = GitHubDeviceAuthClient()
        self.githubConnector = GitHubConnector(
            tokenStore: store,
            configuration: GitHubConnectorConfiguration(cursorScope: Self.cursorScope)
        )
        self.linearConnector = LinearConnector(
            tokenStore: store,
            configuration: LinearConnectorConfiguration(cursorScope: Self.cursorScope)
        )
        let replyConnector = GitHubReplyConnector(tokenStore: store)
        self.githubReplyConnector = replyConnector
        self.exportImporter = ArchiveExportImporter()
        self.messagesReader = MessagesChatDBReader()
        self.whatsAppReader = WhatsAppDesktopDBReader()
        var handoffProviders = ClosedAppsHandoffProvider.allProviders()
        handoffProviders[replyConnector.providerID] = replyConnector
        self.replyRouter = ReplyRouter(
            nativeProviders: [replyConnector.providerID: replyConnector],
            handoffProviders: handoffProviders
        )
        self.draftEngine = ReplyDraftEngine.makeOnDeviceGroundedEngine()
    }

    deinit {
        let store = lock.withLock { () -> ArchiveStore? in
            defer { openedStore = nil }
            return openedStore
        }
        store?.close()
    }

    var databaseFileExists: Bool {
        FileManager.default.fileExists(atPath: databaseURL.path)
    }

    func listAccountsIfDatabaseExists() async throws -> [ConnectorAccount] {
        guard databaseFileExists else { return [] }
        return try await performRead { store in
            try store.listAccounts()
        }
    }

    func thread(forObservationID observationID: Int64, maxMessages: Int) async throws -> ArchiveThread? {
        guard databaseFileExists else { return nil }
        return try await performRead { store in
            try store.thread(forObservationID: observationID, maxMessages: maxMessages)
        }
    }

    func connectGitHubWithPAT(_ token: String) async throws -> ConnectorAccount {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ConnectorError(code: .tokenMissing, context: "macos_github_pat_empty")
        }
        let user = try await githubAuthClient.validatePersonalAccessToken(trimmed)
        return try await persistConnectedGitHubAccount(user: user, accessToken: trimmed)
    }

    func startGitHubDeviceAuth(clientID: String) async throws -> GitHubDeviceCodeResponse {
        try await githubAuthClient.requestDeviceCode(clientID: clientID)
    }

    func completeGitHubDeviceAuth(
        clientID: String,
        response: GitHubDeviceCodeResponse
    ) async throws -> ConnectorAccount {
        let token = try await githubAuthClient.pollUntilAuthorized(clientID: clientID, deviceCode: response)
        let user = try await githubAuthClient.validatePersonalAccessToken(token.accessToken)
        return try await persistConnectedGitHubAccount(user: user, accessToken: token.accessToken)
    }

    func connectLinearWithAPIKey(_ apiKey: String) async throws -> ConnectorAccount {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ConnectorError(code: .tokenMissing, context: "macos_linear_api_key_empty")
        }
        let viewer = try await linearConnector.validateAPIKey(trimmed)
        let normalizedHandle = viewer.normalizedHandle
        let existing = try await performRead { store in
            try store.account(providerID: Self.linearProviderID, accountHandle: normalizedHandle)
        }
        let accountID = existing?.accountID ?? "\(Self.linearProviderID):\(viewer.id)"
        try tokenStore.saveToken(trimmed, forAccountID: accountID)

        let capabilities = linearConnector.capabilities.sorted { $0.rawValue < $1.rawValue }
        let account = ConnectorAccount(
            accountID: accountID,
            providerID: Self.linearProviderID,
            accountHandle: normalizedHandle,
            enabledCapabilities: capabilities,
            lastSyncAt: existing?.lastSyncAt,
            lastErrorCode: nil
        )
        do {
            try await performWrite { store in
                try store.upsertAccount(account)
            }
        } catch {
            if existing == nil {
                try? tokenStore.deleteToken(forAccountID: accountID)
            }
            throw error
        }
        return account
    }

    func importOfficialExport(
        url: URL,
        ownerHandleHint: String?
    ) async throws -> OfficialExportImportSummary {
        let importer = self.exportImporter
        let trimmedHint = ownerHandleHint?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveHint = (trimmedHint?.isEmpty == false) ? trimmedHint : nil
        return try await performWrite { store in
            let didStartAccess = url.startAccessingSecurityScopedResource()
            defer {
                if didStartAccess {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            return try importer.importFile(
                at: url,
                into: store,
                ownerHandleHint: effectiveHint
            )
        }
    }

    func probeLocalCollectors() async -> (hasFDA: Bool, statuses: [String: LocalDBAccessStatus]) {
        let messages = self.messagesReader
        let whatsApp = self.whatsAppReader
        return await withCheckedContinuation { continuation in
            queue.async {
                let messagesStatus = messages.accessStatus()
                let whatsAppStatus = whatsApp.accessStatus()
                let hasFDA = LocalDBAccessProbe.hasFullDiskAccess()
                continuation.resume(returning: (
                    hasFDA: hasFDA,
                    statuses: [
                        messages.providerID: messagesStatus,
                        whatsApp.providerID: whatsAppStatus
                    ]
                ))
            }
        }
    }

    func collectLocalSource(providerID: String, limit: Int) async throws -> LocalDBCollectionSummary {
        let normalized = ArchiveHandleNormalizer.normalize(providerID)
        let collector: any LocalDBCollector
        switch normalized {
        case messagesReader.providerID:
            collector = messagesReader
        case whatsAppReader.providerID:
            collector = whatsAppReader
        default:
            throw LocalCollectorError(code: .unsupportedPlatform, context: "unknown_local_collector")
        }
        return try await performWrite { store in
            try collector.collectIncremental(into: store, limit: limit)
        }
    }

    func syncAccount(accountID: String) async throws -> HistorySyncBatch? {
        guard let account = try await performRead({ try $0.account(id: accountID) }) else {
            return nil
        }
        let normalizedProvider = ArchiveHandleNormalizer.normalize(account.providerID)
        let connector: any HistorySyncConnector
        switch normalizedProvider {
        case Self.githubProviderID:
            connector = githubConnector
        case Self.linearProviderID:
            connector = linearConnector
        default:
            throw ConnectorError(code: .unsupportedCapability, context: "macos_connector_unavailable")
        }
        let existingCursor = try await performRead { store in
            try store.cursor(accountID: account.accountID, scope: Self.cursorScope)
        }
        do {
            let batch = try await connector.syncIncremental(
                accountID: account.accountID,
                cursor: existingCursor
            )
            try await performWrite { store in
                try store.applySyncBatch(
                    accountID: account.accountID,
                    conversations: batch.conversations,
                    messages: batch.messages,
                    participants: batch.participants,
                    cursor: batch.nextCursor,
                    syncedAt: batch.fetchedAt
                )
            }
            return batch
        } catch {
            let code = (error as? ConnectorError)?.code ?? (error is ArchiveDatabaseError ? .storageError : .unknown)
            try? await performWrite { store in
                try store.updateAccountSyncState(
                    accountID: account.accountID,
                    lastSyncAt: account.lastSyncAt,
                    lastErrorCode: code
                )
            }
            throw error
        }
    }

    func reconcileObservations(_ descriptors: [ArchiveObservationDescriptor]) async throws -> [ObservationArchiveLink] {
        guard !descriptors.isEmpty else { return [] }
        return try await performWrite { store in
            try ArchiveReconciler(store: store).reconcile(observations: descriptors)
        }
    }

    @discardableResult
    func setNativeReplyEnabled(_ enabled: Bool, accountID: String) async throws -> ConnectorAccount {
        let trimmedID = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "account_id")
        }
        return try await performWrite { store in
            try store.setAccountCapability(.nativeReply, enabled: enabled, accountID: trimmedID)
        }
    }

    func disconnectAccount(accountID: String) async throws {
        try tokenStore.deleteToken(forAccountID: accountID)
        guard databaseFileExists else { return }
        try await performWrite { store in
            try store.deleteAccount(id: accountID)
        }
    }

    func resolveReplyRoutePlan(
        appID: String,
        conversation: ArchiveConversation?,
        personHandles: [ContactChannelHandle],
        preferredChannel: CommunicationChannel?,
        threadWebURL: URL?
    ) async -> ReplyRoutePlan {
        let accounts = (try? await listAccountsIfDatabaseExists()) ?? []
        return replyRouter.resolve(
            appID: appID,
            conversation: conversation,
            connectedAccounts: accounts,
            personHandles: personHandles,
            preferredChannel: preferredChannel,
            threadWebURL: threadWebURL
        )
    }

    func pendingFailedOutboxEntry(conversationID: String) async -> ReplyOutboxEntry? {
        guard databaseFileExists else { return nil }
        let entries = (try? await performRead { store in
            try store.outboxEntries(conversationID: conversationID)
        }) ?? []
        return entries.last(where: { $0.lastErrorCode != nil })
    }

    func generateGroundedReplyDrafts(
        request: DraftAssemblyRequest,
        fallbackContext: ReplyDraftContext
    ) async throws -> ReplyDraftResult {
        let (_, result) = try await generateGroundedReplyDraftsWithContext(
            request: request,
            fallbackContext: fallbackContext
        )
        return result
    }

    func generateGroundedReplyDraftsWithContext(
        request: DraftAssemblyRequest,
        fallbackContext: ReplyDraftContext
    ) async throws -> (context: ReplyDraftContext, result: ReplyDraftResult) {
        let assembled: ReplyDraftContext
        if databaseFileExists {
            assembled = try await performRead { store in
                let grounded = try DraftContextAssembler(store: store).assemble(request: request)
                let mergedMessages = grounded.recentMessages.isEmpty
                    ? fallbackContext.recentMessages
                    : grounded.recentMessages
                if grounded.recentMessages == mergedMessages {
                    return grounded
                }
                return DraftContextAssembler.assemble(
                    request: request,
                    conversationSubject: grounded.conversationSubject ?? fallbackContext.conversationSubject,
                    recentMessages: mergedMessages,
                    globalStyleNotes: grounded.globalStyleNotes ?? fallbackContext.globalStyleNotes,
                    personStyleNotes: grounded.personStyleNotes ?? fallbackContext.personStyleNotes
                )
            }
        } else {
            assembled = DraftContextAssembler.assemble(
                request: request,
                conversationSubject: fallbackContext.conversationSubject,
                recentMessages: fallbackContext.recentMessages,
                globalStyleNotes: fallbackContext.globalStyleNotes,
                personStyleNotes: fallbackContext.personStyleNotes
            )
        }
        let engine = self.draftEngine
        let result = try await Task.detached(priority: .userInitiated) {
            try await engine.generateDrafts(context: assembled)
        }.value
        return (assembled, result)
    }

    func sendNativeReply(
        draft: NativeReplyDraft,
        providerID: String,
        senderHandle: String
    ) async throws -> MacNativeReplyOutcome {
        let normalizedProvider = ArchiveHandleNormalizer.normalize(providerID)
        guard normalizedProvider == Self.githubProviderID else {
            throw ConnectorError(code: .unsupportedCapability, context: "macos_native_reply_provider_unsupported")
        }
        _ = try await performWrite { store in
            try store.insertOptimisticReply(
                conversationID: draft.conversationID,
                accountID: draft.accountID,
                providerID: normalizedProvider,
                senderHandle: senderHandle,
                bodyPlain: draft.bodyPlain,
                clientIdempotencyKey: draft.clientIdempotencyKey
            )
        }
        do {
            let receipt = try await githubReplyConnector.sendReply(draft)
            let confirmed = try await performWrite { store in
                try store.confirmSentReply(
                    clientIdempotencyKey: draft.clientIdempotencyKey,
                    providerMessageID: receipt.providerMessageID,
                    sentAt: receipt.sentAt
                )
            }
            return .sent(message: confirmed, receipt: receipt)
        } catch {
            let code = Self.classifyReplyErrorCode(error)
            let failed = try await performWrite { store in
                try store.markReplyFailed(
                    clientIdempotencyKey: draft.clientIdempotencyKey,
                    errorCode: code
                )
            }
            return .failed(outboxEntry: failed, errorCode: code)
        }
    }

    func retryFailedReply(
        clientIdempotencyKey: String,
        accountID: String,
        providerID: String,
        providerThreadID: String
    ) async throws -> MacNativeReplyOutcome {
        let normalizedProvider = ArchiveHandleNormalizer.normalize(providerID)
        guard normalizedProvider == Self.githubProviderID else {
            throw ConnectorError(code: .unsupportedCapability, context: "macos_native_reply_provider_unsupported")
        }
        let prepared = try await performWrite { store in
            try store.prepareReplyRetry(clientIdempotencyKey: clientIdempotencyKey)
        }
        let retryDraft = NativeReplyDraft(
            accountID: accountID,
            conversationID: prepared.message.conversationID,
            providerThreadID: providerThreadID,
            bodyPlain: prepared.message.bodyPlain,
            clientIdempotencyKey: prepared.outboxEntry.clientIdempotencyKey
        )
        do {
            let receipt = try await githubReplyConnector.sendReply(retryDraft)
            let confirmed = try await performWrite { store in
                try store.confirmSentReply(
                    clientIdempotencyKey: prepared.outboxEntry.clientIdempotencyKey,
                    providerMessageID: receipt.providerMessageID,
                    sentAt: receipt.sentAt
                )
            }
            return .sent(message: confirmed, receipt: receipt)
        } catch {
            let code = Self.classifyReplyErrorCode(error)
            let failed = try await performWrite { store in
                try store.markReplyFailed(
                    clientIdempotencyKey: prepared.outboxEntry.clientIdempotencyKey,
                    errorCode: code
                )
            }
            return .failed(outboxEntry: failed, errorCode: code)
        }
    }

    func recordHandoffReply(
        conversationID: String,
        accountID: String?,
        appID: String,
        providerThreadID: String?,
        subject: String,
        senderHandle: String,
        bodyPlain: String,
        observationID: Int64? = nil,
        participants: [ArchiveParticipant] = []
    ) async throws -> ArchiveMessage {
        try await performWrite { store in
            try store.recordHandoffReply(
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
    }

    func writingStyleProfile(scopeKey: String) async throws -> WritingStyleProfile? {
        guard databaseFileExists else { return nil }
        return try await performRead { store in
            try store.writingStyleProfile(scopeKey: scopeKey)
        }
    }

    func saveWritingStyleProfile(scopeKey: String, styleNotes: String) async throws -> WritingStyleProfile {
        let profile = WritingStyleProfile(
            scopeKey: scopeKey,
            styleNotes: styleNotes.trimmingCharacters(in: .whitespacesAndNewlines),
            updatedAt: Date()
        )
        try await performWrite { store in
            try store.upsertWritingStyleProfile(profile)
        }
        return profile
    }

    func deleteWritingStyleProfile(scopeKey: String) async throws {
        guard databaseFileExists else { return }
        try await performWrite { store in
            try store.deleteWritingStyleProfile(scopeKey: scopeKey)
        }
    }

    private static func classifyReplyErrorCode(_ error: Error) -> ConnectorErrorCode {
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
            default:
                return .networkUnavailable
            }
        }
        return .unknown
    }

    private func persistConnectedGitHubAccount(
        user: GitHubAuthenticatedUser,
        accessToken: String
    ) async throws -> ConnectorAccount {
        let normalizedHandle = user.normalizedHandle
        let existing = try await performRead { store in
            try store.account(providerID: Self.githubProviderID, accountHandle: normalizedHandle)
        }
        let accountID = existing?.accountID ?? "\(Self.githubProviderID):\(user.id)"
        try tokenStore.saveToken(accessToken, forAccountID: accountID)

        var capabilitySet = Set(githubConnector.capabilities)
        if let existing, existing.enabledCapabilities.contains(.nativeReply) {
            capabilitySet.insert(.nativeReply)
        }
        let capabilities = capabilitySet.sorted { $0.rawValue < $1.rawValue }
        let account = ConnectorAccount(
            accountID: accountID,
            providerID: Self.githubProviderID,
            accountHandle: normalizedHandle,
            enabledCapabilities: capabilities,
            lastSyncAt: existing?.lastSyncAt,
            lastErrorCode: nil
        )
        do {
            try await performWrite { store in
                try store.upsertAccount(account)
            }
        } catch {
            if existing == nil {
                try? tokenStore.deleteToken(forAccountID: accountID)
            }
            throw error
        }
        return account
    }

    private func resolveStore() throws -> ArchiveStore {
        try lock.withLock {
            if let openedStore {
                return openedStore
            }
            let parent = databaseURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            let created = try ArchiveStore(databaseURL: databaseURL)
            openedStore = created
            return created
        }
    }

    private func performRead<T: Sendable>(
        _ block: @escaping @Sendable (ArchiveStore) throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [weak self] in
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

    private func performWrite<T: Sendable>(
        _ block: @escaping @Sendable (ArchiveStore) throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async(flags: .barrier) { [weak self] in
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
}
#endif
