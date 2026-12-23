import CSQLite
import Foundation
import XCTest
@testable import NotifdexCore

final class InboxTriageTests: XCTestCase {
    func testDateOrderAndFiltersApplyBeforeLimitAndSelectionCanRemainOpen() throws {
        let store = try CaptureStore(path: ":memory:")
        let run = try store.startRun(at: 1)
        func capture(_ body: String, app: String = "Gmail", at time: Double) throws {
            try store.record(Observation(sourceID: "fixture", sourceEventID: body, capturedAt: time,
                                         description: "\(app), Alex, \(body), from iPhone",
                                         title: "Alex", body: body), runID: run)
        }
        try capture("review newer", at: 20)
        try capture("review oldest", at: 5)
        try capture("review tie", at: 20)
        try capture("review other app", app: "X", at: 3)
        try capture("unrelated", at: 2)

        var query = InboxQuery(scope: .inbox(app: "Gmail", saved: false), search: "review",
                               limit: 1, readFilter: .unread, order: .oldestFirst)
        let oldest = try XCTUnwrap(store.inbox(query).first)
        XCTAssertEqual(oldest.body, "review oldest")
        try store.setRead(oldest.id, read: true)
        XCTAssertEqual(try store.inbox(query).first?.body, "review newer")
        XCTAssertEqual(try store.selectedInboxEntry(oldest.id, in: query)?.isRead, true)

        query.order = .newestFirst
        XCTAssertEqual(try store.inbox(query).first?.body, "review tie")
        query.readFilter = .read
        XCTAssertEqual(try store.inbox(query).map(\.id), [oldest.id])
        try store.setRead(oldest.id, read: false)
        XCTAssertTrue(try store.inbox(query).isEmpty)
        XCTAssertEqual(try store.selectedInboxEntry(oldest.id, in: query)?.isRead, false)
        query.search = "missing"
        XCTAssertNil(try store.selectedInboxEntry(oldest.id, in: query))
    }

    func testV5FlagsSurviveReopenAndHideWithoutChangingReadOrSaved() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("capture.db").path
        do {
            var db: OpaquePointer?
            XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
            defer { sqlite3_close(db) }
            for resource in ["schema", "inbox-work", "filters", "person-matches", "person-notes"] {
                let sql = try CaptureStore.schema(named: resource)
                XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
            }
            let fixture = """
                PRAGMA user_version = 5;
                INSERT INTO capture_runs VALUES ('old', 1, 2, 2);
                INSERT INTO observations VALUES (42, 'phone', 'banner', 'old', 2, 'iphone',
                    'Gmail', 'Alex', '', 'Hello', 'Gmail, Alex, Hello, from iPhone', 1);
                INSERT INTO read_observations VALUES (42);
                INSERT INTO observation_work (observation_id, saved, due_at) VALUES (42, 1, 3);
                """
            XCTAssertEqual(sqlite3_exec(db, fixture, nil, nil, nil), SQLITE_OK)
        }
        let query = InboxQuery(scope: .flagged(app: "Gmail"), readFilter: .read)
        do {
            let store = try CaptureStore(path: path)
            XCTAssertTrue(try store.inbox(query).isEmpty)
            XCTAssertThrowsError(try store.setFlag(999, flagged: true))
            try store.setFlag(42, flagged: true)
            try store.setFlag(42, flagged: true)
            try store.hideAlert(42)
            try store.hideSubject(app: "Gmail", subject: "Hello")
            XCTAssertTrue(try store.inbox(query).isEmpty)
        }
        let store = try CaptureStore(path: path)
        XCTAssertEqual(try store.inbox(InboxQuery(scope: .hidden(app: nil))).first?.isFlagged, true)
        try store.restoreAlert(42)
        XCTAssertTrue(try store.inbox(query).isEmpty)
        try store.restoreSubject(app: "Gmail", subject: "Hello")
        let flagged = try XCTUnwrap(store.inbox(query).first)
        XCTAssertEqual(flagged.id, 42)
        XCTAssertTrue(flagged.isRead)
        XCTAssertTrue(flagged.saved)
        XCTAssertEqual(flagged.dueAt, 3)
        try store.setFlag(42, flagged: false)
        try store.setFlag(42, flagged: false)
        XCTAssertTrue(try store.inbox(query).isEmpty)
        let retainedAfterUnflag = try XCTUnwrap(store.selectedInboxEntry(42, in: query))
        XCTAssertEqual(retainedAfterUnflag.id, 42)
        XCTAssertFalse(retainedAfterUnflag.isFlagged)
        try store.hideAlert(42)
        XCTAssertNil(try store.selectedInboxEntry(42, in: query))
        try store.restoreAlert(42)
        XCTAssertEqual(try store.inbox(InboxQuery()).first?.saved, true)
    }

    func testPinnedUnreadIDsKeepClickedRowsVisibleUntilClearedWithoutInflatingUnreadCount() throws {
        let store = try CaptureStore(path: ":memory:")
        let run = try store.startRun(at: 1)
        func capture(_ id: String, app: String = "Gmail", title: String = "Alex", body: String, at time: Double) throws {
            try store.record(Observation(
                sourceID: "fixture",
                sourceEventID: id,
                capturedAt: time,
                description: "\(app), \(title), \(body), from iPhone",
                title: title,
                body: body
            ), runID: run)
        }
        try capture("1", app: "Gmail", body: "First", at: 10)
        try capture("2", app: "Messages", body: "Second", at: 20)
        try capture("3", app: "Gmail", body: "Third", at: 30)

        let unreadQuery = InboxQuery(scope: .inbox(app: nil, saved: false), readFilter: .unread, order: .newestFirst)
        let initial = try store.collapsedInbox(unreadQuery).map(\.primary)
        XCTAssertEqual(initial.map(\.body), ["Third", "Second", "First"])
        XCTAssertEqual(try store.countUnread(matching: unreadQuery), 3)

        // Click the middle item ("Second") -> marks read, stays pinned in place.
        let middleID = initial[1].id
        let transitioned = try store.setReadReturningTransitioned([middleID], read: true)
        var retention = UnreadSessionRetention()
        retention.retainOpened(transitioned, readFilter: .unread, hasTriageControls: true)
        XCTAssertEqual(retention.activePinnedIDs(readFilter: .unread, hasTriageControls: true), [middleID])

        // Without pinned IDs, the read row disappears from the Unread query.
        XCTAssertEqual(try store.collapsedInbox(unreadQuery).map(\.primary.body), ["Third", "First"])

        // With pinned IDs, the read row stays in its original position with read styling (`isRead == true`).
        let pinnedRows = try store.collapsedInbox(
            unreadQuery,
            pinnedUnreadIDs: retention.activePinnedIDs(readFilter: .unread, hasTriageControls: true)
        ).map(\.primary)
        XCTAssertEqual(pinnedRows.map(\.body), ["Third", "Second", "First"])
        XCTAssertEqual(pinnedRows.map(\.isRead), [false, true, false])

        // Unread badge count decrements immediately despite the row staying visible.
        XCTAssertEqual(try store.countUnread(matching: unreadQuery), 2)

        // Toggling Mark Unread and back to Mark Read keeps the row in place seamlessly.
        try store.setRead(middleID, read: false)
        let afterMarkUnread = try store.collapsedInbox(
            unreadQuery,
            pinnedUnreadIDs: retention.activePinnedIDs(readFilter: .unread, hasTriageControls: true)
        ).map(\.primary)
        XCTAssertEqual(afterMarkUnread.map(\.body), ["Third", "Second", "First"])
        XCTAssertEqual(afterMarkUnread.map(\.isRead), [false, false, false])
        XCTAssertEqual(try store.countUnread(matching: unreadQuery), 3)

        try store.setRead(middleID, read: true)
        let afterReMarkRead = try store.collapsedInbox(
            unreadQuery,
            pinnedUnreadIDs: retention.activePinnedIDs(readFilter: .unread, hasTriageControls: true)
        ).map(\.primary)
        XCTAssertEqual(afterReMarkRead.map(\.body), ["Third", "Second", "First"])
        XCTAssertEqual(afterReMarkRead.map(\.isRead), [false, true, false])

        // Selection pruning respects retained IDs so the clicked row stays selected in Unread.
        let keptSelection = InboxSelectionState.pruningAfterMarkingRead(
            selection: [middleID],
            markedReadIDs: [middleID],
            readFilter: .unread,
            retainedIDs: retention.activePinnedIDs(readFilter: .unread, hasTriageControls: true)
        )
        XCTAssertEqual(keptSelection, [middleID])

        // Other filters (app, search, hidden, flagged) still apply even when pinned.
        let gmailOnly = InboxQuery(scope: .inbox(app: "Gmail", saved: false), readFilter: .unread, order: .newestFirst)
        XCTAssertEqual(
            try store.collapsedInbox(gmailOnly, pinnedUnreadIDs: [middleID]).map(\.primary.body),
            ["Third", "First"]
        )
        try store.hideAlert(middleID)
        XCTAssertEqual(
            try store.collapsedInbox(unreadQuery, pinnedUnreadIDs: [middleID]).map(\.primary.body),
            ["Third", "First"]
        )
        try store.restoreAlert(middleID)

        // Flagged mode: unflagging a pinned row removes it immediately.
        try store.setFlag(middleID, flagged: true)
        let flaggedUnread = InboxQuery(scope: .flagged(app: nil), readFilter: .unread, order: .newestFirst)
        XCTAssertEqual(
            try store.collapsedInbox(flaggedUnread, pinnedUnreadIDs: [middleID]).map(\.primary.id),
            [middleID]
        )
        try store.setFlag(middleID, flagged: false)
        XCTAssertTrue(try store.collapsedInbox(flaggedUnread, pinnedUnreadIDs: [middleID]).isEmpty)

        // Switching to .read filter never leaks unread items even if pinnedIDs is non-empty.
        let readQuery = InboxQuery(scope: .inbox(app: nil, saved: false), readFilter: .read, order: .newestFirst)
        XCTAssertEqual(
            try store.collapsedInbox(readQuery, pinnedUnreadIDs: Set(initial.map(\.id))).map(\.primary.id),
            [middleID]
        )

        // Navigating away / refreshing clears retention so newly-read rows are removed.
        retention.clear()
        XCTAssertTrue(retention.isEmpty)
        XCTAssertEqual(
            try store.collapsedInbox(
                unreadQuery,
                pinnedUnreadIDs: retention.activePinnedIDs(readFilter: .unread, hasTriageControls: true)
            ).map(\.primary.body),
            ["Third", "First"]
        )
    }

    func testUnreadSessionRetentionOnlyRetainsInTriageUnreadMode() {
        var retention = UnreadSessionRetention()
        retention.retainOpened([1], readFilter: .all, hasTriageControls: true)
        retention.retainOpened([2], readFilter: .read, hasTriageControls: true)
        retention.retainOpened([3], readFilter: .unread, hasTriageControls: false)
        XCTAssertTrue(retention.isEmpty)

        retention.retainOpened([4, 5], readFilter: .unread, hasTriageControls: true)
        XCTAssertEqual(retention.activePinnedIDs(readFilter: .unread, hasTriageControls: true), [4, 5])
        XCTAssertTrue(retention.activePinnedIDs(readFilter: .all, hasTriageControls: true).isEmpty)
        XCTAssertTrue(retention.activePinnedIDs(readFilter: .unread, hasTriageControls: false).isEmpty)

        retention.remove([4])
        XCTAssertEqual(retention.pinnedIDs, [5])
        retention.clear()
        XCTAssertTrue(retention.isEmpty)
    }
}
