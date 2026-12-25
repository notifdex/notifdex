import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

// MARK: - Privacy Control Plane Core Model (Issue #356)
// Pure value types with zero SwiftUI/AppKit/UIKit/SQLite/CloudKit dependencies.
// `PrivacyPolicySpec` is a projected declarative view over existing authoritative stores
// (settings.json / iOS CaptureSettingsState, CaptureStore sync_state + sync_devices,
// and macOS agent-access.json) — never a 4th split-brain config file.

public enum PrivacyPlatform: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case macOS = "macos"
    case iOS = "ios"
    case watchOS = "watchos"

    public static var current: PrivacyPlatform {
        #if os(macOS)
        return .macOS
        #elseif os(watchOS)
        return .watchOS
        #else
        return .iOS
        #endif
    }

    public var supportsLocalAgent: Bool {
        self == .macOS
    }

    public var supportsFullDiskAccessRecovery: Bool {
        self == .macOS
    }

    public var supportsAutomaticUpdateChecks: Bool {
        self == .macOS
    }
}

public enum PrivacyGateKind: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case capture
    case storage
    case cloudKitSync = "cloudkit_sync"
    case localAgent = "local_agent"
    case updateChecks = "update_checks"
    case futureGate = "future_gate"

    public var id: String { rawValue }
}

/// Orthogonal posture presets separating Apple CloudKit Sync from macOS Local Agent Access.
/// On iOS/watchOS, only `.strictLocalOnly` and `.privateAppleSync` are selectable.
public enum PrivacyPosturePreset: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case strictLocalOnly = "strict_local_only"
    case privateAppleSync = "private_apple_sync"
    case localOnlyWithAI = "local_only_with_ai"
    case syncAndLocalAI = "sync_and_local_ai"
    case custom = "custom"

    public var id: String { rawValue }

    public static func selectablePresets(for platform: PrivacyPlatform) -> [PrivacyPosturePreset] {
        switch platform {
        case .macOS:
            return [.strictLocalOnly, .privateAppleSync, .localOnlyWithAI, .syncAndLocalAI]
        case .iOS, .watchOS:
            return [.strictLocalOnly, .privateAppleSync]
        }
    }

    public var symbolName: String {
        switch self {
        case .strictLocalOnly:
            return "lock.fill"
        case .privateAppleSync:
            return "icloud.fill"
        case .localOnlyWithAI:
            return "cpu"
        case .syncAndLocalAI:
            return "icloud.and.arrow.up"
        case .custom:
            return "slider.horizontal.3"
        }
    }

    public var displayTitle: String {
        switch self {
        case .strictLocalOnly:
            return "Local Only"
        case .privateAppleSync:
            return "Private Apple Sync"
        case .localOnlyWithAI:
            #if os(macOS)
            return "Local + AI"
            #else
            return "Custom"
            #endif
        case .syncAndLocalAI:
            #if os(macOS)
            return "Sync + AI"
            #else
            return "Custom"
            #endif
        case .custom:
            return "Custom"
        }
    }

    public var shortSubtitle: String {
        switch self {
        case .strictLocalOnly:
            return "On-device archive only. iCloud Sync off."
        case .privateAppleSync:
            return "Syncs across your Apple devices via Private iCloud."
        case .localOnlyWithAI:
            #if os(macOS)
            return "On-device only (no iCloud), with opt-in local read-only MCP."
            #else
            return "Custom privacy configuration."
            #endif
        case .syncAndLocalAI:
            #if os(macOS)
            return "Private iCloud Sync plus opt-in local read-only MCP."
            #else
            return "Custom privacy configuration."
            #endif
        case .custom:
            return "Fine-grained gate overrides active."
        }
    }
}

public struct CapturePrivacySpec: Codable, Equatable, Sendable {
    public var paused: Bool
    public var enabledAppLabels: [String]
    public var automaticRecovery: Bool
    public var silentDatabaseRecoveryEnabled: Bool

    public init(
        paused: Bool = false,
        enabledAppLabels: [String] = [],
        automaticRecovery: Bool = true,
        silentDatabaseRecoveryEnabled: Bool = true
    ) {
        self.paused = paused
        self.enabledAppLabels = Self.normalizeAppLabels(enabledAppLabels)
        self.automaticRecovery = automaticRecovery
        self.silentDatabaseRecoveryEnabled = silentDatabaseRecoveryEnabled
    }

    public static func normalizeAppLabels(_ labels: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for raw in labels {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = SyncLogicalKey.canonicalAppName(trimmed)
            if !key.isEmpty, seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result.sorted { lhs, rhs in
            let cmp = lhs.localizedCaseInsensitiveCompare(rhs)
            return cmp == .orderedSame ? lhs < rhs : cmp == .orderedAscending
        }
    }

    public var canonicalEnabledAppSet: Set<String> {
        Set(enabledAppLabels.map(SyncLogicalKey.canonicalAppName).filter { !$0.isEmpty })
    }
}

public enum RetentionPolicyMode: String, Codable, Equatable, Sendable {
    /// Manual one-shot storage cleanup only.
    case manualOnly = "manual_only"
    /// Scheduled automatic retention cleanup synced across paired devices (#333).
    case automatic = "automatic"
}

public struct RetentionPrivacySpec: Codable, Equatable, Sendable {
    public var mode: RetentionPolicyMode
    public var localPrunedBefore: Double?
    public var autoCleanupPolicy: AutoCleanupPolicy?

    public init(
        mode: RetentionPolicyMode = .manualOnly,
        localPrunedBefore: Double? = nil,
        autoCleanupPolicy: AutoCleanupPolicy? = nil
    ) {
        self.mode = mode
        self.localPrunedBefore = localPrunedBefore
        self.autoCleanupPolicy = autoCleanupPolicy
    }
}

public struct CloudKitSyncPrivacySpec: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var autoSyncEnabled: Bool

    public init(enabled: Bool = false, autoSyncEnabled: Bool = true) {
        self.enabled = enabled
        self.autoSyncEnabled = autoSyncEnabled
    }
}

public struct UpdateCheckPrivacySpec: Codable, Equatable, Sendable {
    public var enabled: Bool

    public init(enabled: Bool = false) {
        self.enabled = enabled
    }
}

public extension AgentProtectionFlags {
    var allEnabled: Bool {
        blockOTPCodes && blockFinancialAlerts && redactSensitiveDetails && redactContacts
    }
}

public struct LocalAgentPrivacySpec: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var enabled: Bool
    /// `nil` indicates a legacy v1 unrestricted allowlist; `[]` is v2 default-deny.
    public var allowedApps: [String]?
    public var allowedWorkspaceIDs: [String]?
    public var maxLimit: Int
    public var maxLookbackHours: Int?
    public var protections: AgentProtectionFlags
    public var blockedWords: [String]
    public var appOverrides: [String: AgentAppPolicyOverride]
    /// Independent default-deny per-provider archive access allowlist (e.g. `["github": true]`).
    /// Strictly decoupled from notification `allowedApps`: enabling an app for notifications
    /// never grants archive access. Missing/absent provider keys always default to `false`.
    public var archiveAccessEnabled: [String: Bool]

    public init(
        schemaVersion: Int = AgentReadPolicy.currentSchemaVersion,
        enabled: Bool = false,
        allowedApps: [String]? = [],
        allowedWorkspaceIDs: [String]? = nil,
        maxLimit: Int = 25,
        maxLookbackHours: Int? = 168,
        protections: AgentProtectionFlags = AgentProtectionFlags(),
        blockedWords: [String] = [],
        appOverrides: [String: AgentAppPolicyOverride] = [:],
        archiveAccessEnabled: [String: Bool] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.enabled = enabled
        self.allowedApps = allowedApps.map { CapturePrivacySpec.normalizeAppLabels($0) }
        self.allowedWorkspaceIDs = allowedWorkspaceIDs.map { Array(Set($0)).sorted() }
        self.maxLimit = max(1, min(maxLimit, 200))
        if let maxLookbackHours, maxLookbackHours > 0 {
            self.maxLookbackHours = maxLookbackHours
        } else {
            self.maxLookbackHours = nil
        }
        self.protections = protections
        self.blockedWords = Self.normalizeBlockedWords(blockedWords)
        var normalizedOverrides: [String: AgentAppPolicyOverride] = [:]
        for (app, override) in appOverrides {
            let key = SyncLogicalKey.canonicalAppName(app)
            if !key.isEmpty {
                normalizedOverrides[key] = override
            }
        }
        self.appOverrides = normalizedOverrides
        self.archiveAccessEnabled = Self.normalizeArchiveAccess(archiveAccessEnabled)
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case enabled
        case allowedApps
        case allowedWorkspaceIDs
        case maxLimit
        case maxLookbackHours
        case protections
        case blockedWords
        case appOverrides
        case archiveAccessEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? AgentReadPolicy.currentSchemaVersion
        let decodedEnabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        let decodedAllowedApps = try c.decodeIfPresent([String].self, forKey: .allowedApps)
        let decodedWorkspaces = try c.decodeIfPresent([String].self, forKey: .allowedWorkspaceIDs)
        let decodedMaxLimit = try c.decodeIfPresent(Int.self, forKey: .maxLimit) ?? 25
        let decodedLookback = try c.decodeIfPresent(Int.self, forKey: .maxLookbackHours)
        let decodedProtections = try c.decodeIfPresent(AgentProtectionFlags.self, forKey: .protections)
            ?? AgentProtectionFlags()
        let decodedBlockedWords = try c.decodeIfPresent([String].self, forKey: .blockedWords) ?? []
        let decodedOverrides = try c.decodeIfPresent([String: AgentAppPolicyOverride].self, forKey: .appOverrides) ?? [:]
        let decodedArchiveAccess = try c.decodeIfPresent([String: Bool].self, forKey: .archiveAccessEnabled) ?? [:]
        self.init(
            schemaVersion: decodedVersion,
            enabled: decodedEnabled,
            allowedApps: decodedAllowedApps,
            allowedWorkspaceIDs: decodedWorkspaces,
            maxLimit: decodedMaxLimit,
            maxLookbackHours: decodedLookback,
            protections: decodedProtections,
            blockedWords: decodedBlockedWords,
            appOverrides: decodedOverrides,
            archiveAccessEnabled: decodedArchiveAccess
        )
    }

    public init(from policy: AgentReadPolicy) {
        self.init(
            schemaVersion: policy.schemaVersion,
            enabled: policy.enabled,
            allowedApps: policy.allowedApps.map { Array($0) },
            allowedWorkspaceIDs: policy.allowedWorkspaceIDs.map { Array($0) },
            maxLimit: policy.maxLimit,
            maxLookbackHours: policy.maxLookbackHours,
            protections: policy.protections,
            blockedWords: policy.blockedWords,
            appOverrides: policy.appOverrides,
            archiveAccessEnabled: policy.archiveAccessEnabled
        )
    }

    public static func defaultSecure(enabled: Bool = false) -> LocalAgentPrivacySpec {
        LocalAgentPrivacySpec(from: AgentReadPolicy.defaultSecure(enabled: enabled))
    }

    public func toAgentReadPolicy() -> AgentReadPolicy {
        AgentReadPolicy(
            schemaVersion: schemaVersion,
            enabled: enabled,
            allowedApps: allowedApps.map { Set($0) },
            allowedWorkspaceIDs: allowedWorkspaceIDs.map { Set($0) },
            maxLimit: maxLimit,
            maxLookbackHours: maxLookbackHours,
            protections: protections,
            blockedWords: blockedWords,
            appOverrides: appOverrides,
            archiveAccessEnabled: archiveAccessEnabled
        )
    }

    public static func normalizeArchiveProviderID(_ providerID: String) -> String {
        providerID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static func normalizeArchiveAccess(_ raw: [String: Bool]) -> [String: Bool] {
        var normalized: [String: Bool] = [:]
        for (provider, isEnabled) in raw {
            let key = normalizeArchiveProviderID(provider)
            guard !key.isEmpty else { continue }
            normalized[key] = isEnabled
        }
        return normalized
    }

    /// Fail-closed check for connector archive access.
    /// Requires both the global local-agent switch (`enabled == true`) AND an explicit
    /// `archiveAccessEnabled[normalizedProvider] == true`. Never inherits from `allowedApps`.
    public func isArchiveAccessEnabled(forProvider providerID: String) -> Bool {
        guard enabled else { return false }
        let key = Self.normalizeArchiveProviderID(providerID)
        guard !key.isEmpty else { return false }
        return archiveAccessEnabled[key] == true
    }

    public mutating func setArchiveAccessEnabled(_ isEnabled: Bool, forProvider providerID: String) {
        let key = Self.normalizeArchiveProviderID(providerID)
        guard !key.isEmpty else { return }
        archiveAccessEnabled[key] = isEnabled
    }

    public var enabledArchiveProviders: Set<String> {
        guard enabled else { return [] }
        return Set(archiveAccessEnabled.compactMap { key, value in
            let normalized = Self.normalizeArchiveProviderID(key)
            return (!normalized.isEmpty && value) ? normalized : nil
        })
    }

    public var isLegacyUnrestrictedAllowlist: Bool {
        allowedApps == nil
    }

    public var canonicalAllowedAppSet: Set<String>? {
        allowedApps.map { apps in
            Set(apps.map(SyncLogicalKey.canonicalAppName).filter { !$0.isEmpty })
        }
    }

    public static func normalizeBlockedWords(_ words: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for raw in words {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result.sorted { lhs, rhs in
            let cmp = lhs.localizedCaseInsensitiveCompare(rhs)
            return cmp == .orderedSame ? lhs < rhs : cmp == .orderedAscending
        }
    }
}

public struct PrivacyPolicySpec: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var platform: PrivacyPlatform
    public var capture: CapturePrivacySpec
    public var retention: RetentionPrivacySpec
    public var cloudKitSync: CloudKitSyncPrivacySpec
    public var localAgent: LocalAgentPrivacySpec?
    public var updateChecks: UpdateCheckPrivacySpec?

    public init(
        schemaVersion: Int = PrivacyPolicySpec.currentSchemaVersion,
        platform: PrivacyPlatform = .current,
        capture: CapturePrivacySpec = CapturePrivacySpec(),
        retention: RetentionPrivacySpec = RetentionPrivacySpec(),
        cloudKitSync: CloudKitSyncPrivacySpec = CloudKitSyncPrivacySpec(),
        localAgent: LocalAgentPrivacySpec? = nil,
        updateChecks: UpdateCheckPrivacySpec? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.platform = platform
        self.capture = capture
        self.retention = retention
        self.cloudKitSync = cloudKitSync
        if platform.supportsLocalAgent {
            self.localAgent = localAgent ?? LocalAgentPrivacySpec.defaultSecure(enabled: false)
        } else {
            self.localAgent = nil
        }
        if platform.supportsAutomaticUpdateChecks {
            self.updateChecks = updateChecks ?? UpdateCheckPrivacySpec(enabled: false)
        } else {
            self.updateChecks = nil
        }
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case platform
        case capture
        case retention
        case cloudKitSync
        case localAgent
        case updateChecks
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        let decodedPlatform = try c.decode(PrivacyPlatform.self, forKey: .platform)
        self.platform = decodedPlatform
        let rawCapture = try c.decode(CapturePrivacySpec.self, forKey: .capture)
        self.capture = CapturePrivacySpec(
            paused: rawCapture.paused,
            enabledAppLabels: rawCapture.enabledAppLabels,
            automaticRecovery: decodedPlatform.supportsFullDiskAccessRecovery ? rawCapture.automaticRecovery : false,
            silentDatabaseRecoveryEnabled: decodedPlatform.supportsFullDiskAccessRecovery ? rawCapture.silentDatabaseRecoveryEnabled : false
        )
        self.retention = try c.decodeIfPresent(RetentionPrivacySpec.self, forKey: .retention) ?? RetentionPrivacySpec()
        self.cloudKitSync = try c.decode(CloudKitSyncPrivacySpec.self, forKey: .cloudKitSync)
        let decodedAgent = try c.decodeIfPresent(LocalAgentPrivacySpec.self, forKey: .localAgent)
        if decodedPlatform.supportsLocalAgent {
            self.localAgent = decodedAgent.map { LocalAgentPrivacySpec(from: $0.toAgentReadPolicy()) }
                ?? LocalAgentPrivacySpec.defaultSecure(enabled: false)
        } else {
            self.localAgent = decodedAgent
        }
        let decodedUpdateChecks = try c.decodeIfPresent(UpdateCheckPrivacySpec.self, forKey: .updateChecks)
        if decodedPlatform.supportsAutomaticUpdateChecks {
            self.updateChecks = decodedUpdateChecks ?? UpdateCheckPrivacySpec(enabled: false)
        } else {
            self.updateChecks = decodedUpdateChecks
        }
    }

    /// Independent default-deny per-provider archive access map projected from `localAgent`.
    /// Always empty on platforms that do not support local agent access.
    public var archiveAccessEnabled: [String: Bool] {
        get {
            guard platform.supportsLocalAgent else { return [:] }
            return localAgent?.archiveAccessEnabled ?? [:]
        }
        set {
            guard platform.supportsLocalAgent else { return }
            var agent = localAgent ?? LocalAgentPrivacySpec.defaultSecure(enabled: false)
            agent.archiveAccessEnabled = LocalAgentPrivacySpec.normalizeArchiveAccess(newValue)
            localAgent = agent
        }
    }

    /// Fail-closed check for connector archive access on this privacy policy specification.
    /// Strictly decoupled from notification `allowedApps`.
    public func isArchiveAccessEnabled(forProvider providerID: String) -> Bool {
        guard platform.supportsLocalAgent, let localAgent else { return false }
        return localAgent.isArchiveAccessEnabled(forProvider: providerID)
    }
}

public enum PrivacyPolicyProjection {
    public static func projectMacOS(
        captureSettings: CaptureSettings?,
        syncPaired: Bool,
        autoSyncEnabled: Bool,
        localPrunedBefore: Double?,
        agentPolicy: AgentReadPolicy,
        autoCleanupPolicy: AutoCleanupPolicy? = nil
    ) -> PrivacyPolicySpec {
        let enabledNames = captureSettings?.apps.filter(\.enabled).map(\.name) ?? []
        let capture = CapturePrivacySpec(
            paused: captureSettings?.paused ?? false,
            enabledAppLabels: enabledNames,
            automaticRecovery: captureSettings?.automaticRecovery ?? true,
            silentDatabaseRecoveryEnabled: captureSettings?.silentDatabaseRecoveryEnabled ?? true
        )
        let isAutoEnabled = autoCleanupPolicy?.enabled == true
        let retention = RetentionPrivacySpec(
            mode: isAutoEnabled ? .automatic : .manualOnly,
            localPrunedBefore: localPrunedBefore,
            autoCleanupPolicy: isAutoEnabled ? autoCleanupPolicy : nil
        )
        let sync = CloudKitSyncPrivacySpec(
            enabled: syncPaired,
            autoSyncEnabled: autoSyncEnabled
        )
        let agent = LocalAgentPrivacySpec(from: agentPolicy)
        let updateChecks = UpdateCheckPrivacySpec(
            enabled: captureSettings?.automaticUpdateChecksEnabled ?? false
        )
        return PrivacyPolicySpec(
            schemaVersion: PrivacyPolicySpec.currentSchemaVersion,
            platform: .macOS,
            capture: capture,
            retention: retention,
            cloudKitSync: sync,
            localAgent: agent,
            updateChecks: updateChecks
        )
    }

    public static func projectIOS(
        paused: Bool,
        enabledAppLabels: [String],
        syncPaired: Bool,
        autoSyncEnabled: Bool,
        localPrunedBefore: Double?,
        platform: PrivacyPlatform = .iOS,
        autoCleanupPolicy: AutoCleanupPolicy? = nil
    ) -> PrivacyPolicySpec {
        let resolvedPlatform: PrivacyPlatform = platform == .watchOS ? .watchOS : .iOS
        let capture = CapturePrivacySpec(
            paused: paused,
            enabledAppLabels: enabledAppLabels,
            automaticRecovery: false,
            silentDatabaseRecoveryEnabled: false
        )
        let isAutoEnabled = autoCleanupPolicy?.enabled == true
        let retention = RetentionPrivacySpec(
            mode: isAutoEnabled ? .automatic : .manualOnly,
            localPrunedBefore: localPrunedBefore,
            autoCleanupPolicy: isAutoEnabled ? autoCleanupPolicy : nil
        )
        let sync = CloudKitSyncPrivacySpec(
            enabled: syncPaired,
            autoSyncEnabled: autoSyncEnabled
        )
        return PrivacyPolicySpec(
            schemaVersion: PrivacyPolicySpec.currentSchemaVersion,
            platform: resolvedPlatform,
            capture: capture,
            retention: retention,
            cloudKitSync: sync,
            localAgent: nil
        )
    }

    /// Classifies the current spec into one of the named orthogonal postures or `.custom`.
    public static func classifiedPreset(for spec: PrivacyPolicySpec) -> PrivacyPosturePreset {
        if spec.cloudKitSync.enabled && !spec.cloudKitSync.autoSyncEnabled {
            return .custom
        }

        if spec.platform.supportsLocalAgent, let agent = spec.localAgent, agent.enabled {
            if agent.isLegacyUnrestrictedAllowlist || !agent.protections.allEnabled {
                return .custom
            }
            return spec.cloudKitSync.enabled ? .syncAndLocalAI : .localOnlyWithAI
        }

        return spec.cloudKitSync.enabled
            ? .privateAppleSync
            : ((spec.platform.supportsAutomaticUpdateChecks && spec.updateChecks?.enabled == true)
                ? .custom
                : .strictLocalOnly)
    }

    /// Synthesizes a proposed spec for a chosen preset while preserving user-curated
    /// rules (allowed apps, blocked words, per-app overrides, capture apps) on tightening.
    public static func applyingPreset(
        _ preset: PrivacyPosturePreset,
        to current: PrivacyPolicySpec
    ) -> PrivacyPolicySpec {
        var next = current
        switch preset {
        case .strictLocalOnly:
            next.cloudKitSync.enabled = false
            if next.platform.supportsLocalAgent {
                var agent = next.localAgent ?? LocalAgentPrivacySpec.defaultSecure(enabled: false)
                agent.enabled = false
                next.localAgent = agent
            } else {
                next.localAgent = nil
            }
            if next.platform.supportsAutomaticUpdateChecks {
                next.updateChecks = UpdateCheckPrivacySpec(enabled: false)
            } else {
                next.updateChecks = nil
            }

        case .privateAppleSync:
            next.cloudKitSync.enabled = true
            next.cloudKitSync.autoSyncEnabled = true
            if next.platform.supportsLocalAgent {
                var agent = next.localAgent ?? LocalAgentPrivacySpec.defaultSecure(enabled: false)
                agent.enabled = false
                next.localAgent = agent
            } else {
                next.localAgent = nil
            }

        case .localOnlyWithAI:
            next.cloudKitSync.enabled = false
            if next.platform.supportsLocalAgent {
                var agent = next.localAgent ?? LocalAgentPrivacySpec.defaultSecure(enabled: true)
                agent.enabled = true
                agent.schemaVersion = AgentReadPolicy.currentSchemaVersion
                if agent.allowedApps == nil {
                    agent.allowedApps = []
                }
                next.localAgent = agent
            } else {
                next.localAgent = nil
            }

        case .syncAndLocalAI:
            next.cloudKitSync.enabled = true
            next.cloudKitSync.autoSyncEnabled = true
            if next.platform.supportsLocalAgent {
                var agent = next.localAgent ?? LocalAgentPrivacySpec.defaultSecure(enabled: true)
                agent.enabled = true
                agent.schemaVersion = AgentReadPolicy.currentSchemaVersion
                if agent.allowedApps == nil {
                    agent.allowedApps = []
                }
                next.localAgent = agent
            } else {
                next.localAgent = nil
            }

        case .custom:
            break
        }
        return next
    }

    /// Reconciles macOS `CaptureSettings` with a target `PrivacyPolicySpec` without losing
    /// `sourceID` or existing custom app metadata.
    public static func apply(
        _ spec: PrivacyPolicySpec,
        to settings: CaptureSettings
    ) -> CaptureSettings {
        var updated = settings
        updated.paused = spec.capture.paused
        updated.automaticRecovery = spec.capture.automaticRecovery
        updated.silentDatabaseRecoveryEnabled = spec.capture.silentDatabaseRecoveryEnabled
        if spec.platform.supportsAutomaticUpdateChecks {
            updated.automaticUpdateChecksEnabled = spec.updateChecks?.enabled ?? false
        }

        let desiredCanonical = spec.capture.canonicalEnabledAppSet
        var matchedCanonical: Set<String> = []
        for idx in updated.apps.indices {
            let appKeys = Set(
                ([updated.apps[idx].name] + Array(updated.apps[idx].labels))
                    .map(SyncLogicalKey.canonicalAppName)
                    .filter { !$0.isEmpty }
            )
            let shouldEnable = !appKeys.isDisjoint(with: desiredCanonical)
            updated.apps[idx].enabled = shouldEnable
            if shouldEnable {
                matchedCanonical.formUnion(appKeys)
            }
        }

        for label in spec.capture.enabledAppLabels {
            let key = SyncLogicalKey.canonicalAppName(label)
            guard !key.isEmpty, !matchedCanonical.contains(key) else { continue }
            updated.apps.append(
                CaptureApp(id: UUID().uuidString, name: label, labels: [label], enabled: true)
            )
            matchedCanonical.insert(key)
        }
        return updated
    }
}

public enum PrivacyPolicyCodec {
    public enum CodecError: Error, LocalizedError, Equatable, Sendable {
        case unsupportedSchemaVersion(Int)
        case platformMismatch(expected: PrivacyPlatform, found: PrivacyPlatform)
        case localAgentNotSupportedOnPlatform(PrivacyPlatform)
        case invalidJSON(String)

        public var errorDescription: String? {
            switch self {
            case .unsupportedSchemaVersion(let version):
                return "Unsupported privacy policy schema version \(version) (expected \(PrivacyPolicySpec.currentSchemaVersion))."
            case .platformMismatch(let expected, let found):
                return "Policy targets \(found.rawValue), but this device is \(expected.rawValue)."
            case .localAgentNotSupportedOnPlatform(let platform):
                return "Imported policy contains a section unsupported on \(platform.rawValue)."
            case .invalidJSON(let detail):
                return "Invalid privacy policy JSON: \(detail)"
            }
        }
    }

    /// Exports a portable, PII-free `PrivacyPolicySpec` (strips `localPrunedBefore` and device-specific metadata).
    public static func portableSpec(from spec: PrivacyPolicySpec) -> PrivacyPolicySpec {
        var copy = spec
        copy.retention.localPrunedBefore = nil
        if var autoPolicy = copy.retention.autoCleanupPolicy {
            autoPolicy.updatedAt = 0
            autoPolicy.originDeviceID = ""
            copy.retention.autoCleanupPolicy = autoPolicy
        }
        if !copy.platform.supportsLocalAgent {
            copy.localAgent = nil
        }
        if !copy.platform.supportsAutomaticUpdateChecks {
            copy.updateChecks = nil
        }
        return copy
    }

    public static func encodeCanonicalJSON(
        _ spec: PrivacyPolicySpec,
        prettyPrinted: Bool = true
    ) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = prettyPrinted ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        return try encoder.encode(portableSpec(from: spec))
    }

    public static func encodeCanonicalJSONString(
        _ spec: PrivacyPolicySpec,
        prettyPrinted: Bool = true
    ) throws -> String {
        let data = try encodeCanonicalJSON(spec, prettyPrinted: prettyPrinted)
        return String(decoding: data, as: UTF8.self)
    }

    public static func decodeAndValidate(
        _ data: Data,
        expectedPlatform: PrivacyPlatform
    ) throws -> PrivacyPolicySpec {
        let decoded: PrivacyPolicySpec
        do {
            decoded = try JSONDecoder().decode(PrivacyPolicySpec.self, from: data)
        } catch {
            throw CodecError.invalidJSON(error.localizedDescription)
        }

        guard decoded.schemaVersion == PrivacyPolicySpec.currentSchemaVersion else {
            throw CodecError.unsupportedSchemaVersion(decoded.schemaVersion)
        }
        guard decoded.platform == expectedPlatform else {
            throw CodecError.platformMismatch(expected: expectedPlatform, found: decoded.platform)
        }
        if !expectedPlatform.supportsLocalAgent && decoded.localAgent != nil {
            throw CodecError.localAgentNotSupportedOnPlatform(expectedPlatform)
        }
        return portableSpec(from: decoded)
    }

    public static func contentDigest(_ spec: PrivacyPolicySpec) -> String {
        guard let data = try? encodeCanonicalJSON(spec, prettyPrinted: false) else {
            return ""
        }
        return sha256Hex(data)
    }

    public static func policyDigest(_ policy: AgentReadPolicy) -> String {
        let normalized = LocalAgentPrivacySpec(from: policy)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(normalized) else {
            return ""
        }
        return sha256Hex(data)
    }

    private static func sha256Hex(_ data: Data) -> String {
        #if canImport(CryptoKit)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
        #else
        return data.base64EncodedString()
        #endif
    }
}
