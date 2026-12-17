import NotifdexCore
import SwiftUI
import UIKit

enum IOSPrivacyCopy {
    static let nonLegalAdviceDisclaimer =
        "Informational overview only — not legal advice. Your obligations depend on your use case and the external services you connect."
}

// MARK: - Layer 1: Calm Privacy Main View (Apple Settings InsetGrouped + Drill-Downs)

struct PrivacyControlView: View {
    @ObservedObject var viewModel: AppViewModel
    var embedded: Bool = false
    var onOpenCapture: (() -> Void)? = nil
    var onOpenSync: (() -> Void)? = nil

    @State private var showingTurnOffSyncDialog = false

    private var status: PrivacyRuntimeStatus {
        viewModel.privacyRuntimeStatus
    }

    private var driftReport: PrivacyDriftReport {
        viewModel.privacyDriftReport
    }

    private var postureHeadline: String {
        if !viewModel.isSyncPaired {
            return "Everything stays on this \(viewModel.deviceFamilyName)"
        }
        return viewModel.autoSyncEnabled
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
        guard viewModel.isSyncPaired else { return "Off" }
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
            viewModel.refreshPrivacyRuntimeStatus()
        }
        .confirmationDialog(
            "Turn off Private iCloud Sync?",
            isPresented: $showingTurnOffSyncDialog,
            titleVisibility: .visible
        ) {
            if viewModel.autoSyncEnabled {
                Button("Pause Automatic Sync") {
                    viewModel.requestSetAutoSyncEnabled(false)
                }
            }
            Button("Turn Off & Revoke This \(viewModel.deviceFamilyName)", role: .destructive) {
                viewModel.revokeSyncDevice(viewModel.settings.deviceID)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Pausing keeps this device paired for manual sync. Revoking stops sync on this \(viewModel.deviceFamilyName) while keeping your local archive intact.")
        }
    }

    private var contentList: some View {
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
                                            viewModel.performPrivacyReconciliation(
                                                item.action,
                                                onOpenCapture: onOpenCapture
                                            )
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)
                                        .tint(severityColor(item.severity))
                                    }

                                    if let secondary = item.secondaryAction,
                                       secondary != .none,
                                       let secondaryLabel = actionLabel(for: secondary) {
                                        Button(secondaryLabel) {
                                            viewModel.performPrivacyReconciliation(
                                                secondary,
                                                onOpenCapture: onOpenCapture
                                            )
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
                    get: { viewModel.isSyncPaired },
                    set: { enabled in
                        if enabled {
                            viewModel.requestEnableCloudKitSync()
                        } else {
                            showingTurnOffSyncDialog = true
                        }
                    }
                )) {
                    Label("Private iCloud Sync", systemImage: "icloud")
                }

                if viewModel.isSyncPaired {
                    Toggle("Automatic Sync", isOn: Binding(
                        get: { viewModel.autoSyncEnabled },
                        set: { viewModel.requestSetAutoSyncEnabled($0) }
                    ))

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
                }
            } footer: {
                Text(viewModel.appleWatchSyncSummary)
            }

            // 4. Layer 2 Native Drill-Down Rows
            Section("Data Boundaries") {
                NavigationLink {
                    IOSPrivacyCaptureStorageView(
                        viewModel: viewModel,
                        onOpenCapture: onOpenCapture
                    )
                } label: {
                    settingsDrillDownRow(
                        title: "On-Device Capture & Storage",
                        symbol: "internaldrive",
                        tint: NotifdexTheme.celadon,
                        value: viewModel.databaseFileSizeDescription
                    )
                }

                NavigationLink {
                    IOSPrivacyCloudWatchView(
                        viewModel: viewModel,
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
                    IOSPrivacyTechnicalView(viewModel: viewModel)
                } label: {
                    Label("Technical Details & Policy Export", systemImage: "curlybraces")
                }
            } footer: {
                Text(IOSPrivacyCopy.nonLegalAdviceDisclaimer)
            }
        }
        .listStyle(.insetGrouped)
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

// MARK: - Layer 2 Drill-Down: On-Device Capture & Storage

private struct IOSPrivacyCaptureStorageView: View {
    @ObservedObject var viewModel: AppViewModel
    var onOpenCapture: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    private var spec: PrivacyPolicySpec {
        viewModel.privacyPolicySpec
    }

    private var status: PrivacyRuntimeStatus {
        viewModel.privacyRuntimeStatus
    }

    var body: some View {
        List {
            Section {
                Toggle("Shortcuts Capture", isOn: Binding(
                    get: { !viewModel.settings.paused },
                    set: { viewModel.setPaused(!$0) }
                ))
                LabeledContent("Enabled Apps", value: "\(spec.capture.enabledAppLabels.count)")
                LabeledContent("Verified via Shortcuts", value: "\(viewModel.settings.verifiedAppLabels.count)")

                if let onOpenCapture {
                    Button {
                        dismiss()
                        onOpenCapture()
                    } label: {
                        Label("Manage Capture Apps", systemImage: "slider.horizontal.3")
                    }
                }
            } header: {
                Text("Shortcuts Capture")
            } footer: {
                Text("Apple Shortcuts forwards only notifications for apps you select in your iOS 27 Notification automation, and Notifdex stores only apps enabled in your Capture list. Capture is forward-only and runs on-device.")
            }

            Section {
                LabeledContent("Database Size", value: viewModel.databaseFileSizeDescription)
                LabeledContent("Stored Alerts", value: status.observationCount.formatted())
                LabeledContent("File Protection", value: "After First Unlock")

                NavigationLink {
                    StorageManagementView(viewModel: viewModel)
                } label: {
                    Label("Open Storage & Cleanup", systemImage: "trash")
                }
            } header: {
                Text("On-Device Storage")
            } footer: {
                Text("Alerts, People, Today follow-ups, and Notes stay in app-private SQLite protected by iOS CompleteUntilFirstUserAuthentication so background Shortcuts and sync writes work after unlock. Device passcode and iOS backups are managed by iOS. \(IOSPrivacyCopy.nonLegalAdviceDisclaimer)")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Capture & Storage")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Layer 2 Drill-Down: Private iCloud & Apple Watch

private struct IOSPrivacyCloudWatchView: View {
    @ObservedObject var viewModel: AppViewModel
    var onOpenSync: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    private var status: PrivacyRuntimeStatus {
        viewModel.privacyRuntimeStatus
    }

    var body: some View {
        List {
            Section("Sync Status") {
                LabeledContent("Mode") {
                    Text(viewModel.isSyncPaired
                         ? (viewModel.autoSyncEnabled ? "Paired · Automatic" : "Paired · Manual")
                         : "Local Only")
                        .foregroundStyle(viewModel.isSyncPaired ? NotifdexTheme.celadon : .secondary)
                }
                LabeledContent("iCloud Account", value: status.cloudKitAccountStatus.displayLabel)
                LabeledContent("Synced Hide Rules", value: "\(viewModel.hideRules.count)")

                if !viewModel.isSyncPaired {
                    Button {
                        viewModel.requestEnableCloudKitSync()
                    } label: {
                        Label("Enable & Pair iCloud Sync", systemImage: "icloud.and.arrow.up")
                    }
                }

                if let onOpenSync {
                    Button {
                        dismiss()
                        onOpenSync()
                    } label: {
                        Label("Manage Paired Devices", systemImage: "laptopcomputer.and.iphone")
                    }
                }
            }

            if !viewModel.syncDevices.isEmpty {
                Section("Paired Devices") {
                    ForEach(viewModel.syncDevices) { device in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(device.displayName)
                                    .font(.body)
                                Text("\(device.platform.displayLabel) · \(device.status.rawValue.capitalized)")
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
            }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("What Syncs")
                        .font(.subheadline.weight(.semibold))
                    Text("When paired, Notifdex syncs non-hidden alerts, read/flag/save/follow-up states, people, handles, notes, workspaces, templates, Hide Rules (including their filter text), and opaque hide markers through your Private Apple iCloud container. Hidden alert text stays strictly local.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Apple Watch")
                        .font(.subheadline.weight(.semibold))
                    Text("Notifdex for Apple Watch syncs directly through your Private iCloud account and keeps its own watch-local store. Watch widgets cache only non-hidden summaries on your Watch; hidden and Hide-Rule-filtered alerts are excluded.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Encryption & Remote Snapshots")
                        .font(.subheadline.weight(.semibold))
                    Text("Standard Apple CloudKit Private DB encryption applies (Apple manages keys unless you enabled Apple Advanced Data Protection). Revoking a device or clearing local storage stops future sync on this device without automatically deleting previously uploaded remote iCloud snapshots.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            } header: {
                Text("How iCloud Sync Works")
            } footer: {
                Text(IOSPrivacyCopy.nonLegalAdviceDisclaimer)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("iCloud & Apple Watch")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Layer 2 Drill-Down: Telemetry & Apple Diagnostics

private struct IOSPrivacyTelemetryView: View {
    var body: some View {
        List {
            Section {
                LabeledContent("Notifdex App Telemetry") {
                    Text("None")
                        .fontWeight(.semibold)
                        .foregroundStyle(NotifdexTheme.celadon)
                }
            } footer: {
                Text("Notifdex includes zero analytics, crash-reporting, or advertising SDKs and operates zero developer servers.")
            }

            Section {
                LabeledContent("Apple OS Crash & Hang Diagnostics", value: "iOS-Controlled")
            } footer: {
                Text("For App Store builds, sharing is opt-in under Settings → Privacy & Security → Analytics & Improvements → Share With App Developers (automatic for TestFlight beta builds). Apple delivers scrubbed crash stack traces—not notification contents or database files. Notifdex cannot override this OS setting. \(IOSPrivacyCopy.nonLegalAdviceDisclaimer)")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Telemetry & Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Layer 3 Drill-Down: Technical Details & Policy Export

private struct IOSPrivacyTechnicalView: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var showingJSONExportSheet = false
    @State private var exportedJSON: String = ""
    @State private var exportError: String? = nil

    private var status: PrivacyRuntimeStatus {
        viewModel.privacyRuntimeStatus
    }

    var body: some View {
        List {
            Section("Runtime Probes") {
                LabeledContent("Last Checked") {
                    if let probedAt = viewModel.privacyProbedAt {
                        CalmRelativeTimeText(date: probedAt)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Not checked yet")
                            .foregroundStyle(.secondary)
                    }
                }

                LabeledContent("iCloud Container") {
                    Text(CloudKitSyncTransport.defaultContainerIdentifier)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                LabeledContent("CloudKit Entitlement", value: status.cloudKitEntitled ? "Present" : "Missing")
                LabeledContent("iCloud Account", value: status.cloudKitAccountStatus.displayLabel)

                LabeledContent("Local Prune Watermark") {
                    if let pruned = viewModel.localPrunedBefore {
                        Text(Date(timeIntervalSince1970: pruned).formatted(date: .abbreviated, time: .shortened))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("None set")
                            .foregroundStyle(.secondary)
                    }
                }

                Button {
                    viewModel.refreshPrivacyRuntimeStatus()
                } label: {
                    HStack {
                        Label("Re-check Now", systemImage: "arrow.clockwise")
                        if viewModel.isProbingPrivacyStatus {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(viewModel.isProbingPrivacyStatus)
            }

            Section {
                LabeledContent("Policy SHA-256") {
                    Text(String(viewModel.privacyPolicyDigest.prefix(16)))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }

                Button {
                    do {
                        exportedJSON = try viewModel.exportIOSPrivacyPolicyJSON()
                        exportError = nil
                        showingJSONExportSheet = true
                    } catch {
                        exportError = error.localizedDescription
                    }
                } label: {
                    Label("Export Policy Snapshot (JSON)", systemImage: "square.and.arrow.up")
                }

                if let exportError {
                    Text(exportError)
                        .font(.caption)
                        .foregroundStyle(NotifdexTheme.vermilion)
                }
            } header: {
                Text("Declarative Policy")
            } footer: {
                Text("Exports portable iOS configuration only — no notification text, people, notes, or machine timestamps.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Technical Details")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            viewModel.refreshPrivacyRuntimeStatus()
        }
        .sheet(isPresented: $showingJSONExportSheet) {
            IOSPolicyJSONExportSheet(
                jsonText: exportedJSON,
                onCopied: { viewModel.showToast("Copied iOS privacy policy JSON.") }
            )
        }
    }
}

// MARK: - Shared Native Plan/Diff Confirmation Sheet

struct IOSPrivacyChangePlanSheet: View {
    let presentation: IOSPrivacyChangePlanPresentation
    let onConfirm: () -> Void
    let onCancel: () -> Void

    private var plan: PrivacyChangePlan {
        presentation.plan
    }

    private var confirmButtonTitle: String {
        if plan.changes.contains(where: { $0.id == "cloudKitSync.enabled" && $0.direction == .widening }) {
            return "Turn On Private iCloud Sync"
        }
        return "Apply Changes"
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "icloud.and.arrow.up.fill")
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundStyle(NotifdexTheme.prussian)
                            .frame(width: 36)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(presentation.title)
                                .font(.headline)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(presentation.subtitle)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("What Changes") {
                    ForEach(plan.changes) { change in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(change.title)
                                .font(.subheadline.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)

                            HStack(spacing: 6) {
                                Text(change.beforeSummary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Image(systemName: "arrow.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Text(change.afterSummary)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(NotifdexTheme.prussian.opacity(0.14)))
                                    .foregroundStyle(NotifdexTheme.prussian)
                            }

                            if change.irreversibility == .remoteCopyRemains {
                                Label(
                                    "Previously uploaded iCloud snapshots remain until overwritten or cleared in iCloud.",
                                    systemImage: "exclamationmark.triangle.fill"
                                )
                                .font(.caption2)
                                .foregroundStyle(NotifdexTheme.sienna)
                                .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }

                if !plan.disclosures.isEmpty {
                    Section {
                        ForEach(plan.disclosures, id: \.self) { disclosure in
                            if let copy = disclosureCopy(for: disclosure) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Label(copy.title, systemImage: copy.symbol)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(copy.tint)
                                    Text(copy.detail)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .padding(.vertical, 3)
                            }
                        }
                    } header: {
                        Text("Before You Turn On Sync")
                    } footer: {
                        Text(IOSPrivacyCopy.nonLegalAdviceDisclaimer)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Confirm Privacy Change")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button(action: onConfirm) {
                    Text(confirmButtonTitle)
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(.bar)
            }
        }
    }

    private func disclosureCopy(
        for disclosure: PrivacyConsentDisclosureID
    ) -> (title: String, detail: String, symbol: String, tint: Color)? {
        switch disclosure {
        case .cloudKitPrivateDBBoundary:
            return (
                "Private Apple iCloud & Apple Watch",
                "Syncs non-hidden alerts, read/flag/save/follow-up states, people, handles, notes, workspaces, and templates to your Private iCloud container (\(CloudKitSyncTransport.defaultContainerIdentifier)). Apple Watch syncs directly through the same Private iCloud account. Hidden alert text stays local. Standard Apple CloudKit Private DB encryption applies (Apple manages keys unless you enabled Apple Advanced Data Protection).",
                "icloud.fill",
                NotifdexTheme.prussian
            )
        case .cloudKitHideRulesSync:
            return (
                "Hide Rules Sync",
                "Hide Rules — including their app, title, and body filter text — sync across paired devices so rules work everywhere. Hidden alert text itself stays local and syncs only as opaque hashes.",
                "eye.slash.fill",
                NotifdexTheme.prussian
            )
        case .cloudKitRemoteSnapshotRetention:
            return (
                "Remote Snapshot Retention",
                "Revoking this device or clearing local storage stops future sync locally and preserves your local archive, but previously uploaded snapshot records remain in your Private iCloud database until overwritten or cleared via iCloud storage.",
                "clock.arrow.trianglehead.counterclockwise.rotate.90",
                NotifdexTheme.sienna
            )
        case .thirdPartyPIIConsideration:
            return (
                "Other People's Notification Content",
                "Notifications often include third-party names, handles, and message text. Turn on iCloud Sync only if syncing those messages into your Apple iCloud account aligns with your personal and workplace expectations.",
                "person.2.fill",
                NotifdexTheme.sienna
            )
        default:
            return nil
        }
    }
}

// MARK: - Policy Snapshot JSON Export Sheet

private struct IOSPolicyJSONExportSheet: View {
    let jsonText: String
    let onCopied: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Portable iOS privacy policy snapshot (configuration only — no notification text, people, notes, or device timestamps).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(jsonText)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color(uiColor: .secondarySystemGroupedBackground))
                        )
                }
                .padding(16)
            }
            .navigationTitle("Policy Snapshot (JSON)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        UIPasteboard.general.string = jsonText
                        onCopied()
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                    }

                    ShareLink(item: jsonText, subject: Text("Notifdex iOS Privacy Policy Snapshot")) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
    }
}
