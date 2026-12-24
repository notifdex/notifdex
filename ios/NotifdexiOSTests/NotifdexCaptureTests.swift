import NotifdexCore
import SQLite3
import XCTest
@testable import NotifdexiOS

final class NotifdexCaptureTests: XCTestCase {
    private var tempDir: URL!
    private var dbURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("NotifdexiOSTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        dbURL = tempDir.appendingPathComponent("ios-capture.db")
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    // MARK: - Normalization & Missing Fields

    func testNormalizerTrimsWhitespaceAndEdgeDirectionMarks() {
        let payload = IncomingNotificationPayload(
            app: "\u{200E} WhatsApp \u{200F}",
            title: "  Alex Chen  ",
            subtitle: "\n  ",
            body: "  Are we still on for 3pm? \n",
            receivedAt: Date(timeIntervalSince1970: 1_764_100_000)
        )

        let normalized = CaptureNormalizer.normalize(payload)
        XCTAssertNotNil(normalized)
        XCTAssertEqual(normalized?.appLabel, "WhatsApp")
        XCTAssertEqual(normalized?.title, "Alex Chen")
        XCTAssertEqual(normalized?.subtitle, "")
        XCTAssertEqual(normalized?.body, "Are we still on for 3pm?")
        XCTAssertEqual(normalized?.origin, .iphone)
        XCTAssertEqual(normalized?.channel, .iosShortcuts)
    }

    func testNormalizerHandlesMissingOptionalFieldsSafely() {
        // Matches confirmed iOS 27 X automation output: Subtitle is empty/nil.
        let payload = IncomingNotificationPayload(
            app: "X",
            title: "Notifidex",
            subtitle: nil,
            body: "test123",
            receivedAt: Date(timeIntervalSince1970: 1_764_100_010)
        )

        let normalized = CaptureNormalizer.normalize(payload)
        XCTAssertNotNil(normalized)
        XCTAssertEqual(normalized?.appLabel, "X")
        XCTAssertEqual(normalized?.title, "Notifidex")
        XCTAssertEqual(normalized?.subtitle, "")
        XCTAssertEqual(normalized?.body, "test123")
        XCTAssertFalse(normalized?.dedupKey.isEmpty ?? true)
    }

    func testNormalizerRejectsBlankAppLabel() {
        let payload = IncomingNotificationPayload(
            app: " \u{200E}\n ",
            title: "Hello",
            subtitle: nil,
            body: "World",
            receivedAt: Date(timeIntervalSince1970: 1_764_100_020)
        )
        XCTAssertNil(CaptureNormalizer.normalize(payload))
    }

    func testNormalizerHandlesAppOnlyNotificationWithoutBodyOrTitle() {
        // Redacted lock-screen alerts may expose only the App name.
        let payload = IncomingNotificationPayload(
            app: "WeChat",
            title: nil,
            subtitle: nil,
            body: nil,
            receivedAt: Date(timeIntervalSince1970: 1_764_100_030)
        )
        let normalized = CaptureNormalizer.normalize(payload)
        XCTAssertNotNil(normalized)
        XCTAssertEqual(normalized?.appLabel, "WeChat")
        XCTAssertEqual(normalized?.title, "")
        XCTAssertEqual(normalized?.subtitle, "")
        XCTAssertEqual(normalized?.body, "")
    }

    // MARK: - Deduplication & Timestamps

    func testDedupKeyIsDeterministicWithinSameBucketAndDistinctAcrossBuckets() {
        let t1: Double = 1_764_100_020
        let t2: Double = 1_764_100_055 // same 60s bucket as t1
        let t3: Double = 1_764_100_120 // later 60s bucket

        let k1 = CaptureNormalizer.makeDedupKey(
            appLabel: "X", title: "Notifidex", subtitle: "", body: "test123", capturedAt: t1
        )
        let k2 = CaptureNormalizer.makeDedupKey(
            appLabel: "X", title: "Notifidex", subtitle: "", body: "test123", capturedAt: t2
        )
        let k3 = CaptureNormalizer.makeDedupKey(
            appLabel: "X", title: "Notifidex", subtitle: "", body: "test123", capturedAt: t3
        )

        XCTAssertFalse(k1.isEmpty)
        XCTAssertEqual(k1, k2)
        XCTAssertNotEqual(k1, k3)
    }

    func testDedupKeyDistinguishesDifferentAppsWithSameContent() {
        let ts: Double = 1_764_100_020
        let kX = CaptureNormalizer.makeDedupKey(
            appLabel: "X", title: "Sam", subtitle: "", body: "Ping", capturedAt: ts
        )
        let kGmail = CaptureNormalizer.makeDedupKey(
            appLabel: "Gmail", title: "Sam", subtitle: "", body: "Ping", capturedAt: ts
        )
        XCTAssertNotEqual(kX, kGmail)
    }

    // MARK: - Durable SQLite Persistence & Reopen

    func testSQLitePersistenceSurvivesStoreReopenAndPreservesOrdering() throws {
        let store1 = try NotificationStore(databaseURL: dbURL)
        let settings = try store1.loadOrCreateSettings(defaultDeviceID: "iphone-17-test")
        XCTAssertEqual(settings.deviceID, "iphone-17-test")
        XCTAssertEqual(settings.sourceID, "iphone-17-test:ios_shortcuts")

        let first = try XCTUnwrap(CaptureNormalizer.normalize(IncomingNotificationPayload(
            app: "Gmail",
            title: "Receipt",
            subtitle: "billing@example.com",
            body: "Order #1042 confirmed",
            receivedAt: Date(timeIntervalSince1970: 1_764_100_000)
        )))
        let second = try XCTUnwrap(CaptureNormalizer.normalize(IncomingNotificationPayload(
            app: "X",
            title: "Notifidex",
            subtitle: nil,
            body: "test123",
            receivedAt: Date(timeIntervalSince1970: 1_764_100_200)
        )))

        let r1 = try store1.insertNotification(first, sourceID: settings.sourceID, deviceID: settings.deviceID)
        let r2 = try store1.insertNotification(second, sourceID: settings.sourceID, deviceID: settings.deviceID)
        XCTAssertTrue(r1.inserted)
        XCTAssertTrue(r2.inserted)

        // Reopen database from disk to verify durability.
        let store2 = try NotificationStore(databaseURL: dbURL)
        let reopenedSettings = try store2.loadOrCreateSettings(defaultDeviceID: "should-not-overwrite")
        XCTAssertEqual(reopenedSettings.deviceID, "iphone-17-test")

        let all = try store2.fetchNotifications()
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(all[0].appLabel, "X")
        XCTAssertEqual(all[0].body, "test123")
        XCTAssertEqual(all[1].appLabel, "Gmail")
        XCTAssertEqual(all[1].subtitle, "billing@example.com")

        let filtered = try store2.fetchNotifications(appFilter: "Gmail")
        XCTAssertEqual(filtered.count, 1)
        XCTAssertEqual(filtered[0].title, "Receipt")

        let searched = try store2.fetchNotifications(searchText: "test123")
        XCTAssertEqual(searched.count, 1)
        XCTAssertEqual(searched[0].appLabel, "X")
    }

    func testDuplicateInsertWithinBucketIsIdempotent() throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)

        let p1 = IncomingNotificationPayload(
            app: "Messages",
            title: "Lin",
            subtitle: "",
            body: "On my way",
            receivedAt: Date(timeIntervalSince1970: 1_764_100_010)
        )
        let p2 = IncomingNotificationPayload(
            app: "Messages",
            title: "Lin",
            subtitle: nil,
            body: "On my way",
            receivedAt: Date(timeIntervalSince1970: 1_764_100_025)
        )

        let o1 = try service.ingest(p1)
        let o2 = try service.ingest(p2)

        guard case .captured(let firstRecord) = o1 else {
            return XCTFail("Expected .captured, got \(o1)")
        }
        guard case .duplicate(let secondRecord) = o2 else {
            return XCTFail("Expected .duplicate, got \(o2)")
        }
        XCTAssertEqual(firstRecord.captureUUID, secondRecord.captureUUID)
        XCTAssertEqual(try service.notifications().count, 1)

        // Identical text arriving after the 60s sliding window stays a distinct notification.
        let p3 = IncomingNotificationPayload(
            app: "Messages",
            title: "Lin",
            subtitle: nil,
            body: "On my way",
            receivedAt: Date(timeIntervalSince1970: 1_764_100_100)
        )
        let o3 = try service.ingest(p3)
        guard case .captured(let thirdRecord) = o3 else {
            return XCTFail("Expected later message to be captured, got \(o3)")
        }
        XCTAssertNotEqual(firstRecord.captureUUID, thirdRecord.captureUUID)
        XCTAssertEqual(try service.notifications().count, 2)
    }

    // MARK: - TLA+ Invariant Alignment (Pause, Toggle Filtering, Honest Verification)

    func testSelectedAppStartsUnverifiedAndOnlyBecomesVerifiedAfterShortcutDelivery() throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)

        let initial = try service.settings()
        let messagesApp = try XCTUnwrap(initial.apps.first(where: { $0.id == "messages" }))
        XCTAssertTrue(messagesApp.enabled)
        XCTAssertFalse(initial.isVerified(app: messagesApp), "Selecting an app must never fabricate Shortcuts verification.")

        // Toggling an app must not fabricate verification either.
        let afterToggle = try service.updateSettings { state in
            if let idx = state.apps.firstIndex(where: { $0.id == "mail" }) {
                state.apps[idx].enabled.toggle()
                state.apps[idx].enabled.toggle()
            }
        }
        let mailApp = try XCTUnwrap(afterToggle.apps.first(where: { $0.id == "mail" }))
        XCTAssertFalse(afterToggle.isVerified(app: mailApp))

        // Receiving a Shortcuts payload verifies that app.
        _ = try service.ingest(IncomingNotificationPayload(
            app: "Messages",
            title: "Notifidex",
            body: "test123",
            receivedAt: Date(timeIntervalSince1970: 1_764_100_300),
            channel: .iosShortcuts
        ))

        let afterDelivery = try service.settings()
        XCTAssertTrue(afterDelivery.isVerified(app: messagesApp))
        XCTAssertFalse(afterDelivery.isVerified(app: mailApp))
    }

    func testDisabledAppAndPausedCaptureSkipWithoutWritingOrLosingExistingRecords() throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)

        // Capture one Messages alert first.
        let initialOutcome = try service.ingest(IncomingNotificationPayload(
            app: "Messages",
            title: "Notifidex",
            body: "before pause",
            receivedAt: Date(timeIntervalSince1970: 1_764_100_400)
        ))
        guard case .captured = initialOutcome else {
            return XCTFail("Expected initial capture to succeed")
        }

        // Disable Messages dynamically inside Notifdex.
        _ = try service.updateSettings { state in
            if let idx = state.apps.firstIndex(where: { $0.id == "messages" }) {
                state.apps[idx].enabled = false
            }
        }

        let disabledOutcome = try service.ingest(IncomingNotificationPayload(
            app: "Messages",
            title: "Notifidex",
            body: "while disabled",
            receivedAt: Date(timeIntervalSince1970: 1_764_100_500)
        ))
        XCTAssertEqual(disabledOutcome, .skipped(.appDisabled("Messages")))
        XCTAssertEqual(try service.notifications().count, 1)

        // Global pause skips Mail too while preserving prior records.
        _ = try service.updateSettings { $0.paused = true }
        let pausedOutcome = try service.ingest(IncomingNotificationPayload(
            app: "Mail",
            title: "Update",
            body: "while paused",
            receivedAt: Date(timeIntervalSince1970: 1_764_100_600)
        ))
        XCTAssertEqual(pausedOutcome, .skipped(.capturePaused))
        XCTAssertEqual(try service.notifications().count, 1)
    }

    // MARK: - App Intent Integration Handoff

    func testCaptureNotificationIntentHandoffPersistsAndLogsExecution() throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)

        let message = try CaptureNotificationIntent.execute(
            app: "Messages",
            title: "Notifidex",
            subtitle: "",
            body: "test123",
            receivedAt: Date(timeIntervalSince1970: 1_764_100_700),
            service: service
        )

        XCTAssertTrue(message.contains("Captured"), "Unexpected intent result: \(message)")
        let records = try service.notifications()
        XCTAssertEqual(records.count, 1)
        let firstRecord = try XCTUnwrap(records.first)
        XCTAssertEqual(firstRecord.appLabel, "Messages")
        XCTAssertEqual(firstRecord.title, "Notifidex")
        XCTAssertEqual(firstRecord.subtitle, "")
        XCTAssertEqual(firstRecord.body, "test123")
        XCTAssertEqual(firstRecord.captureChannel, .iosShortcuts)
        XCTAssertEqual(firstRecord.origin, .iphone)

        let logs = try service.executionLogs()
        XCTAssertEqual(logs.count, 1)
        let firstLog = try XCTUnwrap(logs.first)
        XCTAssertEqual(firstLog.appLabel, "Messages")
        XCTAssertEqual(firstLog.outcome, "captured")

        let stats = try service.stats()
        XCTAssertEqual(stats.totalCount, 1)
        XCTAssertEqual(stats.lastCapturedAt, 1_764_100_700)
        XCTAssertEqual(stats.countByApp["Messages"], 1)
    }

    // MARK: - Phase 2 Shared NotifdexCore & Hybrid Sync on iOS

    func testIOSShortcutsCaptureFeedsSharedNotifdexCoreWorkflowsAndSync() async throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)

        _ = try CaptureNotificationIntent.execute(
            app: "Mail",
            title: "Alex",
            subtitle: "Launch",
            body: "Ready for review",
            receivedAt: Date(timeIntervalSince1970: 1_764_200_000),
            service: service
        )

        let items = try service.hybridInbox()
        XCTAssertEqual(items.count, 1)
        let entry = try XCTUnwrap(items.first?.primary)
        XCTAssertEqual(entry.app, "Mail")
        XCTAssertEqual(items.first?.provenanceBadges, ["iPhone"])

        // Exercise shared NotifdexCore workflows (flag, save, follow-up, person, note).
        try service.setFlag(entry.id, flagged: true)
        try service.setSaved(entry.id, saved: true)
        try service.scheduleFollowUp(entry.id, dueAt: 1_764_250_000)
        let personID = try service.createPerson(name: "Alex Morgan", linking: entry.id)
        try service.addPersonNote(personID: personID, title: "Launch", body: "Send checklist")
        try service.savePersonalNote(folderID: nil, title: "Scratch", body: "Test iOS note")

        XCTAssertEqual(try service.followUps().count, 1)
        XCTAssertEqual(try service.people().count, 1)
        XCTAssertEqual(try service.personNotes(for: personID).count, 1)
        XCTAssertEqual(try service.personalNotes().count, 1)

        // Pair and sync iOS -> Mac through shared HybridSyncCoordinator.
        try service.enableAndPairLocalSync(displayName: "Jared's iPhone")
        let transport = InMemorySyncTransport()
        let syncResult = try await service.runSync(using: transport)
        XCTAssertEqual(syncResult.pushedObservations, 1)

        let macDB = tempDir.appendingPathComponent("mac-capture.db")
        let macStore = try CaptureStore(path: macDB.path)
        try macStore.pairDevice(deviceID: "mac-mini", displayName: "Jared's Mac", platform: .mac)
        let macCoord = HybridSyncCoordinator(store: macStore, transport: transport)
        let macResult = try await macCoord.syncNow(localDeviceID: "mac-mini")

        XCTAssertEqual(macResult.applied.insertedObservations, 1)
        let macEntry = try XCTUnwrap(try macStore.inbox(InboxQuery()).first)
        XCTAssertTrue(macEntry.isFlagged)
        XCTAssertTrue(macEntry.saved)
        XCTAssertEqual(macEntry.personName, "Alex Morgan")
        XCTAssertEqual(try macStore.personalNotes().count, 1)
    }

    func testConcurrentBurstCaptureCompletesRapidlyUnderUIContention() async throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)
        let start = Date()

        try await withThrowingTaskGroup(of: Void.self) { group in
            for idx in 0..<25 {
                group.addTask {
                    _ = try CaptureNotificationIntent.execute(
                        app: idx.isMultiple(of: 2) ? "Mail" : "Messages",
                        title: "Burst Sender \(idx)",
                        subtitle: "",
                        body: "Burst body \(idx)",
                        receivedAt: Date(timeIntervalSince1970: 1_764_300_000 + Double(idx)),
                        service: service
                    )
                }
            }
            for _ in 0..<10 {
                group.addTask {
                    _ = try service.hybridInbox()
                    _ = try service.stats()
                }
            }
            try await group.waitForAll()
        }

        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 2.0, "25 concurrent captures under UI contention took \(elapsed)s")
        XCTAssertEqual(try service.hybridInbox().count, 25)
    }

    func testIOSHideAlertRestoreAndHideRulesRoundTrip() throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)

        _ = try CaptureNotificationIntent.execute(
            app: "Mail",
            title: "Promo Bot",
            subtitle: "",
            body: "Flash sale 50% off",
            receivedAt: Date(timeIntervalSince1970: 1_764_400_000),
            service: service
        )
        _ = try CaptureNotificationIntent.execute(
            app: "Mail",
            title: "Promo Bot",
            subtitle: "",
            body: "Another promo",
            receivedAt: Date(timeIntervalSince1970: 1_764_400_100),
            service: service
        )
        _ = try CaptureNotificationIntent.execute(
            app: "Messages",
            title: "Alice",
            subtitle: "",
            body: "Real message",
            receivedAt: Date(timeIntervalSince1970: 1_764_400_200),
            service: service
        )

        XCTAssertEqual(try service.hybridInbox().count, 3)

        // Hide one alert individually -> moves to Hidden; restore brings it back.
        let alice = try XCTUnwrap(try service.hybridInbox().first(where: { $0.primary.title == "Alice" }))
        try service.hideAlert(alice.primary.id)
        XCTAssertEqual(try service.hybridInbox().count, 2)
        XCTAssertEqual(try service.hybridInbox(scope: .hidden(app: nil)).count, 1)

        try service.restoreAlert(alice.primary.id)
        XCTAssertEqual(try service.hybridInbox().count, 3)
        XCTAssertEqual(try service.hybridInbox(scope: .hidden(app: nil)).count, 0)

        // Add a title hide rule -> hides both Mail Promo Bot alerts; removing restores both.
        let rule = InboxRuleMatch(app: "Mail", field: .title, text: "Promo Bot")
        XCTAssertTrue(try service.addHideRule(rule))
        XCTAssertEqual(try service.inboxFilters().count, 1)
        XCTAssertEqual(try service.hybridInbox().count, 1)
        XCTAssertEqual(try service.hybridInbox(scope: .hidden(app: nil)).count, 2)

        try service.removeHideRule(rule)
        XCTAssertEqual(try service.inboxFilters().count, 0)
        XCTAssertEqual(try service.hybridInbox().count, 3)
    }

    func testIngestUsesSingleCoreStoreWithoutWritingLegacyPhase1TableAndMigratesLegacyRows() throws {
        // 1. Fresh ingest must persist only to shared NotifdexCore and never write to legacy ios-capture.db notifications table.
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)

        let outcome = try service.ingest(IncomingNotificationPayload(
            app: "Messages",
            title: "Sam",
            subtitle: "DM",
            body: "Single store test",
            receivedAt: Date(timeIntervalSince1970: 1_764_500_000)
        ))
        guard case .captured(let captured) = outcome else {
            return XCTFail("Expected .captured, got \(outcome)")
        }
        XCTAssertEqual(captured.appLabel, "Messages")
        XCTAssertEqual(try store.fetchNotifications().count, 0, "New captures must not dual-write to legacy Phase 1 notifications table")
        XCTAssertEqual(try service.coreStore.observationCount(), 1)
        XCTAssertEqual(try service.notifications().count, 1)
        XCTAssertEqual(try service.stats().totalCount, 1)
        XCTAssertEqual(try service.stats().countByApp["Messages"], 1)

        // 2. Existing Phase 1 legacy rows still migrate non-destructively into an empty coreStore on startup.
        let legacyDir = tempDir.appendingPathComponent("legacy-migration", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        let legacyDB = legacyDir.appendingPathComponent("ios-capture.db")
        let legacyStore = try NotificationStore(databaseURL: legacyDB)
        let legacySettings = try legacyStore.loadOrCreateSettings(defaultDeviceID: "legacy-iphone")
        let normalized = try XCTUnwrap(CaptureNormalizer.normalize(IncomingNotificationPayload(
            app: "Gmail",
            title: "Legacy",
            subtitle: nil,
            body: "Migrated from Phase 1",
            receivedAt: Date(timeIntervalSince1970: 1_764_500_100)
        )))
        _ = try legacyStore.insertNotification(normalized, sourceID: legacySettings.sourceID, deviceID: legacySettings.deviceID)

        let migratedService = CaptureService(store: legacyStore)
        XCTAssertEqual(try migratedService.coreStore.observationCount(), 1)
        XCTAssertEqual(try migratedService.stats().countByApp["Gmail"], 1)
    }

    func testSeedSampleAlertsCreatesSyntheticAlertsWithoutFabricatingShortcutVerification() throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)
        let baseDate = Date(timeIntervalSince1970: 1_764_600_000)

        let added = try service.seedSampleAlerts(at: baseDate)
        XCTAssertEqual(added, 3)
        XCTAssertEqual(try service.hybridInbox().count, 3)

        // Calling seedSampleAlerts again within the dedup window is idempotent.
        let duplicateRun = try service.seedSampleAlerts(at: baseDate)
        XCTAssertEqual(duplicateRun, 0)
        XCTAssertEqual(try service.hybridInbox().count, 3)

        // Sample alerts are manual_test and must NEVER mark any app as Shortcuts-verified.
        let settings = try service.settings()
        XCTAssertTrue(settings.verifiedAppLabels.isEmpty)
        XCTAssertTrue(try service.notifications().allSatisfy { $0.captureChannel == .manualTest })
    }

    func testHideRulesPauseResumeAndAppRuleSyncBetweenIOSAndMac() async throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let iosService = CaptureService(store: store)
        try iosService.enableAndPairLocalSync(displayName: "Test iPhone")

        let macDBURL = tempDir.appendingPathComponent("mac-peer.db")
        let macStore = try CaptureStore(path: macDBURL.path)
        try macStore.pairDevice(deviceID: "mac-peer", displayName: "Test Mac", platform: .mac, at: 100)

        let transport = InMemorySyncTransport()
        let macCoord = HybridSyncCoordinator(store: macStore, transport: transport)

        _ = try iosService.ingest(IncomingNotificationPayload(
            app: "Mail", title: "Alerts", subtitle: nil, body: "Daily summary",
            receivedAt: Date(timeIntervalSince1970: 1_764_700_000), channel: .iosShortcuts
        ))

        // Add an app-level rule on iOS, sync to Mac.
        let appRule = InboxRuleMatch(app: "Mail", field: .app, text: "Mail")
        XCTAssertTrue(try iosService.addHideRule(appRule))
        XCTAssertTrue(try iosService.hybridInbox().isEmpty)

        _ = try await iosService.runSync(using: transport)
        _ = try await macCoord.syncNow(localDeviceID: "mac-peer", at: 1_764_700_010)
        XCTAssertEqual(try macStore.inboxFilters().map(\.match), [appRule])

        // Pause rule on iOS, sync to Mac -> alert reappears on both.
        try iosService.setHideRuleEnabled(appRule, enabled: false)
        XCTAssertEqual(try iosService.hybridInbox().count, 1)
        _ = try await iosService.runSync(using: transport)
        _ = try await macCoord.syncNow(localDeviceID: "mac-peer", at: 1_764_700_020)
        XCTAssertEqual(try macStore.inboxFilters().first?.enabled, false)

        // Remove rule on Mac (at a strictly newer timestamp), sync to iOS -> rule removed on iOS too.
        let removeAt = Date().timeIntervalSince1970 + 30
        try macStore.removeHideRule(appRule, at: removeAt)
        _ = try await macCoord.syncNow(localDeviceID: "mac-peer", at: removeAt + 1)
        _ = try await iosService.runSync(using: transport)
        XCTAssertTrue(try iosService.inboxFilters().isEmpty)
    }

    func testStorageUsageReportAndSafeCleanupPreserveUserDataAndReclaimSpace() throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)
        let now: Double = 1_765_000_000
        let day: Double = 86_400

        // Seed 20 old disposable alerts (120 days old) + 1 old flagged alert + 1 recent alert.
        let bigBody = String(repeating: "Large alert payload for iOS storage reclamation. ", count: 40)
        for i in 0..<20 {
            _ = try service.ingest(IncomingNotificationPayload(
                app: "Mail", title: "Digest \(i)", subtitle: nil, body: bigBody,
                receivedAt: Date(timeIntervalSince1970: now - 120 * day + Double(i)),
                channel: .iosShortcuts
            ))
        }
        _ = try service.ingest(IncomingNotificationPayload(
            app: "Messages", title: "Keep Flagged", subtitle: nil, body: "Important old alert",
            receivedAt: Date(timeIntervalSince1970: now - 120 * day - 10),
            channel: .iosShortcuts
        ))
        _ = try service.ingest(IncomingNotificationPayload(
            app: "Messages", title: "Recent", subtitle: nil, body: "Fresh alert",
            receivedAt: Date(timeIntervalSince1970: now - 2 * day),
            channel: .iosShortcuts
        ))

        let allEntries = try service.coreStore.inbox(InboxQuery(limit: 100))
        let flaggedEntry = try XCTUnwrap(allEntries.first(where: { $0.title == "Keep Flagged" }))
        try service.setFlag(flaggedEntry.id, flagged: true)
        _ = try service.createPerson(name: "Jordan")
        try service.savePersonalNote(folderID: nil, title: "iOS Note", body: "Preserve me")

        let reportBefore = try service.storageUsageReport(at: now)
        XCTAssertEqual(reportBefore.observationCount, 22)
        XCTAssertEqual(reportBefore.protectedObservationCount, 1)
        XCTAssertGreaterThan(reportBefore.totalBytes, 0)

        let preview = try service.previewStorageCleanup(period: .olderThan90Days, now: now)
        XCTAssertEqual(preview.removableObservationCount, 20)
        XCTAssertEqual(preview.preservedObservationCount, 1)
        XCTAssertEqual(preview.preservedPeopleCount, 1)
        XCTAssertEqual(preview.preservedNotesCount, 1)
        XCTAssertGreaterThan(preview.estimatedReclaimableBytes, 0)

        let outcome = try service.performStorageCleanup(period: .olderThan90Days, now: now)
        XCTAssertEqual(outcome.removedObservations, 20)
        XCTAssertEqual(outcome.preservedObservations, 1)
        XCTAssertTrue(outcome.integrityOK)
        XCTAssertEqual(try service.coreStore.observationCount(), 2)
        XCTAssertEqual(try service.people().count, 1)
        XCTAssertEqual(try service.personalNotes().count, 1)
    }

    func testCaptureIntentPropagatesActionableStorageErrorWithoutLeakingPayloadAndRetryAvoidsDuplicates() throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)

        // Inject a deterministic SQLite write failure on observations via a temporary trigger.
        var externalDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(service.coreDatabaseURL.path, &externalDB), SQLITE_OK)
        defer { sqlite3_close(externalDB) }
        XCTAssertEqual(
            sqlite3_exec(
                externalDB,
                """
                CREATE TRIGGER test_fail_capture BEFORE INSERT ON observations
                BEGIN
                    SELECT RAISE(ABORT, 'simulated_sqlite_storage_failure');
                END;
                """,
                nil, nil, nil
            ),
            SQLITE_OK
        )

        let secretTitle = "Private Contact 7731"
        let secretSubtitle = "Sensitive Subject 4410"
        let secretBody = "Confidential verification code 909112"
        let capturedDate = Date(timeIntervalSince1970: 1_765_100_000)

        do {
            _ = try CaptureNotificationIntent.execute(
                app: "Mail",
                title: secretTitle,
                subtitle: secretSubtitle,
                body: secretBody,
                receivedAt: capturedDate,
                service: service
            )
            XCTFail("Expected CaptureNotificationIntent.execute to throw on SQLite failure")
        } catch {
            let message = (error as NSError).localizedDescription
            XCTAssertFalse(
                message.contains("StoreError error 1"),
                "Shortcut error must not fall back to generic StoreError error 1; got: \(message)"
            )
            XCTAssertTrue(
                message.contains("record_direct_observation:step") && message.contains("sqlite 19/"),
                "Shortcut error should preserve structured zero-PII SQLite diagnostic; got: \(message)"
            )
            XCTAssertFalse(
                message.contains("simulated_sqlite_storage_failure"),
                "Shortcut error must not leak raw SQLite error text (#384); got: \(message)"
            )
            XCTAssertTrue(
                message.lowercased().contains("try again") || message.lowercased().contains("retry") || message.lowercased().contains("open notifdex"),
                "Shortcut error should give actionable guidance; got: \(message)"
            )
            XCTAssertFalse(message.contains(secretTitle), "Shortcut error must not leak title")
            XCTAssertFalse(message.contains(secretSubtitle), "Shortcut error must not leak subtitle")
            XCTAssertFalse(message.contains(secretBody), "Shortcut error must not leak body")
        }

        // Execution telemetry should record non-sensitive diagnostic details rather than StoreError error 1.
        let logs = try service.executionLogs(limit: 5)
        let failedLog = try XCTUnwrap(logs.first(where: { $0.outcome == "failed" }))
        XCTAssertFalse(failedLog.detail.contains("StoreError error 1"))
        XCTAssertTrue(failedLog.detail.contains("record_direct_observation:step") && failedLog.detail.contains("sqlite 19/"))
        XCTAssertFalse(failedLog.detail.contains("simulated_sqlite_storage_failure"))
        XCTAssertFalse(failedLog.detail.contains(secretTitle))
        XCTAssertFalse(failedLog.detail.contains(secretBody))

        // Remove failure condition and verify retrying succeeds once without duplicates.
        XCTAssertEqual(sqlite3_exec(externalDB, "DROP TRIGGER test_fail_capture;", nil, nil, nil), SQLITE_OK)

        let firstSuccess = try CaptureNotificationIntent.execute(
            app: "Mail",
            title: secretTitle,
            subtitle: secretSubtitle,
            body: secretBody,
            receivedAt: capturedDate.addingTimeInterval(2),
            service: service
        )
        let secondRetry = try CaptureNotificationIntent.execute(
            app: "Mail",
            title: secretTitle,
            subtitle: secretSubtitle,
            body: secretBody,
            receivedAt: capturedDate.addingTimeInterval(5),
            service: service
        )
        XCTAssertTrue(firstSuccess.contains("Captured Mail"))
        XCTAssertTrue(secondRetry.lowercased().contains("already captured"))
        XCTAssertEqual(try service.coreStore.observationCount(), 1)
    }

    // MARK: - Issue #158: People Search & Inbox Double-Tap Scroll to Top

    @MainActor
    func testFilterPeopleMatchesCaseInsensitivelyAndHandlesBlankQueries() {
        let people = [
            PersonRecord(id: "p1", name: "Alex Chen"),
            PersonRecord(id: "p2", name: "Jordan Patel"),
            PersonRecord(id: "p3", name: "Samira Al-Mansoor"),
        ]

        XCTAssertEqual(AppViewModel.filterPeople(people, query: ""), people)
        XCTAssertEqual(AppViewModel.filterPeople(people, query: "   \n\t "), people)
        XCTAssertEqual(AppViewModel.filterPeople(people, query: "alex").map(\.id), ["p1"])
        XCTAssertEqual(AppViewModel.filterPeople(people, query: "  PATEL ").map(\.id), ["p2"])
        XCTAssertEqual(AppViewModel.filterPeople(people, query: "al").map(\.id), ["p1", "p3"])
        XCTAssertTrue(AppViewModel.filterPeople(people, query: "nonexistent").isEmpty)
    }

    func testTabSelectionCoordinatorTriggersInboxScrollToTopOnlyOnRetap() {
        var coordinator = TabSelectionCoordinator()
        XCTAssertEqual(coordinator.selectedTab, .inbox)
        XCTAssertEqual(coordinator.inboxScrollToTopToken, 0)

        // Re-tapping Inbox while already on Inbox requests scroll-to-top.
        coordinator.select(.inbox)
        XCTAssertEqual(coordinator.selectedTab, .inbox)
        XCTAssertEqual(coordinator.inboxScrollToTopToken, 1)

        // Switching away and returning to Inbox with a single tap preserves scroll position.
        coordinator.select(.people)
        XCTAssertEqual(coordinator.selectedTab, .people)
        XCTAssertEqual(coordinator.inboxScrollToTopToken, 1)

        // Re-tapping another tab does not trigger Inbox scroll-to-top.
        coordinator.select(.people)
        XCTAssertEqual(coordinator.inboxScrollToTopToken, 1)

        coordinator.select(.inbox)
        XCTAssertEqual(coordinator.selectedTab, .inbox)
        XCTAssertEqual(coordinator.inboxScrollToTopToken, 1)

        // Second tap on Inbox (double-tap) scrolls to top.
        coordinator.select(.inbox)
        XCTAssertEqual(coordinator.inboxScrollToTopToken, 2)
    }

    func testInboxScopeBarScrollStateCollapsesOnScrollDownAndRevealsCleanly() {
        var state = InboxScopeBarScrollState()
        let viewportHeight: CGFloat = 700
        let longContentHeight: CGFloat = 1800

        XCTAssertFalse(state.isCollapsed)

        // Initial rest position at top keeps scope bar visible.
        state.update(with: InboxScrollMetrics(offsetY: 0, contentHeight: longContentHeight, containerHeight: viewportHeight))
        XCTAssertFalse(state.isCollapsed)

        // Pull-to-refresh / top overscroll bounce never collapses scope bar.
        state.update(with: InboxScrollMetrics(offsetY: -36, contentHeight: longContentHeight, containerHeight: viewportHeight))
        XCTAssertFalse(state.isCollapsed)
        state.update(with: InboxScrollMetrics(offsetY: 8, contentHeight: longContentHeight, containerHeight: viewportHeight))
        XCTAssertFalse(state.isCollapsed)

        // Small downward nudge below threshold does not collapse.
        state.update(with: InboxScrollMetrics(offsetY: 22, contentHeight: longContentHeight, containerHeight: viewportHeight))
        XCTAssertFalse(state.isCollapsed)

        // Scrolling down past threshold collapses scope bar.
        state.update(with: InboxScrollMetrics(offsetY: 48, contentHeight: longContentHeight, containerHeight: viewportHeight))
        XCTAssertTrue(state.isCollapsed)

        // Container height growth from collapsing scopePicker must not flicker it back open.
        let expandedViewport: CGFloat = 744
        state.update(with: InboxScrollMetrics(offsetY: 30, contentHeight: longContentHeight, containerHeight: expandedViewport))
        XCTAssertTrue(state.isCollapsed)

        // Tiny upward jitter (< revealTravelThreshold) stays collapsed.
        state.update(with: InboxScrollMetrics(offsetY: 18, contentHeight: longContentHeight, containerHeight: expandedViewport))
        XCTAssertTrue(state.isCollapsed)

        // Deliberate upward scroll reveals scope bar.
        state.update(with: InboxScrollMetrics(offsetY: 160, contentHeight: longContentHeight, containerHeight: expandedViewport))
        XCTAssertTrue(state.isCollapsed)
        state.update(with: InboxScrollMetrics(offsetY: 132, contentHeight: longContentHeight, containerHeight: expandedViewport))
        XCTAssertFalse(state.isCollapsed)
    }

    func testInboxScopeBarScrollStateGuardsShortListsBottomBounceAndRevealReset() {
        var state = InboxScopeBarScrollState()
        let viewportHeight: CGFloat = 700

        // Short list (scrollableDistance = 80 < minScrollableDistanceToCollapse) never collapses.
        state.update(with: InboxScrollMetrics(offsetY: 0, contentHeight: 780, containerHeight: viewportHeight))
        state.update(with: InboxScrollMetrics(offsetY: 60, contentHeight: 780, containerHeight: viewportHeight))
        XCTAssertFalse(state.isCollapsed)

        // Empty list always stays revealed.
        state.update(with: InboxScrollMetrics(offsetY: 0, contentHeight: 0, containerHeight: viewportHeight))
        XCTAssertFalse(state.isCollapsed)

        // Scroll down a long list to collapse, then verify bottom overscroll bounce does not falsely reveal.
        let longContent: CGFloat = 1500
        let maxOffset: CGFloat = longContent - viewportHeight // 800
        state.update(with: InboxScrollMetrics(offsetY: 0, contentHeight: longContent, containerHeight: viewportHeight))
        state.update(with: InboxScrollMetrics(offsetY: 80, contentHeight: longContent, containerHeight: viewportHeight))
        XCTAssertTrue(state.isCollapsed)

        state.update(with: InboxScrollMetrics(offsetY: maxOffset, contentHeight: longContent, containerHeight: viewportHeight))
        state.update(with: InboxScrollMetrics(offsetY: maxOffset + 45, contentHeight: longContent, containerHeight: viewportHeight))
        state.update(with: InboxScrollMetrics(offsetY: maxOffset, contentHeight: longContent, containerHeight: viewportHeight))
        XCTAssertTrue(state.isCollapsed, "Bottom rubber-band bounce-back must not reveal scope bar")

        // Explicit reveal (e.g. Inbox tab re-tap / scrollToTopToken) restores scope bar immediately.
        state.reveal()
        XCTAssertFalse(state.isCollapsed)
    }

    func testScreenshotDemoSeedIsDeterministicAndBrandClean() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-demo-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let service = try CaptureService.makeScreenshotDemoService(
            at: Date(timeIntervalSince1970: 1_765_000_000),
            directory: tempDir
        )

        let inbox = try service.hybridInbox()
        let followUps = try service.followUps()
        let people = try service.people()
        let notes = try service.personalNotes()
        let rules = try service.inboxFilters()
        let devices = try service.syncDevices()

        XCTAssertGreaterThanOrEqual(inbox.count, 5)
        XCTAssertGreaterThanOrEqual(followUps.count, 3)
        XCTAssertGreaterThanOrEqual(people.count, 5)
        XCTAssertGreaterThanOrEqual(notes.count, 3)
        XCTAssertGreaterThanOrEqual(rules.count, 2)
        XCTAssertEqual(devices.count, 2)
        XCTAssertTrue(try service.isSyncPaired())

        let prohibited = ["whatsapp", "slack", "gmail", "wechat", "discord", "linkedin", "twitter", "lorem"]
        let allStrings: [String] =
            inbox.flatMap { [$0.primary.app, $0.primary.title, $0.primary.subtitle, $0.primary.body] } +
            people.map(\.name) +
            notes.flatMap { [$0.title, $0.body] } +
            rules.flatMap { [$0.match.app, $0.match.text] }

        for text in allStrings {
            let lowered = text.lowercased()
            for brand in prohibited {
                XCTAssertFalse(lowered.contains(brand), "Demo data must not contain '\(brand)': \(text)")
            }
            XCTAssertNotEqual(lowered, "x", "Demo app label must not be third-party brand 'X'")
        }
    }

    // MARK: - Issue #170: Cross-Device Follow-Up, Person Timeline & App Count Collapse

    func testCrossDeviceFollowUpCollapsesWithoutDuplicationAndCompletesBothTwins() throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)
        let baseTime: Double = 1_765_200_000

        // Same WeChat alert captured on both iPhone (Shortcuts) and Mac (Accessibility).
        let (iosID, _, iosInserted) = try service.coreStore.recordDirectObservation(
            sourceID: "ios-source-1",
            originDeviceID: "iphone-1",
            appLabel: "WeChat",
            title: "Lin Wei",
            subtitle: "",
            body: "Dinner at 7 still good?",
            capturedAt: baseTime,
            origin: .iphone,
            channel: .iosShortcuts
        )
        let (macID, _, macInserted) = try service.coreStore.recordDirectObservation(
            sourceID: "mac-source-1",
            originDeviceID: "mac-1",
            appLabel: "WeChat",
            title: "Lin Wei",
            subtitle: "",
            body: "Dinner at 7 still good?",
            capturedAt: baseTime + 2,
            origin: .iphone,
            channel: .macosAX
        )
        XCTAssertTrue(iosInserted)
        XCTAssertTrue(macInserted)
        XCTAssertNotEqual(iosID, macID)

        // Inbox collapses the cross-device twins into one logical alert.
        let inbox = try service.hybridInbox()
        XCTAssertEqual(inbox.count, 1)
        XCTAssertEqual(inbox[0].observationIDs.count, 2)

        // App filter counts must reflect collapsed logical alerts, not raw twin rows.
        let appCounts = try service.coreAppCounts()
        XCTAssertEqual(appCounts["WeChat"], 1)

        // Scheduling a follow-up propagates to both twins for sync, and Today must collapse them to 1 row.
        try service.scheduleFollowUp(inbox[0].primary.id, dueAt: baseTime + 3600)
        let followUps = try service.followUps()
        XCTAssertEqual(followUps.count, 1, "Cross-device twins must collapse to 1 Today follow-up")

        // Completing the follow-up clears both twins so Today becomes empty.
        try service.completeFollowUp(inbox[0].primary.id)
        XCTAssertTrue(try service.followUps().isEmpty)

        // Same-device distinct messages with identical text (outside 60s dedup) must NEVER collapse.
        let (same1, _, _) = try service.coreStore.recordDirectObservation(
            sourceID: "ios-source-1",
            originDeviceID: "iphone-1",
            appLabel: "WeChat",
            title: "Lin Wei",
            subtitle: "",
            body: "On my way!",
            capturedAt: baseTime + 500,
            origin: .iphone,
            channel: .iosShortcuts
        )
        let (same2, _, _) = try service.coreStore.recordDirectObservation(
            sourceID: "ios-source-1",
            originDeviceID: "iphone-1",
            appLabel: "WeChat",
            title: "Lin Wei",
            subtitle: "",
            body: "On my way!",
            capturedAt: baseTime + 620,
            origin: .iphone,
            channel: .iosShortcuts
        )
        try service.scheduleFollowUp(same1, dueAt: baseTime + 7200)
        try service.scheduleFollowUp(same2, dueAt: baseTime + 7300)
        XCTAssertEqual(try service.followUps().count, 2, "Same-device messages must remain distinct follow-ups")
    }

    func testCrossDevicePersonTimelineCollapsesWithoutDuplication() throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)
        let baseTime: Double = 1_765_210_000

        let (iosID, _, _) = try service.coreStore.recordDirectObservation(
            sourceID: "ios-source-1",
            originDeviceID: "iphone-1",
            appLabel: "WeChat",
            title: "Lin Wei",
            subtitle: "",
            body: "Sent the photos.",
            capturedAt: baseTime,
            origin: .iphone,
            channel: .iosShortcuts
        )
        _ = try service.coreStore.recordDirectObservation(
            sourceID: "mac-source-1",
            originDeviceID: "mac-1",
            appLabel: "WeChat",
            title: "Lin Wei",
            subtitle: "",
            body: "Sent the photos.",
            capturedAt: baseTime + 3,
            origin: .iphone,
            channel: .macosAX
        )

        let personID = try service.createPerson(name: "Lin Wei", linking: iosID)
        let linked = try service.alerts(for: personID)
        XCTAssertEqual(linked.count, 1, "Cross-device twins linked to a person must collapse to 1 timeline alert")
    }

    func testEntryLookupReflectsLiveWorkflowStateEvenWhenHiddenOrRead() throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)

        let (obsID, _, _) = try service.coreStore.recordDirectObservation(
            sourceID: "ios-source-1",
            originDeviceID: "iphone-1",
            appLabel: "WeChat",
            title: "Lin Wei",
            subtitle: "",
            body: "Ping me when you land",
            capturedAt: 1_765_220_000,
            origin: .iphone,
            channel: .iosShortcuts
        )

        try service.setRead(obsID, read: true)
        try service.scheduleFollowUp(obsID, dueAt: 1_765_223_600)
        let liveRead = try XCTUnwrap(try service.entry(id: obsID))
        XCTAssertTrue(liveRead.isRead)
        XCTAssertEqual(liveRead.dueAt, 1_765_223_600)
        XCTAssertFalse(liveRead.done)

        try service.hideAlert(obsID)
        let liveHidden = try XCTUnwrap(try service.entry(id: obsID))
        XCTAssertTrue(liveHidden.individuallyHidden)
    }

    @MainActor
    func testFilterNotesMatchesTitleAndBodyCaseInsensitively() throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)
        try service.savePersonalNote(folderID: nil, title: "Launch Checklist", body: "Verify iCloud sync")
        try service.savePersonalNote(folderID: nil, title: "Coffee Notes", body: "Discuss typography with Maya")
        let notes = try service.personalNotes()

        XCTAssertEqual(AppViewModel.filterNotes(notes, query: "").count, 2)
        XCTAssertEqual(AppViewModel.filterNotes(notes, query: "  launch ").map(\.title), ["Launch Checklist"])
        XCTAssertEqual(AppViewModel.filterNotes(notes, query: "maya").map(\.title), ["Coffee Notes"])
        XCTAssertTrue(AppViewModel.filterNotes(notes, query: "absent").isEmpty)
    }

    // MARK: - Issue #173: Scoped Provenance Lookup & Person Profile Data

    func testScopedProvenanceLookupReturnsOnlyRequestedObservations() throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)
        let baseTime: Double = 1_765_300_000

        let (firstID, _, _) = try service.coreStore.recordDirectObservation(
            sourceID: "ios-source-1",
            originDeviceID: "iphone-1",
            appLabel: "WeChat",
            title: "Nicole Yu",
            subtitle: "",
            body: "First message",
            capturedAt: baseTime,
            origin: .iphone,
            channel: .iosShortcuts
        )
        let (secondID, _, _) = try service.coreStore.recordDirectObservation(
            sourceID: "mac-source-1",
            originDeviceID: "mac-1",
            appLabel: "Gmail",
            title: "Other Sender",
            subtitle: "",
            body: "Second message",
            capturedAt: baseTime + 10,
            origin: .mac,
            channel: .macosAX
        )

        XCTAssertTrue(try service.coreStore.provenanceByObservationID(for: []).isEmpty)

        let scoped = try service.coreStore.provenanceByObservationID(for: [firstID])
        XCTAssertEqual(Set(scoped.keys), [firstID])
        XCTAssertNil(scoped[secondID])
        XCTAssertEqual(scoped[firstID]?.channel, .iosShortcuts)
        XCTAssertEqual(scoped[firstID]?.sourceID, "ios-source-1")

        let both = try service.coreStore.provenanceByObservationID(for: [firstID, secondID, firstID])
        XCTAssertEqual(Set(both.keys), [firstID, secondID])
        XCTAssertEqual(both[secondID]?.channel, .macosAX)
    }

    // MARK: - Issue #180: Non-Throwing Intent Skip for Disabled, Unconfigured, Paused & Empty Fields

    func testCaptureIntentSkipsDisabledCatalogAppWithoutThrowingAndLogsSkipped() throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)

        // Explicitly configure WhatsApp as a disabled app in settings.
        _ = try service.updateSettings { state in
            state.apps.append(
                CaptureAppConfig(id: "whatsapp", name: "WhatsApp", labels: ["WhatsApp"], enabled: false, isBuiltIn: false)
            )
        }

        let message = try CaptureNotificationIntent.execute(
            app: "WhatsApp",
            title: "Alex",
            subtitle: nil,
            body: "Hey there",
            receivedAt: Date(timeIntervalSince1970: 1_765_400_000),
            service: service
        )

        XCTAssertTrue(message.contains("WhatsApp"), "Expected skip summary mentioning app, got: \(message)")
        XCTAssertTrue(message.contains("turned off"), "Expected disabled-app skip message, got: \(message)")
        XCTAssertEqual(try service.coreStore.observationCount(), 0)

        let logs = try service.executionLogs(limit: 5)
        let firstLog = try XCTUnwrap(logs.first)
        XCTAssertEqual(firstLog.appLabel, "WhatsApp")
        XCTAssertEqual(firstLog.outcome, "skipped")
    }

    func testCaptureIntentSkipsUnknownUnconfiguredAppWithoutThrowingAndCapturesAfterAddingCustomApp() throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)

        // "Telegram" is not in CaptureSettingsState.defaultApps.
        let skipOutcome = try service.ingest(IncomingNotificationPayload(
            app: "Telegram",
            title: "Sam",
            subtitle: nil,
            body: "Ping",
            receivedAt: Date(timeIntervalSince1970: 1_765_400_100)
        ))
        XCTAssertEqual(skipOutcome, .skipped(.appNotConfigured("Telegram")))
        XCTAssertEqual(try service.coreStore.observationCount(), 0)

        let intentMessage = try CaptureNotificationIntent.execute(
            app: "Telegram",
            title: "Sam",
            subtitle: nil,
            body: "Ping 2",
            receivedAt: Date(timeIntervalSince1970: 1_765_400_110),
            service: service
        )
        XCTAssertTrue(intentMessage.contains("Telegram"), "Expected skip summary mentioning Telegram, got: \(intentMessage)")
        XCTAssertEqual(try service.coreStore.observationCount(), 0)

        let logs = try service.executionLogs(limit: 5)
        let firstLog = try XCTUnwrap(logs.first)
        XCTAssertEqual(firstLog.appLabel, "Telegram")
        XCTAssertEqual(firstLog.outcome, "skipped")

        // Once the user adds Telegram as a custom app in Notifdex, subsequent alerts capture normally.
        _ = try service.addCustomApp(name: "Telegram")
        let capturedMessage = try CaptureNotificationIntent.execute(
            app: "Telegram",
            title: "Sam",
            subtitle: nil,
            body: "Ping 3",
            receivedAt: Date(timeIntervalSince1970: 1_765_400_120),
            service: service
        )
        XCTAssertTrue(capturedMessage.contains("Captured Telegram"))
        XCTAssertEqual(try service.coreStore.observationCount(), 1)
    }

    func testCaptureIntentHandlesPausedCaptureAndDuplicateWithoutThrowing() throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)

        _ = try service.updateSettings { $0.paused = true }
        let pausedMessage = try CaptureNotificationIntent.execute(
            app: "Messages",
            title: "Notifidex",
            subtitle: nil,
            body: "While paused",
            receivedAt: Date(timeIntervalSince1970: 1_765_400_200),
            service: service
        )
        XCTAssertTrue(pausedMessage.lowercased().contains("paused"))
        XCTAssertEqual(try service.coreStore.observationCount(), 0)
        XCTAssertEqual(try service.executionLogs(limit: 1).first?.outcome, "skipped")

        _ = try service.updateSettings { $0.paused = false }
        let firstMessage = try CaptureNotificationIntent.execute(
            app: "Messages",
            title: "Notifidex",
            subtitle: nil,
            body: "Active alert",
            receivedAt: Date(timeIntervalSince1970: 1_765_400_210),
            service: service
        )
        let dupMessage = try CaptureNotificationIntent.execute(
            app: "Messages",
            title: "Notifidex",
            subtitle: nil,
            body: "Active alert",
            receivedAt: Date(timeIntervalSince1970: 1_765_400_215),
            service: service
        )
        XCTAssertTrue(firstMessage.contains("Captured Messages"))
        XCTAssertTrue(dupMessage.lowercased().contains("already captured"))
        XCTAssertEqual(try service.coreStore.observationCount(), 1)
        XCTAssertEqual(try service.executionLogs(limit: 1).first?.outcome, "duplicate")
    }

    func testCaptureIntentHandlesEmptyAndMissingNotificationFieldsGracefully() throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)

        // Default-constructed intent tolerates nil for all parameters.
        let emptyIntent = CaptureNotificationIntent()
        XCTAssertNil(emptyIntent.app)
        XCTAssertNil(emptyIntent.title)
        XCTAssertNil(emptyIntent.subtitle)
        XCTAssertNil(emptyIntent.body)

        // Missing (nil) and whitespace-only App fields skip silently and log "(empty)".
        let nilAppMessage = try CaptureNotificationIntent.execute(
            app: nil,
            title: nil,
            subtitle: nil,
            body: nil,
            receivedAt: Date(timeIntervalSince1970: 1_765_400_300),
            service: service
        )
        XCTAssertFalse(nilAppMessage.isEmpty)
        XCTAssertEqual(try service.coreStore.observationCount(), 0)
        let nilLog = try XCTUnwrap(try service.executionLogs(limit: 1).first)
        XCTAssertEqual(nilLog.appLabel, "(empty)")
        XCTAssertEqual(nilLog.outcome, "skipped")

        let blankAppMessage = try CaptureNotificationIntent.execute(
            app: " \u{200E}\n ",
            title: "Ignored title",
            subtitle: "",
            body: "",
            receivedAt: Date(timeIntervalSince1970: 1_765_400_310),
            service: service
        )
        XCTAssertFalse(blankAppMessage.isEmpty)
        XCTAssertEqual(try service.coreStore.observationCount(), 0)
        let blankLog = try XCTUnwrap(try service.executionLogs(limit: 1).first)
        XCTAssertEqual(blankLog.appLabel, "(empty)")
        XCTAssertEqual(blankLog.outcome, "skipped")

        // Enabled app with empty/missing title, subtitle, and body captures cleanly without throwing.
        let appOnlyMessage = try CaptureNotificationIntent.execute(
            app: "Messages",
            title: nil,
            subtitle: "",
            body: "   ",
            receivedAt: Date(timeIntervalSince1970: 1_765_400_320),
            service: service
        )
        XCTAssertTrue(appOnlyMessage.contains("Captured Messages"))
        let saved = try service.notifications()
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved[0].appLabel, "Messages")
        XCTAssertEqual(saved[0].title, "")
        XCTAssertEqual(saved[0].subtitle, "")
        XCTAssertEqual(saved[0].body, "")
    }

    // MARK: - Refs #178 / #179: Fresh-Install Defaults & Skipped-App Prompt in Capture

    func testFreshInstallDefaultsEnableMessagesAndMailOnly() throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)
        let settings = try service.settings()

        XCTAssertEqual(
            settings.apps.map(\.id),
            ["mail", "messages"],
            "Fresh-install defaults should include only Mail and Messages (#188)"
        )
        XCTAssertTrue(settings.apps.allSatisfy { $0.enabled && $0.isBuiltIn })
        XCTAssertTrue(settings.isAppEnabled("Mail"))
        XCTAssertTrue(settings.isAppEnabled("Messages"))

        for omittedApp in ["Discord", "Gmail", "LinkedIn", "Slack", "WhatsApp", "WeChat", "X"] {
            XCTAssertNil(settings.appConfig(for: omittedApp), "Third-party app \(omittedApp) must not be pre-populated on fresh installs (#188)")
            XCTAssertFalse(settings.isAppEnabled(omittedApp))
            XCTAssertNotEqual(
                NotifdexTheme.symbol(for: omittedApp),
                "bell.badge.fill",
                "NotifdexTheme should keep dedicated icon mapping for \(omittedApp) when added by the user"
            )
        }
    }

    func testExistingSavedSettingsArePreservedAcrossUpgradeWithoutOverwritingDefaults() throws {
        // Seed a legacy capture_settings_v1 payload without dismissedSkippedAppLabels,
        // where the user had X and WeChat enabled and Messages disabled.
        _ = try NotificationStore(databaseURL: dbURL)
        var rawDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &rawDB), SQLITE_OK)
        defer { sqlite3_close(rawDB) }

        let legacyJSON = """
        {"apps":[{"enabled":true,"id":"x","isBuiltIn":true,"labels":["X","Twitter"],"name":"X"},{"enabled":true,"id":"wechat","isBuiltIn":true,"labels":["WeChat","微信"],"name":"WeChat"},{"enabled":false,"id":"messages","isBuiltIn":true,"labels":["Messages"],"name":"Messages"}],"deviceID":"legacy-iphone-42","paused":false,"sourceID":"legacy-iphone-42:ios_shortcuts","verifiedAppLabels":["X","WeChat"]}
        """
        let sql = "INSERT INTO kv_settings(key, value) VALUES ('capture_settings_v1', '\(legacyJSON)') ON CONFLICT(key) DO UPDATE SET value = excluded.value;"
        XCTAssertEqual(sqlite3_exec(rawDB, sql, nil, nil, nil), SQLITE_OK)

        let reopened = try NotificationStore(databaseURL: dbURL)
        let settings = try reopened.loadOrCreateSettings(defaultDeviceID: "should-not-overwrite")
        XCTAssertEqual(settings.deviceID, "legacy-iphone-42")
        XCTAssertTrue(settings.isAppEnabled("X"))
        XCTAssertTrue(settings.isAppEnabled("WeChat"), "Existing saved WeChat configuration must be preserved on upgrade")
        XCTAssertFalse(settings.isAppEnabled("Messages"))
        XCTAssertTrue(settings.dismissedSkippedAppLabels.isEmpty)
    }

    func testSkippedAppSuggestionsSurfaceDisabledAndUnconfiguredAppsAndSupportOneTapEnableAndDismiss() throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)
        let baseTime: Double = 1_765_500_000

        // Explicitly seed Gmail as a disabled configured app so we test both
        // a disabled existing app (Gmail) and an unconfigured app (Telegram).
        _ = try service.updateSettings { state in
            state.apps.append(
                CaptureAppConfig(id: "gmail", name: "Gmail", labels: ["Gmail"], enabled: false, isBuiltIn: false)
            )
        }

        // 1. Trigger skipped alerts for a disabled configured app (Gmail) and an unconfigured app (Telegram).
        _ = try CaptureNotificationIntent.execute(
            app: "Gmail", title: "Priya", subtitle: nil, body: "Deck ready",
            receivedAt: Date(timeIntervalSince1970: baseTime), service: service
        )
        _ = try CaptureNotificationIntent.execute(
            app: "Telegram", title: "Alex", subtitle: nil, body: "Ping 1",
            receivedAt: Date(timeIntervalSince1970: baseTime + 10), service: service
        )
        _ = try CaptureNotificationIntent.execute(
            app: "Telegram", title: "Alex", subtitle: nil, body: "Ping 2",
            receivedAt: Date(timeIntervalSince1970: baseTime + 20), service: service
        )
        // Also send an empty payload and a globally-paused Messages alert — neither should become an app suggestion.
        _ = try CaptureNotificationIntent.execute(
            app: nil, title: nil, subtitle: nil, body: nil,
            receivedAt: Date(timeIntervalSince1970: baseTime + 30), service: service
        )
        _ = try service.updateSettings { $0.paused = true }
        _ = try CaptureNotificationIntent.execute(
            app: "Messages", title: "Mom", subtitle: nil, body: "Dinner?",
            receivedAt: Date(timeIntervalSince1970: baseTime + 40), service: service
        )
        _ = try service.updateSettings { $0.paused = false }

        let initialSuggestions = try service.settings().skippedAppSuggestions(from: try service.executionLogs())
        XCTAssertEqual(initialSuggestions.map(\.appLabel), ["Telegram", "Gmail"])
        XCTAssertFalse(initialSuggestions[0].isConfiguredInCatalog)
        XCTAssertEqual(initialSuggestions[0].skippedCount, 2)
        XCTAssertTrue(initialSuggestions[1].isConfiguredInCatalog)
        XCTAssertEqual(initialSuggestions[1].existingAppID, "gmail")
        XCTAssertEqual(initialSuggestions[1].skippedCount, 1)

        // 2. 1-tap Enable on existing catalog app (Gmail) enables in-place without duplicating.
        let appCountBefore = try service.settings().apps.count
        _ = try service.enableOrAddApp(named: "Gmail")
        let afterEnableGmail = try service.settings()
        XCTAssertEqual(afterEnableGmail.apps.count, appCountBefore)
        XCTAssertTrue(afterEnableGmail.isAppEnabled("Gmail"))
        XCTAssertEqual(afterEnableGmail.skippedAppSuggestions(from: try service.executionLogs()).map(\.appLabel), ["Telegram"])

        let gmailCaptured = try CaptureNotificationIntent.execute(
            app: "Gmail", title: "Priya", subtitle: nil, body: "Follow-up",
            receivedAt: Date(timeIntervalSince1970: baseTime + 100), service: service
        )
        XCTAssertTrue(gmailCaptured.contains("Captured Gmail"))

        // 3. 1-tap Add & Enable on unconfigured app (Telegram) adds it to settings and captures subsequent alerts.
        _ = try service.enableOrAddApp(named: "Telegram")
        let afterAddTelegram = try service.settings()
        XCTAssertEqual(afterAddTelegram.apps.count, appCountBefore + 1)
        XCTAssertTrue(afterAddTelegram.isAppEnabled("Telegram"))
        XCTAssertTrue(afterAddTelegram.skippedAppSuggestions(from: try service.executionLogs()).isEmpty)

        let telegramCaptured = try CaptureNotificationIntent.execute(
            app: "Telegram", title: "Alex", subtitle: nil, body: "Ping 3",
            receivedAt: Date(timeIntervalSince1970: baseTime + 110), service: service
        )
        XCTAssertTrue(telegramCaptured.contains("Captured Telegram"))
        XCTAssertEqual(try service.coreStore.observationCount(), 2)

        // 4. Dismissing a skipped app persists across store reopen.
        _ = try CaptureNotificationIntent.execute(
            app: "Slack", title: "Ops", subtitle: nil, body: "Deploy",
            receivedAt: Date(timeIntervalSince1970: baseTime + 120), service: service
        )
        XCTAssertEqual(try service.settings().skippedAppSuggestions(from: try service.executionLogs()).map(\.appLabel), ["Slack"])

        _ = try service.dismissSkippedAppSuggestion(appLabel: "Slack")
        let reopened = try NotificationStore(databaseURL: dbURL)
        let reopenedSettings = try reopened.loadOrCreateSettings()
        XCTAssertTrue(reopenedSettings.skippedAppSuggestions(from: try reopened.fetchExecutionLogs()).isEmpty)
    }

    @MainActor
    func testVerifiedShortcutInstallURLPointsToICloudShortcut() {
        XCTAssertEqual(
            AppViewModel.shortcutInstallURL.absoluteString,
            "https://www.icloud.com/shortcuts/0ab793f12ebe4879a276d377e8cf3666"
        )
    }

    @MainActor
    func testSetupWalkthroughURLAndSafariSheetPresentation() throws {
        XCTAssertEqual(
            AppViewModel.setupWalkthroughURL.absoluteString,
            "https://notifdex.com/ios-setup"
        )

        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)
        let viewModel = AppViewModel(service: service, isScreenshotDemo: true)
        XCTAssertNil(viewModel.safariSheetItem)

        viewModel.openSetupWalkthrough()
        XCTAssertEqual(
            viewModel.safariSheetItem,
            SafariSheetURL(url: AppViewModel.setupWalkthroughURL)
        )
    }

    func testCommunitySupportLinksMatchExpectedConstants() {
        XCTAssertEqual(
            NotifdexCommunityLinks.all.map(\.url.absoluteString),
            [
                "https://notifdex.com/slack",
                "https://x.com/notifdex",
                "mailto:support@notifdex.com",
                "https://github.com/notifdex/notifdex/issues",
            ]
        )
        XCTAssertEqual(
            NotifdexCommunityLinks.all.map(\.systemImage),
            [
                "bubble.left.and.bubble.right",
                "at",
                "envelope",
                "exclamationmark.bubble",
            ]
        )
    }

    func testRemoveCustomAppAndResetCaptureDefaultsPreservesCapturedAlerts() throws {
        let dbURL = tempDir.appendingPathComponent("custom-app-reset.db")
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)

        // Add custom app Telegram and capture an alert from it.
        _ = try service.addCustomApp(name: "Telegram")
        let added = try service.settings()
        let telegram = try XCTUnwrap(added.appConfig(for: "Telegram"))
        XCTAssertFalse(telegram.isBuiltIn)

        let captured = try service.ingest(IncomingNotificationPayload(
            app: "Telegram", title: "Alex", body: "Meet at 5?", receivedAt: Date(timeIntervalSince1970: 1_760_000_000)
        ))
        guard case .captured = captured else {
            return XCTFail("Expected Telegram alert to be captured")
        }

        // Built-in apps cannot be removed via removeCustomApp.
        XCTAssertThrowsError(try service.removeCustomApp(id: "mail"))

        // Removing custom app removes it from settings without deleting captured alerts.
        let afterRemove = try service.removeCustomApp(id: telegram.id)
        XCTAssertNil(afterRemove.appConfig(for: "Telegram"))
        XCTAssertEqual(try service.coreStore.observationCount(), 1)

        // Add Gmail and Signal, dismiss Slack suggestion, then reset to defaults.
        _ = try service.enableOrAddApp(named: "Gmail")
        _ = try service.addCustomApp(name: "Signal")
        _ = try service.dismissSkippedAppSuggestion(appLabel: "Slack")
        let reset = try service.resetCaptureAppsToDefaults()
        XCTAssertEqual(reset.apps.map(\.id), ["mail", "messages"])
        XCTAssertEqual(reset.apps.filter(\.enabled).map(\.name), ["Mail", "Messages"])
        XCTAssertTrue(reset.apps.allSatisfy { $0.enabled && $0.isBuiltIn })
        XCTAssertNil(reset.appConfig(for: "Gmail"))
        XCTAssertNil(reset.appConfig(for: "Signal"))
        XCTAssertTrue(reset.dismissedSkippedAppLabels.isEmpty)
        XCTAssertEqual(try service.coreStore.observationCount(), 1)
    }

    func testPerAppSampleAndSelectiveUserDataCleanupViaCaptureService() throws {
        let dbURL = tempDir.appendingPathComponent("granular-cleanup.db")
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        // Seed 3 onboarding sample alerts (manual_test) + 2 real Mail alerts (1 flagged) + 1 real Messages alert.
        let seeded = try service.seedSampleAlerts(at: now)
        XCTAssertEqual(seeded, 3)

        let realMail1 = try service.ingest(IncomingNotificationPayload(
            app: "Mail", title: "Promo", body: "Sale", receivedAt: now.addingTimeInterval(10), channel: .iosShortcuts
        ))
        let realMail2 = try service.ingest(IncomingNotificationPayload(
            app: "Mail", title: "Boss", body: "Review Q4", receivedAt: now.addingTimeInterval(20), channel: .iosShortcuts
        ))
        _ = try service.ingest(IncomingNotificationPayload(
            app: "Messages", title: "Maya", body: "On my way", receivedAt: now.addingTimeInterval(30), channel: .iosShortcuts
        ))
        guard case .captured(let mail1Record) = realMail1,
              case .captured(let mail2Record) = realMail2 else {
            return XCTFail("Expected real Mail alerts to capture")
        }
        try service.setFlag(mail2Record.id, flagged: true)

        // 1. Clear sample/test alerts only.
        let sampleResult = try service.clearSampleNotifications(now: now.timeIntervalSince1970 + 40)
        XCTAssertEqual(sampleResult.removedObservations, 3)
        XCTAssertTrue(sampleResult.integrityOK)
        XCTAssertEqual(try service.coreStore.observationCount(), 3)

        // 2. Per-app cleanup for Mail preserves flagged alert by default.
        let mailPreview = try service.previewAppStorageCleanup(appLabels: ["Mail"], includeProtected: false)
        XCTAssertEqual(mailPreview.removableObservationCount, 1)
        XCTAssertEqual(mailPreview.protectedObservationCount, 1)

        let mailResult = try service.clearAppHistory(appLabels: ["Mail"], includeProtected: false, now: now.timeIntervalSince1970 + 50)
        XCTAssertEqual(mailResult.removedObservations, 1)
        XCTAssertEqual(mailResult.preservedObservations, 1)
        XCTAssertEqual(try service.coreStore.observationCount(), 2)
        XCTAssertNil(try service.entry(id: mail1Record.id))
        XCTAssertNotNil(try service.entry(id: mail2Record.id))

        // 3. Telemetry log clearing removes intent_execution_logs without removing captured alerts.
        XCTAssertFalse(try service.executionLogs().isEmpty)
        try service.clearExecutionLogs()
        XCTAssertTrue(try service.executionLogs().isEmpty)
        XCTAssertEqual(try service.coreStore.observationCount(), 2)

        // 4. Selective user-data cleanup (hide rules, notes, people, follow-ups) works independently.
        _ = try service.addHideRule(InboxRuleMatch(app: "Mail", field: .title, text: "Spam"))
        let personID = try service.createPerson(name: "Maya", linking: mail2Record.id)
        try service.addPersonNote(personID: personID, title: "Pref", body: "Morning meetings")
        try service.savePersonalNote(folderID: nil, title: "Scratch", body: "Test note")
        try service.scheduleFollowUp(mail2Record.id, dueAt: now.timeIntervalSince1970 + 7200)

        let counts = try service.selectiveCleanupCounts()
        XCTAssertEqual(counts.hideRulesCount, 1)
        XCTAssertEqual(counts.peopleCount, 1)
        XCTAssertEqual(counts.totalNotesCount, 2)
        XCTAssertEqual(counts.openFollowUpsCount, 1)

        XCTAssertEqual(try service.clearUserData(category: .hideRules).removedCount, 1)
        XCTAssertEqual(try service.clearUserData(category: .followUps).removedCount, 1)
        XCTAssertEqual(try service.clearUserData(category: .notes).removedCount, 2)
        XCTAssertEqual(try service.clearUserData(category: .people).removedCount, 1)

        let countsAfter = try service.selectiveCleanupCounts()
        XCTAssertEqual(countsAfter.hideRulesCount, 0)
        XCTAssertEqual(countsAfter.peopleCount, 0)
        XCTAssertEqual(countsAfter.totalNotesCount, 0)
        XCTAssertEqual(countsAfter.openFollowUpsCount, 0)
        XCTAssertEqual(try service.coreStore.observationCount(), 2)
    }

    func testTriageActionsBumpWorkflowVersionExactlyOnce() throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        let outcome = try service.ingest(IncomingNotificationPayload(
            app: "Messages",
            title: "Alex",
            body: "Ping",
            receivedAt: now,
            channel: .iosShortcuts
        ))
        guard case .captured(let record) = outcome else {
            return XCTFail("Expected captured record")
        }

        func version() throws -> Int {
            try XCTUnwrap(try service.coreStore.provenanceByObservationID(for: [record.id])[record.id]?.workflowVersion)
        }

        let v0 = try version()
        try service.setRead(record.id, read: true)
        XCTAssertEqual(try version(), v0 + 1)

        try service.setFlag(record.id, flagged: true)
        XCTAssertEqual(try version(), v0 + 2)

        try service.setSaved(record.id, saved: true)
        XCTAssertEqual(try version(), v0 + 3)

        try service.scheduleFollowUp(record.id, dueAt: now.timeIntervalSince1970 + 3600)
        XCTAssertEqual(try version(), v0 + 4)

        try service.completeFollowUp(record.id)
        XCTAssertEqual(try version(), v0 + 5)

        let personID = try service.createPerson(name: "Alex", linking: record.id)
        XCTAssertEqual(try version(), v0 + 6)

        try service.link(record.id, to: nil)
        XCTAssertEqual(try version(), v0 + 7)
        try service.link(record.id, to: personID)
        XCTAssertEqual(try version(), v0 + 8)
    }

    // MARK: - Issue #278: Workspaces, People Map & Streamlined People Workflow

    @MainActor
    func testIOSWorkspacesCRUDFilteringAndSearchComposition() throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)

        let workID = try service.createWorkspace(name: "Work")
        let friendsID = try service.createWorkspace(name: "Friends")

        let aliceID = try service.createPerson(name: "Alice Chen", workspaces: [workID])
        let bobID = try service.createPerson(name: "Bob Rivera", workspaces: [friendsID])
        let alexID = try service.createPerson(name: "Alex Park", workspaces: [workID, friendsID])

        XCTAssertEqual(try service.workspaces().count, 2)
        XCTAssertEqual(Set(try service.people(in: workID).map(\.id)), [aliceID, alexID])
        XCTAssertEqual(Set(try service.people(in: friendsID).map(\.id)), [bobID, alexID])

        // Toggle workspace membership
        try service.setWorkspaceMembership(person: bobID, workspace: workID, isMember: true)
        XCTAssertTrue(try service.workspaceIDs(for: bobID).contains(workID))
        try service.setWorkspaceMembership(person: bobID, workspace: workID, isMember: false)
        XCTAssertFalse(try service.workspaceIDs(for: bobID).contains(workID))

        // Compose workspace filter + search query via AppViewModel.filterPeople
        let allPeople = try service.people()
        let wsMap: [String: Set<String>] = [
            aliceID: [workID],
            bobID: [friendsID],
            alexID: [workID, friendsID],
        ]

        let workSearch = AppViewModel.filterPeople(allPeople, workspaceID: workID, workspaceIDsByPerson: wsMap, query: "al")
        XCTAssertEqual(Set(workSearch.map(\.id)), [aliceID, alexID])

        let friendsSearch = AppViewModel.filterPeople(allPeople, workspaceID: friendsID, workspaceIDsByPerson: wsMap, query: "al")
        XCTAssertEqual(friendsSearch.map(\.id), [alexID])

        // 1-tap reset back to All People (workspaceID == nil) restores all matches
        let allSearch = AppViewModel.filterPeople(allPeople, workspaceID: nil, workspaceIDsByPerson: wsMap, query: "al")
        XCTAssertEqual(Set(allSearch.map(\.id)), [aliceID, alexID])
    }

    @MainActor
    func testIOSRelationshipSnapshotMapFilteringAndSyncConvergence() async throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)
        let now = 1_765_000_000.0

        let workID = try service.createWorkspace(name: "Work")
        let friendsID = try service.createWorkspace(name: "Friends")

        // Capture notifications and create people with handles + rememberMatch
        _ = try service.enableOrAddApp(named: "X")
        _ = try CaptureNotificationIntent.execute(
            app: "X",
            title: "@maya_dev",
            subtitle: "",
            body: "Shipped the build!",
            receivedAt: Date(timeIntervalSince1970: now - 3600),
            service: service
        )
        let firstEntry = try XCTUnwrap(try service.hybridInbox().first?.primary)
        let mayaID = try service.createPerson(
            name: "Maya Lin",
            linking: firstEntry.id,
            workspaces: [workID],
            identity: (platform: "X", identifier: "@maya_dev"),
            rememberMatch: true
        )

        // Rename person and add/verify channels
        try service.renamePerson(mayaID, to: "Maya Lin-Chen")
        XCTAssertEqual(try service.people().first(where: { $0.id == mayaID })?.name, "Maya Lin-Chen")

        let channels = PersonChannels.groups(
            identities: try service.identities(for: mayaID),
            matchRules: try service.personMatchRules(for: mayaID)
        )
        XCTAssertEqual(channels.count, 1)
        XCTAssertEqual(channels.first?.handles.first?.isAutoLinking, true)

        // Second person: excluded from map
        let hiddenPersonID = try service.createPerson(name: "Archived Vendor", workspaces: [friendsID])
        try service.setRelationshipProfile(
            for: mayaID,
            pinned: true,
            manualRing: .veryFrequent,
            category: "Founder",
            excludedFromNetwork: false
        )
        try service.setRelationshipProfile(
            for: hiddenPersonID,
            pinned: false,
            manualRing: nil,
            category: "",
            excludedFromNetwork: true
        )

        // Verify relationship snapshot & map node filtering
        let snapshot = try service.relationshipNetworkSnapshot(window: .thirtyDays, now: now, includeExcluded: true)
        XCTAssertEqual(snapshot.nodes.count, 2)
        XCTAssertEqual(snapshot.categories, ["Founder"])

        let allVisible = AppViewModel.filterMapNodes(
            snapshot.nodes,
            workspaceID: nil,
            activityFilter: .all,
            categoryFilter: nil,
            query: ""
        )
        XCTAssertEqual(allVisible.map(\.personID), [mayaID])

        let pinnedInWork = AppViewModel.filterMapNodes(
            snapshot.nodes,
            workspaceID: workID,
            activityFilter: .pinned,
            categoryFilter: "Founder",
            query: "maya"
        )
        XCTAssertEqual(pinnedInWork.map(\.personID), [mayaID])

        let pinnedInFriends = AppViewModel.filterMapNodes(
            snapshot.nodes,
            workspaceID: friendsID,
            activityFilter: .pinned,
            categoryFilter: nil,
            query: ""
        )
        XCTAssertTrue(pinnedInFriends.isEmpty)

        // Verify CloudKit convergence of workspaces, memberships, relationship profiles, handles/rules, and renames to macOS
        try service.enableAndPairLocalSync(displayName: "Test iPhone")
        let transport = InMemorySyncTransport()
        _ = try await service.runSync(using: transport)

        let macDB = tempDir.appendingPathComponent("mac-parity-278.db")
        let macStore = try CaptureStore(path: macDB.path)
        try macStore.pairDevice(deviceID: "mac-278", displayName: "Test Mac", platform: .mac)
        let macCoordinator = HybridSyncCoordinator(store: macStore, transport: transport)
        _ = try await macCoordinator.syncNow(localDeviceID: "mac-278")

        XCTAssertEqual(try macStore.workspaces().map(\.name).sorted(), ["Friends", "Work"])
        XCTAssertEqual(try macStore.people().first(where: { $0.id == mayaID })?.name, "Maya Lin-Chen")
        XCTAssertEqual(try macStore.workspaceIDs(for: mayaID), [workID])
        XCTAssertEqual(try macStore.identities(for: mayaID).first?.identifier, "@maya_dev")
        XCTAssertEqual(try macStore.personMatchRules(for: mayaID).count, 1)

        let syncedProfile = try macStore.relationshipProfile(for: mayaID)
        XCTAssertTrue(syncedProfile.pinned)
        XCTAssertEqual(syncedProfile.manualRing, .veryFrequent)
        XCTAssertEqual(syncedProfile.category, "Founder")
        XCTAssertFalse(syncedProfile.excludedFromNetwork)

        let syncedHiddenProfile = try macStore.relationshipProfile(for: hiddenPersonID)
        XCTAssertTrue(syncedHiddenProfile.excludedFromNetwork)
    }

    // MARK: - Issue #281: Today Tab Workspace Filtering

    @MainActor
    func testIOSTodayWorkspaceFilteringCountsAndStaleWorkspaceReset() throws {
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

        // AppViewModel Today workspace filtering, chip counts, and independent People workspace state
        let viewModel = AppViewModel(service: service, isScreenshotDemo: true)
        viewModel.selectedWorkspaceID = friendsID
        XCTAssertEqual(viewModel.allFollowUpsCount, 4)
        XCTAssertEqual(viewModel.todayFollowUpCount(for: workID), 2)
        XCTAssertEqual(viewModel.todayFollowUpCount(for: friendsID), 2)
        XCTAssertEqual(viewModel.todayFollowUpCount(for: emptyID), 0)
        XCTAssertEqual(viewModel.followUps.map(\.primary.id), [workAlert, friendsAlert, sharedAlert, unlinkedAlert])

        viewModel.selectedTodayWorkspaceID = workID
        XCTAssertEqual(viewModel.followUps.map(\.primary.id), [workAlert, sharedAlert])
        XCTAssertEqual(viewModel.selectedWorkspaceID, friendsID)

        viewModel.selectedTodayWorkspaceID = emptyID
        XCTAssertTrue(viewModel.followUps.isEmpty)

        // 1-tap reset back to All Workspaces restores all follow-ups
        viewModel.selectedTodayWorkspaceID = nil
        XCTAssertEqual(viewModel.followUps.map(\.primary.id), [workAlert, friendsAlert, sharedAlert, unlinkedAlert])

        // Stale workspace ID resets gracefully to nil on reload
        viewModel.selectedTodayWorkspaceID = "deleted-workspace-id"
        viewModel.reload()
        XCTAssertNil(viewModel.selectedTodayWorkspaceID)
        XCTAssertEqual(viewModel.followUps.map(\.primary.id), [workAlert, friendsAlert, sharedAlert, unlinkedAlert])
    }

    // MARK: - Issue #295: Gmail-Style Bulk Triage, Sort/Group, and Unified Undo

    @MainActor
    func testBulkReadMarkAllReadAndUndoRestoreOnlyTransitionedAlerts() throws {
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

        let viewModel = AppViewModel(service: service, isScreenshotDemo: true)
        XCTAssertEqual(viewModel.scopedUnreadCount, 2)
        XCTAssertEqual(viewModel.scopedMarkAllReadTitle, "Mark all read (2)")

        // Scoped to Messages: Mark all read only marks id1, leaving Gmail (id3) unread
        viewModel.selectedAppFilter = "Messages"
        XCTAssertEqual(viewModel.scopedUnreadCount, 1)
        XCTAssertEqual(viewModel.scopedMarkAllReadTitle, "Mark 1 Messages read")

        viewModel.markAllScopedRead()
        XCTAssertEqual(viewModel.scopedUnreadCount, 0)
        XCTAssertEqual(try service.entry(id: id1)?.isRead, true)
        XCTAssertEqual(try service.entry(id: id2)?.isRead, true)
        XCTAssertEqual(try service.entry(id: id3)?.isRead, false)
        XCTAssertEqual(viewModel.toastUndoAction, .setRead([id1], read: false))

        // Undo only restores id1 (not id2 which was already read)
        viewModel.performToastUndo()
        XCTAssertEqual(try service.entry(id: id1)?.isRead, false)
        XCTAssertEqual(try service.entry(id: id2)?.isRead, true)
        XCTAssertEqual(try service.entry(id: id3)?.isRead, false)
        XCTAssertNil(viewModel.toastUndoAction)
    }

    @MainActor
    func testBulkFlagSaveHideHideRulesAndUndo() throws {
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

        let viewModel = AppViewModel(service: service, isScreenshotDemo: true)
        viewModel.setFlag([id1, id2], flagged: true)
        XCTAssertEqual(try service.entry(id: id1)?.isFlagged, true)
        XCTAssertEqual(try service.entry(id: id2)?.isFlagged, true)

        viewModel.setSaved([id1, id2], saved: true)
        XCTAssertEqual(try service.entry(id: id1)?.saved, true)
        XCTAssertEqual(try service.entry(id: id2)?.saved, true)

        // Bulk hide alerts + Undo restores both
        viewModel.hideAlerts([id1, id2])
        XCTAssertTrue(viewModel.hybridItems.isEmpty)
        XCTAssertEqual(viewModel.toastUndoAction, .restoreAlerts([id1, id2]))
        viewModel.performToastUndo()
        XCTAssertEqual(viewModel.hybridItems.count, 2)

        // Bulk hide by title rules + Undo removes rules
        let summary = InboxBulkActionSummary(entries: viewModel.hybridItems.map(\.primary))
        XCTAssertTrue(summary.canHideByTitle)
        XCTAssertTrue(summary.canHideByBody)
        viewModel.addHideRules(summary.titleHideRules)
        XCTAssertTrue(viewModel.hybridItems.isEmpty)
        XCTAssertEqual(viewModel.hideRules.count, 2)
        viewModel.performToastUndo()
        XCTAssertEqual(viewModel.hideRules.count, 0)
        XCTAssertEqual(viewModel.hybridItems.count, 2)
    }

    @MainActor
    func testBulkFollowUpScheduleSnoozeCompleteAndUndo() throws {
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

        let viewModel = AppViewModel(service: service, isScreenshotDemo: true)
        viewModel.scheduleFollowUps([id1, id2], preset: .today)
        XCTAssertEqual(viewModel.followUps.count, 2)

        let originalDueByID = Dictionary(uniqueKeysWithValues: viewModel.followUps.compactMap { item in
            item.primary.dueAt.map { (item.primary.id, $0) }
        })

        // Bulk snooze + Undo restores original due dates
        viewModel.snoozeFollowUps(viewModel.followUps.map(\.primary), preset: .nextWeek)
        let snoozedDue1 = try XCTUnwrap(try service.entry(id: id1)?.dueAt)
        XCTAssertGreaterThan(snoozedDue1, try XCTUnwrap(originalDueByID[id1]))
        viewModel.performToastUndo()
        XCTAssertEqual(try service.entry(id: id1)?.dueAt, originalDueByID[id1])
        XCTAssertEqual(try service.entry(id: id2)?.dueAt, originalDueByID[id2])

        // Bulk complete + Undo re-opens follow-ups
        viewModel.completeFollowUps(viewModel.followUps.map(\.primary))
        XCTAssertTrue(viewModel.followUps.isEmpty)
        viewModel.performToastUndo()
        XCTAssertEqual(viewModel.followUps.count, 2)
    }

    @MainActor
    func testInboxSortOrderAndGroupByAppSections() throws {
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

        let viewModel = AppViewModel(service: service, isScreenshotDemo: true)
        XCTAssertEqual(viewModel.hybridItems.map(\.id), [newestID, middleID, oldestID])

        // Sort: Oldest first
        viewModel.inboxCaptureOrder = .oldestFirst
        XCTAssertEqual(viewModel.hybridItems.map(\.id), [oldestID, middleID, newestID])

        // Group by App
        viewModel.inboxPresentation.order = .byApp
        XCTAssertEqual(viewModel.inboxSections.map(\.app), ["Gmail", "WhatsApp"])
        XCTAssertEqual(viewModel.inboxSections.first(where: { $0.app == "WhatsApp" })?.items.map(\.id), [oldestID, newestID])

        // Collapse / Expand app groups
        viewModel.collapseAllAppSections()
        XCTAssertTrue(viewModel.inboxSections.allSatisfy { !$0.expanded })
        viewModel.toggleAppSection("Gmail")
        XCTAssertEqual(viewModel.inboxSections.first(where: { $0.app == "Gmail" })?.expanded, true)
        XCTAssertEqual(viewModel.inboxSections.first(where: { $0.app == "WhatsApp" })?.expanded, false)
        viewModel.expandAllAppSections()
        XCTAssertTrue(viewModel.inboxSections.allSatisfy { $0.expanded })
    }

    @MainActor
    func testTodaySortOrderGroupByAppAndPersistence() throws {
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

        let viewModel = AppViewModel(service: service, isScreenshotDemo: true, defaults: defaults)
        // Default: soonest due first, ungrouped
        XCTAssertEqual(viewModel.todaySortOrder, .oldestFirst)
        XCTAssertEqual(viewModel.todayPresentation.order, .recent)
        XCTAssertEqual(viewModel.followUps.map(\.id), [earlyWhatsApp, midGmail, lateWhatsApp])
        XCTAssertEqual(viewModel.todaySections.count, 1)
        XCTAssertNil(viewModel.todaySections.first?.app)

        // Reverse sort: latest due first
        viewModel.todaySortOrder = .newestFirst
        XCTAssertEqual(viewModel.followUps.map(\.id), [lateWhatsApp, midGmail, earlyWhatsApp])

        // Group by App preserves reversed due-date sort within each app section
        viewModel.todayPresentation.order = .byApp
        XCTAssertEqual(viewModel.todaySections.map(\.app), ["Gmail", "WhatsApp"])
        XCTAssertEqual(viewModel.todaySections.first(where: { $0.app == "WhatsApp" })?.items.map(\.id), [lateWhatsApp, earlyWhatsApp])

        // Collapse / Expand Today app sections
        viewModel.collapseAllTodayAppSections()
        XCTAssertTrue(viewModel.todaySections.allSatisfy { !$0.expanded })
        viewModel.toggleTodayAppSection("Gmail")
        XCTAssertEqual(viewModel.todaySections.first(where: { $0.app == "Gmail" })?.expanded, true)
        XCTAssertEqual(viewModel.todaySections.first(where: { $0.app == "WhatsApp" })?.expanded, false)
        viewModel.expandAllTodayAppSections()
        XCTAssertTrue(viewModel.todaySections.allSatisfy { $0.expanded })

        // Persistence: a fresh AppViewModel restores the saved Today sort & group preferences
        let relaunched = AppViewModel(service: service, isScreenshotDemo: true, defaults: defaults)
        XCTAssertEqual(relaunched.todaySortOrder, .newestFirst)
        XCTAssertEqual(relaunched.todayPresentation.order, .byApp)
        XCTAssertEqual(relaunched.followUps.map(\.id), [lateWhatsApp, midGmail, earlyWhatsApp])
        XCTAssertEqual(relaunched.todaySections.map(\.app), ["Gmail", "WhatsApp"])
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

        let viewModel = AppViewModel(service: service, isScreenshotDemo: true, synchronousReloads: false)
        // Rapidly switch scopes; only the final scope (.flagged) should win.
        viewModel.inboxFilter = .unread
        viewModel.inboxFilter = .saved
        viewModel.inboxFilter = .hidden
        viewModel.inboxFilter = .flagged

        let deadline = Date().addingTimeInterval(2.0)
        while viewModel.hybridItems.map(\.id) != [flaggedID] && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(viewModel.hybridItems.map(\.id), [flaggedID])

        // Switch to .unread and verify async fetch returns only unreadID
        viewModel.inboxFilter = .unread
        let unreadDeadline = Date().addingTimeInterval(2.0)
        while viewModel.hybridItems.map(\.id) != [unreadID] && Date() < unreadDeadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(viewModel.hybridItems.map(\.id), [unreadID])
        XCTAssertEqual(viewModel.scopedUnreadCount, 1)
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

        let viewModel = AppViewModel(service: service, isScreenshotDemo: true, synchronousReloads: false)
        // Start an async full reload while on .all, then immediately switch scope to .flagged.
        viewModel.reload()
        viewModel.inboxFilter = .flagged

        let deadline = Date().addingTimeInterval(2.0)
        while (viewModel.workspaces.isEmpty || viewModel.personalNotes.isEmpty || viewModel.hybridItems.map(\.id) != [flaggedID])
            && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        XCTAssertEqual(viewModel.workspaces.map(\.name), ["Product"])
        XCTAssertEqual(viewModel.personalNotes.map(\.title), ["Async Note"])
        XCTAssertEqual(viewModel.followUps.map(\.id), [plainID])
        XCTAssertEqual(viewModel.hybridItems.map(\.id), [flaggedID])
    }

    // MARK: - Open in App (IOSAppLaunchResolver)

    func testAppLaunchResolverCoversAppleDefaultsAndCommonCommunicationApps() {
        let expectations: [(label: String, expectedSchemes: [String])] = [
            ("Mail", ["message"]),
            ("Messages", ["sms"]),
            ("Gmail", ["googlegmail"]),
            ("WhatsApp", ["whatsapp"]),
            ("Slack", ["slack"]),
            ("Discord", ["discord"]),
            ("LinkedIn", ["linkedin"]),
            ("X", ["x", "twitter"]),
            ("Twitter", ["x", "twitter"]),
            ("Telegram", ["tg", "telegram"]),
            ("Outlook", ["ms-outlook"]),
            ("Signal", ["sgnl"]),
            ("Messenger", ["fb-messenger"]),
            ("Instagram", ["instagram"]),
            ("WeChat", ["weixin", "wechat"]),
            ("微信", ["weixin", "wechat"]),
            ("Teams", ["msteams"]),
            ("Microsoft Teams", ["msteams"]),
            ("Calendar", ["calshow"]),
            ("Reminders", ["x-apple-reminderkit"]),
            ("Notes", ["mobilenotes"]),
            ("FaceTime", ["facetime"]),
            ("Phone", ["mobilephone"])
        ]

        for (label, expectedSchemes) in expectations {
            let target = IOSAppLaunchResolver.resolve(appLabel: label)
            XCTAssertNotNil(target, "Expected launch target for \(label)")
            XCTAssertEqual(
                target?.candidateURLs.compactMap(\.scheme),
                expectedSchemes,
                "Unexpected scheme order for \(label)"
            )
            XCTAssertTrue(IOSAppLaunchResolver.canOpen(appLabel: label))
        }
    }

    func testAppLaunchResolverNormalizesCaseWhitespaceDirectionMarksAndBundleIDs() {
        // Edge direction marks (known WhatsApp macOS/iOS Accessibility pattern) + mixed case/spaces
        let whatsapp = IOSAppLaunchResolver.resolve(appLabel: "\u{200E}  whatsapp \u{200F}")
        XCTAssertEqual(whatsapp?.primaryURL.absoluteString, "whatsapp://")

        // iOS vs macOS bundle IDs via explicit bundleID parameter
        XCTAssertEqual(
            IOSAppLaunchResolver.resolve(appLabel: "Custom Label", bundleID: "com.apple.MobileSMS")?.primaryURL.absoluteString,
            "sms://"
        )
        XCTAssertEqual(
            IOSAppLaunchResolver.resolve(appLabel: "Custom Label", bundleID: "com.apple.SMS")?.primaryURL.absoluteString,
            "sms://"
        )
        XCTAssertEqual(
            IOSAppLaunchResolver.resolve(appLabel: "Custom Label", bundleID: "com.apple.mobilemail")?.primaryURL.absoluteString,
            "message://"
        )
        XCTAssertEqual(
            IOSAppLaunchResolver.resolve(appLabel: "Custom Label", bundleID: "com.apple.mail")?.primaryURL.absoluteString,
            "message://"
        )
        XCTAssertEqual(
            IOSAppLaunchResolver.resolve(appLabel: "Custom Label", bundleID: "com.tinyspeck.slackmacgap")?.primaryURL.absoluteString,
            "slack://"
        )
        XCTAssertEqual(
            IOSAppLaunchResolver.resolve(appLabel: "Custom Label", bundleID: "com.atebits.Tweetie2")?.candidateURLs.map(\.absoluteString),
            ["x://", "twitter://"]
        )

        // Bundle ID passed directly in appLabel (e.g. raw synced metadata)
        XCTAssertEqual(
            IOSAppLaunchResolver.resolve(appLabel: "  com.google.Gmail ")?.primaryURL.absoluteString,
            "googlegmail://"
        )
    }

    func testAppLaunchResolverReturnsNilForUnknownCustomOrBlankApps() {
        let unsupported = [
            "",
            "   \u{200E}\n ",
            "Unknown app",
            "My Custom Enterprise App",
            "https://example.com",
            "com.example.unmapped"
        ]
        for label in unsupported {
            XCTAssertNil(IOSAppLaunchResolver.resolve(appLabel: label), "Expected nil for \(label)")
            XCTAssertFalse(IOSAppLaunchResolver.canOpen(appLabel: label))
        }
    }

    @MainActor
    func testAppLaunchResolverOpenTriesFallbackSchemesSequentiallyAndReportsFailure() {
        // Primary fails, secondary succeeds (X: x:// -> twitter://)
        var attempted: [String] = []
        var outcome: Bool?
        IOSAppLaunchResolver.open(
            appLabel: "X",
            opener: { url, done in
                attempted.append(url.absoluteString)
                done(url.scheme == "twitter")
            },
            completion: { succeeded in
                outcome = succeeded
            }
        )
        XCTAssertEqual(attempted, ["x://", "twitter://"])
        XCTAssertEqual(outcome, true)

        // Primary succeeds -> stops immediately without trying fallback
        attempted = []
        outcome = nil
        IOSAppLaunchResolver.open(
            appLabel: "X",
            opener: { url, done in
                attempted.append(url.absoluteString)
                done(true)
            },
            completion: { succeeded in
                outcome = succeeded
            }
        )
        XCTAssertEqual(attempted, ["x://"])
        XCTAssertEqual(outcome, true)

        // All candidates fail (e.g. Mac-only or uninstalled app) -> returns false
        attempted = []
        outcome = nil
        IOSAppLaunchResolver.open(
            appLabel: "WeChat",
            opener: { url, done in
                attempted.append(url.absoluteString)
                done(false)
            },
            completion: { succeeded in
                outcome = succeeded
            }
        )
        XCTAssertEqual(attempted, ["weixin://", "wechat://"])
        XCTAssertEqual(outcome, false)

        // Unknown app -> does not invoke opener and returns false
        attempted = []
        outcome = nil
        IOSAppLaunchResolver.open(
            appLabel: "Unmapped Custom App",
            opener: { url, done in
                attempted.append(url.absoluteString)
                done(true)
            },
            completion: { succeeded in
                outcome = succeeded
            }
        )
        XCTAssertTrue(attempted.isEmpty)
        XCTAssertEqual(outcome, false)
    }

    // MARK: - Issue #311: Auto-Mark Read When Opening Notification

    @MainActor
    func testMarkOpenedMarksUnreadAlertReadSilentlyAndIsNoOpWhenAlreadyRead() throws {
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

        let viewModel = AppViewModel(service: service, isScreenshotDemo: true)
        viewModel.inboxFilter = .unread
        XCTAssertEqual(viewModel.hybridItems.map(\.id), [unreadID])
        XCTAssertEqual(viewModel.scopedUnreadCount, 1)

        let openedItem = try XCTUnwrap(viewModel.hybridItems.first)
        XCTAssertFalse(openedItem.primary.isRead)

        // Opening an unread alert marks it read silently (no toast/undo), bumps workflow_version once,
        // removes it from the .unread list, and latestEntry(for:) reflects isRead == true for the open sheet.
        XCTAssertTrue(viewModel.markOpened(openedItem.primary))
        XCTAssertEqual(try service.entry(id: unreadID)?.isRead, true)
        XCTAssertEqual(try workflowVersion(unreadID), unreadVersionBefore + 1)
        XCTAssertEqual(viewModel.scopedUnreadCount, 0)
        XCTAssertTrue(viewModel.hybridItems.isEmpty)
        XCTAssertNil(viewModel.toastMessage)
        XCTAssertNil(viewModel.toastUndoAction)
        XCTAssertTrue(viewModel.latestEntry(for: openedItem).isRead)

        // Re-calling markOpened with a stale unread snapshot is a no-op (no extra version bump, no toast).
        XCTAssertFalse(viewModel.markOpened(openedItem.primary))
        XCTAssertEqual(try workflowVersion(unreadID), unreadVersionBefore + 1)
        XCTAssertNil(viewModel.toastMessage)

        // Opening an already-read alert is also a no-op.
        let readEntry = try XCTUnwrap(try service.entry(id: alreadyReadID))
        XCTAssertTrue(readEntry.isRead)
        XCTAssertFalse(viewModel.markOpened(readEntry))
        XCTAssertEqual(try workflowVersion(alreadyReadID), readVersionBefore)
        XCTAssertNil(viewModel.toastMessage)

        // User can still manually mark the opened alert unread from the detail sheet.
        viewModel.toggleRead(viewModel.latestEntry(for: openedItem))
        XCTAssertEqual(try service.entry(id: unreadID)?.isRead, false)
        XCTAssertEqual(viewModel.hybridItems.map(\.id), [unreadID])
        XCTAssertEqual(viewModel.scopedUnreadCount, 1)
    }

    // MARK: - Issue #378: Unbounded Inbox/Unread App Counts & Pagination Beyond 200

    @MainActor
    func testInboxCountsDoNotCapAtOneThousandReflectActiveScopeAndPaginateBeyondTwoHundred() throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)
        let run = try service.coreStore.startRun(at: 1_766_000_000)

        // Seed 1,050 alerts: 40 older Gmail + 1,010 newer Messages = 1,050 total.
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

        // Mark 30 Messages read, flag 5 Gmail, save 3 Messages, hide 2 Gmail.
        let recentMessages = try service.coreStore.inbox(InboxQuery(scope: .inbox(app: "Messages", saved: false), limit: 30))
        try service.setRead(recentMessages.map(\.id), read: true)
        try service.setSaved(Array(recentMessages.prefix(3).map(\.id)), saved: true)

        let gmailEntries = try service.coreStore.inbox(InboxQuery(scope: .inbox(app: "Gmail", saved: false), limit: 10))
        try service.setFlag(Array(gmailEntries.prefix(5).map(\.id)), flagged: true)
        try service.hideAlerts(Array(gmailEntries.dropFirst(5).prefix(2).map(\.id)))

        // 1. CaptureService.coreAppCounts() is unbounded and includes older apps (1,010 + 38 = 1,048).
        let coreCounts = try service.coreAppCounts()
        XCTAssertEqual(coreCounts["Messages"], 1_010)
        XCTAssertEqual(coreCounts["Gmail"], 38)
        XCTAssertEqual(coreCounts.values.reduce(0, +), 1_048)

        let viewModel = AppViewModel(service: service, isScreenshotDemo: true)

        // 2. All tab: chip counts reflect all 1,048 alerts, initial page is 200 with hasMore == true.
        XCTAssertEqual(viewModel.scopedAllAppsCount, 1_048)
        XCTAssertEqual(viewModel.scopedAppCounts["Messages"], 1_010)
        XCTAssertEqual(viewModel.scopedAppCounts["Gmail"], 38)
        XCTAssertEqual(viewModel.hybridItems.count, 200)
        XCTAssertTrue(viewModel.hasMoreInboxItems)

        // 3. Paginate past 200 and past 1,000 all the way to 1,048.
        viewModel.loadMoreInboxItems()
        XCTAssertEqual(viewModel.hybridItems.count, 400)
        XCTAssertTrue(viewModel.hasMoreInboxItems)

        viewModel.loadMoreInboxItems() // 600
        viewModel.loadMoreInboxItems() // 800
        viewModel.loadMoreInboxItems() // 1000
        XCTAssertEqual(viewModel.hybridItems.count, 1_000)
        XCTAssertTrue(viewModel.hasMoreInboxItems)

        viewModel.loadMoreInboxItems() // 1200 -> returns all 1,048
        XCTAssertEqual(viewModel.hybridItems.count, 1_048)
        XCTAssertFalse(viewModel.hasMoreInboxItems)

        // 4. Switching to Unread tab resets page limit to 200 and scopes chip counts to unread (1,018).
        viewModel.inboxFilter = .unread
        XCTAssertEqual(viewModel.inboxLimit, CaptureService.defaultInboxPageSize)
        XCTAssertEqual(viewModel.hybridItems.count, 200)
        XCTAssertTrue(viewModel.hasMoreInboxItems)
        XCTAssertEqual(viewModel.scopedAppCounts["Messages"], 980) // 1,010 - 30 read
        XCTAssertEqual(viewModel.scopedAppCounts["Gmail"], 38)     // 40 - 2 hidden
        XCTAssertEqual(viewModel.scopedAllAppsCount, 1_018)
        XCTAssertEqual(viewModel.scopedUnreadCount, 1_018)

        // Selecting an app chip in Unread updates scopedUnreadCount while keeping all tab apps in chip bar.
        viewModel.selectedAppFilter = "Gmail"
        XCTAssertEqual(viewModel.scopedUnreadCount, 38)
        XCTAssertEqual(viewModel.hybridItems.count, 38)
        XCTAssertFalse(viewModel.hasMoreInboxItems)
        XCTAssertEqual(viewModel.scopedAppCounts["Messages"], 980)
        XCTAssertEqual(viewModel.scopedAppCounts["Gmail"], 38)

        // 5. Flagged, Saved, and Hidden tabs each report accurate scoped app counts.
        viewModel.selectedAppFilter = nil
        viewModel.inboxFilter = .flagged
        XCTAssertEqual(viewModel.scopedAppCounts, ["Gmail": 5])
        XCTAssertEqual(viewModel.scopedAllAppsCount, 5)

        viewModel.inboxFilter = .saved
        XCTAssertEqual(viewModel.scopedAppCounts, ["Messages": 3])
        XCTAssertEqual(viewModel.scopedAllAppsCount, 3)

        viewModel.inboxFilter = .hidden
        XCTAssertEqual(viewModel.scopedAppCounts, ["Gmail": 2])
        XCTAssertEqual(viewModel.scopedAllAppsCount, 2)
    }

    // MARK: - Issue #380: Shortcuts Hardening, Failable Service Resolution & Zero-PII Diagnostics

    func testCaptureNotificationIntentSurfacesServiceInitFailureAsCaptureIntentError() {
        let secretApp = "PrivateMessengerApp99"
        let secretTitle = "Top Secret Sender 4821"
        let secretSubtitle = "Confidential Subject 9130"
        let secretBody = "One-time passcode 654321"

        var capturedDiagnostics: [String] = []
        do {
            _ = try CaptureNotificationIntent.execute(
                app: secretApp,
                title: secretTitle,
                subtitle: secretSubtitle,
                body: secretBody,
                serviceProvider: {
                    throw StoreError(
                        description: "unable to open database file",
                        operation: "open_database",
                        sqliteCode: 14,
                        sqliteExtendedCode: 14
                    )
                },
                diagnosticSink: { line in
                    capturedDiagnostics.append(line)
                }
            )
            XCTFail("Expected CaptureNotificationIntent.execute to throw CaptureIntentError when service init fails")
        } catch let intentError as CaptureIntentError {
            XCTAssertTrue(intentError.message.contains("open_database"), "Got: \(intentError.message)")
            XCTAssertTrue(intentError.message.contains("sqlite 14"), "Got: \(intentError.message)")
            XCTAssertFalse(intentError.message.contains(secretApp))
            XCTAssertFalse(intentError.message.contains(secretTitle))
            XCTAssertFalse(intentError.message.contains(secretSubtitle))
            XCTAssertFalse(intentError.message.contains(secretBody))
        } catch {
            XCTFail("Expected CaptureIntentError, got \(type(of: error)): \(error)")
        }

        XCTAssertEqual(capturedDiagnostics.count, 1)
        let logLine = capturedDiagnostics[0]
        XCTAssertTrue(logLine.contains("outcome=failed_init"), "Got: \(logLine)")
        XCTAssertTrue(logLine.contains("op=open_database"), "Got: \(logLine)")
        XCTAssertTrue(logLine.contains("sqlite=14/14"), "Got: \(logLine)")
        XCTAssertFalse(logLine.contains(secretApp))
        XCTAssertFalse(logLine.contains(secretTitle))
        XCTAssertFalse(logLine.contains(secretSubtitle))
        XCTAssertFalse(logLine.contains(secretBody))
        XCTAssertFalse(logLine.contains("unable to open database file"), "Raw error description must not enter os.Logger")
    }

    func testCaptureIntentDiagnosticsNeverEmitUserDataOrRawErrorText() throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)
        let secretApp = "SuperPrivateBankApp"
        let secretTitle = "Account Alert 8842"
        let secretSubtitle = "Wire Transfer 5510"
        let secretBody = "Balance $99,123.45"

        var diagnostics: [String] = []
        _ = try CaptureNotificationIntent.execute(
            app: secretApp,
            title: secretTitle,
            subtitle: secretSubtitle,
            body: secretBody,
            receivedAt: Date(timeIntervalSince1970: 1_766_200_000),
            serviceProvider: { service },
            diagnosticSink: { diagnostics.append($0) }
        )
        _ = try CaptureNotificationIntent.execute(
            app: "Mail",
            title: secretTitle,
            subtitle: secretSubtitle,
            body: secretBody,
            receivedAt: Date(timeIntervalSince1970: 1_766_200_010),
            serviceProvider: { service },
            diagnosticSink: { diagnostics.append($0) }
        )
        _ = try CaptureNotificationIntent.execute(
            app: nil,
            title: secretTitle,
            subtitle: nil,
            body: secretBody,
            receivedAt: Date(timeIntervalSince1970: 1_766_200_020),
            serviceProvider: { service },
            diagnosticSink: { diagnostics.append($0) }
        )

        XCTAssertEqual(diagnostics.count, 3)
        XCTAssertTrue(diagnostics[0].contains("outcome=skipped_unconfigured"), "Got: \(diagnostics[0])")
        XCTAssertTrue(diagnostics[1].contains("outcome=captured"), "Got: \(diagnostics[1])")
        XCTAssertTrue(diagnostics[2].contains("outcome=skipped_empty"), "Got: \(diagnostics[2])")

        for line in diagnostics {
            XCTAssertFalse(line.contains(secretApp), "Diagnostic log must never include app label: \(line)")
            XCTAssertFalse(line.contains("Mail"), "Diagnostic log must never include app label: \(line)")
            XCTAssertFalse(line.contains(secretTitle), "Diagnostic log must never include title: \(line)")
            XCTAssertFalse(line.contains(secretSubtitle), "Diagnostic log must never include subtitle: \(line)")
            XCTAssertFalse(line.contains(secretBody), "Diagnostic log must never include body: \(line)")
        }
    }

    func testIngestDoesNotWaitBehindBlockedMaintenanceQueue() throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)

        let maintenanceEntered = expectation(description: "Maintenance queue occupied")
        let releaseMaintenance = DispatchSemaphore(value: 0)
        let ingestCompleted = expectation(description: "Shortcuts ingest completed without waiting for maintenance queue")

        DispatchQueue.global(qos: .utility).async {
            service.performMaintenanceBarrierForTesting {
                maintenanceEntered.fulfill()
                _ = releaseMaintenance.wait(timeout: .now() + 5)
            }
        }

        wait(for: [maintenanceEntered], timeout: 2.0)

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let message = try CaptureNotificationIntent.execute(
                    app: "Mail",
                    title: "Urgent Ping",
                    subtitle: nil,
                    body: "Should not stall behind UI/maintenance queue",
                    receivedAt: Date(timeIntervalSince1970: 1_766_300_000),
                    service: service
                )
                XCTAssertTrue(message.contains("Captured Mail"))
                ingestCompleted.fulfill()
            } catch {
                XCTFail("Unexpected ingest error: \(error)")
            }
        }

        wait(for: [ingestCompleted], timeout: 1.5)
        releaseMaintenance.signal()
    }
}
