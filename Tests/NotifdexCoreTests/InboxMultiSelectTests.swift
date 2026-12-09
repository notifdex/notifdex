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

    func testBulkFollowUpSummaryAndSnoozePresets() throws {
        let (store, initial) = try makeStoreWithFixtureAlerts()
        XCTAssertEqual(initial.count, 4)

        // No open follow-ups initially.
        let noneSummary = InboxBulkActionSummary(entries: initial)
        XCTAssertFalse(noneSummary.canMarkDone)
        XCTAssertFalse(noneSummary.canSnooze)
        XCTAssertEqual(noneSummary.openFollowUpCount, 0)
        XCTAssertTrue(noneSummary.openFollowUpIDs.isEmpty)

        // Schedule 3 follow-ups and complete 1 so we have 2 open, 1 completed, 1 unscheduled.
        try store.schedule(initial[0].id, dueAt: 1_700_000_000)
        try store.schedule(initial[1].id, dueAt: 1_700_010_000)
        try store.schedule(initial[2].id, dueAt: 1_700_020_000)
        try store.complete(initial[2].id)

        let refreshed = try store.inbox(InboxQuery())
        let byID = Dictionary(uniqueKeysWithValues: refreshed.map { ($0.id, $0) })
        let open1 = try XCTUnwrap(byID[initial[0].id])
        let open2 = try XCTUnwrap(byID[initial[1].id])
        let completed = try XCTUnwrap(byID[initial[2].id])
        let unscheduled = try XCTUnwrap(byID[initial[3].id])

        // Single open follow-up
        let single = InboxBulkActionSummary(entries: [open1])
        XCTAssertTrue(single.canMarkDone)
        XCTAssertTrue(single.canSnooze)
        XCTAssertEqual(single.openFollowUpCount, 1)
        XCTAssertEqual(single.openFollowUpIDs, [open1.id])
        XCTAssertEqual(single.markDoneTitle, "Mark Done")
        XCTAssertEqual(single.snoozeTitle, "Snooze")
        XCTAssertEqual(single.rescheduleTitle, "Reschedule")

        // Mixed selection: only open follow-ups are eligible targets.
        let mixed = InboxBulkActionSummary(entries: [open1, completed, open2, unscheduled])
        XCTAssertTrue(mixed.canMarkDone)
        XCTAssertTrue(mixed.canSnooze)
        XCTAssertEqual(mixed.openFollowUpCount, 2)
        XCTAssertEqual(mixed.openFollowUpIDs, [open1.id, open2.id])
        XCTAssertEqual(mixed.markDoneTitle, "Mark 2 Done")
        XCTAssertEqual(mixed.snoozeTitle, "Snooze 2 Follow-ups")
        XCTAssertEqual(mixed.rescheduleTitle, "Reschedule 2 Follow-ups")

        // Deterministic snooze preset calculation (9:00 AM +1 day / +7 days).
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let baseDate = try XCTUnwrap(calendar.date(from: DateComponents(
            year: 2026, month: 12, day: 8, hour: 15, minute: 30
        )))
        let tomorrowDue = FollowUpSnoozePreset.tomorrow.targetDueAt(from: baseDate, calendar: calendar)
        let expectedTomorrow = try XCTUnwrap(calendar.date(from: DateComponents(
            year: 2026, month: 12, day: 9, hour: 9, minute: 0
        )))
        XCTAssertEqual(tomorrowDue, expectedTomorrow.timeIntervalSince1970, accuracy: 0.001)

        let nextWeekDue = FollowUpSnoozePreset.nextWeek.targetDueAt(from: baseDate, calendar: calendar)
        let expectedNextWeek = try XCTUnwrap(calendar.date(from: DateComponents(
            year: 2026, month: 12, day: 15, hour: 9, minute: 0
        )))
        XCTAssertEqual(nextWeekDue, expectedNextWeek.timeIntervalSince1970, accuracy: 0.001)
    }

    func testBulkSchedulePresetsAndSummaryTitlesAcrossStates() throws {
        let (store, initial) = try makeStoreWithFixtureAlerts()
        try store.schedule(initial[0].id, dueAt: 1_700_000_000)
        try store.schedule(initial[1].id, dueAt: 1_700_010_000)

        let refreshed = try store.inbox(InboxQuery())
        let byID = Dictionary(uniqueKeysWithValues: refreshed.map { ($0.id, $0) })
        let open1 = try XCTUnwrap(byID[initial[0].id])
        let open2 = try XCTUnwrap(byID[initial[1].id])
        let unscheduled1 = try XCTUnwrap(byID[initial[2].id])
        let unscheduled2 = try XCTUnwrap(byID[initial[3].id])

        // Single unscheduled vs single open follow-up
        let singleUnscheduled = InboxBulkActionSummary(entries: [unscheduled1])
        XCTAssertEqual(singleUnscheduled.followUpMenuTitle, "Follow Up")
        XCTAssertEqual(singleUnscheduled.scheduleTitle, "Add Follow-up")

        let singleOpen = InboxBulkActionSummary(entries: [open1])
        XCTAssertEqual(singleOpen.followUpMenuTitle, "Follow Up")
        XCTAssertEqual(singleOpen.scheduleTitle, "Reschedule")

        // Multiple unscheduled or mixed -> "Schedule N Alerts"
        let multiUnscheduled = InboxBulkActionSummary(entries: [unscheduled1, unscheduled2])
        XCTAssertEqual(multiUnscheduled.followUpMenuTitle, "Follow Up 2 Alerts")
        XCTAssertEqual(multiUnscheduled.scheduleTitle, "Schedule 2 Alerts")

        let mixed = InboxBulkActionSummary(entries: [open1, unscheduled1, unscheduled2])
        XCTAssertEqual(mixed.followUpMenuTitle, "Follow Up 3 Alerts")
        XCTAssertEqual(mixed.scheduleTitle, "Schedule 3 Alerts")
        XCTAssertTrue(mixed.canMarkDone)
        XCTAssertEqual(mixed.openFollowUpIDs, [open1.id])
        XCTAssertEqual(mixed.markDoneTitle, "Mark Done")

        // All selected already open -> "Reschedule N Follow-ups"
        let allOpen = InboxBulkActionSummary(entries: [open1, open2])
        XCTAssertEqual(allOpen.followUpMenuTitle, "Follow Up 2 Alerts")
        XCTAssertEqual(allOpen.scheduleTitle, "Reschedule 2 Follow-ups")

        // Schedule preset calculations: Today before 5 PM -> 5:00 PM today; after 5 PM -> now (stays on today).
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))

        let morning = try XCTUnwrap(calendar.date(from: DateComponents(
            year: 2026, month: 12, day: 8, hour: 10, minute: 15
        )))
        let expectedFivePM = try XCTUnwrap(calendar.date(from: DateComponents(
            year: 2026, month: 12, day: 8, hour: 17, minute: 0
        )))
        XCTAssertEqual(
            FollowUpSchedulePreset.today.targetDueAt(from: morning, calendar: calendar),
            expectedFivePM.timeIntervalSince1970,
            accuracy: 0.001
        )

        let evening = try XCTUnwrap(calendar.date(from: DateComponents(
            year: 2026, month: 12, day: 8, hour: 21, minute: 30
        )))
        XCTAssertEqual(
            FollowUpSchedulePreset.today.targetDueAt(from: evening, calendar: calendar),
            evening.timeIntervalSince1970,
            accuracy: 0.001
        )

        // Tomorrow & Next Week align with FollowUpSnoozePreset.
        XCTAssertEqual(
            FollowUpSchedulePreset.tomorrow.targetDueAt(from: morning, calendar: calendar),
            FollowUpSnoozePreset.tomorrow.targetDueAt(from: morning, calendar: calendar),
            accuracy: 0.001
        )
        XCTAssertEqual(
            FollowUpSchedulePreset.nextWeek.targetDueAt(from: morning, calendar: calendar),
            FollowUpSnoozePreset.nextWeek.targetDueAt(from: morning, calendar: calendar),
            accuracy: 0.001
        )
    }

    func testAtomicBulkFollowUpScheduleCompleteRollbackAndSyncPropagation() throws {
        let (store, entries) = try makeStoreWithFixtureAlerts()
        let ids = entries.map(\.id)
        let firstTwo = Array(ids.prefix(2))

        // Empty batch is a safe no-op.
        try store.schedule([], dueAt: 1_700_000_000)
        try store.complete([])

        // Invalid non-finite dueAt throws.
        XCTAssertThrowsError(try store.schedule(firstTwo, dueAt: .nan))

        // Bulk schedule atomically creates open follow-ups.
        try store.schedule(firstTwo, dueAt: 1_700_000_000)
        let openAfterSchedule = try store.inbox(InboxQuery(scope: .followUps))
        XCTAssertEqual(Set(openAfterSchedule.map(\.id)), Set(firstTwo))
        XCTAssertTrue(openAfterSchedule.allSatisfy { $0.dueAt == 1_700_000_000 && !$0.done })

        // Atomicity: bulk schedule containing a non-existent ID must roll back completely.
        XCTAssertThrowsError(try store.schedule([ids[0], 999_999], dueAt: 1_700_500_000))
        let afterFailedSchedule = try store.inbox(InboxQuery(scope: .followUps))
        XCTAssertEqual(try XCTUnwrap(afterFailedSchedule.first { $0.id == ids[0] }).dueAt, 1_700_000_000)

        // Bulk reschedule updates both items atomically.
        try store.schedule(firstTwo, dueAt: 1_700_200_000)
        let afterReschedule = try store.inbox(InboxQuery(scope: .followUps))
        XCTAssertTrue(afterReschedule.allSatisfy { $0.dueAt == 1_700_200_000 && !$0.done })

        // Atomicity: bulk complete containing an alert without a scheduled follow-up must roll back completely.
        XCTAssertThrowsError(try store.complete([ids[0], ids[2]]))
        let afterFailedComplete = try store.inbox(InboxQuery(scope: .followUps))
        XCTAssertEqual(Set(afterFailedComplete.map(\.id)), Set(firstTwo))

        // Sync workflow version & cross-device twin propagation on bulk schedule and bulk complete.
        let macDirect = try store.recordDirectObservation(
            sourceID: "mac-local",
            originDeviceID: "mac-1",
            appLabel: "Messages",
            title: "Eve",
            body: "Sync twin follow-up",
            capturedAt: 100,
            origin: .mac,
            channel: .macosAX
        )
        let iosDirect = try store.recordDirectObservation(
            sourceID: "ios-shortcuts",
            originDeviceID: "ios-1",
            appLabel: "Messages",
            title: "Eve",
            body: "Sync twin follow-up",
            capturedAt: 101,
            origin: .iphone,
            channel: .iosShortcuts
        )
        let syncBatch = [macDirect.observationID, ids[0]]
        let versionBefore = try XCTUnwrap(try store.provenanceByObservationID(for: [macDirect.observationID, iosDirect.observationID])[macDirect.observationID]?.workflowVersion)
        let twinVersionBefore = try XCTUnwrap(try store.provenanceByObservationID(for: [macDirect.observationID, iosDirect.observationID])[iosDirect.observationID]?.workflowVersion)

        try store.schedule(syncBatch, dueAt: 1_700_300_000)
        let provAfterSnooze = try store.provenanceByObservationID(for: [macDirect.observationID, iosDirect.observationID])
        XCTAssertEqual(provAfterSnooze[macDirect.observationID]?.workflowVersion, versionBefore + 1)
        XCTAssertEqual(provAfterSnooze[iosDirect.observationID]?.workflowVersion, twinVersionBefore + 1)
        let twinAfterSnooze = try XCTUnwrap(try store.inbox(InboxQuery()).first { $0.id == iosDirect.observationID })
        XCTAssertEqual(twinAfterSnooze.dueAt, 1_700_300_000)
        XCTAssertFalse(twinAfterSnooze.done)

        // Bulk complete marks follow-ups done and propagates to the cross-device twin.
        try store.complete([macDirect.observationID, ids[0], ids[1]])
        let openAfterComplete = try store.inbox(InboxQuery(scope: .followUps))
        XCTAssertTrue(openAfterComplete.isEmpty)
        let provAfterComplete = try store.provenanceByObservationID(for: [macDirect.observationID, iosDirect.observationID])
        XCTAssertEqual(provAfterComplete[macDirect.observationID]?.workflowVersion, versionBefore + 2)
        XCTAssertEqual(provAfterComplete[iosDirect.observationID]?.workflowVersion, twinVersionBefore + 2)
        let twinAfterComplete = try XCTUnwrap(try store.inbox(InboxQuery()).first { $0.id == iosDirect.observationID })
        XCTAssertTrue(twinAfterComplete.done)
    }

    func testSelectionPruningRemovesFollowUpsLeavingToday() throws {
        let selection: Set<Int64> = [10, 20, 30]
        // Items 10 and 20 left Today (completed or snoozed out); only 30 and 40 remain visible.
        let pruned = InboxSelectionState.pruningUnavailable(
            selection: selection,
            visibleIDs: [30, 40]
        )
        XCTAssertEqual(pruned, [30])

        // Empty selection remains empty.
        XCTAssertTrue(InboxSelectionState.pruningUnavailable(selection: [], visibleIDs: [30]).isEmpty)
    }
}
