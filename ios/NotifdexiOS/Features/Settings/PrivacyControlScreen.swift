import NotifdexCore
import SwiftUI

// MARK: - Layer 1: Calm Privacy Main View (Apple Settings InsetGrouped + Drill-Downs)

struct PrivacyControlScreen: View {
    private static let topAnchorID = "privacy-control-top-anchor"

    let store: SettingsSyncStore
    var embedded: Bool = false
    var scrollToTopToken: Int = 0
    var onOpenCapture: (() -> Void)? = nil
    var onOpenSync: (() -> Void)? = nil
    var onSyncNow: () -> Void = {}

    @State private var showingTurnOffSyncDialog = false

    private var status: PrivacyRuntimeStatus {
        store.privacyRuntimeStatus
    }

    private var driftReport: PrivacyDriftReport {
        store.privacyDriftReport
    }

    private var postureHeadline: String {
        if !store.isSyncPaired {
            return "Everything stays on this \(store.deviceFamilyName)"
        }
        return store.autoSyncEnabled
            ? "Synced across your Apple devices"
            : "iCloud Sync paused (manual)"
    }

    private var postureSubtitle: String {
        if driftReport.hasCritical {
            return "Action needed on a privacy check below."
        }
        if driftReport.hasWarnings {
            return "One or more checks need attention below."
        }
        return "Private local archive · Zero Notifdex telemetry."
    }

    private var shieldTint: Color {
        if driftReport.hasCritical { return NotifdexTheme.vermilion }
        if driftReport.hasWarnings { return NotifdexTheme.sienna }
        return NotifdexTheme.celadon
    }

    private var cloudWatchRowValue: String {
        guard store.isSyncPaired else { return "Off" }
        let count = status.pairedDeviceCount
        return count == 1 ? "1 paired" : "\(count) paired"
    }

    var body: some View {
        Group {
            if embedded {
                contentList
            } else {
                NavigationStack {
                    contentList
                        .navigationTitle("Privacy")
                        .navigationBarTitleDisplayMode(.inline)
                }
            }
        }
        .onAppear {
            store.refreshPrivacyRuntimeStatus()
        }
        .confirmationDialog(
            "Turn off Private iCloud Sync?",
            isPresented: $showingTurnOffSyncDialog,
            titleVisibility: .visible
        ) {
            if store.autoSyncEnabled {
                Button("Pause Automatic Sync") {
                    store.requestSetAutoSyncEnabled(false)
                }
            }
            Button("Turn Off & Revoke This \(store.deviceFamilyName)", role: .destructive) {
                let deviceID = store.settings.deviceID
                Task { await store.revokeSyncDevice(deviceID) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Pausing keeps this device paired for manual sync. Revoking stops sync on this \(store.deviceFamilyName) while keeping your local archive intact.")
        }
    }

    private var contentList: some View {
        ScrollViewReader { proxy in
            List {
                // 1. Calm Header Cell
                Section {
                    HStack(alignment: .center, spacing: 14) {
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundStyle(shieldTint)
                            .frame(width: 36, alignment: .center)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(postureHeadline)
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(postureSubtitle)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 6)
                    .accessibilityElement(children: .combine)
                    .id(Self.topAnchorID)
                }

            // 2. Conditional Drift Section (hidden when healthy)
            if !driftReport.items.isEmpty {
                Section(driftReport.hasIssues ? "Needs Attention" : "Status Note") {
                    ForEach(driftReport.items) { item in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: severitySymbol(item.severity))
                                    .foregroundStyle(severityColor(item.severity))
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.top, 1)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .font(.subheadline.weight(.semibold))
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text(item.observedSummary)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }

                            if item.action != .none || item.secondaryAction != nil {
                                HStack(spacing: 8) {
                                    if item.action != .none, let primaryLabel = actionLabel(for: item.action) {
                                        Button(primaryLabel) {
                                            Task {
                                                await store.performPrivacyReconciliation(
                                                    item.action,
                                                    onOpenCapture: onOpenCapture,
                                                    onSyncNow: onSyncNow
                                                )
                                            }
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)
                                        .tint(severityColor(item.severity))
                                    }

                                    if let secondary = item.secondaryAction,
                                       secondary != .none,
                                       let secondaryLabel = actionLabel(for: secondary) {
                                        Button(secondaryLabel) {
                                            Task {
                                                await store.performPrivacyReconciliation(
                                                    secondary,
                                                    onOpenCapture: onOpenCapture,
                                                    onSyncNow: onSyncNow
                                                )
                                            }
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
            }

            // 3. Primary Boundary Switch
            Section {
                Toggle(isOn: Binding(
                    get: { store.isSyncPaired },
                    set: { enabled in
                        if enabled {
                            store.requestEnableCloudKitSync()
                        } else {
                            showingTurnOffSyncDialog = true
                        }
                    }
                )) {
                    Label("Private iCloud Sync", systemImage: "icloud")
                }

                if store.isSyncPaired {
                    Toggle("Automatic Sync", isOn: Binding(
                        get: { store.autoSyncEnabled },
                        set: { store.requestSetAutoSyncEnabled($0) }
                    ))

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
                }
            } footer: {
                Text(store.appleWatchSyncSummary)
            }

            // 4. Layer 2 Native Drill-Down Rows
            Section("Data Boundaries") {
                NavigationLink {
                    IOSPrivacyCaptureStorageView(
                        store: store,
                        onOpenCapture: onOpenCapture
                    )
                } label: {
                    settingsDrillDownRow(
                        title: "On-Device Capture & Storage",
                        symbol: "internaldrive",
                        tint: NotifdexTheme.celadon,
                        value: store.databaseFileSizeDescription
                    )
                }

                NavigationLink {
                    IOSPrivacyCloudWatchView(
                        store: store,
                        onOpenSync: onOpenSync
                    )
                } label: {
                    settingsDrillDownRow(
                        title: "Private iCloud & Apple Watch",
                        symbol: "icloud",
                        tint: NotifdexTheme.prussian,
                        value: cloudWatchRowValue
                    )
                }

                NavigationLink {
                    IOSPrivacyTelemetryView()
                } label: {
                    settingsDrillDownRow(
                        title: "Telemetry & Apple Diagnostics",
                        symbol: "hand.raised",
                        tint: NotifdexTheme.mineral,
                        value: "None"
                    )
                }
            }

            // 5. Layer 3 Power-User Drill-Down + Quiet Disclaimer Footer
            Section {
                NavigationLink {
                    IOSPrivacyTechnicalView(store: store)
                } label: {
                    Label("Technical Details & Policy Export", systemImage: "curlybraces")
                }
            } footer: {
                Text(IOSPrivacyCopy.nonLegalAdviceDisclaimer)
            }
            }
            .listStyle(.insetGrouped)
            .onChange(of: scrollToTopToken) { _, _ in
                withAnimation(.snappy(duration: 0.24)) {
                    proxy.scrollTo(Self.topAnchorID, anchor: .top)
                }
            }
        }
    }

    private func settingsDrillDownRow(
        title: String,
        symbol: String,
        tint: Color,
        value: String
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 22)
            Text(title)
                .foregroundStyle(.primary)
            Spacer(minLength: 8)
            Text(value)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func severityColor(_ severity: PrivacyDriftSeverity) -> Color {
        switch severity {
        case .critical: NotifdexTheme.vermilion
        case .warning: NotifdexTheme.sienna
        case .info: NotifdexTheme.prussian
        }
    }

    private func severitySymbol(_ severity: PrivacyDriftSeverity) -> String {
        switch severity {
        case .critical: "exclamationmark.octagon.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .info: "info.circle.fill"
        }
    }

    private func actionLabel(for action: PrivacyReconciliationAction) -> String? {
        switch action {
        case .openAppsSettings: "Review Apps"
        case .disableSync: "Turn Off Sync"
        case .retryCloudKitProbe: "Re-check iCloud"
        case .openSystemSettings: "Open Settings"
        case .syncNow: "Retry Sync"
        case .revokePeer: "Revoke Device"
        default: nil
        }
    }
}
