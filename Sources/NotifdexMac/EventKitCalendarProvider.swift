#if os(macOS)
import AppKit
import EventKit
import Foundation
import NotifdexCore

public struct CalendarFetchResult: Sendable {
    public let permissionStatus: CalendarPermissionStatus
    public let calendars: [CalendarSourceSummary]
    public let events: [CalendarEventRecord]

    public init(
        permissionStatus: CalendarPermissionStatus,
        calendars: [CalendarSourceSummary],
        events: [CalendarEventRecord]
    ) {
        self.permissionStatus = permissionStatus
        self.calendars = calendars
        self.events = events
    }
}

public protocol CalendarDataProviding: AnyObject, Sendable {
    func authorizationStatus() -> CalendarPermissionStatus
    func requestFullAccess() async throws -> CalendarPermissionStatus
    func fetchCalendarsAndEvents(from startDate: Date, to endDate: Date) -> CalendarFetchResult
    func defaultWritableCalendarID() -> String?
    func createEvent(draft: CalendarEventDraft) throws -> CalendarEventRecord
    func startObservingChanges(_ onChange: @escaping @Sendable () -> Void)
    func stopObservingChanges()
}

public final class EventKitCalendarProvider: CalendarDataProviding, @unchecked Sendable {
    private let eventStore: EKEventStore
    private let lock = NSLock()
    private var changeObserver: NSObjectProtocol?

    public init(eventStore: EKEventStore = EKEventStore()) {
        self.eventStore = eventStore
    }

    deinit {
        stopObservingChanges()
    }

    public func authorizationStatus() -> CalendarPermissionStatus {
        Self.mapAuthorizationStatus(EKEventStore.authorizationStatus(for: .event))
    }

    public func requestFullAccess() async throws -> CalendarPermissionStatus {
        let granted = try await eventStore.requestFullAccessToEvents()
        if granted {
            eventStore.reset()
        }
        return authorizationStatus()
    }

    public func fetchCalendarsAndEvents(from startDate: Date, to endDate: Date) -> CalendarFetchResult {
        let status = authorizationStatus()
        guard status.canReadEvents else {
            return CalendarFetchResult(permissionStatus: status, calendars: [], events: [])
        }

        let ekCalendars = eventStore.calendars(for: .event)
        let summaries: [CalendarSourceSummary] = ekCalendars.map { cal in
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
            return CalendarFetchResult(permissionStatus: status, calendars: [], events: [])
        }

        let predicate = eventStore.predicateForEvents(
            withStart: startDate,
            end: endDate,
            calendars: ekCalendars
        )
        let ekEvents = eventStore.events(matching: predicate)
        let records: [CalendarEventRecord] = ekEvents.compactMap { event in
            guard let start = event.startDate, let end = event.endDate else { return nil }
            let cal = event.calendar
            let calendarID = cal?.calendarIdentifier ?? ""
            let calendarTitle = cal?.title ?? "Calendar"
            let sourceTitle = cal?.source?.title ?? "Other"
            let colorHex = Self.hexString(from: cal?.cgColor)

            // Combine eventIdentifier + occurrence timestamp so recurring occurrences have distinct IDs.
            let baseID = event.eventIdentifier ?? event.calendarItemIdentifier
            let occurrenceID = "\(baseID)@\(Int64(start.timeIntervalSince1970))"

            let attendees: [CalendarAttendeeRecord] = (event.attendees ?? []).enumerated().map { idx, participant in
                let rawName = participant.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let email = Self.extractEmail(from: participant.url)
                let displayName = rawName.isEmpty ? (email ?? "Attendee") : rawName
                return CalendarAttendeeRecord(
                    id: "\(occurrenceID):att:\(idx)",
                    name: displayName,
                    email: email,
                    status: Self.mapParticipantStatus(participant.participantStatus),
                    isCurrentUser: participant.isCurrentUser
                )
            }

            let selfStatus: CalendarParticipationStatus = attendees
                .first(where: \.isCurrentUser)?.status ?? .unknown

            return CalendarEventRecord(
                id: occurrenceID,
                externalUID: event.calendarItemExternalIdentifier,
                title: event.title ?? "",
                startDate: start,
                endDate: end,
                isAllDay: event.isAllDay,
                calendarID: calendarID,
                calendarTitle: calendarTitle,
                sourceTitle: sourceTitle,
                colorHex: colorHex,
                location: Self.nonEmptyTrimmed(event.location),
                notes: Self.nonEmptyTrimmed(event.notes),
                urlString: event.url?.absoluteString,
                attendees: attendees,
                participationStatus: selfStatus
            )
        }

        return CalendarFetchResult(
            permissionStatus: status,
            calendars: summaries,
            events: records
        )
    }

    public func defaultWritableCalendarID() -> String? {
        guard authorizationStatus().canReadEvents else { return nil }
        if let defaultCal = eventStore.defaultCalendarForNewEvents, defaultCal.allowsContentModifications {
            return defaultCal.calendarIdentifier
        }
        return eventStore.calendars(for: .event).first(where: \.allowsContentModifications)?.calendarIdentifier
    }

    public func createEvent(draft: CalendarEventDraft) throws -> CalendarEventRecord {
        let status = authorizationStatus()
        guard status.canReadEvents else {
            throw StoreError(description: "Calendar access is required to create events.", operation: "create_calendar_event")
        }
        guard draft.isValid else {
            throw StoreError(description: "Enter an event title and choose a writable calendar.", operation: "create_calendar_event")
        }
        guard let targetCalendar = eventStore.calendar(withIdentifier: draft.calendarID),
              targetCalendar.allowsContentModifications else {
            throw StoreError(description: "Selected calendar is read-only or unavailable.", operation: "create_calendar_event")
        }

        let ekEvent = EKEvent(eventStore: eventStore)
        ekEvent.calendar = targetCalendar
        ekEvent.title = draft.trimmedTitle
        ekEvent.isAllDay = draft.isAllDay
        ekEvent.startDate = draft.startDate
        ekEvent.endDate = draft.endDate
        let trimmedLocation = draft.location.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedLocation.isEmpty {
            ekEvent.location = trimmedLocation
        }
        let trimmedNotes = draft.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedNotes.isEmpty {
            ekEvent.notes = trimmedNotes
        }

        try eventStore.save(ekEvent, span: .thisEvent, commit: true)

        let start = ekEvent.startDate ?? draft.startDate
        let end = ekEvent.endDate ?? draft.endDate
        let baseID = ekEvent.eventIdentifier ?? ekEvent.calendarItemIdentifier
        let occurrenceID = "\(baseID)@\(Int64(start.timeIntervalSince1970))"

        return CalendarEventRecord(
            id: occurrenceID,
            externalUID: ekEvent.calendarItemExternalIdentifier,
            title: ekEvent.title ?? draft.trimmedTitle,
            startDate: start,
            endDate: end,
            isAllDay: ekEvent.isAllDay,
            calendarID: targetCalendar.calendarIdentifier,
            calendarTitle: targetCalendar.title,
            sourceTitle: targetCalendar.source?.title ?? "Other",
            colorHex: Self.hexString(from: targetCalendar.cgColor),
            location: Self.nonEmptyTrimmed(ekEvent.location),
            notes: Self.nonEmptyTrimmed(ekEvent.notes),
            urlString: ekEvent.url?.absoluteString,
            attendees: [],
            participationStatus: .accepted
        )
    }

    public func startObservingChanges(_ onChange: @escaping @Sendable () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        if let existing = changeObserver {
            NotificationCenter.default.removeObserver(existing)
        }
        changeObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged,
            object: eventStore,
            queue: nil
        ) { _ in
            onChange()
        }
    }

    public func stopObservingChanges() {
        lock.lock()
        defer { lock.unlock() }
        if let existing = changeObserver {
            NotificationCenter.default.removeObserver(existing)
            changeObserver = nil
        }
    }

    public static func openCalendarPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            NSWorkspace.shared.open(url)
        }
    }

    public static func openInternetAccountsSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Internet-Accounts-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    public static func openAppleCalendarApp() {
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
            let config = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.openApplication(at: appURL, configuration: config)
        }
    }

    private static func mapAuthorizationStatus(_ status: EKAuthorizationStatus) -> CalendarPermissionStatus {
        switch status {
        case .notDetermined: .notDetermined
        case .fullAccess: .fullAccess
        case .writeOnly: .writeOnly
        case .denied: .denied
        case .restricted: .restricted
        @unknown default: .denied
        }
    }

    private static func mapParticipantStatus(_ status: EKParticipantStatus) -> CalendarParticipationStatus {
        switch status {
        case .accepted: .accepted
        case .declined: .declined
        case .tentative: .tentative
        case .pending: .pending
        default: .unknown
        }
    }

    private static func extractEmail(from url: URL) -> String? {
        let absolute = url.absoluteString
        if absolute.lowercased().hasPrefix("mailto:") {
            let email = String(absolute.dropFirst("mailto:".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return email.isEmpty ? nil : email
        }
        return nil
    }

    private static func nonEmptyTrimmed(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func hexString(from cgColor: CGColor?) -> String {
        guard let cgColor,
              let nsColor = NSColor(cgColor: cgColor)?.usingColorSpace(.sRGB) else {
            return "#4285F4"
        }
        let r = Int(round(nsColor.redComponent * 255))
        let g = Int(round(nsColor.greenComponent * 255))
        let b = Int(round(nsColor.blueComponent * 255))
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}
#endif
