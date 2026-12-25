import Foundation
import Observation
import SwiftUI
import struct NotifdexCore.AlertListSortPreferences
import struct NotifdexCore.CustomHideRule
import struct NotifdexCore.HybridInboxItem
import struct NotifdexCore.InboxEntry
import struct NotifdexCore.InboxFilter
import struct NotifdexCore.InboxPresentation
import struct NotifdexCore.InboxQuery
import enum NotifdexCore.InboxSelectionState

@MainActor
@Observable
final class InboxStore {
    // MARK: - Feed State

    private(set) var items: [HybridInboxItem] = []
    private(set) var hasMore: Bool = false
    private(set) var isLoadingMore: Bool = false
    private(set) var scopedAppCounts: [String: Int] = [:]
    private(set) var coreAppCounts: [String: Int] = [:]
    private(set) var scopedUnreadCount: Int = 0
    private(set) var hideRules: [InboxFilter] = []
    private(set) var customHideRules: [CustomHideRule] = []
    private(set) var itemsRevision: Int = 0
    private(set) var isActive: Bool = false
    private(set) var isLoading: Bool = false
    private(set) var needsReload: Bool = true
    private(set) var hasCompletedInitialLoad: Bool = false
    var errorMessage: String? = nil

    // MARK: - Toast / Undo State

    var toastMessage: String? = nil
    var toastUndo: IOSTriageUndoAction? = nil

    // MARK: - Query & Presentation State

    var filter: InboxTabFilter = .all {
        didSet {
            guard filter != oldValue else { return }
            nextAnchor = nil
            scheduleQueryReload(debounced: false)
        }
    }

    var selectedApp: String? = nil {
        didSet {
            guard selectedApp != oldValue else { return }
            nextAnchor = nil
            scheduleQueryReload(debounced: false)
        }
    }

    var searchText: String = "" {
        didSet {
            guard searchText != oldValue else { return }
            nextAnchor = nil
            scheduleQueryReload(debounced: !searchText.isEmpty)
        }
    }

    var captureOrder: InboxQuery.Order = .newestFirst {
        didSet {
            guard captureOrder != oldValue else { return }
            nextAnchor = nil
            persistSortPreferences()
            scheduleQueryReload(debounced: false)
        }
    }

    var presentation: InboxPresentation = InboxPresentation(order: .recent) {
        didSet {
            if presentation.order != oldValue.order {
                persistSortPreferences()
            }
        }
    }

    // MARK: - Dependencies & Task Bookkeeping

    @ObservationIgnored let repository: InboxRepository
    @ObservationIgnored private let changeBus: StoreChangeBus
    @ObservationIgnored private let pageSize: Int
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let onToast: ((String, IOSTriageUndoAction?) -> Void)?
    @ObservationIgnored let onLocalMutation: (() -> Void)?

    @ObservationIgnored private var nextAnchor: InboxPageAnchor? = nil
    @ObservationIgnored private var queryGeneration: UInt64 = 0
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var loadMoreTask: Task<Void, Never>?
    @ObservationIgnored private var busTask: Task<Void, Never>?
    @ObservationIgnored private var toastDismissTask: Task<Void, Never>?

    // MARK: - Initialization

    init(
        repository: InboxRepository,
        changeBus: StoreChangeBus,
        pageSize: Int = InboxRepository.defaultPageSize,
        defaults: UserDefaults? = .standard,
        onToast: ((String, IOSTriageUndoAction?) -> Void)? = nil,
        onLocalMutation: (() -> Void)? = nil
    ) {
        self.repository = repository
        self.changeBus = changeBus
        self.pageSize = max(1, pageSize)
        self.defaults = defaults
        self.onToast = onToast
        self.onLocalMutation = onLocalMutation

        if let defaults {
            let prefs = AlertListSortPreferences.loadInbox(from: defaults)
            self.presentation = InboxPresentation(order: prefs.groupOrder)
            self.captureOrder = prefs.sortOrder
        }

        startObservingChangeBus()
    }

    convenience init(
        service: CaptureService = .shared,
        pageSize: Int = InboxRepository.defaultPageSize,
        defaults: UserDefaults? = .standard,
        onToast: ((String, IOSTriageUndoAction?) -> Void)? = nil,
        onLocalMutation: (() -> Void)? = nil
    ) {
        self.init(
            repository: service.inboxRepository,
            changeBus: service.changeBus,
            pageSize: pageSize,
            defaults: defaults,
            onToast: onToast,
            onLocalMutation: onLocalMutation
        )
    }

    deinit {
        loadTask?.cancel()
        loadMoreTask?.cancel()
        busTask?.cancel()
        toastDismissTask?.cancel()
    }

    // MARK: - Active Lifecycle & StoreChangeBus

    func setActive(_ active: Bool) {
        isActive = active
        if active && (needsReload || !hasCompletedInitialLoad) {
            guard !isLoading else { return }
            reload()
        }
    }

    func markNeedsReload() {
        needsReload = true
    }

    func reloadIfNeeded() {
        guard isActive, needsReload || !hasCompletedInitialLoad, !isLoading else { return }
        reload()
    }

    private func startObservingChangeBus() {
        let stream = changeBus.events(matching: [.inbox, .rules])
        busTask = Task { @MainActor [weak self] in
            for await _ in stream {
                guard let self, !Task.isCancelled else { break }
                if self.isActive {
                    self.reload()
                } else {
                    self.needsReload = true
                }
            }
        }
    }

    // MARK: - Derived Properties

    var availableApps: [String] {
        var apps = scopedAppCounts.keys.sorted { lhs, rhs in
            let lCount = scopedAppCounts[lhs] ?? 0
            let rCount = scopedAppCounts[rhs] ?? 0
            if lCount != rCount { return lCount > rCount }
            return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
        }
        if let selected = selectedApp,
           !apps.contains(where: { $0.caseInsensitiveCompare(selected) == .orderedSame }) {
            apps.append(selected)
        }
        return apps
    }

    var scopedAllAppsCount: Int {
        scopedAppCounts.values.reduce(0, +)
    }

    var scopedMatchingCount: Int {
        if let selected = selectedApp {
            if let exact = scopedAppCounts[selected] {
                return exact
            }
            return scopedAppCounts.first(where: { $0.key.caseInsensitiveCompare(selected) == .orderedSame })?.value ?? 0
        }
        return scopedAllAppsCount
    }

    var supportsScopedMarkAllRead: Bool {
        filter != .hidden
    }

    var scopedMarkAllReadTitle: String {
        InboxSelectionState.markAllReadButtonTitle(
            unreadCount: scopedUnreadCount,
            app: selectedApp,
            search: searchText
        )
    }

    var sections: [HybridInboxSection] {
        guard !items.isEmpty else { return [] }
        if presentation.order == .recent {
            return [HybridInboxSection(app: nil, items: items, expanded: true)]
        }
        let grouped = Dictionary(grouping: items, by: { $0.primary.app })
        return grouped.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }.compactMap { app in
            grouped[app].map { HybridInboxSection(app: app, items: $0, expanded: presentation.isExpanded(app)) }
        }
    }

    var visibleIDs: Set<Int64> {
        Set(items.map(\.id))
    }

    func latestEntry(for item: HybridInboxItem) -> InboxEntry {
        if let matched = items.first(where: { $0.id == item.id }) {
            return matched.primary
        }
        return item.primary
    }

    // MARK: - Presentation Helpers

    func toggleAppSection(_ app: String) {
        presentation.toggle(app)
    }

    func expandAllAppSections() {
        presentation.expandAll()
    }

    func collapseAllAppSections() {
        let apps = Array(Set(items.map { $0.primary.app }))
        presentation.collapseAll(apps: apps)
    }

    func resetFilters() {
        filter = .all
        selectedApp = nil
        searchText = ""
    }

    private func persistSortPreferences() {
        guard let defaults else { return }
        AlertListSortPreferences(groupOrder: presentation.order, sortOrder: captureOrder)
            .saveInbox(to: defaults)
    }

    var currentScopeAndReadFilter: (scope: InboxQuery.Scope, readFilter: InboxQuery.ReadFilter) {
        switch filter {
        case .all:
            return (.inbox(app: selectedApp, saved: false), .all)
        case .unread:
            return (.inbox(app: selectedApp, saved: false), .unread)
        case .flagged:
            return (.flagged(app: selectedApp), .all)
        case .saved:
            return (.inbox(app: selectedApp, saved: true), .all)
        case .hidden:
            return (.hidden(app: selectedApp), .all)
        }
    }

    // MARK: - Reload & Anchor Pagination

    private func scheduleQueryReload(debounced: Bool) {
        if isActive {
            reload(debounced: debounced)
        } else {
            needsReload = true
        }
    }

    func reload(debounced: Bool = false) {
        loadTask?.cancel()
        loadMoreTask?.cancel()
        isLoadingMore = false
        isLoading = true
        if !hasCompletedInitialLoad {
            errorMessage = nil
        }

        queryGeneration &+= 1
        let generation = queryGeneration
        let (scope, readFilter) = currentScopeAndReadFilter
        let search = searchText
        let order = captureOrder
        let limit = pageSize
        let includeUnreadCount = supportsScopedMarkAllRead
        let repo = repository

        loadTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.queryGeneration == generation {
                    self.isLoading = false
                    self.loadTask = nil
                }
            }
            if debounced {
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard !Task.isCancelled else { return }
            }
            await self?.executeFirstPageFetch(
                repo: repo,
                scope: scope,
                readFilter: readFilter,
                search: search,
                order: order,
                limit: limit,
                includeUnreadCount: includeUnreadCount,
                generation: generation
            )
        }
    }

    func reloadAsync() async {
        reload(debounced: false)
        await loadTask?.value
    }

    func loadMore() {
        guard hasMore, !isLoadingMore, let anchor = nextAnchor else { return }
        isLoadingMore = true
        let generation = queryGeneration
        let (scope, readFilter) = currentScopeAndReadFilter
        let search = searchText
        let order = captureOrder
        let limit = pageSize
        let repo = repository

        loadMoreTask?.cancel()
        loadMoreTask = Task { @MainActor [weak self] in
            do {
                let page = try await repo.fetchPage(
                    scope: scope,
                    readFilter: readFilter,
                    search: search,
                    order: order,
                    limit: limit,
                    after: anchor,
                    includeUnreadCount: false
                )
                guard let self, !Task.isCancelled, self.queryGeneration == generation else { return }
                let existingIDs = Set(self.items.map(\.id))
                let appended = page.items.filter { !existingIDs.contains($0.id) }
                if !appended.isEmpty {
                    self.items.append(contentsOf: appended)
                }
                self.hasMore = page.hasMore
                self.nextAnchor = page.nextAnchor
                self.isLoadingMore = false
                self.itemsRevision &+= 1
                self.errorMessage = nil
            } catch {
                guard let self, !Task.isCancelled, self.queryGeneration == generation else { return }
                self.isLoadingMore = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func loadMoreAsync() async {
        loadMore()
        await loadMoreTask?.value
    }

    private func executeFirstPageFetch(
        repo: InboxRepository,
        scope: InboxQuery.Scope,
        readFilter: InboxQuery.ReadFilter,
        search: String,
        order: InboxQuery.Order,
        limit: Int,
        includeUnreadCount: Bool,
        generation: UInt64
    ) async {
        do {
            async let pageTask = repo.fetchPage(
                scope: scope,
                readFilter: readFilter,
                search: search,
                order: order,
                limit: limit,
                after: nil,
                includeUnreadCount: includeUnreadCount
            )
            async let rulesTask = repo.fetchHideRules()
            async let customRulesTask = repo.fetchCustomHideRules()
            async let coreAppsTask = repo.fetchCoreAppCounts()

            let (page, rules, customRules, coreApps) = try await (
                pageTask,
                rulesTask,
                customRulesTask,
                coreAppsTask
            )
            guard !Task.isCancelled, queryGeneration == generation else { return }

            items = page.items
            hasMore = page.hasMore
            nextAnchor = page.nextAnchor
            scopedUnreadCount = page.unreadCount
            scopedAppCounts = page.appCounts
            hideRules = rules
            customHideRules = customRules
            coreAppCounts = coreApps
            isLoadingMore = false
            needsReload = false
            hasCompletedInitialLoad = true
            itemsRevision &+= 1
            errorMessage = nil
        } catch {
            guard !Task.isCancelled, queryGeneration == generation else { return }
            isLoadingMore = false
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Toast & Undo Helpers

    func presentToast(_ message: String, undoAction: IOSTriageUndoAction? = nil) {
        toastDismissTask?.cancel()
        toastMessage = message
        toastUndo = undoAction
        onToast?(message, undoAction)

        let durationNs: UInt64 = undoAction == nil ? 2_600_000_000 : 4_800_000_000
        toastDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: durationNs)
            guard !Task.isCancelled else { return }
            if self?.toastMessage == message {
                self?.toastMessage = nil
                self?.toastUndo = nil
            }
        }
    }

    func performToastUndo() {
        guard let undo = toastUndo else { return }
        toastDismissTask?.cancel()
        toastMessage = nil
        toastUndo = nil
        runMutation(toast: "Undone.") { repo in
            switch undo {
            case .restoreAlerts(let ids):
                try await repo.restoreAlerts(ids)
            case .removeHideRules(let rules):
                try await repo.removeHideRules(rules)
            case .setRead(let ids, let read):
                _ = try await repo.setRead(ids, read: read)
            case .rescheduleFollowUps(let restorePoints):
                for point in restorePoints {
                    try await repo.scheduleFollowUp(point.id, dueAt: point.dueAt)
                }
            }
        }
    }

    func runMutation(
        toast: String? = nil,
        undoAction: IOSTriageUndoAction? = nil,
        work: @escaping @Sendable (InboxRepository) async throws -> Void
    ) {
        let repo = repository
        Task { @MainActor [weak self] in
            do {
                try await work(repo)
                if let toast {
                    self?.presentToast(toast, undoAction: undoAction)
                }
                self?.onLocalMutation?()
            } catch {
                self?.errorMessage = error.localizedDescription
            }
        }
    }
}
