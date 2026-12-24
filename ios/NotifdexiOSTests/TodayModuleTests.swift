import Foundation
import NotifdexCore
import XCTest
@testable import NotifdexiOS

@MainActor
private final class MockCalendarEventKitClient: CalendarEventKitProviding {
    var status: CalendarPermissionStatus
    var calendars: [CalendarSourceSummary]
    var events: [CalendarEventRecord]
    var fetchCount = 0
    var observerCount = 0
    var requestAccessCount = 0
    var createdDrafts: [CalendarEventDraft] = []

    init(
        status: CalendarPermissionStatus = .fullAccess,
        calendars: [CalendarSourceSummary] = [],
        events: [CalendarEventRecord] = []
    ) {
        self.status = status
        self.calendars = calendars
        self.events = events
    }

    func authorizationStatus() -> CalendarPermissionStatus { status }

    func requestFullAccess() async throws -> Bool {
        requestAccessCount += 1
        status = .fullAccess
        return true
    }

    func startObservingChanges(_ onChange: @escaping @MainActor () -> Void) {
        observerCount += 1
    }

    func fetchCalendarsAndEvents(
        window: (start: Date, end: Date)
    ) -> (calendars: [CalendarSourceSummary], events: [CalendarEventRecord]) {
        fetchCount += 1
        return (calendars, events)
    }

    func defaultWritableCalendarID(fallbackCalendars: [CalendarSourceSummary]) -> String {
        fallbackCalendars.first(where: \.allowsContentModifications)?.id ?? calendars.first?.id ?? ""
    }

    func createEvent(draft: CalendarEventDraft) throws -> CalendarEventRecord {
        createdDrafts.append(draft)
        return CalendarEventRecord(
            id: "mock-\(createdDrafts.count)",
            externalUID: nil,
            title: draft.trimmedTitle,
            startDate: draft.startDate,
            endDate: draft.endDate,
            isAllDay: draft.isAllDay,
            calendarID: draft.calendarID,
            calendarTitle: "Work",
            sourceTitle: "iCloud",
            colorHex: "#2B4C7E"
        )
    }

    func fetchUpcomingEvents(window: (start: Date, end: Date)) -> [CalendarEventRecord] {
        fetchCount += 1
        return events
    }

    func openSystemSettings() {}
}

@MainActor
final class TodayModuleTests: XCTestCase {
    private var tempDir: URL!
    private var dbURL: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TodayModuleTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        dbURL = tempDir.appendingPathComponent("ios-capture.db")
        suiteName = "com.notifdex.tests.today.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDownWithError() throws {
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    private func makeService() throws -> CaptureService {
        let store = try NotificationStore(databaseURL: dbURL)
        return CaptureService(store: store)
    }

    private func seedAlert(
        service: CaptureService,
        app: String,
        title: String,
        body: String,
        at timestamp: Double
    ) throws -> Int64 {
        let (observationID, _, _) = try service.coreStore.recordDirectObservation(
            sourceID: "ios-today-test",
            originDeviceID: "iphone-test",
            appLabel: app,
            title: title,
            subtitle: "",
            body: body,
            capturedAt: timestamp,
            origin: .iphone,
            channel: .iosShortcuts
        )
        return observationID
    }

    // MARK: - 1. Lazy EventKit Gating & Zero Startup Queries

    func testLazyEventKitGatingExecutesZeroQueriesWhenInactiveAndBeforeCalendarActivation() async throws {
        let service = try makeService()
        let alertID = try seedAlert(service: service, app: "Messages", title: "Maya Lin", body: "Prep slides", at: 1_766_000_000)
        try await service.todayCalendarRepository.scheduleFollowUp(alertID, dueAt: 1_766_003_600)

        service.coordinator.resetReadCounts()
        var eventKitInitCount = 0
        let mockClient = MockCalendarEventKitClient(
            status: .fullAccess,
            calendars: [
                CalendarSourceSummary(
                    id: "cal-work",
                    title: "Work",
                    sourceTitle: "iCloud",
                    colorHex: "#2B4C7E",
                    isSubscribed: false,
                    allowsContentModifications: true
                )
            ],
            events: [
                CalendarEventRecord(
                    id: "evt-1",
                    externalUID: "ext-1",
                    title: "Design Sync",
                    startDate: Date().addingTimeInterval(1800),
                    endDate: Date().addingTimeInterval(3600),
                    isAllDay: false,
                    calendarID: "cal-work",
                    calendarTitle: "Work",
                    sourceTitle: "iCloud",
                    colorHex: "#2B4C7E"
                )
            ]
        )

        // Enable calendar in preferences to prove EventKit still stays untouched until activateCalendar().
        var calPrefs = CalendarAgendaPreferences()
        calPrefs.enabled = true
        calPrefs.save(to: defaults)

        let store = TodayCalendarStore(
            service: service,
            defaults: defaults,
            eventKitFactory: {
                eventKitInitCount += 1
                return mockClient
            }
        )

        // App opened on Inbox (Today is inactive): 0 follow-up queries, 0 calendar queries, 0 EventKit inits.
        XCTAssertFalse(store.isActive)
        XCTAssertTrue(store.needsReload)
        XCTAssertFalse(store.hasInitializedEventKit)
        XCTAssertEqual(eventKitInitCount, 0)
        XCTAssertEqual(mockClient.fetchCount, 0)
        let startupReads = service.coordinator.readCountsSnapshot()
        XCTAssertNil(startupReads[.followUps])
        XCTAssertNil(startupReads[.calendar])

        // Loading Today follow-ups still MUST NOT initialize EventKit or query calendar links.
        await store.reload()
        XCTAssertEqual(store.followUps.count, 1)
        XCTAssertEqual(eventKitInitCount, 0)
        XCTAssertFalse(store.hasInitializedEventKit)
        XCTAssertEqual(mockClient.fetchCount, 0)
        let afterFollowUpsReads = service.coordinator.readCountsSnapshot()
        XCTAssertEqual(afterFollowUpsReads[.followUps], 1)
        XCTAssertNil(afterFollowUpsReads[.calendar])

        // Activating the Calendar view lazily initializes EventKit once and loads events + links.
        await store.activateCalendar()
        XCTAssertTrue(store.isCalendarActivated)
        XCTAssertTrue(store.hasInitializedEventKit)
        XCTAssertEqual(eventKitInitCount, 1)
        XCTAssertEqual(mockClient.observerCount, 1)
        XCTAssertEqual(mockClient.fetchCount, 1)
        XCTAssertEqual(store.rawEvents.count, 1)
        XCTAssertEqual(service.coordinator.readCountsSnapshot()[.calendar], 1)
    }

    // MARK: - 2. Workspace Filtering & Single-Query Snapshot

    func testWorkspaceFilteringCountsAndDeletedWorkspaceResetInSingleQuery() async throws {
        let service = try makeService()
        let workID = try await service.peopleRepository.createWorkspace(name: "Work")
        let personalID = try await service.peopleRepository.createWorkspace(name: "Personal")
        let emptyID = try await service.peopleRepository.createWorkspace(name: "Empty")

        let a1 = try seedAlert(service: service, app: "Slack", title: "Priya", body: "Ship PR 1", at: 1_766_100_000)
        let a2 = try seedAlert(service: service, app: "Gmail", title: "Priya", body: "Ship PR 2", at: 1_766_100_100)
        let a3 = try seedAlert(service: service, app: "Messages", title: "Sam", body: "Dinner plans", at: 1_766_100_200)
        let a4 = try seedAlert(service: service, app: "X", title: "Unlinked", body: "Check thread", at: 1_766_100_300)

        let priyaID = try await service.peopleRepository.createPerson(name: "Priya", linking: a1, workspaces: [workID])
        try await service.inboxRepository.link(a2, to: priyaID)
        _ = try await service.peopleRepository.createPerson(name: "Sam", linking: a3, workspaces: [personalID])

        try await service.todayCalendarRepository.scheduleFollowUp(a1, dueAt: 1_766_101_000)
        try await service.todayCalendarRepository.scheduleFollowUp(a2, dueAt: 1_766_102_000)
        try await service.todayCalendarRepository.scheduleFollowUp(a3, dueAt: 1_766_103_000)
        try await service.todayCalendarRepository.scheduleFollowUp(a4, dueAt: 1_766_104_000)

        let store = TodayCalendarStore(
            service: service,
            defaults: defaults,
            eventKitFactory: { MockCalendarEventKitClient() }
        )

        service.coordinator.resetReadCounts()
        await store.reload()
        XCTAssertEqual(service.coordinator.readCountsSnapshot()[.followUps], 1)
        XCTAssertEqual(store.allFollowUpsCount, 4)
        XCTAssertEqual(store.followUps.count, 4)
        XCTAssertEqual(store.followUpCount(for: workID), 2)
        XCTAssertEqual(store.followUpCount(for: personalID), 1)
        XCTAssertEqual(store.followUpCount(for: emptyID), 0)

        // Filter to Work workspace — still a single SQLite read.
        service.coordinator.resetReadCounts()
        store.selectedWorkspaceID = workID
        await store.reload()
        XCTAssertEqual(service.coordinator.readCountsSnapshot()[.followUps], 1)
        XCTAssertEqual(store.allFollowUpsCount, 4)
        XCTAssertEqual(Set(store.followUps.map(\.primary.id)), Set([a1, a2]))
        XCTAssertEqual(store.selectedWorkspace?.name, "Work")

        // Filter to Empty workspace.
        store.selectedWorkspaceID = emptyID
        await store.reload()
        XCTAssertTrue(store.followUps.isEmpty)
        XCTAssertEqual(store.allFollowUpsCount, 4)

        // Stale / deleted workspace ID resets to nil automatically.
        store.selectedWorkspaceID = "deleted-workspace-id"
        await store.reload()
        XCTAssertNil(store.selectedWorkspaceID)
        XCTAssertEqual(store.followUps.count, 4)
    }

    // MARK: - 3. Sort & Group Persistence

    func testSortAndGroupPreferencesPersistAcrossRelaunch() async throws {
        let service = try makeService()
        let earlyWA = try seedAlert(service: service, app: "WhatsApp", title: "Alex", body: "Early WA", at: 1_766_200_000)
        let lateWA = try seedAlert(service: service, app: "WhatsApp", title: "Alex", body: "Late WA", at: 1_766_200_100)
        let midGmail = try seedAlert(service: service, app: "Gmail", title: "Ops", body: "Mid Gmail", at: 1_766_200_200)

        try await service.todayCalendarRepository.scheduleFollowUp(earlyWA, dueAt: 1_766_201_000)
        try await service.todayCalendarRepository.scheduleFollowUp(midGmail, dueAt: 1_766_202_000)
        try await service.todayCalendarRepository.scheduleFollowUp(lateWA, dueAt: 1_766_203_000)

        let store = TodayCalendarStore(
            service: service,
            defaults: defaults,
            eventKitFactory: { MockCalendarEventKitClient() }
        )
        await store.reload()

        // Default: soonest due first, flat list.
        XCTAssertEqual(store.sortOrder, .oldestFirst)
        XCTAssertEqual(store.presentation.order, .recent)
        XCTAssertEqual(store.followUps.map(\.primary.id), [earlyWA, midGmail, lateWA])
        XCTAssertEqual(store.todaySections.count, 1)
        XCTAssertNil(store.todaySections.first?.app)

        // Flip to newest due first + group by App.
        store.sortOrder = .newestFirst
        store.presentation.order = .byApp
        await store.reload()

        XCTAssertEqual(store.todaySections.map(\.app), ["Gmail", "WhatsApp"])
        XCTAssertEqual(
            store.todaySections.first(where: { $0.app == "WhatsApp" })?.items.map(\.primary.id),
            [lateWA, earlyWA]
        )

        // Collapse / toggle / expand app groups.
        store.collapseAllAppSections()
        XCTAssertTrue(store.todaySections.allSatisfy { !$0.expanded })
        store.toggleAppSection("Gmail")
        XCTAssertEqual(store.todaySections.first(where: { $0.app == "Gmail" })?.expanded, true)
        XCTAssertEqual(store.todaySections.first(where: { $0.app == "WhatsApp" })?.expanded, false)
        store.expandAllAppSections()
        XCTAssertTrue(store.todaySections.allSatisfy { $0.expanded })

        // Relaunched store with the same defaults restores sort & group preferences.
        let relaunched = TodayCalendarStore(
            service: service,
            defaults: defaults,
            eventKitFactory: { MockCalendarEventKitClient() }
        )
        XCTAssertEqual(relaunched.sortOrder, .newestFirst)
        XCTAssertEqual(relaunched.presentation.order, .byApp)
        await relaunched.reload()
        XCTAssertEqual(relaunched.todaySections.map(\.app), ["Gmail", "WhatsApp"])
    }

    // MARK: - 4. Dirty-Flag Refresh via StoreChangeBus

    func testDirtyFlagMarksOnRelevantDomainsAndReloadsOnlyWhenActive() async throws {
        let service = try makeService()
        let firstID = try seedAlert(service: service, app: "Messages", title: "Dana", body: "First task", at: 1_766_300_000)
        try await service.todayCalendarRepository.scheduleFollowUp(firstID, dueAt: 1_766_303_600)

        let store = TodayCalendarStore(
            service: service,
            defaults: defaults,
            eventKitFactory: { MockCalendarEventKitClient() }
        )

        // Initial explicit reload clears needsReload while remaining inactive.
        await store.reload()
        XCTAssertFalse(store.needsReload)
        XCTAssertEqual(store.followUps.count, 1)

        // Allow busTask subscription to register.
        try await Task.sleep(nanoseconds: 50_000_000)

        // Unrelated domains (.notes, .settings) must NOT dirty the Today store.
        service.coordinator.resetReadCounts()
        service.changeBus.publish([.notes, .settings])
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(store.needsReload)
        XCTAssertNil(service.coordinator.readCountsSnapshot()[.followUps])

        // Relevant domain (.followUps) while INACTIVE marks needsReload = true with ZERO SQLite reads.
        let secondID = try seedAlert(service: service, app: "Slack", title: "Dana", body: "Second task", at: 1_766_300_200)
        try await service.todayCalendarRepository.scheduleFollowUp(secondID, dueAt: 1_766_307_200)
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertTrue(store.needsReload)
        XCTAssertNil(service.coordinator.readCountsSnapshot()[.followUps])

        // Activating the Today tab flushes the dirty flag and reloads fresh data.
        store.setActive(true)
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertFalse(store.needsReload)
        XCTAssertEqual(store.followUps.count, 2)
        XCTAssertEqual(service.coordinator.readCountsSnapshot()[.followUps], 1)

        // While ACTIVE, completing a follow-up publishes .followUps and refreshes automatically.
        let entryToComplete = try XCTUnwrap(store.followUps.first?.primary)
        await store.completeFollowUps([entryToComplete])
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(store.followUps.count, 1)
    }
}
