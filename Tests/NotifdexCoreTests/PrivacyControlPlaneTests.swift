import Foundation
import NotifdexCore
import XCTest

final class PrivacyControlPlaneTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-privacy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Projection & Single Source of Truth

    func testMacOSProjectionAndCaptureSettingsReconciliationPreserveSourceIDAndAppMetadata() throws {
        var settings = CaptureSettings(sourceID: "mac-stable-source")
        settings.paused = false
        settings.automaticRecovery = true
        settings.silentDatabaseRecoveryEnabled = false
        try settings.addCustomApp(label: "Linear")

        let agentPolicy = AgentReadPolicy(
            enabled: true,
            allowedApps: ["Messages", "Slack"],
            allowedWorkspaceIDs: ["ws-work"],
            maxLimit: 25,
            maxLookbackHours: 72,
            protections: AgentProtectionFlags(),
            blockedWords: ["salary", "payroll"]
        )

        let spec = PrivacyPolicyProjection.projectMacOS(
            captureSettings: settings,
            syncPaired: false,
            autoSyncEnabled: true,
            localPrunedBefore: 1_750_000_000,
            agentPolicy: agentPolicy
        )

        XCTAssertEqual(spec.platform, .macOS)
        XCTAssertEqual(spec.capture.silentDatabaseRecoveryEnabled, false)
        XCTAssertTrue(spec.capture.enabledAppLabels.contains("Linear"))
        XCTAssertTrue(spec.capture.enabledAppLabels.contains("Messages"))
        XCTAssertEqual(spec.retention.mode, .manualOnly)
        XCTAssertEqual(spec.retention.localPrunedBefore, 1_750_000_000)
        XCTAssertFalse(spec.cloudKitSync.enabled)
        XCTAssertEqual(spec.localAgent?.enabled, true)
        XCTAssertEqual(spec.localAgent?.allowedApps, ["Messages", "Slack"])
        XCTAssertEqual(PrivacyPolicyProjection.classifiedPreset(for: spec), .localOnlyWithAI)

        // Round-trip reconciliation back into CaptureSettings preserves sourceID & built-in labels.
        var modifiedSpec = spec
        modifiedSpec.capture.paused = true
        modifiedSpec.capture.silentDatabaseRecoveryEnabled = true
        modifiedSpec.capture.enabledAppLabels = ["Messages", "Signal"]

        let reconciled = PrivacyPolicyProjection.apply(modifiedSpec, to: settings)
        XCTAssertEqual(reconciled.sourceID, "mac-stable-source")
        XCTAssertTrue(reconciled.paused)
        XCTAssertTrue(reconciled.silentDatabaseRecoveryEnabled)
        XCTAssertTrue(reconciled.allowedLabels.contains("Messages"))
        XCTAssertTrue(reconciled.allowedLabels.contains("Signal"))
        XCTAssertFalse(reconciled.allowedLabels.contains("X"))
        XCTAssertFalse(reconciled.allowedLabels.contains("Linear"))
    }

    func testLegacyCaptureSettingsJSONDecodesSilentDatabaseRecoveryEnabledAsTrue() throws {
        let legacyJSON = """
        {
          "sourceID": "mac-legacy",
          "paused": false,
          "automaticRecovery": true,
          "apps": [
            { "id": "messages", "name": "Messages", "labels": ["Messages"], "enabled": true }
          ]
        }
        """
        let decoded = try JSONDecoder().decode(CaptureSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.sourceID, "mac-legacy")
        XCTAssertTrue(decoded.silentDatabaseRecoveryEnabled)
    }

    func testIOSProjectionStripsLocalAgentAndOnlyExposesTwoSelectablePresets() {
        let spec = PrivacyPolicyProjection.projectIOS(
            paused: false,
            enabledAppLabels: ["Messages", "Mail"],
            syncPaired: true,
            autoSyncEnabled: true,
            localPrunedBefore: nil,
            platform: .iOS
        )

        XCTAssertEqual(spec.platform, .iOS)
        XCTAssertNil(spec.localAgent)
        XCTAssertFalse(spec.capture.automaticRecovery)
        XCTAssertFalse(spec.capture.silentDatabaseRecoveryEnabled)
        XCTAssertEqual(PrivacyPolicyProjection.classifiedPreset(for: spec), .privateAppleSync)
        XCTAssertEqual(
            PrivacyPosturePreset.selectablePresets(for: .iOS),
            [.strictLocalOnly, .privateAppleSync]
        )
        XCTAssertEqual(
            PrivacyPosturePreset.selectablePresets(for: .macOS),
            [.strictLocalOnly, .privateAppleSync, .localOnlyWithAI, .syncAndLocalAI]
        )
    }

    // MARK: - Orthogonal Presets & Non-Destructive Tightening

    func testOrthogonalPresetsAndNonDestructiveTighteningPreserveCuratedRules() {
        let curatedAgent = LocalAgentPrivacySpec(
            schemaVersion: 2,
            enabled: true,
            allowedApps: ["Slack", "Messages"],
            allowedWorkspaceIDs: ["ws-1"],
            maxLimit: 30,
            maxLookbackHours: 48,
            protections: AgentProtectionFlags(),
            blockedWords: ["salary", "\"wire transfer\""],
            appOverrides: [
                "Messages": AgentAppPolicyOverride(fields: .titleOnly, protectionMode: .global)
            ]
        )
        let start = PrivacyPolicySpec(
            platform: .macOS,
            capture: CapturePrivacySpec(paused: false, enabledAppLabels: ["Messages", "Slack"]),
            cloudKitSync: CloudKitSyncPrivacySpec(enabled: true, autoSyncEnabled: true),
            localAgent: curatedAgent
        )
        XCTAssertEqual(PrivacyPolicyProjection.classifiedPreset(for: start), .syncAndLocalAI)

        // Switch to Local + AI (Sync OFF, Local AI ON) — orthogonal axis!
        let localPlusAI = PrivacyPolicyProjection.applyingPreset(.localOnlyWithAI, to: start)
        XCTAssertFalse(localPlusAI.cloudKitSync.enabled)
        XCTAssertEqual(localPlusAI.localAgent?.enabled, true)
        XCTAssertEqual(localPlusAI.localAgent?.allowedApps, curatedAgent.allowedApps)
        XCTAssertEqual(PrivacyPolicyProjection.classifiedPreset(for: localPlusAI), .localOnlyWithAI)

        // Tighten to Strict Local-Only — disables both gates WITHOUT wiping curated AI rules.
        let strictLocal = PrivacyPolicyProjection.applyingPreset(.strictLocalOnly, to: start)
        XCTAssertFalse(strictLocal.cloudKitSync.enabled)
        XCTAssertEqual(strictLocal.localAgent?.enabled, false)
        XCTAssertEqual(strictLocal.localAgent?.allowedApps, curatedAgent.allowedApps)
        XCTAssertEqual(strictLocal.localAgent?.blockedWords, curatedAgent.blockedWords)
        XCTAssertEqual(strictLocal.localAgent?.appOverrides, curatedAgent.appOverrides)
        XCTAssertEqual(strictLocal.localAgent?.maxLookbackHours, 48)
        XCTAssertEqual(PrivacyPolicyProjection.classifiedPreset(for: strictLocal), .strictLocalOnly)

        // Enabling AI via preset over legacy v1 unrestricted (allowedApps == nil) migrates safely to default-deny [].
        var legacySpec = start
        legacySpec.localAgent?.schemaVersion = 1
        legacySpec.localAgent?.enabled = false
        legacySpec.localAgent?.allowedApps = nil
        let migrated = PrivacyPolicyProjection.applyingPreset(.localOnlyWithAI, to: legacySpec)
        XCTAssertEqual(migrated.localAgent?.schemaVersion, AgentReadPolicy.currentSchemaVersion)
        XCTAssertEqual(migrated.localAgent?.allowedApps, [])
    }

    // MARK: - Canonical JSON Codec & Validation

    func testPolicyCodecRoundTripStripsLocalPruneTimestampAndValidatesPlatformAndSchema() throws {
        let original = PrivacyPolicySpec(
            platform: .macOS,
            capture: CapturePrivacySpec(paused: false, enabledAppLabels: ["Slack", "Messages"]),
            retention: RetentionPrivacySpec(mode: .manualOnly, localPrunedBefore: 1_760_000_000),
            cloudKitSync: CloudKitSyncPrivacySpec(enabled: false, autoSyncEnabled: true),
            localAgent: LocalAgentPrivacySpec.defaultSecure(enabled: false)
        )

        let jsonData = try PrivacyPolicyCodec.encodeCanonicalJSON(original)
        let jsonText = String(decoding: jsonData, as: UTF8.self)
        XCTAssertFalse(jsonText.contains("1760000000"), "Machine-specific prune timestamp must not export.")

        let decoded = try PrivacyPolicyCodec.decodeAndValidate(jsonData, expectedPlatform: .macOS)
        XCTAssertNil(decoded.retention.localPrunedBefore)
        XCTAssertEqual(PrivacyPolicyCodec.contentDigest(original), PrivacyPolicyCodec.contentDigest(decoded))

        // Importing a macOS policy into iOS must fail cleanly.
        XCTAssertThrowsError(try PrivacyPolicyCodec.decodeAndValidate(jsonData, expectedPlatform: .iOS)) { error in
            XCTAssertEqual(
                error as? PrivacyPolicyCodec.CodecError,
                .platformMismatch(expected: .iOS, found: .macOS)
            )
        }

        // Unsupported schema version must fail cleanly.
        let badSchema = jsonText.replacingOccurrences(of: "\"schemaVersion\" : 1", with: "\"schemaVersion\" : 99")
        XCTAssertThrowsError(try PrivacyPolicyCodec.decodeAndValidate(Data(badSchema.utf8), expectedPlatform: .macOS)) { error in
            XCTAssertEqual(error as? PrivacyPolicyCodec.CodecError, .unsupportedSchemaVersion(99))
        }

        // iOS JSON smuggling a `localAgent` block must be rejected.
        let smuggledIOS = """
        {
          "schemaVersion": 1,
          "platform": "ios",
          "capture": { "paused": false, "enabledAppLabels": ["Messages"], "automaticRecovery": false, "silentDatabaseRecoveryEnabled": false },
          "retention": { "mode": "manual_only" },
          "cloudKitSync": { "enabled": false, "autoSyncEnabled": true },
          "localAgent": { "schemaVersion": 2, "enabled": true, "allowedApps": [], "maxLimit": 25, "protections": { "blockOTPCodes": true, "blockFinancialAlerts": true, "redactSensitiveDetails": true, "redactContacts": true }, "blockedWords": [], "appOverrides": {} }
        }
        """
        XCTAssertThrowsError(try PrivacyPolicyCodec.decodeAndValidate(Data(smuggledIOS.utf8), expectedPlatform: .iOS)) { error in
            XCTAssertEqual(error as? PrivacyPolicyCodec.CodecError, .localAgentNotSupportedOnPlatform(.iOS))
        }
    }

    // MARK: - Runtime Drift Evaluator

    func testHealthyMacOSStateHasZeroDriftEvenWithoutOptionalFullDiskAccess() {
        let policy = AgentReadPolicy.defaultSecure(enabled: false)
        let digest = PrivacyPolicyCodec.policyDigest(policy)
        let spec = PrivacyPolicySpec(
            platform: .macOS,
            capture: CapturePrivacySpec(
                paused: false,
                enabledAppLabels: ["Messages"],
                automaticRecovery: true,
                silentDatabaseRecoveryEnabled: true
            ),
            cloudKitSync: CloudKitSyncPrivacySpec(enabled: false, autoSyncEnabled: true),
            localAgent: LocalAgentPrivacySpec(from: policy)
        )
        let status = PrivacyRuntimeStatus(
            probedAt: 1_760_000_000,
            platform: .macOS,
            captureReady: true,
            capturePaused: false,
            accessibilityGranted: true,
            fullDiskAccessGranted: false, // Optional FDA not granted — must NOT emit false-positive drift!
            silentDatabaseRecoveryActive: false,
            fileSecurity: [
                PrivacyFileSecurityStatus(fileName: "capture.db", exists: true, posixPermissions: 0o600),
                PrivacyFileSecurityStatus(fileName: "settings.json", exists: true, posixPermissions: 0o600),
                PrivacyFileSecurityStatus(fileName: "agent-access.json", exists: true, posixPermissions: 0o600)
            ],
            cloudKitEntitled: true,
            cloudKitAccountStatus: .available,
            localDevicePaired: false,
            agentPolicyOnDiskDigest: digest,
            agentPolicyInMemoryDigest: digest
        )

        let report = PrivacyDriftEvaluator.evaluate(spec: spec, status: status, now: 1_760_000_000)
        XCTAssertTrue(report.items.isEmpty)
        XCTAssertFalse(report.hasIssues)
    }

    func testDriftEvaluatorDetectsAllMacOSAndSyncDriftClasses() {
        let now: Double = 1_760_000_000
        let stalePeer = SyncDeviceRecord(
            deviceID: "iphone-stale",
            displayName: "Old iPhone",
            platform: .iphone,
            status: .paired,
            pairedAt: now - (30 * 86_400),
            lastSyncedAt: now - (20 * 86_400)
        )
        let spec = PrivacyPolicySpec(
            platform: .macOS,
            capture: CapturePrivacySpec(
                paused: false,
                enabledAppLabels: ["Messages"],
                automaticRecovery: true,
                silentDatabaseRecoveryEnabled: false
            ),
            cloudKitSync: CloudKitSyncPrivacySpec(enabled: true, autoSyncEnabled: true),
            localAgent: LocalAgentPrivacySpec(
                schemaVersion: 1,
                enabled: true,
                allowedApps: nil // Legacy v1 unrestricted!
            )
        )
        let status = PrivacyRuntimeStatus(
            probedAt: now,
            platform: .macOS,
            captureReady: true,
            capturePaused: false,
            accessibilityGranted: false,
            fullDiskAccessGranted: true, // OS still grants FDA while silentDatabaseRecoveryEnabled == false
            fileSecurity: [
                PrivacyFileSecurityStatus(fileName: "agent-access.json", exists: true, posixPermissions: 0o644)
            ],
            cloudKitEntitled: false,
            cloudKitAccountStatus: .unentitled,
            localDeviceID: "mac-local",
            localDevicePaired: true,
            syncDevices: [stalePeer],
            lastSyncError: "Network timeout",
            agentPolicyOnDiskDigest: "aaa",
            agentPolicyInMemoryDigest: "bbb"
        )

        let report = PrivacyDriftEvaluator.evaluate(spec: spec, status: status, now: now)
        let kinds = Set(report.items.map(\.kind))

        XCTAssertTrue(report.hasCritical)
        XCTAssertTrue(report.hasIssues)
        XCTAssertTrue(kinds.contains(.accessibilityRevoked))
        XCTAssertTrue(kinds.contains(.fullDiskAccessPolicyMismatch))
        XCTAssertTrue(kinds.contains(.cloudKitUnentitled))
        XCTAssertTrue(kinds.contains(.syncError))
        XCTAssertTrue(kinds.contains(.stalePairedPeer))
        XCTAssertTrue(kinds.contains(.filePermissionsTooOpen))
        XCTAssertTrue(kinds.contains(.agentPolicyOnDiskDigestDrift))
        XCTAssertTrue(kinds.contains(.legacyUnrestrictedAgentAllowlist))

        // Verify FDA mismatch is calm `.info` (not warning/critical)
        let fdaItem = report.items.first(where: { $0.kind == .fullDiskAccessPolicyMismatch })
        XCTAssertEqual(fdaItem?.severity, .info)
        XCTAssertEqual(fdaItem?.action, .openFullDiskAccessSettings)
    }

    func testDriftEvaluatorSurfacesRemoteCloudSnapshotNoticeAfterRevokeAndAccountUnavailable() {
        let now: Double = 1_760_000_000

        // 1. Revoked after prior sync -> info notice (#231), hasIssues stays false.
        let localOnlySpec = PrivacyPolicyProjection.projectIOS(
            paused: false,
            enabledAppLabels: ["Messages"],
            syncPaired: false,
            autoSyncEnabled: true,
            localPrunedBefore: nil
        )
        let revokedStatus = PrivacyRuntimeStatus(
            probedAt: now,
            platform: .iOS,
            cloudKitEntitled: true,
            cloudKitAccountStatus: .available,
            localDeviceID: "ios-1",
            localDevicePaired: false,
            localDeviceRevokedAt: now - 3600,
            localDeviceLastSyncedAt: now - 7200
        )
        let revokedReport = PrivacyDriftEvaluator.evaluate(spec: localOnlySpec, status: revokedStatus, now: now)
        XCTAssertEqual(revokedReport.items.map(\.kind), [.remoteCloudSnapshotRetained])
        XCTAssertFalse(revokedReport.hasIssues)

        // 2. Sync enabled while iCloud signed out -> warning.
        var syncSpec = localOnlySpec
        syncSpec.cloudKitSync.enabled = true
        let signedOutStatus = PrivacyRuntimeStatus(
            probedAt: now,
            platform: .iOS,
            cloudKitEntitled: true,
            cloudKitAccountStatus: .noAccount,
            localDeviceID: "ios-1",
            localDevicePaired: true
        )
        let signedOutReport = PrivacyDriftEvaluator.evaluate(spec: syncSpec, status: signedOutStatus, now: now)
        XCTAssertEqual(signedOutReport.items.map(\.kind), [.cloudKitAccountUnavailable])
        XCTAssertTrue(signedOutReport.hasWarnings)
        XCTAssertTrue(signedOutReport.hasIssues)
    }

    // MARK: - Plan / Diff Engine (All 6 Widening Gates)

    func testPlannerRequiresConfirmationOnAllWideningGatesAndNeverBlocksTightening() {
        let base = PrivacyPolicySpec(
            platform: .macOS,
            capture: CapturePrivacySpec(
                paused: false,
                enabledAppLabels: ["Messages"],
                automaticRecovery: true,
                silentDatabaseRecoveryEnabled: false
            ),
            cloudKitSync: CloudKitSyncPrivacySpec(enabled: false, autoSyncEnabled: true),
            localAgent: LocalAgentPrivacySpec(
                schemaVersion: 2,
                enabled: false,
                allowedApps: ["Slack"],
                allowedWorkspaceIDs: ["ws-1"],
                maxLimit: 25,
                maxLookbackHours: 168,
                protections: AgentProtectionFlags(),
                blockedWords: ["salary"],
                appOverrides: ["Slack": AgentAppPolicyOverride(fields: .titleOnly)]
            )
        )

        // Gate 1: CloudKit Sync enable
        var enableSync = base
        enableSync.cloudKitSync.enabled = true
        let syncPlan = PrivacyPolicyPlanner.plan(current: base, proposed: enableSync)
        XCTAssertEqual(syncPlan.overallDirection, .widening)
        XCTAssertTrue(syncPlan.requiresConfirmation)
        XCTAssertEqual(syncPlan.irreversibility, .remoteCopyRemains)
        XCTAssertTrue(syncPlan.disclosures.contains(.cloudKitPrivateDBBoundary))
        XCTAssertTrue(syncPlan.disclosures.contains(.cloudKitHideRulesSync))
        XCTAssertTrue(syncPlan.disclosures.contains(.cloudKitRemoteSnapshotRetention))

        // Gate 1 tightening: disabling sync after prior sync never blocks revocation, still notes remoteCopyRemains.
        let disableSyncPlan = PrivacyPolicyPlanner.plan(current: enableSync, proposed: base, hasPreviouslySynced: true)
        XCTAssertEqual(disableSyncPlan.overallDirection, .tightening)
        XCTAssertFalse(disableSyncPlan.requiresConfirmation)
        XCTAssertEqual(disableSyncPlan.irreversibility, .remoteCopyRemains)
        XCTAssertTrue(disableSyncPlan.disclosures.contains(.cloudKitRemoteSnapshotRetention))

        // Gate 2: Silent database recovery (FDA) enable
        var enableFDA = base
        enableFDA.capture.silentDatabaseRecoveryEnabled = true
        let fdaPlan = PrivacyPolicyPlanner.plan(current: base, proposed: enableFDA)
        XCTAssertEqual(fdaPlan.overallDirection, .widening)
        XCTAssertTrue(fdaPlan.requiresConfirmation)
        XCTAssertTrue(fdaPlan.disclosures.contains(.fullDiskAccessScope))

        // Gate 3: Local AI enable
        var enableAI = base
        enableAI.localAgent?.enabled = true
        let aiPlan = PrivacyPolicyPlanner.plan(current: base, proposed: enableAI)
        XCTAssertEqual(aiPlan.overallDirection, .widening)
        XCTAssertTrue(aiPlan.requiresConfirmation)
        XCTAssertEqual(aiPlan.irreversibility, .downstreamIrreversible)
        XCTAssertTrue(aiPlan.disclosures.contains(.localAgentDownstreamLLMIrreversible))
        XCTAssertTrue(aiPlan.disclosures.contains(.thirdPartyPIIConsideration))

        // Gate 4: Widen allowed apps, fields, lookback, limit, workspaces
        var widenScope = enableAI
        widenScope.localAgent?.allowedApps = ["Slack", "Messages"]
        widenScope.localAgent?.allowedWorkspaceIDs = nil
        widenScope.localAgent?.maxLookbackHours = nil
        widenScope.localAgent?.maxLimit = 100
        widenScope.localAgent?.appOverrides["slack"] = AgentAppPolicyOverride(fields: .all)
        let scopePlan = PrivacyPolicyPlanner.plan(current: enableAI, proposed: widenScope)
        XCTAssertEqual(scopePlan.overallDirection, .widening)
        XCTAssertTrue(scopePlan.requiresConfirmation)
        XCTAssertEqual(scopePlan.wideningChanges.count, 5)

        // Gate 5: Disable safeguards & remove blocked words
        var weakenSafeguards = enableAI
        weakenSafeguards.localAgent?.protections.blockOTPCodes = false
        weakenSafeguards.localAgent?.protections.redactContacts = false
        weakenSafeguards.localAgent?.blockedWords = []
        let safeguardPlan = PrivacyPolicyPlanner.plan(current: enableAI, proposed: weakenSafeguards)
        XCTAssertEqual(safeguardPlan.overallDirection, .widening)
        XCTAssertTrue(safeguardPlan.requiresConfirmation)
        XCTAssertTrue(safeguardPlan.disclosures.contains(.safeguardDisabledWarning))

        // Gate 6: Mixed swap (remove Slack + add WhatsApp) MUST still require confirmation!
        var swapped = enableAI
        swapped.localAgent?.allowedApps = ["WhatsApp"]
        let swapPlan = PrivacyPolicyPlanner.plan(current: enableAI, proposed: swapped)
        XCTAssertEqual(swapPlan.overallDirection, .widening)
        XCTAssertTrue(swapPlan.requiresConfirmation)
        XCTAssertEqual(swapPlan.wideningChanges.count, 1)
        XCTAssertEqual(swapPlan.tighteningChanges.count, 1)
    }

    // MARK: - Model-Based State-Space Invariant Sweep

    func testModelBasedStateSpaceInvariantsHoldAcrossAllGateTransitions() {
        let bools = [false, true]
        let allowlists: [[String]?] = [[], ["Slack"], ["Messages", "Slack"], nil]
        let lookbacks: [Int?] = [24, 168, nil]

        var macStates: [PrivacyPolicySpec] = []
        for sync in bools {
            for autoSync in bools {
                for agentOn in bools {
                    for apps in allowlists {
                        for allProt in bools {
                            for lookback in lookbacks {
                                let spec = PrivacyPolicySpec(
                                    platform: .macOS,
                                    capture: CapturePrivacySpec(
                                        paused: false,
                                        enabledAppLabels: ["Messages", "Slack"],
                                        automaticRecovery: true,
                                        silentDatabaseRecoveryEnabled: true
                                    ),
                                    cloudKitSync: CloudKitSyncPrivacySpec(enabled: sync, autoSyncEnabled: autoSync),
                                    localAgent: LocalAgentPrivacySpec(
                                        schemaVersion: apps == nil ? 1 : 2,
                                        enabled: agentOn,
                                        allowedApps: apps,
                                        maxLimit: 25,
                                        maxLookbackHours: lookback,
                                        protections: allProt ? AgentProtectionFlags() : .allOff,
                                        blockedWords: ["salary"]
                                    )
                                )
                                macStates.append(spec)
                            }
                        }
                    }
                }
            }
        }

        // Check every state against every preset transition + sample pair transitions.
        for state in macStates {
            for preset in PrivacyPosturePreset.selectablePresets(for: .macOS) {
                let next = PrivacyPolicyProjection.applyingPreset(preset, to: state)
                let plan = PrivacyPolicyPlanner.plan(current: state, proposed: next)

                // Invariant 1: NoSilentWidening
                if !plan.wideningChanges.isEmpty {
                    XCTAssertEqual(plan.overallDirection, .widening)
                    XCTAssertTrue(plan.requiresConfirmation, "Widening transition must always require confirmation.")
                }

                // Invariant 2: TighteningNeverWipesRules
                if preset == .strictLocalOnly || preset == .privateAppleSync {
                    XCTAssertEqual(next.localAgent?.enabled, false)
                    XCTAssertEqual(next.localAgent?.allowedApps, state.localAgent?.allowedApps)
                    XCTAssertEqual(next.localAgent?.blockedWords, state.localAgent?.blockedWords)
                    XCTAssertEqual(next.localAgent?.appOverrides, state.localAgent?.appOverrides)
                }

                // Invariant 3: Applying a preset never activates legacy v1 nil allowlist
                if next.localAgent?.enabled == true {
                    XCTAssertNotNil(next.localAgent?.allowedApps)
                }
            }
        }

        // Invariant 4: iOSNeverExposesLocalAgent across all iOS states & presets
        for sync in bools {
            for autoSync in bools {
                let iosSpec = PrivacyPolicyProjection.projectIOS(
                    paused: false,
                    enabledAppLabels: ["Messages"],
                    syncPaired: sync,
                    autoSyncEnabled: autoSync,
                    localPrunedBefore: nil,
                    platform: .iOS
                )
                XCTAssertNil(iosSpec.localAgent)
                let status = PrivacyRuntimeStatus(platform: .iOS, cloudKitEntitled: true, cloudKitAccountStatus: .available, localDevicePaired: sync)
                let report = PrivacyDriftEvaluator.evaluate(spec: iosSpec, status: status)
                XCTAssertFalse(report.items.contains(where: { $0.gate == .localAgent }))

                for preset in PrivacyPosturePreset.allCases {
                    let next = PrivacyPolicyProjection.applyingPreset(preset, to: iosSpec)
                    XCTAssertNil(next.localAgent, "iOS preset transition must never introduce localAgent.")
                    let plan = PrivacyPolicyPlanner.plan(current: iosSpec, proposed: next)
                    XCTAssertFalse(plan.changes.contains(where: { $0.gate == .localAgent }))
                }
            }
        }
    }

    // MARK: - Regression Tests (#339, CLI/DTO Redaction Parity, macOS DB 0600 Hardening)

    func testIssue339SearchPeopleAndReadServiceFailClosedWhenAllowlistIsEmpty() throws {
        let dbURL = directory.appendingPathComponent("issue339.db")
        let writer = try CaptureStore(path: dbURL.path)
        let now: Double = 1_760_000_000

        let (obsID, _, _) = try writer.recordDirectObservation(
            sourceID: "mac-1:notificationcenter",
            originDeviceID: "mac-1",
            appLabel: "Slack",
            title: "Maya Lin",
            subtitle: "",
            body: "Reach me at maya@acme.example",
            capturedAt: now - 30,
            origin: .mac,
            channel: .macosAX
        )
        let personID = try writer.createPerson(name: "Maya Lin", linking: obsID)
        try writer.addIdentity(person: personID, platform: "Slack", identifier: "maya@acme.example")

        let roStore = try CaptureStore(readOnlyPath: dbURL.path)
        let emptyAllowlistPolicy = AgentReadPolicy.defaultSecure(enabled: true)
        XCTAssertEqual(emptyAllowlistPolicy.allowedApps, [])

        // Direct NotifdexReadService.people() must return empty when allowedApps == [].
        let service = NotifdexReadService(store: roStore, policy: emptyAllowlistPolicy)
        XCTAssertTrue(try service.people().isEmpty, "#339: empty allowlist must block people() reads.")

        // MCP search_people must return isError=true and never leak Maya Lin.
        let handler = AgentMCPHandler(readService: service, nowProvider: { now })
        let req: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 42,
            "method": "tools/call",
            "params": ["name": "search_people", "arguments": ["query": "Maya"]]
        ]
        let respData = try XCTUnwrap(handler.handleMessageData(try JSONSerialization.data(withJSONObject: req)))
        let resp = try XCTUnwrap(JSONSerialization.jsonObject(with: respData) as? [String: Any])
        let result = try XCTUnwrap(resp["result"] as? [String: Any])
        XCTAssertEqual(result["isError"] as? Bool, true, "#339: search_people must not bypass empty allowlist.")
        let text = try XCTUnwrap((result["content"] as? [[String: Any]])?.first?["text"] as? String)
        XCTAssertFalse(text.contains("Maya Lin"))
    }

    func testSharedEvaluatedDTOAppliesFieldVisibilityAndInlineRedactionForCLIAndMCP() throws {
        let dbURL = directory.appendingPathComponent("cli-redaction.db")
        let writer = try CaptureStore(path: dbURL.path)
        let now: Double = 1_760_000_000

        _ = try writer.recordDirectObservation(
            sourceID: "mac-1:notificationcenter",
            originDeviceID: "mac-1",
            appLabel: "Slack",
            title: "Call +1-555-019-2834",
            subtitle: "Private subtitle",
            body: "Email maya@acme.example",
            capturedAt: now - 10,
            origin: .mac,
            channel: .macosAX
        )

        let roStore = try CaptureStore(readOnlyPath: dbURL.path)
        let policy = AgentReadPolicy(
            enabled: true,
            allowedApps: ["Slack"],
            maxLimit: 10,
            maxLookbackHours: 24,
            protections: AgentProtectionFlags(),
            appOverrides: [
                "Slack": AgentAppPolicyOverride(fields: .titleOnly)
            ]
        )
        let service = NotifdexReadService(store: roStore, policy: policy)
        let paged = try service.queryEvaluated(AgentReadQuery(scope: .inbox()), now: now)
        let dtos = paged.allowed.map(AgentNotificationDTO.make(from:))

        XCTAssertEqual(dtos.count, 1)
        XCTAssertTrue(dtos[0].title.contains("[phone redacted]"))
        XCTAssertFalse(dtos[0].title.contains("555-019-2834"))
        XCTAssertEqual(dtos[0].subtitle, "")
        XCTAssertEqual(dtos[0].body, "")
        XCTAssertEqual(dtos[0].hiddenFields, ["subtitle", "body"])
    }

    #if os(macOS)
    func testCaptureStoreReHardensExistingDatabasePermissionsTo0600OnMacOS() throws {
        let dbURL = directory.appendingPathComponent("perms.db")
        do {
            _ = try CaptureStore(path: dbURL.path)
        }
        // Simulate a copied or externally widened DB file (0644).
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: dbURL.path)
        let before = (try FileManager.default.attributesOfItem(atPath: dbURL.path)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(before, 0o644)

        // Re-opening CaptureStore on macOS must re-harden to 0600.
        _ = try CaptureStore(path: dbURL.path)
        let after = (try FileManager.default.attributesOfItem(atPath: dbURL.path)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(after, 0o600)
    }
    #endif

    // MARK: - TLA+ Trace & Action Parity TDD (mirrors spec/PrivacyControlPlane.tla 1-to-1)

    private struct TLAState: Hashable {
        enum SyncMode: Int, CaseIterable { case off = 0, manual = 1, auto = 2 }
        enum AllowlistMode: Int, CaseIterable { case empty = 0, explicit = 1, legacyUnrestricted = 2 }
        enum CKStatus: Int, CaseIterable { case available = 0, accountUnavailable = 1, unentitled = 2 }
        enum FileHealth: Int, CaseIterable { case healthy = 0, permsTooOpen = 1, diskDigestDrift = 2 }
        enum PendingPlan: Int, CaseIterable {
            case none = 0
            case enableSync = 1
            case enableAutoSync = 2
            case enableFDASilent = 3
            case enableAgent = 4
            case widenAllowlist = 5
            case disableSafeguards = 6
            case importLegacyUnrestricted = 7

            var isHighRisk: Bool {
                self == .disableSafeguards || self == .importLegacyUnrestricted
            }
        }

        var platform: PrivacyPlatform
        var fdaSilentRecovery: Bool
        var syncMode: SyncMode
        var localAgentEnabled: Bool
        var allowlistMode: AllowlistMode
        var safeguardsAllOn: Bool
        var axGranted: Bool
        var fdaOSGranted: Bool
        var cloudKitStatus: CKStatus
        var hasPreviouslySynced: Bool
        var remoteSnapshotRetained: Bool
        var localFileHealth: FileHealth
        var pendingPlan: PendingPlan
        var pendingAcked: Bool

        func toSpec() -> PrivacyPolicySpec {
            if platform == .iOS {
                return PrivacyPolicyProjection.projectIOS(
                    paused: false,
                    enabledAppLabels: ["Messages"],
                    syncPaired: syncMode != .off,
                    autoSyncEnabled: syncMode == .auto,
                    localPrunedBefore: nil,
                    platform: .iOS
                )
            }
            var settings = CaptureSettings(sourceID: "tla-mac")
            settings.paused = false
            settings.silentDatabaseRecoveryEnabled = fdaSilentRecovery
            let allowedApps: Set<String>? = switch allowlistMode {
            case .empty: []
            case .explicit: ["Slack"]
            case .legacyUnrestricted: nil
            }
            let policy = AgentReadPolicy(
                schemaVersion: allowlistMode == .legacyUnrestricted ? 1 : 2,
                enabled: localAgentEnabled,
                allowedApps: allowedApps,
                maxLimit: 25,
                maxLookbackHours: 168,
                protections: safeguardsAllOn ? AgentProtectionFlags() : .allOff,
                blockedWords: ["salary"]
            )
            return PrivacyPolicyProjection.projectMacOS(
                captureSettings: settings,
                syncPaired: syncMode != .off,
                autoSyncEnabled: syncMode == .auto,
                localPrunedBefore: nil,
                agentPolicy: policy
            )
        }

        func toRuntimeStatus(for spec: PrivacyPolicySpec, now: Double) -> PrivacyRuntimeStatus {
            let ckEntitled = cloudKitStatus != .unentitled
            let ckAccount: PrivacyCloudKitAccountStatus = switch cloudKitStatus {
            case .available: .available
            case .accountUnavailable: .noAccount
            case .unentitled: .unentitled
            }
            let inMemoryDigest = spec.localAgent.map { PrivacyPolicyCodec.policyDigest($0.toAgentReadPolicy()) }
            let onDiskDigest: String? = if platform == .macOS {
                localFileHealth == .diskDigestDrift ? "tampered-disk-digest" : inMemoryDigest
            } else {
                nil
            }
            let fileSec: [PrivacyFileSecurityStatus] = if platform == .macOS {
                [
                    PrivacyFileSecurityStatus(
                        fileName: "agent-access.json",
                        exists: true,
                        posixPermissions: localFileHealth == .permsTooOpen ? 0o644 : 0o600
                    )
                ]
            } else {
                []
            }

            return PrivacyRuntimeStatus(
                probedAt: now,
                platform: platform,
                captureReady: true,
                capturePaused: false,
                accessibilityGranted: platform == .macOS ? axGranted : nil,
                fullDiskAccessGranted: platform == .macOS ? fdaOSGranted : nil,
                silentDatabaseRecoveryActive: platform == .macOS && fdaOSGranted && fdaSilentRecovery,
                fileSecurity: fileSec,
                cloudKitEntitled: ckEntitled,
                cloudKitAccountStatus: ckAccount,
                localDeviceID: "local-dev",
                localDevicePaired: syncMode != .off,
                localDeviceRevokedAt: (syncMode == .off && hasPreviouslySynced) ? (now - 60) : nil,
                localDeviceLastSyncedAt: hasPreviouslySynced ? (now - 120) : nil,
                autoSyncActive: syncMode == .auto && ckEntitled && ckAccount == .available,
                agentPolicyOnDiskDigest: onDiskDigest,
                agentPolicyInMemoryDigest: inMemoryDigest
            )
        }
    }

    private func tlaNextStates(
        from s: TLAState,
        allowSilentWideningBug: Bool = false,
        allowUnackedHighRiskBug: Bool = false,
        allowRuleWipeOnTightenBug: Bool = false
    ) -> [TLAState] {
        var next: [TLAState] = []

        // 1. ProposeChange(p)
        if s.pendingPlan == .none {
            for p in TLAState.PendingPlan.allCases where p != .none {
                let canPropose: Bool = switch p {
                case .none: false
                case .enableSync: s.syncMode == .off
                case .enableAutoSync: s.syncMode == .manual
                case .enableFDASilent: s.platform == .macOS && !s.fdaSilentRecovery
                case .enableAgent: s.platform == .macOS && !s.localAgentEnabled
                case .widenAllowlist: s.platform == .macOS && s.allowlistMode == .empty
                case .disableSafeguards: s.platform == .macOS && s.safeguardsAllOn
                case .importLegacyUnrestricted: s.platform == .macOS && s.allowlistMode != .legacyUnrestricted
                }
                if canPropose {
                    var n = s
                    n.pendingPlan = p
                    n.pendingAcked = false
                    next.append(n)
                }
            }
        }

        // Negative-mutation hook: bypass confirmation gate to verify invariant detects silent widening.
        if allowSilentWideningBug && s.pendingPlan == .none && s.syncMode == .off {
            var buggy = s
            buggy.syncMode = .auto
            next.append(buggy)
        }

        // 2. AcknowledgeHighRiskPlan
        if s.pendingPlan.isHighRisk && !s.pendingAcked {
            var n = s
            n.pendingAcked = true
            next.append(n)
        }

        // 3. CancelPlan
        if s.pendingPlan != .none {
            var n = s
            n.pendingPlan = .none
            n.pendingAcked = false
            next.append(n)
        }

        // 4. ConfirmWideningPlan
        if s.pendingPlan != .none && (allowUnackedHighRiskBug || !s.pendingPlan.isHighRisk || s.pendingAcked) {
            var n = s
            switch s.pendingPlan {
            case .none: break
            case .enableSync, .enableAutoSync: n.syncMode = .auto
            case .enableFDASilent: n.fdaSilentRecovery = true
            case .enableAgent: n.localAgentEnabled = true
            case .widenAllowlist: n.allowlistMode = .explicit
            case .disableSafeguards: n.safeguardsAllOn = false
            case .importLegacyUnrestricted: n.allowlistMode = .legacyUnrestricted
            }
            n.pendingPlan = .none
            n.pendingAcked = false
            next.append(n)
        }

        // 5. ApplyTightening (immediate, non-destructive)
        if s.pendingPlan == .none {
            if s.syncMode != .off {
                var n = s; n.syncMode = .off; next.append(n)
            }
            if s.syncMode == .auto {
                var n = s; n.syncMode = .manual; next.append(n)
            }
            if s.platform == .macOS && s.fdaSilentRecovery {
                var n = s; n.fdaSilentRecovery = false; next.append(n)
            }
            if s.platform == .macOS && s.localAgentEnabled {
                var n = s
                n.localAgentEnabled = false
                if allowRuleWipeOnTightenBug && s.allowlistMode == .explicit {
                    n.allowlistMode = .empty
                }
                next.append(n)
            }
            if s.platform == .macOS && s.allowlistMode == .explicit {
                var n = s; n.allowlistMode = .empty; next.append(n)
            }
            if s.platform == .macOS && !s.safeguardsAllOn {
                var n = s; n.safeguardsAllOn = true; next.append(n)
            }
        }

        // 6. CompleteCloudKitSync
        if s.syncMode != .off && s.cloudKitStatus == .available && !s.hasPreviouslySynced {
            var n = s
            n.hasPreviouslySynced = true
            n.remoteSnapshotRetained = true
            next.append(n)
        }

        // 7. ExternalOSOrDiskFault
        if s.platform == .macOS && s.axGranted {
            var n = s; n.axGranted = false; next.append(n)
        }
        if s.platform == .macOS {
            var n = s; n.fdaOSGranted.toggle(); next.append(n)
        }
        for ck in [TLAState.CKStatus.accountUnavailable, .unentitled] where s.cloudKitStatus != ck {
            var n = s; n.cloudKitStatus = ck; next.append(n)
        }
        if s.platform == .macOS {
            for fh in [TLAState.FileHealth.permsTooOpen, .diskDigestDrift] where s.localFileHealth != fh {
                var n = s; n.localFileHealth = fh; next.append(n)
            }
        }

        // 8. ReconcileDrift
        if s.platform == .macOS && !s.axGranted {
            var n = s; n.axGranted = true; next.append(n)
        }
        if s.cloudKitStatus != .available {
            var n = s; n.cloudKitStatus = .available; next.append(n)
        }
        if s.pendingPlan == .none && s.syncMode != .off && s.cloudKitStatus == .unentitled {
            var n = s; n.syncMode = .off; next.append(n)
        }
        if s.platform == .macOS && s.localFileHealth != .healthy {
            var n = s; n.localFileHealth = .healthy; next.append(n)
        }
        if s.pendingPlan == .none && s.platform == .macOS && s.allowlistMode == .legacyUnrestricted {
            var n = s; n.allowlistMode = .empty; next.append(n)
        }

        return next
    }

    private func runTLAModelBFS(
        allowSilentWideningBug: Bool = false,
        allowUnackedHighRiskBug: Bool = false,
        allowRuleWipeOnTightenBug: Bool = false
    ) -> (violation: String?, distinctStates: Int, transitions: Int, maxDepth: Int) {
        let now: Double = 1_760_000_000
        var initialStates: [TLAState] = []
        // iOS initial state
        initialStates.append(TLAState(
            platform: .iOS, fdaSilentRecovery: false, syncMode: .off, localAgentEnabled: false,
            allowlistMode: .empty, safeguardsAllOn: true, axGranted: true, fdaOSGranted: false,
            cloudKitStatus: .available, hasPreviouslySynced: false, remoteSnapshotRetained: false,
            localFileHealth: .healthy, pendingPlan: .none, pendingAcked: false
        ))
        // macOS initial states (fresh v2 + legacy v1, with/without optional OS FDA)
        for allowMode in [TLAState.AllowlistMode.empty, .legacyUnrestricted] {
            for fdaGranted in [false, true] {
                initialStates.append(TLAState(
                    platform: .macOS, fdaSilentRecovery: true, syncMode: .off, localAgentEnabled: false,
                    allowlistMode: allowMode, safeguardsAllOn: true, axGranted: true, fdaOSGranted: fdaGranted,
                    cloudKitStatus: .available, hasPreviouslySynced: false, remoteSnapshotRetained: false,
                    localFileHealth: .healthy, pendingPlan: .none, pendingAcked: false
                ))
            }
        }

        var visited = Set<TLAState>(initialStates)
        var queue: [(TLAState, Int)] = initialStates.map { ($0, 1) }
        var head = 0
        var transitions = 0
        var maxDepth = 1

        while head < queue.count {
            let (s, depth) = queue[head]
            head += 1
            if depth > maxDepth { maxDepth = depth }

            // Invariant 1: TypeOK (pendingAcked => high-risk pending plan)
            if s.pendingAcked && !s.pendingPlan.isHighRisk {
                return ("TypeOK(pendingAcked)", visited.count, transitions, maxDepth)
            }

            // Invariant 2: IOSPlatformIsolation
            if s.platform == .iOS {
                let iosPlans: Set<TLAState.PendingPlan> = [.none, .enableSync, .enableAutoSync]
                if s.localAgentEnabled || s.fdaSilentRecovery || s.allowlistMode != .empty
                    || !s.safeguardsAllOn || !s.axGranted || s.fdaOSGranted
                    || s.localFileHealth != .healthy || !iosPlans.contains(s.pendingPlan) || s.pendingAcked {
                    return ("IOSPlatformIsolation", visited.count, transitions, maxDepth)
                }
            }

            // Invariant 3: RemoteSnapshotHonesty
            if s.remoteSnapshotRetained != s.hasPreviouslySynced {
                return ("RemoteSnapshotHonesty", visited.count, transitions, maxDepth)
            }

            // Invariant 4: DriftDetectionSoundness (cross-checked 1-to-1 against REAL NotifdexCore!)
            let spec = s.toSpec()
            let status = s.toRuntimeStatus(for: spec, now: now)
            let report = PrivacyDriftEvaluator.evaluate(spec: spec, status: status, now: now)

            let expectedCritical = (s.syncMode != .off && s.cloudKitStatus == .unentitled)
                || (s.platform == .macOS && s.localFileHealth == .permsTooOpen)
                || (s.platform == .macOS && s.localFileHealth == .diskDigestDrift)
                || (s.platform == .macOS && s.allowlistMode == .legacyUnrestricted && s.localAgentEnabled)
            let expectedWarning = (s.platform == .macOS && !s.axGranted)
                || (s.syncMode != .off && s.cloudKitStatus == .accountUnavailable)
                || (s.platform == .macOS && s.allowlistMode == .legacyUnrestricted && !s.localAgentEnabled)
            let expectedIssue = expectedCritical || expectedWarning
            let expectedFDAMismatchInfo = (s.platform == .macOS && s.fdaOSGranted && !s.fdaSilentRecovery)
            let expectedRemoteSnapshotInfo = (s.syncMode == .off && s.remoteSnapshotRetained)

            if report.hasCritical != expectedCritical
                || report.hasWarnings != expectedWarning
                || report.hasIssues != expectedIssue
                || report.items.contains(where: { $0.kind == .fullDiskAccessPolicyMismatch }) != expectedFDAMismatchInfo
                || report.items.contains(where: { $0.kind == .remoteCloudSnapshotRetained }) != expectedRemoteSnapshotInfo {
                return ("DriftDetectionSoundness", visited.count, transitions, maxDepth)
            }
            if s.platform == .iOS && report.items.contains(where: { $0.gate == .localAgent }) {
                return ("IOSPlatformIsolation(Drift)", visited.count, transitions, maxDepth)
            }

            for n in tlaNextStates(
                from: s,
                allowSilentWideningBug: allowSilentWideningBug,
                allowUnackedHighRiskBug: allowUnackedHighRiskBug,
                allowRuleWipeOnTightenBug: allowRuleWipeOnTightenBug
            ) {
                transitions += 1

                let isWidening = n.syncMode.rawValue > s.syncMode.rawValue
                    || (!s.fdaSilentRecovery && n.fdaSilentRecovery)
                    || (!s.localAgentEnabled && n.localAgentEnabled)
                    || n.allowlistMode.rawValue > s.allowlistMode.rawValue
                    || (s.safeguardsAllOn && !n.safeguardsAllOn)
                let isHighRisk = (s.safeguardsAllOn && !n.safeguardsAllOn)
                    || (s.allowlistMode != .legacyUnrestricted && n.allowlistMode == .legacyUnrestricted)

                // Property 5: NoSilentWidening
                if isWidening && (s.pendingPlan == .none || n.pendingPlan != .none) {
                    return ("NoSilentWidening", visited.count, transitions, maxDepth)
                }

                // Property 6: HighRiskWideningRequiresAck
                if isHighRisk && (!s.pendingPlan.isHighRisk || !s.pendingAcked || n.pendingPlan != .none) {
                    return ("HighRiskWideningRequiresAck", visited.count, transitions, maxDepth)
                }

                // Property 7: TighteningPreservesCuratedRules
                if s.localAgentEnabled && !n.localAgentEnabled {
                    if n.allowlistMode != s.allowlistMode || n.safeguardsAllOn != s.safeguardsAllOn {
                        return ("TighteningPreservesCuratedRules", visited.count, transitions, maxDepth)
                    }
                }

                // Cross-check real PrivacyPolicyPlanner parity whenever the spec itself changed!
                if n.syncMode != s.syncMode
                    || n.fdaSilentRecovery != s.fdaSilentRecovery
                    || n.localAgentEnabled != s.localAgentEnabled
                    || n.allowlistMode != s.allowlistMode
                    || n.safeguardsAllOn != s.safeguardsAllOn {
                    let nextSpec = n.toSpec()
                    let plan = PrivacyPolicyPlanner.plan(
                        current: spec,
                        proposed: nextSpec,
                        hasPreviouslySynced: s.hasPreviouslySynced
                    )
                    if isWidening && (!plan.requiresConfirmation || plan.overallDirection != .widening) {
                        return ("PlannerParity(NoSilentWidening)", visited.count, transitions, maxDepth)
                    }
                    if !isWidening && plan.requiresConfirmation {
                        return ("PlannerParity(FrictionlessTightening)", visited.count, transitions, maxDepth)
                    }
                    if isHighRisk {
                        let hasHighRiskDisclosure = plan.disclosures.contains(.safeguardDisabledWarning)
                            || plan.disclosures.contains(.legacyUnrestrictedMigration)
                        if !hasHighRiskDisclosure {
                            return ("PlannerParity(HighRiskDisclosure)", visited.count, transitions, maxDepth)
                        }
                    }
                }

                if visited.insert(n).inserted {
                    queue.append((n, depth + 1))
                }
            }
        }
        return (nil, visited.count, transitions, maxDepth)
    }

    func testTLAPrivacyControlPlaneExhaustiveParityAndNegativeMutation() {
        // 1. Exhaustive BFS over the exact spec/PrivacyControlPlane.tla model cross-checked
        //    against live NotifdexCore PrivacyPolicyProjection, PrivacyPolicyPlanner, and PrivacyDriftEvaluator.
        let clean = runTLAModelBFS()
        print("TLA+ PrivacyControlPlane parity BFS: distinctStates=\(clean.distinctStates), transitions=\(clean.transitions), maxDepth=\(clean.maxDepth)")
        XCTAssertNil(clean.violation, "TLA+ invariant/parity violation: \(clean.violation ?? "")")
        XCTAssertGreaterThan(clean.distinctStates, 1_000, "Model must explore non-trivial state space.")
        XCTAssertLessThan(clean.distinctStates, 100_000, "Model state space must stay fast for TLC -workers 1 in CI.")

        // 2. Negative-mutation checks: each safety property must detect its corresponding bug.
        XCTAssertEqual(runTLAModelBFS(allowSilentWideningBug: true).violation, "NoSilentWidening")
        XCTAssertEqual(runTLAModelBFS(allowUnackedHighRiskBug: true).violation, "HighRiskWideningRequiresAck")
        XCTAssertEqual(runTLAModelBFS(allowRuleWipeOnTightenBug: true).violation, "TighteningPreservesCuratedRules")
    }
}
