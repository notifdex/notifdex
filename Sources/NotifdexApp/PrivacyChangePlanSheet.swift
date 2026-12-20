#if os(macOS)
import NotifdexCore
import SwiftUI

/// Shared Plan / Diff confirmation sheet presented at the App Center root whenever a user
/// widens any privacy boundary (from Privacy, Agents, Settings, or Policy JSON Import).
/// Strictly avoids `@State` per `test_macos_build_contract.py`; confirmation state lives on `AppModel`.
@MainActor
struct PrivacyChangePlanSheet: View {
    @ObservedObject var appModel: AppModel
    let presentation: PrivacyChangePlanPresentation

    @Environment(\.notifdexAppearanceConfig) private var appearanceConfig
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var dark: Bool { colorScheme == .dark }
    private var tokens: ThemeTokens { ThemeTokens(theme: appearanceConfig.colorTheme, dark: dark) }
    private var plan: PrivacyChangePlan { presentation.plan }

    private var riskAccent: Color {
        if presentation.requiresExplicitAcknowledgment {
            return Color(red: 0.84, green: 0.28, blue: 0.24)
        }
        if plan.overallDirection == .widening {
            return Color(red: 0.86, green: 0.54, blue: 0.22)
        }
        return tokens.accent
    }

    private var headerSymbol: String {
        if presentation.requiresExplicitAcknowledgment {
            return "exclamationmark.shield.fill"
        }
        if plan.overallDirection == .widening {
            return "lock.shield"
        }
        return "checkmark.shield"
    }

    private var canApply: Bool {
        if presentation.requiresExplicitAcknowledgment {
            return appModel.pendingPrivacyPlanAcknowledged
        }
        return true
    }

    var body: some View {
        let scrimOpacity: Double = if reduceTransparency || contrast == .increased {
            dark ? 0.50 : 0.28
        } else {
            dark ? 0.36 : 0.18
        }

        ZStack {
            Color.black.opacity(scrimOpacity)
                .contentShape(Rectangle())
                .onTapGesture { appModel.cancelPendingPrivacyPlan() }
                .accessibilityHidden(true)

            Button("") { appModel.cancelPendingPrivacyPlan() }
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 0) {
                header

                Rectangle()
                    .fill(tokens.hairline)
                    .frame(height: 0.5)

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if let delta = presentation.dryRunDeltaSummary {
                            HStack(spacing: 8) {
                                Image(systemName: "eye")
                                    .font(.system(size: 12))
                                    .foregroundStyle(riskAccent)
                                Text(delta)
                                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .notifdexSurface(.card)
                        }

                        diffSection

                        if !plan.disclosures.isEmpty {
                            disclosuresSection
                        }

                        if presentation.requiresExplicitAcknowledgment {
                            Toggle(isOn: $appModel.pendingPrivacyPlanAcknowledged) {
                                Text("I understand that data leaving this boundary cannot be automatically recalled.")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .toggleStyle(.checkbox)
                            .padding(12)
                            .notifdexSurface(.card)
                        }

                        Text("Boundary notices are informational only and do not constitute legal advice.")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(18)
                }
                .frame(maxHeight: 420)

                Rectangle()
                    .fill(tokens.hairline)
                    .frame(height: 0.5)

                footer
            }
            .frame(width: 500)
            .notifdexGlassModal(cornerRadius: 14)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Review privacy boundary change")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: headerSymbol)
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(riskAccent)
                .frame(width: 32, height: 32)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(riskAccent.opacity(dark ? 0.16 : 0.10))
                )

            VStack(alignment: .leading, spacing: 3) {
                Text(presentation.title)
                    .font(.system(size: 17, weight: .regular, design: .serif))
                    .foregroundStyle(.primary)

                if let subtitle = presentation.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(18)
    }

    private var diffSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(plan.changes.enumerated()), id: \.element.id) { idx, change in
                if idx > 0 {
                    Rectangle().fill(tokens.hairline).frame(height: 0.5)
                }
                diffRow(change)
            }
        }
        .notifdexSurface(.card)
    }

    private func diffRow(_ change: PrivacyPolicyChange) -> some View {
        let afterTint: Color = switch change.direction {
        case .widening:
            change.irreversibility == .downstreamIrreversible
                ? Color(red: 0.84, green: 0.28, blue: 0.24)
                : Color(red: 0.86, green: 0.54, blue: 0.22)
        case .tightening:
            Color(red: 0.34, green: 0.68, blue: 0.54)
        case .neutral:
            Color.secondary
        }

        return VStack(alignment: .leading, spacing: 5) {
            Text(change.title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.primary)

            HStack(spacing: 6) {
                Text(change.beforeSummary)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)

                Image(systemName: "arrow.right")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.tertiary)

                Text(change.afterSummary)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(afterTint.opacity(dark ? 0.18 : 0.11))
                    )

                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private var disclosuresSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(plan.disclosures, id: \.self) { disclosure in
                let info = disclosureCopy(for: disclosure)
                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: info.symbol)
                        .font(.system(size: 11.5))
                        .foregroundStyle(info.isHighRisk ? Color(red: 0.84, green: 0.28, blue: 0.24) : Color(red: 0.86, green: 0.54, blue: 0.22))
                        .frame(width: 14, alignment: .center)
                        .padding(.top, 2)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(info.heading)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text(info.body)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineSpacing(1.5)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(riskAccent.opacity(dark ? 0.09 : 0.05))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(riskAccent.opacity(contrast == .increased ? 0.55 : 0.22), lineWidth: contrast == .increased ? 1.25 : 0.5)
                )
        )
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button("Cancel") {
                appModel.cancelPendingPrivacyPlan()
            }
            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))

            Spacer(minLength: 8)

            Button(applyButtonTitle) {
                appModel.confirmPendingPrivacyPlan()
            }
            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
            .disabled(!canApply)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private var applyButtonTitle: String {
        if plan.changes.count == 1 {
            switch plan.changes[0].id {
            case "capture.fullDiskAccess.osGrant":
                return "Continue to System Settings"
            case "cloudKitSync.enabled":
                return plan.proposedSpec.cloudKitSync.enabled ? "Enable iCloud Sync" : "Disable iCloud Sync"
            case "localAgent.enabled":
                return (plan.proposedSpec.localAgent?.enabled == true) ? "Enable Local AI" : "Disable Local AI"
            case "updateChecks.enabled":
                return (plan.proposedSpec.updateChecks?.enabled == true) ? "Enable Update Checks" : "Disable Update Checks"
            default:
                break
            }
        }
        return "Apply Policy"
    }

    private struct DisclosureCopy {
        let symbol: String
        let heading: String
        let body: String
        let isHighRisk: Bool
    }

    private func disclosureCopy(for id: PrivacyConsentDisclosureID) -> DisclosureCopy {
        switch id {
        case .localAgentDownstreamLLMIrreversible:
            return DisclosureCopy(
                symbol: "arrow.up.right.square",
                heading: "AI clients may forward text to cloud LLMs",
                body: "notifdex-mcp only speaks over local stdio, but Notifdex cannot detect whether your AI client runs a local model or sends text to a cloud API. Once sent to a cloud host, data cannot be recalled. Other apps under your macOS user account can also access the local data folder.",
                isHighRisk: true
            )
        case .thirdPartyPIIConsideration:
            return DisclosureCopy(
                symbol: "person.2",
                heading: "Notifications include other people's messages",
                body: "Captured alerts contain names, handles, and bodies from third parties. Check workplace NDA and confidentiality rules before sharing work apps.",
                isHighRisk: false
            )
        case .redactionBestEffortOnly:
            return DisclosureCopy(
                symbol: "shield.lefthalf.filled",
                heading: "Redaction is defense-in-depth, not a guarantee",
                body: "Local 2FA, banking, and PII filters reduce accidental leakage but cannot guarantee all sensitive text or indirect prompt injections are caught.",
                isHighRisk: false
            )
        case .safeguardDisabledWarning:
            return DisclosureCopy(
                symbol: "exclamationmark.triangle",
                heading: "Automatic safeguard is being turned off",
                body: "Disabling OTP, financial, sensitive-detail, or contact protections increases the risk of exposing login codes, cards, phone numbers, or emails to AI clients.",
                isHighRisk: true
            )
        case .cloudKitPrivateDBBoundary:
            return DisclosureCopy(
                symbol: "icloud",
                heading: "Private Apple iCloud boundary",
                body: "Non-hidden alerts, workflow states, people, notes, workspaces, and templates sync through your private iCloud container (iCloud.com.notifdex.shared). Apple manages encryption keys unless you enable Apple Advanced Data Protection.",
                isHighRisk: false
            )
        case .cloudKitHideRulesSync:
            return DisclosureCopy(
                symbol: "eye.slash",
                heading: "Hide Rules sync; hidden alert text stays local",
                body: "Hide Rule match strings and opaque hidden-alert markers sync across devices. Hidden or rule-filtered alert text stays strictly on this Mac.",
                isHighRisk: false
            )
        case .cloudKitRemoteSnapshotRetention:
            return DisclosureCopy(
                symbol: "clock.arrow.circlepath",
                heading: "Prior iCloud snapshots remain in iCloud",
                body: "Revoking this Mac or pruning local storage stops future sync locally, without automatically deleting existing snapshot records in your private iCloud container.",
                isHighRisk: false
            )
        case .fullDiskAccessScope:
            return DisclosureCopy(
                symbol: "externaldrive.badge.checkmark",
                heading: "Optional macOS Full Disk Access privilege",
                body: "macOS grants broad disk read access under Full Disk Access. Notifdex restricts itself to read-only queries on Apple's local usernoted database for enabled apps, and you can pause silent database recovery anytime.",
                isHighRisk: false
            )
        case .legacyUnrestrictedMigration:
            return DisclosureCopy(
                symbol: "exclamationmark.shield",
                heading: "Unrestricted app allowlist warning",
                body: "Omitting an explicit app allowlist permits AI clients to read notifications from every captured app. Explicit per-app allowlists (v2 default-deny) are strongly recommended.",
                isHighRisk: true
            )
        case .githubReleaseUpdateCheck:
            return DisclosureCopy(
                symbol: "arrow.down.circle",
                heading: "Anonymous GitHub Releases check (daily)",
                body: "Sends an anonymous, ETag-cached HTTPS GET request directly to GitHub's public /repos/notifdex/notifdex/releases/latest API at most once every 24 hours. Zero Notifdex servers, cookies, device identifiers, or telemetry are sent.",
                isHighRisk: false
            )
        }
    }
}

/// Focused choice sheet when tightening off active iCloud Sync so users can pick
/// Pause Auto-Sync (keep paired) vs Revoke This Mac (stop sync) without losing local data.
@MainActor
struct PrivacySyncTightenSheet: View {
    @ObservedObject var appModel: AppModel
    let prompt: PrivacySyncTightenPrompt

    @Environment(\.notifdexAppearanceConfig) private var appearanceConfig
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var dark: Bool { colorScheme == .dark }
    private var tokens: ThemeTokens { ThemeTokens(theme: appearanceConfig.colorTheme, dark: dark) }

    var body: some View {
        let scrimOpacity: Double = if reduceTransparency || contrast == .increased {
            dark ? 0.50 : 0.28
        } else {
            dark ? 0.36 : 0.18
        }

        ZStack {
            Color.black.opacity(scrimOpacity)
                .contentShape(Rectangle())
                .onTapGesture { appModel.pendingSyncTightenPrompt = nil }
                .accessibilityHidden(true)

            Button("") { appModel.pendingSyncTightenPrompt = nil }
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "icloud.slash")
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(tokens.accent)
                    Text(prompt.title)
                        .font(.system(size: 16, weight: .regular, design: .serif))
                    Spacer(minLength: 0)
                }

                Text(prompt.message)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)

                if prompt.hasPreviouslySynced {
                    Text("Previously uploaded snapshot records in your private iCloud container (iCloud.com.notifdex.shared) are not remotely deleted automatically.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(10)
                        .notifdexSurface(.card)
                }

                HStack(spacing: 8) {
                    Button("Cancel") {
                        appModel.pendingSyncTightenPrompt = nil
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))

                    Spacer(minLength: 8)

                    Button("Pause Auto-Sync") {
                        appModel.resolveSyncTightenChoice(revokeDevice: false)
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))

                    Button("Revoke This Mac") {
                        appModel.resolveSyncTightenChoice(revokeDevice: true)
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                }
                .padding(.top, 4)
            }
            .padding(20)
            .frame(width: 460)
            .notifdexGlassModal(cornerRadius: 14)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(prompt.title)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
#endif
