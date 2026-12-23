#if os(macOS)
import AppKit
import Foundation
import NotifdexCore
import NotifdexMac
import SwiftUI

@MainActor
final class CalendarWorkspaceModel: ObservableObject {
    @Published var preferences: CalendarAgendaPreferences {
        didSet {
            preferences.save(to: defaults)
            rebuildSnapshot()
        }
    }
    @Published private(set) var permissionStatus: CalendarPermissionStatus
    @Published private(set) var calendars: [CalendarSourceSummary] = []
    @Published private(set) var rawEvents: [CalendarEventRecord] = []
    @Published private(set) var followUps: [InboxEntry] = []
    @Published private(set) var allLinks: [CalendarEventLink] = []
    @Published private(set) var linkedAlertsForSelectedEvent: [InboxEntry] = []
    @Published private(set) var people: [PersonRecord] = []
    @Published private(set) var identitiesByPerson: [String: [PersonIdentity]] = [:]
    @Published private(set) var snapshot: CalendarAgendaSnapshot
    @Published var searchText = "" {
        didSet { rebuildSnapshot() }
    }
    @Published var displayedMonth: Date
    @Published var selectedDate: Date
    @Published var selectedEventID: String? {
        didSet { loadLinkedAlertsForSelectedEvent() }
    }
    @Published var showingCalendarFilterPopover = false
    @Published var showingNewEventSheet = false
    @Published private(set) var isLoading = false
    @Published private(set) var isRequestingAccess = false
    @Published var errorMessage: String?
    @Published private(set) var lastRefreshedAt: Date?

    let provider: CalendarDataProviding
    private let worker: CaptureWorker
    private let defaults: UserDefaults
    private let onLocalChange: (() -> Void)?
    private var hasActivated = false
    private var refreshGeneration = 0

    init(
        worker: CaptureWorker,
        provider: CalendarDataProviding = EventKitCalendarProvider(),
        defaults: UserDefaults = .standard,
        onLocalChange: (() -> Void)? = nil
    ) {
        self.worker = worker
        self.provider = provider
        self.defaults = defaults
        self.onLocalChange = onLocalChange
        let loadedPrefs = CalendarAgendaPreferences.load(from: defaults)
        let todayStart = Calendar.current.startOfDay(for: Date())
        self.displayedMonth = todayStart
        self.selectedDate = todayStart
        self.preferences = loadedPrefs
        self.permissionStatus = provider.authorizationStatus()
        self.snapshot = CalendarAgendaBuilder.build(
            events: [],
            followUps: [],
            preferences: loadedPrefs
        )
    }

    deinit {
        provider.stopObservingChanges()
    }

    var isConnected: Bool {
        preferences.enabled && permissionStatus.canReadEvents
    }

    var groupedCalendars: [CalendarSourceGroup] {
        CalendarAgendaBuilder.groupedCalendars(calendars)
    }

    var writableCalendars: [CalendarSourceSummary] {
        calendars.filter(\.allowsContentModifications)
    }

    var activeCalendarCount: Int {
        calendars.filter { !preferences.excludedCalendarIDs.contains($0.id) }.count
    }

    var linkCountByEventKey: [CalendarEventLinkKey: Int] {
        var counts: [CalendarEventLinkKey: Int] = [:]
        for link in allLinks {
            counts[link.key, default: 0] += 1
        }
        return counts
    }

    var selectedEvent: CalendarEventRecord? {
        guard let selectedEventID else { return nil }
        for section in snapshot.daySections {
            if let match = section.allDayEvents.first(where: { $0.id == selectedEventID }) {
                return match
            }
            for item in section.items {
                if case .event(let record) = item, record.id == selectedEventID {
                    return record
                }
            }
        }
        return nil
    }

    var matchedPeopleForSelectedEvent: [PersonRecord] {
        guard let selectedEvent else { return [] }
        return CalendarAgendaBuilder.matchedPeople(
            for: selectedEvent,
            people: people,
            identitiesByPerson: identitiesByPerson
        )
    }

    var isSelectedToday: Bool {
        Calendar.current.isDateInToday(selectedDate)
    }

    var monthGridDays: [CalendarMonthGridDay] {
        CalendarAgendaBuilder.monthGridDays(for: displayedMonth)
    }

    var weekdaySymbols: [String] {
        let cal = Calendar.current
        let symbols = cal.veryShortWeekdaySymbols
        let first = max(0, cal.firstWeekday - 1)
        return Array(symbols[first...]) + Array(symbols[..<first])
    }

    /// Days in the visible month grid that have at least one visible calendar event.
    var eventDayStarts: Set<Date> {
        guard isConnected else { return [] }
        let cal = Calendar.current
        var days: Set<Date> = []
        for event in rawEvents {
            if preferences.excludedCalendarIDs.contains(event.calendarID) { continue }
            if !preferences.showDeclinedEvents && event.participationStatus == .declined { continue }
            days.insert(cal.startOfDay(for: event.startDate))
        }
        return days
    }

    /// Days in the visible month grid that have at least one open follow-up.
    var followUpDayStarts: Set<Date> {
        guard preferences.showFollowUps else { return [] }
        let cal = Calendar.current
        var days: Set<Date> = []
        for entry in followUps where !entry.done {
            guard let dueAt = entry.dueAt else { continue }
            days.insert(cal.startOfDay(for: Date(timeIntervalSince1970: dueAt)))
        }
        return days
    }

    var selectedDayHasItems: Bool {
        let cal = Calendar.current
        return snapshot.daySections.contains { cal.isDate($0.dayStart, inSameDayAs: selectedDate) }
    }

    var defaultNewEventStartDate: Date {
        let cal = Calendar.current
        if cal.isDateInToday(selectedDate) {
            return CalendarEventDraft.nextRoundedHour(from: Date(), calendar: cal)
        }
        return cal.date(bySettingHour: 9, minute: 0, second: 0, of: selectedDate) ?? selectedDate
    }

    var activeRangeSummary: String {
        let cal = Calendar.current
        let start = snapshot.windowStart
        let lastDay = cal.date(byAdding: .day, value: -1, to: snapshot.windowEnd) ?? start
        let rangeText: String
        if cal.isDate(start, inSameDayAs: lastDay) {
            rangeText = start.formatted(.dateTime.month(.abbreviated).day())
        } else {
            rangeText = "\(start.formatted(.dateTime.month(.abbreviated).day())) – \(lastDay.formatted(.dateTime.month(.abbreviated).day()))"
        }
        let eventCount = snapshot.visibleEventCount
        let followUpCount = snapshot.visibleFollowUpCount
        var parts = [rangeText]
        if isConnected {
            parts.append("\(eventCount) \(eventCount == 1 ? "event" : "events")")
        }
        if preferences.showFollowUps {
            parts.append("\(followUpCount) \(followUpCount == 1 ? "follow-up" : "follow-ups")")
        }
        return parts.joined(separator: " · ")
    }

    func selectDate(_ day: Date, ready: Bool) {
        let cal = Calendar.current
        let normalized = cal.startOfDay(for: day)
        selectedDate = normalized
        if !cal.isDate(normalized, equalTo: displayedMonth, toGranularity: .month) {
            displayedMonth = normalized
        }
        refresh(ready: ready)
    }

    func shiftMonth(by months: Int, ready: Bool) {
        let cal = Calendar.current
        guard let next = cal.date(byAdding: .month, value: months, to: displayedMonth) else { return }
        displayedMonth = next
        refresh(ready: ready)
    }

    func jumpToToday(ready: Bool) {
        let today = Calendar.current.startOfDay(for: Date())
        displayedMonth = today
        selectedDate = today
        refresh(ready: ready)
    }

    func activate(ready: Bool) {
        if !hasActivated {
            hasActivated = true
            provider.startObservingChanges { [weak self] in
                Task { @MainActor in
                    self?.refresh(ready: true)
                }
            }
        }
        refresh(ready: ready)
    }

    func refresh(ready: Bool) {
        refreshGeneration += 1
        let gen = refreshGeneration
        errorMessage = nil
        permissionStatus = provider.authorizationStatus()

        if ready {
            loadStoreData(generation: gen)
        }

        guard preferences.enabled && permissionStatus.canReadEvents else {
            calendars = []
            rawEvents = []
            rebuildSnapshot()
            return
        }

        isLoading = true
        let cal = Calendar.current
        let agendaWindow = CalendarAgendaBuilder.window(for: preferences.timeRange, referenceDate: selectedDate, calendar: cal)
        let gridDays = CalendarAgendaBuilder.monthGridDays(for: displayedMonth, calendar: cal)
        let gridStart = gridDays.first?.date ?? agendaWindow.start
        let gridEnd = gridDays.last.flatMap { cal.date(byAdding: .day, value: 1, to: $0.date) } ?? agendaWindow.end
        let fetchStart = min(agendaWindow.start, gridStart)
        let fetchEnd = max(agendaWindow.end, gridEnd)
        let provider = self.provider
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = provider.fetchCalendarsAndEvents(from: fetchStart, to: fetchEnd)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.refreshGeneration == gen else { return }
                self.isLoading = false
                self.permissionStatus = result.permissionStatus
                self.calendars = result.calendars
                self.rawEvents = result.events
                self.lastRefreshedAt = Date()
                self.rebuildSnapshot()
            }
        }
    }

    func connectAppleCalendar(ready: Bool) {
        guard !isRequestingAccess else { return }
        errorMessage = nil
        let current = provider.authorizationStatus()
        if current.canReadEvents {
            preferences.enabled = true
            refresh(ready: ready)
            return
        }
        if current == .denied || current == .restricted {
            permissionStatus = current
            EventKitCalendarProvider.openCalendarPrivacySettings()
            return
        }

        isRequestingAccess = true
        Task { [weak self] in
            guard let self else { return }
            do {
                let updatedStatus = try await self.provider.requestFullAccess()
                self.isRequestingAccess = false
                self.permissionStatus = updatedStatus
                if updatedStatus.canReadEvents {
                    self.preferences.enabled = true
                    self.refresh(ready: ready)
                } else {
                    self.errorMessage = "Calendar access was not granted. You can enable it anytime in System Settings → Privacy & Security → Calendars."
                }
            } catch {
                self.isRequestingAccess = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func disconnectAppleCalendar() {
        preferences.enabled = false
        calendars = []
        rawEvents = []
        selectedEventID = nil
        showingCalendarFilterPopover = false
        rebuildSnapshot()
    }

    func setTimeRange(_ range: CalendarTimeRange, ready: Bool) {
        guard preferences.timeRange != range else { return }
        preferences.timeRange = range
        refresh(ready: ready)
    }

    func toggleCalendarVisibility(_ calendarID: String) {
        if preferences.excludedCalendarIDs.contains(calendarID) {
            preferences.excludedCalendarIDs.remove(calendarID)
        } else {
            preferences.excludedCalendarIDs.insert(calendarID)
        }
    }

    func selectAllCalendars() {
        preferences.excludedCalendarIDs.removeAll()
    }

    func hideAllCalendars() {
        preferences.excludedCalendarIDs = Set(calendars.map(\.id))
    }

    func completeFollowUp(_ entry: InboxEntry, ready: Bool) {
        worker.withStore({ store in
            try store.complete(entry.id)
        }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.onLocalChange?()
                self.refresh(ready: ready)
            case .failure(let error):
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func unlinkAlert(_ alertID: Int64, from event: CalendarEventRecord, ready: Bool) {
        worker.withStore({ store in
            try store.unlinkObservationFromCalendarEvent(observationID: alertID, key: event.linkKey)
        }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.onLocalChange?()
                self.refresh(ready: ready)
            case .failure(let error):
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func handleCreatedEvent(_ created: CalendarEventRecord, ready: Bool) {
        showingNewEventSheet = false
        selectedEventID = created.id
        refresh(ready: ready)
    }

    private func loadStoreData(generation: Int) {
        worker.withStore({ store in
            let entries = try store.collapsedInbox(InboxQuery(scope: .followUps, limit: 200)).map(\.primary)
            let links = try store.allCalendarLinks()
            let allPeople = try store.people()
            let allIdentities = try store.allIdentitiesByPerson()
            return (entries, links, allPeople, allIdentities)
        }) { [weak self] result in
            guard let self, self.refreshGeneration == generation else { return }
            switch result {
            case .success(let payload):
                self.followUps = payload.0
                self.allLinks = payload.1
                self.people = payload.2
                self.identitiesByPerson = payload.3
                self.rebuildSnapshot()
                self.loadLinkedAlertsForSelectedEvent()
            case .failure(let error):
                self.errorMessage = error.localizedDescription
            }
        }
    }

    private func loadLinkedAlertsForSelectedEvent() {
        guard let event = selectedEvent else {
            linkedAlertsForSelectedEvent = []
            return
        }
        let key = event.linkKey
        worker.withStore({ store in
            try store.linkedObservations(for: key)
        }) { [weak self] result in
            guard let self, self.selectedEvent?.linkKey == key else { return }
            if case .success(let entries) = result {
                self.linkedAlertsForSelectedEvent = entries
            }
        }
    }

    private func rebuildSnapshot() {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let activeEvents: [CalendarEventRecord]
        let activeFollowUps: [InboxEntry]
        if query.isEmpty {
            activeEvents = isConnected ? rawEvents : []
            activeFollowUps = followUps
        } else {
            activeEvents = (isConnected ? rawEvents : []).filter { event in
                event.displayTitle.lowercased().contains(query)
                    || event.calendarTitle.lowercased().contains(query)
                    || event.sourceTitle.lowercased().contains(query)
                    || (event.location?.lowercased().contains(query) ?? false)
                    || event.attendees.contains(where: { $0.name.lowercased().contains(query) })
            }
            activeFollowUps = followUps.filter { entry in
                entry.title.lowercased().contains(query)
                    || entry.body.lowercased().contains(query)
                    || entry.app.lowercased().contains(query)
                    || entry.personName.lowercased().contains(query)
            }
        }

        snapshot = CalendarAgendaBuilder.build(
            events: activeEvents,
            followUps: activeFollowUps,
            preferences: preferences,
            referenceDate: Date(),
            anchorDate: selectedDate
        )
        if selectedEventID != nil, selectedEvent == nil {
            self.selectedEventID = nil
        }
    }
}

@MainActor
struct CalendarWorkspaceView: View {
    @ObservedObject var appModel: AppModel
    @StateObject private var model: CalendarWorkspaceModel
    @Environment(\.notifdexAppearanceConfig) private var appearanceConfig
    @Environment(\.colorScheme) private var colorScheme
    let ready: Bool
    let total: Int
    let onOpenAlert: (Int64) -> Void
    let onOpenPerson: (String) -> Void

    init(
        appModel: AppModel,
        worker: CaptureWorker,
        ready: Bool,
        total: Int,
        onOpenAlert: @escaping (Int64) -> Void,
        onOpenPerson: @escaping (String) -> Void
    ) {
        self.appModel = appModel
        self.ready = ready
        self.total = total
        self.onOpenAlert = onOpenAlert
        self.onOpenPerson = onOpenPerson
        _model = StateObject(wrappedValue: CalendarWorkspaceModel(
            worker: worker,
            onLocalChange: { [weak appModel] in
                appModel?.notifyLocalWorkflowChanged()
            }
        ))
    }

    private var themeTokens: ThemeTokens {
        ThemeTokens(theme: appearanceConfig.colorTheme, dark: colorScheme == .dark)
    }

    var body: some View {
        GeometryReader { geometry in
            let isWide = geometry.size.width >= 760
            VStack(alignment: .leading, spacing: 12) {
                headerBar

                if !model.isConnected {
                    connectionCard
                }

                if let error = model.errorMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        Text(error)
                            .font(.callout)
                            .foregroundStyle(.primary)
                        Spacer()
                        Button("Dismiss") { model.errorMessage = nil }
                            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .notifdexSurface(.card)
                }

                if isWide {
                    HStack(alignment: .top, spacing: 14) {
                        VStack(alignment: .leading, spacing: 12) {
                            miniMonthCalendarCard
                            if let nextUp = model.snapshot.nextUp {
                                compactNextUpCard(nextUp)
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(width: 256)

                        if let selected = model.selectedEvent, geometry.size.width >= 1040 {
                            agendaScrollList
                                .frame(minWidth: 300, maxWidth: .infinity)
                            eventDetailPane(selected)
                                .frame(width: min(350, max(280, geometry.size.width * 0.30)))
                        } else if let selected = model.selectedEvent {
                            VStack(alignment: .leading, spacing: 10) {
                                Button {
                                    model.selectedEventID = nil
                                } label: {
                                    Label("Back to agenda", systemImage: "chevron.left")
                                        .font(.callout)
                                }
                                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                                eventDetailPane(selected)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            agendaScrollList
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        miniMonthCalendarCard
                        if let nextUp = model.snapshot.nextUp {
                            nextUpCard(nextUp)
                        }
                        if let selected = model.selectedEvent {
                            Button {
                                model.selectedEventID = nil
                            } label: {
                                Label("Back to agenda", systemImage: "chevron.left")
                                    .font(.callout)
                            }
                            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                            eventDetailPane(selected)
                        } else {
                            agendaScrollList
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .sheet(isPresented: $model.showingNewEventSheet) {
            CalendarEventComposerSheet(
                provider: model.provider,
                calendars: model.writableCalendars,
                initialDraft: CalendarEventDraft(
                    startDate: model.defaultNewEventStartDate,
                    calendarID: model.provider.defaultWritableCalendarID() ?? model.writableCalendars.first?.id ?? ""
                ),
                linkedAlert: nil,
                onCancel: { model.showingNewEventSheet = false },
                onSaved: { created, _ in
                    model.handleCreatedEvent(created, ready: ready)
                }
            )
        }
        .onAppear {
            model.activate(ready: ready)
        }
        .onChange(of: ready) { _, isReady in
            if isReady { model.refresh(ready: true) }
        }
        .onChange(of: total) { _, _ in
            if ready { model.refresh(ready: true) }
        }
        .onChange(of: appModel.syncDataRevision) { _, _ in
            if ready { model.refresh(ready: true) }
        }
    }

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text("Calendar")
                            .font(.title3.weight(.semibold))
                        if model.isConnected {
                            Text("\(model.activeCalendarCount) of \(model.calendars.count) calendars")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(themeTokens.selectionFill))
                        }
                    }
                    if let refreshed = model.lastRefreshedAt, model.isConnected {
                        Text("\(model.activeRangeSummary) · updated \(refreshed, style: .time)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(model.activeRangeSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5, weight: .light))
                        .foregroundStyle(.secondary)
                    TextField("Filter events & follow-ups", text: $model.searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                    if !model.searchText.isEmpty {
                        Button { model.searchText = "" } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 5)
                .frame(minWidth: 140, maxWidth: 210)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(model.searchText.isEmpty ? themeTokens.hairline : themeTokens.hairlineStrong)
                        .frame(height: 0.5)
                }

                if model.isConnected && !model.writableCalendars.isEmpty {
                    Button {
                        model.showingNewEventSheet = true
                    } label: {
                        Label("New Event", systemImage: "plus")
                            .font(.callout)
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                }
            }

            HStack(spacing: 8) {
                Picker("Range", selection: Binding(
                    get: { model.preferences.timeRange },
                    set: { model.setTimeRange($0, ready: ready) }
                )) {
                    ForEach(CalendarTimeRange.allCases) { range in
                        Text(range.displayTitle).tag(range)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()

                Button {
                    model.preferences.showFollowUps.toggle()
                } label: {
                    Label("Follow-ups", systemImage: model.preferences.showFollowUps ? "checkmark.circle.fill" : "circle")
                        .font(.callout)
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: model.preferences.showFollowUps ? .prominent : .subtle))
                .help("Show or hide Notifdex follow-ups in the agenda")

                if model.isConnected {
                    Button {
                        model.showingCalendarFilterPopover.toggle()
                    } label: {
                        Label("Calendars", systemImage: "line.3.horizontal.decrease.circle")
                            .font(.callout)
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                    .popover(isPresented: $model.showingCalendarFilterPopover, arrowEdge: .bottom) {
                        calendarsFilterPopover
                    }
                }

                Spacer(minLength: 4)

                Button {
                    EventKitCalendarProvider.openAppleCalendarApp()
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                        .font(.system(size: 12.5))
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                .help("Open Apple Calendar")
                .accessibilityLabel("Open Apple Calendar")

                Button {
                    model.refresh(ready: ready)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12.5))
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                .disabled(model.isLoading)
                .help("Refresh calendar and follow-ups")
                .accessibilityLabel("Refresh calendar")
            }
        }
    }

    private var miniMonthCalendarCard: some View {
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: Date())
        let eventDays = model.eventDayStarts
        let followUpDays = model.followUpDayStarts
        let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 7)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(model.displayedMonth, format: .dateTime.month(.wide).year())
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button {
                    model.shiftMonth(by: -1, ready: ready)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Previous month")

                Button("Today") {
                    model.jumpToToday(ready: ready)
                }
                .buttonStyle(.plain)
                .font(.caption.weight(.medium))
                .foregroundStyle(model.isSelectedToday ? Color.secondary : themeTokens.accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Capsule().fill(themeTokens.selectionFill.opacity(0.6)))
                .help("Jump to today")

                Button {
                    model.shiftMonth(by: 1, ready: ready)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Next month")
            }

            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(Array(model.weekdaySymbols.enumerated()), id: \.offset) { _, symbol in
                    Text(symbol)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }

                ForEach(model.monthGridDays) { cell in
                    let isSelected = cal.isDate(cell.date, inSameDayAs: model.selectedDate)
                    let isToday = cal.isDate(cell.date, inSameDayAs: todayStart)
                    let hasEvent = eventDays.contains(cell.date)
                    let hasFollowUp = followUpDays.contains(cell.date)

                    Button {
                        model.selectDate(cell.date, ready: ready)
                    } label: {
                        VStack(spacing: 2) {
                            Text(cell.date, format: .dateTime.day())
                                .font(.system(size: 12, weight: (isSelected || isToday) ? .semibold : .regular).monospacedDigit())
                                .foregroundStyle(
                                    isSelected
                                        ? Color.white
                                        : (isToday
                                            ? themeTokens.accent
                                            : (cell.isInDisplayedMonth ? Color.primary : Color.secondary.opacity(0.45)))
                                )
                            HStack(spacing: 2.5) {
                                if hasEvent {
                                    Circle()
                                        .fill(isSelected ? Color.white.opacity(0.9) : themeTokens.accent)
                                        .frame(width: 3.5, height: 3.5)
                                }
                                if hasFollowUp {
                                    Circle()
                                        .fill(isSelected ? Color.white.opacity(0.75) : Color.orange)
                                        .frame(width: 3.5, height: 3.5)
                                }
                                if !hasEvent && !hasFollowUp {
                                    Color.clear.frame(width: 3.5, height: 3.5)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(isSelected ? themeTokens.accent : (isToday ? themeTokens.selectionFill : Color.clear))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(isToday && !isSelected ? themeTokens.accent.opacity(0.55) : Color.clear, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(12)
        .notifdexSurface(.card)
    }

    @ViewBuilder
    private func compactNextUpCard(_ nextUp: CalendarAgendaNextUp) -> some View {
        if let event = nextUp.event {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color(hex: event.colorHex))
                        .frame(width: 7, height: 7)
                    Text(nextUp.state == .inProgress ? "IN PROGRESS" : "UP NEXT")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(nextUp.state == .inProgress ? Color.red : themeTokens.accent)
                    Spacer()
                    Text(event.startDate, style: .time)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Text(event.displayTitle)
                    .font(.callout.weight(.semibold))
                    .lineLimit(2)

                Text("\(event.startDate, style: .time) – \(event.endDate, style: .time) · \(event.calendarTitle)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                HStack(spacing: 8) {
                    if let meetingURL = event.meetingURL {
                        Button {
                            NSWorkspace.shared.open(meetingURL)
                        } label: {
                            Label("Join", systemImage: "video.fill")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                    }
                    Button("Details") {
                        model.selectedEventID = event.id
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                    Spacer()
                }
            }
            .padding(12)
            .notifdexSurface(.card)
        } else if let followUp = nextUp.followUp {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "bell.badge.fill")
                        .font(.caption)
                        .foregroundStyle(themeTokens.accent)
                    Text("NEXT FOLLOW-UP")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(themeTokens.accent)
                    Spacer()
                }
                Text(followUp.title.isEmpty ? followUp.body : followUp.title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(2)
                HStack {
                    if let dueAt = followUp.dueAt {
                        Text("\(Date(timeIntervalSince1970: dueAt), style: .time) · \(followUp.app)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Open") {
                        onOpenAlert(followUp.id)
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                }
            }
            .padding(12)
            .notifdexSurface(.card)
        }
    }

    private var calendarsFilterPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Calendars")
                    .font(.headline)
                Spacer()
                Button("All") { model.selectAllCalendars() }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(themeTokens.accent)
                Text("·").foregroundStyle(.secondary)
                Button("None") { model.hideAllCalendars() }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            if model.groupedCalendars.isEmpty {
                Text("No calendars found in Apple Calendar.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(model.groupedCalendars) { group in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(group.sourceTitle)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .textCase(.uppercase)
                                ForEach(group.calendars) { cal in
                                    let isVisible = !model.preferences.excludedCalendarIDs.contains(cal.id)
                                    Button {
                                        model.toggleCalendarVisibility(cal.id)
                                    } label: {
                                        HStack(spacing: 8) {
                                            Image(systemName: isVisible ? "checkmark.square.fill" : "square")
                                                .foregroundStyle(isVisible ? Color(hex: cal.colorHex) : Color.secondary)
                                                .font(.system(size: 13))
                                            Circle()
                                                .fill(Color(hex: cal.colorHex))
                                                .frame(width: 8, height: 8)
                                            Text(cal.title)
                                                .font(.callout)
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Spacer()
                                            if !cal.allowsContentModifications {
                                                Text("Read-only")
                                                    .font(.caption2)
                                                    .foregroundStyle(.tertiary)
                                            }
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: 240)
            }

            Divider()

            Toggle("Show declined events", isOn: $model.preferences.showDeclinedEvents)
                .toggleStyle(.checkbox)
                .font(.callout)

            Divider()

            HStack {
                Button("Disconnect Apple Calendar") {
                    model.disconnectAppleCalendar()
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(14)
        .frame(width: 290)
    }

    private var connectionCard: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: model.permissionStatus == .denied || model.permissionStatus == .restricted
                  ? "calendar.badge.exclamationmark"
                  : "calendar.badge.plus")
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(themeTokens.accent)
                .frame(width: 34)

            VStack(alignment: .leading, spacing: 4) {
                if model.permissionStatus == .denied || model.permissionStatus == .restricted {
                    Text("Apple Calendar access is turned off")
                        .font(.headline)
                    Text("Enable Calendar access for Notifdex in System Settings → Privacy & Security → Calendars to sync your iCloud, Google, and Outlook events alongside follow-ups.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Connect Apple Calendar")
                        .font(.headline)
                    Text("Sync iCloud, Google Calendar, and Outlook events already configured on your Mac. Calendar data stays strictly on-device.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            if model.permissionStatus == .denied || model.permissionStatus == .restricted {
                VStack(alignment: .trailing, spacing: 6) {
                    Button("Open Privacy Settings") {
                        EventKitCalendarProvider.openCalendarPrivacySettings()
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                    Button("Check Again") {
                        model.connectAppleCalendar(ready: ready)
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                }
            } else {
                Button(model.isRequestingAccess ? "Connecting…" : "Connect Calendar") {
                    model.connectAppleCalendar(ready: ready)
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                .disabled(model.isRequestingAccess)
            }
        }
        .padding(14)
        .notifdexSurface(.card)
    }

    @ViewBuilder
    private func nextUpCard(_ nextUp: CalendarAgendaNextUp) -> some View {
        if let event = nextUp.event {
            let linkedCount = model.linkCountByEventKey[event.linkKey] ?? 0
            HStack(alignment: .center, spacing: 12) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(hex: event.colorHex))
                    .frame(width: 4, height: 38)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(nextUp.state == .inProgress ? "IN PROGRESS" : "UP NEXT")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(nextUp.state == .inProgress ? Color.red : themeTokens.accent)
                        Text("·")
                            .foregroundStyle(.secondary)
                        Text("\(event.startDate, style: .time) – \(event.endDate, style: .time)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text("· \(event.calendarTitle)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if linkedCount > 0 {
                            Text("· \(linkedCount) linked \(linkedCount == 1 ? "alert" : "alerts")")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(themeTokens.accent)
                        }
                    }
                    Text(event.displayTitle)
                        .font(.headline)
                        .lineLimit(1)
                    if let location = event.location {
                        Text(location)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                if let meetingURL = event.meetingURL {
                    Button {
                        NSWorkspace.shared.open(meetingURL)
                    } label: {
                        Label("Join", systemImage: "video.fill")
                            .font(.callout.weight(.medium))
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                }

                Button("Details") {
                    model.selectedEventID = event.id
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .notifdexSurface(.card)
        } else if let followUp = nextUp.followUp {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "bell.badge.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(themeTokens.accent)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("NEXT FOLLOW-UP")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(themeTokens.accent)
                        if let dueAt = followUp.dueAt {
                            Text("· \(Date(timeIntervalSince1970: dueAt), style: .time)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Text("· \(followUp.app)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(followUp.title.isEmpty ? followUp.body : followUp.title)
                        .font(.headline)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Button("Open Alert") {
                    onOpenAlert(followUp.id)
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .notifdexSurface(.card)
        }
    }

    private var agendaScrollList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if !model.isSelectedToday {
                    HStack(spacing: 8) {
                        Image(systemName: "calendar")
                            .font(.caption)
                            .foregroundStyle(themeTokens.accent)
                        Text("Starting \(model.selectedDate, format: .dateTime.weekday(.wide).month(.abbreviated).day())")
                            .font(.callout.weight(.medium))
                        Spacer()
                        Button("Back to Today") {
                            model.jumpToToday(ready: ready)
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(themeTokens.selectionFill.opacity(0.55))
                    )
                }

                if model.isSelectedToday && !model.snapshot.overdueFollowUps.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                            Text("Overdue Follow-ups")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.orange)
                            Text("\(model.snapshot.overdueFollowUps.count)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        ForEach(model.snapshot.overdueFollowUps) { entry in
                            followUpRow(entry, isOverdue: true)
                        }
                    }
                }

                if !model.selectedDayHasItems && model.searchText.isEmpty {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.isSelectedToday
                                 ? "Nothing scheduled today"
                                 : "Open day · \(model.selectedDate.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))")
                                .font(.callout.weight(.medium))
                            Text("No calendar events or follow-ups on this date.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if model.isConnected && !model.writableCalendars.isEmpty {
                            Button {
                                model.showingNewEventSheet = true
                            } label: {
                                Label("New Event", systemImage: "plus")
                                    .font(.caption.weight(.medium))
                            }
                            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(themeTokens.hairline, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    )
                }

                if model.snapshot.daySections.isEmpty && (!model.isSelectedToday || model.snapshot.overdueFollowUps.isEmpty) {
                    if !model.searchText.isEmpty || !model.isConnected {
                        emptyAgendaView
                    }
                } else {
                    ForEach(model.snapshot.daySections) { section in
                        VStack(alignment: .leading, spacing: 6) {
                            dayHeader(section)
                            if !section.allDayEvents.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(section.allDayEvents) { event in
                                        allDayEventRow(event)
                                    }
                                }
                            }
                            ForEach(section.items) { item in
                                switch item {
                                case .event(let event):
                                    eventRow(event)
                                case .followUp(let entry):
                                    followUpRow(entry, isOverdue: false)
                                }
                            }
                        }
                        .id(section.id)
                    }
                }
            }
            .padding(14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .notifdexSurface(.inboxList)
    }

    private var emptyAgendaView: some View {
        VStack(spacing: 8) {
            Image(systemName: "calendar")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.secondary)
            Text(model.searchText.isEmpty ? "Nothing scheduled in this range" : "No matching events or follow-ups")
                .font(.headline)
            Text(model.isConnected
                 ? "No calendar events or open follow-ups match the current range and filters."
                 : "Connect Apple Calendar above or schedule a follow-up from Inbox to populate your agenda.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
    }

    private func dayHeader(_ section: CalendarAgendaDaySection) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if section.isToday {
                Text("Today")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(themeTokens.accent)
                Text(section.dayStart, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if section.isTomorrow {
                Text("Tomorrow")
                    .font(.subheadline.weight(.semibold))
                Text(section.dayStart, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(section.dayStart, format: .dateTime.weekday(.wide).month(.abbreviated).day())
                    .font(.subheadline.weight(.semibold))
            }
            Spacer()
            Text("\(section.totalCount)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.top, 2)
    }

    private func allDayEventRow(_ event: CalendarEventRecord) -> some View {
        let selected = model.selectedEventID == event.id
        let linkedCount = model.linkCountByEventKey[event.linkKey] ?? 0
        return Button {
            model.selectedEventID = event.id
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(Color(hex: event.colorHex))
                    .frame(width: 7, height: 7)
                Text("All day")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(event.displayTitle)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer()
                if linkedCount > 0 {
                    Label("\(linkedCount)", systemImage: "link")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(themeTokens.accent)
                }
                Text(event.calendarTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(selected ? themeTokens.selectionFill : Color(hex: event.colorHex).opacity(0.10))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func eventRow(_ event: CalendarEventRecord) -> some View {
        let selected = model.selectedEventID == event.id
        let linkedCount = model.linkCountByEventKey[event.linkKey] ?? 0
        return Button {
            model.selectedEventID = event.id
        } label: {
            HStack(alignment: .center, spacing: 10) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(hex: event.colorHex))
                    .frame(width: 3.5, height: 34)

                VStack(alignment: .leading, spacing: 2) {
                    Text(event.startDate, style: .time)
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(.primary)
                    Text(event.endDate, style: .time)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .frame(width: 64, alignment: .leading)

                VStack(alignment: .leading, spacing: 2) {
                    Text(event.displayTitle)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                        .strikethrough(event.participationStatus == .declined)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text("\(event.calendarTitle) · \(event.sourceTitle)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if let location = event.location {
                            Text("· \(location)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 6)

                if linkedCount > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "link")
                            .font(.caption2)
                        Text("\(linkedCount)")
                            .font(.caption2.monospacedDigit().weight(.medium))
                    }
                    .foregroundStyle(themeTokens.accent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(themeTokens.selectionFill))
                    .help("\(linkedCount) linked Notifdex \(linkedCount == 1 ? "alert" : "alerts")")
                }

                if let meetingURL = event.meetingURL {
                    Button {
                        NSWorkspace.shared.open(meetingURL)
                    } label: {
                        Image(systemName: "video.fill")
                            .font(.caption)
                            .foregroundStyle(themeTokens.accent)
                            .padding(5)
                    }
                    .buttonStyle(.plain)
                    .help("Join meeting")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? themeTokens.selectionFill : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(selected ? themeTokens.accent.opacity(0.45) : themeTokens.hairline, lineWidth: selected ? 1 : 0.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func followUpRow(_ entry: InboxEntry, isOverdue: Bool) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Button {
                model.completeFollowUp(entry, ready: ready)
            } label: {
                Image(systemName: "circle")
                    .font(.system(size: 14, weight: .light))
                    .foregroundStyle(isOverdue ? Color.orange : themeTokens.accent)
            }
            .buttonStyle(.plain)
            .help("Mark follow-up done")

            Button {
                onOpenAlert(entry.id)
            } label: {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        if let dueAt = entry.dueAt {
                            let dueDate = Date(timeIntervalSince1970: dueAt)
                            if isOverdue {
                                Text(dueDate, format: .dateTime.month(.abbreviated).day())
                                    .font(.caption.monospacedDigit().weight(.medium))
                                    .foregroundStyle(.orange)
                            } else {
                                Text(dueDate, style: .time)
                                    .font(.caption.monospacedDigit().weight(.medium))
                                    .foregroundStyle(.primary)
                            }
                        }
                        Text("Follow-up")
                            .font(.caption2)
                            .foregroundStyle(isOverdue ? .orange : themeTokens.accent)
                    }
                    .frame(width: 64, alignment: .leading)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title.isEmpty ? entry.body : entry.title)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            Text(entry.app)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if !entry.personName.isEmpty {
                                Text("· \(entry.personName)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            if !entry.body.isEmpty && !entry.title.isEmpty {
                                Text("· \(entry.body)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }

                    Spacer(minLength: 6)

                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isOverdue ? Color.orange.opacity(0.06) : themeTokens.selectionFill.opacity(0.45))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isOverdue ? Color.orange.opacity(0.35) : themeTokens.hairline, lineWidth: 0.5)
        )
    }

    private func eventDetailPane(_ event: CalendarEventRecord) -> some View {
        let matchedPeople = model.matchedPeopleForSelectedEvent
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 8) {
                    Circle()
                        .fill(Color(hex: event.colorHex))
                        .frame(width: 10, height: 10)
                        .padding(.top, 5)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(event.displayTitle)
                            .font(.headline)
                            .textSelection(.enabled)
                        Text("\(event.calendarTitle) · \(event.sourceTitle)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        model.selectedEventID = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(4)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close event details")
                }

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Label {
                        if event.isAllDay {
                            Text("\(event.startDate, format: .dateTime.weekday(.wide).month().day()) · All day")
                        } else {
                            Text("\(event.startDate, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day()) · \(event.startDate, style: .time) – \(event.endDate, style: .time)")
                        }
                    } icon: {
                        Image(systemName: "clock")
                            .foregroundStyle(.secondary)
                    }
                    .font(.callout)

                    if let location = event.location {
                        Label(location, systemImage: "mappin.and.ellipse")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }

                HStack(spacing: 8) {
                    if let meetingURL = event.meetingURL {
                        Button {
                            NSWorkspace.shared.open(meetingURL)
                        } label: {
                            Label("Join Meeting", systemImage: "video.fill")
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                    }
                    Button {
                        EventKitCalendarProvider.openAppleCalendarApp()
                    } label: {
                        Label("Open in Calendar", systemImage: "calendar")
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                }

                if !model.linkedAlertsForSelectedEvent.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Linked Alerts & Follow-ups (\(model.linkedAlertsForSelectedEvent.count))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)
                        ForEach(model.linkedAlertsForSelectedEvent) { linked in
                            HStack(spacing: 8) {
                                Button {
                                    onOpenAlert(linked.id)
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(linked.title.isEmpty ? linked.body : linked.title)
                                            .font(.callout.weight(.medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text("\(linked.app)\(linked.personName.isEmpty ? "" : " · \(linked.personName)")")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    model.unlinkAlert(linked.id, from: event, ready: ready)
                                } label: {
                                    Image(systemName: "xmark.circle")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("Unlink alert from this event")
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(themeTokens.selectionFill.opacity(0.6))
                            )
                        }
                    }
                }

                if !matchedPeople.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("People in Notifdex")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)
                        HStack(spacing: 6) {
                            ForEach(matchedPeople) { person in
                                Button {
                                    onOpenPerson(person.id)
                                } label: {
                                    Label(person.name, systemImage: "person.fill")
                                        .font(.caption.weight(.medium))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(Capsule().fill(themeTokens.selectionFill))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                if !event.attendees.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Attendees (\(event.attendees.count))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)
                        ForEach(event.attendees.prefix(12)) { attendee in
                            HStack(spacing: 6) {
                                Image(systemName: attendeeSymbol(for: attendee.status))
                                    .font(.caption)
                                    .foregroundStyle(attendeeColor(for: attendee.status))
                                Text(attendee.name)
                                    .font(.callout)
                                    .lineLimit(1)
                                if attendee.isCurrentUser {
                                    Text("(You)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                        }
                        if event.attendees.count > 12 {
                            Text("+\(event.attendees.count - 12) more attendees")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if let notes = event.notes {
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Notes")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)
                        Text(notes)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(16)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .notifdexSurface(.card)
    }

    private func attendeeSymbol(for status: CalendarParticipationStatus) -> String {
        switch status {
        case .accepted: "checkmark.circle.fill"
        case .declined: "xmark.circle.fill"
        case .tentative: "questionmark.circle.fill"
        case .pending, .unknown: "circle"
        }
    }

    private func attendeeColor(for status: CalendarParticipationStatus) -> Color {
        switch status {
        case .accepted: .green
        case .declined: .red
        case .tentative: .orange
        case .pending, .unknown: .secondary
        }
    }
}

// MARK: - Reusable Calendar Event Composer Sheet (macOS)

@MainActor
final class CalendarComposerModel: ObservableObject {
    @Published var draft: CalendarEventDraft
    @Published var calendars: [CalendarSourceSummary]
    @Published var permissionStatus: CalendarPermissionStatus
    @Published var isBusy = false
    @Published var errorMessage: String?

    private let provider: CalendarDataProviding

    init(
        provider: CalendarDataProviding,
        calendars: [CalendarSourceSummary],
        initialDraft: CalendarEventDraft
    ) {
        self.provider = provider
        self.calendars = calendars
        self.draft = initialDraft
        self.permissionStatus = provider.authorizationStatus()
    }

    func ensureCalendarsLoaded() {
        permissionStatus = provider.authorizationStatus()
        guard permissionStatus.canReadEvents else { return }
        if calendars.isEmpty {
            let window = CalendarAgendaBuilder.window(for: .today)
            let result = provider.fetchCalendarsAndEvents(from: window.start, to: window.end)
            calendars = result.calendars.filter(\.allowsContentModifications)
        }
        if draft.calendarID.isEmpty {
            draft.calendarID = provider.defaultWritableCalendarID() ?? calendars.first?.id ?? ""
        }
    }

    func requestAccess() {
        guard !isBusy else { return }
        if permissionStatus == .denied || permissionStatus == .restricted {
            EventKitCalendarProvider.openCalendarPrivacySettings()
            return
        }
        isBusy = true
        errorMessage = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                let status = try await self.provider.requestFullAccess()
                self.isBusy = false
                self.permissionStatus = status
                if status.canReadEvents {
                    self.ensureCalendarsLoaded()
                } else {
                    self.errorMessage = "Calendar access was not granted."
                }
            } catch {
                self.isBusy = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func save(completion: @escaping (CalendarEventRecord, Bool) -> Void) {
        errorMessage = nil
        do {
            let created = try provider.createEvent(draft: draft)
            completion(created, draft.alsoScheduleFollowUp)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

@MainActor
struct CalendarEventComposerSheet: View {
    @StateObject private var model: CalendarComposerModel
    let linkedAlert: InboxEntry?
    let onCancel: () -> Void
    let onSaved: (CalendarEventRecord, Bool) -> Void

    init(
        provider: CalendarDataProviding = EventKitCalendarProvider(),
        calendars: [CalendarSourceSummary] = [],
        initialDraft: CalendarEventDraft,
        linkedAlert: InboxEntry?,
        onCancel: @escaping () -> Void,
        onSaved: @escaping (CalendarEventRecord, Bool) -> Void
    ) {
        _model = StateObject(wrappedValue: CalendarComposerModel(
            provider: provider,
            calendars: calendars,
            initialDraft: initialDraft
        ))
        self.linkedAlert = linkedAlert
        self.onCancel = onCancel
        self.onSaved = onSaved
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(linkedAlert == nil ? "New Calendar Event" : "Schedule Calendar Event")
                .font(.headline)

            if !model.permissionStatus.canReadEvents {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Connect Apple Calendar to save events directly to your iCloud, Google, or Outlook calendars.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button(model.permissionStatus == .denied ? "Open Privacy Settings" : "Connect Apple Calendar") {
                        model.requestAccess()
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                    .disabled(model.isBusy)
                }
                .padding(.vertical, 8)
            } else {
                TextField("Event title", text: $model.draft.title)
                    .textFieldStyle(.roundedBorder)

                HStack(spacing: 12) {
                    DatePicker("Starts", selection: $model.draft.startDate)
                    Toggle("All day", isOn: $model.draft.isAllDay)
                        .toggleStyle(.checkbox)
                }

                if !model.draft.isAllDay {
                    Picker("Duration", selection: $model.draft.durationMinutes) {
                        Text("15 min").tag(15)
                        Text("30 min").tag(30)
                        Text("45 min").tag(45)
                        Text("1 hour").tag(60)
                        Text("90 min").tag(90)
                    }
                    .pickerStyle(.segmented)
                }

                Picker("Calendar", selection: $model.draft.calendarID) {
                    ForEach(model.calendars) { cal in
                        Text("\(cal.title) (\(cal.sourceTitle))").tag(cal.id)
                    }
                }

                TextField("Location or meeting link (optional)", text: $model.draft.location)
                    .textFieldStyle(.roundedBorder)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Notes")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $model.draft.notes)
                        .font(.callout)
                        .frame(minHeight: 80, maxHeight: 110)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25), lineWidth: 1))
                }

                if linkedAlert != nil {
                    Toggle("Also set Notifdex follow-up for this time", isOn: $model.draft.alsoScheduleFollowUp)
                        .toggleStyle(.checkbox)
                        .font(.callout)
                }
            }

            if let error = model.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if model.permissionStatus.canReadEvents {
                    Button("Create Event") {
                        model.save(completion: onSaved)
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                    .disabled(!model.draft.isValid || model.isBusy)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear {
            model.ensureCalendarsLoaded()
        }
    }
}

// MARK: - Link Existing Calendar Event Sheet (macOS)

@MainActor
final class LinkCalendarEventModel: ObservableObject {
    @Published var permissionStatus: CalendarPermissionStatus
    @Published var events: [CalendarEventRecord] = []
    @Published var search = ""
    @Published var isBusy = false
    @Published var errorMessage: String?

    private let provider: CalendarDataProviding
    let alert: InboxEntry

    init(alert: InboxEntry, provider: CalendarDataProviding = EventKitCalendarProvider()) {
        self.alert = alert
        self.provider = provider
        self.permissionStatus = provider.authorizationStatus()
    }

    var suggestedEvents: [CalendarEventRecord] {
        guard search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return CalendarAgendaBuilder.suggestedEvents(for: alert, in: events, limit: 4)
    }

    var filteredEvents: [CalendarEventRecord] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return events }
        return events.filter { event in
            event.displayTitle.lowercased().contains(query)
                || event.calendarTitle.lowercased().contains(query)
                || (event.location?.lowercased().contains(query) ?? false)
        }
    }

    func load() {
        permissionStatus = provider.authorizationStatus()
        guard permissionStatus.canReadEvents else { return }
        isBusy = true
        let window = CalendarAgendaBuilder.window(for: .next30Days)
        let provider = self.provider
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = provider.fetchCalendarsAndEvents(from: window.start, to: window.end)
            let sorted = result.events.sorted { $0.startDate < $1.startDate }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isBusy = false
                self.permissionStatus = result.permissionStatus
                self.events = sorted
            }
        }
    }

    func requestAccess() {
        if permissionStatus == .denied || permissionStatus == .restricted {
            EventKitCalendarProvider.openCalendarPrivacySettings()
            return
        }
        isBusy = true
        Task { [weak self] in
            guard let self else { return }
            do {
                let status = try await self.provider.requestFullAccess()
                self.isBusy = false
                self.permissionStatus = status
                if status.canReadEvents { self.load() }
            } catch {
                self.isBusy = false
                self.errorMessage = error.localizedDescription
            }
        }
    }
}

@MainActor
struct LinkCalendarEventSheet: View {
    @StateObject private var model: LinkCalendarEventModel
    let onCancel: () -> Void
    let onSelect: (CalendarEventRecord) -> Void

    init(
        alert: InboxEntry,
        onCancel: @escaping () -> Void,
        onSelect: @escaping (CalendarEventRecord) -> Void
    ) {
        _model = StateObject(wrappedValue: LinkCalendarEventModel(alert: alert))
        self.onCancel = onCancel
        self.onSelect = onSelect
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Link to Calendar Event")
                .font(.headline)

            if !model.permissionStatus.canReadEvents {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Connect Apple Calendar to link this alert to an upcoming iCloud, Google, or Outlook meeting.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button(model.permissionStatus == .denied ? "Open Privacy Settings" : "Connect Apple Calendar") {
                        model.requestAccess()
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                }
                .padding(.vertical, 8)
            } else {
                TextField("Search upcoming events (next 30 days)", text: $model.search)
                    .textFieldStyle(.roundedBorder)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        if !model.suggestedEvents.isEmpty {
                            Text("Suggested matches")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .textCase(.uppercase)
                            ForEach(model.suggestedEvents) { event in
                                pickerRow(event)
                            }
                            Divider().padding(.vertical, 4)
                        }

                        Text("Upcoming Events")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)

                        if model.filteredEvents.isEmpty {
                            Text(model.isBusy ? "Loading events…" : "No matching upcoming events found.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 12)
                        } else {
                            ForEach(model.filteredEvents.prefix(40)) { event in
                                pickerRow(event)
                            }
                        }
                    }
                }
                .frame(height: 280)
            }

            if let error = model.errorMessage {
                Text(error).font(.caption).foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Close", action: onCancel)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear { model.load() }
    }

    private func pickerRow(_ event: CalendarEventRecord) -> some View {
        Button {
            onSelect(event)
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(Color(hex: event.colorHex))
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.displayTitle)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(event.startDate, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()) · \(event.calendarTitle)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "link.badge.plus")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.04)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r, g, b: Double
        if cleaned.count == 6 {
            r = Double((int >> 16) & 0xFF) / 255.0
            g = Double((int >> 8) & 0xFF) / 255.0
            b = Double(int & 0xFF) / 255.0
        } else {
            r = 0.26; g = 0.52; b = 0.96
        }
        self.init(red: r, green: g, blue: b)
    }
}
#endif
