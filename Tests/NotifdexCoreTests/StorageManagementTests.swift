import Foundation
import XCTest
@testable import NotifdexCore

final class StorageManagementTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("NotifdexStorageMgmtTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    private func makeStore(named name: String = "capture") throws -> (CaptureStore, URL) {
        let url = tempDir.appendingPathComponent("\(name).db")
        let store = try CaptureStore(path: url.path)
        return (store, url)
    }

    func testStorageUsageReportCalculatesWalSidecarsMediaAndCategoryBreakdown() throws {
        let (store, dbURL) = try makeStore()
        let runID = try store.startRun(at: 1_700_000_000)

        let payload = String(repeating: "Notification payload text ", count: 120)
        try store.record(Observation(
            sourceID: "mac:notificationcenter", sourceEventID: "ev-1", capturedAt: 1_700_000_100,
            description: "Gmail, Alice, \(payload), from iPhone", title: "Alice", body: payload
        ), runID: runID)
        try store.record(Observation(
            sourceID: "mac:notificationcenter", sourceEventID: "ev-2", capturedAt: 1_700_500_000,
            description: "X, Bob, Hello world, from iPhone", title: "Bob", body: "Hello world"
        ), runID: runID)

        // Create a synthetic custom backdrop media file alongside the DB.
        let mediaURL = tempDir.appendingPathComponent("custom-backdrop.img")
        try Data(repeating: 0xAB, count: 4096).write(to: mediaURL)

        let report = try store.storageUsageReport(
            databaseURL: dbURL,
            mediaFileURLs: [mediaURL],
            at: 1_700_600_000
        )

        XCTAssertEqual(report.observationCount, 2)
        XCTAssertEqual(report.oldestObservationAt, 1_700_000_100)
        XCTAssertEqual(report.newestObservationAt, 1_700_500_000)
        XCTAssertEqual(report.calculatedAt, 1_700_600_000)
        XCTAssertEqual(report.attachmentsAndMediaBytes, 4096)
        XCTAssertGreaterThan(report.databaseFileBytes + report.walBytes, 0)
        XCTAssertGreaterThan(report.contentAndPayloadsBytes, 3000)
        XCTAssertGreaterThanOrEqual(report.recordsAndMetadataBytes, 0)
        XCTAssertGreaterThanOrEqual(report.indexesAndOverheadBytes, 0)
        XCTAssertEqual(
            report.totalBytes,
            report.databaseFileBytes + report.walBytes + report.shmBytes + report.auxiliaryDatabaseBytes + report.attachmentsAndMediaBytes
        )
        XCTAssertFalse(report.formattedTotalSize.isEmpty)
    }

    func testAgeCleanupReclaimsSpacePreservesProtectedAndUserDataAndMaintainsIntegrity() throws {
        let (store, dbURL) = try makeStore()
        let now: Double = 1_760_000_000
        let day: Double = 86_400
        let runID = try store.startRun(at: now - 400 * day)

        // Seed 60 large old disposable observations (120 days old) with read/hidden rows to exercise FK cleanup.
        let bigBody = String(repeating: "Archived alert body content for space reclamation check. ", count: 60)
        for i in 0..<60 {
            try store.record(Observation(
                sourceID: "mac:notificationcenter", sourceEventID: "old-\(i)",
                capturedAt: now - 120 * day + Double(i),
                description: "Gmail, Digest \(i), \(bigBody), from iPhone",
                title: "Digest \(i)", body: bigBody
            ), runID: runID)
        }
        // Mark some old disposable alerts as read or individually hidden so FK tables are populated.
        let allOld = try store.inbox(InboxQuery(limit: 100))
        if let first = allOld.first {
            try store.setRead(first.id, read: true)
        }
        if allOld.count > 1 {
            try store.hideAlert(allOld[1].id, at: now - 100 * day)
        }

        // Seed 4 old PROTECTED observations (120 days old): saved, flagged, active follow-up, person-linked.
        let protectedCases = ["SavedAlert", "FlaggedAlert", "FollowUpAlert", "PersonLinkedAlert"]
        for (idx, name) in protectedCases.enumerated() {
            try store.record(Observation(
                sourceID: "mac:notificationcenter", sourceEventID: "prot-\(idx)",
                capturedAt: now - 120 * day - Double(idx + 1),
                description: "X, \(name), Keep me safe, from iPhone",
                title: name, body: "Keep me safe"
            ), runID: runID)
        }
        let recentEntryTime = now - 5 * day
        try store.record(Observation(
            sourceID: "mac:notificationcenter", sourceEventID: "recent-1",
            capturedAt: recentEntryTime,
            description: "X, RecentFriend, Fresh message, from iPhone",
            title: "RecentFriend", body: "Fresh message"
        ), runID: runID)

        let rows = try store.inbox(InboxQuery(limit: 200))
        let savedID = try XCTUnwrap(rows.first(where: { $0.title == "SavedAlert" })?.id)
        let flaggedID = try XCTUnwrap(rows.first(where: { $0.title == "FlaggedAlert" })?.id)
        let followUpID = try XCTUnwrap(rows.first(where: { $0.title == "FollowUpAlert" })?.id)
        let linkedID = try XCTUnwrap(rows.first(where: { $0.title == "PersonLinkedAlert" })?.id)

        try store.setSaved(savedID, saved: true)
        try store.setFlag(flaggedID, flagged: true)
        try store.schedule(followUpID, dueAt: now + 3 * day)
        let wsID = try store.createWorkspace(name: "VIPs")
        let personID = try store.createPerson(name: "Dana Kim", linking: linkedID, workspace: wsID)
        _ = try store.addPersonNote(person: personID, title: "Bio", body: "Key contact", at: now - 10 * day)
        _ = try store.savePersonalNote(folderID: nil, title: "Scratchpad", body: "Important note", at: now - 10 * day)
        _ = try store.addHideRule(InboxRuleMatch(app: "Discord", field: .app, text: "Discord"), at: now - 10 * day)

        // Preview 90-day cleanup before confirming.
        let preview = try store.previewStorageCleanup(
            period: .olderThan90Days,
            databaseURL: dbURL,
            now: now
        )
        XCTAssertEqual(preview.removableObservationCount, 60)
        XCTAssertEqual(preview.preservedObservationCount, 4)
        XCTAssertGreaterThan(preview.estimatedReclaimableBytes, 0)
        XCTAssertEqual(preview.preservedPeopleCount, 1)
        XCTAssertEqual(preview.preservedNotesCount, 2)
        XCTAssertEqual(preview.preservedWorkspacesCount, 1)
        XCTAssertEqual(preview.preservedHideRulesCount, 1)

        // Execute cleanup + VACUUM + integrity check.
        let result = try store.performStorageCleanup(
            period: .olderThan90Days,
            databaseURL: dbURL,
            now: now
        )
        XCTAssertEqual(result.removedObservations, 60)
        XCTAssertEqual(result.preservedObservations, 4)
        XCTAssertTrue(result.vacuumPerformed)
        XCTAssertTrue(result.integrityOK)
        XCTAssertLessThan(result.bytesAfter, result.bytesBefore, "VACUUM + WAL truncate must actually reclaim disk space.")
        XCTAssertGreaterThan(result.reclaimedBytes, 0)

        // Verify remaining alerts = 4 old protected + 1 recent = 5.
        XCTAssertEqual(try store.observationCount(), 5)
        // Verify ALL user-created records remain intact.
        XCTAssertEqual(try store.people().map(\.name), ["Dana Kim"])
        XCTAssertEqual(try store.personNotes(for: personID).count, 1)
        XCTAssertEqual(try store.personalNotes().count, 1)
        XCTAssertEqual(try store.workspaces().map(\.name), ["VIPs"])
        XCTAssertEqual(try store.inboxFilters().count, 1)

        // Verify updated storage usage reflects reclaimed size and new count.
        let afterReport = try store.storageUsageReport(databaseURL: dbURL, at: now + 5)
        XCTAssertEqual(afterReport.observationCount, 5)
        XCTAssertEqual(afterReport.totalBytes, result.bytesAfter)
    }

    func testClearAllHistoryRemovesAllAlertsButPreservesPeopleNotesWorkspacesAndRules() throws {
        let (store, dbURL) = try makeStore(named: "clear-all")
        let now: Double = 1_760_000_000
        let runID = try store.startRun(at: now - 100)
        try store.record(Observation(
            sourceID: "mac:notificationcenter", sourceEventID: "ev-1", capturedAt: now - 50,
            description: "X, Sam, Ping, from iPhone", title: "Sam", body: "Ping"
        ), runID: runID)
        let entry = try XCTUnwrap(try store.inbox(InboxQuery()).first)
        try store.setSaved(entry.id, saved: true)
        try store.setFlag(entry.id, flagged: true)
        let wsID = try store.createWorkspace(name: "Core")
        let personID = try store.createPerson(name: "Sam", linking: entry.id, workspace: wsID)
        _ = try store.addPersonNote(person: personID, title: "Note", body: "Keep forever", at: now - 20)
        _ = try store.savePersonalNote(folderID: nil, title: "Journal", body: "Do not delete", at: now - 20)
        _ = try store.addHideRule(InboxRuleMatch(app: "Gmail", field: .title, text: "Spam"), at: now - 20)

        let result = try store.performStorageCleanup(period: .allHistory, databaseURL: dbURL, now: now)
        XCTAssertEqual(result.removedObservations, 1)
        XCTAssertTrue(result.integrityOK)
        XCTAssertEqual(try store.observationCount(), 0)
        XCTAssertEqual(try store.people().count, 1)
        XCTAssertEqual(try store.personNotes(for: personID).count, 1)
        XCTAssertEqual(try store.personalNotes().count, 1)
        XCTAssertEqual(try store.workspaces().count, 1)
        XCTAssertEqual(try store.inboxFilters().count, 1)
    }

    func testLocalCleanupWatermarkPreventsCloudSyncFromResurrectingPrunedOldAlerts() async throws {
        let (iosStore, iosURL) = try makeStore(named: "ios-cleanup")
        let (macStore, _) = try makeStore(named: "mac-peer")
        let transport = InMemorySyncTransport()

        let now: Double = 1_760_000_000
        let day: Double = 86_400
        try iosStore.pairDevice(deviceID: "ios-1", displayName: "iPhone", platform: .iphone, at: now - 200 * day)
        try macStore.pairDevice(deviceID: "mac-1", displayName: "Mac", platform: .mac, at: now - 200 * day)

        // Mac holds an old 120-day alert and a fresh 1-day alert.
        let runID = try macStore.startRun(at: now - 130 * day)
        try macStore.record(Observation(
            sourceID: "mac-1:notificationcenter", sourceEventID: "old-120d", capturedAt: now - 120 * day,
            description: "Gmail, OldPromo, Expired deal, from iPhone", title: "OldPromo", body: "Expired deal"
        ), runID: runID)
        try macStore.record(Observation(
            sourceID: "mac-1:notificationcenter", sourceEventID: "fresh-1d", capturedAt: now - 1 * day,
            description: "X, Friend, See you tonight, from iPhone", title: "Friend", body: "See you tonight"
        ), runID: runID)

        let macCoord = HybridSyncCoordinator(store: macStore, transport: transport)
        let iosCoord = HybridSyncCoordinator(store: iosStore, transport: transport)
        _ = try await macCoord.syncNow(localDeviceID: "mac-1", at: now - 10)
        _ = try await iosCoord.syncNow(localDeviceID: "ios-1", at: now - 5)
        XCTAssertEqual(try iosStore.observationCount(), 2)

        // iPhone cleans up alerts older than 90 days to reclaim local storage.
        let cleanup = try iosStore.performStorageCleanup(period: .olderThan90Days, databaseURL: iosURL, now: now)
        XCTAssertEqual(cleanup.removedObservations, 1)
        XCTAssertEqual(try iosStore.observationCount(), 1)

        // Mac captures another fresh alert and pushes its full snapshot; iPhone syncs again.
        try macStore.record(Observation(
            sourceID: "mac-1:notificationcenter", sourceEventID: "brand-new", capturedAt: now + 10,
            description: "X, Friend, On my way, from iPhone", title: "Friend", body: "On my way"
        ), runID: runID)
        _ = try await macCoord.syncNow(localDeviceID: "mac-1", at: now + 15)
        _ = try await iosCoord.syncNow(localDeviceID: "ios-1", at: now + 20)

        // iPhone receives the new alert, does NOT resurrect the pruned 120-day alert,
        // and Mac's full 3-alert history remains untouched!
        XCTAssertEqual(try iosStore.observationCount(), 2)
        XCTAssertFalse(try iosStore.inbox(InboxQuery()).contains(where: { $0.title == "OldPromo" }))
        XCTAssertEqual(try macStore.observationCount(), 3)
    }

    func testStandaloneCompactDatabasePreservesDataAndIntegrity() throws {
        let (store, dbURL) = try makeStore(named: "compact")
        let runID = try store.startRun(at: 100)
        try store.record(Observation(
            sourceID: "mac:notificationcenter", sourceEventID: "ev-1", capturedAt: 105,
            description: "X, Alex, Hello, from iPhone", title: "Alex", body: "Hello"
        ), runID: runID)

        let result = try store.compactDatabase(databaseURL: dbURL, at: 200)
        XCTAssertTrue(result.vacuumPerformed)
        XCTAssertTrue(result.integrityOK)
        XCTAssertEqual(try store.observationCount(), 1)
    }

    func testPerAppHistoryCleanupPreservesProtectedByDefaultAndAllowsExplicitInclude() throws {
        let (store, dbURL) = try makeStore(named: "per-app")
        let now: Double = 1_760_000_000
        let runID = try store.startRun(at: now - 200)

        try store.record(Observation(
            sourceID: "ios-1:ios_shortcuts", sourceEventID: "mail-1", capturedAt: now - 100,
            description: "Mail, Newsletter, Weekly digest, from iPhone", title: "Newsletter", body: "Weekly digest"
        ), runID: runID)
        try store.record(Observation(
            sourceID: "ios-1:ios_shortcuts", sourceEventID: "mail-2", capturedAt: now - 90,
            description: "Mail, VIP, Contract attached, from iPhone", title: "VIP", body: "Contract attached"
        ), runID: runID)
        try store.record(Observation(
            sourceID: "ios-1:ios_shortcuts", sourceEventID: "msg-1", capturedAt: now - 80,
            description: "Messages, Maya, Coffee at 10?, from iPhone", title: "Maya", body: "Coffee at 10?"
        ), runID: runID)

        let entries = try store.inbox(InboxQuery(limit: 20))
        let vipMailID = try XCTUnwrap(entries.first(where: { $0.title == "VIP" })?.id)
        try store.setFlag(vipMailID, flagged: true)

        let preview = try store.previewAppStorageCleanup(appLabels: ["Mail"], includeProtected: false)
        XCTAssertEqual(preview.totalObservationCount, 2)
        XCTAssertEqual(preview.removableObservationCount, 1)
        XCTAssertEqual(preview.protectedObservationCount, 1)

        // Default per-app cleanup preserves protected Mail alert and all Messages alerts.
        let defaultResult = try store.clearAppHistory(appLabels: ["Mail"], includeProtected: false, databaseURL: dbURL, now: now)
        XCTAssertEqual(defaultResult.removedObservations, 1)
        XCTAssertEqual(defaultResult.preservedObservations, 1)
        XCTAssertTrue(defaultResult.integrityOK)
        XCTAssertEqual(try store.observationCount(), 2)
        XCTAssertTrue(try store.inbox(InboxQuery()).contains(where: { $0.title == "VIP" }))
        XCTAssertTrue(try store.inbox(InboxQuery()).contains(where: { $0.title == "Maya" }))

        // Explicit includeProtected removes remaining protected Mail alert while still leaving Messages intact.
        let fullResult = try store.clearAppHistory(appLabels: ["Mail"], includeProtected: true, databaseURL: dbURL, now: now + 5)
        XCTAssertEqual(fullResult.removedObservations, 1)
        XCTAssertEqual(fullResult.preservedObservations, 0)
        XCTAssertTrue(fullResult.integrityOK)
        XCTAssertEqual(try store.observationCount(), 1)
        XCTAssertEqual(try store.inbox(InboxQuery()).map(\.app), ["Messages"])
    }

    func testClearSampleNotificationsRemovesManualTestOnlyAndPreservesRealAlerts() throws {
        let (store, dbURL) = try makeStore(named: "samples")
        let now: Double = 1_760_000_000

        _ = try store.recordDirectObservation(
            sourceID: "ios-1:ios_shortcuts", originDeviceID: "ios-1",
            appLabel: "Mail", title: "Priya Nair", subtitle: "Sample", body: "Onboarding sample",
            capturedAt: now - 50, origin: .iphone, channel: .manualTest
        )
        _ = try store.recordDirectObservation(
            sourceID: "ios-1:ios_shortcuts", originDeviceID: "ios-1",
            appLabel: "Messages", title: "Notifdex", subtitle: "", body: "Simulated test alert",
            capturedAt: now - 40, origin: .iphone, channel: .manualTest
        )
        _ = try store.recordDirectObservation(
            sourceID: "ios-1:ios_shortcuts", originDeviceID: "ios-1",
            appLabel: "Messages", title: "Real Friend", subtitle: "", body: "Real notification",
            capturedAt: now - 30, origin: .iphone, channel: .iosShortcuts
        )

        XCTAssertEqual(try store.sampleObservationCount(), 2)
        let countsBefore = try store.selectiveCleanupCounts()
        XCTAssertEqual(countsBefore.sampleAlertsCount, 2)

        let result = try store.clearSampleNotifications(databaseURL: dbURL, now: now)
        XCTAssertEqual(result.removedObservations, 2)
        XCTAssertTrue(result.integrityOK)
        XCTAssertEqual(try store.sampleObservationCount(), 0)
        XCTAssertEqual(try store.observationCount(), 1)
        XCTAssertEqual(try store.inbox(InboxQuery()).map(\.title), ["Real Friend"])
    }

    func testSelectiveUserDataCleanupClearsEachCategoryWithFKIntegrityAndPreservesAlerts() throws {
        let (store, dbURL) = try makeStore(named: "selective-userdata")
        let now: Double = 1_760_000_000

        let (obsID, _, _) = try store.recordDirectObservation(
            sourceID: "ios-1:ios_shortcuts", originDeviceID: "ios-1",
            appLabel: "Messages", title: "Alex", subtitle: "", body: "Ping",
            capturedAt: now - 50, origin: .iphone, channel: .iosShortcuts
        )
        try store.setSaved(obsID, saved: true)
        try store.schedule(obsID, dueAt: now + 3600)
        let wsID = try store.createWorkspace(name: "Work")
        let personID = try store.createPerson(name: "Alex Chen", linking: obsID, workspace: wsID)
        _ = try store.addPersonNote(person: personID, title: "Intro", body: "Met at conference", at: now - 20)
        _ = try store.savePersonalNote(folderID: nil, title: "Todo", body: "Follow up next week", at: now - 15)
        _ = try store.addHideRule(InboxRuleMatch(app: "Gmail", field: .title, text: "Promo"), at: now - 10)

        let counts = try store.selectiveCleanupCounts()
        XCTAssertEqual(counts.hideRulesCount, 1)
        XCTAssertEqual(counts.peopleCount, 1)
        XCTAssertEqual(counts.personalNotesCount, 1)
        XCTAssertEqual(counts.personNotesCount, 1)
        XCTAssertEqual(counts.totalNotesCount, 2)
        XCTAssertEqual(counts.openFollowUpsCount, 1)

        // 1. Clear Hide Rules only
        let rulesResult = try store.clearUserData(category: .hideRules, originDeviceID: "ios-1", databaseURL: dbURL, now: now)
        XCTAssertEqual(rulesResult.removedCount, 1)
        XCTAssertTrue(rulesResult.integrityOK)
        XCTAssertEqual(try store.inboxFilters().count, 0)
        XCTAssertEqual(try store.people().count, 1)
        XCTAssertEqual(try store.personalNotes().count, 1)
        XCTAssertEqual(try store.observationCount(), 1)

        // 2. Clear Open Follow-ups only (must preserve saved flag and observation)
        let followUpsResult = try store.clearUserData(category: .followUps, originDeviceID: "ios-1", databaseURL: dbURL, now: now + 1)
        XCTAssertEqual(followUpsResult.removedCount, 1)
        XCTAssertTrue(followUpsResult.integrityOK)
        XCTAssertEqual(try store.selectiveCleanupCounts().openFollowUpsCount, 0)
        let entryAfterFollowUpClear = try XCTUnwrap(try store.inbox(InboxQuery()).first)
        XCTAssertTrue(entryAfterFollowUpClear.saved)
        XCTAssertNil(entryAfterFollowUpClear.dueAt)

        // 3. Clear Notes only (personal + person notes, keeping people intact)
        let notesResult = try store.clearUserData(category: .notes, originDeviceID: "ios-1", databaseURL: dbURL, now: now + 2)
        XCTAssertEqual(notesResult.removedCount, 2)
        XCTAssertTrue(notesResult.integrityOK)
        XCTAssertEqual(try store.personalNotes().count, 0)
        XCTAssertEqual(try store.personNotes(for: personID).count, 0)
        XCTAssertEqual(try store.people().count, 1)

        // 4. Clear People & Handles only (keeping observations intact & unlinked)
        let peopleResult = try store.clearUserData(category: .people, originDeviceID: "ios-1", databaseURL: dbURL, now: now + 3)
        XCTAssertEqual(peopleResult.removedCount, 1)
        XCTAssertTrue(peopleResult.integrityOK)
        XCTAssertEqual(try store.people().count, 0)
        XCTAssertEqual(try store.observationCount(), 1)
        XCTAssertTrue(try XCTUnwrap(try store.inbox(InboxQuery()).first).personName.isEmpty)
    }

    func testDeleteObservationsRemovesSpecificAlertWithoutTouchingUserData() throws {
        let (store, _) = try makeStore(named: "delete-single")
        let now: Double = 1_760_000_000
        let (id1, _, _) = try store.recordDirectObservation(
            sourceID: "ios-1:ios_shortcuts", originDeviceID: "ios-1",
            appLabel: "Mail", title: "Delete Me", subtitle: "", body: "One",
            capturedAt: now - 20, origin: .iphone, channel: .iosShortcuts
        )
        let (_, _, _) = try store.recordDirectObservation(
            sourceID: "ios-1:ios_shortcuts", originDeviceID: "ios-1",
            appLabel: "Mail", title: "Keep Me", subtitle: "", body: "Two",
            capturedAt: now - 10, origin: .iphone, channel: .iosShortcuts
        )
        _ = try store.createPerson(name: "Sam", linking: id1)

        let removed = try store.deleteObservations([id1])
        XCTAssertEqual(removed, 1)
        XCTAssertEqual(try store.observationCount(), 1)
        XCTAssertEqual(try store.inbox(InboxQuery()).map(\.title), ["Keep Me"])
        XCTAssertEqual(try store.people().map(\.name), ["Sam"])
    }

    func testClearFollowUpsWithOriginDeviceIDBumpsWorkflowVersionAtomically() throws {
        let (store, dbURL) = try makeStore(named: "clear-followups-version")
        let now: Double = 1_760_000_000
        let (obsID, _, _) = try store.recordDirectObservation(
            sourceID: "ios-1:ios_shortcuts", originDeviceID: "ios-1",
            appLabel: "Messages", title: "Alex", subtitle: "", body: "Ping",
            capturedAt: now - 50, origin: .iphone, channel: .iosShortcuts
        )
        try store.schedule(obsID, dueAt: now + 3600)
        let versionBefore = try XCTUnwrap(try store.provenanceByObservationID(for: [obsID])[obsID]?.workflowVersion)

        let result = try store.clearUserData(
            category: .followUps,
            originDeviceID: "ios-1",
            databaseURL: dbURL,
            now: now + 10
        )
        XCTAssertEqual(result.removedCount, 1)
        XCTAssertTrue(result.integrityOK)

        let versionAfter = try XCTUnwrap(try store.provenanceByObservationID(for: [obsID])[obsID]?.workflowVersion)
        XCTAssertGreaterThan(
            versionAfter,
            versionBefore,
            "clearUserData(.followUps, originDeviceID:) must bump workflow_version inside its transaction so follow-up clearing syncs to paired devices."
        )
    }

    func testRuleMatchedPeopleAlertsProtectedDuringAgeAndAppCleanup() throws {
        let (store, dbURL) = try makeStore(named: "rule-matched-protection")
        let now: Double = 1_760_000_000
        let day: Double = 86_400

        // Seed people and rules BEFORE capturing old alerts so o.id > m.after_observation_id.
        let aliceID = try store.createPerson(name: "Alice Exact")
        let bobID = try store.createPerson(name: "Bob Substring")
        let conflictPersonID = try store.createPerson(name: "Charlie Conflict")

        try store.addPersonMatchRule(person: aliceID, app: "Messages", title: "Alice", matchMode: .exact)
        try store.addPersonMatchRule(person: bobID, app: "WhatsApp", title: "Project Alpha", matchMode: .contains)

        // 1. Old alert matching Alice exact rule -> PROTECTED
        let (aliceMatchedID, _, _) = try store.recordDirectObservation(
            sourceID: "ios-1:ios_shortcuts", originDeviceID: "ios-1",
            appLabel: "Messages", title: "Alice", subtitle: "", body: "Rule matched exact",
            capturedAt: now - 120 * day, origin: .iphone, channel: .iosShortcuts
        )
        // 2. Old alert matching Alice exact rule, then explicitly unlinked -> NOT protected
        let (aliceExcludedID, _, _) = try store.recordDirectObservation(
            sourceID: "ios-1:ios_shortcuts", originDeviceID: "ios-1",
            appLabel: "Messages", title: "Alice", subtitle: "", body: "Explicitly excluded",
            capturedAt: now - 120 * day + 1, origin: .iphone, channel: .iosShortcuts
        )
        try store.link(aliceExcludedID, to: nil)

        // 3. Old alert matching Bob substring rule -> PROTECTED
        let (bobMatchedID, _, _) = try store.recordDirectObservation(
            sourceID: "ios-1:ios_shortcuts", originDeviceID: "ios-1",
            appLabel: "WhatsApp", title: "Team: Project Alpha Updates", subtitle: "", body: "Rule matched contains",
            capturedAt: now - 120 * day + 2, origin: .iphone, channel: .iosShortcuts
        )

        // 4. Conflicting rule: create rule for Alice on Gmail "Shared Sender", then link a Gmail "Shared Sender" alert to Charlie.
        try store.addPersonMatchRule(person: aliceID, app: "Gmail", title: "Shared Sender", matchMode: .exact)
        let (conflictAnchorID, _, _) = try store.recordDirectObservation(
            sourceID: "ios-1:ios_shortcuts", originDeviceID: "ios-1",
            appLabel: "Gmail", title: "Shared Sender", subtitle: "", body: "Manually linked to Charlie",
            capturedAt: now - 5 * day, origin: .iphone, channel: .iosShortcuts
        )
        try store.link(conflictAnchorID, to: conflictPersonID)
        let (conflictedOldID, _, _) = try store.recordDirectObservation(
            sourceID: "ios-1:ios_shortcuts", originDeviceID: "ios-1",
            appLabel: "Gmail", title: "Shared Sender", subtitle: "", body: "Rule is conflicted so not protected",
            capturedAt: now - 120 * day + 3, origin: .iphone, channel: .iosShortcuts
        )

        // 5. Plain old disposable alert -> NOT protected
        let (plainOldID, _, _) = try store.recordDirectObservation(
            sourceID: "ios-1:ios_shortcuts", originDeviceID: "ios-1",
            appLabel: "Messages", title: "Spam Promo", subtitle: "", body: "Disposable",
            capturedAt: now - 120 * day + 4, origin: .iphone, channel: .iosShortcuts
        )

        // Per-app preview for Messages should see 1 protected (aliceMatchedID) and 2 removable (aliceExcludedID, plainOldID).
        let appPreview = try store.previewAppStorageCleanup(appLabels: ["Messages"], includeProtected: false)
        XCTAssertEqual(appPreview.totalObservationCount, 3)
        XCTAssertEqual(appPreview.protectedObservationCount, 1)
        XCTAssertEqual(appPreview.removableObservationCount, 2)

        // Age-based preview (>90d) with default .all protection:
        // Preserved: aliceMatchedID, bobMatchedID (2)
        // Removable: aliceExcludedID, conflictedOldID, plainOldID (3)
        let agePreview = try store.previewStorageCleanup(
            period: .olderThan90Days,
            protection: .all,
            databaseURL: dbURL,
            now: now
        )
        XCTAssertEqual(agePreview.preservedObservationCount, 2)
        XCTAssertEqual(agePreview.removableObservationCount, 3)

        let result = try store.performStorageCleanup(
            period: .olderThan90Days,
            protection: .all,
            databaseURL: dbURL,
            now: now
        )
        XCTAssertEqual(result.preservedObservations, 2)
        XCTAssertEqual(result.removedObservations, 3)
        XCTAssertTrue(result.integrityOK)

        let remainingIDs = Set(try store.inbox(InboxQuery(limit: 50)).map(\.id))
        XCTAssertTrue(remainingIDs.contains(aliceMatchedID))
        XCTAssertTrue(remainingIDs.contains(bobMatchedID))
        XCTAssertTrue(remainingIDs.contains(conflictAnchorID))
        XCTAssertFalse(remainingIDs.contains(aliceExcludedID))
        XCTAssertFalse(remainingIDs.contains(conflictedOldID))
        XCTAssertFalse(remainingIDs.contains(plainOldID))
    }

    func testStorageProtectionOptionsIndependentlyControlRetention() throws {
        let (store, dbURL) = try makeStore(named: "protection-options")
        let now: Double = 1_760_000_000
        let day: Double = 86_400

        let personID = try store.createPerson(name: "Dana")
        try store.addPersonMatchRule(person: personID, app: "Messages", title: "Dana Auto", matchMode: .exact)

        func addOld(_ title: String, offset: Double) throws -> Int64 {
            let (id, _, _) = try store.recordDirectObservation(
                sourceID: "ios-1:ios_shortcuts", originDeviceID: "ios-1",
                appLabel: "Messages", title: title, subtitle: "", body: "Old body",
                capturedAt: now - 120 * day + offset, origin: .iphone, channel: .iosShortcuts
            )
            return id
        }

        let flaggedID = try addOld("Flagged One", offset: 1)
        let savedID = try addOld("Saved One", offset: 2)
        let followUpID = try addOld("FollowUp One", offset: 3)
        let manualLinkedID = try addOld("Manual Linked", offset: 4)
        let ruleMatchedID = try addOld("Dana Auto", offset: 5)
        let plainID = try addOld("Plain Old", offset: 6)
        let (recentID, _, _) = try store.recordDirectObservation(
            sourceID: "ios-1:ios_shortcuts", originDeviceID: "ios-1",
            appLabel: "Messages", title: "Recent Alert", subtitle: "", body: "Fresh",
            capturedAt: now - 5 * day, origin: .iphone, channel: .iosShortcuts
        )

        try store.setFlag(flaggedID, flagged: true)
        try store.setSaved(savedID, saved: true)
        try store.schedule(followUpID, dueAt: now + 2 * day)
        try store.link(manualLinkedID, to: personID)

        // All 4 enabled -> 5 preserved, 1 removable
        let allPreview = try store.previewStorageCleanup(period: .olderThan90Days, protection: .all, databaseURL: dbURL, now: now)
        XCTAssertEqual(allPreview.preservedObservationCount, 5)
        XCTAssertEqual(allPreview.removableObservationCount, 1)

        // Disable keepLinkedToPeople only -> 3 preserved (flagged, saved, followUp), 3 removable (manual, rule, plain)
        let noPeople = StorageProtectionOptions(keepFlagged: true, keepSaved: true, keepOpenFollowUps: true, keepLinkedToPeople: false)
        let noPeoplePreview = try store.previewStorageCleanup(period: .olderThan90Days, protection: noPeople, databaseURL: dbURL, now: now)
        XCTAssertEqual(noPeoplePreview.preservedObservationCount, 3)
        XCTAssertEqual(noPeoplePreview.removableObservationCount, 3)

        // Disable keepFlagged only -> 4 preserved, 2 removable
        let noFlagged = StorageProtectionOptions(keepFlagged: false, keepSaved: true, keepOpenFollowUps: true, keepLinkedToPeople: true)
        let noFlaggedPreview = try store.previewStorageCleanup(period: .olderThan90Days, protection: noFlagged, databaseURL: dbURL, now: now)
        XCTAssertEqual(noFlaggedPreview.preservedObservationCount, 4)
        XCTAssertEqual(noFlaggedPreview.removableObservationCount, 2)

        // Perform cleanup with .none -> removes all 6 old alerts, keeps recentID
        let nonePreview = try store.previewStorageCleanup(period: .olderThan90Days, protection: .none, databaseURL: dbURL, now: now)
        XCTAssertEqual(nonePreview.preservedObservationCount, 0)
        XCTAssertEqual(nonePreview.removableObservationCount, 6)

        let outcome = try store.performStorageCleanup(period: .olderThan90Days, protection: .none, databaseURL: dbURL, now: now)
        XCTAssertEqual(outcome.preservedObservations, 0)
        XCTAssertEqual(outcome.removedObservations, 6)
        XCTAssertTrue(outcome.integrityOK)

        let remaining = try store.inbox(InboxQuery(limit: 50)).map(\.id)
        XCTAssertEqual(remaining, [recentID])
        _ = (ruleMatchedID, plainID)
    }

    // MARK: - Automatic Scheduled Cleanup & Cross-Device Sync (Issue #333)

    func testAutoCleanupPolicyDefaultsPresetsDestructivenessAndLWW() throws {
        let (store, _) = try makeStore()
        let initial = try store.autoCleanupPolicy()
        XCTAssertFalse(initial.enabled, "Auto-cleanup must default to opt-in disabled on fresh/upgraded installs")
        XCTAssertEqual(StorageCleanupPeriod.ageRetentionOptions.prefix(2), [.olderThan7Days, .olderThan14Days])
        XCTAssertEqual(StorageCleanupPeriod.olderThan7Days.retentionDays, 7)
        XCTAssertEqual(StorageCleanupPeriod.olderThan14Days.retentionDays, 14)

        let p30All = AutoCleanupPolicy(enabled: true, period: .olderThan30Days, protection: .all, updatedAt: 100, originDeviceID: "dev-a")
        let p90All = AutoCleanupPolicy(enabled: true, period: .olderThan90Days, protection: .all, updatedAt: 100, originDeviceID: "dev-b")
        let p30NoFlag = AutoCleanupPolicy(
            enabled: true,
            period: .olderThan30Days,
            protection: StorageProtectionOptions(keepFlagged: false, keepSaved: true, keepOpenFollowUps: true, keepLinkedToPeople: true),
            updatedAt: 200,
            originDeviceID: "dev-a"
        )

        XCTAssertTrue(p30All.isMoreDestructive(than: .disabled))
        XCTAssertTrue(p30All.isMoreDestructive(than: p90All))
        XCTAssertFalse(p90All.isMoreDestructive(than: p30All))
        XCTAssertTrue(p30NoFlag.isMoreDestructive(than: p30All))
        XCTAssertFalse(AutoCleanupPolicy.disabled.isMoreDestructive(than: p30All))

        // LWW conflict resolution: newer timestamp wins; equal timestamp tie-breaks deterministically on originDeviceID.
        XCTAssertTrue(p30NoFlag.shouldWinLWW(over: p30All))
        XCTAssertFalse(p30All.shouldWinLWW(over: p30NoFlag))
        XCTAssertTrue(p90All.shouldWinLWW(over: p30All))
        XCTAssertFalse(p30All.shouldWinLWW(over: p90All))
    }

    func testAutomaticCleanupThrottlingSkipsVacuumOnZeroRemovalsAndPreservesProtectedAlerts() throws {
        let (store, dbURL) = try makeStore()
        let now: Double = 1_760_000_000
        let day: Double = 86_400

        let personID = try store.createPerson(name: "Alex")
        try store.addPersonMatchRule(person: personID, app: "Messages", title: "Alex Auto", matchMode: .exact)

        // Seed 10-day-old unprotected alert, 10-day-old rule-matched person alert, and 2-day-old recent alert.
        _ = try store.recordDirectObservation(
            sourceID: "mac-1:ax", originDeviceID: "mac-1",
            appLabel: "Gmail", title: "Newsletter", subtitle: "", body: "Promo",
            capturedAt: now - 10 * day, origin: .mac, channel: .macosAX
        )
        _ = try store.recordDirectObservation(
            sourceID: "mac-1:ax", originDeviceID: "mac-1",
            appLabel: "Messages", title: "Alex Auto", subtitle: "", body: "Rule-matched",
            capturedAt: now - 10 * day, origin: .mac, channel: .macosAX
        )
        _ = try store.recordDirectObservation(
            sourceID: "mac-1:ax", originDeviceID: "mac-1",
            appLabel: "X", title: "Fresh", subtitle: "", body: "Recent",
            capturedAt: now - 2 * day, origin: .mac, channel: .macosAX
        )

        // Disabled by default -> does not run.
        let skippedDisabled = try store.runAutomaticCleanupIfNeeded(databaseURL: dbURL, now: now)
        XCTAssertFalse(skippedDisabled.ran)
        XCTAssertEqual(try store.observationCount(), 3)

        // Enable 7-day auto-cleanup -> removes the 10-day-old unprotected alert, preserves rule-matched & recent.
        _ = try store.saveAutoCleanupPolicy(enabled: true, period: .olderThan7Days, protection: .all, at: now)
        let firstRun = try store.runAutomaticCleanupIfNeeded(databaseURL: dbURL, now: now)
        XCTAssertTrue(firstRun.ran)
        XCTAssertEqual(firstRun.result?.removedObservations, 1)
        XCTAssertEqual(firstRun.result?.preservedObservations, 1)
        XCTAssertEqual(firstRun.result?.vacuumPerformed, true)
        XCTAssertEqual(try store.observationCount(), 2)

        // Within 24h window -> throttled.
        let throttled = try store.runAutomaticCleanupIfNeeded(databaseURL: dbURL, now: now + 3_600)
        XCTAssertFalse(throttled.ran)

        // After 24h with 0 eligible rows -> runs check but skips VACUUM.
        let zeroRun = try store.runAutomaticCleanupIfNeeded(databaseURL: dbURL, now: now + day + 10)
        XCTAssertTrue(zeroRun.ran)
        XCTAssertEqual(zeroRun.result?.removedObservations, 0)
        XCTAssertEqual(zeroRun.result?.vacuumPerformed, false, "VACUUM must be skipped when 0 rows were removed")
        XCTAssertEqual(zeroRun.result?.integrityOK, true)
    }

    func testAutoCleanupPolicySyncsAcrossDevicesWipesPeerAndPreservesProtectedAlertsWithoutResurrection() async throws {
        let (macStore, macURL) = try makeStore(named: "mac")
        let (iosStore, _) = try makeStore(named: "ios")
        let transport = InMemorySyncTransport()
        let now: Double = 1_760_000_000
        let day: Double = 86_400

        try macStore.pairDevice(deviceID: "mac-1", displayName: "Mac", platform: .mac, at: now - 100)
        try iosStore.pairDevice(deviceID: "ios-1", displayName: "iPhone", platform: .iphone, at: now - 100)

        // Seed identical history on iPhone:
        // 1) Old unprotected alert (45d old)
        // 2) Old alert that iPhone flags BEFORE Mac enables auto-wipe (45d old)
        // 3) Recent alert (2d old)
        _ = try iosStore.recordDirectObservation(
            sourceID: "ios-1:shortcuts", originDeviceID: "ios-1",
            appLabel: "Gmail", title: "Old Promo", subtitle: "", body: "Expired",
            capturedAt: now - 45 * day, origin: .iphone, channel: .iosShortcuts
        )
        let (flaggedOnIOSID, _, _) = try iosStore.recordDirectObservation(
            sourceID: "ios-1:shortcuts", originDeviceID: "ios-1",
            appLabel: "Messages", title: "Important Old", subtitle: "", body: "Flagged on iPhone",
            capturedAt: now - 45 * day, origin: .iphone, channel: .iosShortcuts
        )
        try iosStore.setFlag(flaggedOnIOSID, flagged: true)
        _ = try iosStore.recordDirectObservation(
            sourceID: "ios-1:shortcuts", originDeviceID: "ios-1",
            appLabel: "X", title: "Recent", subtitle: "", body: "Keep",
            capturedAt: now - 2 * day, origin: .iphone, channel: .iosShortcuts
        )

        // Mac also has its own old unprotected alert (50d old) and enables 30-day auto-cleanup BEFORE pulling iPhone's flagged alert.
        _ = try macStore.recordDirectObservation(
            sourceID: "mac-1:ax", originDeviceID: "mac-1",
            appLabel: "Slack", title: "Mac Old", subtitle: "", body: "Old local",
            capturedAt: now - 50 * day, origin: .mac, channel: .macosAX
        )
        _ = try macStore.saveAutoCleanupPolicy(enabled: true, period: .olderThan30Days, protection: .all, at: now)
        let macCleanup = try macStore.runAutomaticCleanupIfNeeded(databaseURL: macURL, now: now, force: true)
        XCTAssertEqual(macCleanup.result?.removedObservations, 1)

        let macCoord = HybridSyncCoordinator(store: macStore, transport: transport)
        let iosCoord = HybridSyncCoordinator(store: iosStore, transport: transport)

        // 1. iPhone pushes its batch (contains old promo + old flagged + recent).
        _ = try await iosCoord.syncNow(localDeviceID: "ios-1", at: now + 1)

        // 2. Mac syncs: pulls iPhone's batch (must DROP old promo due to auto-wipe cutoff,
        //    must KEEP old flagged alert because it is protected, and pushes AutoCleanupPolicy).
        _ = try await macCoord.syncNow(localDeviceID: "mac-1", at: now + 2)
        let macTitles = Set(try macStore.inbox(InboxQuery(limit: 50)).map(\.title))
        XCTAssertTrue(macTitles.contains("Important Old"), "Protected alert flagged on iPhone must survive Mac's prune watermark on sync pull")
        XCTAssertTrue(macTitles.contains("Recent"))
        XCTAssertFalse(macTitles.contains("Old Promo"), "Expired unprotected alert must not be resurrected on Mac")
        XCTAssertFalse(macTitles.contains("Mac Old"))

        // 3. iPhone syncs again: receives Mac's AutoCleanupPolicy, wipes "Old Promo" locally,
        //    keeps "Important Old" and "Recent", and pushes its pruned snapshot.
        let iosSync2 = try await iosCoord.syncNow(localDeviceID: "ios-1", at: now + 3)
        XCTAssertTrue(iosSync2.applied.appliedAutoCleanupPolicy)
        let iosPolicy = try iosStore.autoCleanupPolicy()
        XCTAssertTrue(iosPolicy.enabled)
        XCTAssertEqual(iosPolicy.period, .olderThan30Days)

        let iosTitles = Set(try iosStore.inbox(InboxQuery(limit: 50)).map(\.title))
        XCTAssertEqual(iosTitles, Set(["Important Old", "Recent"]))

        // 4. Subsequent sync cycle on Mac does not resurrect any wiped alerts.
        _ = try await macCoord.syncNow(localDeviceID: "mac-1", at: now + 4)
        let macTitlesAfter = Set(try macStore.inbox(InboxQuery(limit: 50)).map(\.title))
        XCTAssertEqual(macTitlesAfter, Set(["Important Old", "Recent"]))
    }

    func testPrivacyControlPlaneProjectsAutomaticRetentionAndStripsDeviceMetadataOnPortableExport() {
        let policy = AutoCleanupPolicy(
            enabled: true,
            period: .olderThan14Days,
            protection: .all,
            updatedAt: 1_760_000_000,
            originDeviceID: "device-secret-uuid"
        )
        let spec = PrivacyPolicyProjection.projectMacOS(
            captureSettings: nil,
            syncPaired: true,
            autoSyncEnabled: true,
            localPrunedBefore: 1_759_000_000,
            agentPolicy: .defaultSecure(enabled: false),
            autoCleanupPolicy: policy
        )
        XCTAssertEqual(spec.retention.mode, .automatic)
        XCTAssertEqual(spec.retention.autoCleanupPolicy?.period, .olderThan14Days)

        let portable = PrivacyPolicyCodec.portableSpec(from: spec)
        XCTAssertNil(portable.retention.localPrunedBefore)
        XCTAssertEqual(portable.retention.autoCleanupPolicy?.originDeviceID, "")
        XCTAssertEqual(portable.retention.autoCleanupPolicy?.updatedAt, 0)
        XCTAssertEqual(portable.retention.autoCleanupPolicy?.period, .olderThan14Days)
    }
}
