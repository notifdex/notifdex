import NotifdexArchive
import NotifdexCore
import SwiftUI

struct SettingsScreen<CommunitySection: View>: View {
    private static var topAnchorID: String { "settings-sync-top-anchor" }

    let store: SettingsSyncStore
    var embedded: Bool = false
    var scrollToTopToken: Int = 0
    var archiveRepository: ArchiveRepository? = nil
    var replyCoordinator: ArchiveReplyCoordinator? = nil
    var onToast: ((String) -> Void)? = nil
    var onShowWelcome: (() -> Void)? = nil
    var onOpenPrivacy: (() -> Void)? = nil
    let onSyncNow: () -> Void
    var onFullResync: (() -> Void)? = nil
    let onLoadSamples: () -> Void
    let onRequestEnableSync: () -> Void
    let onRequestSetAutoSync: (Bool) -> Void
    @ViewBuilder let communitySection: () -> CommunitySection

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
        .task {
            store.setDiagnosticsActive(true)
        }
        .onDisappear {
            store.setDiagnosticsActive(false)
        }
    }

    private var contentList: some View {
        ScrollViewReader { proxy in
            List {
                Section("Privacy") {
                    if let onOpenPrivacy {
                        Button(action: onOpenPrivacy) {
                            SettingsPrivacyEntryRow(
                                drift: store.privacyDriftReport,
                                isSyncPaired: store.isSyncPaired,
                                showChevron: true
                            )
                        }
                        .buttonStyle(.plain)
                        .id(Self.topAnchorID)
                    } else {
                        NavigationLink {
                            PrivacyControlScreen(store: store, onSyncNow: onSyncNow)
                        } label: {
                            SettingsPrivacyEntryRow(
                                drift: store.privacyDriftReport,
                                isSyncPaired: store.isSyncPaired,
                                showChevron: false
                            )
                        }
                        .id(Self.topAnchorID)
                    }
                }

                Section("Storage & Data Management") {
                    NavigationLink {
                        StorageManagementScreen(store: store)
                    } label: {
                        SettingsStorageEntryRow(sizeDescription: store.databaseFileSizeDescription)
                    }
                }

                syncSection
                if let archiveRepository {
                    ConnectedAccountsSection(
                        archiveRepository: archiveRepository,
                        onToast: onToast
                    )
                    LinearConnectSection(
                        archiveRepository: archiveRepository,
                        onToast: onToast
                    )
                    ArchiveExportImportSection(
                        archiveRepository: archiveRepository,
                        importer: { url, store, owner in
                            try ArchiveExportImporter().importFile(
                                at: url,
                                into: store,
                                ownerHandleHint: owner
                            )
                        },
                        onToast: onToast
                    )
                }
                if let replyCoordinator {
                    WritingStyleSection(
                        scopeKey: WritingStyleProfile.globalScopeKey,
                        replyCoordinator: replyCoordinator,
                        onToast: onToast
                    )
                }
                captureStatusSection
                deviceInfoSection
                communitySection()
                diagnosticsSection
                recentExecutionsSection
            }
            .onChange(of: scrollToTopToken) { _, _ in
                withAnimation(.snappy(duration: 0.24)) {
                    proxy.scrollTo(Self.topAnchorID, anchor: .top)
                }
            }
        }
        .confirmationDialog(
            "Clear Shortcuts execution log?",
            isPresented: $confirmClear,
            titleVisibility: .visible
        ) {
            Button("Clear Log (\(store.executionLogs.count))", role: .destructive) {
                Task { await store.clearExecutionLogs() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This device only: clears recent Shortcuts intent execution diagnostics. Captured notifications are not affected.")
        }
    }

    private var syncSection: some View {
        Section {
            LabeledContent("Sync Mode") {
                Text(store.isSyncPaired ? (store.autoSyncEnabled ? "Paired · Auto-Sync On" : "Paired · Manual Only") : "Local-Only")
                    .fontWeight(.semibold)
                    .foregroundStyle(store.isSyncPaired ? NotifdexTheme.celadon : .secondary)
            }

            if store.isSyncPaired {
                Toggle("Automatic iCloud Sync", isOn: Binding(
                    get: { store.autoSyncEnabled },
                    set: onRequestSetAutoSync
                ))
            }

            if let summary = store.lastSyncSummary {
                LabeledContent("Last Sync", value: summary)
            }
            if let syncedAt = store.lastSyncedAt {
                LabeledContent("Last Synced") {
                    CalmRelativeTimeText(date: syncedAt)
                        .foregroundStyle(.secondary)
                }
            }

            if !store.isSyncPaired {
                Button(action: onRequestEnableSync) {
                    Label("Enable & Pair iCloud Sync", systemImage: "icloud.and.arrow.up")
                }
            } else {
                Button(action: onSyncNow) {
                    HStack {
                        Label("Sync Now", systemImage: "arrow.triangle.2.circlepath.icloud")
                        if store.isSyncing {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(store.isSyncing)

                if let onFullResync {
                    Button(action: onFullResync) {
                        Label("Full Resync from iCloud", systemImage: "icloud.and.arrow.down")
                    }
                    .disabled(store.isSyncing)
                }

                Button(role: .destructive) {
                    let deviceID = store.settings.deviceID
                    Task { await store.revokeSyncDevice(deviceID) }
                } label: {
                    Label("Revoke This iPhone from Sync", systemImage: "xmark.icloud")
                }
            }

            if !store.syncDevices.isEmpty {
                ForEach(store.syncDevices) { device in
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
                                Task { await store.revokeSyncDevice(device.deviceID) }
                            }
                            .font(.caption)
                        }
                    }
                }
            }

            LabeledContent("Synced Hide Rules", value: "\(store.hideRules.count)")

            if let error = store.errorMessage {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(NotifdexTheme.vermilion)
            }
        } header: {
            Text("Desktop ↔ iOS Sync")
        } footer: {
            Text("Sync is local-only by default. Opting in uses your private iCloud container (iCloud.com.notifdex.shared) to sync alerts, read/flag/save states, hide rules, people, workspaces, and notes. Locally hidden Mac alert text and per-device capture settings stay local, and revoking preserves all local data.")
        }
    }

    private var captureStatusSection: some View {
        Section("Capture Status") {
            LabeledContent("Mode") {
                Text(store.settings.paused ? "Paused" : "Listening for Shortcuts")
                    .foregroundStyle(store.settings.paused ? NotifdexTheme.sienna : NotifdexTheme.celadon)
                    .fontWeight(.semibold)
            }
            LabeledContent("Inbox Alerts", value: "\(store.stats.totalCount)")
            LabeledContent("Verified Shortcuts Apps", value: "\(store.settings.verifiedAppLabels.count)")
            LabeledContent("Last Capture") {
                if let ts = store.stats.lastCapturedAt {
                    CalmRelativeTimeText(timestamp: ts)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Never")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var deviceInfoSection: some View {
        Section("Device Info") {
            LabeledContent("Source ID") {
                Text(store.settings.sourceID)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            LabeledContent("Lock-Screen Writes", value: "After First Unlock")
        }
    }

    private var diagnosticsSection: some View {
        Section {
            Button {
                Task {
                    await store.simulateTestCapture(
                        app: "Messages",
                        title: "Notifdex",
                        subtitle: "",
                        body: "Simulated test alert (\(Int(Date().timeIntervalSince1970) % 10_000))"
                    )
                }
            } label: {
                Label("Simulate Messages Notification", systemImage: "paperplane.fill")
            }

            Button(action: onLoadSamples) {
                Label("Load Sample Alerts", systemImage: "sparkles")
            }

            if let onShowWelcome {
                Button(action: onShowWelcome) {
                    Label("Show Welcome Guide", systemImage: "hand.wave")
                }
            }

            Button(role: .destructive) { confirmClear = true } label: {
                HStack {
                    Label("Clear Shortcuts Execution Log", systemImage: "trash")
                    Spacer()
                    Text("\(store.executionLogs.count)")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(store.executionLogs.isEmpty)
        } header: {
            Text("Diagnostics & Test Tools")
        } footer: {
            Text("Simulated alerts are tagged as manual_test and do not mark an app as Shortcuts-verified.")
        }
    }

    private var recentExecutionsSection: some View {
        Section("Recent Intent Executions") {
            if store.executionLogs.isEmpty {
                Text("No intent invocations recorded yet.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(store.executionLogs.prefix(20)) { entry in
                    SettingsExecutionLogRow(entry: entry)
                }
            }
        }
    }
}

struct SettingsCommunityLinkRow: View {
    let item: CommunitySupportLink

    var body: some View {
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

private struct SettingsPrivacyEntryRow: View {
    let drift: PrivacyDriftReport
    let isSyncPaired: Bool
    let showChevron: Bool

    var body: some View {
        let badgeTint: Color = drift.hasCritical
            ? NotifdexTheme.vermilion
            : (drift.hasWarnings ? NotifdexTheme.sienna : NotifdexTheme.celadon)
        let badgeLabel: String = drift.hasCritical
            ? "Action Needed"
            : (drift.hasWarnings ? "Drift" : (isSyncPaired ? "iCloud Sync" : "Local Only"))

        HStack(spacing: 12) {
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
            if showChevron {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}

private struct SettingsStorageEntryRow: View {
    let sizeDescription: String

    var body: some View {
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
            Text(sizeDescription)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

private struct SettingsExecutionLogRow: View {
    let entry: IntentExecutionLogEntry

    var body: some View {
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
