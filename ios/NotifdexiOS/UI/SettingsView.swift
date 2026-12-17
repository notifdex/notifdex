import NotifdexCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var viewModel: AppViewModel
    var embedded: Bool = false
    var onShowWelcome: (() -> Void)? = nil
    var onOpenPrivacy: (() -> Void)? = nil
    @State private var confirmClear = false

    var body: some View {
        Group {
            if embedded {
                contentList
            } else {
                NavigationStack {
                    contentList
                        .navigationTitle("Settings")
                }
            }
        }
    }

    private var contentList: some View {
        List {
            Section {
                if let onOpenPrivacy {
                    Button {
                        onOpenPrivacy()
                    } label: {
                        privacyControlCenterRow
                    }
                    .buttonStyle(.plain)
                } else {
                    NavigationLink {
                        PrivacyControlView(viewModel: viewModel)
                    } label: {
                        privacyControlCenterRow
                    }
                }
            } header: {
                Text("Privacy")
            }

            Section {
                NavigationLink {
                    StorageManagementView(viewModel: viewModel)
                } label: {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(NotifdexTheme.prussian.opacity(0.14))
                                .frame(width: 34, height: 34)
                            Image(systemName: "internaldrive")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(NotifdexTheme.prussian)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Storage & Cleanup")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text("Clear sample alerts, per-app history, or selective user data")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(viewModel.databaseFileSizeDescription)
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("Storage & Data Management")
            }

            Section {
                LabeledContent("Sync Mode") {
                    Text(viewModel.isSyncPaired ? (viewModel.autoSyncEnabled ? "Paired · Auto-Sync On" : "Paired · Manual Only") : "Local-Only")
                        .fontWeight(.semibold)
                        .foregroundStyle(viewModel.isSyncPaired ? NotifdexTheme.celadon : .secondary)
                }

                if viewModel.isSyncPaired {
                    Toggle("Automatic iCloud Sync", isOn: Binding(
                        get: { viewModel.autoSyncEnabled },
                        set: { viewModel.requestSetAutoSyncEnabled($0) }
                    ))
                }

                if let summary = viewModel.lastSyncSummary {
                    LabeledContent("Last Sync", value: summary)
                }
                if let syncedAt = viewModel.lastSyncedAt {
                    LabeledContent("Last Synced") {
                        CalmRelativeTimeText(date: syncedAt)
                            .foregroundStyle(.secondary)
                    }
                }

                if !viewModel.isSyncPaired {
                    Button {
                        viewModel.requestEnableCloudKitSync()
                    } label: {
                        Label("Enable & Pair iCloud Sync", systemImage: "icloud.and.arrow.up")
                    }
                } else {
                    Button {
                        viewModel.syncNowWithCloudKit()
                    } label: {
                        HStack {
                            Label("Sync Now", systemImage: "arrow.triangle.2.circlepath.icloud")
                            if viewModel.isSyncing {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(viewModel.isSyncing)

                    Button(role: .destructive) {
                        viewModel.revokeSyncDevice(viewModel.settings.deviceID)
                    } label: {
                        Label("Revoke This iPhone from Sync", systemImage: "xmark.icloud")
                    }
                }

                if !viewModel.syncDevices.isEmpty {
                    ForEach(viewModel.syncDevices) { device in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(device.displayName)
                                    .font(.subheadline.weight(.medium))
                                Text("\(device.platform.displayLabel) · \(device.status.rawValue)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if device.status == .paired {
                                Button("Revoke", role: .destructive) {
                                    viewModel.revokeSyncDevice(device.deviceID)
                                }
                                .font(.caption)
                            }
                        }
                    }
                }

                LabeledContent("Synced Hide Rules", value: "\(viewModel.hideRules.count)")

                if let error = viewModel.errorMessage {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(NotifdexTheme.vermilion)
                }
            } header: {
                Text("Desktop ↔ iOS Sync")
            } footer: {
                Text("Sync is local-only by default. Opting in uses your private iCloud container (iCloud.com.notifdex.shared) to sync alerts, read/flag/save states, hide rules, people, workspaces, and notes. Locally hidden Mac alert text and per-device capture settings stay local, and revoking preserves all local data.")
            }

            Section("Capture Status") {
                LabeledContent("Mode") {
                    Text(viewModel.settings.paused ? "Paused" : "Listening for Shortcuts")
                        .foregroundStyle(viewModel.settings.paused ? NotifdexTheme.sienna : NotifdexTheme.celadon)
                        .fontWeight(.semibold)
                }
                LabeledContent("Inbox Alerts", value: "\(viewModel.coreAppCounts.values.reduce(0, +))")
                LabeledContent("Verified Shortcuts Apps", value: "\(viewModel.settings.verifiedAppLabels.count)")
                LabeledContent("Last Capture") {
                    if let ts = viewModel.stats.lastCapturedAt {
                        CalmRelativeTimeText(timestamp: ts)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Never")
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("Device Info") {
                LabeledContent("Source ID") {
                    Text(viewModel.settings.sourceID)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                LabeledContent("Lock-Screen Writes", value: "After First Unlock")
            }

            Section {
                ForEach(NotifdexCommunityLinks.all) { item in
                    Link(destination: item.url) {
                        HStack(spacing: 12) {
                            Image(systemName: item.systemImage)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(NotifdexTheme.prussian)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                Text(item.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            } header: {
                Text("Community & Support")
            } footer: {
                Text("Optional external channels for questions, bug reports, and product updates.")
            }

            Section {
                Button {
                    viewModel.simulateTestCapture(
                        app: "Messages",
                        title: "Notifdex",
                        subtitle: "",
                        body: "Simulated test alert (\(Int(Date().timeIntervalSince1970) % 10_000))"
                    )
                } label: {
                    Label("Simulate Messages Notification", systemImage: "paperplane.fill")
                }

                Button {
                    viewModel.loadSampleAlerts()
                } label: {
                    Label("Load Sample Alerts", systemImage: "sparkles")
                }

                if let onShowWelcome {
                    Button {
                        onShowWelcome()
                    } label: {
                        Label("Show Welcome Guide", systemImage: "hand.wave")
                    }
                }

                Button(role: .destructive) {
                    confirmClear = true
                } label: {
                    HStack {
                        Label("Clear Shortcuts Execution Log", systemImage: "trash")
                        Spacer()
                        Text("\(viewModel.executionLogs.count)")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(viewModel.executionLogs.isEmpty)
            } header: {
                Text("Diagnostics & Test Tools")
            } footer: {
                Text("Simulated alerts are tagged as manual_test and do not mark an app as Shortcuts-verified.")
            }

            Section("Recent Intent Executions") {
                if viewModel.executionLogs.isEmpty {
                    Text("No intent invocations recorded yet.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(viewModel.executionLogs.prefix(20)) { entry in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(entry.appLabel)
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(entry.outcome.uppercased())
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(outcomeColor(entry.outcome).opacity(0.16)))
                                    .foregroundStyle(outcomeColor(entry.outcome))
                            }
                            Text(entry.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(entry.date.formatted(date: .omitted, time: .standard))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .confirmationDialog(
            "Clear Shortcuts execution log?",
            isPresented: $confirmClear,
            titleVisibility: .visible
        ) {
            Button("Clear Log (\(viewModel.executionLogs.count))", role: .destructive) {
                viewModel.clearExecutionLogs()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This device only: clears recent Shortcuts intent execution diagnostics. Captured notifications are not affected.")
        }
    }

    private var privacyControlCenterRow: some View {
        let drift = viewModel.privacyDriftReport
        let badgeTint: Color = drift.hasCritical
            ? NotifdexTheme.vermilion
            : (drift.hasWarnings ? NotifdexTheme.sienna : NotifdexTheme.celadon)
        let badgeLabel: String = drift.hasCritical
            ? "Action Needed"
            : (drift.hasWarnings ? "Drift" : (viewModel.isSyncPaired ? "iCloud Sync" : "Local Only"))

        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(badgeTint.opacity(0.14))
                    .frame(width: 34, height: 34)
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(badgeTint)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Privacy")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                Text("Where your notifications stay, iCloud Sync, and telemetry")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(badgeLabel)
                .font(.caption.weight(.semibold))
                .foregroundStyle(badgeTint)
            if onOpenPrivacy != nil {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    private func outcomeColor(_ outcome: String) -> Color {
        switch outcome {
        case "captured": NotifdexTheme.celadon
        case "duplicate": NotifdexTheme.prussian
        case "skipped": NotifdexTheme.sienna
        case "failed": NotifdexTheme.vermilion
        default: NotifdexTheme.mineral
        }
    }
}
