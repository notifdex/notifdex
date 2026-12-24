import NotifdexCore
import SwiftUI
import UIKit

struct CalendarAgendaScreen: View {
    static let connectCalendarTopAnchorID = "today-calendar-connect-top-anchor"
    static let rangeControlsTopAnchorID = "today-calendar-range-top-anchor"

    @Bindable var store: TodayCalendarStore
    let dependencies: AppDependencies
    var scrollToTopToken: Int = 0

    @State private var selectedEvent: CalendarEventRecord?
    @State private var selectedEventLinkedAlerts: [InboxEntry] = []
    @State private var inspectedFollowUp: HybridInboxItem?
    @State private var showingFilterSheet = false
    @State private var showingNewEventSheet = false

    static func topScrollAnchorID(isCalendarConnected: Bool) -> String {
        isCalendarConnected ? rangeControlsTopAnchorID : connectCalendarTopAnchorID
    }

    var body: some View {
        ScrollViewReader { proxy in
            List {
                if !store.isCalendarConnected {
                    connectCalendarSection
                }

                rangeAndControlsSection

                if let nextUp = store.snapshot.nextUp, let event = nextUp.event {
                    nextUpSection(nextUp: nextUp, event: event)
                }

                if !store.snapshot.overdueFollowUps.isEmpty {
                    Section("Overdue Follow-ups") {
                        ForEach(store.snapshot.overdueFollowUps) { entry in
                            agendaFollowUpRow(entry, overdue: true)
                        }
                    }
                }

                if store.snapshot.daySections.isEmpty && store.snapshot.overdueFollowUps.isEmpty {
                    ContentUnavailableView(
                        "Nothing Scheduled",
                        systemImage: "calendar",
                        description: Text("No calendar events or open follow-ups in this range.")
                    )
                } else {
                    ForEach(store.snapshot.daySections) { section in
                        Section(header: Text(daySectionTitle(section))) {
                            ForEach(section.allDayEvents) { event in
                                allDayEventRow(event)
                            }
                            ForEach(section.items) { item in
                                switch item {
                                case .event(let event):
                                    agendaEventRow(event)
                                case .followUp(let entry):
                                    agendaFollowUpRow(entry, overdue: false)
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .refreshable {
                await store.reload()
                store.reloadCalendarEvents()
            }
            .onChange(of: scrollToTopToken) { _, _ in
                withAnimation(.snappy(duration: 0.24)) {
                    proxy.scrollTo(
                        Self.topScrollAnchorID(isCalendarConnected: store.isCalendarConnected),
                        anchor: .top
                    )
                }
            }
        }
        .task {
            await store.activateCalendar()
        }
        .sheet(item: $selectedEvent) { event in
            CalendarEventDetailSheet(
                event: event,
                linkedAlerts: selectedEventLinkedAlerts,
                onOpenAlert: { entry in
                    selectedEvent = nil
                    if let item = store.followUps.first(where: { $0.primary.id == entry.id })
                        ?? dependencies.inboxStore.items.first(where: { $0.primary.id == entry.id }) {
                        inspectedFollowUp = item
                    }
                },
                onUnlinkAlert: { alertID in
                    Task {
                        await store.unlinkCalendarEvent(event.linkKey, from: alertID)
                        selectedEventLinkedAlerts = await store.linkedObservations(for: event.linkKey)
                    }
                }
            )
            .task(id: event.id) {
                selectedEventLinkedAlerts = await store.linkedObservations(for: event.linkKey)
            }
        }
        .sheet(item: $inspectedFollowUp) { item in
            AlertDetailSheet(item: item, dependencies: dependencies)
        }
        .sheet(isPresented: $showingFilterSheet) {
            calendarFilterSheet
        }
        .sheet(isPresented: $showingNewEventSheet) {
            CalendarEventQuickCreateSheet(
                store: store,
                initialDraft: CalendarEventDraft(calendarID: store.defaultWritableCalendarID()),
                linkedAlert: nil
            ) { _, _ in
                showingNewEventSheet = false
            }
        }
    }

    private var connectCalendarSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Label(
                    store.permissionStatus == .denied ? "Calendar Access Off" : "Connect Apple Calendar",
                    systemImage: "calendar.badge.plus"
                )
                .font(.headline)
                Text("View iCloud, Google Calendar, and Outlook events alongside your Notifdex follow-ups. Everything stays on-device.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button(store.permissionStatus == .denied ? "Open Settings" : "Connect Calendar") {
                    store.connectCalendar()
                }
                .buttonStyle(.borderedProminent)
                .tint(NotifdexTheme.prussian)
                .disabled(store.isRequestingCalendarAccess)
            }
            .padding(.vertical, 4)
            .id(Self.connectCalendarTopAnchorID)
        }
    }

    private var rangeAndControlsSection: some View {
        Section {
            HStack(spacing: 8) {
                Picker("Range", selection: Binding(
                    get: { store.calendarPreferences.timeRange },
                    set: {
                        store.calendarPreferences.timeRange = $0
                        store.reloadCalendarEvents()
                    }
                )) {
                    ForEach(CalendarTimeRange.allCases) { range in
                        Text(range.displayTitle).tag(range)
                    }
                }
                .pickerStyle(.segmented)

                if store.isCalendarConnected {
                    Button {
                        showingFilterSheet = true
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                    }
                    .buttonStyle(.borderless)

                    if !store.writableCalendars.isEmpty {
                        Button {
                            showingNewEventSheet = true
                        } label: {
                            Image(systemName: "plus.circle.fill")
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
            .id(Self.rangeControlsTopAnchorID)
        }
    }

    private func nextUpSection(nextUp: CalendarAgendaNextUp, event: CalendarEventRecord) -> some View {
        Section(nextUp.state == .inProgress ? "In Progress" : "Up Next") {
            Button {
                selectedEvent = event
            } label: {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color(todayHex: event.colorHex))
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

    private func allDayEventRow(_ event: CalendarEventRecord) -> some View {
        Button {
            selectedEvent = event
        } label: {
            HStack(spacing: 8) {
                Circle().fill(Color(todayHex: event.colorHex)).frame(width: 8, height: 8)
                Text("All day").font(.caption).foregroundStyle(.secondary)
                Text(event.displayTitle).foregroundStyle(.primary).lineLimit(1)
                Spacer()
            }
        }
    }

    private func agendaEventRow(_ event: CalendarEventRecord) -> some View {
        let linkedCount = store.linkCountByEventKey[event.linkKey] ?? 0
        return Button {
            selectedEvent = event
        } label: {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(todayHex: event.colorHex))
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

    private func agendaFollowUpRow(_ entry: InboxEntry, overdue: Bool) -> some View {
        HStack(spacing: 10) {
            Button {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                Task { await store.completeFollowUps([entry]) }
            } label: {
                Image(systemName: "circle")
                    .foregroundStyle(overdue ? .orange : NotifdexTheme.prussian)
            }
            .buttonStyle(.borderless)

            Button {
                if let item = store.followUps.first(where: { $0.primary.id == entry.id }) {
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

    private var calendarFilterSheet: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("Show Follow-ups", isOn: $store.calendarPreferences.showFollowUps)
                    Toggle("Show Declined Events", isOn: $store.calendarPreferences.showDeclinedEvents)
                }
                ForEach(store.groupedCalendars) { group in
                    Section(group.sourceTitle) {
                        ForEach(group.calendars) { cal in
                            let visible = !store.calendarPreferences.excludedCalendarIDs.contains(cal.id)
                            Button {
                                if visible {
                                    store.calendarPreferences.excludedCalendarIDs.insert(cal.id)
                                } else {
                                    store.calendarPreferences.excludedCalendarIDs.remove(cal.id)
                                }
                            } label: {
                                HStack {
                                    Circle().fill(Color(todayHex: cal.colorHex)).frame(width: 10, height: 10)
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
                        store.disconnectCalendar()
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

    private func daySectionTitle(_ section: CalendarAgendaDaySection) -> String {
        if section.isToday { return "Today" }
        if section.isTomorrow { return "Tomorrow" }
        return section.dayStart.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }
}
