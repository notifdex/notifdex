import Foundation
import NotifdexCore
import SwiftUI
import UIKit

enum InboxTabFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case unread = "Unread"
    case flagged = "Flagged"
    case saved = "Saved"
    case hidden = "Hidden"

    var id: String { rawValue }
}

struct FollowUpRestorePoint: Equatable {
    let id: Int64
    let dueAt: Double
}

enum IOSTriageUndoAction: Equatable {
    case restoreAlerts([Int64])
    case removeHideRules([InboxRuleMatch])
    case setRead([Int64], read: Bool)
    case rescheduleFollowUps([FollowUpRestorePoint])
}

struct HybridInboxSection: Identifiable {
    let app: String?
    let items: [HybridInboxItem]
    let expanded: Bool

    var id: String { app ?? "__all__" }
}

struct SafariSheetURL: Identifiable, Equatable {
    let url: URL
    var id: String { url.absoluteString }
}

struct IOSPrivacyChangePlanPresentation: Identifiable, Equatable {
    let id: UUID
    let title: String
    let subtitle: String
    let plan: PrivacyChangePlan

    init(
        id: UUID = UUID(),
        title: String,
        subtitle: String,
        plan: PrivacyChangePlan
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.plan = plan
    }
}

enum IOSPeopleDisplayMode: String, CaseIterable, Identifiable {
    case list = "List"
    case map = "Map"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .list: "list.bullet"
        case .map: "circle.hexagongrid"
        }
    }
}

enum IOSPeopleMapActivityFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case active = "Active"
    case goneQuiet = "Gone quiet"
    case pinned = "Pinned"
    case needsFollowUp = "Follow-ups"

    var id: Self { self }
}

@MainActor
final class AppViewModel: ObservableObject {
    static let shortcutInstallURL = URL(string: "https://www.icloud.com/shortcuts/0ab793f12ebe4879a276d377e8cf3666")!
    static let setupWalkthroughURL = URL(string: "https://notifdex.com/ios-setup")!

    @Published var hybridItems: [HybridInboxItem] = []
    @Published var followUps: [HybridInboxItem] = []
    @Published var allFollowUpsCount: Int = 0
    @Published private(set) var todayFollowUpCountsByWorkspace: [String: Int] = [:]
    @Published var people: [PersonRecord] = []
    @Published var workspaces: [WorkspaceRecord] = []
    @Published var workspaceIDsByPerson: [String: Set<String>] = [:]
    @Published var identitiesByPerson: [String: [PersonIdentity]] = [:]
    @Published var relationshipSnapshot: RelationshipNetworkSnapshot? = nil
    @Published var frequentUnlinkedSenders: [FrequentUnlinkedSender] = []
    @Published var peopleDirectoryFilter: PeopleDirectoryFilter = .all
    @Published var appleContactsSyncStatus: AppleContactsSyncStatus = AppleContactsSyncStatus()
    @Published private(set) var avatarCacheRevision: Int = 0
    @Published var personalNotes: [PersonalNote] = []
    @Published var noteFolders: [NoteFolder] = []
    @Published var coreAppCounts: [String: Int] = [:]
    @Published var scopedAppCounts: [String: Int] = [:]
    @Published var hideRules: [InboxFilter] = []
    @Published var customHideRules: [CustomHideRule] = []
    @Published var scopedUnreadCount: Int = 0
    @Published private(set) var inboxLimit: Int = CaptureService.defaultInboxPageSize
    @Published private(set) var hasMoreInboxItems: Bool = false
    @Published private(set) var isLoadingMoreInboxItems: Bool = false
    @Published var inboxCaptureOrder: InboxQuery.Order = .newestFirst {
        didSet {
            if inboxCaptureOrder != oldValue {
                inboxLimit = CaptureService.defaultInboxPageSize
                persistInboxSortPreferences()
                reloadInboxOnly()
            }
        }
    }
    @Published var inboxPresentation: InboxPresentation = InboxPresentation(order: .recent) {
        didSet {
            if inboxPresentation.order != oldValue.order {
                persistInboxSortPreferences()
            }
        }
    }
    @Published var todaySortOrder: InboxQuery.Order = .oldestFirst {
        didSet {
            if todaySortOrder != oldValue {
                persistTodaySortPreferences()
                reloadTodayOnly()
            }
        }
    }
    @Published var todayPresentation: InboxPresentation = InboxPresentation(order: .recent) {
        didSet {
            if todayPresentation.order != oldValue.order {
                persistTodaySortPreferences()
            }
        }
    }

    @Published var settings: CaptureSettingsState = CaptureSettingsState(deviceID: "initializing")
    @Published var stats: CaptureStats = CaptureStats()
    @Published var executionLogs: [IntentExecutionLogEntry] = []

    @Published var inboxFilter: InboxTabFilter = .all {
        didSet {
            if inboxFilter != oldValue {
                inboxLimit = CaptureService.defaultInboxPageSize
                reloadInboxOnly()
            }
        }
    }
    @Published var selectedAppFilter: String? = nil {
        didSet {
            if selectedAppFilter != oldValue {
                inboxLimit = CaptureService.defaultInboxPageSize
                reloadInboxOnly()
            }
        }
    }
    @Published var searchText: String = "" {
        didSet {
            if searchText != oldValue {
                inboxLimit = CaptureService.defaultInboxPageSize
                reloadInboxOnly(debounced: !searchText.isEmpty)
            }
        }
    }
    @Published var selectedWorkspaceID: String? = nil
    @Published var selectedTodayWorkspaceID: String? = nil {
        didSet {
            if selectedTodayWorkspaceID != oldValue {
                reloadTodayOnly()
            }
        }
    }
    @Published var peopleDisplayMode: IOSPeopleDisplayMode = .list
    @Published var peopleDirectoryOrder: PeopleDirectoryOrder = .alphabetical {
        didSet {
            if peopleDirectoryOrder != oldValue, let defaults {
                peopleDirectoryOrder.save(to: defaults)
            }
        }
    }
    @Published var mapActivityWindow: RelationshipActivityWindow = .thirtyDays {
        didSet {
            if mapActivityWindow != oldValue {
                reloadRelationshipSnapshot()
            }
        }
    }
    @Published var mapActivityFilter: IOSPeopleMapActivityFilter = .all
    @Published var mapCategoryFilter: String? = nil
    @Published var peopleSearchText: String = ""
    @Published var notesSearchText: String = ""

    @Published var isSyncPaired: Bool = false
    @Published var autoSyncEnabled: Bool = true
    @Published var syncDevices: [SyncDeviceRecord] = []
    @Published var isSyncing: Bool = false
    @Published var lastSyncSummary: String? = nil
    @Published var lastSyncedAt: Date? = nil
    @Published var lastSyncError: String? = nil
    @Published var localPrunedBefore: Double? = nil

    @Published var cloudKitEntitled: Bool = false
    @Published var cloudKitAccountStatus: PrivacyCloudKitAccountStatus = .notProbed
    @Published var privacyProbedAt: Date? = nil
    @Published var isProbingPrivacyStatus: Bool = false
    @Published var pendingPrivacyPlan: IOSPrivacyChangePlanPresentation? = nil

    @Published var errorMessage: String? = nil
    @Published var toastMessage: String? = nil
    @Published var toastUndoAction: IOSTriageUndoAction? = nil
    @Published var safariSheetItem: SafariSheetURL? = nil
    @Published var dataRevision: Int = 0

    @Published var storageReport: StorageUsageReport? = nil
    @Published var storagePreview: StorageCleanupPreview? = nil
    @Published var selectiveCounts: SelectiveCleanupCounts? = nil
    @Published var selectedCleanupPeriod: StorageCleanupPeriod = .olderThan90Days
    @Published var cleanupProtectionOptions: StorageProtectionOptions = .all
    @Published var storageBusy: Bool = false
    @Published var storageResultMessage: String? = nil

    let service: CaptureService
    let contactAvatarCache: ContactAvatarCache
    let isScreenshotDemo: Bool
    private let synchronousReloads: Bool
    private var observer: NSObjectProtocol?
    private var reloadTask: Task<Void, Never>?
    private var fullReloadTask: Task<Void, Never>?
    private var fullReloadGeneration: UInt64 = 0
    private var inboxReloadTask: Task<Void, Never>?
    private var inboxQueryGeneration: UInt64 = 0
    private var todayReloadTask: Task<Void, Never>?
    private var todayReloadGeneration: UInt64 = 0
    private var relationshipReloadTask: Task<Void, Never>?
    private var relationshipReloadGeneration: UInt64 = 0
    private var toastDismissTask: Task<Void, Never>?
    private var privacyProbeTask: Task<Void, Never>?
    private var autoSyncEngine: AutoSyncEngine?
    private var isSceneActive: Bool = false
    private let defaults: UserDefaults?

    init(
        service: CaptureService = .shared,
        isScreenshotDemo: Bool = false,
        synchronousReloads: Bool? = nil,
        defaults: UserDefaults? = nil
    ) {
        self.service = service
        self.contactAvatarCache = ContactAvatarCache(service: service)
        self.isScreenshotDemo = isScreenshotDemo
        self.synchronousReloads = synchronousReloads ?? isScreenshotDemo
        let resolvedDefaults = defaults ?? (isScreenshotDemo ? nil : .standard)
        self.defaults = resolvedDefaults
        if let resolvedDefaults {
            let inboxPrefs = AlertListSortPreferences.loadInbox(from: resolvedDefaults)
            self._inboxPresentation = Published(initialValue: InboxPresentation(order: inboxPrefs.groupOrder))
            self._inboxCaptureOrder = Published(initialValue: inboxPrefs.sortOrder)
            let todayPrefs = AlertListSortPreferences.loadToday(from: resolvedDefaults)
            self._todayPresentation = Published(initialValue: InboxPresentation(order: todayPrefs.groupOrder))
            self._todaySortOrder = Published(initialValue: todayPrefs.sortOrder)
            self._peopleDirectoryOrder = Published(initialValue: PeopleDirectoryOrder.load(from: resolvedDefaults))
        }
        if !isScreenshotDemo {
            setupAutoSyncEngine()
        }
        if isScreenshotDemo || UIApplication.shared.applicationState == .active {
            isSceneActive = true
            reload()
            if isScreenshotDemo {
                lastSyncSummary = "Up to date with iCloud"
                lastSyncedAt = Date().addingTimeInterval(-120)
                cloudKitEntitled = true
                cloudKitAccountStatus = .available
                privacyProbedAt = Date()
            } else {
                reconfigureAutoSync()
                refreshPrivacyRuntimeStatus()
            }
        }
        observer = NotificationCenter.default.addObserver(
            forName: .notifdexCaptureStoreDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.scheduleForegroundReload(triggerAutoSync: false)
            }
        }
        registerDarwinObserver()
    }

    deinit {
        reloadTask?.cancel()
        fullReloadTask?.cancel()
        inboxReloadTask?.cancel()
        todayReloadTask?.cancel()
        relationshipReloadTask?.cancel()
        toastDismissTask?.cancel()
        privacyProbeTask?.cancel()
        if let engine = autoSyncEngine {
            Task { await engine.stop() }
        }
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        CFNotificationCenterRemoveObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            CFNotificationName(CaptureService.darwinChangeNotificationName as CFString),
            nil
        )
    }

    private func setupAutoSyncEngine() {
        #if canImport(CloudKit)
        let service = self.service
        autoSyncEngine = AutoSyncEngine(
            debounceSeconds: 2.5,
            baseBackoffSeconds: 15.0,
            maxBackoffSeconds: 300.0,
            maxFailureStreak: 5,
            periodicIntervalSeconds: 45.0,
            syncAction: {
                let transport = CloudKitSyncTransport()
                return try await service.runSync(using: transport)
            },
            onSyncCompleted: { [weak self] result in
                Task { @MainActor in
                    guard let self else { return }
                    self.lastSyncedAt = Date(timeIntervalSince1970: result.syncedAt)
                    self.errorMessage = nil
                    self.lastSyncError = nil
                    if result.pushedObservations > 0 || result.pushedHideRules > 0 || result.applied.hasChanges {
                        self.lastSyncSummary = "Pushed \(result.pushedObservations) alerts (\(result.pushedHideRules) rules) · Pulled \(result.applied.insertedObservations) new & \(result.applied.appliedHideRules) rules"
                    } else {
                        self.lastSyncSummary = "Up to date with iCloud"
                    }
                    if self.isSceneActive {
                        self.reload()
                    }
                }
            },
            onSyncFailed: { [weak self] error in
                Task { @MainActor in
                    self?.errorMessage = "CloudKit sync: \(error.localizedDescription)"
                    self?.lastSyncError = error.localizedDescription
                }
            },
            onPhaseChanged: { [weak self] phase in
                Task { @MainActor in
                    self?.isSyncing = (phase == .running)
                }
            }
        )
        #endif
    }

    func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .active:
            isSceneActive = true
            reload()
            reconfigureAutoSync()
            triggerAutoSync(.foreground)
            refreshPrivacyRuntimeStatus()
        case .inactive, .background:
            isSceneActive = false
            if let engine = autoSyncEngine {
                Task {
                    await engine.configure(paired: isSyncPaired, autoEnabled: false)
                }
            }
        @unknown default:
            break
        }
    }

    private func reconfigureAutoSync() {
        #if canImport(CloudKit)
        let entitled = CloudKitSyncTransport().hasCloudKitEntitlement()
        let effectiveAuto = isSceneActive && isSyncPaired && autoSyncEnabled && entitled
        if let engine = autoSyncEngine {
            Task {
                await engine.configure(paired: isSyncPaired, autoEnabled: effectiveAuto)
            }
        }
        if effectiveAuto {
            Task {
                try? await CloudKitSyncTransport().ensureDatabaseSubscription()
            }
        }
        #endif
    }

    private func triggerAutoSync(_ reason: AutoSyncTrigger) {
        guard let engine = autoSyncEngine else { return }
        Task {
            await engine.trigger(reason)
        }
    }

    private func scheduleForegroundReload(triggerAutoSync shouldSync: Bool) {
        // Never run UI SQLite queries or CloudKit sync while backgrounded during Shortcuts execution.
        guard UIApplication.shared.applicationState == .active else { return }
        reloadTask?.cancel()
        reloadTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled, UIApplication.shared.applicationState == .active else { return }
            self?.reload()
            if shouldSync {
                self?.triggerAutoSync(.localCapture)
            }
        }
    }

    private func registerDarwinObserver() {
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            pointer,
            { _, observer, _, _, _ in
                guard let observer else { return }
                let model = Unmanaged<AppViewModel>.fromOpaque(observer).takeUnretainedValue()
                Task { @MainActor in
                    model.scheduleForegroundReload(triggerAutoSync: true)
                }
            },
            CaptureService.darwinChangeNotificationName as CFString,
            nil,
            .deliverImmediately
        )
    }

    var availableAppsInInbox: [String] {
        var apps = scopedAppCounts.keys.sorted { lhs, rhs in
            let lCount = scopedAppCounts[lhs] ?? 0
            let rCount = scopedAppCounts[rhs] ?? 0
            if lCount != rCount { return lCount > rCount }
            return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
        }
        if let selected = selectedAppFilter,
           !apps.contains(where: { $0.caseInsensitiveCompare(selected) == .orderedSame }) {
            apps.append(selected)
        }
        return apps
    }

    var scopedAllAppsCount: Int {
        scopedAppCounts.values.reduce(0, +)
    }

    var scopedMatchingCount: Int {
        if let selected = selectedAppFilter {
            if let exact = scopedAppCounts[selected] {
                return exact
            }
            return scopedAppCounts.first(where: { $0.key.caseInsensitiveCompare(selected) == .orderedSame })?.value ?? 0
        }
        return scopedAllAppsCount
    }

    func loadMoreInboxItems() {
        guard hasMoreInboxItems, !isLoadingMoreInboxItems else { return }
        inboxLimit += CaptureService.defaultInboxPageSize
        if !synchronousReloads {
            isLoadingMoreInboxItems = true
        }
        reloadInboxOnly()
    }

    static func filterPeople(_ people: [PersonRecord], query: String) -> [PersonRecord] {
        filterPeople(people, workspaceID: nil, workspaceIDsByPerson: [:], query: query)
    }

    static func filterPeople(
        _ people: [PersonRecord],
        workspaceID: String?,
        workspaceIDsByPerson: [String: Set<String>],
        query: String
    ) -> [PersonRecord] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return people.filter { person in
            if let workspaceID, !(workspaceIDsByPerson[person.id]?.contains(workspaceID) ?? false) {
                return false
            }
            if !trimmed.isEmpty && !person.name.localizedCaseInsensitiveContains(trimmed) {
                return false
            }
            return true
        }
    }

    var filteredPeople: [PersonRecord] {
        Self.filterPeople(
            people,
            workspaceID: selectedWorkspaceID,
            workspaceIDsByPerson: workspaceIDsByPerson,
            query: peopleSearchText
        )
    }

    var peopleDirectorySections: [PeopleDirectorySection] {
        let workspaceScoped: [PersonRecord]
        if let selectedWorkspaceID {
            workspaceScoped = people.filter { workspaceIDsByPerson[$0.id]?.contains(selectedWorkspaceID) == true }
        } else {
            workspaceScoped = people
        }
        let nodesByID = Dictionary(
            uniqueKeysWithValues: (relationshipSnapshot?.nodes ?? []).map { ($0.personID, $0) }
        )
        let workspacesByID = Dictionary(
            uniqueKeysWithValues: workspaces.map { ($0.id, $0) }
        )
        return PeopleDirectory.sections(
            people: workspaceScoped,
            nodesByPersonID: nodesByID,
            identitiesByPersonID: identitiesByPerson,
            workspacesByID: workspacesByID,
            query: peopleSearchText,
            order: peopleDirectoryOrder,
            filter: peopleDirectoryFilter
        )
    }

    func appleContactLinks() async -> [String: AppleContactLinkRecord] {
        (try? await service.fetchAppleContactLinks()) ?? [:]
    }

    func applyAppleContactsSync(
        plan: AppleContactsSyncPlan,
        includedAutoLinkIDs: Set<String>,
        nameMatchDecisions: [String: AppleContactMergeDecision],
        includedNewContactIDs: Set<String>
    ) async {
        do {
            let result = try await service.applyAppleContactsSyncAsync(
                plan: plan,
                includedAutoLinkIDs: includedAutoLinkIDs,
                nameMatchDecisions: nameMatchDecisions,
                includedNewContactIDs: includedNewContactIDs,
                originLabel: "iPhone"
            )
            contactAvatarCache.invalidateAll()
            avatarCacheRevision &+= 1
            let total = result.createdCount + result.updatedCount + result.mergedCount
            showToast(total == 1 ? "Synced 1 contact" : "Synced \(total) contacts")
            reload()
            triggerAutoSync(.localEdit)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func unlinkAppleContact(for personID: String) async {
        do {
            try await service.unlinkAppleContactAsync(for: personID)
            contactAvatarCache.invalidate(personID: personID)
            avatarCacheRevision &+= 1
            showToast("Unlinked from Apple Contacts")
            reload()
            triggerAutoSync(.localEdit)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func disconnectAppleContacts(removeUntouched: Bool) async {
        do {
            let result = try await service.disconnectAppleContactsAsync(removeUntouched: removeUntouched)
            contactAvatarCache.invalidateAll()
            avatarCacheRevision &+= 1
            if removeUntouched && result.removedUntouchedCount > 0 {
                showToast("Disconnected · Removed \(result.removedUntouchedCount) untouched")
            } else {
                showToast("Disconnected Apple Contacts")
            }
            reload()
            triggerAutoSync(.localEdit)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func mergePerson(sourceID: String, intoTargetID targetID: String) async {
        do {
            try await service.mergePersonAsync(sourceID: sourceID, intoTargetID: targetID)
            contactAvatarCache.invalidate(personID: sourceID)
            contactAvatarCache.invalidate(personID: targetID)
            avatarCacheRevision &+= 1
            showToast("Merged contacts")
            reload()
            triggerAutoSync(.localEdit)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func togglePinPerson(_ personID: String) {
        let existing = relationshipNode(for: personID)
        let nextPinned = !(existing?.pinned ?? false)
        let manualRing = existing?.manualRing
        let category = existing?.category ?? ""
        let excluded = existing?.excludedFromNetwork ?? false
        performAction(triggersSync: false) { service in
            try service.setRelationshipProfile(
                for: personID,
                pinned: nextPinned,
                manualRing: manualRing,
                category: category,
                excludedFromNetwork: excluded
            )
        }
    }

    @discardableResult
    func quickAddFrequentSender(_ sender: FrequentUnlinkedSender) -> String? {
        let trimmedTitle = sender.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return nil }
        let platform = ContactSuggestions.defaultPlatform(for: sender.app)
        let identity: (platform: String, identifier: String)? =
            ContactSuggestions.looksLikeIdentifier(trimmedTitle) ? (platform, trimmedTitle) : nil
        do {
            let id = try service.createPerson(
                name: trimmedTitle,
                linking: sender.sampleObservationID,
                workspace: selectedWorkspaceID,
                identity: identity,
                rememberMatch: true,
                matchRule: (app: platform, title: trimmedTitle, matchMode: .exact)
            )
            showToast("Added \(trimmedTitle)")
            reload()
            return id
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    func quickAddFrequentSender(_ sender: FrequentUnlinkedSender) async -> String? {
        let trimmedTitle = sender.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return nil }
        let platform = ContactSuggestions.defaultPlatform(for: sender.app)
        let identity: (platform: String, identifier: String)? =
            ContactSuggestions.looksLikeIdentifier(trimmedTitle) ? (platform, trimmedTitle) : nil
        let workspaceID = selectedWorkspaceID
        let service = self.service
        do {
            let id = try await Task.detached(priority: .userInitiated) {
                try service.createPerson(
                    name: trimmedTitle,
                    linking: sender.sampleObservationID,
                    workspace: workspaceID,
                    identity: identity,
                    rememberMatch: true,
                    matchRule: (app: platform, title: trimmedTitle, matchMode: .exact)
                )
            }.value
            showToast("Added \(trimmedTitle)")
            reload()
            return id
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    var activeWorkspace: WorkspaceRecord? {
        guard let selectedWorkspaceID else { return nil }
        return workspaces.first(where: { $0.id == selectedWorkspaceID })
    }

    var selectedTodayWorkspace: WorkspaceRecord? {
        guard let selectedTodayWorkspaceID else { return nil }
        return workspaces.first(where: { $0.id == selectedTodayWorkspaceID })
    }

    func todayFollowUpCount(for workspaceID: String) -> Int {
        todayFollowUpCountsByWorkspace[workspaceID] ?? 0
    }

    func workspaceMemberCount(_ workspaceID: String) -> Int {
        people.reduce(into: 0) { count, person in
            if workspaceIDsByPerson[person.id]?.contains(workspaceID) == true {
                count += 1
            }
        }
    }

    var availableChannelPlatforms: [String] {
        ContactSuggestions.availablePlatforms(
            configuredApps: [],
            observedApps: Array(coreAppCounts.keys)
        )
    }

    static func filterMapNodes(
        _ nodes: [RelationshipNode],
        workspaceID: String?,
        activityFilter: IOSPeopleMapActivityFilter,
        categoryFilter: String?,
        query: String
    ) -> [RelationshipNode] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return nodes.filter { node in
            if node.excludedFromNetwork { return false }
            if let workspaceID, !node.workspaceIDs.contains(workspaceID) { return false }
            if let categoryFilter, node.category.caseInsensitiveCompare(categoryFilter) != .orderedSame {
                return false
            }
            switch activityFilter {
            case .all:
                break
            case .active:
                if node.interactionCount == 0 && !node.isManualPlacement { return false }
            case .goneQuiet:
                if !node.isGoneQuiet { return false }
            case .pinned:
                if !node.pinned { return false }
            case .needsFollowUp:
                if node.openFollowUpCount == 0 { return false }
            }
            if !search.isEmpty {
                let matchesName = node.displayName.lowercased().contains(search)
                let matchesCategory = node.category.lowercased().contains(search)
                let matchesApp = node.appCounts.keys.contains { $0.lowercased().contains(search) }
                if !matchesName && !matchesCategory && !matchesApp { return false }
            }
            return true
        }
    }

    var filteredMapNodes: [RelationshipNode] {
        guard let snapshot = relationshipSnapshot else { return [] }
        return Self.filterMapNodes(
            snapshot.nodes,
            workspaceID: selectedWorkspaceID,
            activityFilter: mapActivityFilter,
            categoryFilter: mapCategoryFilter,
            query: peopleSearchText
        )
    }

    func relationshipNode(for personID: String) -> RelationshipNode? {
        relationshipSnapshot?.nodes.first(where: { $0.personID == personID })
    }

    func contactSuggestion(for entry: InboxEntry) -> ContactSuggestionMatch? {
        ContactSuggestions.suggest(
            for: entry,
            people: people,
            identitiesByPerson: identitiesByPerson
        )
    }

    static func filterNotes(_ notes: [PersonalNote], query: String) -> [PersonalNote] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return notes }
        return notes.filter {
            $0.title.localizedCaseInsensitiveContains(trimmed)
                || $0.body.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var filteredNotes: [PersonalNote] {
        Self.filterNotes(personalNotes, query: notesSearchText)
    }

    func folderName(for folderID: String?) -> String? {
        guard let folderID else { return nil }
        return noteFolders.first(where: { $0.id == folderID })?.name
    }

    var inboxSections: [HybridInboxSection] {
        guard !hybridItems.isEmpty else { return [] }
        if inboxPresentation.order == .recent {
            return [HybridInboxSection(app: nil, items: hybridItems, expanded: true)]
        }
        let grouped = Dictionary(grouping: hybridItems, by: { $0.primary.app })
        return grouped.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }.compactMap { app in
            grouped[app].map { HybridInboxSection(app: app, items: $0, expanded: inboxPresentation.isExpanded(app)) }
        }
    }

    var supportsScopedMarkAllRead: Bool {
        inboxFilter != .hidden
    }

    var scopedMarkAllReadTitle: String {
        InboxSelectionState.markAllReadButtonTitle(
            unreadCount: scopedUnreadCount,
            app: selectedAppFilter,
            search: searchText
        )
    }

    private func persistInboxSortPreferences() {
        guard let defaults else { return }
        AlertListSortPreferences(groupOrder: inboxPresentation.order, sortOrder: inboxCaptureOrder)
            .saveInbox(to: defaults)
    }

    private func persistTodaySortPreferences() {
        guard let defaults else { return }
        AlertListSortPreferences(groupOrder: todayPresentation.order, sortOrder: todaySortOrder)
            .saveToday(to: defaults)
    }

    var todaySections: [HybridInboxSection] {
        guard !followUps.isEmpty else { return [] }
        if todayPresentation.order == .recent {
            return [HybridInboxSection(app: nil, items: followUps, expanded: true)]
        }
        let grouped = Dictionary(grouping: followUps, by: { $0.primary.app })
        return grouped.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }.compactMap { app in
            grouped[app].map { HybridInboxSection(app: app, items: $0, expanded: todayPresentation.isExpanded(app)) }
        }
    }

    func toggleTodayAppSection(_ app: String) {
        todayPresentation.toggle(app)
    }

    func expandAllTodayAppSections() {
        todayPresentation.expandAll()
    }

    func collapseAllTodayAppSections() {
        let apps = Array(Set(followUps.map { $0.primary.app }))
        todayPresentation.collapseAll(apps: apps)
    }

    func toggleAppSection(_ app: String) {
        inboxPresentation.toggle(app)
    }

    func expandAllAppSections() {
        inboxPresentation.expandAll()
    }

    func collapseAllAppSections() {
        let apps = Array(Set(hybridItems.map { $0.primary.app }))
        inboxPresentation.collapseAll(apps: apps)
    }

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
        performAction(toast: "Undone.") { service in
            switch undo {
            case .restoreAlerts(let ids):
                try service.restoreAlerts(ids)
            case .removeHideRules(let rules):
                try service.removeHideRules(rules)
            case .setRead(let ids, let read):
                _ = try service.setRead(ids, read: read)
            case .rescheduleFollowUps(let restorePoints):
                for point in restorePoints {
                    try service.scheduleFollowUp(point.id, dueAt: point.dueAt)
                }
            }
        }
    }

    var databaseFileSizeDescription: String {
        if let report = storageReport {
            return report.formattedTotalSize
        }
        let path = service.coreDatabaseURL.path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attrs[.size] as? Int64 else {
            return "Not created yet"
        }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    // MARK: - Storage Usage & Cleanup (Issue #110)

    func refreshStorageUsage() {
        guard !storageBusy else { return }
        storageBusy = true
        let service = self.service
        let period = self.selectedCleanupPeriod
        let protection = self.cleanupProtectionOptions
        Task.detached(priority: .utility) {
            do {
                let report = try service.storageUsageReport()
                let preview = try service.previewStorageCleanup(period: period, protection: protection)
                let counts = try service.selectiveCleanupCounts()
                await MainActor.run { [weak self] in
                    self?.storageReport = report
                    self?.storagePreview = preview
                    self?.selectiveCounts = counts
                    self?.storageBusy = false
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.errorMessage = error.localizedDescription
                    self?.storageBusy = false
                }
            }
        }
    }

    func refreshStoragePreview(
        for period: StorageCleanupPeriod,
        protection: StorageProtectionOptions? = nil
    ) {
        let service = self.service
        let activeProtection = protection ?? self.cleanupProtectionOptions
        Task.detached(priority: .utility) {
            do {
                let preview = try service.previewStorageCleanup(period: period, protection: activeProtection)
                await MainActor.run { [weak self] in
                    guard let self,
                          self.selectedCleanupPeriod == period,
                          self.cleanupProtectionOptions == activeProtection else { return }
                    self.storagePreview = preview
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func prepareClearAllPreview(onReady: @escaping @MainActor (StorageCleanupPreview) -> Void) {
        guard !storageBusy else { return }
        storageBusy = true
        let service = self.service
        Task.detached(priority: .utility) {
            do {
                let preview = try service.previewStorageCleanup(period: .allHistory)
                await MainActor.run { [weak self] in
                    self?.storageBusy = false
                    onReady(preview)
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.errorMessage = error.localizedDescription
                    self?.storageBusy = false
                }
            }
        }
    }

    func executeStorageCleanup(_ period: StorageCleanupPeriod, protection: StorageProtectionOptions? = nil) {
        guard !storageBusy else { return }
        storageBusy = true
        storageResultMessage = nil
        let service = self.service
        let activePeriod = self.selectedCleanupPeriod
        let effectiveProtection = period.isClearAll ? .none : (protection ?? self.cleanupProtectionOptions)
        let activeProtection = self.cleanupProtectionOptions
        Task.detached(priority: .utility) {
            do {
                let outcome = try service.performStorageCleanup(period: period, protection: effectiveProtection)
                let report = try service.storageUsageReport()
                let preview = try service.previewStorageCleanup(period: activePeriod, protection: activeProtection)
                let counts = try service.selectiveCleanupCounts()
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.storageReport = report
                    self.storagePreview = preview
                    self.selectiveCounts = counts
                    self.storageBusy = false
                    let integrityNote = outcome.integrityOK ? "Integrity verified." : "Integrity warning."
                    let msg = "Removed \(outcome.removedObservations) alert(s), reclaimed \(outcome.formattedReclaimedBytes). \(integrityNote)"
                    self.storageResultMessage = msg
                    self.showToast(msg)
                    if period.isClearAll {
                        self.selectedAppFilter = nil
                    }
                    self.reload()
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.errorMessage = error.localizedDescription
                    self?.storageBusy = false
                }
            }
        }
    }

    func prepareAppCleanupPreview(
        appLabel: String,
        appLabels: [String],
        onReady: @escaping @MainActor (AppStorageCleanupPreview) -> Void
    ) {
        guard !storageBusy else { return }
        storageBusy = true
        let service = self.service
        let labels = appLabels.isEmpty ? [appLabel] : appLabels
        Task.detached(priority: .utility) {
            do {
                let raw = try service.previewAppStorageCleanup(appLabels: labels, includeProtected: false)
                let preview = AppStorageCleanupPreview(
                    appLabel: appLabel,
                    matchingLabels: raw.matchingLabels,
                    removableObservationCount: raw.removableObservationCount,
                    protectedObservationCount: raw.protectedObservationCount,
                    totalObservationCount: raw.totalObservationCount,
                    includeProtected: false
                )
                await MainActor.run { [weak self] in
                    self?.storageBusy = false
                    onReady(preview)
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.errorMessage = error.localizedDescription
                    self?.storageBusy = false
                }
            }
        }
    }

    func executeAppHistoryCleanup(appLabel: String, appLabels: [String], includeProtected: Bool) {
        guard !storageBusy else { return }
        storageBusy = true
        storageResultMessage = nil
        let service = self.service
        let activePeriod = self.selectedCleanupPeriod
        let activeProtection = self.cleanupProtectionOptions
        let labels = appLabels.isEmpty ? [appLabel] : appLabels
        Task.detached(priority: .utility) {
            do {
                let outcome = try service.clearAppHistory(appLabels: labels, includeProtected: includeProtected)
                let report = try service.storageUsageReport()
                let preview = try service.previewStorageCleanup(period: activePeriod, protection: activeProtection)
                let counts = try service.selectiveCleanupCounts()
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.storageReport = report
                    self.storagePreview = preview
                    self.selectiveCounts = counts
                    self.storageBusy = false
                    var msg = "Cleared \(outcome.removedObservations) \(appLabel) alert(s)"
                    if outcome.preservedObservations > 0 {
                        msg += " (\(outcome.preservedObservations) protected kept)"
                    }
                    msg += ", reclaimed \(outcome.formattedReclaimedBytes)."
                    self.storageResultMessage = msg
                    self.showToast(msg)
                    if let selected = self.selectedAppFilter,
                       labels.contains(where: { $0.caseInsensitiveCompare(selected) == .orderedSame }) {
                        self.selectedAppFilter = nil
                    }
                    self.reload()
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.errorMessage = error.localizedDescription
                    self?.storageBusy = false
                }
            }
        }
    }

    func executeSampleAlertsCleanup() {
        guard !storageBusy else { return }
        storageBusy = true
        storageResultMessage = nil
        let service = self.service
        let activePeriod = self.selectedCleanupPeriod
        let activeProtection = self.cleanupProtectionOptions
        Task.detached(priority: .utility) {
            do {
                let outcome = try service.clearSampleNotifications()
                let report = try service.storageUsageReport()
                let preview = try service.previewStorageCleanup(period: activePeriod, protection: activeProtection)
                let counts = try service.selectiveCleanupCounts()
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.storageReport = report
                    self.storagePreview = preview
                    self.selectiveCounts = counts
                    self.storageBusy = false
                    let msg = "Removed \(outcome.removedObservations) sample/test alert(s)."
                    self.storageResultMessage = msg
                    self.showToast(msg)
                    self.reload()
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.errorMessage = error.localizedDescription
                    self?.storageBusy = false
                }
            }
        }
    }

    func executeSelectiveUserDataCleanup(_ category: UserDataCleanupCategory) {
        guard !storageBusy else { return }
        storageBusy = true
        storageResultMessage = nil
        let service = self.service
        let activePeriod = self.selectedCleanupPeriod
        let activeProtection = self.cleanupProtectionOptions
        Task.detached(priority: .utility) {
            do {
                let outcome = try service.clearUserData(category: category)
                let report = try service.storageUsageReport()
                let preview = try service.previewStorageCleanup(period: activePeriod, protection: activeProtection)
                let counts = try service.selectiveCleanupCounts()
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.storageReport = report
                    self.storagePreview = preview
                    self.selectiveCounts = counts
                    self.storageBusy = false
                    let msg = "Cleared \(outcome.removedCount) \(category.title.lowercased())."
                    self.storageResultMessage = msg
                    self.showToast(msg)
                    self.reload()
                    self.triggerAutoSync(.localCapture)
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.errorMessage = error.localizedDescription
                    self?.storageBusy = false
                }
            }
        }
    }

    func compactStorageDatabase() {
        guard !storageBusy else { return }
        storageBusy = true
        let service = self.service
        let activePeriod = self.selectedCleanupPeriod
        let activeProtection = self.cleanupProtectionOptions
        Task.detached(priority: .utility) {
            do {
                let outcome = try service.compactDatabase()
                let report = try service.storageUsageReport()
                let preview = try service.previewStorageCleanup(period: activePeriod, protection: activeProtection)
                let counts = try service.selectiveCleanupCounts()
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.storageReport = report
                    self.storagePreview = preview
                    self.selectiveCounts = counts
                    self.storageBusy = false
                    let msg = outcome.vacuumPerformed
                        ? "Compacted database and reclaimed \(outcome.formattedReclaimedBytes)."
                        : "Database was busy during compaction; no data was lost."
                    self.storageResultMessage = msg
                    self.showToast(msg)
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.errorMessage = error.localizedDescription
                    self?.storageBusy = false
                }
            }
        }
    }

    func reload() {
        let (scope, readFilter) = currentInboxScopeAndReadFilter
        let search = searchText
        let order = inboxCaptureOrder
        let limit = inboxLimit
        let includeUnreadCount = supportsScopedMarkAllRead
        let window = mapActivityWindow
        let todayWorkspaceID = selectedTodayWorkspaceID
        let todayOrder = todaySortOrder

        fullReloadGeneration &+= 1
        let fullGen = fullReloadGeneration
        let capturedInboxGen = inboxQueryGeneration
        let capturedTodayGen = todayReloadGeneration
        let capturedMapGen = relationshipReloadGeneration
        fullReloadTask?.cancel()

        if synchronousReloads {
            do {
                let snapshot = try service.loadFullSnapshot(
                    mapActivityWindow: window,
                    selectedTodayWorkspaceID: todayWorkspaceID,
                    todayOrder: todayOrder,
                    inboxScope: scope,
                    inboxReadFilter: readFilter,
                    inboxSearch: search,
                    inboxOrder: order,
                    inboxLimit: limit,
                    includeUnreadCount: includeUnreadCount
                )
                applyFullSnapshot(
                    snapshot,
                    applyInbox: true,
                    applyToday: true,
                    applyRelationship: true
                )
            } catch {
                errorMessage = error.localizedDescription
            }
            return
        }

        let service = self.service
        fullReloadTask = Task { @MainActor [weak self] in
            do {
                let snapshot = try await service.fetchFullSnapshot(
                    mapActivityWindow: window,
                    selectedTodayWorkspaceID: todayWorkspaceID,
                    todayOrder: todayOrder,
                    inboxScope: scope,
                    inboxReadFilter: readFilter,
                    inboxSearch: search,
                    inboxOrder: order,
                    inboxLimit: limit,
                    includeUnreadCount: includeUnreadCount
                )
                guard let self, !Task.isCancelled, self.fullReloadGeneration == fullGen else { return }
                self.applyFullSnapshot(
                    snapshot,
                    applyInbox: self.inboxQueryGeneration == capturedInboxGen,
                    applyToday: self.todayReloadGeneration == capturedTodayGen,
                    applyRelationship: self.relationshipReloadGeneration == capturedMapGen
                )
            } catch {
                guard let self, !Task.isCancelled, self.fullReloadGeneration == fullGen else { return }
                self.errorMessage = error.localizedDescription
            }
        }
    }

    private func applyFullSnapshot(
        _ snapshot: AppReloadSnapshot,
        applyInbox: Bool,
        applyToday: Bool,
        applyRelationship: Bool
    ) {
        settings = snapshot.settings
        stats = snapshot.stats
        coreAppCounts = snapshot.coreAppCounts
        people = snapshot.people
        workspaces = snapshot.workspaces
        identitiesByPerson = snapshot.identitiesByPerson
        workspaceIDsByPerson = snapshot.workspaceIDsByPerson
        frequentUnlinkedSenders = snapshot.frequentUnlinkedSenders
        appleContactsSyncStatus = snapshot.appleContactsSyncStatus

        if let selectedWS = selectedWorkspaceID, !workspaces.contains(where: { $0.id == selectedWS }) {
            selectedWorkspaceID = nil
        }
        if selectedTodayWorkspaceID != snapshot.resolvedTodayWorkspaceID {
            selectedTodayWorkspaceID = snapshot.resolvedTodayWorkspaceID
        }

        allFollowUpsCount = snapshot.allFollowUpsCount
        todayFollowUpCountsByWorkspace = snapshot.todayFollowUpCountsByWorkspace
        if applyToday {
            followUps = snapshot.followUps
        }

        if applyRelationship {
            relationshipSnapshot = snapshot.relationshipSnapshot
            if let selectedCategory = mapCategoryFilter,
               !snapshot.relationshipSnapshot.categories.contains(where: { $0.caseInsensitiveCompare(selectedCategory) == .orderedSame }) {
                mapCategoryFilter = nil
            }
        }

        personalNotes = snapshot.personalNotes
        noteFolders = snapshot.noteFolders
        hideRules = snapshot.hideRules
        customHideRules = snapshot.customHideRules
        executionLogs = snapshot.executionLogs
        isSyncPaired = snapshot.isSyncPaired
        autoSyncEnabled = snapshot.autoSyncEnabled
        syncDevices = snapshot.syncDevices
        localPrunedBefore = snapshot.localPrunedBefore

        if applyInbox {
            hybridItems = snapshot.hybridItems
            hasMoreInboxItems = snapshot.hasMoreInboxItems
            scopedUnreadCount = snapshot.scopedUnreadCount
            scopedAppCounts = snapshot.scopedAppCounts
            isLoadingMoreInboxItems = false
        }

        dataRevision &+= 1
        errorMessage = nil
    }

    private func reloadTodayOnly() {
        let workspaceID = selectedTodayWorkspaceID
        let order = todaySortOrder
        todayReloadGeneration &+= 1
        let generation = todayReloadGeneration
        todayReloadTask?.cancel()

        if synchronousReloads {
            do {
                followUps = try service.hybridFollowUps(workspaceID: workspaceID, order: order)
                errorMessage = nil
            } catch {
                errorMessage = error.localizedDescription
            }
            return
        }

        let service = self.service
        todayReloadTask = Task { @MainActor [weak self] in
            do {
                let items = try await service.fetchTodayFollowUps(workspaceID: workspaceID, order: order)
                guard let self, !Task.isCancelled, self.todayReloadGeneration == generation else { return }
                self.followUps = items
                self.errorMessage = nil
            } catch {
                guard let self, !Task.isCancelled, self.todayReloadGeneration == generation else { return }
                self.errorMessage = error.localizedDescription
            }
        }
    }

    private var currentInboxScopeAndReadFilter: (scope: InboxQuery.Scope, readFilter: InboxQuery.ReadFilter) {
        switch inboxFilter {
        case .all:
            return (.inbox(app: selectedAppFilter, saved: false), .all)
        case .unread:
            return (.inbox(app: selectedAppFilter, saved: false), .unread)
        case .flagged:
            return (.flagged(app: selectedAppFilter), .all)
        case .saved:
            return (.inbox(app: selectedAppFilter, saved: true), .all)
        case .hidden:
            return (.hidden(app: selectedAppFilter), .all)
        }
    }

    private func reloadInboxOnly(debounced: Bool = false) {
        let (scope, readFilter) = currentInboxScopeAndReadFilter
        let search = searchText
        let order = inboxCaptureOrder
        let limit = inboxLimit
        let includeUnreadCount = supportsScopedMarkAllRead

        inboxQueryGeneration &+= 1
        let generation = inboxQueryGeneration
        inboxReloadTask?.cancel()

        if synchronousReloads {
            do {
                let snapshot = try service.loadInboxSnapshot(
                    scope: scope,
                    readFilter: readFilter,
                    search: search,
                    order: order,
                    limit: limit,
                    includeUnreadCount: includeUnreadCount
                )
                hybridItems = snapshot.items
                hasMoreInboxItems = snapshot.hasMore
                scopedUnreadCount = snapshot.unreadCount
                scopedAppCounts = snapshot.appCounts
                isLoadingMoreInboxItems = false
                errorMessage = nil
            } catch {
                isLoadingMoreInboxItems = false
                errorMessage = error.localizedDescription
            }
            return
        }

        let service = self.service
        inboxReloadTask = Task { @MainActor [weak self] in
            if debounced {
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard !Task.isCancelled else { return }
            }
            do {
                let snapshot = try await service.fetchInboxSnapshot(
                    scope: scope,
                    readFilter: readFilter,
                    search: search,
                    order: order,
                    limit: limit,
                    includeUnreadCount: includeUnreadCount
                )
                guard let self, !Task.isCancelled, self.inboxQueryGeneration == generation else { return }
                self.hybridItems = snapshot.items
                self.hasMoreInboxItems = snapshot.hasMore
                self.scopedUnreadCount = snapshot.unreadCount
                self.scopedAppCounts = snapshot.appCounts
                self.isLoadingMoreInboxItems = false
                self.errorMessage = nil
            } catch {
                guard let self, !Task.isCancelled, self.inboxQueryGeneration == generation else { return }
                self.isLoadingMoreInboxItems = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Workflow Actions

    @discardableResult
    func markOpened(_ entry: InboxEntry) -> Bool {
        guard !entry.isRead else { return false }
        if synchronousReloads {
            do {
                let transitioned = try service.setRead([entry.id], read: true)
                guard !transitioned.isEmpty else { return false }
                reload()
                triggerAutoSync(.localEdit)
                return true
            } catch {
                errorMessage = error.localizedDescription
                return false
            }
        }
        let service = self.service
        let entryID = entry.id
        Task { @MainActor [weak self] in
            do {
                let transitioned = try await Task.detached(priority: .userInitiated) {
                    try service.setRead([entryID], read: true)
                }.value
                guard let self, !transitioned.isEmpty else { return }
                self.reload()
                self.triggerAutoSync(.localEdit)
            } catch {
                self?.errorMessage = error.localizedDescription
            }
        }
        return true
    }

    func toggleRead(_ entry: InboxEntry) {
        setRead([entry.id], read: !entry.isRead)
    }

    func setRead(_ ids: [Int64], read: Bool) {
        guard !ids.isEmpty else { return }
        let service = self.service
        performAsyncAction(
            work: {
                try service.setRead(ids, read: read)
            },
            onSuccess: { [weak self] transitioned in
                guard !transitioned.isEmpty else { return }
                let label = transitioned.count == 1 ? "alert" : "alerts"
                self?.showToast(
                    "Marked \(transitioned.count) \(label) \(read ? "read" : "unread").",
                    undoAction: .setRead(transitioned, read: !read)
                )
            }
        )
    }

    func markAllScopedRead() {
        guard supportsScopedMarkAllRead else { return }
        let (scope, _) = currentInboxScopeAndReadFilter
        let search = searchText
        let service = self.service
        performAsyncAction(
            work: {
                try service.markAllRead(
                    scope: scope,
                    search: search,
                    excludeHidden: false
                )
            },
            onSuccess: { [weak self] transitioned in
                guard !transitioned.isEmpty else { return }
                let label = transitioned.count == 1 ? "alert" : "alerts"
                self?.showToast(
                    "Marked \(transitioned.count) \(label) read.",
                    undoAction: .setRead(transitioned, read: false)
                )
            }
        )
    }

    func toggleFlag(_ entry: InboxEntry) {
        setFlag([entry.id], flagged: !entry.isFlagged)
    }

    func setFlag(_ ids: [Int64], flagged: Bool) {
        guard !ids.isEmpty else { return }
        let label = ids.count == 1 ? "alert" : "alerts"
        let msg = ids.count == 1
            ? (flagged ? "Alert flagged." : "Flag removed.")
            : (flagged ? "Flagged \(ids.count) \(label)." : "Removed flag from \(ids.count) \(label).")
        performAction(toast: msg) { service in
            try service.setFlag(ids, flagged: flagged)
        }
    }

    func toggleSaved(_ entry: InboxEntry) {
        setSaved([entry.id], saved: !entry.saved)
    }

    func setSaved(_ ids: [Int64], saved: Bool) {
        guard !ids.isEmpty else { return }
        let label = ids.count == 1 ? "alert" : "alerts"
        let msg = ids.count == 1
            ? (saved ? "Saved for later." : "Removed from Saved.")
            : (saved ? "Saved \(ids.count) \(label)." : "Removed \(ids.count) \(label) from Saved.")
        performAction(toast: msg) { service in
            try service.setSaved(ids, saved: saved)
        }
    }

    func scheduleFollowUp(_ entry: InboxEntry, dueDate: Date) {
        let entryID = entry.id
        let dueAt = dueDate.timeIntervalSince1970
        performAction(toast: "Follow-up scheduled.") { service in
            try service.scheduleFollowUp(entryID, dueAt: dueAt)
        }
    }

    func scheduleFollowUps(_ ids: [Int64], preset: FollowUpSchedulePreset) {
        guard !ids.isEmpty else { return }
        let label = ids.count == 1 ? "follow-up" : "follow-ups"
        let dueAt = preset.targetDueAt()
        performAction(toast: "Scheduled \(ids.count) \(label) for \(preset.title).") { service in
            try service.scheduleFollowUps(ids, dueAt: dueAt)
        }
    }

    func snoozeFollowUps(_ entries: [InboxEntry], preset: FollowUpSnoozePreset) {
        let openEntries = entries.filter { $0.dueAt != nil && !$0.done }
        guard !openEntries.isEmpty else { return }
        let restorePoints = openEntries.compactMap { entry in
            entry.dueAt.map { FollowUpRestorePoint(id: entry.id, dueAt: $0) }
        }
        let ids = openEntries.map(\.id)
        let dueAt = preset.targetDueAt()
        performAction { service in
            try service.scheduleFollowUps(ids, dueAt: dueAt)
        }
        let label = ids.count == 1 ? "follow-up" : "follow-ups"
        showToast(
            "Snoozed \(ids.count) \(label) to \(preset.title).",
            undoAction: restorePoints.isEmpty ? nil : .rescheduleFollowUps(restorePoints)
        )
    }

    func completeFollowUp(_ entry: InboxEntry) {
        completeFollowUps([entry])
    }

    func calendarLinks(forObservationID observationID: Int64) -> [CalendarEventLink] {
        (try? service.coreStore.calendarLinks(forObservationID: observationID)) ?? []
    }

    func allCalendarLinks() -> [CalendarEventLink] {
        (try? service.coreStore.allCalendarLinks()) ?? []
    }

    func linkedObservations(for eventKey: CalendarEventLinkKey) -> [InboxEntry] {
        (try? service.coreStore.linkedObservations(for: eventKey)) ?? []
    }

    func linkCalendarEvent(_ event: CalendarEventRecord, to observationID: Int64, alsoScheduleFollowUp: Bool = false) {
        let link = CalendarEventLink(observationID: observationID, event: event)
        let startAt = event.startDate.timeIntervalSince1970
        performAction(toast: "Linked to \(event.displayTitle).") { service in
            try service.coreStore.linkObservationToCalendarEvent(link)
            if alsoScheduleFollowUp {
                try service.scheduleFollowUp(observationID, dueAt: startAt)
            }
        }
    }

    func unlinkCalendarEvent(_ key: CalendarEventLinkKey, from observationID: Int64) {
        performAction(toast: "Calendar event unlinked.") { service in
            try service.coreStore.unlinkObservationFromCalendarEvent(observationID: observationID, key: key)
        }
    }

    func completeFollowUps(_ entries: [InboxEntry]) {
        guard !entries.isEmpty else { return }
        let restorePoints = entries.compactMap { entry in
            entry.dueAt.map { FollowUpRestorePoint(id: entry.id, dueAt: $0) }
        }
        let ids = entries.map(\.id)
        performAction { service in
            try service.completeFollowUps(ids)
        }
        let msg = ids.count == 1 ? "Follow-up completed." : "Completed \(ids.count) follow-ups."
        showToast(
            msg,
            undoAction: restorePoints.isEmpty ? nil : .rescheduleFollowUps(restorePoints)
        )
    }

    func hideAlert(_ entry: InboxEntry) {
        hideAlerts([entry.id])
    }

    func hideAlerts(_ ids: [Int64]) {
        guard !ids.isEmpty else { return }
        performAction { service in
            try service.hideAlerts(ids)
        }
        let msg = ids.count == 1 ? "Alert hidden." : "Hid \(ids.count) alerts."
        showToast(msg, undoAction: .restoreAlerts(ids))
    }

    func restoreAlert(_ entry: InboxEntry) {
        restoreAlerts([entry.id])
    }

    func restoreAlerts(_ ids: [Int64]) {
        guard !ids.isEmpty else { return }
        let msg = ids.count == 1 ? "Alert restored." : "Restored \(ids.count) alerts."
        performAction(toast: msg) { service in
            try service.restoreAlerts(ids)
        }
    }

    func addHideRule(app: String, field: InboxRuleMatch.Field, text: String) {
        addHideRules([InboxRuleMatch(app: app, field: field, text: text)])
    }

    func addHideRules(_ matches: [InboxRuleMatch]) {
        guard !matches.isEmpty else { return }
        let service = self.service
        performAsyncAction(
            work: {
                try service.addHideRules(matches)
            },
            onSuccess: { [weak self] added in
                guard !added.isEmpty else { return }
                let msg = added.count == 1
                    ? "Hid matching \(added[0].app) alerts."
                    : "Added \(added.count) hide rules."
                self?.showToast(msg, undoAction: .removeHideRules(added))
            }
        )
    }

    func setHideRuleEnabled(_ match: InboxRuleMatch, enabled: Bool) {
        performAction(toast: enabled ? "Hide rule resumed." : "Hide rule paused.") { service in
            try service.setHideRuleEnabled(match, enabled: enabled)
        }
    }

    func removeHideRule(_ match: InboxRuleMatch) {
        performAction(toast: "Hide rule removed.") { service in
            try service.removeHideRule(match)
        }
    }

    func previewCustomHideRule(_ rule: CustomHideRule) -> Result<Int, Error> {
        Result { try service.previewCustomHideRule(rule) }
    }

    func previewCustomHideRuleDetails(_ rule: CustomHideRule, sampleLimit: Int = 3) -> Result<CustomHideRulePreview, Error> {
        Result { try service.previewCustomHideRuleDetails(rule, sampleLimit: sampleLimit) }
    }

    func saveCustomHideRule(_ rule: CustomHideRule) {
        performAction(toast: "Custom hide rule saved.") { service in
            try service.saveCustomHideRule(rule)
        }
    }

    func setCustomHideRuleEnabled(_ rule: CustomHideRule, enabled: Bool) {
        let ruleID = rule.id
        performAction(toast: enabled ? "Hide rule resumed." : "Hide rule paused.") { service in
            try service.setCustomHideRuleEnabled(id: ruleID, enabled: enabled)
        }
    }

    func removeCustomHideRule(_ rule: CustomHideRule) {
        let ruleID = rule.id
        performAction(toast: "Hide rule removed.") { service in
            try service.removeCustomHideRule(id: ruleID)
        }
    }

    func reloadRelationshipSnapshot() {
        let window = mapActivityWindow
        relationshipReloadGeneration &+= 1
        let generation = relationshipReloadGeneration
        relationshipReloadTask?.cancel()

        if synchronousReloads {
            do {
                let snapshot = try service.relationshipNetworkSnapshot(window: window, includeExcluded: true)
                relationshipSnapshot = snapshot
                if let selectedCategory = mapCategoryFilter,
                   !snapshot.categories.contains(where: { $0.caseInsensitiveCompare(selectedCategory) == .orderedSame }) {
                    mapCategoryFilter = nil
                }
            } catch {
                errorMessage = error.localizedDescription
            }
            return
        }

        let service = self.service
        relationshipReloadTask = Task { @MainActor [weak self] in
            do {
                let snapshot = try await service.fetchRelationshipSnapshot(window: window, includeExcluded: true)
                guard let self, !Task.isCancelled, self.relationshipReloadGeneration == generation else { return }
                self.relationshipSnapshot = snapshot
                if let selectedCategory = self.mapCategoryFilter,
                   !snapshot.categories.contains(where: { $0.caseInsensitiveCompare(selectedCategory) == .orderedSame }) {
                    self.mapCategoryFilter = nil
                }
            } catch {
                guard let self, !Task.isCancelled, self.relationshipReloadGeneration == generation else { return }
                self.errorMessage = error.localizedDescription
            }
        }
    }

    @discardableResult
    func createWorkspace(name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        do {
            let createdID = try service.createWorkspace(name: trimmed)
            showToast("Created workspace “\(trimmed)”.")
            reload()
            triggerAutoSync(.localEdit)
            return createdID
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    func createWorkspaceAsync(name: String) async -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let service = self.service
        do {
            let createdID = try await Task.detached(priority: .userInitiated) {
                try service.createWorkspace(name: trimmed)
            }.value
            showToast("Created workspace “\(trimmed)”.")
            reload()
            triggerAutoSync(.localEdit)
            return createdID
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func setWorkspaceMembership(personID: String, workspaceID: String, isMember: Bool) {
        performAction { service in
            try service.setWorkspaceMembership(person: personID, workspace: workspaceID, isMember: isMember)
        }
    }

    func createPerson(
        name: String,
        linking observationID: Int64? = nil,
        workspaces workspaceIDs: Set<String> = [],
        identity: (platform: String, identifier: String)? = nil,
        rememberMatch: Bool = false
    ) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        performAction(toast: "Saved \(trimmed).") { service in
            _ = try service.createPerson(
                name: trimmed,
                linking: observationID,
                workspaces: workspaceIDs,
                identity: identity,
                rememberMatch: rememberMatch
            )
        }
    }

    func renamePerson(_ personID: String, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        performAction(toast: "Renamed to \(trimmed).") { service in
            try service.renamePerson(personID, to: trimmed)
        }
    }

    func deletePerson(_ person: PersonRecord) {
        let personID = person.id
        let service = self.service
        performAsyncAction(
            toast: "Deleted \(person.name).",
            work: {
                try service.deletePerson(personID)
            },
            onSuccess: { [weak self] _ in
                self?.contactAvatarCache.invalidate(personID: personID)
                self?.avatarCacheRevision &+= 1
            }
        )
    }

    func deleteAlert(_ item: HybridInboxItem) {
        deleteAlerts([item])
    }

    func deleteAlerts(_ items: [HybridInboxItem]) {
        let allIDs = items.flatMap(\.observationIDs)
        guard !allIDs.isEmpty else { return }
        let msg = items.count == 1
            ? "Deleted alert from this iPhone."
            : "Deleted \(items.count) alerts from this iPhone."
        performAction(toast: msg, triggersSync: false) { service in
            _ = try service.deleteObservations(allIDs)
        }
    }

    func link(_ observationID: Int64, to personID: String?) {
        performAction { service in
            try service.link(observationID, to: personID)
        }
    }

    func link(_ observationID: Int64, to personID: String, rememberMatch: Bool) {
        performAction(toast: rememberMatch ? "Linked and saved auto-match." : "Linked person.") { service in
            try service.link(observationID, to: personID)
            if rememberMatch {
                try service.confirmPersonMatch(for: observationID, includeExisting: true)
            }
        }
    }

    func addIdentity(personID: String, platform: String, identifier: String, createMatchRule: Bool = false) {
        performAction(toast: createMatchRule ? "Saved handle & auto-link." : "Saved handle.") { service in
            try service.addIdentity(
                person: personID,
                platform: platform,
                identifier: identifier,
                createMatchRule: createMatchRule
            )
        }
    }

    func removeIdentity(_ identityID: String, personID: String) {
        performAction(toast: "Removed handle.") { service in
            try service.removeIdentity(identityID, person: personID)
        }
    }

    func addPersonMatchRule(personID: String, app: String, title: String, includeExisting: Bool = false) {
        performAction(toast: "Auto-link rule added.") { service in
            try service.addPersonMatchRule(
                person: personID,
                app: app,
                title: title,
                includeExisting: includeExisting
            )
        }
    }

    func removePersonMatchRule(_ ruleID: String) {
        performAction(toast: "Removed auto-link rule.") { service in
            try service.removePersonMatchRule(ruleID)
        }
    }

    func setRelationshipProfile(
        for personID: String,
        pinned: Bool,
        manualRing: RelationshipRing?,
        category: String,
        excludedFromNetwork: Bool
    ) {
        performAction { service in
            try service.setRelationshipProfile(
                for: personID,
                pinned: pinned,
                manualRing: manualRing,
                category: category,
                excludedFromNetwork: excludedFromNetwork
            )
        }
    }

    func latestEntry(for item: HybridInboxItem) -> InboxEntry {
        if let live = hybridItems.first(where: { $0.id == item.id })?.primary {
            return live
        }
        if let live = followUps.first(where: { $0.id == item.id })?.primary {
            return live
        }
        if let fetched = try? service.entry(id: item.id) {
            return fetched
        }
        return item.primary
    }

    func alerts(for personID: String) -> [InboxEntry] {
        (try? service.alerts(for: personID)) ?? []
    }

    func hybridAlerts(for personID: String) -> [HybridInboxItem] {
        (try? service.hybridAlerts(for: personID)) ?? []
    }

    func workspaces(for personID: String) -> [WorkspaceRecord] {
        guard let ids = try? service.workspaceIDs(for: personID), !ids.isEmpty else { return [] }
        return workspaces.filter { ids.contains($0.id) }
    }

    func identities(for personID: String) -> [PersonIdentity] {
        (try? service.identities(for: personID)) ?? []
    }

    func personNotes(for personID: String) -> [PersonNote] {
        (try? service.personNotes(for: personID)) ?? []
    }

    func addPersonNote(personID: String, title: String, body: String) {
        performAction(toast: "Added note.") { service in
            try service.addPersonNote(personID: personID, title: title, body: body)
        }
    }

    func deletePersonNote(_ id: String, personID: String) {
        performAction { service in
            try service.deletePersonNote(id, personID: personID)
        }
    }

    func savePersonalNote(id: String? = nil, folderID: String?, title: String, body: String) {
        performAction(toast: "Note saved.") { service in
            try service.savePersonalNote(id: id, folderID: folderID, title: title, body: body)
        }
    }

    func deletePersonalNote(_ id: String) {
        performAction { service in
            try service.deletePersonalNote(id)
        }
    }

    // MARK: - Capture & Sync Actions

    var skippedAppSuggestions: [SkippedAppSuggestion] {
        settings.skippedAppSuggestions(from: executionLogs)
    }

    func toggleApp(id: String) {
        let service = self.service
        performAsyncAction(
            work: {
                try service.updateSettings { state in
                    guard let idx = state.apps.firstIndex(where: { $0.id == id }) else { return }
                    state.apps[idx].enabled.toggle()
                    if state.apps[idx].enabled {
                        let matched = state.apps[idx]
                        state.dismissedSkippedAppLabels.removeAll { matched.matches(appLabel: $0) }
                    }
                }
            },
            onSuccess: { [weak self] updated in
                self?.settings = updated
            }
        )
    }

    func setPaused(_ paused: Bool) {
        let service = self.service
        performAsyncAction(
            work: {
                try service.updateSettings { $0.paused = paused }
            },
            onSuccess: { [weak self] updated in
                self?.settings = updated
            }
        )
    }

    func addCustomApp(name: String) {
        let service = self.service
        performAsyncAction(
            toast: "Added \(CaptureNormalizer.normalizeAppLabel(name)).",
            work: {
                try service.addCustomApp(name: name)
            },
            onSuccess: { [weak self] updated in
                self?.settings = updated
            }
        )
    }

    func removeCustomApp(_ app: CaptureAppConfig) {
        let appID = app.id
        let service = self.service
        performAsyncAction(
            toast: "Removed \(app.name) from Capture.",
            triggersSync: false,
            work: {
                try service.removeCustomApp(id: appID)
            },
            onSuccess: { [weak self] updated in
                self?.settings = updated
            }
        )
    }

    func resetCaptureAppsToDefaults() {
        let service = self.service
        performAsyncAction(
            toast: "Restored default Capture apps.",
            triggersSync: false,
            work: {
                try service.resetCaptureAppsToDefaults()
            },
            onSuccess: { [weak self] updated in
                self?.settings = updated
            }
        )
    }

    func capturedCount(for app: CaptureAppConfig) -> Int {
        stats.countByApp.reduce(0) { partial, entry in
            app.matches(appLabel: entry.key) ? partial + entry.value : partial
        }
    }

    func enableSkippedApp(_ suggestion: SkippedAppSuggestion) {
        let appLabel = suggestion.appLabel
        let service = self.service
        performAsyncAction(
            toast: "Enabled \(appLabel) capture.",
            work: {
                try service.enableOrAddApp(named: appLabel)
            },
            onSuccess: { [weak self] updated in
                self?.settings = updated
            }
        )
    }

    func dismissSkippedApp(_ suggestion: SkippedAppSuggestion) {
        let appLabel = suggestion.appLabel
        let service = self.service
        performAsyncAction(
            triggersSync: false,
            work: {
                try service.dismissSkippedAppSuggestion(appLabel: appLabel)
            },
            onSuccess: { [weak self] updated in
                self?.settings = updated
            }
        )
    }

    func enableCloudKitSync() {
        let displayName = UIDevice.current.name
        let service = self.service
        performAsyncAction(
            toast: "iPhone paired for opt-in iCloud Sync.",
            triggersSync: false,
            work: {
                try service.enableAndPairLocalSync(displayName: displayName)
            },
            onSuccess: { [weak self] _ in
                self?.reconfigureAutoSync()
            }
        )
    }

    func setAutoSyncEnabled(_ enabled: Bool) {
        let service = self.service
        performAsyncAction(
            triggersSync: false,
            work: {
                try service.setAutoSyncEnabled(enabled)
            },
            onSuccess: { [weak self] _ in
                self?.reconfigureAutoSync()
            }
        )
    }

    func revokeSyncDevice(_ deviceID: String) {
        let localDeviceID = settings.deviceID
        let service = self.service
        performAsyncAction(
            toast: "Device revoked from sync. Local data preserved.",
            triggersSync: false,
            work: {
                try service.revokeSyncDevice(deviceID)
            },
            onSuccess: { [weak self] _ in
                if deviceID == localDeviceID {
                    self?.lastSyncError = nil
                }
                self?.reconfigureAutoSync()
            }
        )
    }

    // MARK: - Privacy Control Center (Issue #356)

    var privacyPolicySpec: PrivacyPolicySpec {
        PrivacyPolicyProjection.projectIOS(
            paused: settings.paused,
            enabledAppLabels: settings.apps.filter(\.enabled).map(\.name),
            syncPaired: isSyncPaired,
            autoSyncEnabled: autoSyncEnabled,
            localPrunedBefore: localPrunedBefore,
            platform: .iOS
        )
    }

    var activePrivacyPreset: PrivacyPosturePreset {
        PrivacyPolicyProjection.classifiedPreset(for: privacyPolicySpec)
    }

    var localSyncDeviceRecord: SyncDeviceRecord? {
        syncDevices.first(where: { $0.deviceID == settings.deviceID })
    }

    var pairedWatchDevices: [SyncDeviceRecord] {
        syncDevices.filter { $0.platform == .watch && $0.status == .paired }
    }

    var privacyPolicyDigest: String {
        PrivacyPolicyCodec.contentDigest(privacyPolicySpec)
    }

    var deviceFamilyName: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
    }

    var appleWatchSyncSummary: String {
        guard isSyncPaired else {
            return "Apple Watch stays separate until Private iCloud Sync is turned on."
        }
        let watchCount = pairedWatchDevices.count
        if watchCount > 0 {
            let label = watchCount == 1 ? "1 paired Apple Watch" : "\(watchCount) paired Apple Watches"
            return "Includes \(label). Apple Watch syncs directly through your Private iCloud account (Watch widgets cache only non-hidden summaries on your Watch)."
        }
        return "Apple Watch syncs directly through your Private iCloud account (Watch widgets cache only non-hidden summaries on your Watch)."
    }

    var privacyRuntimeStatus: PrivacyRuntimeStatus {
        let localDevice = localSyncDeviceRecord
        return PrivacyRuntimeStatus(
            probedAt: privacyProbedAt?.timeIntervalSince1970 ?? Date().timeIntervalSince1970,
            platform: .iOS,
            captureReady: !settings.paused,
            capturePaused: settings.paused,
            verifiedShortcutsAppCount: settings.verifiedAppLabels.count,
            databaseBytes: storageReport?.totalBytes ?? service.databaseFileSizeBytes(),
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

    var privacyDriftReport: PrivacyDriftReport {
        PrivacyDriftEvaluator.evaluate(spec: privacyPolicySpec, status: privacyRuntimeStatus)
    }

    func refreshPrivacyRuntimeStatus() {
        if isScreenshotDemo {
            cloudKitEntitled = true
            cloudKitAccountStatus = .available
            privacyProbedAt = Date()
            return
        }

        privacyProbeTask?.cancel()
        isProbingPrivacyStatus = true
        let service = self.service
        privacyProbeTask = Task { @MainActor [weak self] in
            defer { self?.isProbingPrivacyStatus = false }
            let prunedBefore = try? await service.fetchLocalPrunedBeforeTimestamp()
            #if canImport(CloudKit)
            let transport = CloudKitSyncTransport()
            let entitled = transport.hasCloudKitEntitlement()
            let accountStatus: PrivacyCloudKitAccountStatus
            if entitled {
                accountStatus = await transport.accountStatus()
            } else {
                accountStatus = .unentitled
            }
            #else
            let entitled = false
            let accountStatus: PrivacyCloudKitAccountStatus = .unentitled
            #endif

            guard let self, !Task.isCancelled else { return }
            self.localPrunedBefore = prunedBefore
            self.cloudKitEntitled = entitled
            self.cloudKitAccountStatus = accountStatus
            self.privacyProbedAt = Date()
        }
    }

    func requestPrivacyPreset(_ preset: PrivacyPosturePreset) {
        let proposed = PrivacyPolicyProjection.applyingPreset(preset, to: privacyPolicySpec)
        requestPrivacySpecChange(
            proposed,
            title: "Switch to \(preset.displayTitle)",
            subtitle: preset.shortSubtitle
        )
    }

    func requestEnableCloudKitSync() {
        var proposed = privacyPolicySpec
        proposed.cloudKitSync.enabled = true
        proposed.cloudKitSync.autoSyncEnabled = true
        requestPrivacySpecChange(
            proposed,
            title: "Enable Private Apple iCloud Sync",
            subtitle: "Review what syncs to your private iCloud container before pairing."
        )
    }

    func requestSetAutoSyncEnabled(_ enabled: Bool) {
        var proposed = privacyPolicySpec
        proposed.cloudKitSync.autoSyncEnabled = enabled
        requestPrivacySpecChange(
            proposed,
            title: enabled ? "Enable Automatic iCloud Sync" : "Switch iCloud Sync to Manual",
            subtitle: enabled
                ? "Automatic background sync will keep paired devices up to date."
                : "Automatic background sync pauses; you can still sync manually."
        )
    }

    func requestPrivacySpecChange(
        _ proposed: PrivacyPolicySpec,
        title: String? = nil,
        subtitle: String? = nil
    ) {
        let plan = PrivacyPolicyPlanner.plan(
            current: privacyPolicySpec,
            proposed: proposed,
            hasPreviouslySynced: privacyRuntimeStatus.hasPreviouslySynced
        )
        guard !plan.isEmpty else { return }
        if plan.requiresConfirmation {
            pendingPrivacyPlan = IOSPrivacyChangePlanPresentation(
                title: title ?? "Confirm Privacy Change",
                subtitle: subtitle ?? "Review how this change expands your data boundary.",
                plan: plan
            )
        } else {
            applyPrivacySpec(proposed)
        }
    }

    func confirmPendingPrivacyPlan() {
        guard let presentation = pendingPrivacyPlan else { return }
        pendingPrivacyPlan = nil
        applyPrivacySpec(presentation.plan.proposedSpec)
    }

    func cancelPendingPrivacyPlan() {
        pendingPrivacyPlan = nil
    }

    func applyPrivacySpec(_ target: PrivacyPolicySpec) {
        if settings.paused != target.capture.paused {
            setPaused(target.capture.paused)
        }

        if !isSyncPaired && target.cloudKitSync.enabled {
            let displayName = UIDevice.current.name
            let autoSync = target.cloudKitSync.autoSyncEnabled
            let service = self.service
            performAsyncAction(
                toast: "iPhone paired for Private Apple iCloud Sync.",
                triggersSync: false,
                work: {
                    try service.enableAndPairLocalSync(displayName: displayName)
                    try service.setAutoSyncEnabled(autoSync)
                },
                onSuccess: { [weak self] _ in
                    self?.reconfigureAutoSync()
                }
            )
        } else if isSyncPaired && !target.cloudKitSync.enabled {
            revokeSyncDevice(settings.deviceID)
        } else if isSyncPaired && autoSyncEnabled != target.cloudKitSync.autoSyncEnabled {
            setAutoSyncEnabled(target.cloudKitSync.autoSyncEnabled)
        }

        refreshPrivacyRuntimeStatus()
    }

    func exportIOSPrivacyPolicyJSON() throws -> String {
        try PrivacyPolicyCodec.encodeCanonicalJSONString(privacyPolicySpec, prettyPrinted: true)
    }

    func performPrivacyReconciliation(
        _ action: PrivacyReconciliationAction,
        onOpenCapture: (() -> Void)? = nil
    ) {
        switch action {
        case .openAppsSettings:
            onOpenCapture?()
        case .disableSync:
            revokeSyncDevice(settings.deviceID)
        case .retryCloudKitProbe:
            refreshPrivacyRuntimeStatus()
        case .openSystemSettings:
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        case .syncNow:
            syncNowWithCloudKit()
        case .revokePeer(let deviceID):
            revokeSyncDevice(deviceID)
        default:
            break
        }
    }

    func syncNowWithCloudKit() {
        #if canImport(CloudKit)
        errorMessage = nil
        if let engine = autoSyncEngine {
            Task {
                await engine.trigger(.manual)
            }
            return
        }
        guard !isSyncing else { return }
        isSyncing = true
        Task {
            defer { isSyncing = false }
            do {
                let transport = CloudKitSyncTransport()
                let result = try await service.runSync(using: transport)
                lastSyncedAt = Date(timeIntervalSince1970: result.syncedAt)
                lastSyncError = nil
                let summary = "Pushed \(result.pushedObservations) alerts · Pulled \(result.applied.insertedObservations) new"
                lastSyncSummary = summary
                showToast(summary)
                reload()
            } catch {
                errorMessage = "CloudKit sync: \(error.localizedDescription)"
                lastSyncError = error.localizedDescription
            }
        }
        #else
        errorMessage = "CloudKit is unavailable in this build."
        #endif
    }

    func automationStatus(for app: CaptureAppConfig) -> AppAutomationStatus {
        let matchingCount = stats.countByApp.reduce(0) { partial, entry in
            app.matches(appLabel: entry.key) ? partial + entry.value : partial
        }
        let latestCapture = stats.lastCapturedByApp.reduce(nil as Double?) { current, entry in
            guard app.matches(appLabel: entry.key) else { return current }
            guard let current else { return entry.value }
            return max(current, entry.value)
        }

        if !app.enabled {
            return .paused(count: matchingCount)
        }
        if settings.isVerified(app: app) {
            return .active(lastCapturedAt: latestCapture ?? 0, count: matchingCount)
        }
        return .awaitingShortcut
    }

    func simulateTestCapture(app: String, title: String, subtitle: String?, body: String) {
        let service = self.service
        let payload = IncomingNotificationPayload(
            app: app,
            title: title,
            subtitle: subtitle,
            body: body,
            receivedAt: Date(),
            channel: .manualTest,
            sourceMetadata: ["origin_ui": "settings_simulator"]
        )
        performAsyncAction(
            work: {
                let outcome = try service.ingest(payload)
                return outcome.summaryMessage
            },
            onSuccess: { [weak self] summary in
                self?.showToast(summary)
            }
        )
    }

    func loadSampleAlerts() {
        let service = self.service
        performAsyncAction(
            triggersSync: false,
            work: {
                try service.seedSampleAlerts()
            },
            onSuccess: { [weak self] added in
                if added > 0 {
                    self?.showToast("Loaded \(added) sample alerts. Swipe any row to flag, save, or hide.")
                } else {
                    self?.showToast("Sample alerts are already in your Inbox.")
                }
            }
        )
    }

    func clearExecutionLogs() {
        let service = self.service
        performAsyncAction(
            toast: "Cleared Shortcuts execution log.",
            triggersSync: false,
            work: {
                try service.clearExecutionLogs()
            },
            onSuccess: { [weak self] _ in
                if self?.storageReport != nil {
                    self?.refreshStorageUsage()
                }
            }
        )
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
        errorMessage = "Could not open Apple Shortcuts. Open the Shortcuts app manually and tap Automation."
    }

    private func performAsyncAction<T: Sendable>(
        toast: String? = nil,
        triggersSync: Bool = true,
        work: @escaping @Sendable () throws -> T,
        onSuccess: (@MainActor (T) -> Void)? = nil
    ) {
        if synchronousReloads {
            do {
                let value = try work()
                onSuccess?(value)
                if let toast { showToast(toast) }
                reload()
                if triggersSync {
                    triggerAutoSync(.localEdit)
                }
            } catch {
                errorMessage = error.localizedDescription
            }
            return
        }

        Task { @MainActor [weak self] in
            do {
                let value = try await Task.detached(priority: .userInitiated) {
                    try work()
                }.value
                guard let self else { return }
                onSuccess?(value)
                if let toast { self.showToast(toast) }
                self.reload()
                if triggersSync {
                    self.triggerAutoSync(.localEdit)
                }
            } catch {
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    private func performAction(
        toast: String? = nil,
        triggersSync: Bool = true,
        _ work: @escaping @Sendable (CaptureService) throws -> Void
    ) {
        let service = self.service
        performAsyncAction(toast: toast, triggersSync: triggersSync, work: { try work(service) })
    }
}
