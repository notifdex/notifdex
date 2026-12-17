import NotifdexCore
import SwiftUI

struct StorageManagementView: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var pendingConfirmation: StorageCleanupPreview?
    @State private var pendingAppCleanup: AppStorageCleanupPreview?
    @State private var confirmClearSamples = false
    @State private var confirmClearExecutionLog = false
    @State private var pendingUserDataCategory: UserDataCleanupCategory?
    @State private var showBreakdown = false
    @State private var showProtectionOptions: Bool

    init(viewModel: AppViewModel, initiallyExpandedProtectionOptions: Bool = false) {
        self.viewModel = viewModel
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
            Section {
                if let report = viewModel.storageReport {
                    LabeledContent("Total Storage Used") {
                        Text(report.formattedTotalSize)
                            .fontWeight(.semibold)
                            .monospacedDigit()
                    }
                    LabeledContent("Stored Notifications") {
                        Text(report.observationCount.formatted())
                            .monospacedDigit()
                    }
                    if report.protectedObservationCount > 0 {
                        LabeledContent("Protected Alerts") {
                            Text("\(report.protectedObservationCount.formatted()) saved, flagged, follow-up, or linked")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    LabeledContent("History Range", value: historyRangeText(oldest: report.oldestObservationAt, newest: report.newestObservationAt))
                    LabeledContent("Last Calculated") {
                        CalmRelativeTimeText(timestamp: report.calculatedAt)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    HStack {
                        Text("Calculating storage usage…")
                            .foregroundStyle(.secondary)
                        Spacer()
                        ProgressView()
                    }
                }

                Button {
                    viewModel.refreshStorageUsage()
                } label: {
                    HStack {
                        Label("Refresh Storage Usage", systemImage: "arrow.clockwise")
                        if viewModel.storageBusy {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(viewModel.storageBusy)
            } header: {
                Text("Overview")
            }

            if let report = viewModel.storageReport {
                Section("Storage Breakdown") {
                    DisclosureGroup("View Categories", isExpanded: $showBreakdown) {
                        LabeledContent("Notification Content & Payloads", value: report.formattedContentAndPayloads)
                        LabeledContent("Records & Metadata", value: report.formattedRecordsAndMetadata)
                        LabeledContent("Media & Attachments", value: report.formattedAttachmentsAndMedia)
                        LabeledContent("Indexes & Database Overhead", value: report.formattedIndexesAndOverhead)
                        LabeledContent("SQLite WAL / SHM Sidecars", value: StorageUsageReport.formatBytes(report.walBytes + report.shmBytes))
                        if report.auxiliaryDatabaseBytes > 0 {
                            LabeledContent("Shortcuts Execution Log Store", value: StorageUsageReport.formatBytes(report.auxiliaryDatabaseBytes))
                        }
                    }

                    Button {
                        viewModel.compactStorageDatabase()
                    } label: {
                        Label("Compact Database", systemImage: "arrow.down.right.and.arrow.up.left")
                    }
                    .disabled(viewModel.storageBusy)
                }
            }

            Section {
                Button(role: .destructive) {
                    confirmClearSamples = true
                } label: {
                    HStack {
                        Label("Clear Sample & Test Alerts", systemImage: "sparkles")
                        Spacer()
                        Text(sampleAlertsCount.formatted())
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(viewModel.storageBusy || sampleAlertsCount == 0)

                Button(role: .destructive) {
                    confirmClearExecutionLog = true
                } label: {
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
                        Text(previewSummary(preview))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Text("Preserves \(preview.preservedPeopleCount) people, \(preview.preservedNotesCount) notes, \(preview.preservedWorkspacesCount) workspaces, and \(preview.preservedHideRulesCount) hide rules.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 2)

                    Button(role: .destructive) {
                        pendingConfirmation = preview
                    } label: {
                        Label(
                            "Clean Up \(preview.period.title)…",
                            systemImage: "trash"
                        )
                    }
                    .disabled(viewModel.storageBusy || preview.removableObservationCount == 0)
                }
            } header: {
                Text("Clean Up Older History")
            } footer: {
                Text("This device only. Age-based cleanup removes older notifications not matched by your Keep Protected Alerts settings, sets a local prune watermark so iCloud Sync will not re-download them here, and always preserves People, notes, workspaces, and hide rules.")
            }

            Section {
                Button(role: .destructive) {
                    viewModel.prepareClearAllPreview { preview in
                        pendingConfirmation = preview
                    }
                } label: {
                    Label("Clear All Notification History…", systemImage: "exclamationmark.triangle")
                }
                .disabled(viewModel.storageBusy || (viewModel.storageReport?.observationCount ?? 0) == 0)
            } header: {
                Text("Clear All History")
            } footer: {
                Text("This device only. Permanently removes all stored notifications from this iPhone and records a local watermark so older alerts are not re-downloaded. People, notes, workspaces, hide rules, and your paired Mac's history are preserved.")
            }

            Section {
                ForEach(UserDataCleanupCategory.allCases) { category in
                    let count = viewModel.selectiveCounts?.count(for: category) ?? 0
                    Button(role: .destructive) {
                        pendingUserDataCategory = category
                    } label: {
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

            if let message = viewModel.storageResultMessage {
                Section("Last Maintenance") {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Storage & Cleanup")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            viewModel.refreshStorageUsage()
        }
        .confirmationDialog(
            pendingConfirmation?.period.isClearAll == true
                ? "Clear all notification history?"
                : "Remove older notifications?",
            isPresented: Binding(
                get: { pendingConfirmation != nil },
                set: { if !$0 { pendingConfirmation = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let preview = pendingConfirmation {
                Button(
                    preview.period.isClearAll
                        ? "Clear All (\(preview.removableObservationCount) Alerts)"
                        : "Delete \(preview.removableObservationCount) Alerts (Est. \(preview.formattedEstimatedReclaim))",
                    role: .destructive
                ) {
                    let period = preview.period
                    let protection = preview.protection
                    pendingConfirmation = nil
                    viewModel.executeStorageCleanup(period, protection: protection)
                }
            }
            Button("Cancel", role: .cancel) {
                pendingConfirmation = nil
            }
        } message: {
            if let preview = pendingConfirmation {
                if preview.period.isClearAll {
                    Text("This device only: permanently deletes all \(preview.removableObservationCount) notifications from this iPhone (estimated \(preview.formattedEstimatedReclaim) reclaimed) and prevents older synced alerts from re-downloading here. People (\(preview.preservedPeopleCount)), notes (\(preview.preservedNotesCount)), workspaces (\(preview.preservedWorkspacesCount)), hide rules (\(preview.preservedHideRulesCount)), and your paired Mac stay safe.")
                } else if preview.protection.isNoneEnabled {
                    Text("This device only: deletes all \(preview.removableObservationCount) alerts \(preview.period.title.lowercased()) (estimated \(preview.formattedEstimatedReclaim) reclaimed), including flagged, saved, follow-up, and person-linked alerts. People, notes, workspaces, and hide rules remain safe.")
                } else {
                    Text("This device only: deletes \(preview.removableObservationCount) alerts \(preview.period.title.lowercased()) (estimated \(preview.formattedEstimatedReclaim) reclaimed), keeps \(preview.preservedObservationCount) protected alerts (\(preview.protection.shortDescription)) plus all people, notes, workspaces, and hide rules, and prevents older alerts from resurrecting via iCloud Sync.")
                }
            }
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
            Button("Cancel", role: .cancel) {
                pendingAppCleanup = nil
            }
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
            Button("Cancel", role: .cancel) {
                pendingUserDataCategory = nil
            }
        } message: {
            if let category = pendingUserDataCategory {
                Text(userDataConfirmationMessage(for: category))
            }
        }
    }

    private func matchingLabels(for appLabel: String) -> [String] {
        if let config = viewModel.settings.appConfig(for: appLabel) {
            return Array(Set([config.name] + config.labels + [appLabel]))
        }
        return [appLabel]
    }

    private func userDataConfirmationMessage(for category: UserDataCleanupCategory) -> String {
        let count = viewModel.selectiveCounts?.count(for: category) ?? 0
        let syncScope = viewModel.isSyncPaired
            ? "iCloud Sync impact: this deletion will also sync to your paired devices."
            : "This device only (iCloud Sync is not paired)."
        switch category {
        case .hideRules:
            return "Permanently deletes all \(count) hide rule(s). Previously hidden alerts matching those rules will appear in Inbox again. \(syncScope)"
        case .people:
            return "Permanently deletes all \(count) person profile(s), along with their handles, match rules, and person-attached notes. Captured notifications stay intact (unlinked). \(syncScope)"
        case .notes:
            let personal = viewModel.selectiveCounts?.personalNotesCount ?? 0
            let personNotes = viewModel.selectiveCounts?.personNotesCount ?? 0
            return "Permanently deletes all \(count) note(s) (\(personal) personal, \(personNotes) attached to people). Captured notifications and People profiles stay intact. \(syncScope)"
        case .followUps:
            return "Clears schedules from all \(count) open follow-up(s) so Today is empty. Saved alerts and notification history stay intact. \(syncScope)"
        }
    }

    private func historyRangeText(oldest: Double?, newest: Double?) -> String {
        guard let oldest, let newest else { return "No notifications" }
        let start = Date(timeIntervalSince1970: oldest).formatted(date: .abbreviated, time: .omitted)
        let end = Date(timeIntervalSince1970: newest).formatted(date: .abbreviated, time: .omitted)
        return start == end ? start : "\(start) – \(end)"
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

    private func previewSummary(_ preview: StorageCleanupPreview) -> String {
        if preview.removableObservationCount == 0 {
            if preview.preservedObservationCount > 0 {
                return "No disposable alerts \(preview.period.title.lowercased()). \(preview.preservedObservationCount) protected alert(s) kept (\(preview.protection.shortDescription))."
            }
            return "No notifications found \(preview.period.title.lowercased())."
        }
        var text = "\(preview.removableObservationCount.formatted()) alert(s) to remove · Est. \(preview.formattedEstimatedReclaim) reclaimed"
        if preview.preservedObservationCount > 0 {
            text += " · \(preview.preservedObservationCount.formatted()) protected kept"
        } else if !preview.period.isClearAll && preview.protection.isNoneEnabled {
            text += " · no protected categories kept"
        }
        return text + "."
    }
}
