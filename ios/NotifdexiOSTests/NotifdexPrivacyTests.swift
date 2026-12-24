import NotifdexCore
import XCTest
@testable import NotifdexiOS

final class NotifdexPrivacyTests: XCTestCase {
    private var tempDir: URL!
    private var dbURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("NotifdexPrivacyTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        dbURL = tempDir.appendingPathComponent("ios-capture.db")
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    @MainActor
    private func makeStore() async throws -> (SettingsSyncStore, CaptureService) {
        let store = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: store)
        let settingsStore = SettingsSyncStore(service: service, isScreenshotDemo: false)
        await settingsStore.reloadCoreState()
        return (settingsStore, service)
    }

    @MainActor
    func testIOSPrivacyProjectionReflectsLiveStateAndExcludesDesktopOnlyPolicy() async throws {
        let (vm, service) = try await makeStore()

        // Default iOS state is Local Only, unpaused, with default enabled apps and no desktop-only section.
        let initialSpec = vm.privacyPolicySpec
        XCTAssertEqual(initialSpec.platform, .iOS)
        XCTAssertFalse(initialSpec.capture.paused)
        XCTAssertFalse(initialSpec.capture.enabledAppLabels.isEmpty)
        XCTAssertFalse(initialSpec.cloudKitSync.enabled)
        XCTAssertNil(initialSpec.localAgent)
        XCTAssertEqual(vm.activePrivacyPreset, .strictLocalOnly)
        XCTAssertEqual(
            PrivacyPosturePreset.selectablePresets(for: .iOS),
            [.strictLocalOnly, .privateAppleSync]
        )

        // Single source of truth: pausing capture updates projected spec immediately.
        await vm.setPaused(true)
        XCTAssertTrue(vm.privacyPolicySpec.capture.paused)
        await vm.setPaused(false)
        XCTAssertFalse(vm.privacyPolicySpec.capture.paused)

        // Storage cleanup watermark flows into projected retention spec.
        _ = try service.ingest(IncomingNotificationPayload(
            app: "Mail",
            title: "Old Alert",
            subtitle: nil,
            body: "Archive me",
            receivedAt: Date(timeIntervalSince1970: 1_700_000_000)
        ))
        _ = try service.performStorageCleanup(
            period: .olderThan30Days,
            protection: .none,
            now: 1_765_000_000
        )
        await vm.reloadCoreState()
        XCTAssertNotNil(vm.localPrunedBefore)
        XCTAssertEqual(vm.privacyPolicySpec.retention.localPrunedBefore, vm.localPrunedBefore)
    }

    @MainActor
    func testWideningSyncRequiresPlanConfirmationAndTighteningIsFrictionless() async throws {
        let (vm, service) = try await makeStore()

        // Seed a local alert to prove tightening back to Local Only never deletes local alerts.
        _ = try service.ingest(IncomingNotificationPayload(
            app: "Messages",
            title: "Maya",
            subtitle: nil,
            body: "Keep my local history",
            receivedAt: Date(timeIntervalSince1970: 1_765_000_100)
        ))
        await vm.reloadCoreState()
        XCTAssertEqual(vm.stats.totalCount, 1)

        // Widening Local Only -> Private Apple Sync MUST present a confirmation plan first.
        vm.requestPrivacyPreset(.privateAppleSync)
        XCTAssertFalse(vm.isSyncPaired, "Widening must never apply silently before user confirmation")
        let pending = try XCTUnwrap(vm.pendingPrivacyPlan)
        XCTAssertTrue(pending.plan.requiresConfirmation)
        XCTAssertEqual(pending.plan.overallDirection, .widening)
        XCTAssertEqual(pending.plan.irreversibility, .remoteCopyRemains)
        XCTAssertTrue(pending.plan.disclosures.contains(.cloudKitPrivateDBBoundary))
        XCTAssertTrue(pending.plan.disclosures.contains(.cloudKitHideRulesSync))
        XCTAssertTrue(pending.plan.disclosures.contains(.cloudKitRemoteSnapshotRetention))
        XCTAssertTrue(pending.plan.disclosures.contains(.thirdPartyPIIConsideration))

        // Canceling keeps Local Only intact.
        vm.cancelPendingPrivacyPlan()
        XCTAssertNil(vm.pendingPrivacyPlan)
        XCTAssertFalse(vm.isSyncPaired)

        // Enabling from Settings entry point routes through the exact same widening plan sheet.
        vm.requestEnableCloudKitSync()
        XCTAssertNotNil(vm.pendingPrivacyPlan)
        XCTAssertFalse(vm.isSyncPaired)

        // Confirming pairs iPhone for Private Apple Sync.
        await vm.confirmPendingPrivacyPlan()
        XCTAssertNil(vm.pendingPrivacyPlan)
        XCTAssertTrue(vm.isSyncPaired)
        XCTAssertTrue(vm.autoSyncEnabled)
        XCTAssertEqual(vm.activePrivacyPreset, .privateAppleSync)

        // Tightening Auto-Sync ON -> OFF applies immediately (no confirmation modal) and yields Custom preset.
        vm.requestSetAutoSyncEnabled(false)
        XCTAssertNil(vm.pendingPrivacyPlan)
        for _ in 0..<50 where vm.autoSyncEnabled {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(vm.isSyncPaired)
        XCTAssertFalse(vm.autoSyncEnabled)
        XCTAssertEqual(vm.activePrivacyPreset, .custom)

        // Widening Auto-Sync OFF -> ON requires confirmation.
        vm.requestSetAutoSyncEnabled(true)
        XCTAssertNotNil(vm.pendingPrivacyPlan)
        XCTAssertFalse(vm.autoSyncEnabled)
        await vm.confirmPendingPrivacyPlan()
        XCTAssertTrue(vm.autoSyncEnabled)
        XCTAssertEqual(vm.activePrivacyPreset, .privateAppleSync)

        // Tightening Private Apple Sync -> Local Only applies immediately and preserves local notifications.
        vm.requestPrivacyPreset(.strictLocalOnly)
        XCTAssertNil(vm.pendingPrivacyPlan)
        for _ in 0..<50 where vm.isSyncPaired {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(vm.isSyncPaired)
        XCTAssertEqual(vm.activePrivacyPreset, .strictLocalOnly)
        XCTAssertEqual(try service.coreStore.observationCount(), 1)
    }

    @MainActor
    func testIOSDriftEvaluationAndReconciliationCoverCloudKitAndStalePeers() async throws {
        let (vm, service) = try await makeStore()

        // Pair local device + a stale Mac peer (> 14 days old).
        await vm.enableCloudKitSync()
        let staleTime = Date().timeIntervalSince1970 - (20 * 86_400)
        try service.coreStore.pairDevice(
            deviceID: "stale-mac-peer",
            displayName: "Old MacBook",
            platform: .mac,
            at: staleTime
        )
        await vm.reloadCoreState()

        // Case 1: Paired on unentitled build -> critical drift + 1-tap disableSync reconciliation.
        vm.cloudKitEntitled = false
        vm.cloudKitAccountStatus = .unentitled
        let unentitledReport = vm.privacyDriftReport
        XCTAssertTrue(unentitledReport.hasCritical)
        XCTAssertTrue(unentitledReport.items.contains(where: { $0.kind == .cloudKitUnentitled }))

        // Case 2: Entitled build, signed out of iCloud + stale peer -> warning drifts.
        vm.cloudKitEntitled = true
        vm.cloudKitAccountStatus = .noAccount
        let warningReport = vm.privacyDriftReport
        XCTAssertFalse(warningReport.hasCritical)
        XCTAssertTrue(warningReport.hasWarnings)
        XCTAssertTrue(warningReport.items.contains(where: { $0.kind == .cloudKitAccountUnavailable }))
        XCTAssertTrue(warningReport.items.contains(where: { $0.kind == .stalePairedPeer && $0.relatedDeviceID == "stale-mac-peer" }))

        // Reconciling the stale peer revokes it and clears the stale-peer drift.
        await vm.performPrivacyReconciliation(.revokePeer(deviceID: "stale-mac-peer"))
        XCTAssertFalse(vm.privacyDriftReport.items.contains(where: { $0.kind == .stalePairedPeer }))

        // Reconciling disableSync revokes local device cleanly.
        await vm.performPrivacyReconciliation(.disableSync)
        XCTAssertFalse(vm.isSyncPaired)
        XCTAssertFalse(vm.privacyDriftReport.hasIssues)
    }

    @MainActor
    func testIOSJSONExportIsStrictlyIOSScopedAndStripsLocalTimestamps() async throws {
        let (vm, _) = try await makeStore()
        vm.localPrunedBefore = 1_765_000_000

        let jsonString = try vm.exportIOSPrivacyPolicyJSON()
        XCTAssertTrue(jsonString.contains("\"platform\" : \"ios\""))
        XCTAssertFalse(jsonString.contains("localPrunedBefore"), "Portable policy export must strip machine-local prune timestamps")
        XCTAssertFalse(jsonString.contains("localAgent"), "iOS policy export must never emit desktop-only sections")

        let decoded = try PrivacyPolicyCodec.decodeAndValidate(Data(jsonString.utf8), expectedPlatform: .iOS)
        XCTAssertEqual(decoded.platform, .iOS)
        XCTAssertNil(decoded.localAgent)
        XCTAssertNil(decoded.retention.localPrunedBefore)
    }

    @MainActor
    func testAppleWatchSyncTruthAndNavigationContracts() async throws {
        let (vm, service) = try await makeStore()

        // Setup hub expands to 3 segments (no 6th tab).
        XCTAssertEqual(SetupHubSection.allCases, [.capture, .privacy, .sync])
        XCTAssertTrue(IOSPrivacyCopy.nonLegalAdviceDisclaimer.lowercased().contains("not legal advice"))

        // iOS does not hold the watchOS-only App Group entitlement, so it reports nil rather than faking a probe.
        XCTAssertNil(vm.privacyRuntimeStatus.watchAppGroupSnapshotPresent)
        XCTAssertTrue(vm.pairedWatchDevices.isEmpty)
        XCTAssertTrue(vm.appleWatchSyncSummary.contains("stays separate"))

        // Policy SHA-256 digest is populated for Layer 3 technical inspection.
        XCTAssertEqual(vm.privacyPolicyDigest.count, 64)
        XCTAssertEqual(vm.privacyPolicyDigest, PrivacyPolicyCodec.contentDigest(vm.privacyPolicySpec))

        // Enabling sync and pairing a Watch peer surfaces accurate paired Watch count and direct iCloud truth.
        await vm.enableCloudKitSync()
        XCTAssertTrue(vm.appleWatchSyncSummary.contains("directly through your Private iCloud"))

        try service.coreStore.pairDevice(
            deviceID: "apple-watch-peer",
            displayName: "Apple Watch",
            platform: .watch
        )
        await vm.reloadCoreState()
        XCTAssertEqual(vm.pairedWatchDevices.count, 1)
        XCTAssertTrue(vm.appleWatchSyncSummary.contains("1 paired Apple Watch"))
    }

    func testIOSModelsAndCaptureIntentErrorRedactSentinelPII() {
        let sentinels = [
            "SENTINEL_IOS_APP",
            "SENTINEL_IOS_TITLE",
            "SENTINEL_IOS_SUBTITLE",
            "SENTINEL_IOS_BODY_991234",
            "sentinel@example.com",
            "/Users/sentinel_user/ios-capture.db"
        ]

        let payload = IncomingNotificationPayload(
            app: "SENTINEL_IOS_APP",
            title: "SENTINEL_IOS_TITLE",
            subtitle: "SENTINEL_IOS_SUBTITLE",
            body: "SENTINEL_IOS_BODY_991234",
            sourceMetadata: ["email": "sentinel@example.com"]
        )
        let normalized = NormalizedNotification(
            appLabel: "SENTINEL_IOS_APP",
            title: "SENTINEL_IOS_TITLE",
            subtitle: "SENTINEL_IOS_SUBTITLE",
            body: "SENTINEL_IOS_BODY_991234",
            dedupKey: "dedup-ios-1",
            capturedAt: 1_766_200_000,
            channel: .iosShortcuts,
            origin: .iphone,
            metadataJSON: "{\"email\":\"sentinel@example.com\"}"
        )
        let captured = CapturedNotification(
            id: 77,
            captureUUID: "uuid-77",
            sourceID: "ios-src",
            sourceEventID: "evt-77",
            captureChannel: .iosShortcuts,
            origin: .iphone,
            appLabel: "SENTINEL_IOS_APP",
            title: "SENTINEL_IOS_TITLE",
            subtitle: "SENTINEL_IOS_SUBTITLE",
            body: "SENTINEL_IOS_BODY_991234",
            capturedAt: 1_766_200_000,
            deviceID: "dev-ios",
            metadataJSON: "{\"email\":\"sentinel@example.com\"}"
        )
        let logEntry = IntentExecutionLogEntry(
            id: 1,
            timestamp: 1_766_200_000,
            appLabel: "SENTINEL_IOS_APP",
            outcome: "captured",
            detail: "SENTINEL_IOS_BODY_991234"
        )
        let storeErr = CaptureStoreError("SQLite failed at /Users/sentinel_user/ios-capture.db: SENTINEL_IOS_BODY_991234", sqliteCode: 14)
        let intentErrFromNSError = CaptureIntentError.from(
            NSError(
                domain: NSCocoaErrorDomain,
                code: 513,
                userInfo: [NSLocalizedDescriptionKey: "Cannot write /Users/sentinel_user/ios-capture.db for SENTINEL_IOS_BODY_991234"]
            )
        )
        let intentErrFromStore = CaptureIntentError.from(storeErr)

        let values: [(String, Any)] = [
            ("IncomingNotificationPayload", payload),
            ("NormalizedNotification", normalized),
            ("CapturedNotification", captured),
            ("CaptureOutcome", CaptureOutcome.captured(captured)),
            ("IntentExecutionLogEntry", logEntry),
            ("CaptureStoreError", storeErr),
            ("CaptureIntentError(NSError)", intentErrFromNSError.message),
            ("CaptureIntentError(CaptureStoreError)", intentErrFromStore.message)
        ]

        for (label, value) in values {
            let desc = String(describing: value)
            let refl = String(reflecting: value)
            for sentinel in sentinels {
                XCTAssertFalse(desc.contains(sentinel), "\(label) description leaked '\(sentinel)': \(desc)")
                XCTAssertFalse(refl.contains(sentinel), "\(label) debugDescription leaked '\(sentinel)': \(refl)")
            }
        }
        XCTAssertTrue(intentErrFromStore.message.contains("sqlite: 14"))
        XCTAssertTrue(intentErrFromNSError.message.contains("NSCocoaErrorDomain (code 513)"))
    }
}
