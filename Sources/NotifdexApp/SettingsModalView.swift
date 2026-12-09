#if os(macOS)
import NotifdexCore
import SwiftUI

@MainActor
struct SettingsModalView: View {
    @ObservedObject var model: AppModel
    @Environment(\.notifdexAppearanceConfig) private var appearanceConfig
    @Environment(\.colorScheme) private var colorScheme

    private var tokens: ThemeTokens {
        ThemeTokens(theme: appearanceConfig.colorTheme, dark: colorScheme == .dark)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            tabBar

            Rectangle().fill(Color.primary.opacity(0.09)).frame(height: 0.5)

            switch model.settingsTab {
            case .recovery:
                recoveryTab
            case .sync:
                syncTab
            case .storage:
                StorageManagementView(model: model)
            case .agents:
                LocalAgentAccessView(model: model)
            case .general:
                generalTab
            }
        }
        .onAppear {
            model.refreshLoginState()
            model.refreshSyncState()
            model.refreshStorageUsage()
            model.refreshAgentAccess()
        }
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(SettingsModalTab.allCases) { tab in
                let selected = model.settingsTab == tab
                Button {
                    model.selectSettingsTab(tab)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: tab.symbol)
                            .font(.system(size: 11.5, weight: selected ? .medium : .regular))
                        Text(tab.title)
                            .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                    }
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(tokens.selectionFill)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
    }

    private var recoveryTab: some View {
        let summary = model.recoveryPresentation
        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(toneColor(summary.tone))
                            .frame(width: 7, height: 7)
                        Text(summary.headline)
                            .font(.system(size: 16, weight: .regular, design: .serif))
                    }
                    Text(summary.detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 6) {
                    Button(model.state.recovering ? "Checking…" : summary.actionTitle) {
                        model.worker.recoverNow()
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                    .disabled(!model.recoveryEnabled)

                    if summary.suggestsAccessibilitySettings {
                        Button("Open Accessibility Settings") {
                            model.permission()
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                    }
                }
            }
            .padding(12)
            .notifdexSurface(.card)

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: model.state.recoveryMode == .silentDatabase ? "checkmark.shield.fill" : "eye")
                        .font(.system(size: 13))
                        .foregroundStyle(model.state.recoveryMode == .silentDatabase ? Color(red: 0.34, green: 0.68, blue: 0.54) : tokens.accent)
                    Text(model.state.recoveryMode == .silentDatabase
                         ? "Silent Recovery active (Full Disk Access)"
                         : "Visual Recovery active (Accessibility only)")
                        .font(.callout.weight(.medium))
                    Spacer(minLength: 0)
                }

                if model.state.recoveryMode == .silentDatabase {
                    Text("Reads retained macOS notifications silently in the background—including rolled-up stacks—without opening Notification Center or interrupting your work.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Works without Full Disk Access. Briefly opens Notification Center when scanning, and some rolled-up stacks may need a click. Opening Notification Center yourself also captures revealed alerts automatically.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Want invisible background recovery?")
                                .font(.caption.weight(.semibold))
                            Text("Grant optional Full Disk Access so Notifdex can read missed alerts silently without opening Notification Center.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Button("Full Disk Access") {
                            model.openFullDiskAccessSettings()
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(tokens.subtleFill)
                    )
                }
            }

            Toggle(model.state.recoveryMode == .silentDatabase
                   ? "Automatically check for missed alerts after launch and wake"
                   : "Automatically scan when idle after launch, wake, or enabling an app",
                   isOn: Binding(
                    get: { model.state.settings?.automaticRecovery ?? false },
                    set: { enabled in model.change { $0.automaticRecovery = enabled } }
                   ))
            .toggleStyle(.switch)
            .disabled(!model.state.ready || model.saving)

            Rectangle().fill(Color.primary.opacity(0.09)).frame(height: 0.5)

            DisclosureGroup("Diagnostics & technical details", isExpanded: $model.showingRecoveryDiagnostics) {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent("Last recovery output") {
                        Text(model.state.recoveryStatus)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    if let blocker = model.state.recoveryBlocker {
                        LabeledContent("Blocker") {
                            Text(blocker)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    if let saved = model.state.lastSavedAt {
                        LabeledContent("Last new capture this session") {
                            Text(saved.formatted(date: .abbreviated, time: .standard))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let issue = model.state.lastCaptureIssue {
                        LabeledContent("Last scan issue") {
                            Text(issue)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    Text("Cleared, hidden, or undelivered alerts may be unavailable. A completed scan leaves upstream delivery coverage unknown.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 8)
            }
            .font(.callout)
        }
    }

    private var syncTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("iOS & iCloud Sync")
                        .font(.system(size: 16, weight: .regular, design: .serif))
                    Text("Opt-in private CloudKit sync between macOS and Notifdex iOS. Alerts, read/flag/save states, hide rules, people, workspaces, and notes sync automatically; locally hidden Mac alert text and per-device capture/window settings stay local.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 16)
                if !model.syncPaired {
                    Button("Enable & Pair") {
                        model.enableCloudKitSync()
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                } else {
                    Button(model.syncBusy ? "Syncing…" : "Sync Now") {
                        model.syncNowWithCloudKit()
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                    .disabled(model.syncBusy)
                }
            }

            LabeledContent("Sync status") {
                Text(model.syncPaired ? (model.autoSyncEnabled ? "Paired · Auto-sync on" : "Paired · Manual only") : "Local-only")
                    .foregroundStyle(.secondary)
            }
            if model.syncPaired {
                Toggle("Automatic iCloud Sync", isOn: Binding(
                    get: { model.autoSyncEnabled },
                    set: { enabled in model.setAutoSyncEnabled(enabled) }
                ))
                .toggleStyle(.switch)
                if let lastSyncedAt = model.lastSyncedAt {
                    LabeledContent("Last synced") {
                        Text(lastSyncedAt.formatted(date: .omitted, time: .standard))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if let syncMessage = model.syncMessage {
                Text(syncMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let syncError = model.syncError {
                Text(syncError)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
            }
            if let health = model.forwardingHealth, health.status == .degraded {
                VStack(alignment: .leading, spacing: 4) {
                    Label(health.summary, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.orange)
                    if let hint = health.remediationHint {
                        Text(hint)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .notifdexSurface(.card)
            }
            ForEach(model.syncDevices) { device in
                HStack {
                    Text("\(device.displayName) (\(device.platform.displayLabel) · \(device.status.rawValue))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if device.status == .paired {
                        Button("Revoke") {
                            model.revokeSyncDevice(device.deviceID)
                        }
                        .font(.caption)
                    }
                }
            }
        }
    }

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("General")
                .font(.system(size: 16, weight: .regular, design: .serif))
            Toggle("Launch at login", isOn: Binding(
                get: { model.loginEnabled },
                set: { enabled in model.setLogin(enabled) }
            ))
            .toggleStyle(.switch)
            .disabled(model.loginPending)
            if model.loginPending {
                Text("Updating login item…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            LabeledContent("Local data folder") {
                Button("Show in Finder") {
                    model.revealDataFolder()
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
            }
            LabeledContent("Saved source identity") {
                Text(model.state.settings?.sourceID ?? "pending")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    private func toneColor(_ tone: RecoveryStatusPresentation.Tone) -> Color {
        switch tone {
        case .neutral:
            return Color.secondary
        case .active:
            return tokens.accent
        case .positive:
            return Color(red: 0.34, green: 0.68, blue: 0.54)
        case .attention:
            return Color(red: 0.86, green: 0.54, blue: 0.22)
        }
    }
}
#endif
