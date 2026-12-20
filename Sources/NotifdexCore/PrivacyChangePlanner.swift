import Foundation

// MARK: - Privacy Plan / Diff Engine (Issue #356)
// Pure declarative diff between current and proposed `PrivacyPolicySpec`.
// Classifies every change as widening, tightening, or neutral, attaches irreversibility
// semantics and typed consent disclosure IDs, and guarantees `NoSilentWidening`.

public enum PrivacyChangeDirection: String, Codable, Equatable, Sendable {
    case widening
    case tightening
    case neutral
}

public enum PrivacyIrreversibility: String, Codable, Comparable, Equatable, Sendable {
    case reversible
    case remoteCopyRemains = "remote_copy_remains"
    case downstreamIrreversible = "downstream_irreversible"

    private var rank: Int {
        switch self {
        case .reversible: 0
        case .remoteCopyRemains: 1
        case .downstreamIrreversible: 2
        }
    }

    public static func < (lhs: PrivacyIrreversibility, rhs: PrivacyIrreversibility) -> Bool {
        lhs.rank < rhs.rank
    }
}

/// Typed disclosure identifiers so UI/Legal layers own plain-English copy while Core
/// enforces mandatory consent disclosures across all widening gates.
public enum PrivacyConsentDisclosureID: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case cloudKitPrivateDBBoundary = "cloudkit_private_db_boundary"
    case cloudKitHideRulesSync = "cloudkit_hide_rules_sync"
    case cloudKitRemoteSnapshotRetention = "cloudkit_remote_snapshot_retention"
    case fullDiskAccessScope = "full_disk_access_scope"
    case localAgentDownstreamLLMIrreversible = "local_agent_downstream_llm_irreversible"
    case thirdPartyPIIConsideration = "third_party_pii_consideration"
    case redactionBestEffortOnly = "redaction_best_effort_only"
    case safeguardDisabledWarning = "safeguard_disabled_warning"
    case legacyUnrestrictedMigration = "legacy_unrestricted_migration"
    case githubReleaseUpdateCheck = "github_release_update_check"
}

public struct PrivacyPolicyChange: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let gate: PrivacyGateKind
    public let field: String
    public let title: String
    public let beforeSummary: String
    public let afterSummary: String
    public let direction: PrivacyChangeDirection
    public let irreversibility: PrivacyIrreversibility
    public let requiresExplicitConsent: Bool
    public let disclosures: [PrivacyConsentDisclosureID]

    public init(
        id: String,
        gate: PrivacyGateKind,
        field: String,
        title: String,
        beforeSummary: String,
        afterSummary: String,
        direction: PrivacyChangeDirection,
        irreversibility: PrivacyIrreversibility = .reversible,
        requiresExplicitConsent: Bool? = nil,
        disclosures: [PrivacyConsentDisclosureID] = []
    ) {
        self.id = id
        self.gate = gate
        self.field = field
        self.title = title
        self.beforeSummary = beforeSummary
        self.afterSummary = afterSummary
        self.direction = direction
        self.irreversibility = irreversibility
        self.requiresExplicitConsent = requiresExplicitConsent ?? (direction == .widening)
        self.disclosures = disclosures
    }
}

public struct PrivacyChangePlan: Equatable, Sendable {
    public let currentSpec: PrivacyPolicySpec
    public let proposedSpec: PrivacyPolicySpec
    public let changes: [PrivacyPolicyChange]
    public let overallDirection: PrivacyChangeDirection
    public let requiresConfirmation: Bool
    public let disclosures: [PrivacyConsentDisclosureID]
    public let irreversibility: PrivacyIrreversibility

    public init(
        currentSpec: PrivacyPolicySpec,
        proposedSpec: PrivacyPolicySpec,
        changes: [PrivacyPolicyChange]
    ) {
        self.currentSpec = currentSpec
        self.proposedSpec = proposedSpec
        self.changes = changes

        let hasWidening = changes.contains(where: { $0.direction == .widening })
        let hasTightening = changes.contains(where: { $0.direction == .tightening })
        if hasWidening {
            self.overallDirection = .widening
        } else if hasTightening {
            self.overallDirection = .tightening
        } else {
            self.overallDirection = .neutral
        }

        // Invariant `NoSilentWidening`: any widening change always requires explicit confirmation.
        self.requiresConfirmation = hasWidening || changes.contains(where: \.requiresExplicitConsent)

        var seen: Set<PrivacyConsentDisclosureID> = []
        var orderedDisclosures: [PrivacyConsentDisclosureID] = []
        for change in changes {
            for disclosure in change.disclosures where seen.insert(disclosure).inserted {
                orderedDisclosures.append(disclosure)
            }
        }
        self.disclosures = orderedDisclosures
        self.irreversibility = changes.map(\.irreversibility).max() ?? .reversible
    }

    public var isEmpty: Bool {
        changes.isEmpty
    }

    public var wideningChanges: [PrivacyPolicyChange] {
        changes.filter { $0.direction == .widening }
    }

    public var tighteningChanges: [PrivacyPolicyChange] {
        changes.filter { $0.direction == .tightening }
    }
}

public enum PrivacyPolicyPlanner {
    public static func plan(
        current: PrivacyPolicySpec,
        proposed: PrivacyPolicySpec,
        hasPreviouslySynced: Bool = false
    ) -> PrivacyChangePlan {
        var changes: [PrivacyPolicyChange] = []

        diffCapture(current: current, proposed: proposed, into: &changes)
        diffCloudKitSync(
            current: current.cloudKitSync,
            proposed: proposed.cloudKitSync,
            hasPreviouslySynced: hasPreviouslySynced,
            into: &changes
        )

        if current.platform.supportsLocalAgent && proposed.platform.supportsLocalAgent {
            diffLocalAgent(
                current: current.localAgent ?? LocalAgentPrivacySpec.defaultSecure(enabled: false),
                proposed: proposed.localAgent ?? LocalAgentPrivacySpec.defaultSecure(enabled: false),
                into: &changes
            )
        }

        if current.platform.supportsAutomaticUpdateChecks && proposed.platform.supportsAutomaticUpdateChecks {
            diffUpdateChecks(
                current: current.updateChecks ?? UpdateCheckPrivacySpec(enabled: false),
                proposed: proposed.updateChecks ?? UpdateCheckPrivacySpec(enabled: false),
                into: &changes
            )
        }

        return PrivacyChangePlan(
            currentSpec: current,
            proposedSpec: proposed,
            changes: changes
        )
    }

    // MARK: - Capture Gate

    private static func diffCapture(
        current: PrivacyPolicySpec,
        proposed: PrivacyPolicySpec,
        into changes: inout [PrivacyPolicyChange]
    ) {
        if current.capture.paused != proposed.capture.paused {
            changes.append(PrivacyPolicyChange(
                id: "capture.paused",
                gate: .capture,
                field: "capture.paused",
                title: proposed.capture.paused ? "Pause notification capture" : "Resume notification capture",
                beforeSummary: current.capture.paused ? "Paused" : "Active",
                afterSummary: proposed.capture.paused ? "Paused" : "Active",
                direction: proposed.capture.paused ? .tightening : .neutral,
                irreversibility: .reversible,
                requiresExplicitConsent: false
            ))
        }

        let currentApps = current.capture.canonicalEnabledAppSet
        let proposedApps = proposed.capture.canonicalEnabledAppSet
        let addedKeys = proposedApps.subtracting(currentApps)
        let removedKeys = currentApps.subtracting(proposedApps)

        if !addedKeys.isEmpty {
            let addedDisplay = proposed.capture.enabledAppLabels.filter {
                addedKeys.contains(SyncLogicalKey.canonicalAppName($0))
            }
            changes.append(PrivacyPolicyChange(
                id: "capture.apps.added",
                gate: .capture,
                field: "capture.enabledAppLabels",
                title: "Add captured apps",
                beforeSummary: "\(current.capture.enabledAppLabels.count) enabled",
                afterSummary: "+\(addedDisplay.joined(separator: ", "))",
                direction: .widening,
                irreversibility: .reversible,
                requiresExplicitConsent: true
            ))
        }

        if !removedKeys.isEmpty {
            let removedDisplay = current.capture.enabledAppLabels.filter {
                removedKeys.contains(SyncLogicalKey.canonicalAppName($0))
            }
            changes.append(PrivacyPolicyChange(
                id: "capture.apps.removed",
                gate: .capture,
                field: "capture.enabledAppLabels",
                title: "Remove captured apps",
                beforeSummary: "\(current.capture.enabledAppLabels.count) enabled",
                afterSummary: "-\(removedDisplay.joined(separator: ", "))",
                direction: .tightening,
                irreversibility: .reversible,
                requiresExplicitConsent: false
            ))
        }

        if current.platform.supportsFullDiskAccessRecovery && proposed.platform.supportsFullDiskAccessRecovery {
            if current.capture.automaticRecovery != proposed.capture.automaticRecovery {
                changes.append(PrivacyPolicyChange(
                    id: "capture.automaticRecovery",
                    gate: .capture,
                    field: "capture.automaticRecovery",
                    title: "Automatic missed-alert recovery",
                    beforeSummary: current.capture.automaticRecovery ? "On" : "Off",
                    afterSummary: proposed.capture.automaticRecovery ? "On" : "Off",
                    direction: .neutral,
                    irreversibility: .reversible,
                    requiresExplicitConsent: false
                ))
            }

            if current.capture.silentDatabaseRecoveryEnabled != proposed.capture.silentDatabaseRecoveryEnabled {
                #if os(macOS)
                let title = proposed.capture.silentDatabaseRecoveryEnabled
                    ? "Enable silent database recovery (Full Disk Access)"
                    : "Pause silent database recovery"
                #else
                let title = "Silent recovery preference"
                #endif
                let widening = proposed.capture.silentDatabaseRecoveryEnabled
                changes.append(PrivacyPolicyChange(
                    id: "capture.silentDatabaseRecoveryEnabled",
                    gate: .capture,
                    field: "capture.silentDatabaseRecoveryEnabled",
                    title: title,
                    beforeSummary: current.capture.silentDatabaseRecoveryEnabled ? "Enabled" : "Paused",
                    afterSummary: proposed.capture.silentDatabaseRecoveryEnabled ? "Enabled" : "Paused",
                    direction: widening ? .widening : .tightening,
                    irreversibility: .reversible,
                    requiresExplicitConsent: widening,
                    disclosures: widening ? [.fullDiskAccessScope] : []
                ))
            }
        }
    }

    // MARK: - CloudKit Sync Gate

    private static func diffCloudKitSync(
        current: CloudKitSyncPrivacySpec,
        proposed: CloudKitSyncPrivacySpec,
        hasPreviouslySynced: Bool,
        into changes: inout [PrivacyPolicyChange]
    ) {
        if current.enabled != proposed.enabled {
            if proposed.enabled {
                changes.append(PrivacyPolicyChange(
                    id: "cloudKitSync.enabled",
                    gate: .cloudKitSync,
                    field: "cloudKitSync.enabled",
                    title: "Enable Private Apple iCloud Sync",
                    beforeSummary: "Off (local-only)",
                    afterSummary: proposed.autoSyncEnabled ? "Enabled (auto-sync)" : "Enabled (manual)",
                    direction: .widening,
                    irreversibility: .remoteCopyRemains,
                    requiresExplicitConsent: true,
                    disclosures: [
                        .cloudKitPrivateDBBoundary,
                        .cloudKitHideRulesSync,
                        .cloudKitRemoteSnapshotRetention,
                        .thirdPartyPIIConsideration
                    ]
                ))
            } else {
                changes.append(PrivacyPolicyChange(
                    id: "cloudKitSync.enabled",
                    gate: .cloudKitSync,
                    field: "cloudKitSync.enabled",
                    title: "Disable Private Apple iCloud Sync",
                    beforeSummary: current.autoSyncEnabled ? "Enabled (auto-sync)" : "Enabled (manual)",
                    afterSummary: "Off (revokes this device; local archive kept)",
                    direction: .tightening,
                    irreversibility: hasPreviouslySynced ? .remoteCopyRemains : .reversible,
                    requiresExplicitConsent: false,
                    disclosures: hasPreviouslySynced ? [.cloudKitRemoteSnapshotRetention] : []
                ))
            }
        } else if current.enabled && proposed.enabled && current.autoSyncEnabled != proposed.autoSyncEnabled {
            let widening = proposed.autoSyncEnabled
            changes.append(PrivacyPolicyChange(
                id: "cloudKitSync.autoSyncEnabled",
                gate: .cloudKitSync,
                field: "cloudKitSync.autoSyncEnabled",
                title: widening ? "Enable automatic background iCloud sync" : "Switch iCloud sync to manual only",
                beforeSummary: current.autoSyncEnabled ? "Automatic" : "Manual",
                afterSummary: proposed.autoSyncEnabled ? "Automatic" : "Manual",
                direction: widening ? .widening : .tightening,
                irreversibility: widening ? .remoteCopyRemains : .reversible,
                requiresExplicitConsent: widening,
                disclosures: widening ? [.cloudKitPrivateDBBoundary] : []
            ))
        }
    }

    // MARK: - Local Agent Gate (macOS only)

    private static func diffLocalAgent(
        current: LocalAgentPrivacySpec,
        proposed: LocalAgentPrivacySpec,
        into changes: inout [PrivacyPolicyChange]
    ) {
        #if os(macOS)
        if current.enabled != proposed.enabled {
            if proposed.enabled {
                changes.append(PrivacyPolicyChange(
                    id: "localAgent.enabled",
                    gate: .localAgent,
                    field: "localAgent.enabled",
                    title: "Enable Local AI / MCP read-only access",
                    beforeSummary: "Disabled",
                    afterSummary: "Enabled (read-only stdio)",
                    direction: .widening,
                    irreversibility: .downstreamIrreversible,
                    requiresExplicitConsent: true,
                    disclosures: [
                        .localAgentDownstreamLLMIrreversible,
                        .thirdPartyPIIConsideration,
                        .redactionBestEffortOnly
                    ]
                ))
            } else {
                changes.append(PrivacyPolicyChange(
                    id: "localAgent.enabled",
                    gate: .localAgent,
                    field: "localAgent.enabled",
                    title: "Disable Local AI / MCP access",
                    beforeSummary: "Enabled",
                    afterSummary: "Disabled (existing rules preserved)",
                    direction: .tightening,
                    irreversibility: .reversible,
                    requiresExplicitConsent: false
                ))
            }
        }

        // Allowed apps
        let oldAllowed = current.canonicalAllowedAppSet
        let newAllowed = proposed.canonicalAllowedAppSet
        switch (oldAllowed, newAllowed) {
        case (.none, .some(let explicit)):
            changes.append(PrivacyPolicyChange(
                id: "localAgent.allowedApps.migrateV2",
                gate: .localAgent,
                field: "localAgent.allowedApps",
                title: "Migrate legacy unrestricted allowlist to explicit v2 allowlist",
                beforeSummary: "All apps (legacy v1)",
                afterSummary: explicit.isEmpty ? "Default-deny (0 apps)" : "\(explicit.count) explicit app(s)",
                direction: .tightening,
                irreversibility: .reversible,
                requiresExplicitConsent: false,
                disclosures: [.legacyUnrestrictedMigration]
            ))
        case (.some(let explicit), .none):
            changes.append(PrivacyPolicyChange(
                id: "localAgent.allowedApps.unrestricted",
                gate: .localAgent,
                field: "localAgent.allowedApps",
                title: "Remove per-app allowlist (allow all apps)",
                beforeSummary: "\(explicit.count) allowed app(s)",
                afterSummary: "All apps (unrestricted)",
                direction: .widening,
                irreversibility: .downstreamIrreversible,
                requiresExplicitConsent: true,
                disclosures: [
                    .localAgentDownstreamLLMIrreversible,
                    .thirdPartyPIIConsideration,
                    .legacyUnrestrictedMigration
                ]
            ))
        case (.some(let oldSet), .some(let newSet)):
            let added = newSet.subtracting(oldSet)
            let removed = oldSet.subtracting(newSet)
            if !added.isEmpty {
                let names = (proposed.allowedApps ?? []).filter { added.contains(SyncLogicalKey.canonicalAppName($0)) }
                changes.append(PrivacyPolicyChange(
                    id: "localAgent.allowedApps.added",
                    gate: .localAgent,
                    field: "localAgent.allowedApps",
                    title: "Allow additional apps for Local AI",
                    beforeSummary: "\(oldSet.count) allowed",
                    afterSummary: "+\(names.joined(separator: ", "))",
                    direction: .widening,
                    irreversibility: .downstreamIrreversible,
                    requiresExplicitConsent: true,
                    disclosures: [
                        .localAgentDownstreamLLMIrreversible,
                        .thirdPartyPIIConsideration,
                        .redactionBestEffortOnly
                    ]
                ))
            }
            if !removed.isEmpty {
                let names = (current.allowedApps ?? []).filter { removed.contains(SyncLogicalKey.canonicalAppName($0)) }
                changes.append(PrivacyPolicyChange(
                    id: "localAgent.allowedApps.removed",
                    gate: .localAgent,
                    field: "localAgent.allowedApps",
                    title: "Remove apps from Local AI allowlist",
                    beforeSummary: "\(oldSet.count) allowed",
                    afterSummary: "-\(names.joined(separator: ", "))",
                    direction: .tightening,
                    irreversibility: .reversible,
                    requiresExplicitConsent: false
                ))
            }
        case (.none, .none):
            break
        }

        // Workspace scope
        let oldWS = current.allowedWorkspaceIDs.map(Set.init)
        let newWS = proposed.allowedWorkspaceIDs.map(Set.init)
        if oldWS != newWS {
            switch (oldWS, newWS) {
            case (.some(let oldSet), .none):
                changes.append(PrivacyPolicyChange(
                    id: "localAgent.workspaces.unscoped",
                    gate: .localAgent,
                    field: "localAgent.allowedWorkspaceIDs",
                    title: "Remove workspace restriction for Local AI",
                    beforeSummary: "\(oldSet.count) workspace(s)",
                    afterSummary: "All workspaces",
                    direction: .widening,
                    irreversibility: .downstreamIrreversible,
                    requiresExplicitConsent: true,
                    disclosures: [.localAgentDownstreamLLMIrreversible, .thirdPartyPIIConsideration]
                ))
            case (.none, .some(let newSet)):
                changes.append(PrivacyPolicyChange(
                    id: "localAgent.workspaces.scoped",
                    gate: .localAgent,
                    field: "localAgent.allowedWorkspaceIDs",
                    title: "Restrict Local AI to specific workspaces",
                    beforeSummary: "All workspaces",
                    afterSummary: "\(newSet.count) workspace(s)",
                    direction: .tightening,
                    irreversibility: .reversible,
                    requiresExplicitConsent: false
                ))
            case (.some(let oldSet), .some(let newSet)):
                let added = newSet.subtracting(oldSet)
                let removed = oldSet.subtracting(newSet)
                if !added.isEmpty {
                    changes.append(PrivacyPolicyChange(
                        id: "localAgent.workspaces.added",
                        gate: .localAgent,
                        field: "localAgent.allowedWorkspaceIDs",
                        title: "Add workspaces to Local AI scope",
                        beforeSummary: "\(oldSet.count) workspace(s)",
                        afterSummary: "\(newSet.count) workspace(s) (+\(added.count))",
                        direction: .widening,
                        irreversibility: .downstreamIrreversible,
                        requiresExplicitConsent: true,
                        disclosures: [.localAgentDownstreamLLMIrreversible, .thirdPartyPIIConsideration]
                    ))
                }
                if !removed.isEmpty {
                    changes.append(PrivacyPolicyChange(
                        id: "localAgent.workspaces.removed",
                        gate: .localAgent,
                        field: "localAgent.allowedWorkspaceIDs",
                        title: "Remove workspaces from Local AI scope",
                        beforeSummary: "\(oldSet.count) workspace(s)",
                        afterSummary: "\(newSet.count) workspace(s) (-\(removed.count))",
                        direction: .tightening,
                        irreversibility: .reversible,
                        requiresExplicitConsent: false
                    ))
                }
            case (.none, .none):
                break
            }
        }

        // Lookback window
        if current.maxLookbackHours != proposed.maxLookbackHours {
            let widening: Bool
            switch (current.maxLookbackHours, proposed.maxLookbackHours) {
            case (.some, .none):
                widening = true
            case (.none, .some):
                widening = false
            case (.some(let oldH), .some(let newH)):
                widening = newH > oldH
            case (.none, .none):
                widening = false
            }
            changes.append(PrivacyPolicyChange(
                id: "localAgent.maxLookbackHours",
                gate: .localAgent,
                field: "localAgent.maxLookbackHours",
                title: widening ? "Expand Local AI history lookback" : "Shorten Local AI history lookback",
                beforeSummary: formatLookback(current.maxLookbackHours),
                afterSummary: formatLookback(proposed.maxLookbackHours),
                direction: widening ? .widening : .tightening,
                irreversibility: widening ? .downstreamIrreversible : .reversible,
                requiresExplicitConsent: widening,
                disclosures: widening ? [.localAgentDownstreamLLMIrreversible, .thirdPartyPIIConsideration] : []
            ))
        }

        // Max results per query
        if current.maxLimit != proposed.maxLimit {
            let widening = proposed.maxLimit > current.maxLimit
            changes.append(PrivacyPolicyChange(
                id: "localAgent.maxLimit",
                gate: .localAgent,
                field: "localAgent.maxLimit",
                title: widening ? "Increase max results per AI query" : "Decrease max results per AI query",
                beforeSummary: "\(current.maxLimit) per request",
                afterSummary: "\(proposed.maxLimit) per request",
                direction: widening ? .widening : .tightening,
                irreversibility: widening ? .downstreamIrreversible : .reversible,
                requiresExplicitConsent: widening,
                disclosures: widening ? [.localAgentDownstreamLLMIrreversible] : []
            ))
        }

        // Global safeguard flags
        diffProtectionFlag(
            id: "localAgent.protections.blockOTPCodes",
            field: "localAgent.protections.blockOTPCodes",
            name: "Block 2FA / OTP codes",
            before: current.protections.blockOTPCodes,
            after: proposed.protections.blockOTPCodes,
            into: &changes
        )
        diffProtectionFlag(
            id: "localAgent.protections.blockFinancialAlerts",
            field: "localAgent.protections.blockFinancialAlerts",
            name: "Block financial & banking alerts",
            before: current.protections.blockFinancialAlerts,
            after: proposed.protections.blockFinancialAlerts,
            into: &changes
        )
        diffProtectionFlag(
            id: "localAgent.protections.redactSensitiveDetails",
            field: "localAgent.protections.redactSensitiveDetails",
            name: "Redact sensitive links, cards & SSNs",
            before: current.protections.redactSensitiveDetails,
            after: proposed.protections.redactSensitiveDetails,
            into: &changes
        )
        diffProtectionFlag(
            id: "localAgent.protections.redactContacts",
            field: "localAgent.protections.redactContacts",
            name: "Redact email addresses, phones & handles",
            before: current.protections.redactContacts,
            after: proposed.protections.redactContacts,
            into: &changes
        )

        // Global blocked words
        let oldWords = Set(current.blockedWords.map { $0.lowercased() })
        let newWords = Set(proposed.blockedWords.map { $0.lowercased() })
        let removedWords = oldWords.subtracting(newWords)
        let addedWords = newWords.subtracting(oldWords)
        if !removedWords.isEmpty {
            changes.append(PrivacyPolicyChange(
                id: "localAgent.blockedWords.removed",
                gate: .localAgent,
                field: "localAgent.blockedWords",
                title: "Remove global blocked words",
                beforeSummary: "\(current.blockedWords.count) rule(s)",
                afterSummary: "Removed \(removedWords.count) rule(s)",
                direction: .widening,
                irreversibility: .downstreamIrreversible,
                requiresExplicitConsent: true,
                disclosures: [.localAgentDownstreamLLMIrreversible, .redactionBestEffortOnly]
            ))
        }
        if !addedWords.isEmpty {
            changes.append(PrivacyPolicyChange(
                id: "localAgent.blockedWords.added",
                gate: .localAgent,
                field: "localAgent.blockedWords",
                title: "Add global blocked words",
                beforeSummary: "\(current.blockedWords.count) rule(s)",
                afterSummary: "Added \(addedWords.count) rule(s)",
                direction: .tightening,
                irreversibility: .reversible,
                requiresExplicitConsent: false
            ))
        }

        // Per-app overrides (field visibility, effective protections, effective blocked words)
        let oldPolicy = current.toAgentReadPolicy()
        let newPolicy = proposed.toAgentReadPolicy()
        let allOverrideApps = Set(current.appOverrides.keys).union(proposed.appOverrides.keys).sorted()
        for appKey in allOverrideApps {
            let oldFields = oldPolicy.effectiveFields(forApp: appKey)
            let newFields = newPolicy.effectiveFields(forApp: appKey)
            if oldFields != newFields {
                var exposedFields: [String] = []
                var hiddenFields: [String] = []
                if !oldFields.title && newFields.title { exposedFields.append("title") }
                if oldFields.title && !newFields.title { hiddenFields.append("title") }
                if !oldFields.subtitle && newFields.subtitle { exposedFields.append("subtitle") }
                if oldFields.subtitle && !newFields.subtitle { hiddenFields.append("subtitle") }
                if !oldFields.body && newFields.body { exposedFields.append("body") }
                if oldFields.body && !newFields.body { hiddenFields.append("body") }

                if !exposedFields.isEmpty {
                    changes.append(PrivacyPolicyChange(
                        id: "localAgent.override.\(appKey).fields.widened",
                        gate: .localAgent,
                        field: "localAgent.appOverrides.\(appKey).fields",
                        title: "Expose additional fields for \(appKey)",
                        beforeSummary: oldFields.summaryLabel,
                        afterSummary: newFields.summaryLabel,
                        direction: .widening,
                        irreversibility: .downstreamIrreversible,
                        requiresExplicitConsent: true,
                        disclosures: [
                            .localAgentDownstreamLLMIrreversible,
                            .thirdPartyPIIConsideration,
                            .redactionBestEffortOnly
                        ]
                    ))
                }
                if !hiddenFields.isEmpty {
                    changes.append(PrivacyPolicyChange(
                        id: "localAgent.override.\(appKey).fields.tightened",
                        gate: .localAgent,
                        field: "localAgent.appOverrides.\(appKey).fields",
                        title: "Hide fields for \(appKey)",
                        beforeSummary: oldFields.summaryLabel,
                        afterSummary: newFields.summaryLabel,
                        direction: .tightening,
                        irreversibility: .reversible,
                        requiresExplicitConsent: false
                    ))
                }
            }

            let oldEffProt = oldPolicy.effectiveProtections(forApp: appKey)
            let newEffProt = newPolicy.effectiveProtections(forApp: appKey)
            if oldEffProt != newEffProt {
                let anyWeakened = (oldEffProt.blockOTPCodes && !newEffProt.blockOTPCodes)
                    || (oldEffProt.blockFinancialAlerts && !newEffProt.blockFinancialAlerts)
                    || (oldEffProt.redactSensitiveDetails && !newEffProt.redactSensitiveDetails)
                    || (oldEffProt.redactContacts && !newEffProt.redactContacts)
                let anyStrengthened = (!oldEffProt.blockOTPCodes && newEffProt.blockOTPCodes)
                    || (!oldEffProt.blockFinancialAlerts && newEffProt.blockFinancialAlerts)
                    || (!oldEffProt.redactSensitiveDetails && newEffProt.redactSensitiveDetails)
                    || (!oldEffProt.redactContacts && newEffProt.redactContacts)

                if anyWeakened {
                    changes.append(PrivacyPolicyChange(
                        id: "localAgent.override.\(appKey).protections.weakened",
                        gate: .localAgent,
                        field: "localAgent.appOverrides.\(appKey).protections",
                        title: "Weaken safeguards for \(appKey)",
                        beforeSummary: protectionSummary(oldEffProt),
                        afterSummary: protectionSummary(newEffProt),
                        direction: .widening,
                        irreversibility: .downstreamIrreversible,
                        requiresExplicitConsent: true,
                        disclosures: [.safeguardDisabledWarning, .localAgentDownstreamLLMIrreversible]
                    ))
                }
                if anyStrengthened {
                    changes.append(PrivacyPolicyChange(
                        id: "localAgent.override.\(appKey).protections.strengthened",
                        gate: .localAgent,
                        field: "localAgent.appOverrides.\(appKey).protections",
                        title: "Strengthen safeguards for \(appKey)",
                        beforeSummary: protectionSummary(oldEffProt),
                        afterSummary: protectionSummary(newEffProt),
                        direction: .tightening,
                        irreversibility: .reversible,
                        requiresExplicitConsent: false
                    ))
                }
            }

            let oldEffWords = Set(oldPolicy.effectiveBlockedWords(forApp: appKey).map { $0.lowercased() })
            let newEffWords = Set(newPolicy.effectiveBlockedWords(forApp: appKey).map { $0.lowercased() })
            let appRemoved = oldEffWords.subtracting(newEffWords)
            let appAdded = newEffWords.subtracting(oldEffWords)
            // Only emit per-app blocked-word deltas that aren't solely explained by the global list delta
            let netAppRemoved = appRemoved.subtracting(removedWords)
            let netAppAdded = appAdded.subtracting(addedWords)
            if !netAppRemoved.isEmpty {
                changes.append(PrivacyPolicyChange(
                    id: "localAgent.override.\(appKey).blockedWords.removed",
                    gate: .localAgent,
                    field: "localAgent.appOverrides.\(appKey).blockedWords",
                    title: "Remove blocked words for \(appKey)",
                    beforeSummary: "\(oldEffWords.count) effective rule(s)",
                    afterSummary: "\(newEffWords.count) effective rule(s)",
                    direction: .widening,
                    irreversibility: .downstreamIrreversible,
                    requiresExplicitConsent: true,
                    disclosures: [.localAgentDownstreamLLMIrreversible, .redactionBestEffortOnly]
                ))
            }
            if !netAppAdded.isEmpty {
                changes.append(PrivacyPolicyChange(
                    id: "localAgent.override.\(appKey).blockedWords.added",
                    gate: .localAgent,
                    field: "localAgent.appOverrides.\(appKey).blockedWords",
                    title: "Add blocked words for \(appKey)",
                    beforeSummary: "\(oldEffWords.count) effective rule(s)",
                    afterSummary: "\(newEffWords.count) effective rule(s)",
                    direction: .tightening,
                    irreversibility: .reversible,
                    requiresExplicitConsent: false
                ))
            }
        }
        #else
        _ = (current, proposed, changes)
        #endif
    }

    #if os(macOS)
    private static func diffProtectionFlag(
        id: String,
        field: String,
        name: String,
        before: Bool,
        after: Bool,
        into changes: inout [PrivacyPolicyChange]
    ) {
        guard before != after else { return }
        let widening = !after
        changes.append(PrivacyPolicyChange(
            id: id,
            gate: .localAgent,
            field: field,
            title: widening ? "Disable: \(name)" : "Enable: \(name)",
            beforeSummary: before ? "On" : "Off",
            afterSummary: after ? "On" : "Off",
            direction: widening ? .widening : .tightening,
            irreversibility: widening ? .downstreamIrreversible : .reversible,
            requiresExplicitConsent: widening,
            disclosures: widening ? [
                .safeguardDisabledWarning,
                .localAgentDownstreamLLMIrreversible,
                .redactionBestEffortOnly
            ] : []
        ))
    }

    private static func formatLookback(_ hours: Int?) -> String {
        guard let hours, hours > 0 else { return "All time" }
        if hours == 24 { return "24 hours" }
        if hours % 24 == 0 { return "\(hours / 24) days" }
        return "\(hours) hours"
    }

    private static func protectionSummary(_ flags: AgentProtectionFlags) -> String {
        let count = [
            flags.blockOTPCodes,
            flags.blockFinancialAlerts,
            flags.redactSensitiveDetails,
            flags.redactContacts
        ].filter { $0 }.count
        return "\(count) of 4 safeguards on"
    }
    #endif

    // MARK: - Automatic Update Checks Gate (macOS)

    private static func diffUpdateChecks(
        current: UpdateCheckPrivacySpec,
        proposed: UpdateCheckPrivacySpec,
        into changes: inout [PrivacyPolicyChange]
    ) {
        guard current.enabled != proposed.enabled else { return }
        let widening = proposed.enabled
        changes.append(PrivacyPolicyChange(
            id: "updateChecks.enabled",
            gate: .updateChecks,
            field: "updateChecks.enabled",
            title: widening ? "Enable automatic update checks" : "Disable automatic update checks",
            beforeSummary: current.enabled ? "Daily (GitHub Releases)" : "Off (manual only)",
            afterSummary: proposed.enabled ? "Daily (GitHub Releases)" : "Off (manual only)",
            direction: widening ? .widening : .tightening,
            irreversibility: .reversible,
            requiresExplicitConsent: widening,
            disclosures: widening ? [.githubReleaseUpdateCheck] : []
        ))
    }
}
