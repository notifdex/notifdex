import XCTest
@testable import NotifdexCore

final class HybridSyncTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("NotifdexHybridSyncTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    private func makeStore(named name: String) throws -> CaptureStore {
        try CaptureStore(path: tempDir.appendingPathComponent("\(name).db").path)
    }

    // MARK: - Opt-in & Revocation

    func testSyncStartsDisabledAndUnpairedDevicesCannotSync() async throws {
        let macStore = try makeStore(named: "mac")
        let transport = InMemorySyncTransport()
        let coordinator = HybridSyncCoordinator(store: macStore, transport: transport)

        XCTAssertFalse(try macStore.isSyncEnabled())
        let macID = try macStore.localSyncDeviceID()
        XCTAssertFalse(try macStore.canDeviceSync(macID))

        do {
            _ = try await coordinator.syncNow(localDeviceID: macID, at: 1_764_200_000)
            XCTFail("Expected unpaired device sync to throw")
        } catch {
            let pushed = await transport.allPushedBatches()
            XCTAssertTrue(pushed.isEmpty)
        }
    }

    func testRevokingDeviceStopsSyncWithoutLosingLocalEvidence() async throws {
        let macStore = try makeStore(named: "mac")
        let iosStore = try makeStore(named: "ios")
        let transport = InMemorySyncTransport()

        let macID = "mac-mini"
        let iosID = "iphone-17"
        try macStore.pairDevice(deviceID: macID, displayName: "Jared's Mac", platform: .mac, at: 100)
        try iosStore.pairDevice(deviceID: iosID, displayName: "Jared's iPhone", platform: .iphone, at: 100)

        _ = try iosStore.recordDirectObservation(
            sourceID: "\(iosID):ios_shortcuts",
            originDeviceID: iosID,
            appLabel: "X",
            title: "Notifidex",
            body: "before revoke",
            capturedAt: 200
        )

        let iosCoord = HybridSyncCoordinator(store: iosStore, transport: transport)
        let first = try await iosCoord.syncNow(localDeviceID: iosID, at: 205)
        XCTAssertEqual(first.pushedObservations, 1)

        // One-tap revoke on iPhone.
        try iosStore.revokeDevice(iosID, at: 210)
        XCTAssertFalse(try iosStore.canDeviceSync(iosID))

        // Local evidence must remain intact after revocation.
        XCTAssertEqual(try iosStore.observationCount(), 1)

        do {
            _ = try await iosCoord.syncNow(localDeviceID: iosID, at: 220)
            XCTFail("Expected revoked device to be rejected")
        } catch {
            let pushed = await transport.allPushedBatches()
            XCTAssertEqual(pushed.count, 1)
        }
    }

    // MARK: - Filtered Projection (HiddenNeverLeaksToCloudOrIPhone)

    func testHiddenAndRuleFilteredAlertsNeverLeakToIPhone() async throws {
        let macStore = try makeStore(named: "mac")
        let iosStore = try makeStore(named: "ios")
        let transport = InMemorySyncTransport()

        let macID = "mac-mini"
        let iosID = "iphone-17"
        try macStore.pairDevice(deviceID: macID, displayName: "Mac", platform: .mac, at: 100)
        try iosStore.pairDevice(deviceID: iosID, displayName: "iPhone", platform: .iphone, at: 100)

        let runID = try macStore.startRun(at: 100)
        try macStore.record(Observation(
            sourceID: "\(macID):notificationcenter",
            sourceEventID: "ev-visible",
            capturedAt: 110,
            description: "X, Alice, Need your review, from iPhone",
            title: "Alice",
            body: "Need your review"
        ), runID: runID)
        try macStore.record(Observation(
            sourceID: "\(macID):notificationcenter",
            sourceEventID: "ev-hidden-individual",
            capturedAt: 111,
            description: "X, Promo, Limited offer, from iPhone",
            title: "Promo",
            body: "Limited offer"
        ), runID: runID)
        try macStore.record(Observation(
            sourceID: "\(macID):notificationcenter",
            sourceEventID: "ev-hidden-rule",
            capturedAt: 112,
            description: "Gmail, Newsletter, Weekly digest, from iPhone",
            title: "Newsletter",
            body: "Weekly digest"
        ), runID: runID)

        let macRows = try macStore.inbox(InboxQuery())
        let promo = try XCTUnwrap(macRows.first(where: { $0.title == "Promo" }))
        try macStore.hideAlert(promo.id)
        _ = try macStore.addHideRule(InboxRuleMatch(app: "Gmail", field: .title, text: "Newsletter"))

        let macCoord = HybridSyncCoordinator(store: macStore, transport: transport)
        let iosCoord = HybridSyncCoordinator(store: iosStore, transport: transport)

        let macSync = try await macCoord.syncNow(localDeviceID: macID, at: 120)
        XCTAssertEqual(macSync.pushedObservations, 1, "Only the single non-hidden alert should be pushed.")

        let iosSync = try await iosCoord.syncNow(localDeviceID: iosID, at: 125)
        XCTAssertEqual(iosSync.applied.insertedObservations, 1)

        let iosInbox = try iosStore.inbox(InboxQuery())
        XCTAssertEqual(iosInbox.count, 1)
        XCTAssertEqual(iosInbox.first?.title, "Alice")
    }

    // MARK: - Bidirectional Workflow Round-Trip & Tombstones

    func testBidirectionalWorkflowEditsAndNotesRoundTripBetweenMacAndIPhone() async throws {
        let macStore = try makeStore(named: "mac")
        let iosStore = try makeStore(named: "ios")
        let transport = InMemorySyncTransport()

        let macID = "mac-mini"
        let iosID = "iphone-17"
        try macStore.pairDevice(deviceID: macID, displayName: "Mac", platform: .mac, at: 100)
        try iosStore.pairDevice(deviceID: iosID, displayName: "iPhone", platform: .iphone, at: 100)

        // Mac captures alert and pushes.
        let runID = try macStore.startRun(at: 100)
        try macStore.record(Observation(
            sourceID: "\(macID):notificationcenter",
            sourceEventID: "ev-1",
            capturedAt: 200,
            description: "Gmail, Sam, Contract draft ready, from iPhone",
            title: "Sam",
            body: "Contract draft ready"
        ), runID: runID)

        let macCoord = HybridSyncCoordinator(store: macStore, transport: transport)
        let iosCoord = HybridSyncCoordinator(store: iosStore, transport: transport)

        _ = try await macCoord.syncNow(localDeviceID: macID, at: 205)
        _ = try await iosCoord.syncNow(localDeviceID: iosID, at: 210)

        // On iPhone: flag, save, schedule follow-up, create Person + Note, and add Personal Note.
        let iosEntry = try XCTUnwrap(try iosStore.inbox(InboxQuery()).first)
        try iosStore.setRead(iosEntry.id, read: true)
        try iosStore.setFlag(iosEntry.id, flagged: true)
        try iosStore.setSaved(iosEntry.id, saved: true)
        try iosStore.schedule(iosEntry.id, dueAt: 500)
        let personID = try iosStore.createPerson(name: "Sam Rivera", linking: iosEntry.id)
        _ = try iosStore.addPersonNote(person: personID, title: "Contract", body: "Send redlines tomorrow", at: 220)
        let noteID = try iosStore.savePersonalNote(folderID: nil, title: "Mobile Idea", body: "Follow up on Q4", at: 225)
        try iosStore.bumpWorkflowVersion(for: iosEntry.id, originDeviceID: iosID, at: 230)

        // Push from iPhone, pull on Mac.
        _ = try await iosCoord.syncNow(localDeviceID: iosID, at: 235)
        _ = try await macCoord.syncNow(localDeviceID: macID, at: 240)

        let macEntry = try XCTUnwrap(try macStore.inbox(InboxQuery()).first)
        XCTAssertTrue(macEntry.isRead)
        XCTAssertTrue(macEntry.isFlagged)
        XCTAssertTrue(macEntry.saved)
        XCTAssertEqual(macEntry.dueAt, 500)
        XCTAssertEqual(macEntry.personName, "Sam Rivera")
        XCTAssertEqual(try macStore.personNotes(for: personID).first?.body, "Send redlines tomorrow")
        XCTAssertEqual(try macStore.personalNotes().count, 1)

        // Delete personal note on Mac with tombstone; stale iPhone replay must not resurrect it.
        try macStore.deletePersonalNote(noteID)
        try macStore.recordSyncTombstone(entityType: "personal_note", entityID: noteID, at: 250)
        _ = try await macCoord.syncNow(localDeviceID: macID, at: 255)
        _ = try await iosCoord.syncNow(localDeviceID: iosID, at: 260)

        XCTAssertTrue(try iosStore.personalNotes().isEmpty)
        XCTAssertTrue(try macStore.personalNotes().isEmpty)
    }

    // MARK: - Hybrid Provenance Collapsing & Direct iOS Capture

    func testHybridInboxCollapsesDuplicateMacAndIPhoneCapturesWhilePreservingProvenance() async throws {
        let macStore = try makeStore(named: "mac")
        let iosStore = try makeStore(named: "ios")
        let transport = InMemorySyncTransport()

        let macID = "mac-mini"
        let iosID = "iphone-17"
        try macStore.pairDevice(deviceID: macID, displayName: "Mac", platform: .mac, at: 100)
        try iosStore.pairDevice(deviceID: iosID, displayName: "iPhone", platform: .iphone, at: 100)

        // Both Mac AX and iPhone Shortcuts capture the same X alert 4 seconds apart.
        let runID = try macStore.startRun(at: 100)
        try macStore.record(Observation(
            sourceID: "\(macID):notificationcenter",
            sourceEventID: "mac-ax-1",
            capturedAt: 1_000,
            description: "X, Notifidex, test123, from iPhone",
            title: "Notifidex",
            body: "test123"
        ), runID: runID)

        let direct = try iosStore.recordDirectObservation(
            sourceID: "\(iosID):ios_shortcuts",
            originDeviceID: iosID,
            appLabel: "X",
            title: "Notifidex",
            body: "test123",
            capturedAt: 1_004
        )
        XCTAssertTrue(direct.inserted)

        // Rapid retry 15s later across minute boundary deduplicates cleanly.
        let retry = try iosStore.recordDirectObservation(
            sourceID: "\(iosID):ios_shortcuts",
            originDeviceID: iosID,
            appLabel: "X",
            title: "Notifidex",
            body: "test123",
            capturedAt: 1_019
        )
        XCTAssertFalse(retry.inserted)
        XCTAssertEqual(retry.syncUUID, direct.syncUUID)

        // Sync both ways.
        let macCoord = HybridSyncCoordinator(store: macStore, transport: transport)
        let iosCoord = HybridSyncCoordinator(store: iosStore, transport: transport)
        _ = try await macCoord.syncNow(localDeviceID: macID, at: 1_030)
        _ = try await iosCoord.syncNow(localDeviceID: iosID, at: 1_035)
        _ = try await macCoord.syncNow(localDeviceID: macID, at: 1_040)

        // Raw evidence from both devices is preserved in SQLite.
        XCTAssertEqual(try iosStore.observationCount(), 2)
        XCTAssertEqual(try macStore.observationCount(), 2)

        // Hybrid projection collapses them into ONE clean Inbox item with dual provenance.
        let entries = try iosStore.inbox(InboxQuery())
        let prov = try iosStore.provenanceByObservationID()
        let collapsed = HybridInboxProjection.collapse(entries, provenanceByID: prov)

        XCTAssertEqual(collapsed.count, 1)
        XCTAssertEqual(collapsed[0].observationIDs.count, 2)
        XCTAssertTrue(collapsed[0].provenanceBadges.contains("iPhone"))
        XCTAssertTrue(collapsed[0].provenanceBadges.contains("iPhone via Mac"))
    }

    // MARK: - Dirty-Digest Push Skipping, Transient Failure Retry & Entitlement Safety

    func testUnchangedExportSkipsRedundantPushAndRetriesAfterFailure() async throws {
        let iosStore = try makeStore(named: "ios-retry")
        let iosID = "iphone-17"
        try iosStore.pairDevice(deviceID: iosID, displayName: "iPhone", platform: .iphone, at: 100)

        let obs = try iosStore.recordDirectObservation(
            sourceID: "\(iosID):ios_shortcuts",
            originDeviceID: iosID,
            appLabel: "X",
            title: "Notifidex",
            body: "digest check",
            capturedAt: 200
        )

        let transport = FaultInjectingSyncTransport()
        let coordinator = HybridSyncCoordinator(store: iosStore, transport: transport)

        // First sync pushes the batch.
        let r1 = try await coordinator.syncNow(localDeviceID: iosID, at: 210)
        XCTAssertEqual(r1.pushedObservations, 1)
        let c1 = await transport.pushCount()
        XCTAssertEqual(c1, 1)

        // Second sync with zero local changes skips redundant push.
        let r2 = try await coordinator.syncNow(localDeviceID: iosID, at: 220)
        XCTAssertEqual(r2.pushedObservations, 0)
        let c2 = await transport.pushCount()
        XCTAssertEqual(c2, 1)

        // Local workflow edit marks state dirty; injected push failure must NOT clear dirty digest.
        try iosStore.setFlag(obs.observationID, flagged: true)
        try iosStore.bumpWorkflowVersion(for: obs.observationID, originDeviceID: iosID, at: 230)
        await transport.setFailNextPush(true)

        do {
            _ = try await coordinator.syncNow(localDeviceID: iosID, at: 235)
            XCTFail("Expected injected CloudKit push failure to throw")
        } catch {
            let cFail = await transport.pushCount()
            XCTAssertEqual(cFail, 1)
        }

        // Next sync retries and succeeds.
        let r3 = try await coordinator.syncNow(localDeviceID: iosID, at: 240)
        XCTAssertEqual(r3.pushedObservations, 1)
        let c3 = await transport.pushCount()
        XCTAssertEqual(c3, 2)
    }

    // MARK: - macOS Forwarding Outage Resilience & Health Detection

    func testMacForwardingHealthDetectsOutageWhileIgnoringNativeAppsAndClearsOnRecovery() async throws {
        let macStore = try makeStore(named: "mac-fwd-health")
        let iosStore = try makeStore(named: "ios-fwd-health")
        let transport = InMemorySyncTransport()

        let macID = "mac-mini"
        let iosID = "iphone-17"

        // Unpaired Mac must never false-alarm.
        let unpairedReport = try macStore.macForwardingHealth(
            localDeviceID: macID,
            enabledApps: ["Gmail", "X", "WeChat"],
            now: 1_000
        )
        XCTAssertEqual(unpairedReport.status, .inactive)
        XCTAssertTrue(unpairedReport.affectedApps.isEmpty)

        try macStore.pairDevice(deviceID: macID, displayName: "Mac", platform: .mac, at: 100)
        try iosStore.pairDevice(deviceID: iosID, displayName: "iPhone", platform: .iphone, at: 100)

        // Paired with no recent iOS alerts is inactive (no false alarm).
        let emptyReport = try macStore.macForwardingHealth(
            localDeviceID: macID,
            enabledApps: ["Gmail", "X", "WeChat"],
            now: 1_000
        )
        XCTAssertEqual(emptyReport.status, .inactive)

        // Simulate macOS -10814 remote-placeholder outage:
        // Native Mac WeChat still arrives locally on Mac, while forwarded Gmail & X are dropped on Mac
        // and captured only by iPhone Shortcuts.
        let runID = try macStore.startRun(at: 100)
        try macStore.record(Observation(
            sourceID: "\(macID):notificationcenter",
            sourceEventID: "mac-wechat-1",
            capturedAt: 1_000,
            description: "WeChat, Lin, Dinner at 7?",
            title: "Lin",
            body: "Dinner at 7?"
        ), runID: runID)

        _ = try iosStore.recordDirectObservation(
            sourceID: "\(iosID):ios_shortcuts",
            originDeviceID: iosID,
            appLabel: "WeChat",
            title: "Lin",
            body: "Dinner at 7?",
            capturedAt: 1_001
        )
        _ = try iosStore.recordDirectObservation(
            sourceID: "\(iosID):ios_shortcuts",
            originDeviceID: iosID,
            appLabel: "Gmail",
            title: "Alex",
            body: "Invoice attached",
            capturedAt: 1_010
        )
        _ = try iosStore.recordDirectObservation(
            sourceID: "\(iosID):ios_shortcuts",
            originDeviceID: iosID,
            appLabel: "X",
            title: "Sam",
            body: "Mentioned you",
            capturedAt: 1_020
        )

        let iosCoord = HybridSyncCoordinator(store: iosStore, transport: transport)
        let macCoord = HybridSyncCoordinator(store: macStore, transport: transport)
        _ = try await iosCoord.syncNow(localDeviceID: iosID, at: 1_030)
        _ = try await macCoord.syncNow(localDeviceID: macID, at: 1_035)

        // Hybrid sync preserved Gmail & X on Mac despite macOS dropping forwarded alerts.
        let macInbox = try macStore.inbox(InboxQuery())
        XCTAssertTrue(macInbox.contains(where: { $0.app == "Gmail" && $0.title == "Alex" }))
        XCTAssertTrue(macInbox.contains(where: { $0.app == "X" && $0.title == "Sam" }))

        // Health analyzer flags Gmail and X as degraded, while WeChat (captured natively on Mac) is NOT flagged.
        let degraded = try macStore.macForwardingHealth(
            localDeviceID: macID,
            enabledApps: ["WeChat", "Gmail", "X"],
            now: 1_050
        )
        XCTAssertEqual(degraded.status, .degraded)
        XCTAssertEqual(degraded.affectedApps, ["Gmail", "X"])
        XCTAssertEqual(degraded.iosOnlyAlertCount, 2)
        XCTAssertTrue(degraded.remediationHint?.contains("Allow notifications from iPhone") == true)

        // Recovery: after offloading/updating Gmail & X, macOS captures forwarded alerts again.
        try macStore.record(Observation(
            sourceID: "\(macID):notificationcenter",
            sourceEventID: "mac-gmail-recovered",
            capturedAt: 1_100,
            description: "Gmail, Alex, Invoice attached, from iPhone",
            title: "Alex",
            body: "Invoice attached"
        ), runID: runID)
        try macStore.record(Observation(
            sourceID: "\(macID):notificationcenter",
            sourceEventID: "mac-x-recovered",
            capturedAt: 1_105,
            description: "X, Sam, Mentioned you, from iPhone",
            title: "Sam",
            body: "Mentioned you"
        ), runID: runID)

        let recovered = try macStore.macForwardingHealth(
            localDeviceID: macID,
            enabledApps: ["WeChat", "Gmail", "X"],
            now: 1_120
        )
        XCTAssertEqual(recovered.status, .healthy)
        XCTAssertTrue(recovered.affectedApps.isEmpty)
        XCTAssertEqual(recovered.macForwardedAlertCount, 2)

        // Dual-captured recovered alerts collapse cleanly without losing either provenance badge.
        let recoveredInbox = try macStore.inbox(InboxQuery())
        let prov = try macStore.provenanceByObservationID()
        let collapsed = HybridInboxProjection.collapse(recoveredInbox, provenanceByID: prov)
        XCTAssertEqual(collapsed.count, 3)
        let gmailItem = try XCTUnwrap(collapsed.first(where: { $0.primary.app == "Gmail" }))
        XCTAssertEqual(gmailItem.observationIDs.count, 2)
        XCTAssertTrue(gmailItem.provenanceBadges.contains("iPhone"))
        XCTAssertTrue(gmailItem.provenanceBadges.contains("iPhone via Mac"))
    }

    // MARK: - Automatic Bidirectional Sync (mirrors spec/AutoSync.tla)

    func testAutoSyncStateMachineEnforcesSingleFlightCoalescingBackoffAndRevocation() {
        var machine = AutoSyncStateMachine(
            debounceSeconds: 2.0,
            baseBackoffSeconds: 10.0,
            maxBackoffSeconds: 40.0,
            maxFailureStreak: 3
        )

        // Unpaired device never schedules auto-sync.
        XCTAssertEqual(machine.phase, .idle)
        XCTAssertEqual(machine.handleTrigger(.localCapture), .none)
        XCTAssertEqual(machine.phase, .idle)

        // Pairing with auto-sync enabled schedules an initial debounced sync.
        XCTAssertEqual(machine.setPaired(true), .scheduleAfter(2.0))
        XCTAssertEqual(machine.phase, .debouncing)

        // Burst triggers while debouncing coalesce without launching multiple runs.
        XCTAssertEqual(machine.handleTrigger(.localCapture), .none)
        XCTAssertEqual(machine.handleTrigger(.localEdit), .none)

        // Begin single-flight run; mid-sync trigger sets pendingTrigger instead of overlapping.
        XCTAssertTrue(machine.beginScheduledRun())
        XCTAssertEqual(machine.phase, .running)
        XCTAssertFalse(machine.beginScheduledRun())
        XCTAssertEqual(machine.handleTrigger(.localEdit), .none)
        XCTAssertTrue(machine.pendingTrigger)

        // Completing mid-sync run transitions to follow-up debounce (never drops mid-sync edit).
        XCTAssertEqual(machine.finishSuccess(), .scheduleAfter(2.0))
        XCTAssertEqual(machine.phase, .debouncing)
        XCTAssertEqual(machine.failureStreak, 0)

        // Transient failures apply bounded exponential backoff (10s -> 20s -> 40s -> 40s).
        XCTAssertTrue(machine.beginScheduledRun())
        XCTAssertEqual(machine.finishFailure(), .scheduleAfter(10.0))
        XCTAssertEqual(machine.phase, .backoff)
        XCTAssertEqual(machine.failureStreak, 1)

        XCTAssertTrue(machine.beginScheduledRun())
        XCTAssertEqual(machine.finishFailure(), .scheduleAfter(20.0))
        XCTAssertEqual(machine.failureStreak, 2)

        XCTAssertTrue(machine.beginScheduledRun())
        XCTAssertEqual(machine.finishFailure(), .scheduleAfter(40.0))
        XCTAssertEqual(machine.failureStreak, 3)

        XCTAssertTrue(machine.beginScheduledRun())
        XCTAssertEqual(machine.finishFailure(), .scheduleAfter(40.0))
        XCTAssertEqual(machine.failureStreak, 3)

        // Disabling auto-sync disarms backoff timer, but explicit manual sync still runs.
        machine.setAutoEnabled(false)
        XCTAssertEqual(machine.phase, .idle)
        XCTAssertEqual(machine.handleTrigger(.periodic), .none)
        XCTAssertEqual(machine.handleTrigger(.manual), .runImmediately)
        XCTAssertEqual(machine.phase, .running)
        XCTAssertEqual(machine.finishSuccess(), .none)
        XCTAssertEqual(machine.failureStreak, 0)

        // Revoking immediately disarms scheduled work.
        machine.setAutoEnabled(true)
        XCTAssertEqual(machine.phase, .debouncing)
        machine.setPaired(false)
        XCTAssertEqual(machine.phase, .idle)
        XCTAssertFalse(machine.pendingTrigger)
    }

    func testAutoSyncEngineBidirectionalCoalescedSyncAndLiveUpdateCallback() async throws {
        let macStore = try makeStore(named: "mac-auto")
        let iosStore = try makeStore(named: "ios-auto")
        let transport = InMemorySyncTransport()

        let macID = "mac-mini"
        let iosID = "iphone-17"
        try macStore.pairDevice(deviceID: macID, displayName: "Mac", platform: .mac, at: 100)
        try iosStore.pairDevice(deviceID: iosID, displayName: "iPhone", platform: .iphone, at: 100)

        XCTAssertTrue(try macStore.isAutoSyncEnabled())
        try macStore.setAutoSyncEnabled(false)
        XCTAssertFalse(try macStore.isAutoSyncEnabled())
        try macStore.setAutoSyncEnabled(true)
        XCTAssertTrue(try macStore.isAutoSyncEnabled())

        final class SyncCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var total = 0
            private var fulfilled = false

            func add(_ delta: Int, target: Int, fulfill: () -> Void) {
                lock.lock()
                total += delta
                let shouldFulfill = !fulfilled && total >= target
                if shouldFulfill { fulfilled = true }
                lock.unlock()
                if shouldFulfill { fulfill() }
            }
        }

        let iosPushedExpectation = expectation(description: "iPhone auto-sync pushes all 3 alerts")
        let appliedExpectation = expectation(description: "Mac auto-sync pulls remote iPhone alert")
        let iosPushCounter = SyncCounter()
        let macApplyCounter = SyncCounter()
        let iosCoordinator = HybridSyncCoordinator(store: iosStore, transport: transport)
        let macCoordinator = HybridSyncCoordinator(store: macStore, transport: transport)

        let iosEngine = AutoSyncEngine(
            debounceSeconds: 0.02,
            baseBackoffSeconds: 0.05,
            maxBackoffSeconds: 0.2,
            syncAction: { try await iosCoordinator.syncNow(localDeviceID: iosID, at: 200) },
            onSyncCompleted: { result in
                iosPushCounter.add(result.pushedObservations, target: 3) {
                    iosPushedExpectation.fulfill()
                }
            }
        )
        let macEngine = AutoSyncEngine(
            debounceSeconds: 0.02,
            baseBackoffSeconds: 0.05,
            maxBackoffSeconds: 0.2,
            syncAction: { try await macCoordinator.syncNow(localDeviceID: macID, at: 210) },
            onSyncCompleted: { result in
                macApplyCounter.add(result.applied.insertedObservations, target: 3) {
                    appliedExpectation.fulfill()
                }
            }
        )

        await iosEngine.configure(paired: true, autoEnabled: true)

        // Burst 3 captures on iPhone; debounced auto-sync should push them cleanly.
        for i in 1...3 {
            _ = try iosStore.recordDirectObservation(
                sourceID: "\(iosID):ios_shortcuts",
                originDeviceID: iosID,
                appLabel: "Gmail",
                title: "Sender \(i)",
                body: "Body \(i)",
                capturedAt: Double(150 + i)
            )
            await iosEngine.trigger(.localCapture)
        }

        // Wait deterministically for iPhone auto-push to finish, then configure and pull on Mac.
        await fulfillment(of: [iosPushedExpectation], timeout: 5.0)
        await macEngine.configure(paired: true, autoEnabled: true)
        await macEngine.trigger(.foreground)
        await fulfillment(of: [appliedExpectation], timeout: 5.0)

        let macInbox = try macStore.inbox(InboxQuery())
        XCTAssertEqual(macInbox.count, 3)

        await iosEngine.stop()
        await macEngine.stop()
    }

    func testConcurrentDirectCapturesAndSyncTransactionsSerializeWithoutNestedTransactionError() async throws {
        let iosStore = try makeStore(named: "ios-concurrent")
        let transport = InMemorySyncTransport()
        let iosID = "iphone-17"
        try iosStore.pairDevice(deviceID: iosID, displayName: "iPhone", platform: .iphone, at: 100)
        let iosCoordinator = HybridSyncCoordinator(store: iosStore, transport: transport)

        // Drive concurrent writes (recordDirectObservation) and sync transactions (syncNow)
        // against the same CaptureStore instance to ensure SQLite transactions serialize
        // rather than failing with "cannot start a transaction within a transaction".
        let captureCount = 30
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                for i in 1...captureCount {
                    _ = try iosStore.recordDirectObservation(
                        sourceID: "\(iosID):ios_shortcuts",
                        originDeviceID: iosID,
                        appLabel: "Gmail",
                        title: "Concurrent Sender \(i)",
                        body: "Concurrent Body \(i)",
                        capturedAt: Double(300 + i)
                    )
                }
            }
            group.addTask {
                for i in 1...captureCount {
                    _ = try await iosCoordinator.syncNow(localDeviceID: iosID, at: Double(400 + i))
                }
            }
            try await group.waitForAll()
        }

        let finalCount = try iosStore.observationCount()
        XCTAssertEqual(finalCount, captureCount)
    }

    func testWorkflowUnflagOnMacOverridesOlderFlagOnIPhoneViaAutoVersionBump() async throws {
        let macStore = try makeStore(named: "mac-unflag")
        let iosStore = try makeStore(named: "ios-unflag")
        let transport = InMemorySyncTransport()

        let macID = "mac-mini"
        let iosID = "iphone-17"
        try macStore.pairDevice(deviceID: macID, displayName: "Mac", platform: .mac, at: 100)
        try iosStore.pairDevice(deviceID: iosID, displayName: "iPhone", platform: .iphone, at: 100)

        let runID = try macStore.startRun(at: 100)
        try macStore.record(Observation(
            sourceID: "\(macID):notificationcenter",
            sourceEventID: "ev-flag-toggle",
            capturedAt: 200,
            description: "X, Casey, Ping, from iPhone",
            title: "Casey",
            body: "Ping"
        ), runID: runID)

        let macCoord = HybridSyncCoordinator(store: macStore, transport: transport)
        let iosCoord = HybridSyncCoordinator(store: iosStore, transport: transport)

        _ = try await macCoord.syncNow(localDeviceID: macID, at: 205)
        _ = try await iosCoord.syncNow(localDeviceID: iosID, at: 210)

        // Flag on iPhone without manually calling bumpWorkflowVersion.
        let iosEntry = try XCTUnwrap(try iosStore.inbox(InboxQuery()).first)
        try iosStore.setFlag(iosEntry.id, flagged: true)
        _ = try await iosCoord.syncNow(localDeviceID: iosID, at: 220)
        _ = try await macCoord.syncNow(localDeviceID: macID, at: 225)

        let macFlagged = try XCTUnwrap(try macStore.inbox(InboxQuery()).first)
        XCTAssertTrue(macFlagged.isFlagged)

        // Now unflag on Mac without manually calling bumpWorkflowVersion; must sync back to iPhone as false.
        try macStore.setFlag(macFlagged.id, flagged: false)
        _ = try await macCoord.syncNow(localDeviceID: macID, at: 230)
        _ = try await iosCoord.syncNow(localDeviceID: iosID, at: 235)

        let iosAfter = try XCTUnwrap(try iosStore.inbox(InboxQuery()).first)
        XCTAssertFalse(iosAfter.isFlagged, "Unflagging on Mac must monotonically override older flag on iPhone")
    }

    // MARK: - Cross-Device Dual Capture Collapse & Twin Triage Coherence

    func testHybridCollapsePreservesIdenticalSameDeviceDMsWhileCollapsingCrossDeviceTwins() async throws {
        let macStore = try makeStore(named: "mac-collapse-same-source")
        let iosStore = try makeStore(named: "ios-collapse-same-source")
        let transport = InMemorySyncTransport()

        let macID = "mac-mini"
        let iosID = "iphone-17"
        try macStore.pairDevice(deviceID: macID, displayName: "Mac", platform: .mac, at: 100)
        try iosStore.pairDevice(deviceID: iosID, displayName: "iPhone", platform: .iphone, at: 100)

        // Two distinct identical "ok" DMs on the SAME Mac source 10s apart MUST NOT be collapsed.
        let runID = try macStore.startRun(at: 100)
        try macStore.record(Observation(
            sourceID: "\(macID):notificationcenter",
            sourceEventID: "mac-dm-1",
            capturedAt: 1_000,
            description: "Messages, Maya, ok",
            title: "Maya",
            body: "ok"
        ), runID: runID)
        try macStore.record(Observation(
            sourceID: "\(macID):notificationcenter",
            sourceEventID: "mac-dm-2",
            capturedAt: 1_010,
            description: "Messages, Maya, ok",
            title: "Maya",
            body: "ok"
        ), runID: runID)

        // One Gmail alert captured by BOTH Mac AX and iPhone Shortcuts 3s apart MUST collapse into 1 item.
        try macStore.record(Observation(
            sourceID: "\(macID):notificationcenter",
            sourceEventID: "mac-gmail-1",
            capturedAt: 1_050,
            description: "Gmail, Jordan, Proposal ready, from iPhone",
            title: "Jordan",
            body: "Proposal ready"
        ), runID: runID)
        _ = try iosStore.recordDirectObservation(
            sourceID: "\(iosID):ios_shortcuts",
            originDeviceID: iosID,
            appLabel: "Gmail",
            title: "Jordan",
            body: "Proposal ready",
            capturedAt: 1_053
        )

        let iosCoord = HybridSyncCoordinator(store: iosStore, transport: transport)
        let macCoord = HybridSyncCoordinator(store: macStore, transport: transport)
        _ = try await iosCoord.syncNow(localDeviceID: iosID, at: 1_060)
        _ = try await macCoord.syncNow(localDeviceID: macID, at: 1_065)

        let entries = try macStore.inbox(InboxQuery())
        let prov = try macStore.provenanceByObservationID()
        let collapsed = HybridInboxProjection.collapse(entries, provenanceByID: prov)

        // 2 distinct same-device Messages DMs + 1 collapsed dual-capture Gmail alert = 3 items.
        XCTAssertEqual(collapsed.count, 3)
        let messagesItems = collapsed.filter { $0.primary.app == "Messages" }
        XCTAssertEqual(messagesItems.count, 2, "Identical DMs from the same device must stay separate")
        let gmailItems = collapsed.filter { $0.primary.app == "Gmail" }
        XCTAssertEqual(gmailItems.count, 1, "Same alert captured on Mac and iPhone must collapse into 1 row")
        XCTAssertEqual(gmailItems[0].observationIDs.count, 2)
    }

    func testDualCapturedTriageAndHidePropagateAcrossCrossDeviceTwins() async throws {
        let macStore = try makeStore(named: "mac-twin-triage")
        let iosStore = try makeStore(named: "ios-twin-triage")
        let transport = InMemorySyncTransport()

        let macID = "mac-mini"
        let iosID = "iphone-17"
        try macStore.pairDevice(deviceID: macID, displayName: "Mac", platform: .mac, at: 100)
        try iosStore.pairDevice(deviceID: iosID, displayName: "iPhone", platform: .iphone, at: 100)

        // Both Mac and iPhone capture the same Gmail alert independently.
        let runID = try macStore.startRun(at: 100)
        try macStore.record(Observation(
            sourceID: "\(macID):notificationcenter",
            sourceEventID: "mac-gmail-twin",
            capturedAt: 2_000,
            description: "Gmail, Taylor, Contract signed, from iPhone",
            title: "Taylor",
            body: "Contract signed"
        ), runID: runID)
        let iosCaptured = try iosStore.recordDirectObservation(
            sourceID: "\(iosID):ios_shortcuts",
            originDeviceID: iosID,
            appLabel: "Gmail",
            title: "Taylor",
            body: "Contract signed",
            capturedAt: 2_002
        )

        // User flags & marks read on iPhone BEFORE syncing to Mac.
        try iosStore.setFlag(iosCaptured.observationID, flagged: true)
        try iosStore.setRead(iosCaptured.observationID, read: true)

        let iosCoord = HybridSyncCoordinator(store: iosStore, transport: transport)
        let macCoord = HybridSyncCoordinator(store: macStore, transport: transport)
        _ = try await iosCoord.syncNow(localDeviceID: iosID, at: 2_010)
        _ = try await macCoord.syncNow(localDeviceID: macID, at: 2_015)

        // On Mac: both raw observations exist, AND both twins must now be flagged & read.
        let macEntries = try macStore.inbox(InboxQuery())
        XCTAssertEqual(macEntries.count, 2)
        XCTAssertTrue(macEntries.allSatisfy { $0.isFlagged }, "Flagged state from iPhone twin must propagate to Mac local twin")
        XCTAssertTrue(macEntries.allSatisfy { $0.isRead }, "Read state from iPhone twin must propagate to Mac local twin")

        // Collapsed Mac inbox shows 1 flagged, read item.
        let collapsedFlagged = HybridInboxProjection.collapse(
            try macStore.inbox(InboxQuery(scope: .flagged(app: nil))),
            provenanceByID: try macStore.provenanceByObservationID()
        )
        XCTAssertEqual(collapsedFlagged.count, 1)

        // Unflagging the collapsed item on Mac propagates to both twins and syncs back to iPhone.
        try macStore.setFlag(collapsedFlagged[0].primary.id, flagged: false)
        let macAfterUnflag = try macStore.inbox(InboxQuery())
        XCTAssertTrue(macAfterUnflag.allSatisfy { !$0.isFlagged })

        _ = try await macCoord.syncNow(localDeviceID: macID, at: 2_020)
        _ = try await iosCoord.syncNow(localDeviceID: iosID, at: 2_025)
        let iosAfterUnflag = try iosStore.inbox(InboxQuery())
        XCTAssertTrue(iosAfterUnflag.allSatisfy { !$0.isFlagged })

        // Hiding the collapsed item on Mac hides BOTH twins (no ghost duplicate reappears) and restore brings both back.
        try macStore.hideAlert(collapsedFlagged[0].primary.id)
        XCTAssertTrue(try macStore.inbox(InboxQuery()).isEmpty, "Hiding a dual-captured alert must hide both twins")
        try macStore.restoreAlert(collapsedFlagged[0].primary.id)
        XCTAssertEqual(try macStore.inbox(InboxQuery()).count, 2, "Restoring must bring both twins back")
    }

    #if canImport(CloudKit)
    func testCloudKitRemoteNotificationClassifierIdentifiesNotifdexSubscription() {
        let matchingPayload: [AnyHashable: Any] = [
            "aps": ["content-available": 1],
            "ck": [
                "cid": CloudKitSyncTransport.defaultContainerIdentifier,
                "met": ["sid": CloudKitSyncTransport.databaseSubscriptionID]
            ]
        ]
        let unrelatedPayload: [AnyHashable: Any] = [
            "aps": ["alert": "Hello"]
        ]
        XCTAssertTrue(CloudKitSyncTransport.isSyncRemoteNotification(matchingPayload))
        XCTAssertFalse(CloudKitSyncTransport.isSyncRemoteNotification(unrelatedPayload))
    }

    func testCloudKitTransportGuardsMissingEntitlementWithoutCrashing() async throws {
        let transport = CloudKitSyncTransport()
        XCTAssertFalse(transport.hasCloudKitEntitlement())
        do {
            _ = try await transport.pull(since: nil)
            XCTFail("Expected clean StoreError when CloudKit entitlement is absent")
        } catch let err as StoreError {
            XCTAssertTrue(err.description.lowercased().contains("icloud") || err.description.lowercased().contains("entitlement"),
                          "Unexpected error message: \(err.description)")
        }
    }

    func testCloudKitMobileEntitlementHandlesAppStoreBuildsWithoutMobileProvision() {
        let container = CloudKitSyncTransport.defaultContainerIdentifier

        // Dev / Ad-Hoc / TestFlight builds include embedded.mobileprovision and must match the container ID.
        XCTAssertTrue(
            CloudKitSyncTransport.evaluateMobileEntitlement(
                containerIdentifier: container,
                mobileProvisionASCII: "<string>\(container)</string>",
                isSimulator: false,
                hasUbiquityIdentityToken: false
            )
        )
        XCTAssertFalse(
            CloudKitSyncTransport.evaluateMobileEntitlement(
                containerIdentifier: container,
                mobileProvisionASCII: "<string>iCloud.com.example.other</string>",
                isSimulator: false,
                hasUbiquityIdentityToken: true
            )
        )

        // App Store builds strip embedded.mobileprovision; on physical iOS/watchOS devices,
        // CloudKit must remain enabled even when ubiquityIdentityToken is nil (always nil on watchOS,
        // or when iCloud Drive is disabled on iOS).
        XCTAssertTrue(
            CloudKitSyncTransport.evaluateMobileEntitlement(
                containerIdentifier: container,
                mobileProvisionASCII: nil,
                isSimulator: false,
                hasUbiquityIdentityToken: false
            )
        )

        // Simulators have no embedded.mobileprovision and keep the ubiquity token fallback.
        XCTAssertFalse(
            CloudKitSyncTransport.evaluateMobileEntitlement(
                containerIdentifier: container,
                mobileProvisionASCII: nil,
                isSimulator: true,
                hasUbiquityIdentityToken: false
            )
        )
        XCTAssertTrue(
            CloudKitSyncTransport.evaluateMobileEntitlement(
                containerIdentifier: container,
                mobileProvisionASCII: nil,
                isSimulator: true,
                hasUbiquityIdentityToken: true
            )
        )
    }

    /// Exhaustive BFS model-based test driving the actual Swift production reducer (`WatchSyncState`)
    /// and entitlement gate (`CloudKitSyncTransport.evaluateMobileEntitlement`) across all reachable
    /// states of `spec/MobileCloudKitSync.tla`, asserting every TLA+ invariant directly on Swift code.
    func testMobileCloudKitSyncSwiftStateMachineMatchesTLASpecInvariants() {
        enum Platform: CaseIterable { case ios, watchos }
        enum BuildChannel: CaseIterable { case devEntitled, devUnentitled, appStore, simulator }
        enum PhaseTag: Hashable { case idle, syncing, synced, localPreview, failed }

        struct StateKey: Hashable {
            let platform: Platform
            let channel: BuildChannel
            let ubiquityToken: Bool
            let iCloudAccountAvailable: Bool
            let phase: PhaseTag
            let hasSyncedOnce: Bool
        }

        let container = CloudKitSyncTransport.defaultContainerIdentifier
        let fixedDate = Date(timeIntervalSince1970: 1_760_000_000)

        func isEntitled(_ channel: BuildChannel, ubiquity: Bool) -> Bool {
            switch channel {
            case .devEntitled:
                return CloudKitSyncTransport.evaluateMobileEntitlement(
                    containerIdentifier: container,
                    mobileProvisionASCII: "<string>\(container)</string>",
                    isSimulator: false,
                    hasUbiquityIdentityToken: ubiquity
                )
            case .devUnentitled:
                return CloudKitSyncTransport.evaluateMobileEntitlement(
                    containerIdentifier: container,
                    mobileProvisionASCII: "<string>iCloud.com.example.other</string>",
                    isSimulator: false,
                    hasUbiquityIdentityToken: ubiquity
                )
            case .appStore:
                return CloudKitSyncTransport.evaluateMobileEntitlement(
                    containerIdentifier: container,
                    mobileProvisionASCII: nil,
                    isSimulator: false,
                    hasUbiquityIdentityToken: ubiquity
                )
            case .simulator:
                return CloudKitSyncTransport.evaluateMobileEntitlement(
                    containerIdentifier: container,
                    mobileProvisionASCII: nil,
                    isSimulator: true,
                    hasUbiquityIdentityToken: ubiquity
                )
            }
        }

        func phaseTag(_ phase: WatchSyncPhase) -> PhaseTag {
            switch phase {
            case .idle: return .idle
            case .syncing: return .syncing
            case .synced: return .synced
            case .localPreview: return .localPreview
            case .failed: return .failed
            }
        }

        var queue: [(StateKey, WatchSyncState)] = []
        var visited: Set<StateKey> = []

        for platform in Platform.allCases {
            let ubiquityChoices: [Bool] = platform == .watchos ? [false] : [false, true]
            for channel in BuildChannel.allCases {
                for ubiquity in ubiquityChoices {
                    for account in [false, true] {
                        let initial = WatchSyncState()
                        let key = StateKey(
                            platform: platform,
                            channel: channel,
                            ubiquityToken: ubiquity,
                            iCloudAccountAvailable: account,
                            phase: phaseTag(initial.phase),
                            hasSyncedOnce: initial.lastSyncedAt != nil
                        )
                        if visited.insert(key).inserted {
                            queue.append((key, initial))
                        }
                    }
                }
            }
        }

        var transitionsChecked = 0
        var sawWatchOSAppStoreSynced = false
        var sawLocalPreviewBypassed = false
        var sawSignedOutError = false

        var cursor = 0
        while cursor < queue.count {
            let (key, state) = queue[cursor]
            cursor += 1

            let entitled = isEntitled(key.channel, ubiquity: key.ubiquityToken)

            // Assert all MobileCloudKitSync.tla invariants directly on the Swift implementation.
            if key.platform == .watchos {
                XCTAssertFalse(key.ubiquityToken)
            }
            if key.channel == .appStore {
                XCTAssertTrue(entitled, "AppStoreAlwaysEntitled violated for \(key)")
                XCTAssertNotEqual(key.phase, .localPreview, "AppStoreNeverLocalPreview violated for \(key)")
            }
            if key.channel == .devUnentitled {
                XCTAssertFalse(entitled, "DevUnentitledNeverCallsCloudKit violated for \(key)")
                XCTAssertNotEqual(key.phase, .synced, "DevUnentitledNeverCallsCloudKit violated for \(key)")
            }
            if key.phase == .localPreview {
                sawLocalPreviewBypassed = true
                XCTAssertEqual(state.badgeKind, .bypassed, "BypassedSyncNeverShowsHealthyBadge violated")
                XCTAssertFalse(state.syncStatusMessage.isEmpty, "Bypassed sync must surface status text")
            }
            if key.phase == .failed {
                XCTAssertEqual(state.badgeKind, .warning, "FailedSyncSurfacesWarning violated")
                XCTAssertNotNil(state.syncError)
                XCTAssertFalse(state.syncError?.isEmpty ?? true)
            }
            if key.phase == .synced {
                XCTAssertNotNil(state.lastSyncedAt, "SyncedStateIsHealthy violated")
                XCTAssertEqual(state.badgeKind, .healthy, "SyncedStateIsHealthy violated")
                if key.platform == .watchos && key.channel == .appStore {
                    sawWatchOSAppStoreSynced = true
                }
            }
            XCTAssertFalse(state.footerText(relativeTo: fixedDate).isEmpty, "Footer must always surface status")

            func enqueue(
                ubiquity: Bool = key.ubiquityToken,
                account: Bool = key.iCloudAccountAvailable,
                nextState: WatchSyncState
            ) {
                transitionsChecked += 1
                let nextKey = StateKey(
                    platform: key.platform,
                    channel: key.channel,
                    ubiquityToken: ubiquity,
                    iCloudAccountAvailable: account,
                    phase: phaseTag(nextState.phase),
                    hasSyncedOnce: nextState.lastSyncedAt != nil
                )
                if visited.insert(nextKey).inserted {
                    queue.append((nextKey, nextState))
                }
            }

            // ToggleICloudAccount
            enqueue(account: !key.iCloudAccountAvailable, nextState: state)

            // ToggleUbiquityToken (iOS only)
            if key.platform == .ios {
                enqueue(ubiquity: !key.ubiquityToken, nextState: state)
            }

            // BeginSync (single-flight enforced by reducer)
            var began = state
            let didBegin = began.beginSync()
            XCTAssertEqual(didBegin, key.phase != .syncing)
            if didBegin {
                enqueue(nextState: began)
            }

            // Completion transitions from syncing
            if key.phase == .syncing {
                if entitled {
                    if key.iCloudAccountAvailable {
                        var ok = state
                        ok.finishSynced(at: fixedDate)
                        enqueue(nextState: ok)
                    }
                    var err = state
                    err.finishFailed(error: "Sign in to iCloud in Settings to enable Notifdex CloudKit sync.")
                    if !key.iCloudAccountAvailable {
                        sawSignedOutError = true
                    }
                    enqueue(nextState: err)
                } else {
                    var local = state
                    local.finishLocalPreview()
                    enqueue(nextState: local)
                }
            }
        }

        XCTAssertGreaterThan(visited.count, 50)
        XCTAssertGreaterThan(transitionsChecked, 100)
        XCTAssertTrue(sawWatchOSAppStoreSynced, "WatchOS App Store build must reach synced state without ubiquity token")
        XCTAssertTrue(sawLocalPreviewBypassed, "Unentitled/simulator build must reach bypassed localPreview state")
        XCTAssertTrue(sawSignedOutError, "Entitled build with signed-out iCloud account must surface error")
    }
    #endif

    // MARK: - Cross-Device Phone-Format Collapsing (#121)

    func testSyncLogicalKeyCanonicalizesPhoneNumberTitleFormats() {
        let compact = SyncLogicalKey.make(appLabel: "Messages", title: "+15555550192", subtitle: "", body: "On my way")
        let formatted = SyncLogicalKey.make(appLabel: "Messages", title: "+1 (555) 555-0192", subtitle: "", body: "On my way")
        let nbspBidi = SyncLogicalKey.make(appLabel: "Messages", title: "\u{202A}+1\u{00A0}(555)\u{00A0}555-0192\u{202C}", subtitle: "", body: "On my way")
        let nanpLocal = SyncLogicalKey.make(appLabel: "Messages", title: "(555) 555-0192", subtitle: "", body: "On my way")
        let oneDashed = SyncLogicalKey.make(appLabel: "Messages", title: "1-555-555-0192", subtitle: "", body: "On my way")

        XCTAssertEqual(compact, formatted, "Compact E.164 and formatted NANP phone titles must produce the same logical key")
        XCTAssertEqual(compact, nbspBidi, "Unicode bidi/NBSP-wrapped phone titles must produce the same logical key")
        XCTAssertEqual(compact, nanpLocal, "10-digit NANP phone title must canonicalize to +1 E.164")
        XCTAssertEqual(compact, oneDashed, "11-digit 1-prefixed NANP phone title must canonicalize to +1 E.164")

        // Distinct phone numbers, short codes, and non-phone titles must NEVER collide.
        let otherNumber = SyncLogicalKey.make(appLabel: "Messages", title: "+15555550193", subtitle: "", body: "On my way")
        let displayName = SyncLogicalKey.make(appLabel: "Messages", title: "Alex Rivera", subtitle: "", body: "On my way")
        let orderTitle = SyncLogicalKey.make(appLabel: "Messages", title: "Order #5555550192", subtitle: "", body: "On my way")
        XCTAssertNotEqual(compact, otherNumber)
        XCTAssertNotEqual(compact, displayName)
        XCTAssertNotEqual(compact, orderTitle)
    }

    func testHybridCollapseUnifiesCrossDevicePhoneFormatsEvenWithStaleStoredKeys() async throws {
        let macStore = try makeStore(named: "mac-phone")
        let iosStore = try makeStore(named: "ios-phone")
        let transport = InMemorySyncTransport()

        let macID = "mac-studio"
        let iosID = "iphone-17"
        try macStore.pairDevice(deviceID: macID, displayName: "Mac", platform: .mac, at: 100)
        try iosStore.pairDevice(deviceID: iosID, displayName: "iPhone", platform: .iphone, at: 100)

        // Mac captures Messages banner with compact E.164 title.
        let runID = try macStore.startRun(at: 190)
        try macStore.record(
            Observation(
                sourceID: "device:notificationcenter",
                sourceEventID: "mac-ax-1",
                capturedAt: 200,
                description: "Messages, +15555550192, Running 5 mins late, from iPhone",
                title: "+15555550192",
                subtitle: "",
                body: "Running 5 mins late",
                explicitOrigin: .iphone,
                explicitAppLabel: "Messages"
            ),
            runID: runID
        )

        // iPhone captures the exact same alert via Shortcuts with formatted phone title.
        _ = try iosStore.recordDirectObservation(
            sourceID: "\(iosID):ios_shortcuts",
            originDeviceID: iosID,
            appLabel: "Messages",
            title: "+1 (555) 555-0192",
            subtitle: "",
            body: "Running 5 mins late",
            capturedAt: 203
        )

        let iosCoord = HybridSyncCoordinator(store: iosStore, transport: transport)
        let macCoord = HybridSyncCoordinator(store: macStore, transport: transport)
        _ = try await iosCoord.syncNow(localDeviceID: iosID, at: 205)
        _ = try await macCoord.syncNow(localDeviceID: macID, at: 210)

        // Simulate stale pre-upgrade stored logical_keys in sync_observation_links on Mac.
        let entries = try macStore.inbox(InboxQuery(scope: .inbox(app: nil, saved: false), limit: 50))
        XCTAssertEqual(entries.count, 2, "Raw Mac and iPhone rows must both be preserved in SQLite")
        var provenance = try macStore.provenanceByObservationID()
        for entry in entries {
            if let existing = provenance[entry.id] {
                provenance[entry.id] = ObservationProvenance(
                    observationID: existing.observationID,
                    syncUUID: existing.syncUUID,
                    sourceID: existing.sourceID,
                    origin: existing.origin,
                    channel: existing.channel,
                    originDeviceID: existing.originDeviceID,
                    logicalKey: "stale-legacy-key-\(entry.id)",
                    workflowVersion: existing.workflowVersion,
                    updatedAt: existing.updatedAt
                )
            }
        }

        let collapsed = HybridInboxProjection.collapse(entries, provenanceByID: provenance)
        XCTAssertEqual(collapsed.count, 1, "Mac +15555550192 and iPhone +1 (555) 555-0192 must collapse into 1 item")
        XCTAssertEqual(collapsed[0].observationIDs.count, 2)
        XCTAssertTrue(collapsed[0].provenanceBadges.contains("iPhone"))

        // Triage edit on one twin must propagate to the other twin via crossDeviceTwinIDs.
        let primaryID = collapsed[0].primary.id
        try macStore.setFlag(primaryID, flagged: true)
        let afterFlag = try macStore.inbox(InboxQuery(scope: .inbox(app: nil, saved: false), limit: 50))
        XCTAssertEqual(afterFlag.filter(\.isFlagged).count, 2, "Flagging one phone-format twin must propagate to its cross-device twin")
    }

    // MARK: - Cross-Device Native macOS + iOS Discord Collapsing (#225)

    func testSyncLogicalKeyCanonicalizesNativeMacAndIOSDiscordVariants() {
        // 1. Server channel: macOS puts Category name while iOS puts Server name,
        //    macOS renders custom emoji as U+FFFC while iOS renders :Shortcode:,
        //    and iOS truncates long bodies at ~250 chars with "..." while macOS keeps 500+ chars.
        let macAnnouncement = SyncLogicalKey.make(
            appLabel: "Discord",
            title: "\u{2068}sam_dev\u{2069} (\u{2068}#releases\u{2069}, \u{2068}NEWS CATEGORY\u{2069})",
            subtitle: "",
            body: "# Release 4.2 is live today\u{FFFC} \n**Highlights include faster incremental builds, lower memory overhead across workspaces, and improved diagnostics for distributed teams shipping daily updates across macOS and iOS.**\n\nFull changelog and migration notes are posted in the docs portal."
        )
        let iosAnnouncement = SyncLogicalKey.make(
            appLabel: "Discord",
            title: "\u{2068}sam_dev\u{2069} (\u{2068}#releases\u{2069}, \u{2068}Acme Developer Guild\u{2069})",
            subtitle: "",
            body: "# Release 4.2 is live today\u{2068}:LaunchArrow:\u{2069} \n**Highlights include faster incremental builds, lower memory overhead across workspaces, and improved diagnostics for distributed teams shipping daily updates across macOS and..."
        )
        XCTAssertEqual(
            macAnnouncement,
            iosAnnouncement,
            "Native macOS Discord and iOS Discord channel messages with category/server, custom emoji, and truncation differences must produce the same logical key"
        )

        // 2. Reaction / long message where iOS hard-truncates at ~255 chars with no ellipsis.
        let macReaction = SyncLogicalKey.make(
            appLabel: "Discord",
            title: "\u{2068}Taylor R\u{2069} (\u{2068}#contributors\u{2069}, \u{2068}OpenTools\u{2069})",
            subtitle: "",
            body: "Reacted \u{2068}\u{1F440}\u{2069} to you \"\u{2068}Sharing a quick prototype for cross-device notification indexing that handles local storage, deterministic sync convergence, and relationship timelines without needing cloud credentials or external webhooks (https://example.com/threads/9876543210?ref=abcdef123456). Would love feedback!"
        )
        let iosReaction = SyncLogicalKey.make(
            appLabel: "Discord",
            title: "\u{2068}Taylor R\u{2069} (\u{2068}#contributors\u{2069}, \u{2068}OpenTools\u{2069})",
            subtitle: "",
            body: "Reacted \u{2068}\u{1F440}\u{2069} to you \"\u{2068}Sharing a quick prototype for cross-device notification indexing that handles local storage, deterministic sync convergence, and relationship timelines without needing cloud credentials or external webhooks (https://example.com/thre"
        )
        XCTAssertEqual(macReaction, iosReaction, "Hard-truncated iOS Discord body must match full macOS Discord body")

        // 3. Sender display name containing parentheses must preserve the sender name and strip only the trailing channel context.
        let macParenSender = SyncLogicalKey.make(
            appLabel: "Discord",
            title: "\u{2068}Jordan Lee (Design)\u{2069} (\u{2068}#showcase\u{2069}, \u{2068}Community Channels\u{2069})",
            subtitle: "",
            body: "Post this in \u{2068}#showcase\u{2069} !"
        )
        let iosParenSender = SyncLogicalKey.make(
            appLabel: "Discord",
            title: "\u{2068}Jordan Lee (Design)\u{2069} (\u{2068}#showcase\u{2069}, \u{2068}Design Guild\u{2069})",
            subtitle: "",
            body: "Post this in #showcase !"
        )
        XCTAssertEqual(macParenSender, iosParenSender)

        // 4. Distinct channels, senders, and short messages must NEVER collide.
        let otherChannel = SyncLogicalKey.make(
            appLabel: "Discord",
            title: "Jordan Lee (Design) (#general, Design Guild)",
            subtitle: "",
            body: "Post this in #showcase !"
        )
        let otherSender = SyncLogicalKey.make(
            appLabel: "Discord",
            title: "Morgan Kim (#showcase, Design Guild)",
            subtitle: "",
            body: "Post this in #showcase !"
        )
        let shortA = SyncLogicalKey.make(appLabel: "Discord", title: "Casey", subtitle: "", body: "Wait")
        let shortB = SyncLogicalKey.make(appLabel: "Discord", title: "Casey", subtitle: "", body: "Wait...")
        let nonDiscordA = SyncLogicalKey.make(appLabel: "Slack", title: "sam_dev (#releases, Category A)", subtitle: "", body: "Shipped")
        let nonDiscordB = SyncLogicalKey.make(appLabel: "Slack", title: "sam_dev (#releases, Server B)", subtitle: "", body: "Shipped")

        XCTAssertNotEqual(macParenSender, otherChannel, "Different Discord channels must never collide")
        XCTAssertNotEqual(macParenSender, otherSender, "Different Discord senders must never collide")
        XCTAssertNotEqual(shortA, shortB, "Distinct short Discord messages must never collide")
        XCTAssertNotEqual(nonDiscordA, nonDiscordB, "Discord title canonicalization must not alter non-Discord apps")

        // 5. General cross-platform body truncation + interior bidi/whitespace normalization applies to all apps.
        let slackMacLong = SyncLogicalKey.make(
            appLabel: "Slack",
            title: "\u{2068}Alex Rivera\u{2069}",
            subtitle: "#eng-releases",
            body: "Deploying build 2026.12 to production in 15 minutes.\nPlease hold non-urgent merges until smoke checks pass across all three regions, database migrations complete cleanly, and the rollback dashboard turns green across primary and standby clusters. Ping #oncall if anything looks unusual."
        )
        let slackIOSLong = SyncLogicalKey.make(
            appLabel: "Slack",
            title: "Alex Rivera",
            subtitle: "#eng-releases",
            body: "Deploying build 2026.12 to production in 15 minutes. Please hold non-urgent merges until smoke checks pass across all three regions, database migrations complete cleanly, and the rollback dashboard turns green across primary and standby clusters..."
        )
        XCTAssertEqual(slackMacLong, slackIOSLong, "General APNs truncation and interior bidi/whitespace normalization must collapse non-Discord apps too")
    }

    func testHybridCollapseUnifiesNativeMacAndIOSDiscordAndPropagatesTriage() async throws {
        let macStore = try makeStore(named: "mac-discord")
        let iosStore = try makeStore(named: "ios-discord")
        let transport = InMemorySyncTransport()

        let macID = "mac-mini"
        let iosID = "iphone-17"
        try macStore.pairDevice(deviceID: macID, displayName: "Mac", platform: .mac, at: 100)
        try iosStore.pairDevice(deviceID: iosID, displayName: "iPhone", platform: .iphone, at: 100)

        // Native macOS Discord desktop notification (origin: .unknown, category in title, U+FFFC emoji, long body).
        let runID = try macStore.startRun(at: 190)
        try macStore.record(
            Observation(
                sourceID: "mac-mini:notificationcenter",
                sourceEventID: "mac-discord-1",
                capturedAt: 500,
                description: "Discord, sam_dev (#releases, NEWS CATEGORY), Release 4.2",
                title: "\u{2068}sam_dev\u{2069} (\u{2068}#releases\u{2069}, \u{2068}NEWS CATEGORY\u{2069})",
                subtitle: "",
                body: "# Release 4.2 is live today\u{FFFC} \n**Highlights include faster incremental builds, lower memory overhead across workspaces, and improved diagnostics for distributed teams shipping daily updates across macOS and iOS.**\n\nFull changelog is live.",
                explicitOrigin: .unknown,
                explicitAppLabel: "Discord"
            ),
            runID: runID
        )

        // iOS Shortcuts Discord notification (origin: .iphone, server in title, :Shortcode: emoji, truncated body, 23s later).
        _ = try iosStore.recordDirectObservation(
            sourceID: "\(iosID):ios_shortcuts",
            originDeviceID: iosID,
            appLabel: "Discord",
            title: "\u{2068}sam_dev\u{2069} (\u{2068}#releases\u{2069}, \u{2068}Acme Developer Guild\u{2069})",
            subtitle: "",
            body: "# Release 4.2 is live today\u{2068}:LaunchArrow:\u{2069} \n**Highlights include faster incremental builds, lower memory overhead across workspaces, and improved diagnostics for distributed teams shipping daily updates across macOS and...",
            capturedAt: 523
        )

        let iosCoord = HybridSyncCoordinator(store: iosStore, transport: transport)
        let macCoord = HybridSyncCoordinator(store: macStore, transport: transport)
        _ = try await iosCoord.syncNow(localDeviceID: iosID, at: 525)
        _ = try await macCoord.syncNow(localDeviceID: macID, at: 530)

        let entries = try macStore.inbox(InboxQuery(scope: .inbox(app: nil, saved: false), limit: 50))
        XCTAssertEqual(entries.count, 2, "Both raw Mac and iPhone Discord rows must be preserved in SQLite")

        // Simulate pre-upgrade stale logical_keys stored in sync_observation_links.
        var provenance = try macStore.provenanceByObservationID()
        for entry in entries {
            if let existing = provenance[entry.id] {
                provenance[entry.id] = ObservationProvenance(
                    observationID: existing.observationID,
                    syncUUID: existing.syncUUID,
                    sourceID: existing.sourceID,
                    origin: existing.origin,
                    channel: existing.channel,
                    originDeviceID: existing.originDeviceID,
                    logicalKey: "stale-discord-key-\(entry.id)",
                    workflowVersion: existing.workflowVersion,
                    updatedAt: existing.updatedAt
                )
            }
        }

        let collapsed = HybridInboxProjection.collapse(entries, provenanceByID: provenance)
        XCTAssertEqual(collapsed.count, 1, "Native Mac + iPhone Discord twins must collapse into 1 item")
        XCTAssertEqual(collapsed[0].observationIDs.count, 2)
        XCTAssertTrue(collapsed[0].provenanceBadges.contains("Mac"))
        XCTAssertTrue(collapsed[0].provenanceBadges.contains("iPhone"))

        // Triage mutations (read, flag, save, follow-up) must propagate across both native Mac & iOS Discord twins.
        let primaryID = collapsed[0].primary.id
        try macStore.setRead(primaryID, read: true)
        try macStore.setFlag(primaryID, flagged: true)
        try macStore.setSaved(primaryID, saved: true)
        try macStore.schedule(primaryID, dueAt: 1000)

        let afterTriage = try macStore.inbox(InboxQuery(scope: .inbox(app: nil, saved: false), limit: 50))
        XCTAssertEqual(afterTriage.filter(\.isRead).count, 2, "setRead must propagate across Discord twins")
        XCTAssertEqual(afterTriage.filter(\.isFlagged).count, 2, "setFlag must propagate across Discord twins")
        XCTAssertEqual(afterTriage.filter(\.saved).count, 2, "setSaved must propagate across Discord twins")
        XCTAssertEqual(afterTriage.filter { $0.dueAt == 1000 }.count, 2, "schedule follow-up must propagate across Discord twins")
    }
}

private actor FaultInjectingSyncTransport: SyncTransport {
    private let inner = InMemorySyncTransport()
    private var failNextPush = false
    private var pushes = 0

    func setFailNextPush(_ value: Bool) {
        failNextPush = value
    }

    func pushCount() -> Int {
        pushes
    }

    func push(_ batch: SyncBatch) async throws {
        if failNextPush {
            failNextPush = false
            throw StoreError(description: "Simulated transient CloudKit outage")
        }
        try await inner.push(batch)
        pushes += 1
    }

    func pull(since token: Data?) async throws -> SyncPullResult {
        try await inner.pull(since: token)
    }
}
