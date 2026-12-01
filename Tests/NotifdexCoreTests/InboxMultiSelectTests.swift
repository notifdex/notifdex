import XCTest
@testable import NotifdexCore

final class InboxMultiSelectTests: XCTestCase {
    private func makeStoreWithFixtureAlerts() throws -> (CaptureStore, [InboxEntry]) {
        let store = try CaptureStore(path: ":memory:")
        let run = try store.startRun(at: 1)
        let fixtures: [(String, String, String, String, Double)] = [
            ("1", "Messages", "Alice", "First ping", 10),
            ("2", "X", "Bob", "Second update", 20),
            ("3", "Gmail", "Carol", "Third email", 30),
            ("4", "X", "Dana", "Fourth reply", 40)
        ]
        for (id, app, title, body, time) in fixtures {
            try store.record(Observation(
                sourceID: "fixture",
                sourceEventID: id,
                capturedAt: time,
                description: "\(app), \(title), \(body), from iPhone",
                title: title,
                body: body
            ), runID: run)
        }
        let entries = try store.inbox(InboxQuery())
        return (store, entries)
    }

    func testBulkActionSummaryReflectsSingleUniformAndMixedSelections() throws {
        let (store, initial) = try makeStoreWithFixtureAlerts()
        XCTAssertEqual(initial.count, 4)

        // Mark entry[0] read & flagged; entry[1] saved; entry[2] untouched.
        try store.setRead(initial[0].id, read: true)
        try store.setFlag(initial[0].id, flagged: true)
        try store.setSaved(initial[1].id, saved: true)

        let entries = try store.inbox(InboxQuery())
        let readFlagged = entries[0]
        let savedUnread = entries[1]
        let untouched = entries[2]

        // Single item
        let single = InboxBulkActionSummary(entries: [readFlagged])
        XCTAssertEqual(single.count, 1)
        XCTAssertTrue(single.isSingle)
        XCTAssertFalse(single.isMultiple)
        XCTAssertFalse(single.canMarkRead)
        XCTAssertTrue(single.canMarkUnread)
        XCTAssertEqual(single.markUnreadTitle, "Mark Unread")
        XCTAssertFalse(single.canFlag)
        XCTAssertTrue(single.canUnflag)
        XCTAssertEqual(single.unflagTitle, "Remove Flag")
        XCTAssertTrue(single.canSave)
        XCTAssertEqual(single.saveTitle, "Save for Later")
        XCTAssertEqual(single.hideTitle, "Hide Alert")

        // Mixed multiple selection
        let mixed = InboxBulkActionSummary(entries: [readFlagged, savedUnread, untouched])
        XCTAssertEqual(mixed.count, 3)
        XCTAssertTrue(mixed.isMultiple)
        XCTAssertTrue(mixed.canMarkRead)
        XCTAssertTrue(mixed.canMarkUnread)
        XCTAssertEqual(mixed.markReadTitle, "Mark 3 as Read")
        XCTAssertEqual(mixed.markUnreadTitle, "Mark 3 as Unread")
        XCTAssertTrue(mixed.canFlag)
        XCTAssertTrue(mixed.canUnflag)
        XCTAssertEqual(mixed.flagTitle, "Flag 3 Alerts")
        XCTAssertEqual(mixed.unflagTitle, "Remove Flag from 3 Alerts")
        XCTAssertTrue(mixed.canSave)
        XCTAssertTrue(mixed.canUnsave)
        XCTAssertEqual(mixed.saveTitle, "Save 3 Alerts")
        XCTAssertEqual(mixed.unsaveTitle, "Remove 3 from Saved")
        XCTAssertEqual(mixed.hideTitle, "Hide 3 Alerts")
        // Floating bar smart defaults: apply action whenever any item lacks that state.
        XCTAssertTrue(mixed.bulkReadTarget)
        XCTAssertTrue(mixed.bulkFlagTarget)
        XCTAssertTrue(mixed.bulkSaveTarget)

        // Uniform all-read / all-flagged / all-saved selection
        try store.setRead([savedUnread.id, untouched.id], read: true)
        try store.setFlag([savedUnread.id, untouched.id], flagged: true)
        try store.setSaved([readFlagged.id, untouched.id], saved: true)
        let refreshed = try store.inbox(InboxQuery())
        let uniform = InboxBulkActionSummary(entries: Array(refreshed.prefix(3)))
        XCTAssertFalse(uniform.canMarkRead)
        XCTAssertTrue(uniform.canMarkUnread)
        XCTAssertFalse(uniform.bulkReadTarget)
        XCTAssertFalse(uniform.bulkFlagTarget)
        XCTAssertFalse(uniform.bulkSaveTarget)
    }

    func testSelectionStateReconciliationAutoReadAndCollapsePruning() throws {
        let (_, entries) = try makeStoreWithFixtureAlerts()
        let ids = entries.map(\.id)
        let visibleSet = Set(ids)

        // Auto-mark-read only fires for single selection.
        XCTAssertEqual(InboxSelectionState.autoMarkReadID(for: [ids[0]]), ids[0])
        XCTAssertNil(InboxSelectionState.autoMarkReadID(for: []))
        XCTAssertNil(InboxSelectionState.autoMarkReadID(for: [ids[0], ids[1]]))

        // SwiftUI clearing a single row that just left the visible list (e.g., Unread filter) keeps it open.
        let retained = InboxSelectionState.reconciledSelection(
            current: [ids[0]],
            proposed: [],
            visibleIDs: Set(ids.dropFirst()),
            retainsSingleMissingRow: true
        )
        XCTAssertEqual(retained, [ids[0]])

        // If the row is still visible, clearing is respected.
        let clearedVisible = InboxSelectionState.reconciledSelection(
            current: [ids[0]],
            proposed: [],
            visibleIDs: visibleSet,
            retainsSingleMissingRow: true
        )
        XCTAssertTrue(clearedVisible.isEmpty)

        // Multi-selection is not falsely retained when cleared.
        let clearedMulti = InboxSelectionState.reconciledSelection(
            current: [ids[0], ids[1]],
            proposed: [],
            visibleIDs: Set(ids.dropFirst(2)),
            retainsSingleMissingRow: true
        )
        XCTAssertTrue(clearedMulti.isEmpty)

        // Collapsing an app section prunes only IDs from that collapsed app.
        var presentation = InboxPresentation(order: .byApp)
        presentation.toggle("X")
        let xIDs = Set(entries.filter { $0.app == "X" }.map(\.id))
        let nonXIDs = Set(entries.filter { $0.app != "X" }.map(\.id))
        let pruned = InboxSelectionState.pruningCollapsed(
            selection: visibleSet,
            entries: entries,
            presentation: presentation
        )
        XCTAssertEqual(pruned, nonXIDs)
        XCTAssertTrue(pruned.isDisjoint(with: xIDs))

        // Context-menu target resolution preserves visible display order.
        let targets = InboxSelectionState.resolveTargets(
            ids: Set([ids[2], ids[0]]),
            visibleEntries: entries
        )
        XCTAssertEqual(targets.map(\.id), [ids[0], ids[2]])
    }

    func testAtomicBulkStoreActionsAndRollbackOnFailure() throws {
        let (store, entries) = try makeStoreWithFixtureAlerts()
        let allIDs = entries.map(\.id)
        let firstTwo = Array(allIDs.prefix(2))

        // Empty batch is a safe no-op.
        try store.setRead([], read: true)
        try store.setFlag([], flagged: true)
        try store.setSaved([], saved: true)
        try store.hideAlerts([])
        try store.restoreAlerts([])

        // Bulk read / flag / save
        try store.setRead(firstTwo, read: true)
        try store.setFlag(firstTwo, flagged: true)
        try store.setSaved(firstTwo, saved: true)

        let afterBulk = try store.inbox(InboxQuery())
        for entry in afterBulk where firstTwo.contains(entry.id) {
            XCTAssertTrue(entry.isRead)
            XCTAssertTrue(entry.isFlagged)
            XCTAssertTrue(entry.saved)
        }
        for entry in afterBulk where !firstTwo.contains(entry.id) {
            XCTAssertFalse(entry.isRead)
            XCTAssertFalse(entry.isFlagged)
            XCTAssertFalse(entry.saved)
        }

        // Atomicity: a batch containing a non-existent ID must roll back completely.
        XCTAssertThrowsError(try store.setFlag([allIDs[2], 999_999], flagged: true))
        let afterFailedFlag = try store.inbox(InboxQuery())
        XCTAssertFalse(try XCTUnwrap(afterFailedFlag.first { $0.id == allIDs[2] }).isFlagged)

        // Bulk hide and bulk restore
        try store.hideAlerts(firstTwo)
        let remainingInbox = try store.inbox(InboxQuery())
        XCTAssertEqual(Set(remainingInbox.map(\.id)), Set(allIDs.dropFirst(2)))

        let hidden = try store.inbox(InboxQuery(scope: .hidden(app: nil)))
        XCTAssertEqual(Set(hidden.map(\.id)), Set(firstTwo))
        let hiddenSummary = InboxBulkActionSummary(entries: hidden)
        XCTAssertEqual(Set(hiddenSummary.individuallyHiddenIDs), Set(firstTwo))
        XCTAssertEqual(hiddenSummary.restoreTitle, "Restore 2 Alerts")

        try store.restoreAlerts(firstTwo)
        let restoredInbox = try store.inbox(InboxQuery())
        XCTAssertEqual(restoredInbox.count, 4)
    }

    func testBulkTitleAndBodyHideRulesDeduplicatePreviewAndApplyAtomically() throws {
        let store = try CaptureStore(path: ":memory:")
        let run = try store.startRun(at: 1)
        let fixtures: [(String, String, String, String, Double)] = [
            ("1", "Gmail", "Promo", "Buy now", 10),
            ("2", "Gmail", "Promo", "Limited offer", 20),
            ("3", "X", "Digest", "Buy now", 30),
            ("4", "Gmail", "Important", "Meeting at 3", 40)
        ]
        for (id, app, title, body, time) in fixtures {
            try store.record(Observation(
                sourceID: "fixture",
                sourceEventID: id,
                capturedAt: time,
                description: "\(app), \(title), \(body), from iPhone",
                title: title,
                body: body
            ), runID: run)
        }

        let entries = try store.inbox(InboxQuery())
        let promoEntries = entries.filter { $0.title == "Promo" }
        let singleTitleSummary = InboxBulkActionSummary(entries: promoEntries)
        // Both Gmail "Promo" alerts collapse to 1 unique title rule, 2 unique body rules.
        XCTAssertEqual(singleTitleSummary.titleHideRules.count, 1)
        XCTAssertEqual(singleTitleSummary.hideByTitleTitle, "Hide All with This Title")
        XCTAssertEqual(singleTitleSummary.bodyHideRules.count, 2)
        XCTAssertEqual(singleTitleSummary.hideByBodyTitle, "Hide All Matching These 2 Bodies")

        let mixedEntries = entries.filter { $0.title != "Important" }
        let mixedSummary = InboxBulkActionSummary(entries: mixedEntries)
        XCTAssertEqual(mixedSummary.titleHideRules.count, 2)
        XCTAssertEqual(mixedSummary.hideByTitleTitle, "Hide All Matching These 2 Titles")
        XCTAssertEqual(try store.previewHideRules(mixedSummary.titleHideRules), 3)

        // Apply both title rules atomically and verify only "Important" remains.
        let added = try store.addHideRules(mixedSummary.titleHideRules)
        XCTAssertEqual(added.count, 2)
        let afterHide = try store.inbox(InboxQuery())
        XCTAssertEqual(afterHide.map(\.title), ["Important"])

        // Re-adding identical rules throws since all already exist.
        XCTAssertThrowsError(try store.addHideRules(mixedSummary.titleHideRules))

        // Undo removes both rules atomically.
        try store.removeHideRules(added)
        XCTAssertEqual(try store.inbox(InboxQuery()).count, 4)
    }
}
