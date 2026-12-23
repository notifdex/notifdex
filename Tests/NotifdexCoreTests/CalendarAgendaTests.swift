import XCTest
@testable import NotifdexCore

final class CalendarAgendaTests: XCTestCase {
    private var utcCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        let components = DateComponents(
            timeZone: TimeZone(secondsFromGMT: 0),
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute
        )
        return utcCalendar.date(from: components)!
    }

    private func makeEvent(
        id: String,
        title: String,
        start: Date,
        end: Date,
        isAllDay: Bool = false,
        calendarID: String = "cal-work",
        calendarTitle: String = "Work",
        sourceTitle: String = "Google",
        colorHex: String = "#4285F4",
        location: String? = nil,
        notes: String? = nil,
        urlString: String? = nil,
        participationStatus: CalendarParticipationStatus = .accepted
    ) -> CalendarEventRecord {
        CalendarEventRecord(
            id: id,
            externalUID: "uid-\(id)",
            title: title,
            startDate: start,
            endDate: end,
            isAllDay: isAllDay,
            calendarID: calendarID,
            calendarTitle: calendarTitle,
            sourceTitle: sourceTitle,
            colorHex: colorHex,
            location: location,
            notes: notes,
            urlString: urlString,
            attendees: [],
            participationStatus: participationStatus
        )
    }

    private func makeFollowUp(
        id: Int64,
        app: String = "Gmail",
        title: String,
        body: String = "",
        dueAt: Date?,
        done: Bool = false,
        personName: String = ""
    ) -> InboxEntry {
        InboxEntry(
            id: id,
            app: app,
            title: title,
            subtitle: "",
            body: body,
            capturedAt: date(2026, 12, 20, 8, 0).timeIntervalSince1970,
            saved: false,
            dueAt: dueAt?.timeIntervalSince1970,
            done: done,
            personID: personName.isEmpty ? nil : "person-\(id)",
            personName: personName,
            subject: title,
            individuallyHidden: false,
            titleFiltered: false,
            bodyFiltered: false,
            isRead: false,
            isFlagged: false,
            personRuleID: nil
        )
    }

    func testPreferencesDefaultAndRoundTrip() {
        let suiteName = "notifdex.calendar.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let initial = CalendarAgendaPreferences.load(from: defaults)
        XCTAssertFalse(initial.enabled)
        XCTAssertEqual(initial.timeRange, .next7Days)
        XCTAssertTrue(initial.showFollowUps)
        XCTAssertFalse(initial.showDeclinedEvents)
        XCTAssertTrue(initial.excludedCalendarIDs.isEmpty)

        var updated = initial
        updated.enabled = true
        updated.timeRange = .next14Days
        updated.showFollowUps = false
        updated.showDeclinedEvents = true
        updated.excludedCalendarIDs = ["cal-holidays", "cal-birthdays"]
        updated.save(to: defaults)

        let reloaded = CalendarAgendaPreferences.load(from: defaults)
        XCTAssertEqual(reloaded, updated)
    }

    func testAgendaMergesEventsAndFollowUpsChronologicallyAcrossDays() {
        let now = date(2026, 12, 21, 9, 30)
        let events = [
            makeEvent(
                id: "ev-all-day",
                title: "Q4 Planning Week",
                start: date(2026, 12, 21, 0, 0),
                end: date(2026, 12, 22, 0, 0),
                isAllDay: true
            ),
            makeEvent(
                id: "ev-afternoon",
                title: "Design Review",
                start: date(2026, 12, 21, 14, 0),
                end: date(2026, 12, 21, 15, 0)
            ),
            makeEvent(
                id: "ev-morning",
                title: "Standup",
                start: date(2026, 12, 21, 10, 0),
                end: date(2026, 12, 21, 10, 30)
            ),
            makeEvent(
                id: "ev-tomorrow",
                title: "1:1 with Alex",
                start: date(2026, 12, 22, 11, 0),
                end: date(2026, 12, 22, 11, 30),
                sourceTitle: "Outlook"
            ),
            makeEvent(
                id: "ev-far-future",
                title: "Next Month Offsite",
                start: date(2027, 1, 15, 9, 0),
                end: date(2027, 1, 15, 17, 0)
            )
        ]

        let followUps = [
            makeFollowUp(id: 1, title: "Overdue invoice reply", dueAt: date(2026, 12, 19, 17, 0)),
            makeFollowUp(id: 2, title: "Send deck before Design Review", dueAt: date(2026, 12, 21, 12, 0), personName: "Alex"),
            makeFollowUp(id: 3, title: "Completed task", dueAt: date(2026, 12, 21, 11, 0), done: true),
            makeFollowUp(id: 4, title: "No due date", dueAt: nil),
            makeFollowUp(id: 5, title: "Follow up on contract", dueAt: date(2026, 12, 22, 9, 0))
        ]

        let prefs = CalendarAgendaPreferences(
            enabled: true,
            excludedCalendarIDs: [],
            timeRange: .next7Days,
            showFollowUps: true,
            showDeclinedEvents: false
        )

        let snapshot = CalendarAgendaBuilder.build(
            events: events,
            followUps: followUps,
            preferences: prefs,
            referenceDate: now,
            calendar: utcCalendar
        )

        // Overdue follow-up is separated
        XCTAssertEqual(snapshot.overdueFollowUps.map(\.id), [1])

        // Far future event is outside 7-day window; 2 days have items (Dec 21 and Dec 22)
        XCTAssertEqual(snapshot.daySections.count, 2)

        let dec21 = snapshot.daySections[0]
        XCTAssertTrue(dec21.isToday)
        XCTAssertEqual(dec21.allDayEvents.map(\.id), ["ev-all-day"])
        XCTAssertEqual(
            dec21.items.map(\.stableID),
            ["event:ev-morning", "followup:2", "event:ev-afternoon"]
        )

        let dec22 = snapshot.daySections[1]
        XCTAssertFalse(dec22.isToday)
        XCTAssertEqual(
            dec22.items.map(\.stableID),
            ["followup:5", "event:ev-tomorrow"]
        )
    }

    func testAgendaFiltersExcludedCalendarsDeclinedEventsAndFollowUpToggle() {
        let now = date(2026, 12, 21, 9, 0)
        let events = [
            makeEvent(id: "ev-keep", title: "Team Sync", start: date(2026, 12, 21, 10, 0), end: date(2026, 12, 21, 11, 0), calendarID: "cal-work"),
            makeEvent(id: "ev-excluded", title: "Holiday", start: date(2026, 12, 21, 12, 0), end: date(2026, 12, 21, 13, 0), calendarID: "cal-holidays"),
            makeEvent(id: "ev-declined", title: "Optional All Hands", start: date(2026, 12, 21, 15, 0), end: date(2026, 12, 21, 16, 0), calendarID: "cal-work", participationStatus: .declined)
        ]
        let followUps = [
            makeFollowUp(id: 10, title: "Overdue item", dueAt: date(2026, 12, 20, 12, 0)),
            makeFollowUp(id: 11, title: "Today item", dueAt: date(2026, 12, 21, 14, 0))
        ]

        let filteredPrefs = CalendarAgendaPreferences(
            enabled: true,
            excludedCalendarIDs: ["cal-holidays"],
            timeRange: .today,
            showFollowUps: false,
            showDeclinedEvents: false
        )
        let filtered = CalendarAgendaBuilder.build(
            events: events,
            followUps: followUps,
            preferences: filteredPrefs,
            referenceDate: now,
            calendar: utcCalendar
        )
        XCTAssertTrue(filtered.overdueFollowUps.isEmpty)
        XCTAssertEqual(filtered.daySections.count, 1)
        XCTAssertEqual(filtered.daySections[0].items.map(\.stableID), ["event:ev-keep"])

        var includeDeclinedPrefs = filteredPrefs
        includeDeclinedPrefs.showDeclinedEvents = true
        let withDeclined = CalendarAgendaBuilder.build(
            events: events,
            followUps: followUps,
            preferences: includeDeclinedPrefs,
            referenceDate: now,
            calendar: utcCalendar
        )
        XCTAssertEqual(withDeclined.daySections[0].items.map(\.stableID), ["event:ev-keep", "event:ev-declined"])
    }

    func testNextUpPrefersInProgressEventThenUpcomingEventThenFollowUp() {
        let now = date(2026, 12, 21, 10, 15)
        let ended = makeEvent(id: "ended", title: "Early Call", start: date(2026, 12, 21, 9, 0), end: date(2026, 12, 21, 9, 30))
        let inProgress = makeEvent(id: "now", title: "Product Sync", start: date(2026, 12, 21, 10, 0), end: date(2026, 12, 21, 10, 45))
        let upcoming = makeEvent(id: "later", title: "Customer Demo", start: date(2026, 12, 21, 11, 0), end: date(2026, 12, 21, 12, 0))
        let allDay = makeEvent(id: "allday", title: "Release Day", start: date(2026, 12, 21, 0, 0), end: date(2026, 12, 22, 0, 0), isAllDay: true)

        let prefs = CalendarAgendaPreferences(enabled: true)

        let withInProgress = CalendarAgendaBuilder.build(
            events: [ended, allDay, upcoming, inProgress],
            followUps: [],
            preferences: prefs,
            referenceDate: now,
            calendar: utcCalendar
        )
        XCTAssertEqual(withInProgress.nextUp?.event?.id, "now")
        XCTAssertEqual(withInProgress.nextUp?.state, .inProgress)

        let withUpcomingOnly = CalendarAgendaBuilder.build(
            events: [ended, allDay, upcoming],
            followUps: [],
            preferences: prefs,
            referenceDate: now,
            calendar: utcCalendar
        )
        XCTAssertEqual(withUpcomingOnly.nextUp?.event?.id, "later")
        XCTAssertEqual(withUpcomingOnly.nextUp?.state, .upcoming)

        let followUpOnly = CalendarAgendaBuilder.build(
            events: [ended],
            followUps: [makeFollowUp(id: 99, title: "Call Sarah", dueAt: date(2026, 12, 21, 13, 0))],
            preferences: prefs,
            referenceDate: now,
            calendar: utcCalendar
        )
        XCTAssertEqual(followUpOnly.nextUp?.followUp?.id, 99)
        XCTAssertEqual(followUpOnly.nextUp?.state, .upcoming)
    }

    func testMeetingURLExtractionAndSafety() {
        XCTAssertEqual(
            CalendarMeetingLinkExtractor.extract(
                urlString: "https://meet.google.com/abc-defg-hij",
                location: nil,
                notes: nil
            )?.absoluteString,
            "https://meet.google.com/abc-defg-hij"
        )
        XCTAssertEqual(
            CalendarMeetingLinkExtractor.extract(
                urlString: nil,
                location: "Zoom: https://us02web.zoom.us/j/1234567890?pwd=xyz",
                notes: nil
            )?.absoluteString,
            "https://us02web.zoom.us/j/1234567890?pwd=xyz"
        )
        XCTAssertEqual(
            CalendarMeetingLinkExtractor.extract(
                urlString: nil,
                location: "Conference Room B",
                notes: "Join Microsoft Teams Meeting: https://teams.microsoft.com/l/meetup-join/19%3ameeting_abc"
            )?.absoluteString,
            "https://teams.microsoft.com/l/meetup-join/19%3ameeting_abc"
        )
        // Rejects non-HTTPS and non-meeting URLs
        XCTAssertNil(
            CalendarMeetingLinkExtractor.extract(
                urlString: "http://zoom.us/j/12345",
                location: "javascript:alert(1)",
                notes: "https://example.com/docs"
            )
        )
    }

    func testCalendarSourcesGroupedByAccountDeterministically() {
        let calendars = [
            CalendarSourceSummary(id: "3", title: "Work", sourceTitle: "Outlook", colorHex: "#0078D4", isSubscribed: false),
            CalendarSourceSummary(id: "1", title: "Personal", sourceTitle: "iCloud", colorHex: "#34C759", isSubscribed: false),
            CalendarSourceSummary(id: "2", title: "Family", sourceTitle: "iCloud", colorHex: "#FF9500", isSubscribed: false),
            CalendarSourceSummary(id: "4", title: "Team", sourceTitle: "Google", colorHex: "#4285F4", isSubscribed: false)
        ]

        let groups = CalendarAgendaBuilder.groupedCalendars(calendars)
        XCTAssertEqual(groups.map(\.sourceTitle), ["Google", "iCloud", "Outlook"])
        XCTAssertEqual(groups[1].calendars.map(\.title), ["Family", "Personal"])
    }

    func testCalendarEventLinksPersistRoundTripAndUnlinkInCaptureStore() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try CaptureStore(path: dir.appendingPathComponent("calendar.db").path)
        let obsID = try store.recordDirectObservation(
            sourceID: "mac-test",
            originDeviceID: "dev-mac",
            appLabel: "Gmail",
            title: "Q4 Architecture Review",
            subtitle: "Alex Chen",
            body: "Can we review the slides at 2pm?",
            capturedAt: date(2026, 12, 21, 9, 0).timeIntervalSince1970,
            origin: .mac,
            channel: .manualTest
        ).observationID

        let event = makeEvent(
            id: "ev-arch",
            title: "Q4 Architecture Review",
            start: date(2026, 12, 21, 14, 0),
            end: date(2026, 12, 21, 15, 0),
            calendarID: "cal-work",
            calendarTitle: "Work",
            sourceTitle: "Google",
            colorHex: "#4285F4"
        )
        let link = CalendarEventLink(observationID: obsID, event: event)
        try store.linkObservationToCalendarEvent(link)

        let linksForObs = try store.calendarLinks(forObservationID: obsID)
        XCTAssertEqual(linksForObs.count, 1)
        XCTAssertEqual(linksForObs[0].externalEventUID, "uid-ev-arch")
        XCTAssertEqual(linksForObs[0].eventTitle, "Q4 Architecture Review")
        XCTAssertEqual(linksForObs[0].sourceTitle, "Google")

        let linkedEntries = try store.linkedObservations(for: event.linkKey)
        XCTAssertEqual(linkedEntries.map(\.id), [obsID])
        XCTAssertEqual(try store.allCalendarLinks().count, 1)

        try store.unlinkObservationFromCalendarEvent(observationID: obsID, key: event.linkKey)
        XCTAssertTrue(try store.calendarLinks(forObservationID: obsID).isEmpty)
        XCTAssertTrue(try store.linkedObservations(for: event.linkKey).isEmpty)
    }

    func testEventDraftSuggestionAndSmartMatching() {
        let now = date(2026, 12, 21, 10, 15)
        let alert = makeFollowUp(
            id: 42,
            app: "Slack",
            title: "Budget signoff",
            body: "Need final numbers for Q1 budget",
            dueAt: date(2026, 12, 21, 15, 30),
            personName: "Maya Lin"
        )
        let draft = CalendarEventDraft.suggested(
            from: alert,
            defaultCalendarID: "cal-work",
            now: now,
            calendar: utcCalendar
        )
        XCTAssertEqual(draft.title, "Maya Lin: Budget signoff")
        XCTAssertEqual(draft.startDate, date(2026, 12, 21, 15, 30))
        XCTAssertEqual(draft.calendarID, "cal-work")
        XCTAssertTrue(draft.notes.contains("Contact: Maya Lin"))
        XCTAssertTrue(draft.isValid)

        let relevant = CalendarEventRecord(
            id: "ev-budget",
            externalUID: "uid-budget",
            title: "Q1 Budget Review",
            startDate: date(2026, 12, 21, 16, 0),
            endDate: date(2026, 12, 21, 16, 30),
            calendarID: "cal-work",
            calendarTitle: "Work",
            sourceTitle: "Google",
            attendees: [CalendarAttendeeRecord(id: "a1", name: "Maya Lin", email: "maya@acme.com", status: .accepted)]
        )
        let unrelated = makeEvent(
            id: "ev-dentist",
            title: "Dentist Appointment",
            start: date(2026, 12, 21, 11, 0),
            end: date(2026, 12, 21, 12, 0)
        )

        let suggestions = CalendarAgendaBuilder.suggestedEvents(for: alert, in: [unrelated, relevant])
        XCTAssertEqual(suggestions.map(\.id), ["ev-budget"])

        let people = [
            PersonRecord(id: "p1", name: "Maya Lin"),
            PersonRecord(id: "p2", name: "Sam Patel")
        ]
        let identities: [String: [PersonIdentity]] = [
            "p1": [PersonIdentity(id: "i1", platform: "Gmail", identifier: "maya@acme.com")],
            "p2": [PersonIdentity(id: "i2", platform: "Gmail", identifier: "sam@acme.com")]
        ]
        let matched = CalendarAgendaBuilder.matchedPeople(for: relevant, people: people, identitiesByPerson: identities)
        XCTAssertEqual(matched.map(\.id), ["p1"])
    }

    func testMonthGridCoversFullWeeksAndAnchoredAgendaStartsAtSelectedDay() {
        // Dec 2026 starts on Tuesday (weekday 3) and has 31 days -> 2 leading days + 31 + 2 trailing = 35 cells (5 rows)
        let dec2026 = date(2026, 12, 23, 10, 0)
        let grid = CalendarAgendaBuilder.monthGridDays(for: dec2026, calendar: utcCalendar)
        XCTAssertEqual(grid.count % 7, 0)
        XCTAssertEqual(grid.filter(\.isInDisplayedMonth).count, 31)
        XCTAssertEqual(grid.count, 35)

        // Anchoring on Dec 28 shows events from Dec 28 onward, not Dec 23
        let events = [
            makeEvent(id: "ev-23", title: "Today Call", start: date(2026, 12, 23, 14, 0), end: date(2026, 12, 23, 15, 0)),
            makeEvent(id: "ev-28", title: "Future Sync", start: date(2026, 12, 28, 10, 0), end: date(2026, 12, 28, 11, 0))
        ]
        let prefs = CalendarAgendaPreferences(enabled: true, timeRange: .next7Days)
        let anchored = CalendarAgendaBuilder.build(
            events: events,
            followUps: [],
            preferences: prefs,
            referenceDate: dec2026,
            anchorDate: date(2026, 12, 28, 0, 0),
            calendar: utcCalendar
        )
        XCTAssertEqual(anchored.daySections.count, 1)
        XCTAssertEqual(anchored.daySections[0].items.map(\.stableID), ["event:ev-28"])
        XCTAssertFalse(anchored.daySections[0].isToday)
    }
}
