import NotifdexCore
import SwiftUI

struct StorageManagementScreen: View {
    @ObservedObject var viewModel: AppViewModel
    let clearAllButtonTitle: String
    @Binding var pendingConfirmation: StorageCleanupPreview?

    @State private var pendingAppCleanup: AppStorageCleanupPreview?
    @State private var confirmClearSamples = false
    @State private var confirmClearExecutionLog = false
    @State private var pendingUserDataCategory: UserDataCleanupCategory?
    @State private var showBreakdown = false
    @State private var showProtectionOptions: Bool

    init(
        viewModel: AppViewModel,
        initiallyExpandedProtectionOptions: Bool = false,
        clearAllButtonTitle: String = "Clear All Notification History…",
        pendingConfirmation: Binding<StorageCleanupPreview?>
    ) {
        self.viewModel = viewModel
        self.clearAllButtonTitle = clearAllButtonTitle
        _pendingConfirmation = pendingConfirmation
        _showProtectionOptions = State(initialValue: initiallyExpandedProtectionOptions)
    }

    private var sampleAlertsCount: Int {
        viewModel.selectiveCounts?.sampleAlertsCount ?? 0
    }

    private var appSummaries: [AppHistorySummary] {
        viewModel.selectiveCounts?.appSummaries ?? []
    }

    var body: some View {
        List {
            StorageOverviewSection(
                report: viewModel.storageReport,
                storageBusy: viewModel.storageBusy,
                onRefresh: { viewModel.refreshStorageUsage() }
            )

            if let report = viewModel.storageReport {
                StorageBreakdownSection(
                    report: report,
                    storageBusy: viewModel.storageBusy,
                    showBreakdown: $showBreakdown,
                    onCompact: { viewModel.compactStorageDatabase() }
                )
            }

            quickCleanupSection
            perAppCleanupSection
            olderHistorySection
            clearAllSection
            selectiveUserDataSection

            if let message = viewModel.storageResultMessage {
                Section("Last Maintenance") {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .onAppear {
            viewModel.refreshStorageUsage()
        }
        .confirmationDialog(
            pendingAppCleanup.map { "Clear alerts from \($0.appLabel)?" } ?? "Clear app alerts?",
            isPresented: Binding(
                get: { pendingAppCleanup != nil },
                set: { if !$0 { pendingAppCleanup = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let preview = pendingAppCleanup {
                if preview.removableObservationCount > 0 {
                    Button(
                        preview.protectedObservationCount > 0
                            ? "Clear \(preview.removableObservationCount) Alerts (Keep \(preview.protectedObservationCount) Protected)"
                            : "Clear \(preview.removableObservationCount) Alerts",
                        role: .destructive
                    ) {
                        let target = preview
                        pendingAppCleanup = nil
                        viewModel.executeAppHistoryCleanup(
                            appLabel: target.appLabel,
                            appLabels: target.matchingLabels,
                            includeProtected: false
                        )
                    }
                }
                if preview.protectedObservationCount > 0 {
                    Button(
                        "Clear All \(preview.totalObservationCount) Alerts (Include Protected)",
                        role: .destructive
                    ) {
                        let target = preview
                        pendingAppCleanup = nil
                        viewModel.executeAppHistoryCleanup(
                            appLabel: target.appLabel,
                            appLabels: target.matchingLabels,
                            includeProtected: true
                        )
                    }
                }
            }
            Button("Cancel", role: .cancel) { pendingAppCleanup = nil }
        } message: {
            if let preview = pendingAppCleanup {
                Text("This device only: removes stored \(preview.appLabel) alerts from this iPhone without affecting your paired Mac, People, Notes, or Hide Rules. Found \(preview.removableObservationCount) disposable and \(preview.protectedObservationCount) protected alert(s).")
            }
        }
        .confirmationDialog(
            "Clear sample and test alerts?",
            isPresented: $confirmClearSamples,
            titleVisibility: .visible
        ) {
            Button("Clear \(sampleAlertsCount) Sample Alert\(sampleAlertsCount == 1 ? "" : "s")", role: .destructive) {
                viewModel.executeSampleAlertsCleanup()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This device only: removes \(sampleAlertsCount) onboarding sample and simulated test alert(s). Real notifications captured via Shortcuts or iCloud Sync stay untouched.")
        }
        .confirmationDialog(
            "Clear Shortcuts execution log?",
            isPresented: $confirmClearExecutionLog,
            titleVisibility: .visible
        ) {
            Button("Clear \(viewModel.executionLogs.count) Log Entr\(viewModel.executionLogs.count == 1 ? "y" : "ies")", role: .destructive) {
                viewModel.clearExecutionLogs()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This device only: clears recent Shortcuts intent execution diagnostics on this iPhone. Captured notifications and Capture settings are not affected.")
        }
        .confirmationDialog(
            pendingUserDataCategory.map { "Clear all \($0.title.lowercased())?" } ?? "Clear user data?",
            isPresented: Binding(
                get: { pendingUserDataCategory != nil },
                set: { if !$0 { pendingUserDataCategory = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let category = pendingUserDataCategory {
                let count = viewModel.selectiveCounts?.count(for: category) ?? 0
                Button("Clear \(count) \(category.title)", role: .destructive) {
                    pendingUserDataCategory = nil
                    viewModel.executeSelectiveUserDataCleanup(category)
                }
            }
            Button("Cancel", role: .cancel) { pendingUserDataCategory = nil }
        } message: {
            if let category = pendingUserDataCategory {
                Text(
                    StorageCleanupFormatter.userDataConfirmationMessage(
                        for: category,
                        selectiveCounts: viewModel.selectiveCounts,
                        isSyncPaired: viewModel.isSyncPaired
                    )
                )
            }
        }
    }

    private var quickCleanupSection: some View {
        Section {
            Button(role: .destructive) { confirmClearSamples = true } label: {
                HStack {
                    Label("Clear Sample & Test Alerts", systemImage: "sparkles")
                    Spacer()
                    Text(sampleAlertsCount.formatted())
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(viewModel.storageBusy || sampleAlertsCount == 0)

            Button(role: .destructive) { confirmClearExecutionLog = true } label: {
                HStack {
                    Label("Clear Shortcuts Execution Log", systemImage: "list.bullet.rectangle")
                    Spacer()
                    Text(viewModel.executionLogs.count.formatted())
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(viewModel.storageBusy || viewModel.executionLogs.isEmpty)
        } header: {
            Text("Quick Cleanup")
        } footer: {
            Text("Removes onboarding samples, simulated test alerts, or Shortcuts debug logs on this iPhone only. Real captured notifications and user data stay untouched.")
        }
    }

    @ViewBuilder
    private var perAppCleanupSection: some View {
        if !appSummaries.isEmpty {
            Section {
                ForEach(appSummaries) { summary in
                    Button {
                        let labels = matchingLabels(for: summary.appLabel)
                        viewModel.prepareAppCleanupPreview(appLabel: summary.appLabel, appLabels: labels) { preview in
                            pendingAppCleanup = preview
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: NotifdexTheme.symbol(for: summary.appLabel))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(NotifdexTheme.color(for: summary.appLabel))
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(summary.appLabel)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                if summary.protectedCount > 0 {
                                    Text("\(summary.removableCount) removable · \(summary.protectedCount) protected")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text("\(summary.totalCount) alert\(summary.totalCount == 1 ? "" : "s")")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Text("Clear…")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(NotifdexTheme.vermilion)
                        }
                    }
                    .disabled(viewModel.storageBusy)
                }
            } header: {
                Text("Clean Up by App")
            } footer: {
                Text("Clear stored alerts from a single app on this iPhone only. Protected (saved, flagged, follow-up, or person-linked) alerts are kept unless you explicitly include them.")
            }
        }
    }

    private var olderHistorySection: some View {
        Section {
            Picker("Remove Notifications", selection: Binding(
                get: { viewModel.selectedCleanupPeriod },
                set: { period in
                    viewModel.selectedCleanupPeriod = period
                    viewModel.refreshStoragePreview(for: period)
                }
            )) {
                ForEach(StorageCleanupPeriod.ageRetentionOptions) { period in
                    Text(period.title).tag(period)
                }
            }
            .disabled(viewModel.storageBusy)

            DisclosureGroup(isExpanded: $showProtectionOptions) {
                Toggle("Keep Flagged", isOn: protectionBinding(\.keepFlagged))
                Toggle("Keep Saved", isOn: protectionBinding(\.keepSaved))
                Toggle("Keep Open Follow-Ups", isOn: protectionBinding(\.keepOpenFollowUps))
                Toggle(isOn: protectionBinding(\.keepLinkedToPeople)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Keep Linked to People")
                        Text("Includes manual & auto-matched alerts")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Button(viewModel.cleanupProtectionOptions.isAllEnabled ? "Turn Off All Protections" : "Keep All 4 Categories") {
                    viewModel.cleanupProtectionOptions = viewModel.cleanupProtectionOptions.isAllEnabled ? .none : .all
                    viewModel.refreshStoragePreview(for: viewModel.selectedCleanupPeriod)
                }
                .font(.subheadline)
                .disabled(viewModel.storageBusy)
            } label: {
                HStack {
                    Text("Keep Protected Alerts")
                    Spacer()
                    Text(viewModel.cleanupProtectionOptions.summaryLabel)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(viewModel.storageBusy)

            if let preview = viewModel.storagePreview {
                VStack(alignment: .leading, spacing: 4) {
                    Text(StorageCleanupFormatter.previewSummary(preview))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("Preserves \(preview.preservedPeopleCount) people, \(preview.preservedNotesCount) notes, \(preview.preservedWorkspacesCount) workspaces, and \(preview.preservedHideRulesCount) hide rules.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 2)

                Button(role: .destructive) { pendingConfirmation = preview } label: {
                    Label("Clean Up \(preview.period.title)…", systemImage: "trash")
                }
                .disabled(viewModel.storageBusy || preview.removableObservationCount == 0)
            }
        } header: {
            Text("Clean Up Older History")
        } footer: {
            Text("This device only. Age-based cleanup removes older notifications not matched by your Keep Protected Alerts settings, sets a local prune watermark so iCloud Sync will not re-download them here, and always preserves People, notes, workspaces, and hide rules.")
        }
    }

    private var clearAllSection: some View {
        Section {
            Button(role: .destructive) {
                viewModel.prepareClearAllPreview { preview in
                    pendingConfirmation = preview
                }
            } label: {
                Label(clearAllButtonTitle, systemImage: "exclamationmark.triangle")
            }
            .disabled(viewModel.storageBusy || (viewModel.storageReport?.observationCount ?? 0) == 0)
        } header: {
            Text("Clear All History")
        } footer: {
            Text("This device only. Permanently removes all stored notifications from this iPhone and records a local watermark so older alerts are not re-downloaded. People, notes, workspaces, hide rules, and your paired Mac's history are preserved.")
        }
    }

    private var selectiveUserDataSection: some View {
        Section {
            ForEach(UserDataCleanupCategory.allCases) { category in
                let count = viewModel.selectiveCounts?.count(for: category) ?? 0
                Button(role: .destructive) { pendingUserDataCategory = category } label: {
                    HStack {
                        Label("Clear \(category.title)…", systemImage: category.systemImage)
                        Spacer()
                        Text(count.formatted())
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(viewModel.storageBusy || count == 0)
            }
        } header: {
            Text("Selective User Data Cleanup")
        } footer: {
            Text(viewModel.isSyncPaired
                 ? "User-created data is never removed by notification history cleanup. Because iCloud Sync is paired, clearing a category here will also sync that deletion to your paired Mac."
                 : "User-created data is never removed by notification history cleanup. Each category requires explicit confirmation and currently affects this iPhone only (iCloud Sync is off).")
        }
    }

    private func matchingLabels(for appLabel: String) -> [String] {
        if let config = viewModel.settings.appConfig(for: appLabel) {
            return Array(Set([config.name] + config.labels + [appLabel]))
        }
        return [appLabel]
    }

    private func protectionBinding(_ keyPath: WritableKeyPath<StorageProtectionOptions, Bool>) -> Binding<Bool> {
        Binding(
            get: { viewModel.cleanupProtectionOptions[keyPath: keyPath] },
            set: { newValue in
                viewModel.cleanupProtectionOptions[keyPath: keyPath] = newValue
                viewModel.refreshStoragePreview(for: viewModel.selectedCleanupPeriod)
            }
        )
    }
}
