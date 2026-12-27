import Foundation
import NotifdexArchive
import NotifdexConnectors
import Observation
import SwiftUI
import UIKit
import class NotifdexCore.AutoSyncEngine
import enum NotifdexCore.AutoSyncTrigger
import class NotifdexCore.CloudKitSyncTransport
import struct NotifdexCore.InboxRuleMatch
import struct NotifdexCore.SyncRunResult

/// Composition root owned by `NotifdexiOSApp`.
///
/// Wires the Core spine (`DatabaseCoordinator`, `StoreChangeBus`, 5 async domain repositories,
/// `ContactAvatarCache`), the 5 `@Observable` feature stores, `AutoSyncEngine`, and cross-process
/// Shortcuts Darwin notifications without performing any eager SQLite reads on launch.
@MainActor
@Observable
final class AppDependencies {
    static let shortcutInstallURL = URL(string: "https://www.icloud.com/shortcuts/d7652e3b1e164775aeb7bff32e3413de")!
    static let setupWalkthroughURL = URL(string: "https://notifdex.com/ios-setup")!

    @ObservationIgnored let service: CaptureService
    @ObservationIgnored let coordinator: DatabaseCoordinator
    @ObservationIgnored let changeBus: StoreChangeBus
    @ObservationIgnored let inboxRepository: InboxRepository
    @ObservationIgnored let peopleRepository: PeopleRepository
    @ObservationIgnored let todayCalendarRepository: TodayCalendarRepository
    @ObservationIgnored let notesRepository: NotesRepository
    @ObservationIgnored let settingsSyncRepository: SettingsSyncRepository
    @ObservationIgnored let archiveRepository: ArchiveRepository
    @ObservationIgnored let replyCoordinator: ArchiveReplyCoordinator
    @ObservationIgnored let contactAvatarCache: ContactAvatarCache
    @ObservationIgnored let backgroundTaskRunner: any BackgroundTaskRunning
    @ObservationIgnored let isScreenshotDemo: Bool

    let inboxStore: InboxStore
    let peopleStore: PeopleStore
    let todayStore: TodayCalendarStore
    let notesStore: NotesStore
    let settingsStore: SettingsSyncStore

    var toastMessage: String? = nil
    var toastUndoAction: IOSTriageUndoAction? = nil
    var safariSheetItem: SafariSheetURL? = nil

    @ObservationIgnored private var toastDismissTask: Task<Void, Never>?
    @ObservationIgnored private var autoSyncEngine: AutoSyncEngine?
    @ObservationIgnored private var sceneActivationTask: Task<Void, Never>?
    @ObservationIgnored private var spoolDrainTask: Task<Void, Never>?
    @ObservationIgnored private var backgroundSuspensionTask: Task<Void, Never>?
    @ObservationIgnored private var archiveSyncTask: Task<Void, Never>?
    @ObservationIgnored private var lastArchiveSyncAttemptAt: Date?
    @ObservationIgnored private let archiveDatabaseURL: URL
    @ObservationIgnored private var isSceneActive: Bool = false
    @ObservationIgnored private var darwinRegistered: Bool = false
    @ObservationIgnored private var contactsStoreObserver: NSObjectProtocol?
    @ObservationIgnored private var contactsIndexRefreshTask: Task<Void, Never>?
    @ObservationIgnored private(set) var lastConfiguredAutoSync: (paired: Bool, autoEnabled: Bool)?
    @ObservationIgnored private(set) var triggeredAutoSyncReasons: [AutoSyncTrigger] = []

    init(
        service: CaptureService = .shared,
        isScreenshotDemo: Bool = false,
        defaults: UserDefaults? = nil,
        backgroundTaskRunner: any BackgroundTaskRunning = UIApplicationBackgroundTaskRunner.shared
    ) {
        self.service = service
        self.coordinator = service.coordinator
        self.changeBus = service.changeBus
        self.inboxRepository = service.inboxRepository
        self.peopleRepository = service.peopleRepository
        self.todayCalendarRepository = service.todayCalendarRepository
        self.notesRepository = service.notesRepository
        self.settingsSyncRepository = service.settingsSyncRepository
        self.contactAvatarCache = service.peopleRepository.avatarCache
        self.backgroundTaskRunner = backgroundTaskRunner
        self.isScreenshotDemo = isScreenshotDemo

        let resolvedDefaults = defaults ?? (isScreenshotDemo ? nil : .standard)
        let resolvedArchiveURL = ArchiveRepository.defaultArchiveDatabaseURL(alongside: service.coreDatabaseURL)
        self.archiveDatabaseURL = resolvedArchiveURL
        let archiveTokenStore = KeychainTokenStore()
        let githubConnector = GitHubConnector(
            tokenStore: archiveTokenStore,
            configuration: GitHubConnectorConfiguration(cursorScope: ArchiveRepository.defaultCursorScope)
        )
        let linearConnector = LinearConnector(
            tokenStore: archiveTokenStore,
            configuration: LinearConnectorConfiguration(cursorScope: ArchiveRepository.defaultCursorScope)
        )
        let repo = ArchiveRepository(
            databaseURL: resolvedArchiveURL,
            changeBus: service.changeBus,
            tokenStore: archiveTokenStore,
            connectors: [
                githubConnector.providerID: githubConnector,
                linearConnector.providerID: linearConnector
            ]
        )
        self.archiveRepository = repo

        let githubReplyConnector = GitHubReplyConnector(tokenStore: archiveTokenStore)
        var handoffProviders = ClosedAppsHandoffProvider.allProviders()
        handoffProviders[githubReplyConnector.providerID] = githubReplyConnector
        self.replyCoordinator = ArchiveReplyCoordinator(
            archiveRepository: repo,
            nativeProviders: [githubReplyConnector.providerID: githubReplyConnector],
            handoffProviders: handoffProviders,
            draftEngine: ReplyDraftEngine.makeOnDeviceGroundedEngine()
        )

        // Wire read-only post-sync and post-export-import reconciliation without touching
        // CaptureStore or opening SQLite eagerly.
        let inboxRepoForReconcile = service.inboxRepository
        let reconcileRecentObservations: @Sendable () async -> Void = { [weak repo] in
            guard let repo else { return }
            do {
                let page = try await inboxRepoForReconcile.fetchPage(
                    scope: .inbox(app: nil, saved: false),
                    readFilter: .all,
                    search: "",
                    order: .newestFirst,
                    limit: 200,
                    after: nil,
                    includeUnreadCount: false
                )
                let descriptors: [ArchiveObservationDescriptor] = page.items.map { item in
                    let entry = item.primary
                    return ArchiveObservationDescriptor(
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
                _ = try await repo.reconcileObservations(descriptors)
            } catch {
                // Reconciliation is best-effort and must never fail or log PII.
            }
        }
        repo.setReconcileHandler { batch in
            guard !batch.conversations.isEmpty || !batch.messages.isEmpty else { return }
            await reconcileRecentObservations()
        }
        repo.setExportImportReconcileHandler { summary in
            guard summary.conversationsImported > 0 || summary.messagesImported > 0 else { return }
            await reconcileRecentObservations()
        }

        // Create stores with zero eager SQLite queries — each store loads lazily when its tab becomes active.
        var toastRelay: ((String, IOSTriageUndoAction?) -> Void)?
        var syncTriggerRelay: ((AutoSyncTrigger) -> Void)?

        self.inboxStore = InboxStore(
            repository: service.inboxRepository,
            changeBus: service.changeBus,
            defaults: resolvedDefaults,
            onToast: { msg, undo in toastRelay?(msg, undo) },
            onLocalMutation: { syncTriggerRelay?(.localEdit) }
        )
        self.peopleStore = PeopleStore(
            repository: service.peopleRepository,
            changeBus: service.changeBus,
            defaults: resolvedDefaults,
            onToast: { msg in toastRelay?(msg, nil) },
            onLocalMutation: { syncTriggerRelay?(.localEdit) }
        )
        self.todayStore = TodayCalendarStore(
            repository: service.todayCalendarRepository,
            changeBus: service.changeBus,
            defaults: resolvedDefaults
        )
        self.notesStore = NotesStore(
            repository: service.notesRepository,
            changeBus: service.changeBus,
            onLocalMutation: { syncTriggerRelay?(.localEdit) }
        )
        self.settingsStore = SettingsSyncStore(
            repository: service.settingsSyncRepository,
            changeBus: service.changeBus,
            isScreenshotDemo: isScreenshotDemo
        )

        toastRelay = { [weak self] message, undo in
            self?.showToast(message, undoAction: undo)
        }
        syncTriggerRelay = { [weak self] trigger in
            self?.triggerAutoSync(trigger)
        }
        self.todayStore.onToast = { [weak self] message, undo in
            self?.showToast(message, undoAction: undo)
        }
        self.todayStore.onLocalEdit = { [weak self] in
            self?.triggerAutoSync(.localEdit)
        }
        self.settingsStore.onToast = { [weak self] message in
            self?.showToast(message)
        }
        self.settingsStore.onSyncStateChanged = { [weak self] in
            guard let self else { return }
            self.peopleStore.isSyncPaired = self.settingsStore.isSyncPaired
            self.reconfigureAutoSync()
        }

        if !isScreenshotDemo {
            setupAutoSyncEngine()
            registerDarwinObserver()
            contactsStoreObserver = IOSAppleContactsService.observeStoreChanges { [weak self] in
                Task { @MainActor [weak self] in
                    self?.scheduleContactsLookupIndexRefresh()
                }
            }
        }
    }

    deinit {
        toastDismissTask?.cancel()
        sceneActivationTask?.cancel()
        spoolDrainTask?.cancel()
        backgroundSuspensionTask?.cancel()
        archiveSyncTask?.cancel()
        contactsIndexRefreshTask?.cancel()
        if let contactsStoreObserver {
            NotificationCenter.default.removeObserver(contactsStoreObserver)
        }
        archiveRepository.closeStore()
        replyCoordinator.closeStore()
        if let engine = autoSyncEngine {
            Task { await engine.stop() }
        }
        if darwinRegistered {
            CFNotificationCenterRemoveObserver(
                CFNotificationCenterGetDarwinNotifyCenter(),
                Unmanaged.passUnretained(self).toOpaque(),
                CFNotificationName(CaptureService.darwinChangeNotificationName as CFString),
                nil
            )
        }
    }

    // MARK: - Scene Lifecycle & CloudKit Auto-Sync

    func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .active:
            isSceneActive = true
            backgroundSuspensionTask?.cancel()
            backgroundSuspensionTask = nil
            reloadActiveStoresIfNeeded()
            if service.pendingSpool.hasPendingItems() {
                spoolDrainTask?.cancel()
                let captureService = self.service
                spoolDrainTask = Task { @MainActor [weak self] in
                    let summary = await captureService.drainPendingSpoolIfNeeded()
                    guard !Task.isCancelled, summary.captured > 0 else { return }
                    self?.reloadActiveStoresIfNeeded()
                }
            }
            if isScreenshotDemo {
                reconfigureAutoSync()
                triggerAutoSync(.foreground)
            } else {
                sceneActivationTask?.cancel()
                sceneActivationTask = Task { @MainActor [weak self] in
                    await self?.hydrateSyncFlagsAndActivateAutoSync()
                }
            }
        case .inactive:
            isSceneActive = false
            sceneActivationTask?.cancel()
            sceneActivationTask = nil
            archiveSyncTask?.cancel()
            archiveSyncTask = nil
            if let engine = autoSyncEngine {
                Task {
                    await engine.configure(paired: settingsStore.isSyncPaired, autoEnabled: false)
                }
            }
        case .background:
            isSceneActive = false
            sceneActivationTask?.cancel()
            sceneActivationTask = nil
            spoolDrainTask?.cancel()
            spoolDrainTask = nil
            archiveSyncTask?.cancel()
            archiveSyncTask = nil
            let paired = settingsStore.isSyncPaired
            let engine = autoSyncEngine
            let coordinator = self.coordinator
            let archiveRepo = self.archiveRepository
            let runner = self.backgroundTaskRunner
            backgroundSuspensionTask?.cancel()
            backgroundSuspensionTask = Task {
                try? await runner.withBackgroundTask(name: "com.notifdex.ios.suspend-checkpoint") {
                    if let engine {
                        await engine.configure(paired: paired, autoEnabled: false)
                    }
                    await coordinator.prepareForBackgroundSuspension()
                    archiveRepo.closeStore()
                }
            }
        @unknown default:
            break
        }
    }

    func awaitBackgroundSuspension() async {
        await backgroundSuspensionTask?.value
    }

    func awaitSpoolDrain() async {
        await spoolDrainTask?.value
    }

    func reloadActiveStoresIfNeeded() {
        inboxStore.reloadIfNeeded()
        peopleStore.reloadIfNeeded()
        todayStore.reloadIfNeeded()
        notesStore.reloadIfNeeded()
        settingsStore.reloadIfNeeded()
    }

    func awaitSceneActivation() async {
        await sceneActivationTask?.value
    }

    private func hydrateSyncFlagsAndActivateAutoSync() async {
        if let flags = try? await settingsSyncRepository.fetchLightweightSyncFlags() {
            guard !Task.isCancelled, isSceneActive else { return }
            settingsStore.applyLightweightSyncFlags(flags)
            peopleStore.isSyncPaired = flags.isSyncPaired
        }
        guard !Task.isCancelled, isSceneActive else { return }
        await reconfigureAutoSyncAsync()
        await triggerAutoSyncAsync(.foreground)
        Task { @MainActor [weak self] in
            await self?.settingsStore.runAutomaticCleanupIfDue(afterSyncSettle: true)
        }
        scheduleContactsLookupIndexRefresh()
        scheduleDebouncedArchiveSyncIfDue()
    }

    func scheduleContactsLookupIndexRefresh() {
        guard !isScreenshotDemo else { return }
        let auth = IOSAppleContactsService.authorizationStatus()
        guard auth.canReadContacts || inboxStore.customHideRules.contains(where: \.usesContactsCondition) else {
            return
        }
        contactsIndexRefreshTask?.cancel()
        let store = inboxStore
        contactsIndexRefreshTask = Task { @MainActor in
            await store.refreshContactsLookupIndex()
        }
    }

    /// Triggers an off-main-actor incremental archive sync at most once per 5 minutes when
    /// `archive.sqlite` already exists and has connected accounts. Strictly a no-op on fresh/cold launch.
    func scheduleDebouncedArchiveSyncIfDue(debounceSeconds: TimeInterval = 300) {
        guard !isScreenshotDemo, isSceneActive else { return }
        guard FileManager.default.fileExists(atPath: archiveDatabaseURL.path) else { return }
        let now = Date()
        if let last = lastArchiveSyncAttemptAt, now.timeIntervalSince(last) < debounceSeconds {
            return
        }
        lastArchiveSyncAttemptAt = now
        let repo = archiveRepository
        archiveSyncTask?.cancel()
        archiveSyncTask = Task.detached(priority: .utility) {
            guard !Task.isCancelled else { return }
            guard let accounts = try? await repo.connectedAccounts(), !accounts.isEmpty else {
                return
            }
            let syncableProviders: Set<String> = [
                GitHubConnector.providerIdentifier,
                LinearConnector.providerIdentifier
            ]
            for account in accounts where syncableProviders.contains(ArchiveHandleNormalizer.normalize(account.providerID)) {
                guard !Task.isCancelled else { return }
                _ = try? await repo.triggerIncrementalSync(
                    accountID: account.accountID,
                    cursorScope: ArchiveRepository.defaultCursorScope
                )
            }
        }
    }

    func reconfigureAutoSync() {
        Task { @MainActor [weak self] in
            await self?.reconfigureAutoSyncAsync()
        }
    }

    private func reconfigureAutoSyncAsync() async {
        #if canImport(CloudKit)
        let entitled = CloudKitSyncTransport().hasCloudKitEntitlement()
        let paired = settingsStore.isSyncPaired
        let autoEnabled = settingsStore.autoSyncEnabled
        let effectiveAuto = isSceneActive && paired && autoEnabled && entitled
        lastConfiguredAutoSync = (paired: paired, autoEnabled: effectiveAuto)
        if let engine = autoSyncEngine {
            await engine.configure(paired: paired, autoEnabled: effectiveAuto)
        }
        if effectiveAuto {
            Task {
                try? await CloudKitSyncTransport().ensureDatabaseSubscription()
            }
        }
        #endif
    }

    func triggerAutoSync(_ reason: AutoSyncTrigger) {
        triggeredAutoSyncReasons.append(reason)
        guard let engine = autoSyncEngine else { return }
        Task {
            await engine.trigger(reason)
        }
    }

    private func triggerAutoSyncAsync(_ reason: AutoSyncTrigger) async {
        triggeredAutoSyncReasons.append(reason)
        guard let engine = autoSyncEngine else { return }
        await engine.trigger(reason)
    }

    func syncNowWithCloudKit(fullResync: Bool = false) {
        #if canImport(CloudKit)
        settingsStore.clearError()
        if let engine = autoSyncEngine {
            Task { @MainActor [weak self] in
                guard let self else { return }
                if fullResync {
                    try? await self.settingsSyncRepository.resetLocalSyncCursors()
                }
                await self.reconfigureAutoSyncAsync()
                await engine.trigger(.manual)
            }
            return
        }
        guard !settingsStore.isSyncing else { return }
        settingsStore.updateSyncProgress(isSyncing: true)
        Task {
            defer { settingsStore.updateSyncProgress(isSyncing: false) }
            do {
                if fullResync {
                    try await settingsSyncRepository.resetLocalSyncCursors()
                }
                let repo = settingsSyncRepository
                let result = try await backgroundTaskRunner.withBackgroundTask(name: "com.notifdex.ios.cloudkit-sync") {
                    let transport = CloudKitSyncTransport()
                    return try await repo.runSync(using: transport)
                }
                let summary = Self.formatSyncSummary(result)
                settingsStore.recordSyncResult(
                    syncedAt: Date(timeIntervalSince1970: result.syncedAt),
                    summary: summary,
                    error: nil
                )
                showToast(summary)
            } catch {
                settingsStore.recordSyncResult(
                    syncedAt: settingsStore.lastSyncedAt,
                    summary: settingsStore.lastSyncSummary,
                    error: error.localizedDescription
                )
            }
        }
        #else
        settingsStore.recordSyncResult(
            syncedAt: settingsStore.lastSyncedAt,
            summary: settingsStore.lastSyncSummary,
            error: "CloudKit is unavailable in this build."
        )
        #endif
    }

    private static func formatSyncSummary(_ result: SyncRunResult) -> String {
        guard result.pushedObservations > 0 || result.pushedHideRules > 0 || result.applied.hasChanges else {
            return "Up to date with iCloud"
        }
        var pulledParts: [String] = []
        if result.applied.insertedObservations > 0 {
            pulledParts.append("\(result.applied.insertedObservations) alerts")
        }
        if result.applied.appliedPeople > 0 {
            pulledParts.append("\(result.applied.appliedPeople) people")
        }
        if result.applied.appliedWorkspaces > 0 {
            pulledParts.append("\(result.applied.appliedWorkspaces) workspaces")
        }
        if result.applied.appliedNotes > 0 {
            pulledParts.append("\(result.applied.appliedNotes) notes")
        }
        if result.applied.appliedHideRules > 0 {
            pulledParts.append("\(result.applied.appliedHideRules) rules")
        }
        let pulledText = pulledParts.isEmpty ? "0 new" : pulledParts.joined(separator: ", ")
        return "Pushed \(result.pushedObservations) alerts · Pulled \(pulledText)"
    }

    private func setupAutoSyncEngine() {
        #if canImport(CloudKit)
        let repo = self.settingsSyncRepository
        let runner = self.backgroundTaskRunner
        autoSyncEngine = AutoSyncEngine(
            debounceSeconds: 2.5,
            baseBackoffSeconds: 15.0,
            maxBackoffSeconds: 300.0,
            maxFailureStreak: 5,
            periodicIntervalSeconds: 45.0,
            syncAction: {
                try await runner.withBackgroundTask(name: "com.notifdex.ios.cloudkit-sync") {
                    let transport = CloudKitSyncTransport()
                    return try await repo.runSync(using: transport)
                }
            },
            onSyncCompleted: { [weak self] result in
                Task { @MainActor in
                    guard let self else { return }
                    let summary = Self.formatSyncSummary(result)
                    self.settingsStore.recordSyncResult(
                        syncedAt: Date(timeIntervalSince1970: result.syncedAt),
                        summary: summary,
                        error: nil
                    )
                }
            },
            onSyncFailed: { [weak self] error in
                Task { @MainActor in
                    self?.settingsStore.recordSyncResult(
                        syncedAt: self?.settingsStore.lastSyncedAt,
                        summary: self?.settingsStore.lastSyncSummary,
                        error: error.localizedDescription
                    )
                }
            },
            onPhaseChanged: { [weak self] phase in
                Task { @MainActor in
                    self?.settingsStore.updateSyncProgress(isSyncing: phase == .running)
                }
            }
        )
        #endif
    }

    private func registerDarwinObserver() {
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            pointer,
            { _, observer, _, _, _ in
                guard let observer else { return }
                let deps = Unmanaged<AppDependencies>.fromOpaque(observer).takeUnretainedValue()
                Task { @MainActor in
                    let isForeground = UIApplication.shared.applicationState == .active
                    deps.handleDarwinChangeNotification(isForeground: isForeground)
                }
            },
            CaptureService.darwinChangeNotificationName as CFString,
            nil,
            .deliverImmediately
        )
        darwinRegistered = true
    }

    func handleDarwinChangeNotification(isForeground: Bool) {
        if isForeground {
            changeBus.publish([.inbox, .people, .settings], broadcastExternally: false)
            triggerAutoSync(.localCapture)
        } else {
            inboxStore.markNeedsReload()
            peopleStore.markNeedsReload()
            settingsStore.markDirty()
        }
    }

    // MARK: - Unified Toast & Undo

    func showToast(_ message: String, undoAction: IOSTriageUndoAction? = nil) {
        toastDismissTask?.cancel()
        withAnimation(.snappy(duration: 0.28)) {
            toastMessage = message
            toastUndoAction = undoAction
        }
        let durationNs: UInt64 = undoAction == nil ? 2_600_000_000 : 4_800_000_000
        toastDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: durationNs)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                if self?.toastMessage == message {
                    self?.toastMessage = nil
                    self?.toastUndoAction = nil
                }
            }
        }
    }

    func dismissToast() {
        toastDismissTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) {
            toastMessage = nil
            toastUndoAction = nil
        }
    }

    func performToastUndo() {
        guard let undo = toastUndoAction else { return }
        toastDismissTask?.cancel()
        toastMessage = nil
        toastUndoAction = nil
        let inboxRepo = self.inboxRepository
        let todayRepo = self.todayCalendarRepository
        Task { @MainActor [weak self] in
            do {
                switch undo {
                case .restoreAlerts(let ids):
                    try await inboxRepo.restoreAlerts(ids)
                case .removeHideRules(let rules):
                    try await inboxRepo.removeHideRules(rules)
                case .setRead(let ids, let read):
                    _ = try await inboxRepo.setRead(ids, read: read)
                case .rescheduleFollowUps(let restorePoints):
                    for point in restorePoints {
                        try await todayRepo.scheduleFollowUp(point.id, dueAt: point.dueAt)
                    }
                }
                self?.showToast("Undone.")
                self?.triggerAutoSync(.localEdit)
            } catch {
                self?.showToast("Could not undo.")
            }
        }
    }

    // MARK: - App Navigation & External Links

    func loadSampleAlerts() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let added = try await self.settingsSyncRepository.seedSampleAlerts()
                if added > 0 {
                    self.showToast("Loaded \(added) sample alerts. Swipe any row to flag, save, or hide.")
                } else {
                    self.showToast("Sample alerts are already in your Inbox.")
                }
            } catch {
                self.showToast("Couldn't load sample alerts.")
            }
        }
    }

    func openShortcutInstallLink(afterSheetDismissal: Bool = false) {
        let url = Self.shortcutInstallURL
        UIApplication.shared.open(url, options: [.universalLinksOnly: true]) { [weak self] opened in
            guard !opened else { return }
            Task { @MainActor in
                if afterSheetDismissal {
                    try? await Task.sleep(nanoseconds: 350_000_000)
                }
                self?.safariSheetItem = SafariSheetURL(url: url)
            }
        }
    }

    func openSetupWalkthrough(afterSheetDismissal: Bool = false) {
        let url = Self.setupWalkthroughURL
        if afterSheetDismissal {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 350_000_000)
                self?.safariSheetItem = SafariSheetURL(url: url)
            }
        } else {
            safariSheetItem = SafariSheetURL(url: url)
        }
    }

    func canOpenAlertApp(_ appLabel: String) -> Bool {
        IOSAppLaunchResolver.canOpen(appLabel: appLabel)
    }

    func openAlertApp(_ appLabel: String, onFailure: ((String) -> Void)? = nil) {
        let displayApp = CaptureNormalizer.normalizeAppLabel(appLabel)
        let labelForMessage = displayApp.isEmpty ? "this app" : displayApp
        IOSAppLaunchResolver.open(
            appLabel: appLabel,
            opener: { url, done in
                UIApplication.shared.open(url, options: [:]) { succeeded in
                    Task { @MainActor in
                        done(succeeded)
                    }
                }
            },
            completion: { [weak self] succeeded in
                guard !succeeded else { return }
                let message = "Couldn't open \(labelForMessage) on this device."
                if let onFailure {
                    onFailure(message)
                } else {
                    self?.showToast(message)
                }
            }
        )
    }

    func openShortcutsAutomations() {
        let candidates = [
            URL(string: "shortcuts://automations"),
            URL(string: "shortcuts://")
        ].compactMap { $0 }

        for url in candidates {
            if UIApplication.shared.canOpenURL(url) {
                UIApplication.shared.open(url)
                return
            }
        }
        showToast("Open Apple Shortcuts and tap Automation.")
    }
}
