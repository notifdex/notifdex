import Foundation
import Observation
import struct NotifdexCore.AlertListSortPreferences
import enum NotifdexCore.CalendarAgendaBuilder
import struct NotifdexCore.CalendarAgendaPreferences
import struct NotifdexCore.CalendarAgendaSnapshot
import struct NotifdexCore.CalendarEventDraft
import struct NotifdexCore.CalendarEventLink
import struct NotifdexCore.CalendarEventLinkKey
import struct NotifdexCore.CalendarEventRecord
import enum NotifdexCore.CalendarPermissionStatus
import struct NotifdexCore.CalendarSourceGroup
import struct NotifdexCore.CalendarSourceSummary
import enum NotifdexCore.FollowUpSnoozePreset
import struct NotifdexCore.HybridInboxItem
import struct NotifdexCore.InboxEntry
import struct NotifdexCore.InboxPresentation
import struct NotifdexCore.InboxQuery
import struct NotifdexCore.WorkspaceRecord

@MainActor
@Observable
final class TodayCalendarStore {
    // MARK: - Follow-up State

    private(set) var followUps: [HybridInboxItem] = []
    private(set) var allFollowUpsCount: Int = 0
    private(set) var followUpCountsByWorkspace: [String: Int] = [:]
    private(set) var workspaces: [WorkspaceRecord] = []
    private(set) var isLoadingFollowUps: Bool = false
    var errorMessage: String?

    var selectedWorkspaceID: String? = nil {
        didSet {
            guard selectedWorkspaceID != oldValue else { return }
            if isActive {
                scheduleReload()
            } else {
                needsReload = true
            }
        }
    }

    var sortOrder: InboxQuery.Order {
        didSet {
            guard sortOrder != oldValue else { return }
            persistSortPreferences()
            if isActive {
                scheduleReload()
            } else {
                needsReload = true
            }
        }
    }

    var presentation: InboxPresentation {
        didSet {
            if presentation.order != oldValue.order {
                persistSortPreferences()
            }
        }
    }

    // MARK: - Activity & Dirty-Flag Lifecycle

    private(set) var isActive: Bool = false
    private(set) var needsReload: Bool = true

    // MARK: - Calendar Agenda State (Lazy EventKit)

    var calendarPreferences: CalendarAgendaPreferences {
        didSet {
            if let defaults {
                calendarPreferences.save(to: defaults)
            }
            rebuildCalendarSnapshot()
        }
    }
    private(set) var permissionStatus: CalendarPermissionStatus = .notDetermined
    private(set) var calendars: [CalendarSourceSummary] = []
    private(set) var rawEvents: [CalendarEventRecord] = []
    private(set) var allLinks: [CalendarEventLink] = []
    private(set) var snapshot: CalendarAgendaSnapshot
    private(set) var isLoadingEvents: Bool = false
    private(set) var isRequestingCalendarAccess: Bool = false
    private(set) var isCalendarActivated: Bool = false
    var calendarErrorMessage: String?

    // MARK: - Dependencies

    @ObservationIgnored private let repository: TodayCalendarRepository
    @ObservationIgnored private let changeBus: StoreChangeBus
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let eventKitFactory: @MainActor () -> any CalendarEventKitProviding
    @ObservationIgnored private var eventKitClient: (any CalendarEventKitProviding)?
    @ObservationIgnored var onToast: ((String, IOSTriageUndoAction?) -> Void)?
    @ObservationIgnored var onLocalEdit: (() -> Void)?
    @ObservationIgnored private var busTask: Task<Void, Never>?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var reloadGeneration: UInt64 = 0

    // MARK: - Initializers

    init(
        repository: TodayCalendarRepository,
        changeBus: StoreChangeBus,
        defaults: UserDefaults? = .standard,
        eventKitFactory: (@MainActor () -> any CalendarEventKitProviding)? = nil
    ) {
        self.repository = repository
        self.changeBus = changeBus
        self.defaults = defaults
        self.eventKitFactory = eventKitFactory ?? { LiveCalendarEventKitClient() }

        let todayPrefs = defaults.map { AlertListSortPreferences.loadToday(from: $0) }
            ?? AlertListSortPreferences(groupOrder: .recent, sortOrder: .oldestFirst)
        self.presentation = InboxPresentation(order: todayPrefs.groupOrder)
        self.sortOrder = todayPrefs.sortOrder

        let calPrefs = defaults.map { CalendarAgendaPreferences.load(from: $0) }
            ?? CalendarAgendaPreferences()
        self.calendarPreferences = calPrefs
        self.snapshot = CalendarAgendaBuilder.build(events: [], followUps: [], preferences: calPrefs)

        subscribeToChangeBus()
    }

    convenience init(
        service: CaptureService,
        defaults: UserDefaults? = .standard,
        eventKitFactory: (@MainActor () -> any CalendarEventKitProviding)? = nil
    ) {
        self.init(
            repository: service.todayCalendarRepository,
            changeBus: service.changeBus,
            defaults: defaults,
            eventKitFactory: eventKitFactory
        )
    }

    deinit {
        busTask?.cancel()
        reloadTask?.cancel()
    }

    var selectedWorkspace: WorkspaceRecord? {
        selectedWorkspaceID.flatMap { id in workspaces.first(where: { $0.id == id }) }
    }
    func followUpCount(for workspaceID: String) -> Int { followUpCountsByWorkspace[workspaceID] ?? 0 }
    var isCalendarConnected: Bool { calendarPreferences.enabled && permissionStatus.canReadEvents }
    var groupedCalendars: [CalendarSourceGroup] { CalendarAgendaBuilder.groupedCalendars(calendars) }
    var writableCalendars: [CalendarSourceSummary] { calendars.filter(\.allowsContentModifications) }
    var hasInitializedEventKit: Bool { eventKitClient != nil }

    var todaySections: [HybridInboxSection] {
        guard !followUps.isEmpty else { return [] }
        if presentation.order == .recent {
            return [HybridInboxSection(app: nil, items: followUps, expanded: true)]
        }
        let grouped = Dictionary(grouping: followUps, by: { $0.primary.app })
        return grouped.keys
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            .compactMap { app in
                grouped[app].map { HybridInboxSection(app: app, items: $0, expanded: presentation.isExpanded(app)) }
            }
    }

    var linkCountByEventKey: [CalendarEventLinkKey: Int] {
        var counts: [CalendarEventLinkKey: Int] = [:]
        for link in allLinks { counts[link.key, default: 0] += 1 }
        return counts
    }

    func toggleAppSection(_ app: String) { presentation.toggle(app) }
    func expandAllAppSections() { presentation.expandAll() }
    func collapseAllAppSections() { presentation.collapseAll(apps: Array(Set(followUps.map { $0.primary.app }))) }

    // MARK: - Lifecycle & Reloading

    func setActive(_ active: Bool) {
        isActive = active
        if active && needsReload && !isLoadingFollowUps {
            scheduleReload()
        }
    }

    func markNeedsReload() {
        needsReload = true
    }

    func reloadIfNeeded() {
        guard isActive, needsReload, !isLoadingFollowUps else { return }
        scheduleReload()
    }

    func scheduleReload() {
        reloadTask?.cancel()
        isLoadingFollowUps = true
        reloadTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            await self?.performReload()
        }
    }

    func reload() async {
        scheduleReload()
        while let active = reloadTask {
            await active.value
            if reloadTask == active { break }
        }
    }

    private func performReload() async {
        guard !Task.isCancelled else { return }
        reloadGeneration &+= 1
        let generation = reloadGeneration
        let requestedWorkspaceID = selectedWorkspaceID
        let requestedOrder = sortOrder
        isLoadingFollowUps = true

        do {
            let followUpsSnapshot = try await repository.fetchFollowUpsSnapshot(
                workspaceID: requestedWorkspaceID,
                order: requestedOrder
            )
            guard !Task.isCancelled, reloadGeneration == generation else { return }

            workspaces = followUpsSnapshot.workspaces
            if selectedWorkspaceID != followUpsSnapshot.resolvedWorkspaceID {
                selectedWorkspaceID = followUpsSnapshot.resolvedWorkspaceID
            }
            allFollowUpsCount = followUpsSnapshot.allFollowUpsCount
            followUpCountsByWorkspace = followUpsSnapshot.countsByWorkspace
            followUps = followUpsSnapshot.items
            needsReload = false
            errorMessage = nil

            if isCalendarActivated {
                let links = try await repository.allCalendarLinks()
                guard !Task.isCancelled, reloadGeneration == generation else { return }
                allLinks = links
                rebuildCalendarSnapshot()
            }
        } catch {
            guard !Task.isCancelled, reloadGeneration == generation else { return }
            errorMessage = error.localizedDescription
        }

        if reloadGeneration == generation {
            isLoadingFollowUps = false
        }
    }

    // MARK: - Follow-up Mutations

    func completeFollowUps(_ entries: [InboxEntry]) async {
        let ids = entries.map(\.id)
        guard !ids.isEmpty else { return }
        let restorePoints = entries.compactMap { entry in
            entry.dueAt.map { FollowUpRestorePoint(id: entry.id, dueAt: $0) }
        }
        do {
            try await repository.completeFollowUps(ids)
            errorMessage = nil
            let label = ids.count == 1 ? "Completed follow-up" : "Completed \(ids.count) follow-ups"
            onToast?(label, restorePoints.isEmpty ? nil : .rescheduleFollowUps(restorePoints))
            onLocalEdit?()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func snoozeFollowUps(_ entries: [InboxEntry], preset: FollowUpSnoozePreset) async {
        let openEntries = entries.filter { $0.dueAt != nil && !$0.done }
        guard !openEntries.isEmpty else { return }
        let ids = openEntries.map(\.id)
        let restorePoints = openEntries.compactMap { entry in
            entry.dueAt.map { FollowUpRestorePoint(id: entry.id, dueAt: $0) }
        }
        let dueAt = preset.targetDueAt()
        do {
            try await repository.scheduleFollowUps(ids, dueAt: dueAt)
            errorMessage = nil
            let label = ids.count == 1 ? "Snoozed follow-up" : "Snoozed \(ids.count) follow-ups"
            onToast?(label, restorePoints.isEmpty ? nil : .rescheduleFollowUps(restorePoints))
            onLocalEdit?()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func scheduleFollowUp(_ id: Int64, dueAt: Double) async {
        do {
            try await repository.scheduleFollowUp(id, dueAt: dueAt)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Lazy EventKit & Calendar Agenda

    /// Defers `EKEventStore` creation and event loading until the Calendar view appears.
    func activateCalendar() async {
        isCalendarActivated = true
        let client = ensureEventKitClient()
        client.startObservingChanges { [weak self] in
            self?.reloadCalendarEvents()
        }
        await reloadCalendarLinks()
        reloadCalendarEvents()
    }

    func reloadCalendarLinks() async {
        do {
            allLinks = try await repository.allCalendarLinks()
            rebuildCalendarSnapshot()
        } catch {
            calendarErrorMessage = error.localizedDescription
        }
    }

    func reloadCalendarEvents() {
        let client = ensureEventKitClient()
        permissionStatus = client.authorizationStatus()
        guard calendarPreferences.enabled && permissionStatus.canReadEvents else {
            calendars = []
            rawEvents = []
            rebuildCalendarSnapshot()
            return
        }

        isLoadingEvents = true
        let window = CalendarAgendaBuilder.window(for: calendarPreferences.timeRange)
        let fetched = client.fetchCalendarsAndEvents(window: window)
        calendars = fetched.calendars
        rawEvents = fetched.events
        isLoadingEvents = false
        rebuildCalendarSnapshot()
    }

    func connectCalendar() {
        guard !isRequestingCalendarAccess else { return }
        let client = ensureEventKitClient()
        calendarErrorMessage = nil
        let status = client.authorizationStatus()
        if status.canReadEvents {
            permissionStatus = status
            calendarPreferences.enabled = true
            reloadCalendarEvents()
            return
        }
        if status == .denied || status == .restricted {
            permissionStatus = status
            client.openSystemSettings()
            return
        }
        isRequestingCalendarAccess = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                _ = try await client.requestFullAccess()
                self.isRequestingCalendarAccess = false
                self.permissionStatus = client.authorizationStatus()
                if self.permissionStatus.canReadEvents {
                    self.calendarPreferences.enabled = true
                    self.reloadCalendarEvents()
                } else {
                    self.calendarErrorMessage = "Calendar access was not granted."
                }
            } catch {
                self.isRequestingCalendarAccess = false
                self.calendarErrorMessage = error.localizedDescription
            }
        }
    }

    func disconnectCalendar() {
        calendarPreferences.enabled = false
        calendars = []
        rawEvents = []
        rebuildCalendarSnapshot()
    }

    func defaultWritableCalendarID() -> String {
        let client = ensureEventKitClient()
        return client.defaultWritableCalendarID(fallbackCalendars: writableCalendars)
    }

    func createEvent(draft: CalendarEventDraft) throws -> CalendarEventRecord {
        let client = ensureEventKitClient()
        let created = try client.createEvent(draft: draft)
        reloadCalendarEvents()
        return created
    }

    func fetchUpcomingEventsForPicker() -> [CalendarEventRecord] {
        let client = ensureEventKitClient()
        permissionStatus = client.authorizationStatus()
        let window = CalendarAgendaBuilder.window(for: .next30Days)
        return client.fetchUpcomingEvents(window: window)
    }

    func linkedObservations(for eventKey: CalendarEventLinkKey) async -> [InboxEntry] {
        (try? await repository.linkedObservations(for: eventKey)) ?? []
    }

    func linkCalendarEvent(
        _ event: CalendarEventRecord,
        to observationID: Int64,
        alsoScheduleFollowUp: Bool = false
    ) async {
        do {
            try await repository.linkCalendarEvent(event, to: observationID, alsoScheduleFollowUp: alsoScheduleFollowUp)
            await reloadCalendarLinks()
        } catch {
            calendarErrorMessage = error.localizedDescription
        }
    }

    func calendarLinks(forObservationID observationID: Int64) async -> [CalendarEventLink] {
        (try? await repository.calendarLinks(forObservationID: observationID)) ?? []
    }

    func unlinkCalendarEvent(_ key: CalendarEventLinkKey, from observationID: Int64) async {
        do {
            try await repository.unlinkCalendarEvent(key, from: observationID)
            await reloadCalendarLinks()
        } catch {
            calendarErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Private Helpers

    private func ensureEventKitClient() -> any CalendarEventKitProviding {
        if let eventKitClient {
            return eventKitClient
        }
        let client = eventKitFactory()
        eventKitClient = client
        return client
    }

    private func subscribeToChangeBus() {
        let stream = changeBus.events(matching: [.followUps, .people, .inbox])
        busTask = Task { @MainActor [weak self] in
            for await _ in stream {
                guard let self, !Task.isCancelled else { break }
                self.needsReload = true
                if self.isActive {
                    self.scheduleReload()
                }
            }
        }
    }

    private func persistSortPreferences() {
        guard let defaults else { return }
        AlertListSortPreferences(groupOrder: presentation.order, sortOrder: sortOrder)
            .saveToday(to: defaults)
    }

    private func rebuildCalendarSnapshot() {
        snapshot = CalendarAgendaBuilder.build(
            events: isCalendarConnected ? rawEvents : [],
            followUps: followUps.map(\.primary),
            preferences: calendarPreferences
        )
    }
}
