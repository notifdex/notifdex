import Foundation
import NotifdexCore
import XCTest
@testable import NotifdexiOS

/// Domain workflow integration tests migrated from `NotifdexCaptureTests` onto `AppDependencies`
/// and the modular `@Observable` feature stores (`InboxStore`, `TodayCalendarStore`, `PeopleStore`).
final class StoreWorkflowIntegrationTests: XCTestCase {
    private var tempDir: URL!
    private var dbURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("StoreWorkflowIntegrationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        dbURL = tempDir.appendingPathComponent("ios-capture.db")
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    private func waitUntil(
        timeout: TimeInterval = 2.0,
        _ condition: @escaping @MainActor () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while await !condition() && Date() < deadline {
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
    }

    @MainActor
    func testIOSTodayWorkspaceFilteringCountsAndStaleWorkspaceReset() async throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)
        let now = Date(timeIntervalSince1970: 1_766_000_000)

        let workID = try service.createWorkspace(name: "Work")
        let friendsID = try service.createWorkspace(name: "Friends")
        let emptyID = try service.createWorkspace(name: "Empty")

        func captureFollowUp(title: String, body: String, dueOffset: TimeInterval) throws -> Int64 {
            let outcome = try service.ingest(IncomingNotificationPayload(
                app: "Messages",
                title: title,
                body: body,
                receivedAt: now.addingTimeInterval(dueOffset),
                channel: .iosShortcuts
            ))
            guard case .captured(let record) = outcome else {
                XCTFail("Expected alert \(body) to capture")
                return -1
            }
            try service.scheduleFollowUp(record.id, dueAt: now.timeIntervalSince1970 + dueOffset)
            return record.id
        }

        let workAlert = try captureFollowUp(title: "Alice", body: "Q4 roadmap", dueOffset: 100)
        let friendsAlert = try captureFollowUp(title: "Bob", body: "Dinner plans", dueOffset: 200)
        let sharedAlert = try captureFollowUp(title: "Alex", body: "Coffee chat", dueOffset: 300)
        let unlinkedAlert = try captureFollowUp(title: "Delivery", body: "Package code", dueOffset: 400)

        _ = try service.createPerson(name: "Alice", linking: workAlert, workspaces: [workID])
        _ = try service.createPerson(name: "Bob", linking: friendsAlert, workspaces: [friendsID])
        _ = try service.createPerson(name: "Alex", linking: sharedAlert, workspaces: [workID, friendsID])

        // Shared NotifdexCore query via CaptureService
        XCTAssertEqual(
            try service.hybridFollowUps(workspaceID: nil).map(\.primary.id),
            [workAlert, friendsAlert, sharedAlert, unlinkedAlert]
        )
        XCTAssertEqual(
            try service.hybridFollowUps(workspaceID: workID).map(\.primary.id),
            [workAlert, sharedAlert]
        )
        XCTAssertEqual(
            try service.hybridFollowUps(workspaceID: friendsID).map(\.primary.id),
            [friendsAlert, sharedAlert]
        )
        XCTAssertTrue(try service.hybridFollowUps(workspaceID: emptyID).isEmpty)

        let deps = AppDependencies(service: service, isScreenshotDemo: true)
        deps.peopleStore.selectedWorkspaceID = friendsID
        deps.todayStore.setActive(true)
        await deps.todayStore.reload()

        XCTAssertEqual(deps.todayStore.allFollowUpsCount, 4)
        XCTAssertEqual(deps.todayStore.followUpCount(for: workID), 2)
        XCTAssertEqual(deps.todayStore.followUpCount(for: friendsID), 2)
        XCTAssertEqual(deps.todayStore.followUpCount(for: emptyID), 0)
        XCTAssertEqual(deps.todayStore.followUps.map(\.primary.id), [workAlert, friendsAlert, sharedAlert, unlinkedAlert])

        deps.todayStore.selectedWorkspaceID = workID
        await deps.todayStore.reload()
        XCTAssertEqual(deps.todayStore.followUps.map(\.primary.id), [workAlert, sharedAlert])
        XCTAssertEqual(deps.peopleStore.selectedWorkspaceID, friendsID)

        deps.todayStore.selectedWorkspaceID = emptyID
        await deps.todayStore.reload()
        XCTAssertTrue(deps.todayStore.followUps.isEmpty)

        deps.todayStore.selectedWorkspaceID = nil
        await deps.todayStore.reload()
        XCTAssertEqual(deps.todayStore.followUps.map(\.primary.id), [workAlert, friendsAlert, sharedAlert, unlinkedAlert])

        deps.todayStore.selectedWorkspaceID = "deleted-workspace-id"
        await deps.todayStore.reload()
        XCTAssertNil(deps.todayStore.selectedWorkspaceID)
        XCTAssertEqual(deps.todayStore.followUps.map(\.primary.id), [workAlert, friendsAlert, sharedAlert, unlinkedAlert])
    }

    @MainActor
    func testBulkReadMarkAllReadAndUndoRestoreOnlyTransitionedAlerts() async throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)
        let baseTime: Double = 1_766_000_000

        let (id1, _, _) = try service.coreStore.recordDirectObservation(
            sourceID: "ios-source-1", originDeviceID: "iphone-1",
            appLabel: "Messages", title: "Alex", subtitle: "", body: "First unread",
            capturedAt: baseTime, origin: .iphone, channel: .iosShortcuts
        )
        let (id2, _, _) = try service.coreStore.recordDirectObservation(
            sourceID: "ios-source-1", originDeviceID: "iphone-1",
            appLabel: "Messages", title: "Priya", subtitle: "", body: "Already read",
            capturedAt: baseTime + 10, origin: .iphone, channel: .iosShortcuts
        )
        let (id3, _, _) = try service.coreStore.recordDirectObservation(
            sourceID: "ios-source-1", originDeviceID: "iphone-1",
            appLabel: "Gmail", title: "Maya", subtitle: "", body: "Second unread",
            capturedAt: baseTime + 20, origin: .iphone, channel: .iosShortcuts
        )
        try service.setRead(id2, read: true)

        let deps = AppDependencies(service: service, isScreenshotDemo: true)
        deps.inboxStore.setActive(true)
        await deps.inboxStore.reloadAsync()

        XCTAssertEqual(deps.inboxStore.scopedUnreadCount, 2)
        XCTAssertEqual(deps.inboxStore.scopedMarkAllReadTitle, "Mark all read (2)")

        deps.inboxStore.selectedApp = "Messages"
        await deps.inboxStore.reloadAsync()
        XCTAssertEqual(deps.inboxStore.scopedUnreadCount, 1)
        XCTAssertEqual(deps.inboxStore.scopedMarkAllReadTitle, "Mark 1 Messages read")

        deps.inboxStore.markAllScopedRead()
        await waitUntil { deps.toastUndoAction == .setRead([id1], read: false) }
        await deps.inboxStore.reloadAsync()

        XCTAssertEqual(deps.inboxStore.scopedUnreadCount, 0)
        XCTAssertEqual(try service.entry(id: id1)?.isRead, true)
        XCTAssertEqual(try service.entry(id: id2)?.isRead, true)
        XCTAssertEqual(try service.entry(id: id3)?.isRead, false)
        XCTAssertEqual(deps.toastUndoAction, .setRead([id1], read: false))

        deps.performToastUndo()
        await waitUntil { (try? service.entry(id: id1)?.isRead) == false }
        XCTAssertEqual(try service.entry(id: id1)?.isRead, false)
        XCTAssertEqual(try service.entry(id: id2)?.isRead, true)
        XCTAssertEqual(try service.entry(id: id3)?.isRead, false)
        XCTAssertNil(deps.toastUndoAction)
    }

    @MainActor
    func testBulkFlagSaveHideHideRulesAndUndo() async throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)
        let baseTime: Double = 1_766_010_000

        let (id1, _, _) = try service.coreStore.recordDirectObservation(
            sourceID: "ios-source-1", originDeviceID: "iphone-1",
            appLabel: "Slack", title: "Build Bot", subtitle: "", body: "Deploy succeeded",
            capturedAt: baseTime, origin: .iphone, channel: .iosShortcuts
        )
        let (id2, _, _) = try service.coreStore.recordDirectObservation(
            sourceID: "ios-source-1", originDeviceID: "iphone-1",
            appLabel: "Slack", title: "Release Bot", subtitle: "", body: "Build finished",
            capturedAt: baseTime + 10, origin: .iphone, channel: .iosShortcuts
        )

        let deps = AppDependencies(service: service, isScreenshotDemo: true)
        deps.inboxStore.setActive(true)
        await deps.inboxStore.reloadAsync()

        deps.inboxStore.setFlag([id1, id2], flagged: true)
        await waitUntil { (try? service.entry(id: id2)?.isFlagged) == true }
        XCTAssertEqual(try service.entry(id: id1)?.isFlagged, true)
        XCTAssertEqual(try service.entry(id: id2)?.isFlagged, true)

        deps.inboxStore.setSaved([id1, id2], saved: true)
        await waitUntil { (try? service.entry(id: id2)?.saved) == true }
        XCTAssertEqual(try service.entry(id: id1)?.saved, true)
        XCTAssertEqual(try service.entry(id: id2)?.saved, true)

        deps.inboxStore.hideAlerts([id1, id2])
        await waitUntil { deps.toastUndoAction == .restoreAlerts([id1, id2]) && deps.inboxStore.items.isEmpty }
        XCTAssertTrue(deps.inboxStore.items.isEmpty)

        deps.performToastUndo()
        await waitUntil { deps.inboxStore.items.count == 2 }
        XCTAssertEqual(deps.inboxStore.items.count, 2)

        let summary = InboxBulkActionSummary(entries: deps.inboxStore.items.map(\.primary))
        XCTAssertTrue(summary.canHideByTitle)
        XCTAssertTrue(summary.canHideByBody)
        deps.inboxStore.addHideRules(summary.titleHideRules)
        await waitUntil { deps.inboxStore.items.isEmpty && deps.inboxStore.hideRules.count == 2 }
        XCTAssertEqual(deps.inboxStore.hideRules.count, 2)

        deps.performToastUndo()
        await waitUntil { deps.inboxStore.items.count == 2 && deps.inboxStore.hideRules.isEmpty }
        XCTAssertEqual(deps.inboxStore.hideRules.count, 0)
        XCTAssertEqual(deps.inboxStore.items.count, 2)
    }

    @MainActor
    func testBulkFollowUpScheduleSnoozeCompleteAndUndo() async throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)
        let baseTime: Double = 1_766_020_000

        let (id1, _, _) = try service.coreStore.recordDirectObservation(
            sourceID: "ios-source-1", originDeviceID: "iphone-1",
            appLabel: "Messages", title: "Alex", subtitle: "", body: "Follow up 1",
            capturedAt: baseTime, origin: .iphone, channel: .iosShortcuts
        )
        let (id2, _, _) = try service.coreStore.recordDirectObservation(
            sourceID: "ios-source-1", originDeviceID: "iphone-1",
            appLabel: "Gmail", title: "Priya", subtitle: "", body: "Follow up 2",
            capturedAt: baseTime + 10, origin: .iphone, channel: .iosShortcuts
        )

        let deps = AppDependencies(service: service, isScreenshotDemo: true)
        deps.todayStore.setActive(true)
        deps.inboxStore.scheduleFollowUps([id1, id2], preset: .today)
        await waitUntil { deps.todayStore.followUps.count == 2 }
        XCTAssertEqual(deps.todayStore.followUps.count, 2)

        let originalDueByID = Dictionary(uniqueKeysWithValues: deps.todayStore.followUps.compactMap { item in
            item.primary.dueAt.map { (item.primary.id, $0) }
        })

        await deps.todayStore.snoozeFollowUps(deps.todayStore.followUps.map(\.primary), preset: .nextWeek)
        let snoozedDue1 = try XCTUnwrap(try service.entry(id: id1)?.dueAt)
        XCTAssertGreaterThan(snoozedDue1, try XCTUnwrap(originalDueByID[id1]))

        deps.performToastUndo()
        await waitUntil {
            (try? service.entry(id: id1)?.dueAt) == originalDueByID[id1]
                && (try? service.entry(id: id2)?.dueAt) == originalDueByID[id2]
        }
        XCTAssertEqual(try service.entry(id: id1)?.dueAt, originalDueByID[id1])
        XCTAssertEqual(try service.entry(id: id2)?.dueAt, originalDueByID[id2])

        await deps.todayStore.completeFollowUps(deps.todayStore.followUps.map(\.primary))
        await deps.todayStore.reload()
        XCTAssertTrue(deps.todayStore.followUps.isEmpty)

        deps.performToastUndo()
        await waitUntil { deps.todayStore.followUps.count == 2 }
        XCTAssertEqual(deps.todayStore.followUps.count, 2)
    }

    @MainActor
    func testInboxSortOrderAndGroupByAppSections() async throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)
        let baseTime: Double = 1_766_030_000

        let (oldestID, _, _) = try service.coreStore.recordDirectObservation(
            sourceID: "ios-source-1", originDeviceID: "iphone-1",
            appLabel: "WhatsApp", title: "Oldest", subtitle: "", body: "1",
            capturedAt: baseTime, origin: .iphone, channel: .iosShortcuts
        )
        let (middleID, _, _) = try service.coreStore.recordDirectObservation(
            sourceID: "ios-source-1", originDeviceID: "iphone-1",
            appLabel: "Gmail", title: "Middle", subtitle: "", body: "2",
            capturedAt: baseTime + 60, origin: .iphone, channel: .iosShortcuts
        )
        let (newestID, _, _) = try service.coreStore.recordDirectObservation(
            sourceID: "ios-source-1", originDeviceID: "iphone-1",
            appLabel: "WhatsApp", title: "Newest", subtitle: "", body: "3",
            capturedAt: baseTime + 120, origin: .iphone, channel: .iosShortcuts
        )

        let inboxStore = InboxStore(service: service, defaults: nil)
        inboxStore.setActive(true)
        await inboxStore.reloadAsync()
        XCTAssertEqual(inboxStore.items.map(\.id), [newestID, middleID, oldestID])

        inboxStore.captureOrder = .oldestFirst
        await inboxStore.reloadAsync()
        XCTAssertEqual(inboxStore.items.map(\.id), [oldestID, middleID, newestID])

        inboxStore.presentation.order = .byApp
        XCTAssertEqual(inboxStore.sections.map(\.app), ["Gmail", "WhatsApp"])
        XCTAssertEqual(inboxStore.sections.first(where: { $0.app == "WhatsApp" })?.items.map(\.id), [oldestID, newestID])

        inboxStore.collapseAllAppSections()
        XCTAssertTrue(inboxStore.sections.allSatisfy { !$0.expanded })
        inboxStore.toggleAppSection("Gmail")
        XCTAssertEqual(inboxStore.sections.first(where: { $0.app == "Gmail" })?.expanded, true)
        XCTAssertEqual(inboxStore.sections.first(where: { $0.app == "WhatsApp" })?.expanded, false)
        inboxStore.expandAllAppSections()
        XCTAssertTrue(inboxStore.sections.allSatisfy { $0.expanded })
    }

    @MainActor
    func testMarkOpenedMarksUnreadAlertReadSilentlyAndIsNoOpWhenAlreadyRead() async throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)
        let baseTime: Double = 1_766_060_000

        let (unreadID, _, _) = try service.coreStore.recordDirectObservation(
            sourceID: "ios-source-1", originDeviceID: "iphone-1",
            appLabel: "Messages", title: "Alex", subtitle: "", body: "Unread message",
            capturedAt: baseTime, origin: .iphone, channel: .iosShortcuts
        )
        let (alreadyReadID, _, _) = try service.coreStore.recordDirectObservation(
            sourceID: "ios-source-1", originDeviceID: "iphone-1",
            appLabel: "Mail", title: "Priya", subtitle: "", body: "Already read message",
            capturedAt: baseTime + 10, origin: .iphone, channel: .iosShortcuts
        )
        try service.setRead(alreadyReadID, read: true)

        func workflowVersion(_ id: Int64) throws -> Int {
            try XCTUnwrap(try service.coreStore.provenanceByObservationID(for: [id])[id]?.workflowVersion)
        }

        let unreadVersionBefore = try workflowVersion(unreadID)
        let readVersionBefore = try workflowVersion(alreadyReadID)

        let deps = AppDependencies(service: service, isScreenshotDemo: true)
        deps.inboxStore.setActive(true)
        deps.inboxStore.filter = .unread
        await deps.inboxStore.reloadAsync()
        XCTAssertEqual(deps.inboxStore.items.map(\.id), [unreadID])
        XCTAssertEqual(deps.inboxStore.scopedUnreadCount, 1)

        let openedItem = try XCTUnwrap(deps.inboxStore.items.first)
        XCTAssertFalse(openedItem.primary.isRead)

        deps.inboxStore.markOpened(openedItem.primary)
        await waitUntil { (try? service.entry(id: unreadID)?.isRead) == true && deps.inboxStore.items.isEmpty }
        XCTAssertEqual(try workflowVersion(unreadID), unreadVersionBefore + 1)
        XCTAssertEqual(deps.inboxStore.scopedUnreadCount, 0)
        XCTAssertNil(deps.toastMessage)
        XCTAssertNil(deps.toastUndoAction)

        // Re-calling markOpened with a stale unread snapshot is a no-op (no extra version bump).
        deps.inboxStore.markOpened(openedItem.primary)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(try workflowVersion(unreadID), unreadVersionBefore + 1)

        let readEntry = try XCTUnwrap(try service.entry(id: alreadyReadID))
        deps.inboxStore.markOpened(readEntry)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(try workflowVersion(alreadyReadID), readVersionBefore)

        deps.inboxStore.toggleRead(try XCTUnwrap(try service.entry(id: unreadID)))
        await waitUntil { (try? service.entry(id: unreadID)?.isRead) == false && deps.inboxStore.items.map(\.id) == [unreadID] }
        XCTAssertEqual(deps.inboxStore.scopedUnreadCount, 1)
    }

    @MainActor
    func testTodaySortOrderGroupByAppAndPersistence() async throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)
        let baseTime: Double = 1_766_035_000
        let suiteName = "notifdex.ios.tests.todaysort.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let (earlyWhatsApp, _, _) = try service.coreStore.recordDirectObservation(
            sourceID: "ios-source-1", originDeviceID: "iphone-1",
            appLabel: "WhatsApp", title: "Early", subtitle: "", body: "1",
            capturedAt: baseTime, origin: .iphone, channel: .iosShortcuts
        )
        let (midGmail, _, _) = try service.coreStore.recordDirectObservation(
            sourceID: "ios-source-1", originDeviceID: "iphone-1",
            appLabel: "Gmail", title: "Middle", subtitle: "", body: "2",
            capturedAt: baseTime + 60, origin: .iphone, channel: .iosShortcuts
        )
        let (lateWhatsApp, _, _) = try service.coreStore.recordDirectObservation(
            sourceID: "ios-source-1", originDeviceID: "iphone-1",
            appLabel: "WhatsApp", title: "Late", subtitle: "", body: "3",
            capturedAt: baseTime + 120, origin: .iphone, channel: .iosShortcuts
        )

        try service.coreStore.schedule(earlyWhatsApp, dueAt: baseTime + 3600)
        try service.coreStore.schedule(midGmail, dueAt: baseTime + 7200)
        try service.coreStore.schedule(lateWhatsApp, dueAt: baseTime + 10_800)

        let deps = AppDependencies(service: service, isScreenshotDemo: true, defaults: defaults)
        deps.todayStore.setActive(true)
        await deps.todayStore.reload()

        // Default: soonest due first, ungrouped
        XCTAssertEqual(deps.todayStore.sortOrder, .oldestFirst)
        XCTAssertEqual(deps.todayStore.presentation.order, .recent)
        XCTAssertEqual(deps.todayStore.followUps.map(\.id), [earlyWhatsApp, midGmail, lateWhatsApp])
        XCTAssertEqual(deps.todayStore.todaySections.count, 1)
        XCTAssertNil(deps.todayStore.todaySections.first?.app)

        // Reverse sort: latest due first
        deps.todayStore.sortOrder = .newestFirst
        await deps.todayStore.reload()
        XCTAssertEqual(deps.todayStore.followUps.map(\.id), [lateWhatsApp, midGmail, earlyWhatsApp])

        // Group by App preserves reversed due-date sort within each app section
        deps.todayStore.presentation.order = .byApp
        XCTAssertEqual(deps.todayStore.todaySections.map(\.app), ["Gmail", "WhatsApp"])
        XCTAssertEqual(deps.todayStore.todaySections.first(where: { $0.app == "WhatsApp" })?.items.map(\.id), [lateWhatsApp, earlyWhatsApp])

        // Collapse / Expand Today app sections
        deps.todayStore.collapseAllAppSections()
        XCTAssertTrue(deps.todayStore.todaySections.allSatisfy { !$0.expanded })
        deps.todayStore.toggleAppSection("Gmail")
        XCTAssertEqual(deps.todayStore.todaySections.first(where: { $0.app == "Gmail" })?.expanded, true)
        XCTAssertEqual(deps.todayStore.todaySections.first(where: { $0.app == "WhatsApp" })?.expanded, false)
        deps.todayStore.expandAllAppSections()
        XCTAssertTrue(deps.todayStore.todaySections.allSatisfy { $0.expanded })

        // Persistence: a fresh TodayCalendarStore restores the saved Today sort & group preferences
        let relaunched = AppDependencies(service: service, isScreenshotDemo: true, defaults: defaults)
        relaunched.todayStore.setActive(true)
        await relaunched.todayStore.reload()
        XCTAssertEqual(relaunched.todayStore.sortOrder, .newestFirst)
        XCTAssertEqual(relaunched.todayStore.presentation.order, .byApp)
        XCTAssertEqual(relaunched.todayStore.followUps.map(\.id), [lateWhatsApp, midGmail, earlyWhatsApp])
        XCTAssertEqual(relaunched.todayStore.todaySections.map(\.app), ["Gmail", "WhatsApp"])
    }

    @MainActor
    func testAsyncInboxScopeSwitchingCancelsStaleQueriesAndSettlesOnLatestScope() async throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)
        let baseTime: Double = 1_766_040_000

        let (unreadID, _, _) = try service.coreStore.recordDirectObservation(
            sourceID: "ios-source-1", originDeviceID: "iphone-1",
            appLabel: "Messages", title: "Unread Alert", subtitle: "", body: "Body 1",
            capturedAt: baseTime, origin: .iphone, channel: .iosShortcuts
        )
        let (flaggedID, _, _) = try service.coreStore.recordDirectObservation(
            sourceID: "ios-source-1", originDeviceID: "iphone-1",
            appLabel: "Gmail", title: "Flagged Read Alert", subtitle: "", body: "Body 2",
            capturedAt: baseTime + 10, origin: .iphone, channel: .iosShortcuts
        )
        try service.setRead(flaggedID, read: true)
        try service.setFlag(flaggedID, flagged: true)

        let inboxStore = InboxStore(service: service, defaults: nil)
        inboxStore.setActive(true)
        // Rapidly switch scopes; only the final scope (.flagged) should win.
        inboxStore.filter = .unread
        inboxStore.filter = .saved
        inboxStore.filter = .hidden
        inboxStore.filter = .flagged

        await waitUntil { inboxStore.items.map(\.id) == [flaggedID] }
        XCTAssertEqual(inboxStore.items.map(\.id), [flaggedID])

        // Switch to .unread and verify async fetch returns only unreadID
        inboxStore.filter = .unread
        await waitUntil { inboxStore.items.map(\.id) == [unreadID] }
        XCTAssertEqual(inboxStore.items.map(\.id), [unreadID])
        XCTAssertEqual(inboxStore.scopedUnreadCount, 1)
    }

    @MainActor
    func testAsyncFullReloadPopulatesStateWithoutClobberingNewerInboxScope() async throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)
        let baseTime: Double = 1_766_050_000

        let (plainID, _, _) = try service.coreStore.recordDirectObservation(
            sourceID: "ios-source-1", originDeviceID: "iphone-1",
            appLabel: "Messages", title: "Plain Alert", subtitle: "", body: "Body A",
            capturedAt: baseTime, origin: .iphone, channel: .iosShortcuts
        )
        let (flaggedID, _, _) = try service.coreStore.recordDirectObservation(
            sourceID: "ios-source-1", originDeviceID: "iphone-1",
            appLabel: "Gmail", title: "Flagged Alert", subtitle: "", body: "Body B",
            capturedAt: baseTime + 10, origin: .iphone, channel: .iosShortcuts
        )
        try service.setFlag(flaggedID, flagged: true)
        try service.scheduleFollowUp(plainID, dueAt: baseTime + 3600)
        _ = try service.createWorkspace(name: "Product")
        try service.savePersonalNote(folderID: nil, title: "Async Note", body: "Loaded off MainActor")

        let deps = AppDependencies(service: service, isScreenshotDemo: true)
        deps.inboxStore.setActive(true)
        deps.peopleStore.setActive(true)
        deps.todayStore.setActive(true)
        deps.notesStore.setActive(true)

        // Start async reloads while on .all, then immediately switch inbox scope to .flagged.
        deps.inboxStore.reload()
        deps.inboxStore.filter = .flagged
        async let peopleReload: Void = deps.peopleStore.reload()
        async let notesReload: Void = deps.notesStore.reload()
        async let todayReload: Void = deps.todayStore.reload()
        _ = await (peopleReload, notesReload, todayReload)

        await waitUntil { deps.inboxStore.items.map(\.id) == [flaggedID] }
        XCTAssertEqual(deps.peopleStore.workspaces.map(\.name), ["Product"])
        XCTAssertEqual(deps.notesStore.personalNotes.map(\.title), ["Async Note"])
        XCTAssertEqual(deps.todayStore.followUps.map(\.id), [plainID])
        XCTAssertEqual(deps.inboxStore.items.map(\.id), [flaggedID])
    }

    @MainActor
    func testInboxCountsDoNotCapAtOneThousandReflectActiveScopeAndPaginateBeyondTwoHundred() async throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)
        let run = try service.coreStore.startRun(at: 1_766_000_000)

        var batch: [Observation] = []
        batch.reserveCapacity(1_050)
        for i in 1...40 {
            batch.append(Observation(
                sourceID: "ios-source-1",
                sourceEventID: "old-gmail-\(i)",
                capturedAt: 1_766_000_000 + Double(i),
                description: "Gmail, Old Sender \(i), Old Subject \(i)",
                title: "Old Sender \(i)",
                body: "Old Subject \(i)"
            ))
        }
        for i in 1...1_010 {
            batch.append(Observation(
                sourceID: "ios-source-1",
                sourceEventID: "new-msg-\(i)",
                capturedAt: 1_766_010_000 + Double(i),
                description: "Messages, Sender \(i), Body \(i)",
                title: "Sender \(i)",
                body: "Body \(i)"
            ))
        }
        _ = try service.coreStore.recordBatch(batch, runID: run, at: 1_766_020_000)

        let recentMessages = try service.coreStore.inbox(InboxQuery(scope: .inbox(app: "Messages", saved: false), limit: 30))
        try service.setRead(recentMessages.map(\.id), read: true)
        try service.setSaved(Array(recentMessages.prefix(3).map(\.id)), saved: true)

        let gmailEntries = try service.coreStore.inbox(InboxQuery(scope: .inbox(app: "Gmail", saved: false), limit: 10))
        try service.setFlag(Array(gmailEntries.prefix(5).map(\.id)), flagged: true)
        try service.hideAlerts(Array(gmailEntries.dropFirst(5).prefix(2).map(\.id)))

        let coreCounts = try service.coreAppCounts()
        XCTAssertEqual(coreCounts["Messages"], 1_010)
        XCTAssertEqual(coreCounts["Gmail"], 38)
        XCTAssertEqual(coreCounts.values.reduce(0, +), 1_048)

        let inboxStore = InboxStore(service: service, defaults: nil)
        inboxStore.setActive(true)
        await inboxStore.reloadAsync()

        XCTAssertEqual(inboxStore.scopedAllAppsCount, 1_048)
        XCTAssertEqual(inboxStore.scopedAppCounts["Messages"], 1_010)
        XCTAssertEqual(inboxStore.scopedAppCounts["Gmail"], 38)
        XCTAssertEqual(inboxStore.items.count, 200)
        XCTAssertTrue(inboxStore.hasMore)

        await inboxStore.loadMoreAsync()
        XCTAssertEqual(inboxStore.items.count, 400)
        XCTAssertTrue(inboxStore.hasMore)

        for target in [600, 800, 1_000] {
            await inboxStore.loadMoreAsync()
            XCTAssertEqual(inboxStore.items.count, target)
        }
        XCTAssertEqual(inboxStore.items.count, 1_000)
        XCTAssertTrue(inboxStore.hasMore)

        await inboxStore.loadMoreAsync()
        XCTAssertEqual(inboxStore.items.count, 1_048)
        XCTAssertFalse(inboxStore.hasMore)

        inboxStore.filter = .unread
        await inboxStore.reloadAsync()
        XCTAssertEqual(inboxStore.items.count, 200)
        XCTAssertTrue(inboxStore.hasMore)
        XCTAssertEqual(inboxStore.scopedAppCounts["Messages"], 980)
        XCTAssertEqual(inboxStore.scopedAppCounts["Gmail"], 38)
        XCTAssertEqual(inboxStore.scopedAllAppsCount, 1_018)
        XCTAssertEqual(inboxStore.scopedUnreadCount, 1_018)

        inboxStore.selectedApp = "Gmail"
        await inboxStore.reloadAsync()
        XCTAssertEqual(inboxStore.scopedUnreadCount, 38)
        XCTAssertEqual(inboxStore.items.count, 38)
        XCTAssertFalse(inboxStore.hasMore)
        XCTAssertEqual(inboxStore.scopedAppCounts["Messages"], 980)
        XCTAssertEqual(inboxStore.scopedAppCounts["Gmail"], 38)

        inboxStore.selectedApp = nil
        inboxStore.filter = .flagged
        await inboxStore.reloadAsync()
        XCTAssertEqual(inboxStore.scopedAppCounts, ["Gmail": 5])
        XCTAssertEqual(inboxStore.scopedAllAppsCount, 5)

        inboxStore.filter = .saved
        await inboxStore.reloadAsync()
        XCTAssertEqual(inboxStore.scopedAppCounts, ["Messages": 3])
        XCTAssertEqual(inboxStore.scopedAllAppsCount, 3)

        inboxStore.filter = .hidden
        await inboxStore.reloadAsync()
        XCTAssertEqual(inboxStore.scopedAppCounts, ["Gmail": 2])
        XCTAssertEqual(inboxStore.scopedAllAppsCount, 2)
    }
}
