import Foundation

public enum CalendarPermissionStatus: String, Codable, Equatable, Hashable, Sendable {
    case notDetermined = "not_determined"
    case fullAccess = "full_access"
    case writeOnly = "write_only"
    case denied = "denied"
    case restricted = "restricted"

    public var canReadEvents: Bool {
        self == .fullAccess
    }
}

public enum CalendarTimeRange: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case today = "today"
    case next7Days = "next_7_days"
    case next14Days = "next_14_days"
    case next30Days = "next_30_days"

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .today: "Today"
        case .next7Days: "7 Days"
        case .next14Days: "14 Days"
        case .next30Days: "30 Days"
        }
    }

    public var dayCount: Int {
        switch self {
        case .today: 1
        case .next7Days: 7
        case .next14Days: 14
        case .next30Days: 30
        }
    }
}

public enum CalendarParticipationStatus: String, Codable, Equatable, Hashable, Sendable {
    case unknown
    case pending
    case accepted
    case declined
    case tentative
}

public struct CalendarAttendeeRecord: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let email: String?
    public let status: CalendarParticipationStatus
    public let isCurrentUser: Bool

    public init(
        id: String,
        name: String,
        email: String? = nil,
        status: CalendarParticipationStatus = .unknown,
        isCurrentUser: Bool = false
    ) {
        self.id = id
        self.name = name
        self.email = email
        self.status = status
        self.isCurrentUser = isCurrentUser
    }
}

public struct CalendarSourceSummary: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let sourceTitle: String
    public let colorHex: String
    public let isSubscribed: Bool
    public let allowsContentModifications: Bool

    public init(
        id: String,
        title: String,
        sourceTitle: String,
        colorHex: String,
        isSubscribed: Bool = false,
        allowsContentModifications: Bool = true
    ) {
        self.id = id
        self.title = title
        self.sourceTitle = sourceTitle
        self.colorHex = colorHex
        self.isSubscribed = isSubscribed
        self.allowsContentModifications = allowsContentModifications
    }
}

public struct CalendarSourceGroup: Identifiable, Equatable, Sendable {
    public let sourceTitle: String
    public let calendars: [CalendarSourceSummary]

    public var id: String { sourceTitle }

    public init(sourceTitle: String, calendars: [CalendarSourceSummary]) {
        self.sourceTitle = sourceTitle
        self.calendars = calendars
    }
}

public struct CalendarEventRecord: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let externalUID: String?
    public let title: String
    public let startDate: Date
    public let endDate: Date
    public let isAllDay: Bool
    public let calendarID: String
    public let calendarTitle: String
    public let sourceTitle: String
    public let colorHex: String
    public let location: String?
    public let notes: String?
    public let urlString: String?
    public let attendees: [CalendarAttendeeRecord]
    public let participationStatus: CalendarParticipationStatus

    public init(
        id: String,
        externalUID: String? = nil,
        title: String,
        startDate: Date,
        endDate: Date,
        isAllDay: Bool = false,
        calendarID: String,
        calendarTitle: String,
        sourceTitle: String,
        colorHex: String = "#4285F4",
        location: String? = nil,
        notes: String? = nil,
        urlString: String? = nil,
        attendees: [CalendarAttendeeRecord] = [],
        participationStatus: CalendarParticipationStatus = .unknown
    ) {
        self.id = id
        self.externalUID = externalUID
        self.title = title
        self.startDate = startDate
        self.endDate = endDate
        self.isAllDay = isAllDay
        self.calendarID = calendarID
        self.calendarTitle = calendarTitle
        self.sourceTitle = sourceTitle
        self.colorHex = colorHex
        self.location = location
        self.notes = notes
        self.urlString = urlString
        self.attendees = attendees
        self.participationStatus = participationStatus
    }

    public var meetingURL: URL? {
        CalendarMeetingLinkExtractor.extract(
            urlString: urlString,
            location: location,
            notes: notes
        )
    }

    public var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "(No title)" : trimmed
    }

    public var linkKey: CalendarEventLinkKey {
        CalendarEventLinkKey(event: self)
    }
}

/// Cross-device stable key identifying a specific occurrence of a calendar event.
public struct CalendarEventLinkKey: Hashable, Codable, Sendable {
    public let externalEventUID: String
    public let occurrenceStartAt: Double

    public init(externalEventUID: String, occurrenceStartAt: Double) {
        self.externalEventUID = externalEventUID
        self.occurrenceStartAt = floor(occurrenceStartAt)
    }

    public init(event: CalendarEventRecord) {
        let uid = (event.externalUID?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? event.id
        self.externalEventUID = uid
        self.occurrenceStartAt = floor(event.startDate.timeIntervalSince1970)
    }
}

/// Persisted link between a captured Notifdex observation/follow-up and a calendar event occurrence.
public struct CalendarEventLink: Identifiable, Equatable, Hashable, Sendable {
    public let observationID: Int64
    public let externalEventUID: String
    public let occurrenceStartAt: Double
    public let eventEndAt: Double
    public let eventTitle: String
    public let calendarTitle: String
    public let sourceTitle: String
    public let colorHex: String
    public let isAllDay: Bool
    public let linkedAt: Double

    public var id: String {
        "\(observationID):\(externalEventUID):\(Int64(occurrenceStartAt))"
    }

    public var key: CalendarEventLinkKey {
        CalendarEventLinkKey(externalEventUID: externalEventUID, occurrenceStartAt: occurrenceStartAt)
    }

    public var startDate: Date {
        Date(timeIntervalSince1970: occurrenceStartAt)
    }

    public var endDate: Date {
        Date(timeIntervalSince1970: eventEndAt)
    }

    public init(
        observationID: Int64,
        externalEventUID: String,
        occurrenceStartAt: Double,
        eventEndAt: Double,
        eventTitle: String,
        calendarTitle: String,
        sourceTitle: String = "",
        colorHex: String = "#4285F4",
        isAllDay: Bool = false,
        linkedAt: Double = Date().timeIntervalSince1970
    ) {
        self.observationID = observationID
        self.externalEventUID = externalEventUID
        self.occurrenceStartAt = floor(occurrenceStartAt)
        self.eventEndAt = floor(eventEndAt)
        self.eventTitle = eventTitle
        self.calendarTitle = calendarTitle
        self.sourceTitle = sourceTitle
        self.colorHex = colorHex
        self.isAllDay = isAllDay
        self.linkedAt = linkedAt
    }

    public init(observationID: Int64, event: CalendarEventRecord, linkedAt: Double = Date().timeIntervalSince1970) {
        let key = CalendarEventLinkKey(event: event)
        self.init(
            observationID: observationID,
            externalEventUID: key.externalEventUID,
            occurrenceStartAt: key.occurrenceStartAt,
            eventEndAt: event.endDate.timeIntervalSince1970,
            eventTitle: event.displayTitle,
            calendarTitle: event.calendarTitle,
            sourceTitle: event.sourceTitle,
            colorHex: event.colorHex,
            isAllDay: event.isAllDay,
            linkedAt: linkedAt
        )
    }
}

/// Draft payload for quick-creating a new calendar event via EventKit (standalone or from an alert/follow-up).
public struct CalendarEventDraft: Equatable, Sendable {
    public var title: String
    public var startDate: Date
    public var durationMinutes: Int
    public var isAllDay: Bool
    public var calendarID: String
    public var location: String
    public var notes: String
    public var alsoScheduleFollowUp: Bool

    public var endDate: Date {
        if isAllDay {
            return Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: startDate))
                ?? startDate.addingTimeInterval(86_400)
        }
        return startDate.addingTimeInterval(Double(max(15, durationMinutes)) * 60.0)
    }

    public var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var isValid: Bool {
        !trimmedTitle.isEmpty && !calendarID.isEmpty
    }

    public init(
        title: String = "",
        startDate: Date = CalendarEventDraft.nextRoundedHour(from: Date()),
        durationMinutes: Int = 30,
        isAllDay: Bool = false,
        calendarID: String = "",
        location: String = "",
        notes: String = "",
        alsoScheduleFollowUp: Bool = false
    ) {
        self.title = title
        self.startDate = startDate
        self.durationMinutes = durationMinutes
        self.isAllDay = isAllDay
        self.calendarID = calendarID
        self.location = location
        self.notes = notes
        self.alsoScheduleFollowUp = alsoScheduleFollowUp
    }

    public static func nextRoundedHour(from now: Date, calendar: Calendar = .current) -> Date {
        let components = calendar.dateComponents([.year, .month, .day, .hour], from: now)
        let currentHour = calendar.date(from: components) ?? now
        return calendar.date(byAdding: .hour, value: 1, to: currentHour) ?? now.addingTimeInterval(3600)
    }

    public static func suggested(
        from alert: InboxEntry,
        defaultCalendarID: String,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> CalendarEventDraft {
        let rawTitle = alert.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let title: String
        if !alert.personName.isEmpty && !rawTitle.isEmpty && !rawTitle.localizedCaseInsensitiveContains(alert.personName) {
            title = "\(alert.personName): \(rawTitle)"
        } else if !rawTitle.isEmpty {
            title = rawTitle
        } else if !alert.personName.isEmpty {
            title = "Follow up with \(alert.personName)"
        } else {
            title = "Follow up (\(alert.app))"
        }

        let start: Date
        if let dueAt = alert.dueAt, !alert.done {
            let dueDate = Date(timeIntervalSince1970: dueAt)
            start = dueDate > now ? dueDate : nextRoundedHour(from: now, calendar: calendar)
        } else {
            start = nextRoundedHour(from: now, calendar: calendar)
        }

        var noteLines: [String] = []
        if !alert.personName.isEmpty {
            noteLines.append("Contact: \(alert.personName)")
        }
        noteLines.append("Source: \(alert.app)")
        if !alert.subtitle.isEmpty {
            noteLines.append(alert.subtitle)
        }
        if !alert.body.isEmpty {
            noteLines.append(alert.body)
        }

        return CalendarEventDraft(
            title: title,
            startDate: start,
            durationMinutes: 30,
            isAllDay: false,
            calendarID: defaultCalendarID,
            location: "",
            notes: noteLines.joined(separator: "\n"),
            alsoScheduleFollowUp: alert.dueAt == nil || alert.done
        )
    }
}

public struct CalendarAgendaPreferences: Equatable, Sendable {
    private enum Keys {
        static let enabled = "notifdex.calendar.enabled"
        static let excludedCalendarIDs = "notifdex.calendar.excludedCalendarIDs"
        static let timeRange = "notifdex.calendar.timeRange"
        static let showFollowUps = "notifdex.calendar.showFollowUps"
        static let showDeclinedEvents = "notifdex.calendar.showDeclinedEvents"
    }

    public var enabled: Bool
    public var excludedCalendarIDs: Set<String>
    public var timeRange: CalendarTimeRange
    public var showFollowUps: Bool
    public var showDeclinedEvents: Bool

    public init(
        enabled: Bool = false,
        excludedCalendarIDs: Set<String> = [],
        timeRange: CalendarTimeRange = .next7Days,
        showFollowUps: Bool = true,
        showDeclinedEvents: Bool = false
    ) {
        self.enabled = enabled
        self.excludedCalendarIDs = excludedCalendarIDs
        self.timeRange = timeRange
        self.showFollowUps = showFollowUps
        self.showDeclinedEvents = showDeclinedEvents
    }

    public static func load(from defaults: UserDefaults = .standard) -> CalendarAgendaPreferences {
        let enabled = defaults.bool(forKey: Keys.enabled)
        let excluded = Set(defaults.stringArray(forKey: Keys.excludedCalendarIDs) ?? [])
        let timeRange = defaults.string(forKey: Keys.timeRange).flatMap(CalendarTimeRange.init(rawValue:)) ?? .next7Days
        let showFollowUps = defaults.object(forKey: Keys.showFollowUps) == nil
            ? true
            : defaults.bool(forKey: Keys.showFollowUps)
        let showDeclinedEvents = defaults.bool(forKey: Keys.showDeclinedEvents)
        return CalendarAgendaPreferences(
            enabled: enabled,
            excludedCalendarIDs: excluded,
            timeRange: timeRange,
            showFollowUps: showFollowUps,
            showDeclinedEvents: showDeclinedEvents
        )
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: Keys.enabled)
        defaults.set(excludedCalendarIDs.sorted(), forKey: Keys.excludedCalendarIDs)
        defaults.set(timeRange.rawValue, forKey: Keys.timeRange)
        defaults.set(showFollowUps, forKey: Keys.showFollowUps)
        defaults.set(showDeclinedEvents, forKey: Keys.showDeclinedEvents)
    }
}

public enum CalendarAgendaItem: Identifiable, Equatable {
    case event(CalendarEventRecord)
    case followUp(InboxEntry)

    public var id: String { stableID }

    public var stableID: String {
        switch self {
        case .event(let record): "event:\(record.id)"
        case .followUp(let entry): "followup:\(entry.id)"
        }
    }

    public var sortDate: Date {
        switch self {
        case .event(let record): record.startDate
        case .followUp(let entry): Date(timeIntervalSince1970: entry.dueAt ?? entry.capturedAt)
        }
    }

    public var sortTitle: String {
        switch self {
        case .event(let record): record.displayTitle
        case .followUp(let entry): entry.title
        }
    }
}

public struct CalendarAgendaDaySection: Identifiable, Equatable {
    public let dayStart: Date
    public let isToday: Bool
    public let isTomorrow: Bool
    public let allDayEvents: [CalendarEventRecord]
    public let items: [CalendarAgendaItem]

    public var id: Double { dayStart.timeIntervalSince1970 }

    public var totalCount: Int {
        allDayEvents.count + items.count
    }

    public init(
        dayStart: Date,
        isToday: Bool,
        isTomorrow: Bool,
        allDayEvents: [CalendarEventRecord],
        items: [CalendarAgendaItem]
    ) {
        self.dayStart = dayStart
        self.isToday = isToday
        self.isTomorrow = isTomorrow
        self.allDayEvents = allDayEvents
        self.items = items
    }
}

public struct CalendarAgendaNextUp: Equatable {
    public enum State: Equatable, Sendable {
        case inProgress
        case upcoming
    }

    public let state: State
    public let event: CalendarEventRecord?
    public let followUp: InboxEntry?

    public init(state: State, event: CalendarEventRecord? = nil, followUp: InboxEntry? = nil) {
        self.state = state
        self.event = event
        self.followUp = followUp
    }
}

public struct CalendarAgendaSnapshot: Equatable {
    public let windowStart: Date
    public let windowEnd: Date
    public let nextUp: CalendarAgendaNextUp?
    public let overdueFollowUps: [InboxEntry]
    public let daySections: [CalendarAgendaDaySection]
    public let visibleEventCount: Int
    public let visibleFollowUpCount: Int

    public var isEmpty: Bool {
        overdueFollowUps.isEmpty && daySections.isEmpty
    }

    public init(
        windowStart: Date,
        windowEnd: Date,
        nextUp: CalendarAgendaNextUp?,
        overdueFollowUps: [InboxEntry],
        daySections: [CalendarAgendaDaySection],
        visibleEventCount: Int,
        visibleFollowUpCount: Int
    ) {
        self.windowStart = windowStart
        self.windowEnd = windowEnd
        self.nextUp = nextUp
        self.overdueFollowUps = overdueFollowUps
        self.daySections = daySections
        self.visibleEventCount = visibleEventCount
        self.visibleFollowUpCount = visibleFollowUpCount
    }
}

public enum CalendarMeetingLinkExtractor {
    private static let allowedHosts: [String] = [
        "zoom.us",
        "meet.google.com",
        "teams.microsoft.com",
        "teams.live.com",
        "webex.com",
        "facetime.apple.com",
        "meet.jit.si",
        "whereby.com",
        "around.co",
        "cal.com"
    ]

    public static func extract(urlString: String?, location: String?, notes: String?) -> URL? {
        for candidate in [urlString, location, notes] {
            guard let text = candidate, !text.isEmpty else { continue }
            if let found = firstSafeMeetingURL(in: text) {
                return found
            }
        }
        return nil
    }

    private static func firstSafeMeetingURL(in text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        for match in detector.matches(in: text, options: [], range: range) {
            guard let url = match.url,
                  url.scheme?.lowercased() == "https",
                  let host = url.host?.lowercased(),
                  isAllowedMeetingHost(host) else {
                continue
            }
            return url
        }
        return nil
    }

    private static func isAllowedMeetingHost(_ host: String) -> Bool {
        allowedHosts.contains { allowed in
            host == allowed || host.hasSuffix(".\(allowed)")
        }
    }
}

public struct CalendarMonthGridDay: Identifiable, Equatable, Sendable {
    public let date: Date
    public let isInDisplayedMonth: Bool

    public var id: Double { date.timeIntervalSince1970 }

    public init(date: Date, isInDisplayedMonth: Bool) {
        self.date = date
        self.isInDisplayedMonth = isInDisplayedMonth
    }
}

public enum CalendarAgendaBuilder {
    public static func window(
        for timeRange: CalendarTimeRange,
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> (start: Date, end: Date) {
        let startOfToday = calendar.startOfDay(for: referenceDate)
        let windowEnd = calendar.date(byAdding: .day, value: timeRange.dayCount, to: startOfToday)
            ?? startOfToday.addingTimeInterval(Double(timeRange.dayCount) * 86_400)
        return (startOfToday, windowEnd)
    }

    /// Returns a complete 7-column grid of days covering the calendar month of `monthDate`,
    /// padded with leading/trailing days so every row has 7 cells aligned to `calendar.firstWeekday`.
    public static func monthGridDays(
        for monthDate: Date,
        calendar: Calendar = .current
    ) -> [CalendarMonthGridDay] {
        let comps = calendar.dateComponents([.year, .month], from: monthDate)
        guard let monthStart = calendar.date(from: comps),
              let dayRange = calendar.range(of: .day, in: .month, for: monthStart) else {
            return []
        }

        let firstWeekdayOfMonth = calendar.component(.weekday, from: monthStart)
        let leadingPad = (firstWeekdayOfMonth - calendar.firstWeekday + 7) % 7
        let totalMonthDays = dayRange.count
        let totalCells = ((leadingPad + totalMonthDays + 6) / 7) * 7

        guard let gridStart = calendar.date(byAdding: .day, value: -leadingPad, to: monthStart) else {
            return []
        }

        return (0..<totalCells).compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: offset, to: gridStart) else { return nil }
            let dayStart = calendar.startOfDay(for: day)
            let inMonth = calendar.component(.month, from: dayStart) == comps.month
                && calendar.component(.year, from: dayStart) == comps.year
            return CalendarMonthGridDay(date: dayStart, isInDisplayedMonth: inMonth)
        }
    }

    public static func groupedCalendars(_ calendars: [CalendarSourceSummary]) -> [CalendarSourceGroup] {
        let grouped = Dictionary(grouping: calendars) { item -> String in
            let trimmed = item.sourceTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Other" : trimmed
        }
        return grouped.keys
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            .map { sourceTitle in
                let sortedCalendars = (grouped[sourceTitle] ?? []).sorted {
                    let cmp = $0.title.localizedCaseInsensitiveCompare($1.title)
                    if cmp != .orderedSame { return cmp == .orderedAscending }
                    return $0.id < $1.id
                }
                return CalendarSourceGroup(sourceTitle: sourceTitle, calendars: sortedCalendars)
            }
    }

    public static func build(
        events: [CalendarEventRecord],
        followUps: [InboxEntry],
        preferences: CalendarAgendaPreferences,
        referenceDate: Date = Date(),
        anchorDate: Date? = nil,
        calendar: Calendar = .current
    ) -> CalendarAgendaSnapshot {
        let effectiveAnchor = anchorDate ?? referenceDate
        let (windowStart, windowEnd) = window(
            for: preferences.timeRange,
            referenceDate: effectiveAnchor,
            calendar: calendar
        )
        let todayStart = calendar.startOfDay(for: referenceDate)
        let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart)
            ?? todayStart.addingTimeInterval(86_400)

        let filteredEvents = events.filter { event in
            if preferences.excludedCalendarIDs.contains(event.calendarID) {
                return false
            }
            if !preferences.showDeclinedEvents && event.participationStatus == .declined {
                return false
            }
            // Keep events that overlap [windowStart, windowEnd).
            let effectiveEnd = max(event.endDate, event.startDate)
            if effectiveEnd <= windowStart && event.startDate < windowStart {
                return false
            }
            if event.startDate >= windowEnd {
                return false
            }
            return true
        }

        let openFollowUps: [InboxEntry] = preferences.showFollowUps
            ? followUps.filter { !$0.done && $0.dueAt != nil }
            : []

        var overdueFollowUps: [InboxEntry] = []
        var scheduledFollowUps: [InboxEntry] = []
        for entry in openFollowUps {
            guard let dueAt = entry.dueAt else { continue }
            let dueDate = Date(timeIntervalSince1970: dueAt)
            if dueDate < todayStart {
                overdueFollowUps.append(entry)
            } else if dueDate >= windowStart && dueDate < windowEnd {
                scheduledFollowUps.append(entry)
            }
        }
        overdueFollowUps.sort { ($0.dueAt ?? 0) < ($1.dueAt ?? 0) || ($0.dueAt == $1.dueAt && $0.id < $1.id) }

        var allDayByDay: [Date: [CalendarEventRecord]] = [:]
        var itemsByDay: [Date: [CalendarAgendaItem]] = [:]

        for event in filteredEvents {
            let clampedStart = max(event.startDate, windowStart)
            let dayStart = calendar.startOfDay(for: clampedStart)
            guard dayStart >= windowStart && dayStart < windowEnd else { continue }
            if event.isAllDay {
                allDayByDay[dayStart, default: []].append(event)
            } else {
                itemsByDay[dayStart, default: []].append(.event(event))
            }
        }

        for entry in scheduledFollowUps {
            guard let dueAt = entry.dueAt else { continue }
            let dayStart = calendar.startOfDay(for: Date(timeIntervalSince1970: dueAt))
            guard dayStart >= windowStart && dayStart < windowEnd else { continue }
            itemsByDay[dayStart, default: []].append(.followUp(entry))
        }

        let allDays = Set(allDayByDay.keys).union(itemsByDay.keys).sorted()
        let sections: [CalendarAgendaDaySection] = allDays.map { dayStart in
            let allDay = (allDayByDay[dayStart] ?? []).sorted {
                let cmp = $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return $0.id < $1.id
            }
            let timedItems = (itemsByDay[dayStart] ?? []).sorted { lhs, rhs in
                if lhs.sortDate != rhs.sortDate { return lhs.sortDate < rhs.sortDate }
                let cmp = lhs.sortTitle.localizedCaseInsensitiveCompare(rhs.sortTitle)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return lhs.stableID < rhs.stableID
            }
            return CalendarAgendaDaySection(
                dayStart: dayStart,
                isToday: calendar.isDate(dayStart, inSameDayAs: todayStart),
                isTomorrow: calendar.isDate(dayStart, inSameDayAs: tomorrowStart),
                allDayEvents: allDay,
                items: timedItems
            )
        }

        let nextUp = resolveNextUp(
            events: filteredEvents,
            followUps: scheduledFollowUps,
            referenceDate: referenceDate
        )

        return CalendarAgendaSnapshot(
            windowStart: windowStart,
            windowEnd: windowEnd,
            nextUp: nextUp,
            overdueFollowUps: overdueFollowUps,
            daySections: sections,
            visibleEventCount: filteredEvents.count,
            visibleFollowUpCount: overdueFollowUps.count + scheduledFollowUps.count
        )
    }

    private static func resolveNextUp(
        events: [CalendarEventRecord],
        followUps: [InboxEntry],
        referenceDate: Date
    ) -> CalendarAgendaNextUp? {
        let timedEvents = events.filter { !$0.isAllDay }

        let inProgress = timedEvents
            .filter { $0.startDate <= referenceDate && $0.endDate > referenceDate }
            .sorted { lhs, rhs in
                if lhs.endDate != rhs.endDate { return lhs.endDate < rhs.endDate }
                return lhs.id < rhs.id
            }
        if let active = inProgress.first {
            return CalendarAgendaNextUp(state: .inProgress, event: active)
        }

        let upcoming = timedEvents
            .filter { $0.startDate > referenceDate }
            .sorted { lhs, rhs in
                if lhs.startDate != rhs.startDate { return lhs.startDate < rhs.startDate }
                return lhs.id < rhs.id
            }
        if let nextEvent = upcoming.first {
            return CalendarAgendaNextUp(state: .upcoming, event: nextEvent)
        }

        let upcomingFollowUps = followUps
            .filter { ($0.dueAt ?? 0) >= referenceDate.timeIntervalSince1970 }
            .sorted { ($0.dueAt ?? 0) < ($1.dueAt ?? 0) || ($0.dueAt == $1.dueAt && $0.id < $1.id) }
        if let nextFollowUp = upcomingFollowUps.first {
            return CalendarAgendaNextUp(state: .upcoming, followUp: nextFollowUp)
        }

        return nil
    }

    /// Suggests upcoming calendar events likely related to a captured alert/follow-up
    /// by matching person name, title tokens, and attendees.
    public static func suggestedEvents(
        for alert: InboxEntry,
        in events: [CalendarEventRecord],
        limit: Int = 5
    ) -> [CalendarEventRecord] {
        let personLower = alert.personName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let alertTokens = significantTokens(from: "\(alert.title) \(alert.subtitle) \(alert.body)")

        var scored: [(event: CalendarEventRecord, score: Int)] = []
        for event in events {
            var score = 0
            let titleLower = event.displayTitle.lowercased()
            let notesLower = (event.notes ?? "").lowercased()
            let attendeeNames = event.attendees.map { $0.name.lowercased() }
            let attendeeEmails = event.attendees.compactMap { $0.email?.lowercased() }

            if !personLower.isEmpty {
                if attendeeNames.contains(where: { $0.contains(personLower) || personLower.contains($0) }) {
                    score += 6
                }
                if titleLower.contains(personLower) {
                    score += 5
                }
                if notesLower.contains(personLower) {
                    score += 2
                }
            }

            if !alertTokens.isEmpty {
                let eventTokens = significantTokens(from: "\(titleLower) \(notesLower) \(attendeeEmails.joined(separator: " "))")
                let overlap = alertTokens.intersection(eventTokens).count
                score += min(overlap * 2, 8)
            }

            if score > 0 {
                scored.append((event, score))
            }
        }

        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                if lhs.event.startDate != rhs.event.startDate { return lhs.event.startDate < rhs.event.startDate }
                return lhs.event.id < rhs.event.id
            }
            .prefix(max(0, limit))
            .map(\.event)
    }

    /// Matches event attendees against known Notifdex People by email identity or exact display name.
    public static func matchedPeople(
        for event: CalendarEventRecord,
        people: [PersonRecord],
        identitiesByPerson: [String: [PersonIdentity]]
    ) -> [PersonRecord] {
        guard !event.attendees.isEmpty, !people.isEmpty else { return [] }
        let attendeeEmails = Set(event.attendees.compactMap { $0.email?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
        let attendeeNames = Set(event.attendees.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })

        var matched: [PersonRecord] = []
        for person in people {
            let personName = person.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let identityHandles = Set((identitiesByPerson[person.id] ?? []).map {
                $0.identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            })
            let emailMatch = !attendeeEmails.isDisjoint(with: identityHandles)
            let nameMatch = !personName.isEmpty && attendeeNames.contains(personName)
            if emailMatch || nameMatch {
                matched.append(person)
            }
        }
        return matched.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public static func daysWithActivity(
        snapshot: CalendarAgendaSnapshot,
        calendar: Calendar = .current
    ) -> Set<Date> {
        Set(snapshot.daySections.map { calendar.startOfDay(for: $0.dayStart) })
    }

    private static let stopWords: Set<String> = [
        "the", "and", "for", "with", "from", "that", "this", "have", "your",
        "about", "meeting", "call", "sync", "chat", "sent", "message", "email",
        "re", "fwd", "new", "alert", "notification", "you", "are", "was"
    ]

    private static func significantTokens(from text: String) -> Set<String> {
        let parts = text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
        return Set(parts.filter { $0.count >= 3 && !stopWords.contains($0) })
    }
}
