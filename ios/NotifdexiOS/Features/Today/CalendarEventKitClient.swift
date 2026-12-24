import EventKit
import Foundation
import NotifdexCore
import SwiftUI
import UIKit

@MainActor
protocol CalendarEventKitProviding: AnyObject {
    func authorizationStatus() -> CalendarPermissionStatus
    func requestFullAccess() async throws -> Bool
    func startObservingChanges(_ onChange: @escaping @MainActor () -> Void)
    func fetchCalendarsAndEvents(window: (start: Date, end: Date)) -> (calendars: [CalendarSourceSummary], events: [CalendarEventRecord])
    func defaultWritableCalendarID(fallbackCalendars: [CalendarSourceSummary]) -> String
    func createEvent(draft: CalendarEventDraft) throws -> CalendarEventRecord
    func fetchUpcomingEvents(window: (start: Date, end: Date)) -> [CalendarEventRecord]
    func openSystemSettings()
}

/// Lazily initializes `EKEventStore` only when a calendar API is actually invoked.
@MainActor
final class LiveCalendarEventKitClient: CalendarEventKitProviding {
    private var backingEventStore: EKEventStore?
    private var changeObserver: NSObjectProtocol?

    init() {}

    deinit {
        if let changeObserver {
            NotificationCenter.default.removeObserver(changeObserver)
        }
    }

    var hasCreatedEventStore: Bool {
        backingEventStore != nil
    }

    private func ensureEventStore() -> EKEventStore {
        if let backingEventStore {
            return backingEventStore
        }
        let store = EKEventStore()
        backingEventStore = store
        return store
    }

    func authorizationStatus() -> CalendarPermissionStatus {
        Self.mapStatus(EKEventStore.authorizationStatus(for: .event))
    }

    func requestFullAccess() async throws -> Bool {
        let store = ensureEventStore()
        let granted = try await store.requestFullAccessToEvents()
        if granted {
            store.reset()
        }
        return granted
    }

    func startObservingChanges(_ onChange: @escaping @MainActor () -> Void) {
        guard changeObserver == nil else { return }
        let store = ensureEventStore()
        changeObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged,
            object: store,
            queue: .main
        ) { _ in
            Task { @MainActor in
                onChange()
            }
        }
    }

    func fetchCalendarsAndEvents(
        window: (start: Date, end: Date)
    ) -> (calendars: [CalendarSourceSummary], events: [CalendarEventRecord]) {
        let store = ensureEventStore()
        let ekCalendars = store.calendars(for: .event)
        let summaries = ekCalendars.map { cal in
            CalendarSourceSummary(
                id: cal.calendarIdentifier,
                title: cal.title,
                sourceTitle: cal.source?.title ?? "Other",
                colorHex: Self.hexString(from: cal.cgColor),
                isSubscribed: cal.isSubscribed,
                allowsContentModifications: cal.allowsContentModifications
            )
        }
        guard !ekCalendars.isEmpty else {
            return (summaries, [])
        }
        let predicate = store.predicateForEvents(withStart: window.start, end: window.end, calendars: ekCalendars)
        let events = store.events(matching: predicate).compactMap { Self.record(from: $0) }
        return (summaries, events)
    }

    func defaultWritableCalendarID(fallbackCalendars: [CalendarSourceSummary]) -> String {
        let store = ensureEventStore()
        if let def = store.defaultCalendarForNewEvents, def.allowsContentModifications {
            return def.calendarIdentifier
        }
        return fallbackCalendars.first(where: \.allowsContentModifications)?.id ?? ""
    }

    func createEvent(draft: CalendarEventDraft) throws -> CalendarEventRecord {
        let status = authorizationStatus()
        guard status.canReadEvents else {
            throw StoreError(description: "Calendar access is required to create events.")
        }
        guard draft.isValid else {
            throw StoreError(description: "Enter an event title and choose a calendar.")
        }
        let store = ensureEventStore()
        guard let cal = store.calendar(withIdentifier: draft.calendarID), cal.allowsContentModifications else {
            throw StoreError(description: "Selected calendar is read-only or unavailable.")
        }
        let ekEvent = EKEvent(eventStore: store)
        ekEvent.calendar = cal
        ekEvent.title = draft.trimmedTitle
        ekEvent.isAllDay = draft.isAllDay
        ekEvent.startDate = draft.startDate
        ekEvent.endDate = draft.endDate
        let loc = draft.location.trimmingCharacters(in: .whitespacesAndNewlines)
        if !loc.isEmpty { ekEvent.location = loc }
        let notes = draft.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !notes.isEmpty { ekEvent.notes = notes }
        try store.save(ekEvent, span: .thisEvent, commit: true)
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

    func fetchUpcomingEvents(window: (start: Date, end: Date)) -> [CalendarEventRecord] {
        guard authorizationStatus().canReadEvents else { return [] }
        let store = ensureEventStore()
        let ekCalendars = store.calendars(for: .event)
        guard !ekCalendars.isEmpty else { return [] }
        let predicate = store.predicateForEvents(withStart: window.start, end: window.end, calendars: ekCalendars)
        return store.events(matching: predicate)
            .compactMap { Self.record(from: $0) }
            .sorted { $0.startDate < $1.startDate }
    }

    func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    static func mapStatus(_ status: EKAuthorizationStatus) -> CalendarPermissionStatus {
        switch status {
        case .notDetermined: .notDetermined
        case .fullAccess: .fullAccess
        case .writeOnly: .writeOnly
        case .denied: .denied
        case .restricted: .restricted
        @unknown default: .denied
        }
    }

    static func record(from event: EKEvent) -> CalendarEventRecord? {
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
            location: event.location?.trimmingCharacters(in: .whitespacesAndNewlines).todayNilIfEmpty,
            notes: event.notes?.trimmingCharacters(in: .whitespacesAndNewlines).todayNilIfEmpty,
            urlString: event.url?.absoluteString,
            attendees: attendees,
            participationStatus: selfStatus
        )
    }

    static func hexString(from cgColor: CGColor?) -> String {
        guard let cgColor, let components = cgColor.components, components.count >= 3 else {
            return "#4285F4"
        }
        let r = Int(round(components[0] * 255))
        let g = Int(round(components[1] * 255))
        let b = Int(round(components[2] * 255))
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

extension String {
    var todayNilIfEmpty: String? { isEmpty ? nil : self }
}

extension Color {
    init(todayHex: String) {
        let cleaned = todayHex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r, g, b: Double
        if cleaned.count == 6 {
            r = Double((int >> 16) & 0xFF) / 255.0
            g = Double((int >> 8) & 0xFF) / 255.0
            b = Double(int & 0xFF) / 255.0
        } else {
            r = 0.26
            g = 0.52
            b = 0.96
        }
        self.init(red: r, green: g, blue: b)
    }
}
