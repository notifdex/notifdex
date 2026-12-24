import NotifdexCore
import SwiftUI

struct CalendarEventQuickCreateSheet: View {
    let canReadEvents: Bool
    let writableCalendars: [CalendarSourceSummary]
    let linkedAlert: InboxEntry?
    let onConnectCalendar: () -> Void
    let onPrepare: () -> String
    let onCreateEvent: (CalendarEventDraft) throws -> CalendarEventRecord
    let onSaved: (CalendarEventRecord, Bool) -> Void

    @State private var draft: CalendarEventDraft
    @State private var errorMessage: String?
    @Environment(\.dismiss) private var dismiss

    init(
        canReadEvents: Bool,
        writableCalendars: [CalendarSourceSummary],
        initialDraft: CalendarEventDraft,
        linkedAlert: InboxEntry?,
        onConnectCalendar: @escaping () -> Void,
        onPrepare: @escaping () -> String,
        onCreateEvent: @escaping (CalendarEventDraft) throws -> CalendarEventRecord,
        onSaved: @escaping (CalendarEventRecord, Bool) -> Void
    ) {
        self.canReadEvents = canReadEvents
        self.writableCalendars = writableCalendars
        _draft = State(initialValue: initialDraft)
        self.linkedAlert = linkedAlert
        self.onConnectCalendar = onConnectCalendar
        self.onPrepare = onPrepare
        self.onCreateEvent = onCreateEvent
        self.onSaved = onSaved
    }

    init(
        store: TodayCalendarStore,
        initialDraft: CalendarEventDraft,
        linkedAlert: InboxEntry?,
        onSaved: @escaping (CalendarEventRecord, Bool) -> Void
    ) {
        self.init(
            canReadEvents: store.permissionStatus.canReadEvents,
            writableCalendars: store.writableCalendars,
            initialDraft: initialDraft,
            linkedAlert: linkedAlert,
            onConnectCalendar: { store.connectCalendar() },
            onPrepare: {
                store.reloadCalendarEvents()
                return store.defaultWritableCalendarID()
            },
            onCreateEvent: { try store.createEvent(draft: $0) },
            onSaved: onSaved
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                if !canReadEvents {
                    Section {
                        Text("Connect Apple Calendar to save events to your iCloud, Google, or Outlook calendars.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button("Connect Apple Calendar", action: onConnectCalendar)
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
                            ForEach(writableCalendars) { cal in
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
                    if canReadEvents {
                        Button("Create") {
                            do {
                                let created = try onCreateEvent(draft)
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
            .task {
                let defaultID = onPrepare()
                if draft.calendarID.isEmpty {
                    draft.calendarID = defaultID
                }
            }
        }
    }
}
