#if os(macOS)
import AppKit
import ApplicationServices
import Foundation
import NotifdexCore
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
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()
    @Published var state = AppCaptureState()
    @Published private var savingCount = 0
    @Published var uiError: String?
    @Published var onboardingDismissed: Bool = UserDefaults.standard.bool(forKey: "notifdex.macos.onboardingDismissed")
    @Published var onboardingIPhoneAcknowledged: Bool = UserDefaults.standard.bool(forKey: "notifdex.macos.onboardingIPhoneAcknowledged")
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
    @Published var showingStorageBreakdown = false
    @Published var storageBusy = false
    @Published var storageResultMessage: String?
    @Published var storageError: String?
    @Published var agentAccessPolicy: AgentReadPolicy = AgentReadPolicy.defaultSecure(enabled: false)
    @Published var agentAccessWorkspaces: [WorkspaceRecord] = []
    @Published var agentAccessStatusMessage: String?
    @Published var agentAccessError: String?
    @Published var pendingAgentsWorkspaceRequestID = 0
    @Published var pendingDeepLink: MenuBarDeepLink?
    @Published var menuBarCounts = MenuBarCounts()
    @Published var menuBarSnapshot = MenuBarSnapshot()
    @Published var menuBarPopoverOpen = false
    private let loginQueue = DispatchQueue(label: "com.notifdex.login", qos: .utility)
    let worker: CaptureWorker
    let appearance: AppearanceSettings
    private let databaseURL: URL
    private var sleepObservers: [NSObjectProtocol] = []
    private var activeObserver: NSObjectProtocol?
    private var lastObservedCaptureAt: Date?
    private var autoSyncEngine: AutoSyncEngine?

    init() {
        let smoke = CommandLine.arguments.contains("--smoke-test")
        let directory = smoke
            ? FileManager.default.temporaryDirectory.appendingPathComponent("notifdex-smoke-" + UUID().uuidString)
            : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Notifdex")
        databaseURL = directory.appendingPathComponent("capture.db")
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
            }
        }
        setupAutoSyncEngine()
        refreshSyncState()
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
            return (report, preview)
        }, completion: { [weak self] result in
            guard let self else { return }
            self.storageBusy = false
            switch result {
            case .success(let pair):
                self.storageReport = pair.0
                self.storagePreview = pair.1
            case .failure(let error):
                self.storageError = error.localizedDescription
            }
        })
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
}
#endif
