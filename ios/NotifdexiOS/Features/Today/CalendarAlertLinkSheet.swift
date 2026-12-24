import NotifdexCore
import SwiftUI

struct CalendarAlertLinkSheet: View {
    let canReadEvents: Bool
    let alert: InboxEntry
    let onConnectCalendar: () -> Void
    let onFetchUpcomingEvents: () -> [CalendarEventRecord]
    let onSelect: (CalendarEventRecord) -> Void

    @State private var events: [CalendarEventRecord] = []
    @State private var search = ""
    @Environment(\.dismiss) private var dismiss

    init(
        canReadEvents: Bool,
        alert: InboxEntry,
        onConnectCalendar: @escaping () -> Void,
        onFetchUpcomingEvents: @escaping () -> [CalendarEventRecord],
        onSelect: @escaping (CalendarEventRecord) -> Void
    ) {
        self.canReadEvents = canReadEvents
        self.alert = alert
        self.onConnectCalendar = onConnectCalendar
        self.onFetchUpcomingEvents = onFetchUpcomingEvents
        self.onSelect = onSelect
    }

    init(
        store: TodayCalendarStore,
        alert: InboxEntry,
        onSelect: @escaping (CalendarEventRecord) -> Void
    ) {
        self.init(
            canReadEvents: store.permissionStatus.canReadEvents,
            alert: alert,
            onConnectCalendar: { store.connectCalendar() },
            onFetchUpcomingEvents: { store.fetchUpcomingEventsForPicker() },
            onSelect: onSelect
        )
    }

    private var filtered: [CalendarEventRecord] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return events }
        return events.filter {
            $0.displayTitle.lowercased().contains(q) || $0.calendarTitle.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if !canReadEvents {
                    Section {
                        Text("Connect Apple Calendar to link this alert to an upcoming meeting.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button("Connect Apple Calendar", action: onConnectCalendar)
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
            .task {
                events = onFetchUpcomingEvents()
            }
        }
    }

    private func eventPickerRow(_ event: CalendarEventRecord) -> some View {
        Button {
            onSelect(event)
            dismiss()
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(Color(todayHex: event.colorHex))
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.displayTitle)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(event.startDate, style: .date) · \(event.startDate, style: .time) · \(event.calendarTitle)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
