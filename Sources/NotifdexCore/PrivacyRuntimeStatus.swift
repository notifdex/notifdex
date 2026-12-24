import Foundation

// MARK: - Privacy Runtime Status & Drift Detection (Issue #356)
// Pure value types and deterministic drift evaluator over live macOS/iOS runtime probes.
// All macOS-only user-facing strings are strictly gated behind `#if os(macOS)` so iOS/watchOS
// binaries contain zero macOS-only terminology (App Review 5.1.2(i)).

public enum PrivacyCloudKitAccountStatus: String, Codable, Equatable, Sendable {
    case available
    case noAccount = "no_account"
    case restricted
    case temporarilyUnavailable = "temporarily_unavailable"
    case couldNotDetermine = "could_not_determine"
    case unentitled
    case notProbed = "not_probed"

    public var isHealthy: Bool {
        self == .available
    }

    public var displayLabel: String {
        switch self {
        case .available:
            return "iCloud available"
        case .noAccount:
            return "Signed out of iCloud"
        case .restricted:
            return "iCloud restricted"
        case .temporarilyUnavailable:
            return "iCloud temporarily unavailable"
        case .couldNotDetermine:
            return "iCloud status unavailable"
        case .unentitled:
            return "Build lacks iCloud entitlement"
        case .notProbed:
            return "Not checked yet"
        }
    }
}

public struct PrivacyFileSecurityStatus: Codable, Equatable, Sendable {
    public let fileName: String
    public let exists: Bool
    /// POSIX permission bits (e.g. `0o600`) on macOS; `nil` when not applicable.
    public let posixPermissions: UInt16?

    public init(fileName: String, exists: Bool, posixPermissions: UInt16? = nil) {
        self.fileName = fileName
        self.exists = exists
        self.posixPermissions = posixPermissions
    }

    public var isTooPermissive: Bool {
        guard exists, let mode = posixPermissions else { return false }
        return (mode & 0o077) != 0
    }

    public var formattedOctalMode: String? {
        posixPermissions.map { String(format: "%04o", $0 & 0o7777) }
    }
}

public struct PrivacyAuditSummary: Codable, Equatable, Sendable {
    public let auditDatabasePresent: Bool
    public let queryCountLast7Days: Int
    public let lastQueryAt: Double?
    public let recentClientNames: [String]

    public init(
        auditDatabasePresent: Bool = false,
        queryCountLast7Days: Int = 0,
        lastQueryAt: Double? = nil,
        recentClientNames: [String] = []
    ) {
        self.auditDatabasePresent = auditDatabasePresent
        self.queryCountLast7Days = max(0, queryCountLast7Days)
        self.lastQueryAt = lastQueryAt
        self.recentClientNames = recentClientNames
    }
}

public struct PrivacyRuntimeStatus: Codable, Equatable, Sendable {
    /// Apple's OS-level opt-in crash reporting boundary (TestFlight / App Store Connect Organizer).
    public static var crashReportingBoundary: String {
        PrivacyCrashBoundary.appleOptInCrashReportingSummary
    }

    public var probedAt: Double
    public var platform: PrivacyPlatform

    // Capture & OS privileges
    public var captureReady: Bool
    public var capturePaused: Bool
    public var accessibilityGranted: Bool?
    public var fullDiskAccessGranted: Bool?
    public var silentDatabaseRecoveryActive: Bool
    public var verifiedShortcutsAppCount: Int?
    public var captureError: String?

    // Storage & file security
    public var databaseBytes: Int64
    public var observationCount: Int
    public var localPrunedBefore: Double?
    public var fileSecurity: [PrivacyFileSecurityStatus]
    public var watchAppGroupSnapshotPresent: Bool?

    // CloudKit sync
    public var cloudKitEntitled: Bool
    public var cloudKitAccountStatus: PrivacyCloudKitAccountStatus
    public var localDeviceID: String?
    public var localDevicePaired: Bool
    public var localDeviceRevokedAt: Double?
    public var localDeviceLastSyncedAt: Double?
    public var autoSyncActive: Bool
    public var syncDevices: [SyncDeviceRecord]
    public var lastSyncError: String?

    // Local Agent runtime probes (macOS only; nil on iOS/watchOS)
    public var mcpBinaryInstalled: Bool?
    public var agentPolicyOnDiskDigest: String?
    public var agentPolicyInMemoryDigest: String?
    public var agentAuditSummary: PrivacyAuditSummary?

    public init(
        probedAt: Double = Date().timeIntervalSince1970,
        platform: PrivacyPlatform = .current,
        captureReady: Bool = true,
        capturePaused: Bool = false,
        accessibilityGranted: Bool? = nil,
        fullDiskAccessGranted: Bool? = nil,
        silentDatabaseRecoveryActive: Bool = false,
        verifiedShortcutsAppCount: Int? = nil,
        captureError: String? = nil,
        databaseBytes: Int64 = 0,
        observationCount: Int = 0,
        localPrunedBefore: Double? = nil,
        fileSecurity: [PrivacyFileSecurityStatus] = [],
        watchAppGroupSnapshotPresent: Bool? = nil,
        cloudKitEntitled: Bool = true,
        cloudKitAccountStatus: PrivacyCloudKitAccountStatus = .notProbed,
        localDeviceID: String? = nil,
        localDevicePaired: Bool = false,
        localDeviceRevokedAt: Double? = nil,
        localDeviceLastSyncedAt: Double? = nil,
        autoSyncActive: Bool = false,
        syncDevices: [SyncDeviceRecord] = [],
        lastSyncError: String? = nil,
        mcpBinaryInstalled: Bool? = nil,
        agentPolicyOnDiskDigest: String? = nil,
        agentPolicyInMemoryDigest: String? = nil,
        agentAuditSummary: PrivacyAuditSummary? = nil
    ) {
        self.probedAt = probedAt
        self.platform = platform
        self.captureReady = captureReady
        self.capturePaused = capturePaused
        self.accessibilityGranted = accessibilityGranted
        self.fullDiskAccessGranted = fullDiskAccessGranted
        self.silentDatabaseRecoveryActive = silentDatabaseRecoveryActive
        self.verifiedShortcutsAppCount = verifiedShortcutsAppCount
        self.captureError = captureError
        self.databaseBytes = databaseBytes
        self.observationCount = observationCount
        self.localPrunedBefore = localPrunedBefore
        self.fileSecurity = fileSecurity
        self.watchAppGroupSnapshotPresent = watchAppGroupSnapshotPresent
        self.cloudKitEntitled = cloudKitEntitled
        self.cloudKitAccountStatus = cloudKitAccountStatus
        self.localDeviceID = localDeviceID
        self.localDevicePaired = localDevicePaired
        self.localDeviceRevokedAt = localDeviceRevokedAt
        self.localDeviceLastSyncedAt = localDeviceLastSyncedAt
        self.autoSyncActive = autoSyncActive
        self.syncDevices = syncDevices
        self.lastSyncError = lastSyncError
        self.mcpBinaryInstalled = platform.supportsLocalAgent ? mcpBinaryInstalled : nil
        self.agentPolicyOnDiskDigest = platform.supportsLocalAgent ? agentPolicyOnDiskDigest : nil
        self.agentPolicyInMemoryDigest = platform.supportsLocalAgent ? agentPolicyInMemoryDigest : nil
        self.agentAuditSummary = platform.supportsLocalAgent ? agentAuditSummary : nil
    }

    public var pairedPeerDevices: [SyncDeviceRecord] {
        syncDevices.filter { $0.status == .paired && $0.deviceID != localDeviceID }
    }

    public var pairedDeviceCount: Int {
        syncDevices.filter { $0.status == .paired }.count
    }

    public var hasPreviouslySynced: Bool {
        localDeviceLastSyncedAt != nil || syncDevices.contains(where: { $0.lastSyncedAt != nil })
    }
}

public enum PrivacyDriftSeverity: String, Codable, Comparable, Equatable, Sendable {
    case info
    case warning
    case critical

    private var rank: Int {
        switch self {
        case .info: 0
        case .warning: 1
        case .critical: 2
        }
    }

    public static func < (lhs: PrivacyDriftSeverity, rhs: PrivacyDriftSeverity) -> Bool {
        lhs.rank < rhs.rank
    }
}

public enum PrivacyDriftKind: String, Codable, Equatable, Hashable, Sendable {
    case accessibilityRevoked = "accessibility_revoked"
    case fullDiskAccessPolicyMismatch = "full_disk_access_policy_mismatch"
    case captureRunningWithNoAppsEnabled = "capture_running_with_no_apps_enabled"
    case cloudKitUnentitled = "cloudkit_unentitled"
    case cloudKitAccountUnavailable = "cloudkit_account_unavailable"
    case syncError = "sync_error"
    case stalePairedPeer = "stale_paired_peer"
    case remoteCloudSnapshotRetained = "remote_cloud_snapshot_retained"
    case filePermissionsTooOpen = "file_permissions_too_open"
    case agentPolicyOnDiskDigestDrift = "agent_policy_on_disk_digest_drift"
    case legacyUnrestrictedAgentAllowlist = "legacy_unrestricted_agent_allowlist"
    case agentEnabledWithZeroAllowedApps = "agent_enabled_with_zero_allowed_apps"
}

public enum PrivacyReconciliationAction: Codable, Equatable, Hashable, Sendable {
    case none
    case openAccessibilitySettings
    case openFullDiskAccessSettings
    case openAppsSettings
    case disableSync
    case retryCloudKitProbe
    case openSystemSettings
    case syncNow
    case revokePeer(deviceID: String)
    case hardenFilePermissions(fileName: String)
    case reloadAgentPolicyFromDisk
    case rewriteAgentPolicyToDisk
    case migrateAgentPolicyToV2Allowlist
    case disableLocalAgentAccess
    case openAgentsWorkspace
}

public struct PrivacyDriftItem: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let kind: PrivacyDriftKind
    public let gate: PrivacyGateKind
    public let severity: PrivacyDriftSeverity
    public let title: String
    public let desiredSummary: String
    public let observedSummary: String
    public let action: PrivacyReconciliationAction
    public let secondaryAction: PrivacyReconciliationAction?
    public let relatedDeviceID: String?
    public let relatedFileName: String?

    public init(
        id: String,
        kind: PrivacyDriftKind,
        gate: PrivacyGateKind,
        severity: PrivacyDriftSeverity,
        title: String,
        desiredSummary: String,
        observedSummary: String,
        action: PrivacyReconciliationAction,
        secondaryAction: PrivacyReconciliationAction? = nil,
        relatedDeviceID: String? = nil,
        relatedFileName: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.gate = gate
        self.severity = severity
        self.title = title
        self.desiredSummary = desiredSummary
        self.observedSummary = observedSummary
        self.action = action
        self.secondaryAction = secondaryAction
        self.relatedDeviceID = relatedDeviceID
        self.relatedFileName = relatedFileName
    }
}

public struct PrivacyDriftReport: Codable, Equatable, Sendable {
    public let evaluatedAt: Double
    public let items: [PrivacyDriftItem]

    public init(evaluatedAt: Double = Date().timeIntervalSince1970, items: [PrivacyDriftItem] = []) {
        self.evaluatedAt = evaluatedAt
        self.items = items
    }

    public var hasCritical: Bool {
        items.contains(where: { $0.severity == .critical })
    }

    public var hasWarnings: Bool {
        items.contains(where: { $0.severity == .warning })
    }

    /// True when any `.warning` or `.critical` drift exists (pure `.info` notices stay calm).
    public var hasIssues: Bool {
        items.contains(where: { $0.severity >= .warning })
    }

    public var highestSeverity: PrivacyDriftSeverity? {
        items.map(\.severity).max()
    }

    public func items(for gate: PrivacyGateKind) -> [PrivacyDriftItem] {
        items.filter { $0.gate == gate }
    }
}

public enum PrivacyDriftEvaluator {
    public static let stalePeerThresholdSeconds: Double = 14 * 86_400

    public static func evaluate(
        spec: PrivacyPolicySpec,
        status: PrivacyRuntimeStatus,
        now: Double = Date().timeIntervalSince1970
    ) -> PrivacyDriftReport {
        var items: [PrivacyDriftItem] = []

        // 1. Capture gate
        if !spec.capture.paused && spec.capture.enabledAppLabels.isEmpty {
            items.append(PrivacyDriftItem(
                id: "capture:no_apps",
                kind: .captureRunningWithNoAppsEnabled,
                gate: .capture,
                severity: .info,
                title: "Capture is active with no apps enabled",
                desiredSummary: "Capture active",
                observedSummary: "0 apps enabled — no notifications are being saved",
                action: .openAppsSettings
            ))
        }

        if spec.platform == .macOS {
            evaluateMacOSCaptureAndStorageDrifts(spec: spec, status: status, into: &items)
        }

        // 2. CloudKit Sync gate (shared macOS + iOS)
        if spec.cloudKitSync.enabled {
            if !status.cloudKitEntitled {
                items.append(PrivacyDriftItem(
                    id: "sync:unentitled",
                    kind: .cloudKitUnentitled,
                    gate: .cloudKitSync,
                    severity: .critical,
                    title: "iCloud Sync enabled on unentitled build",
                    desiredSummary: "Private Apple iCloud Sync enabled",
                    observedSummary: "Running binary lacks the iCloud CloudKit entitlement",
                    action: .disableSync
                ))
            } else if status.cloudKitAccountStatus != .available && status.cloudKitAccountStatus != .notProbed {
                items.append(PrivacyDriftItem(
                    id: "sync:account_unavailable",
                    kind: .cloudKitAccountUnavailable,
                    gate: .cloudKitSync,
                    severity: .warning,
                    title: "iCloud account unavailable",
                    desiredSummary: "Private Apple iCloud Sync active",
                    observedSummary: status.cloudKitAccountStatus.displayLabel,
                    action: .retryCloudKitProbe,
                    secondaryAction: .openSystemSettings
                ))
            }

            if let syncError = status.lastSyncError?.trimmingCharacters(in: .whitespacesAndNewlines),
               !syncError.isEmpty {
                items.append(PrivacyDriftItem(
                    id: "sync:error",
                    kind: .syncError,
                    gate: .cloudKitSync,
                    severity: .warning,
                    title: "Last iCloud sync failed",
                    desiredSummary: "Devices synchronized",
                    observedSummary: syncError,
                    action: .syncNow
                ))
            }

            for peer in status.pairedPeerDevices {
                let referenceTime = peer.lastSyncedAt ?? peer.pairedAt
                if let ref = referenceTime, now - ref >= stalePeerThresholdSeconds {
                    let days = max(1, Int((now - ref) / 86_400))
                    items.append(PrivacyDriftItem(
                        id: "sync:stale_peer:\(peer.deviceID)",
                        kind: .stalePairedPeer,
                        gate: .cloudKitSync,
                        severity: .warning,
                        title: "Stale paired device: \(peer.displayName)",
                        desiredSummary: "Active paired \(peer.platform.displayLabel)",
                        observedSummary: "No sync recorded for \(days) days",
                        action: .revokePeer(deviceID: peer.deviceID),
                        secondaryAction: .syncNow,
                        relatedDeviceID: peer.deviceID
                    ))
                }
            }
        } else if status.localDeviceRevokedAt != nil && status.localDeviceLastSyncedAt != nil {
            // Honest disclosure of #231: revoking locally stops future pushes/pulls,
            // while existing remote CloudKit snapshot records remain in the user's Private DB.
            items.append(PrivacyDriftItem(
                id: "sync:remote_snapshot_retained",
                kind: .remoteCloudSnapshotRetained,
                gate: .cloudKitSync,
                severity: .info,
                title: "Previous iCloud snapshot may still exist",
                desiredSummary: "iCloud Sync off on this device",
                observedSummary: "Sync is stopped locally; previously uploaded iCloud snapshots are not remotely deleted automatically",
                action: .none
            ))
        }

        // 3. Local Agent gate (macOS only — never evaluated on iOS/watchOS)
        if spec.platform == .macOS, let agent = spec.localAgent {
            evaluateMacOSLocalAgentDrifts(agent: agent, status: status, into: &items)
        }

        items.sort { lhs, rhs in
            if lhs.severity != rhs.severity { return lhs.severity > rhs.severity }
            if lhs.gate.rawValue != rhs.gate.rawValue { return lhs.gate.rawValue < rhs.gate.rawValue }
            return lhs.id < rhs.id
        }

        return PrivacyDriftReport(evaluatedAt: now, items: items)
    }

    private static func evaluateMacOSCaptureAndStorageDrifts(
        spec: PrivacyPolicySpec,
        status: PrivacyRuntimeStatus,
        into items: inout [PrivacyDriftItem]
    ) {
        #if os(macOS)
        if !spec.capture.paused && !spec.capture.enabledAppLabels.isEmpty,
           status.accessibilityGranted == false {
            items.append(PrivacyDriftItem(
                id: "capture:accessibility_revoked",
                kind: .accessibilityRevoked,
                gate: .capture,
                severity: .warning,
                title: "Accessibility permission needed",
                desiredSummary: "Live Notification Center capture active",
                observedSummary: "macOS Accessibility access is not granted",
                action: .openAccessibilitySettings
            ))
        }

        // Optional Full Disk Access: NEVER warn merely because FDA isn't granted.
        // Only surface an informational mismatch when OS FDA IS granted while the user
        // explicitly turned Silent Database Recovery off in Notifdex.
        if status.fullDiskAccessGranted == true && !spec.capture.silentDatabaseRecoveryEnabled {
            items.append(PrivacyDriftItem(
                id: "capture:fda_policy_mismatch",
                kind: .fullDiskAccessPolicyMismatch,
                gate: .capture,
                severity: .info,
                title: "macOS Full Disk Access is still granted",
                desiredSummary: "Silent database recovery paused in Notifdex",
                observedSummary: "Notifdex is not reading usernoted, but macOS still grants Full Disk Access",
                action: .openFullDiskAccessSettings
            ))
        }

        for file in status.fileSecurity where file.isTooPermissive {
            let modeText = file.formattedOctalMode ?? "open"
            items.append(PrivacyDriftItem(
                id: "storage:file_permissions:\(file.fileName)",
                kind: .filePermissionsTooOpen,
                gate: .storage,
                severity: .critical,
                title: "File permissions too broad on \(file.fileName)",
                desiredSummary: "Owner-only permissions (0600)",
                observedSummary: "\(file.fileName) has permissions \(modeText)",
                action: .hardenFilePermissions(fileName: file.fileName),
                relatedFileName: file.fileName
            ))
        }
        #else
        _ = (spec, status, items)
        #endif
    }

    private static func evaluateMacOSLocalAgentDrifts(
        agent: LocalAgentPrivacySpec,
        status: PrivacyRuntimeStatus,
        into items: inout [PrivacyDriftItem]
    ) {
        #if os(macOS)
        if let onDisk = status.agentPolicyOnDiskDigest,
           let inMemory = status.agentPolicyInMemoryDigest,
           !onDisk.isEmpty, !inMemory.isEmpty, onDisk != inMemory {
            items.append(PrivacyDriftItem(
                id: "agent:disk_digest_drift",
                kind: .agentPolicyOnDiskDigestDrift,
                gate: .localAgent,
                severity: .critical,
                title: "agent-access.json changed on disk",
                desiredSummary: "In-app Local AI policy matches disk",
                observedSummary: "agent-access.json was modified outside Notifdex; live MCP reads the disk file per request",
                action: .reloadAgentPolicyFromDisk,
                secondaryAction: .rewriteAgentPolicyToDisk
            ))
        }

        if agent.isLegacyUnrestrictedAllowlist {
            items.append(PrivacyDriftItem(
                id: "agent:legacy_v1_unrestricted",
                kind: .legacyUnrestrictedAgentAllowlist,
                gate: .localAgent,
                severity: agent.enabled ? .critical : .warning,
                title: "Legacy unrestricted app allowlist (v1)",
                desiredSummary: "Explicit v2 per-app allowlist (default-deny)",
                observedSummary: "allowedApps is omitted (all captured apps permitted when enabled)",
                action: .migrateAgentPolicyToV2Allowlist
            ))
        } else if agent.enabled, let allowed = agent.canonicalAllowedAppSet, allowed.isEmpty {
            items.append(PrivacyDriftItem(
                id: "agent:enabled_zero_apps",
                kind: .agentEnabledWithZeroAllowedApps,
                gate: .localAgent,
                severity: .info,
                title: "Local AI access is on with 0 allowed apps",
                desiredSummary: "Local MCP enabled",
                observedSummary: "Default-deny active — all content queries are blocked until you allow an app",
                action: .openAgentsWorkspace,
                secondaryAction: .disableLocalAgentAccess
            ))
        }
        #else
        _ = (agent, status, items)
        #endif
    }
}
