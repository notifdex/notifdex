import EventKit
import Foundation
import NotifdexCore
import SwiftUI
import UIKit

@MainActor
final class IOSCalendarStoreModel: ObservableObject {
    @Published var preferences: CalendarAgendaPreferences {
        didSet {
            preferences.save(to: defaults)
            rebuildSnapshot()
        }
    }
    @Published private(set) var permissionStatus: CalendarPermissionStatus
    @Published private(set) var calendars: [CalendarSourceSummary] = []
    @Published private(set) var rawEvents: [CalendarEventRecord] = []
    @Published private(set) var allLinks: [CalendarEventLink] = []
    @Published private(set) var snapshot: CalendarAgendaSnapshot
    @Published private(set) var isLoading = false
    @Published private(set) var isRequestingAccess = false
    @Published var errorMessage: String?

    private let eventStore = EKEventStore()
    private let defaults: UserDefaults
    private var followUps: [InboxEntry] = []
    private var changeObserver: NSObjectProtocol?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let loaded = CalendarAgendaPreferences.load(from: defaults)
        self.preferences = loaded
        self.permissionStatus = Self.mapStatus(EKEventStore.authorizationStatus(for: .event))
        self.snapshot = CalendarAgendaBuilder.build(events: [], followUps: [], preferences: loaded)
    }

    deinit {
        if let changeObserver {
            NotificationCenter.default.removeObserver(changeObserver)
        }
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

    var linkCountByEventKey: [CalendarEventLinkKey: Int] {
        var counts: [CalendarEventLinkKey: Int] = [:]
        for link in allLinks {
            counts[link.key, default: 0] += 1
        }
        return counts
    }

    func activate(followUps: [InboxEntry], links: [CalendarEventLink]) {
        if changeObserver == nil {
            changeObserver = NotificationCenter.default.addObserver(
                forName: .EKEventStoreChanged,
                object: eventStore,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.reloadEvents()
                }
            }
        }
        syncFollowUps(followUps, links: links)
        reloadEvents()
    }

    func syncFollowUps(_ followUps: [InboxEntry], links: [CalendarEventLink]) {
        self.followUps = followUps
        self.allLinks = links
        rebuildSnapshot()
    }

    func reloadEvents() {
        permissionStatus = Self.mapStatus(EKEventStore.authorizationStatus(for: .event))
        guard preferences.enabled && permissionStatus.canReadEvents else {
            calendars = []
            rawEvents = []
            rebuildSnapshot()
            return
        }

        isLoading = true
        let window = CalendarAgendaBuilder.window(for: preferences.timeRange)
        let ekCalendars = eventStore.calendars(for: .event)
        self.calendars = ekCalendars.map { cal in
            CalendarSourceSummary(
                id: cal.calendarIdentifier,
                title: cal.title,
                sourceTitle: cal.source?.title ?? "Other",
                colorHex: Self.hexString(from: cal.cgColor),
                isSubscribed: cal.isSubscribed,
                allowsContentModifications: cal.allowsContentModifications
            )
        }
        if ekCalendars.isEmpty {
            self.rawEvents = []
        } else {
            let predicate = eventStore.predicateForEvents(withStart: window.start, end: window.end, calendars: ekCalendars)
            self.rawEvents = eventStore.events(matching: predicate).compactMap { Self.record(from: $0) }
        }
        isLoading = false
        rebuildSnapshot()
    }

    func connectCalendar() {
        guard !isRequestingAccess else { return }
        errorMessage = nil
        let status = Self.mapStatus(EKEventStore.authorizationStatus(for: .event))
        if status.canReadEvents {
            preferences.enabled = true
            reloadEvents()
            return
        }
        if status == .denied || status == .restricted {
            permissionStatus = status
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
            return
        }
        isRequestingAccess = true
        Task {
            do {
                let granted = try await eventStore.requestFullAccessToEvents()
                if granted { eventStore.reset() }
                isRequestingAccess = false
                permissionStatus = Self.mapStatus(EKEventStore.authorizationStatus(for: .event))
                if permissionStatus.canReadEvents {
                    preferences.enabled = true
                    reloadEvents()
                } else {
                    errorMessage = "Calendar access was not granted."
                }
            } catch {
                isRequestingAccess = false
                errorMessage = error.localizedDescription
            }
        }
    }

    func disconnectCalendar() {
        preferences.enabled = false
        calendars = []
        rawEvents = []
        rebuildSnapshot()
    }

    func defaultWritableCalendarID() -> String {
        if let def = eventStore.defaultCalendarForNewEvents, def.allowsContentModifications {
            return def.calendarIdentifier
        }
        return writableCalendars.first?.id ?? ""
    }

    func createEvent(draft: CalendarEventDraft) throws -> CalendarEventRecord {
        let status = Self.mapStatus(EKEventStore.authorizationStatus(for: .event))
        guard status.canReadEvents else {
            throw StoreError(description: "Calendar access is required to create events.")
        }
        guard draft.isValid else {
            throw StoreError(description: "Enter an event title and choose a calendar.")
        }
        guard let cal = eventStore.calendar(withIdentifier: draft.calendarID), cal.allowsContentModifications else {
            throw StoreError(description: "Selected calendar is read-only or unavailable.")
        }
        let ekEvent = EKEvent(eventStore: eventStore)
        ekEvent.calendar = cal
        ekEvent.title = draft.trimmedTitle
        ekEvent.isAllDay = draft.isAllDay
        ekEvent.startDate = draft.startDate
        ekEvent.endDate = draft.endDate
        let loc = draft.location.trimmingCharacters(in: .whitespacesAndNewlines)
        if !loc.isEmpty { ekEvent.location = loc }
        let notes = draft.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !notes.isEmpty { ekEvent.notes = notes }
        try eventStore.save(ekEvent, span: .thisEvent, commit: true)
        reloadEvents()
        return Self.record(from: ekEvent) ?? CalendarEventRecord(
            id: ekEvent.eventIdentifier ?? UUID().uuidString,
            externalUID: ekEvent.calendarItemExternalIdentifier,
            title: draft.trimmedTitle,
            startDate: draft.startDate,
            endDate: draft.endDate,
            isAllDay: draft.isAllDay,
            calendarID: cal.calendarIdentifier,
            calendarTitle: cal.title,
            sourceTitle: cal.source?.title ?? "Other",
            colorHex: Self.hexString(from: cal.cgColor)
        )
    }

    func fetchUpcomingEventsForPicker() -> [CalendarEventRecord] {
        let status = Self.mapStatus(EKEventStore.authorizationStatus(for: .event))
        guard status.canReadEvents else { return [] }
        let ekCalendars = eventStore.calendars(for: .event)
        guard !ekCalendars.isEmpty else { return [] }
        let window = CalendarAgendaBuilder.window(for: .next30Days)
        let predicate = eventStore.predicateForEvents(withStart: window.start, end: window.end, calendars: ekCalendars)
        return eventStore.events(matching: predicate)
            .compactMap { Self.record(from: $0) }
            .sorted { $0.startDate < $1.startDate }
    }

    private func rebuildSnapshot() {
        snapshot = CalendarAgendaBuilder.build(
            events: isConnected ? rawEvents : [],
            followUps: followUps,
            preferences: preferences
        )
    }

    private static func mapStatus(_ status: EKAuthorizationStatus) -> CalendarPermissionStatus {
        switch status {
        case .notDetermined: .notDetermined
        case .fullAccess: .fullAccess
        case .writeOnly: .writeOnly
        case .denied: .denied
        case .restricted: .restricted
        @unknown default: .denied
        }
    }

    private static func record(from event: EKEvent) -> CalendarEventRecord? {
        guard let start = event.startDate, let end = event.endDate else { return nil }
        let cal = event.calendar
        let baseID = event.eventIdentifier ?? event.calendarItemIdentifier
        let occurrenceID = "\(baseID)@\(Int64(start.timeIntervalSince1970))"
        let attendees: [CalendarAttendeeRecord] = (event.attendees ?? []).enumerated().map { idx, participant in
            let rawName = participant.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let abs = participant.url.absoluteString
            let email = abs.lowercased().hasPrefix("mailto:") ? String(abs.dropFirst(7)) : nil
            let status: CalendarParticipationStatus = switch participant.participantStatus {
            case .accepted: .accepted
            case .declined: .declined
            case .tentative: .tentative
            case .pending: .pending
            default: .unknown
            }
            return CalendarAttendeeRecord(
                id: "\(occurrenceID):att:\(idx)",
                name: rawName.isEmpty ? (email ?? "Attendee") : rawName,
                email: email,
                status: status,
                isCurrentUser: participant.isCurrentUser
            )
        }
        let selfStatus = attendees.first(where: \.isCurrentUser)?.status ?? .unknown
        return CalendarEventRecord(
            id: occurrenceID,
            externalUID: event.calendarItemExternalIdentifier,
            title: event.title ?? "",
            startDate: start,
            endDate: end,
            isAllDay: event.isAllDay,
            calendarID: cal?.calendarIdentifier ?? "",
            calendarTitle: cal?.title ?? "Calendar",
            sourceTitle: cal?.source?.title ?? "Other",
            colorHex: hexString(from: cal?.cgColor),
            location: event.location?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            notes: event.notes?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            urlString: event.url?.absoluteString,
            attendees: attendees,
            participationStatus: selfStatus
        )
    }

    private static func hexString(from cgColor: CGColor?) -> String {
        guard let cgColor, let components = cgColor.components, components.count >= 3 else {
            return "#4285F4"
        }
        let r = Int(round(components[0] * 255))
        let g = Int(round(components[1] * 255))
        let b = Int(round(components[2] * 255))
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

struct IOSCalendarAgendaView: View {
    @ObservedObject var viewModel: AppViewModel
    @StateObject private var calendarModel = IOSCalendarStoreModel()
    @State private var selectedEvent: CalendarEventRecord?
    @State private var inspectedFollowUp: HybridInboxItem?
    @State private var showingFilterSheet = false
    @State private var showingNewEventSheet = false

    var body: some View {
        List {
            if !calendarModel.isConnected {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(
                            calendarModel.permissionStatus == .denied ? "Calendar Access Off" : "Connect Apple Calendar",
                            systemImage: "calendar.badge.plus"
                        )
                        .font(.headline)
                        Text("View iCloud, Google Calendar, and Outlook events alongside your Notifdex follow-ups. Everything stays on-device.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button(calendarModel.permissionStatus == .denied ? "Open Settings" : "Connect Calendar") {
                            calendarModel.connectCalendar()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(NotifdexTheme.prussian)
                        .disabled(calendarModel.isRequestingAccess)
                    }
                    .padding(.vertical, 4)
                }
            }

            Section {
                HStack(spacing: 8) {
                    Picker("Range", selection: Binding(
                        get: { calendarModel.preferences.timeRange },
                        set: {
                            calendarModel.preferences.timeRange = $0
                            calendarModel.reloadEvents()
                        }
                    )) {
                        ForEach(CalendarTimeRange.allCases) { range in
                            Text(range.displayTitle).tag(range)
                        }
                    }
                    .pickerStyle(.segmented)

                    if calendarModel.isConnected {
                        Button {
                            showingFilterSheet = true
                        } label: {
                            Image(systemName: "line.3.horizontal.decrease.circle")
                        }
                        .buttonStyle(.borderless)

                        if !calendarModel.writableCalendars.isEmpty {
                            Button {
                                showingNewEventSheet = true
                            } label: {
                                Image(systemName: "plus.circle.fill")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }

            if let nextUp = calendarModel.snapshot.nextUp, let event = nextUp.event {
                Section(nextUp.state == .inProgress ? "In Progress" : "Up Next") {
                    Button {
                        selectedEvent = event
                    } label: {
                        HStack(spacing: 10) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(Color(iosHex: event.colorHex))
                                .frame(width: 4, height: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(event.displayTitle)
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                Text("\(event.startDate, style: .time) – \(event.endDate, style: .time) · \(event.calendarTitle)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let meetingURL = event.meetingURL {
                                Button("Join") {
                                    UIApplication.shared.open(meetingURL)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .tint(NotifdexTheme.prussian)
                            }
                        }
                    }
                }
            }

            if !calendarModel.snapshot.overdueFollowUps.isEmpty {
                Section("Overdue Follow-ups") {
                    ForEach(calendarModel.snapshot.overdueFollowUps) { entry in
                        iosFollowUpRow(entry, overdue: true)
                    }
                }
            }

            if calendarModel.snapshot.daySections.isEmpty && calendarModel.snapshot.overdueFollowUps.isEmpty {
                ContentUnavailableView(
                    "Nothing Scheduled",
                    systemImage: "calendar",
                    description: Text("No calendar events or open follow-ups in this range.")
                )
            } else {
                ForEach(calendarModel.snapshot.daySections) { section in
                    Section(header: Text(daySectionTitle(section))) {
                        ForEach(section.allDayEvents) { event in
                            Button {
                                selectedEvent = event
                            } label: {
                                HStack(spacing: 8) {
                                    Circle().fill(Color(iosHex: event.colorHex)).frame(width: 8, height: 8)
                                    Text("All day").font(.caption).foregroundStyle(.secondary)
                                    Text(event.displayTitle).foregroundStyle(.primary).lineLimit(1)
                                    Spacer()
                                }
                            }
                        }
                        ForEach(section.items) { item in
                            switch item {
                            case .event(let event):
                                iosEventRow(event)
                            case .followUp(let entry):
                                iosFollowUpRow(entry, overdue: false)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable {
            viewModel.reload()
            calendarModel.syncFollowUps(viewModel.followUps.map(\.primary), links: viewModel.allCalendarLinks())
            calendarModel.reloadEvents()
        }
        .onAppear {
            calendarModel.activate(
                followUps: viewModel.followUps.map(\.primary),
                links: viewModel.allCalendarLinks()
            )
        }
        .onChange(of: viewModel.followUps.map(\.id)) { _, _ in
            calendarModel.syncFollowUps(
                viewModel.followUps.map(\.primary),
                links: viewModel.allCalendarLinks()
            )
        }
        .sheet(item: $selectedEvent) { event in
            IOSCalendarEventDetailSheet(
                event: event,
                linkedAlerts: viewModel.linkedObservations(for: event.linkKey),
                onOpenAlert: { entry in
                    selectedEvent = nil
                    if let item = viewModel.hybridItems.first(where: { $0.primary.id == entry.id })
                        ?? viewModel.followUps.first(where: { $0.primary.id == entry.id }) {
                        inspectedFollowUp = item
                    }
                },
                onUnlinkAlert: { alertID in
                    viewModel.unlinkCalendarEvent(event.linkKey, from: alertID)
                    calendarModel.syncFollowUps(viewModel.followUps.map(\.primary), links: viewModel.allCalendarLinks())
                }
            )
        }
        .sheet(item: $inspectedFollowUp) { item in
            HybridNotificationDetailSheet(item: item, viewModel: viewModel)
        }
        .sheet(isPresented: $showingFilterSheet) {
            NavigationStack {
                List {
                    Section {
                        Toggle("Show Follow-ups", isOn: $calendarModel.preferences.showFollowUps)
                        Toggle("Show Declined Events", isOn: $calendarModel.preferences.showDeclinedEvents)
                    }
                    ForEach(calendarModel.groupedCalendars) { group in
                        Section(group.sourceTitle) {
                            ForEach(group.calendars) { cal in
                                let visible = !calendarModel.preferences.excludedCalendarIDs.contains(cal.id)
                                Button {
                                    if visible {
                                        calendarModel.preferences.excludedCalendarIDs.insert(cal.id)
                                    } else {
                                        calendarModel.preferences.excludedCalendarIDs.remove(cal.id)
                                    }
                                } label: {
                                    HStack {
                                        Circle().fill(Color(iosHex: cal.colorHex)).frame(width: 10, height: 10)
                                        Text(cal.title).foregroundStyle(.primary)
                                        Spacer()
                                        if visible {
                                            Image(systemName: "checkmark").foregroundStyle(NotifdexTheme.prussian)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    Section {
                        Button("Disconnect Apple Calendar", role: .destructive) {
                            calendarModel.disconnectCalendar()
                            showingFilterSheet = false
                        }
                    }
                }
                .navigationTitle("Calendars")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { showingFilterSheet = false }
                    }
                }
            }
        }
        .sheet(isPresented: $showingNewEventSheet) {
            IOSCalendarEventComposerSheet(
                calendarModel: calendarModel,
                initialDraft: CalendarEventDraft(calendarID: calendarModel.defaultWritableCalendarID()),
                linkedAlert: nil
            ) { _, _ in
                showingNewEventSheet = false
            }
        }
    }

    private func daySectionTitle(_ section: CalendarAgendaDaySection) -> String {
        if section.isToday { return "Today" }
        if section.isTomorrow { return "Tomorrow" }
        return section.dayStart.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }

    private func iosEventRow(_ event: CalendarEventRecord) -> some View {
        let linkedCount = calendarModel.linkCountByEventKey[event.linkKey] ?? 0
        return Button {
            selectedEvent = event
        } label: {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(iosHex: event.colorHex))
                    .frame(width: 3.5, height: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.displayTitle)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(event.startDate, style: .time) – \(event.endDate, style: .time) · \(event.calendarTitle)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if linkedCount > 0 {
                    Label("\(linkedCount)", systemImage: "link")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(NotifdexTheme.prussian)
                }
            }
        }
    }

    private func iosFollowUpRow(_ entry: InboxEntry, overdue: Bool) -> some View {
        HStack(spacing: 10) {
            Button {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                viewModel.completeFollowUp(entry)
            } label: {
                Image(systemName: "circle")
                    .foregroundStyle(overdue ? .orange : NotifdexTheme.prussian)
            }
            .buttonStyle(.borderless)

            Button {
                if let item = viewModel.followUps.first(where: { $0.primary.id == entry.id }) {
                    inspectedFollowUp = item
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title.isEmpty ? entry.body : entry.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Text("Follow-up · \(entry.app)")
                            .font(.caption)
                            .foregroundStyle(overdue ? .orange : .secondary)
                        if let dueAt = entry.dueAt {
                            Text("· \(Date(timeIntervalSince1970: dueAt), style: overdue ? .date : .time)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}

struct IOSCalendarEventDetailSheet: View {
    let event: CalendarEventRecord
    let linkedAlerts: [InboxEntry]
    let onOpenAlert: (InboxEntry) -> Void
    let onUnlinkAlert: (Int64) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(event.displayTitle).font(.headline)
                        Text("\(event.calendarTitle) · \(event.sourceTitle)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if event.isAllDay {
                            Label("All day", systemImage: "clock").font(.subheadline)
                        } else {
                            Label("\(event.startDate, style: .date) · \(event.startDate, style: .time) – \(event.endDate, style: .time)", systemImage: "clock")
                                .font(.subheadline)
                        }
                        if let location = event.location {
                            Label(location, systemImage: "mappin.and.ellipse")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let meetingURL = event.meetingURL {
                        Button {
                            UIApplication.shared.open(meetingURL)
                        } label: {
                            Label("Join Meeting", systemImage: "video.fill")
                        }
                    }
                }

                if !linkedAlerts.isEmpty {
                    Section("Linked Alerts & Follow-ups") {
                        ForEach(linkedAlerts) { alert in
                            HStack {
                                Button {
                                    onOpenAlert(alert)
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(alert.title.isEmpty ? alert.body : alert.title)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.primary)
                                        Text(alert.app)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Button(role: .destructive) {
                                    onUnlinkAlert(alert.id)
                                } label: {
                                    Image(systemName: "xmark.circle")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }

                if let notes = event.notes {
                    Section("Notes") {
                        Text(notes).font(.subheadline)
                    }
                }
            }
            .navigationTitle("Event Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

struct IOSCalendarEventComposerSheet: View {
    @ObservedObject var calendarModel: IOSCalendarStoreModel
    @State var draft: CalendarEventDraft
    let linkedAlert: InboxEntry?
    let onSaved: (CalendarEventRecord, Bool) -> Void
    @State private var errorMessage: String?
    @Environment(\.dismiss) private var dismiss

    init(
        calendarModel: IOSCalendarStoreModel,
        initialDraft: CalendarEventDraft,
        linkedAlert: InboxEntry?,
        onSaved: @escaping (CalendarEventRecord, Bool) -> Void
    ) {
        self.calendarModel = calendarModel
        _draft = State(initialValue: initialDraft)
        self.linkedAlert = linkedAlert
        self.onSaved = onSaved
    }

    var body: some View {
        NavigationStack {
            Form {
                if !calendarModel.permissionStatus.canReadEvents {
                    Section {
                        Text("Connect Apple Calendar to save events to your iCloud, Google, or Outlook calendars.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button("Connect Apple Calendar") {
                            calendarModel.connectCalendar()
                        }
                    }
                } else {
                    Section {
                        TextField("Event title", text: $draft.title)
                        Toggle("All day", isOn: $draft.isAllDay)
                        DatePicker("Starts", selection: $draft.startDate)
                        if !draft.isAllDay {
                            Picker("Duration", selection: $draft.durationMinutes) {
                                Text("15 min").tag(15)
                                Text("30 min").tag(30)
                                Text("45 min").tag(45)
                                Text("1 hour").tag(60)
                            }
                        }
                        Picker("Calendar", selection: $draft.calendarID) {
                            ForEach(calendarModel.writableCalendars) { cal in
                                Text("\(cal.title) (\(cal.sourceTitle))").tag(cal.id)
                            }
                        }
                        TextField("Location (optional)", text: $draft.location)
                    }

                    Section("Notes") {
                        TextEditor(text: $draft.notes)
                            .frame(minHeight: 80)
                    }

                    if linkedAlert != nil {
                        Section {
                            Toggle("Also schedule Notifdex follow-up", isOn: $draft.alsoScheduleFollowUp)
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red).font(.footnote)
                    }
                }
            }
            .navigationTitle(linkedAlert == nil ? "New Event" : "Schedule Event")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if calendarModel.permissionStatus.canReadEvents {
                        Button("Create") {
                            do {
                                let created = try calendarModel.createEvent(draft: draft)
                                onSaved(created, draft.alsoScheduleFollowUp)
                                dismiss()
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }
                        .disabled(!draft.isValid)
                    }
                }
            }
            .onAppear {
                calendarModel.reloadEvents()
                if draft.calendarID.isEmpty {
                    draft.calendarID = calendarModel.defaultWritableCalendarID()
                }
            }
        }
    }
}

struct IOSLinkCalendarEventSheet: View {
    @ObservedObject var calendarModel: IOSCalendarStoreModel
    let alert: InboxEntry
    let onSelect: (CalendarEventRecord) -> Void
    @State private var events: [CalendarEventRecord] = []
    @State private var search = ""
    @Environment(\.dismiss) private var dismiss

    private var filtered: [CalendarEventRecord] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return events }
        return events.filter { $0.displayTitle.lowercased().contains(q) || $0.calendarTitle.lowercased().contains(q) }
    }

    var body: some View {
        NavigationStack {
            List {
                if !calendarModel.permissionStatus.canReadEvents {
                    Section {
                        Text("Connect Apple Calendar to link this alert to an upcoming meeting.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button("Connect Apple Calendar") {
                            calendarModel.connectCalendar()
                        }
                    }
                } else {
                    let suggested = search.isEmpty ? CalendarAgendaBuilder.suggestedEvents(for: alert, in: events, limit: 4) : []
                    if !suggested.isEmpty {
                        Section("Suggested Matches") {
                            ForEach(suggested) { event in
                                eventPickerRow(event)
                            }
                        }
                    }
                    Section("Upcoming Events") {
                        ForEach(filtered.prefix(40)) { event in
                            eventPickerRow(event)
                        }
                    }
                }
            }
            .searchable(text: $search, prompt: "Search upcoming events")
            .navigationTitle("Link to Event")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close") { dismiss() }
                }
            }
            .onAppear {
                events = calendarModel.fetchUpcomingEventsForPicker()
            }
        }
    }

    private func eventPickerRow(_ event: CalendarEventRecord) -> some View {
        Button {
            onSelect(event)
            dismiss()
        } label: {
            HStack(spacing: 8) {
                Circle().fill(Color(iosHex: event.colorHex)).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.displayTitle).foregroundStyle(.primary).lineLimit(1)
                    Text("\(event.startDate, style: .date) · \(event.startDate, style: .time) · \(event.calendarTitle)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private extension Color {
    init(iosHex: String) {
        let cleaned = iosHex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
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
