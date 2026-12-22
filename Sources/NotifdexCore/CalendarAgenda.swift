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

    public init(
        id: String,
        title: String,
        sourceTitle: String,
        colorHex: String,
        isSubscribed: Bool = false
    ) {
        self.id = id
        self.title = title
        self.sourceTitle = sourceTitle
        self.colorHex = colorHex
        self.isSubscribed = isSubscribed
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
        calendar: Calendar = .current
    ) -> CalendarAgendaSnapshot {
        let (windowStart, windowEnd) = window(
            for: preferences.timeRange,
            referenceDate: referenceDate,
            calendar: calendar
        )
        let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: windowStart)
            ?? windowStart.addingTimeInterval(86_400)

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
            if dueDate < windowStart {
                overdueFollowUps.append(entry)
            } else if dueDate < windowEnd {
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
                isToday: calendar.isDate(dayStart, inSameDayAs: windowStart),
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
}
