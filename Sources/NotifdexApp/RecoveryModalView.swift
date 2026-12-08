#if os(macOS)
import NotifdexCore
import SwiftUI

@MainActor
struct RecoveryModalView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Retained notifications")
                            .font(.system(size: 16, weight: .regular, design: .serif))
                        Text("Opens Notification Center, expands selected app stacks, and scrolls retained alerts. May briefly interrupt your screen.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 16)
                    Button(model.state.recovering ? "Recovering…" : "Recover now") {
                        model.worker.recoverNow()
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                    .disabled(!model.recoveryEnabled)
                }

                Toggle("Recover on launch, wake, and app selection changes", isOn: Binding(
                    get: { model.state.settings?.automaticRecovery ?? false },
                    set: { enabled in model.change { $0.automaticRecovery = enabled } }
                ))
                .toggleStyle(.switch)
                .disabled(!model.state.ready || model.saving)

                if let recoveryError = model.state.recoveryError {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(recoveryError)
                                .font(.callout)
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                            Text("Live capture is still running. Open Notification Center manually or click Recover now to retry.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .notifdexSurface(.card)
                }
            }

            Rectangle().fill(Color.primary.opacity(0.09)).frame(height: 0.5)

            VStack(alignment: .leading, spacing: 10) {
                Text("Diagnostics")
                    .font(.system(size: 16, weight: .regular, design: .serif))
                LabeledContent("Recovery status") {
                    Text(model.state.recoveryStatus)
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
                            .foregroundStyle(.secondary)
                    }
                }
                if let issue = model.state.lastCaptureIssue {
                    LabeledContent("Last scan issue") {
                        Text(issue)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                Text("Cleared, hidden, or undelivered alerts may be unavailable. A completed scan leaves delivery coverage unknown.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Rectangle().fill(Color.primary.opacity(0.09)).frame(height: 0.5)

            VStack(alignment: .leading, spacing: 10) {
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

            Rectangle().fill(Color.primary.opacity(0.09)).frame(height: 0.5)

            StorageManagementView(model: model)

            Rectangle().fill(Color.primary.opacity(0.09)).frame(height: 0.5)

            LocalAgentAccessView(model: model)

            Rectangle().fill(Color.primary.opacity(0.09)).frame(height: 0.5)

            VStack(alignment: .leading, spacing: 10) {
                Text("System")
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
                LabeledContent("Saved source identity") {
                    Text(model.state.settings?.sourceID ?? "pending")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
        .onAppear {
            model.refreshLoginState()
            model.refreshSyncState()
            model.refreshStorageUsage()
            model.refreshAgentAccess()
        }
    }
}
#endif
