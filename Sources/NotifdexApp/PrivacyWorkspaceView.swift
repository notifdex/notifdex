#if os(macOS)
import AppKit
import NotifdexCore
import NotifdexMac
import SwiftUI
import UniformTypeIdentifiers

enum PrivacyDetailSection: String, CaseIterable, Identifiable, Hashable {
    case capture
    case cloudSync
    case localAI
    case storageTelemetry

    var id: String { rawValue }
}

enum PrivacyInspectorTab: String, CaseIterable, Identifiable {
    case runtimeAudit = "Runtime Audit"
    case policyJSON = "Policy JSON"
    case importPolicy = "Import Policy"

    var id: String { rawValue }
}

@MainActor
final class PrivacyWorkspaceModel: ObservableObject {
    @Published var expandedSections: Set<PrivacyDetailSection> = []
    @Published var showingInspector = false
    @Published var inspectorTab: PrivacyInspectorTab = .runtimeAudit
    @Published var importDraft = ""
    @Published var importError: String?
    @Published var inspectorFeedback: String?

    func toggle(_ section: PrivacyDetailSection) {
        if expandedSections.contains(section) {
            expandedSections.remove(section)
        } else {
            expandedSections.insert(section)
        }
    }

    func copyToClipboard(_ text: String, feedback: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        inspectorFeedback = feedback
    }
}

/// Calm, progressive-disclosure macOS Privacy Control Plane (`WorkflowMode.privacy`, Issue #356).
/// - Layer 1 (default): single centered editorial column with plain-English posture headline,
///   conditional drift callout, two orthogonal boundary switches, and 4 collapsed detail rows.
/// - Layer 2 (on click): smooth inline disclosure for controls, honest boundaries, and considerations.
/// - Layer 3 (`Inspect…` / `Technical details & Policy JSON…`): full Runtime Audit (POSIX 0600,
///   SHA-256 digest, evaluator counts, 7d MCP stats, locked future gates), Policy JSON, and Import.
/// Strictly avoids `@State` per `test_macos_build_contract.py`.
@MainActor
struct PrivacyWorkspaceView: View {
    @ObservedObject var appModel: AppModel
    @StateObject private var vm = PrivacyWorkspaceModel()
    var onOpenAgents: (() -> Void)? = nil

    @Environment(\.notifdexAppearanceConfig) private var appearanceConfig
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var dark: Bool { colorScheme == .dark }
    private var tokens: ThemeTokens { ThemeTokens(theme: appearanceConfig.colorTheme, dark: dark) }
    private var spec: PrivacyPolicySpec { appModel.currentPrivacySpec }
    private var status: PrivacyRuntimeStatus { appModel.privacyRuntimeStatus }
    private var drift: PrivacyDriftReport { appModel.privacyDriftReport }
    private var preset: PrivacyPosturePreset { appModel.currentPrivacyPreset }

    private var celadon: Color { Color(red: 0.34, green: 0.68, blue: 0.54) }
    private var amber: Color {
        dark
            ? Color(red: 0.88, green: 0.58, blue: 0.26)
            : Color(red: 0.68, green: 0.36, blue: 0.08)
    }
    private var vermilion: Color { Color(red: 0.84, green: 0.28, blue: 0.24) }

    private var pairedWatchCount: Int {
        status.syncDevices.filter { $0.platform == .watch && $0.status == .paired }.count
    }

    var body: some View {
        ZStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    editorialHeader

                    if let statusMessage = appModel.privacyStatusMessage {
                        inlineToast(message: statusMessage, isError: false)
                    }
                    if let errorMessage = appModel.privacyError {
                        inlineToast(message: errorMessage, isError: true)
                    }

                    if !drift.items.isEmpty {
                        driftCallout
                    }

                    boundariesSection

                    detailsListSection

                    footerSection
                }
                .frame(maxWidth: 660, alignment: .leading)
                .padding(.vertical, 16)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, alignment: .center)
            }

            if vm.showingInspector {
                technicalInspectorOverlay
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97)))
                    .zIndex(5)
            }
        }
        .onKeyPress(.escape) {
            if vm.showingInspector {
                vm.showingInspector = false
                return .handled
            }
            return .ignored
        }
        .onAppear {
            appModel.refreshAgentAccess()
            appModel.refreshPrivacyStatus()
        }
    }

    // MARK: - Layer 1: Editorial Posture Header

    private var editorialHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: postureIconName)
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(postureIconColor)

                Text(postureHeadline)
                    .font(.system(size: 22, weight: .regular, design: .serif))
                    .foregroundStyle(.primary)

                Spacer(minLength: 8)

                Button("Inspect…") {
                    vm.inspectorFeedback = nil
                    vm.importError = nil
                    vm.inspectorTab = .runtimeAudit
                    vm.showingInspector = true
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                .help("Open Runtime Audit and Policy JSON")
            }

            Text(calmStatusSubhead)
                .font(.system(size: 12.5))
                .foregroundStyle(drift.hasCritical ? vermilion : (drift.hasWarnings ? amber : .secondary))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 2)
    }

    private var postureIconName: String {
        if drift.hasCritical { return "exclamationmark.shield" }
        if drift.hasWarnings { return "exclamationmark.triangle" }
        return "lock.shield"
    }

    private var postureIconColor: Color {
        if drift.hasCritical { return vermilion }
        if drift.hasWarnings { return amber }
        return tokens.accent
    }

    private var postureHeadline: String {
        switch preset {
        case .strictLocalOnly:
            "Everything stays on this Mac"
        case .privateAppleSync:
            "Synced across your Apple devices"
        case .localOnlyWithAI:
            "Local archive, shared with local AI"
        case .syncAndLocalAI:
            "Apple sync and local AI active"
        case .custom:
            "Custom privacy boundaries"
        }
    }

    private var calmStatusSubhead: String {
        let issueCount = drift.items.filter { $0.severity >= .warning }.count
        if drift.hasCritical {
            return "\(issueCount) \(issueCount == 1 ? "issue needs" : "issues need") attention · No Notifdex servers or telemetry."
        }
        if issueCount > 0 {
            return "\(issueCount) runtime \(issueCount == 1 ? "notice" : "notices") · Review below."
        }
        return "All checks match your settings · No Notifdex servers or telemetry."
    }

    private func inlineToast(message: String, isError: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(isError ? vermilion : celadon)
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button {
                if isError { appModel.privacyError = nil }
                else { appModel.privacyStatusMessage = nil }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss message")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .notifdexSurface(.card)
    }

    // MARK: - Conditional Drift Callout (hidden when empty)

    private var driftCallout: some View {
        let accent = drift.hasCritical ? vermilion : (drift.hasWarnings ? amber : tokens.accent)

        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(drift.items.enumerated()), id: \.element.id) { idx, item in
                if idx > 0 {
                    Rectangle().fill(tokens.hairline).frame(height: 0.5)
                }
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.primary)
                        Text(item.observedSummary)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 6) {
                        if let secondary = item.secondaryAction, secondary != .none {
                            Button(reconciliationTitle(for: secondary)) {
                                appModel.reconcilePrivacyDrift(secondary)
                            }
                            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                            .fixedSize()
                        }
                        if item.action != .none {
                            Button(reconciliationTitle(for: item.action)) {
                                appModel.reconcilePrivacyDrift(item.action)
                            }
                            .buttonStyle(NotifdexGlassButtonStyle(emphasis: item.severity >= .warning ? .prominent : .regular))
                            .fixedSize()
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .notifdexSurface(.card)
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(accent)
                .frame(width: 3)
                .padding(.vertical, 6)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Privacy drift alerts")
    }

    // MARK: - Layer 1: Two Orthogonal Boundary Switches

    private var boundariesSection: some View {
        let agent = spec.localAgent ?? LocalAgentPrivacySpec.defaultSecure(enabled: false)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Where your data can go")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                    .tracking(0.4)
                Spacer(minLength: 8)
                if preset != .strictLocalOnly {
                    Button("Reset to Local Only") {
                        appModel.requestPreset(.strictLocalOnly)
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11.5))
                }
            }
            .padding(.horizontal, 2)

            VStack(alignment: .leading, spacing: 0) {
                // Boundary 1: Private iCloud Sync
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: "icloud")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(spec.cloudKitSync.enabled ? tokens.accent : .secondary)
                        .frame(width: 20, alignment: .center)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Private iCloud Sync")
                            .font(.system(size: 13.5, weight: .medium))
                        Text(syncBoundarySubtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 12)

                    Toggle("Private iCloud Sync", isOn: Binding(
                        get: { spec.cloudKitSync.enabled },
                        set: { enabled in
                            if enabled {
                                appModel.requestEnableCloudKitSync()
                            } else {
                                appModel.requestTurnOffSyncPrompt()
                            }
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 13)

                Rectangle()
                    .fill(tokens.hairline)
                    .frame(height: 0.5)
                    .padding(.leading, 46)

                // Boundary 2: Local AI Assistants
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: "terminal")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(agent.enabled ? tokens.accent : .secondary)
                        .frame(width: 20, alignment: .center)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Local AI Assistants")
                            .font(.system(size: 13.5, weight: .medium))
                        Text(aiBoundarySubtitle(agent))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 12)

                    Toggle("Local AI Assistants", isOn: Binding(
                        get: { agent.enabled },
                        set: { enabled in
                            var updated = appModel.agentAccessPolicy
                            updated.enabled = enabled
                            if enabled && updated.allowedApps == nil {
                                updated.allowedApps = []
                            }
                            appModel.requestAgentAccessChange(
                                updated,
                                title: enabled ? "Enable Local AI Assistants?" : "Turn Off Local AI Assistants"
                            )
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 13)
            }
            .notifdexSurface(.card)
        }
    }

    private var syncBoundarySubtitle: String {
        if !spec.cloudKitSync.enabled {
            return "Off — notifications stay on this Mac only"
        }
        let paired = max(1, status.pairedDeviceCount)
        let deviceLabel = paired == 1 ? "1 paired device" : "\(paired) paired devices"
        return spec.cloudKitSync.autoSyncEnabled
            ? "On — syncing across \(deviceLabel)"
            : "Manual only — \(deviceLabel)"
    }

    private func aiBoundarySubtitle(_ agent: LocalAgentPrivacySpec) -> String {
        if !agent.enabled {
            return "Off — no AI clients can read notifications"
        }
        if agent.isLegacyUnrestrictedAllowlist {
            return "On — legacy unrestricted allowlist (migration recommended)"
        }
        let count = agent.allowedApps?.count ?? 0
        return "On — \(count) allowed \(count == 1 ? "app" : "apps") · read-only local MCP"
    }

    // MARK: - Layer 2: Quiet 4-Row Disclosure List

    private var detailsListSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Details & controls")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .tracking(0.4)
                .padding(.horizontal, 2)

            VStack(alignment: .leading, spacing: 0) {
                disclosureRow(
                    section: .capture,
                    icon: "bell.badge",
                    title: "Capture & Permissions",
                    summary: captureRowSummary,
                    driftSeverity: highestIssueSeverity(for: .capture)
                ) {
                    captureDetailsContent
                }

                rowDivider

                disclosureRow(
                    section: .cloudSync,
                    icon: "icloud",
                    title: "Private iCloud Sync",
                    summary: cloudSyncRowSummary,
                    driftSeverity: highestIssueSeverity(for: .cloudKitSync)
                ) {
                    cloudSyncDetailsContent
                }

                rowDivider

                disclosureRow(
                    section: .localAI,
                    icon: "terminal",
                    title: "Local AI Access",
                    summary: localAIRowSummary,
                    driftSeverity: highestIssueSeverity(for: .localAgent)
                ) {
                    localAIDetailsContent
                }

                rowDivider

                disclosureRow(
                    section: .storageTelemetry,
                    icon: "internaldrive",
                    title: "Storage & Telemetry",
                    summary: storageTelemetryRowSummary,
                    driftSeverity: highestIssueSeverity(for: .storage)
                ) {
                    storageTelemetryDetailsContent
                }
            }
            .notifdexSurface(.card)
        }
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(tokens.hairline)
            .frame(height: 0.5)
            .padding(.leading, 46)
    }

    private func disclosureRow<Content: View>(
        section: PrivacyDetailSection,
        icon: String,
        title: String,
        summary: String,
        driftSeverity: PrivacyDriftSeverity?,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let expanded = vm.expandedSections.contains(section)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if reduceMotion {
                    vm.toggle(section)
                } else {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        vm.toggle(section)
                    }
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: icon)
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, alignment: .center)

                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)

                    Spacer(minLength: 8)

                    if let driftSeverity {
                        Circle()
                            .fill(driftSeverity == .critical ? vermilion : amber)
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)
                    }

                    Text(summary)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 12)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title), \(summary)")
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")

            if expanded {
                VStack(alignment: .leading, spacing: 10) {
                    content()
                }
                .padding(.leading, 46)
                .padding(.trailing, 14)
                .padding(.bottom, 14)
                .transition(.opacity)
            }
        }
    }

    // Row 1: Capture & Permissions
    private var captureRowSummary: String {
        let axGranted = status.accessibilityGranted ?? appModel.state.permissionGranted
        if !axGranted { return "Needs Access" }
        if spec.capture.paused { return "Paused" }
        let count = spec.capture.enabledAppLabels.count
        return "Active · \(count) \(count == 1 ? "app" : "apps")"
    }

    private var captureDetailsContent: some View {
        let axGranted = status.accessibilityGranted ?? appModel.state.permissionGranted
        let fdaGranted = status.fullDiskAccessGranted ?? false
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                detailFact("Accessibility", value: axGranted ? "Granted" : "Not granted")
                detailFact(
                    "Missed-alert recovery",
                    value: status.silentDatabaseRecoveryActive
                        ? "Silent background (Full Disk Access)"
                        : (fdaGranted ? "Visual (silent DB paused)" : "Visual (Accessibility only)")
                )
            }

            HStack {
                Text("Pause capture")
                    .font(.system(size: 12.5))
                Spacer()
                Toggle("Pause capture", isOn: appModel.pauseBinding)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(!appModel.state.ready || appModel.saving)
            }

            if fdaGranted {
                HStack {
                    Text("Silent database recovery (usernoted)")
                        .font(.system(size: 12.5))
                    Spacer()
                    Toggle("Silent database recovery", isOn: Binding(
                        get: { spec.capture.silentDatabaseRecoveryEnabled },
                        set: { enabled in appModel.requestSilentDatabaseRecoveryChange(enabled) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(!appModel.state.ready || appModel.saving)
                }
            }

            Text("Accessibility reads macOS Notification Center alerts only for apps you enable. Optional Full Disk Access grants broad disk read privilege under macOS, while Notifdex restricts itself to read-only queries on Apple's local usernoted database for enabled apps. Captured alerts include messages sent by other people.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                if !axGranted {
                    Button("Grant Accessibility…") {
                        appModel.permission()
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                } else if !fdaGranted {
                    Button("Full Disk Access…") {
                        appModel.requestOpenFullDiskAccessSettings()
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                }
                Button("Manage Apps…") {
                    appModel.openUtilityModal(.apps)
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                Button("Recovery…") {
                    appModel.openSettings(tab: .recovery)
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
            }
        }
    }

    // Row 2: Private iCloud Sync
    private var cloudSyncRowSummary: String {
        if !spec.cloudKitSync.enabled { return "Off" }
        let paired = max(1, status.pairedDeviceCount)
        let mode = spec.cloudKitSync.autoSyncEnabled ? "Auto" : "Manual"
        return "\(mode) · \(paired) \(paired == 1 ? "device" : "devices")"
    }

    private var appleWatchTruthSentence: String {
        if !spec.cloudKitSync.enabled {
            return "Apple Watch stays separate until Private iCloud Sync is turned on."
        }
        let suffix = pairedWatchCount > 0
            ? " Includes \(pairedWatchCount) paired \(pairedWatchCount == 1 ? "Apple Watch" : "Apple Watches")."
            : ""
        return "Apple Watch syncs directly through your Private iCloud account (Watch widgets cache only non-hidden summaries on your Watch).\(suffix)"
    }

    private var cloudSyncDetailsContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                detailFact("iCloud account", value: status.cloudKitAccountStatus.displayLabel)
                detailFact("Paired devices", value: "\(status.pairedDeviceCount)")
            }

            if spec.cloudKitSync.enabled {
                HStack {
                    Text("Automatic background sync")
                        .font(.system(size: 12.5))
                    Spacer()
                    Toggle("Automatic background sync", isOn: Binding(
                        get: { spec.cloudKitSync.autoSyncEnabled },
                        set: { enabled in appModel.requestAutoSyncChange(enabled) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }
            }

            Text("Syncs non-hidden alerts, read/flag/save states, people, notes, workspaces, templates, Hide Rules, and opaque hidden-alert markers through your private Apple iCloud account. Hidden Mac alert text stays strictly local. \(appleWatchTruthSentence)")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)

            Text("Apple manages iCloud encryption keys unless you enable Apple Advanced Data Protection. Revoking this Mac or pruning local storage stops future sync without automatically deleting prior snapshot records in iCloud.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                if spec.cloudKitSync.enabled {
                    Button("Pause / Revoke…") {
                        appModel.requestTurnOffSyncPrompt()
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                }
                Button("Sync Settings…") {
                    appModel.openSettings(tab: .sync)
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
            }
        }
    }

    // Row 3: Local AI Access
    private var localAIRowSummary: String {
        let agent = spec.localAgent ?? LocalAgentPrivacySpec.defaultSecure(enabled: false)
        if !agent.enabled { return "Off" }
        if agent.isLegacyUnrestrictedAllowlist { return "All apps (legacy)" }
        let apps = agent.allowedApps?.count ?? 0
        let filters = enabledProtectionCount(agent.protections)
        return "\(apps) \(apps == 1 ? "app" : "apps") · \(filters)/4 filters"
    }

    private var localAIDetailsContent: some View {
        let agent = spec.localAgent ?? LocalAgentPrivacySpec.defaultSecure(enabled: false)
        let lookbackText: String = {
            if let hours = agent.maxLookbackHours {
                return hours == 24 ? "Last 24 hours" : "Last \(hours / 24) days"
            }
            return "All time"
        }()

        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                detailFact(
                    "Allowed apps",
                    value: agent.allowedApps.map { "\($0.count) (default-deny)" } ?? "All apps (legacy v1)"
                )
                detailFact(
                    "Query scope",
                    value: "\(lookbackText) · \(agent.maxLimit) per request · \(enabledProtectionCount(agent.protections))/4 protections"
                )
            }

            Text("Local MCP runs strictly read-only over local stdio, but Notifdex cannot detect whether your AI client uses a local model or forwards returned text to a cloud LLM provider. Transmission to a cloud API is irreversible and cannot be recalled. Local redaction is defense-in-depth, not a guarantee against leaking third-party personal messages or prompt injection.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button("Configure Rules & Preview in Agents →") {
                    if let onOpenAgents { onOpenAgents() }
                    else { appModel.openAgentsWorkspace() }
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
            }
        }
    }

    // Row 4: Storage & Telemetry
    private var storageTelemetryRowSummary: String {
        let size = appModel.storageReport?.formattedTotalSize ?? StorageUsageReport.formatBytes(status.databaseBytes)
        return "\(size) · No telemetry"
    }

    private var storageTelemetryDetailsContent: some View {
        let size = appModel.storageReport?.formattedTotalSize ?? StorageUsageReport.formatBytes(status.databaseBytes)
        let protectedCount = appModel.storageReport?.protectedObservationCount ?? 0

        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                detailFact("Local archive", value: "\(size) · \(status.observationCount.formatted()) saved (\(protectedCount.formatted()) protected)")
                detailFact("Retention", value: "Manual cleanup only")
                detailFact("Automatic Update Checks", value: (spec.updateChecks?.enabled == true) ? "Daily (GitHub Releases)" : "Off (manual only)")
                detailFact("Notifdex App Telemetry", value: "None")
                detailFact("Apple OS Crash & Hang Diagnostics", value: "macOS-Controlled")
            }

            Toggle("Automatically check for macOS updates", isOn: Binding(
                get: { spec.updateChecks?.enabled == true },
                set: { enabled in appModel.requestAutomaticUpdateChecksChange(enabled) }
            ))
            .toggleStyle(.switch)
            .font(.system(size: 12, weight: .medium))

            Text("When enabled, Notifdex performs an anonymous, ETag-cached HTTPS GET directly to GitHub's public /repos/notifdex/notifdex/releases/latest API at most once every 24 hours (0 Notifdex servers, 0 cookies, 0 telemetry). Stays off in Local Only mode.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)

            Text("Data lives in ~/Library/Application Support/Notifdex with owner-only (0600) permissions and relies on macOS FileVault when enabled. Because Notifdex is unsandboxed, other local tools running under your macOS account can read that folder, and clearing capture.db does not remove mcp-audit.db query snippets.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)

            Text("Notifdex includes zero analytics, crash, or ad SDKs. For Developer ID macOS builds (Homebrew / DMG), Apple OS Crash & Hang Diagnostics stay local in ~/Library/Logs/DiagnosticReports/ unless you manually share them; Apple diagnostics contain scrubbed crash stack traces, not notification contents or database files.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button("Storage & Cleanup…") {
                    appModel.openSettings(tab: .storage)
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                Button("Show in Finder") {
                    appModel.revealDataFolder()
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                Button("macOS Analytics…") {
                    appModel.openSystemAnalyticsSettings()
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
            }
        }
    }

    private func detailFact(_ label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(.primary)
                .multilineTextAlignment(.trailing)
        }
    }

    // MARK: - Quiet Footer (Layer 3 Entry + Disclaimer)

    private var footerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                vm.inspectorFeedback = nil
                vm.importError = nil
                vm.inspectorTab = .runtimeAudit
                vm.showingInspector = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Text("Technical details & Policy JSON…")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .notifdexSurface(.card)

            Text("Boundary descriptions and privacy considerations are informational only and do not constitute legal advice.")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Layer 3: Technical Inspector Sheet (Runtime Audit · Policy JSON · Import)

    private var technicalInspectorOverlay: some View {
        let scrimOpacity: Double = if reduceTransparency || contrast == .increased {
            dark ? 0.48 : 0.26
        } else {
            dark ? 0.34 : 0.16
        }

        return ZStack {
            Color.black.opacity(scrimOpacity)
                .contentShape(Rectangle())
                .onTapGesture { vm.showingInspector = false }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Technical Details & Policy JSON")
                            .font(.system(size: 15, weight: .regular, design: .serif))
                        Text("Live runtime probes, file permissions, and portable declarative spec.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Button("Done") {
                        vm.showingInspector = false
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                }
                .padding(16)

                Rectangle().fill(tokens.hairline).frame(height: 0.5)

                HStack(spacing: 8) {
                    Picker("Inspector Tab", selection: $vm.inspectorTab) {
                        ForEach(PrivacyInspectorTab.allCases) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 320)

                    Spacer()

                    if let feedback = vm.inspectorFeedback {
                        Text(feedback)
                            .font(.system(size: 11.5))
                            .foregroundStyle(celadon)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                Rectangle().fill(tokens.hairline).frame(height: 0.5)

                switch vm.inspectorTab {
                case .runtimeAudit:
                    runtimeAuditTab
                case .policyJSON:
                    snapshotJSONTab
                case .importPolicy:
                    importJSONTab
                }
            }
            .frame(maxWidth: 640, maxHeight: 500)
            .notifdexGlassModal(cornerRadius: 14)
            .padding(16)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Technical Details & Policy JSON")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var runtimeAuditTab: some View {
        let auditCount = status.agentAuditSummary?.queryCountLast7Days ?? 0
        let digestShort = String(PrivacyPolicyCodec.contentDigest(spec).prefix(16))

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Last runtime probe")
                            .font(.system(size: 12, weight: .medium))
                        if status.probedAt > 0 {
                            CalmRelativeTimeText(timestamp: status.probedAt)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button(appModel.privacyProbing ? "Checking…" : "Re-check Now") {
                        appModel.refreshPrivacyStatus()
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                    .disabled(appModel.privacyProbing)
                }
                .padding(12)
                .notifdexSurface(.card)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Policy & CloudKit")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    detailFact("Policy SHA-256 digest", value: digestShort)
                    detailFact("CloudKit container", value: "iCloud.com.notifdex.shared")
                    detailFact("CloudKit entitlement", value: status.cloudKitEntitled ? "Entitled" : "Not entitled")
                    detailFact("MCP queries (7 days)", value: "\(auditCount) logged locally")
                    if let preview = appModel.privacyPreviewCounts, preview.evaluatedTotal > 0 {
                        detailFact(
                            "Local AI dry-run (last \(preview.evaluatedTotal))",
                            value: "\(preview.allowed) allowed · \(preview.redacted) redacted · \(preview.blocked) blocked"
                        )
                    }
                }
                .padding(12)
                .notifdexSurface(.card)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Local file permissions (expected 0600)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    ForEach(status.fileSecurity, id: \.fileName) { file in
                        HStack(spacing: 8) {
                            Image(systemName: file.isTooPermissive ? "exclamationmark.shield.fill" : (file.exists ? "checkmark.circle.fill" : "minus.circle"))
                                .font(.system(size: 11))
                                .foregroundStyle(file.isTooPermissive ? vermilion : (file.exists ? celadon : .secondary))
                            Text(file.fileName)
                                .font(.system(size: 12, design: .monospaced))
                            Spacer()
                            Text(file.exists ? (file.formattedOctalMode ?? "present") : "not created")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(file.isTooPermissive ? vermilion : .secondary)
                            if file.isTooPermissive {
                                Button("Fix 0600") {
                                    appModel.reconcilePrivacyDrift(.hardenFilePermissions(fileName: file.fileName))
                                }
                                .buttonStyle(.link)
                                .font(.system(size: 11.5, weight: .semibold))
                            }
                        }
                    }
                }
                .padding(12)
                .notifdexSurface(.card)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Future capabilities (architecturally absent / locked closed)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    detailFact("Cloud AI / Hosted Summaries", value: "Locked Closed")
                    detailFact("Notifdex Cloud Relay / Web Access", value: "Locked Closed")
                    detailFact("Write / Send-Message Agent Tools", value: "Locked Closed")
                }
                .padding(12)
                .notifdexSurface(.card)
            }
            .padding(16)
        }
    }

    private var snapshotJSONTab: some View {
        let jsonString = buildLiveSnapshotJSON()
        return VStack(alignment: .leading, spacing: 10) {
            ScrollView {
                Text(jsonString)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tokens.subtleFill))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(tokens.hairline, lineWidth: 0.5))

            HStack(spacing: 8) {
                Text("Digest: \(PrivacyPolicyCodec.contentDigest(spec).prefix(12))")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("Copy Snapshot") {
                    vm.copyToClipboard(jsonString, feedback: "Copied snapshot JSON")
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))

                Button("Export Policy Spec…") {
                    exportPolicyJSON()
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
            }
        }
        .padding(16)
    }

    private var importJSONTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Paste or choose a Notifdex Privacy Policy JSON file (schemaVersion \(PrivacyPolicySpec.currentSchemaVersion)). Any change is previewed before applying.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            TextEditor(text: $vm.importDraft)
                .font(.system(size: 11.5, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tokens.subtleFill))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(tokens.hairline, lineWidth: 0.5))

            if let err = vm.importError {
                Text(err)
                    .font(.system(size: 11.5))
                    .foregroundStyle(vermilion)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button("Choose File…") {
                    chooseImportJSONFile()
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))

                Button("Load Current Spec") {
                    vm.importError = nil
                    vm.importDraft = (try? PrivacyPolicyCodec.encodeCanonicalJSONString(spec, prettyPrinted: true)) ?? ""
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))

                Spacer()

                Button("Preview & Apply…") {
                    validateAndPreviewImport()
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                .disabled(vm.importDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
    }

    // MARK: - Helpers

    private struct PrivacySnapshotEnvelope: Encodable {
        let spec: PrivacyPolicySpec
        let status: PrivacyRuntimeStatus
        let drift: PrivacyDriftReport
    }

    private func buildLiveSnapshotJSON() -> String {
        let envelope = PrivacySnapshotEnvelope(
            spec: PrivacyPolicyCodec.portableSpec(from: spec),
            status: status,
            drift: drift
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(envelope) {
            return String(decoding: data, as: UTF8.self)
        }
        return (try? PrivacyPolicyCodec.encodeCanonicalJSONString(spec, prettyPrinted: true)) ?? "{}"
    }

    private func exportPolicyJSON() {
        guard let data = try? PrivacyPolicyCodec.encodeCanonicalJSON(spec, prettyPrinted: true) else {
            vm.inspectorFeedback = "Failed to encode policy JSON"
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "notifdex-privacy-policy.json"
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try data.write(to: url, options: .atomic)
                vm.inspectorFeedback = "Exported \(url.lastPathComponent)"
            } catch {
                vm.inspectorFeedback = "Export failed: \(error.localizedDescription)"
            }
        }
    }

    private func chooseImportJSONFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let raw = try Data(contentsOf: url)
                vm.importDraft = String(decoding: raw, as: UTF8.self)
                vm.importError = nil
            } catch {
                vm.importError = "Could not read file: \(error.localizedDescription)"
            }
        }
    }

    private func validateAndPreviewImport() {
        vm.importError = nil
        let raw = Data(vm.importDraft.utf8)
        do {
            let imported = try PrivacyPolicyCodec.decodeAndValidate(raw, expectedPlatform: .macOS)
            vm.showingInspector = false
            appModel.requestPrivacyChange(
                to: imported,
                title: "Import Privacy Policy?",
                subtitle: "Review the exact differences between your active policy and the imported JSON specification.",
                forcePreview: true
            )
        } catch {
            vm.importError = error.localizedDescription
        }
    }

    private func highestIssueSeverity(for gate: PrivacyGateKind) -> PrivacyDriftSeverity? {
        drift.items(for: gate).filter { $0.severity >= .warning }.map(\.severity).max()
    }

    private func enabledProtectionCount(_ flags: AgentProtectionFlags) -> Int {
        [flags.blockOTPCodes, flags.blockFinancialAlerts, flags.redactSensitiveDetails, flags.redactContacts]
            .filter { $0 }
            .count
    }

    private func reconciliationTitle(for action: PrivacyReconciliationAction) -> String {
        switch action {
        case .none: ""
        case .openAccessibilitySettings: "Open Accessibility"
        case .openFullDiskAccessSettings: "Full Disk Access"
        case .openAppsSettings: "Open Apps"
        case .disableSync: "Turn Off Sync"
        case .retryCloudKitProbe: "Re-check iCloud"
        case .openSystemSettings: "System Settings"
        case .syncNow: "Sync Now"
        case .revokePeer: "Revoke Peer"
        case .hardenFilePermissions: "Fix to 0600"
        case .reloadAgentPolicyFromDisk: "Reload from Disk"
        case .rewriteAgentPolicyToDisk: "Overwrite Disk"
        case .migrateAgentPolicyToV2Allowlist: "Switch to Default-Deny"
        case .disableLocalAgentAccess: "Turn Off AI"
        case .openAgentsWorkspace: "Open Agents"
        }
    }
}
#endif
