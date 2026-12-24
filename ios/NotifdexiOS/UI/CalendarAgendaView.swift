import Foundation
import NotifdexCore
import SwiftUI

/// Compatibility wrapper retained for `InboxView` detail sheets until Phase 4 wires `AppDependencies`.
/// Lazily delegates to `LiveCalendarEventKitClient` so `EKEventStore` is never instantiated on init.
@MainActor
final class IOSCalendarStoreModel: ObservableObject {
    @Published var preferences: CalendarAgendaPreferences {
        didSet {
            preferences.save(to: defaults)
            rebuildSnapshot()
        }
    }
    @Published private(set) var permissionStatus: CalendarPermissionStatus = .notDetermined
    @Published private(set) var calendars: [CalendarSourceSummary] = []
    @Published private(set) var rawEvents: [CalendarEventRecord] = []
    @Published private(set) var allLinks: [CalendarEventLink] = []
    @Published private(set) var snapshot: CalendarAgendaSnapshot
    @Published private(set) var isLoading = false
    @Published private(set) var isRequestingAccess = false
    @Published var errorMessage: String?

    private let defaults: UserDefaults
    private var eventKitClient: LiveCalendarEventKitClient?
    private var followUps: [InboxEntry] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let loaded = CalendarAgendaPreferences.load(from: defaults)
        self.preferences = loaded
        self.snapshot = CalendarAgendaBuilder.build(events: [], followUps: [], preferences: loaded)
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

    private func ensureClient() -> LiveCalendarEventKitClient {
        if let eventKitClient { return eventKitClient }
        let client = LiveCalendarEventKitClient()
        eventKitClient = client
        return client
    }

    func reloadEvents() {
        let client = ensureClient()
        permissionStatus = client.authorizationStatus()
        guard preferences.enabled && permissionStatus.canReadEvents else {
            calendars = []
            rawEvents = []
            rebuildSnapshot()
            return
        }
        isLoading = true
        let window = CalendarAgendaBuilder.window(for: preferences.timeRange)
        let fetched = client.fetchCalendarsAndEvents(window: window)
        calendars = fetched.calendars
        rawEvents = fetched.events
        isLoading = false
        rebuildSnapshot()
    }

    func connectCalendar() {
        guard !isRequestingAccess else { return }
        let client = ensureClient()
        errorMessage = nil
        let status = client.authorizationStatus()
        if status.canReadEvents {
            permissionStatus = status
            preferences.enabled = true
            reloadEvents()
            return
        }
        if status == .denied || status == .restricted {
            permissionStatus = status
            client.openSystemSettings()
            return
        }
        isRequestingAccess = true
        Task {
            do {
                _ = try await client.requestFullAccess()
                isRequestingAccess = false
                permissionStatus = client.authorizationStatus()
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

    func defaultWritableCalendarID() -> String {
        ensureClient().defaultWritableCalendarID(fallbackCalendars: writableCalendars)
    }

    func createEvent(draft: CalendarEventDraft) throws -> CalendarEventRecord {
        let created = try ensureClient().createEvent(draft: draft)
        reloadEvents()
        return created
    }

    func fetchUpcomingEventsForPicker() -> [CalendarEventRecord] {
        let client = ensureClient()
        permissionStatus = client.authorizationStatus()
        return client.fetchUpcomingEvents(window: CalendarAgendaBuilder.window(for: .next30Days))
    }

    private func rebuildSnapshot() {
        snapshot = CalendarAgendaBuilder.build(
            events: isConnected ? rawEvents : [],
            followUps: followUps,
            preferences: preferences
        )
    }
}

/// Thin compatibility wrapper forwarding to `Features/Today/CalendarAgendaScreen`.
struct IOSCalendarAgendaView: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var store: TodayCalendarStore

    init(viewModel: AppViewModel) {
        self.viewModel = viewModel
        let resolvedDefaults: UserDefaults? = viewModel.isScreenshotDemo ? nil : .standard
        _store = State(initialValue: TodayCalendarStore(service: viewModel.service, defaults: resolvedDefaults))
    }

    var body: some View {
        CalendarAgendaScreen(store: store, legacyViewModel: viewModel)
            .onAppear { store.setActive(true) }
            .onDisappear { store.setActive(false) }
    }
}

/// Thin compatibility wrapper forwarding to `Features/Today/CalendarEventDetailSheet`.
struct IOSCalendarEventDetailSheet: View {
    let event: CalendarEventRecord
    let linkedAlerts: [InboxEntry]
    let onOpenAlert: (InboxEntry) -> Void
    let onUnlinkAlert: (Int64) -> Void

    var body: some View {
        CalendarEventDetailSheet(
            event: event,
            linkedAlerts: linkedAlerts,
            onOpenAlert: onOpenAlert,
            onUnlinkAlert: onUnlinkAlert
        )
    }
}

/// Thin compatibility wrapper forwarding to `Features/Today/CalendarEventQuickCreateSheet`.
struct IOSCalendarEventComposerSheet: View {
    @ObservedObject var calendarModel: IOSCalendarStoreModel
    let initialDraft: CalendarEventDraft
    let linkedAlert: InboxEntry?
    let onSaved: (CalendarEventRecord, Bool) -> Void

    var body: some View {
        CalendarEventQuickCreateSheet(
            canReadEvents: calendarModel.permissionStatus.canReadEvents,
            writableCalendars: calendarModel.writableCalendars,
            initialDraft: initialDraft,
            linkedAlert: linkedAlert,
            onConnectCalendar: { calendarModel.connectCalendar() },
            onPrepare: {
                calendarModel.reloadEvents()
                return calendarModel.defaultWritableCalendarID()
            },
            onCreateEvent: { try calendarModel.createEvent(draft: $0) },
            onSaved: onSaved
        )
    }
}

/// Thin compatibility wrapper forwarding to `Features/Today/CalendarAlertLinkSheet`.
struct IOSLinkCalendarEventSheet: View {
    @ObservedObject var calendarModel: IOSCalendarStoreModel
    let alert: InboxEntry
    let onSelect: (CalendarEventRecord) -> Void

    var body: some View {
        CalendarAlertLinkSheet(
            canReadEvents: calendarModel.permissionStatus.canReadEvents,
            alert: alert,
            onConnectCalendar: { calendarModel.connectCalendar() },
            onFetchUpcomingEvents: { calendarModel.fetchUpcomingEventsForPicker() },
            onSelect: onSelect
        )
    }
}
