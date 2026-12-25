import NotifdexCore
import SwiftUI

struct StorageManagementScreen: View {
    let store: SettingsSyncStore
    let clearAllButtonTitle: String

    @State private var pendingConfirmation: StorageCleanupPreview?
    @State private var pendingAutoCleanupConfirmation: SettingsSyncStore.AutoCleanupConfirmation?
    @State private var pendingAppCleanup: AppStorageCleanupPreview?
    @State private var confirmClearSamples = false
    @State private var confirmClearExecutionLog = false
    @State private var pendingUserDataCategory: UserDataCleanupCategory?
    @State private var showBreakdown = false
    @State private var showProtectionOptions: Bool
    @State private var showAutoProtectionOptions = false

    init(
        store: SettingsSyncStore,
        initiallyExpandedProtectionOptions: Bool = false,
        clearAllButtonTitle: String = "Clear All Notification History…"
    ) {
        self.store = store
        self.clearAllButtonTitle = clearAllButtonTitle
        _showProtectionOptions = State(initialValue: initiallyExpandedProtectionOptions)
    }

    private var sampleAlertsCount: Int {
        store.selectiveCounts?.sampleAlertsCount ?? 0
    }

    private var appSummaries: [AppHistorySummary] {
        store.selectiveCounts?.appSummaries ?? []
    }

    var body: some View {
        List {
            StorageOverviewSection(
                report: store.storageReport,
                storageBusy: store.storageBusy,
                onRefresh: { Task { await store.refreshStorageUsage() } }
            )

            if let report = store.storageReport {
                StorageBreakdownSection(
                    report: report,
                    storageBusy: store.storageBusy,
                    showBreakdown: $showBreakdown,
                    onCompact: { Task { await store.compactStorageDatabase() } }
                )
            }

            quickCleanupSection
            perAppCleanupSection
            automaticCleanupSection
            olderHistorySection
            clearAllSection
            selectiveUserDataSection

            if let message = store.storageResultMessage {
                Section("Last Maintenance") {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Storage & Cleanup")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            store.setStorageActive(true)
        }
        .onDisappear {
            store.setStorageActive(false)
        }
        .confirmationDialog(
            pendingAutoCleanupConfirmation.map {
                $0.isInitialEnable
                    ? "Enable automatic cleanup (\($0.proposedPolicy.period.title.lowercased()))?"
                    : "Update automatic cleanup (\($0.proposedPolicy.period.title.lowercased()))?"
            } ?? "Confirm automatic cleanup?",
            isPresented: Binding(
                get: { pendingAutoCleanupConfirmation != nil },
                set: { if !$0 { pendingAutoCleanupConfirmation = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let confirmation = pendingAutoCleanupConfirmation {
                Button(
                    confirmation.isInitialEnable
                        ? "Enable & Remove \(confirmation.preview.removableObservationCount) Alerts"
                        : "Apply & Remove \(confirmation.preview.removableObservationCount) Alerts",
                    role: .destructive
                ) {
                    let target = confirmation
                    pendingAutoCleanupConfirmation = nil
                    Task { await store.commitAutoCleanupPolicy(target.proposedPolicy, runImmediately: true) }
                }
            }
            Button("Cancel", role: .cancel) { pendingAutoCleanupConfirmation = nil }
        } message: {
            if let confirmation = pendingAutoCleanupConfirmation {
                let syncNote = store.isSyncPaired
                    ? " This policy and cleanup will also sync across your paired Mac and Apple Watch via iCloud."
                    : " This policy applies to this iPhone only."
                Text(StorageCleanupFormatter.previewSummary(confirmation.preview) + syncNote)
            }
        }
        .confirmationDialog(
            pendingConfirmation.map { $0.period.isClearAll ? "Clear all notification history?" : "Clean up \($0.period.title.lowercased())?" } ?? "Confirm cleanup?",
            isPresented: Binding(
                get: { pendingConfirmation != nil },
                set: { if !$0 { pendingConfirmation = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let preview = pendingConfirmation {
                Button(
                    preview.period.isClearAll
                        ? "Clear All \(preview.removableObservationCount) Alerts"
                        : "Remove \(preview.removableObservationCount) Alerts",
                    role: .destructive
                ) {
                    let target = preview
                    pendingConfirmation = nil
                    Task { await store.executeStorageCleanup(target.period) }
                }
            }
            Button("Cancel", role: .cancel) { pendingConfirmation = nil }
        } message: {
            if let preview = pendingConfirmation {
                Text(StorageCleanupFormatter.previewSummary(preview))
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
                        Task {
                            await store.executeAppHistoryCleanup(
                                appLabel: target.appLabel,
                                appLabels: target.matchingLabels,
                                includeProtected: false
                            )
                        }
                    }
                }
                if preview.protectedObservationCount > 0 {
                    Button(
                        "Clear All \(preview.totalObservationCount) Alerts (Include Protected)",
                        role: .destructive
                    ) {
                        let target = preview
                        pendingAppCleanup = nil
                        Task {
                            await store.executeAppHistoryCleanup(
                                appLabel: target.appLabel,
                                appLabels: target.matchingLabels,
                                includeProtected: true
                            )
                        }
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
                Task { await store.executeSampleAlertsCleanup() }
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
            Button("Clear \(store.executionLogs.count) Log Entr\(store.executionLogs.count == 1 ? "y" : "ies")", role: .destructive) {
                Task { await store.clearExecutionLogs() }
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
                let count = store.selectiveCounts?.count(for: category) ?? 0
                Button("Clear \(count) \(category.title)", role: .destructive) {
                    pendingUserDataCategory = nil
                    Task { await store.executeSelectiveUserDataCleanup(category) }
                }
            }
            Button("Cancel", role: .cancel) { pendingUserDataCategory = nil }
        } message: {
            if let category = pendingUserDataCategory {
                Text(
                    StorageCleanupFormatter.userDataConfirmationMessage(
                        for: category,
                        selectiveCounts: store.selectiveCounts,
                        isSyncPaired: store.isSyncPaired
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
            .disabled(store.storageBusy || sampleAlertsCount == 0)

            Button(role: .destructive) { confirmClearExecutionLog = true } label: {
                HStack {
                    Label("Clear Shortcuts Execution Log", systemImage: "list.bullet.rectangle")
                    Spacer()
                    Text(store.executionLogs.count.formatted())
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(store.storageBusy || store.executionLogs.isEmpty)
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
                        store.prepareAppCleanupPreview(appLabel: summary.appLabel, appLabels: labels) { preview in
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
                    .disabled(store.storageBusy)
                }
            } header: {
                Text("Clean Up by App")
            } footer: {
                Text("Clear stored alerts from a single app on this iPhone only. Protected (saved, flagged, follow-up, or person-linked) alerts are kept unless you explicitly include them.")
            }
        }
    }

    private var automaticCleanupSection: some View {
        Section {
            Toggle("Automatically Remove Older Alerts", isOn: Binding(
                get: { store.autoCleanupPolicy.enabled },
                set: { enabled in
                    store.proposeAutoCleanup(enabled: enabled) { confirmation in
                        pendingAutoCleanupConfirmation = confirmation
                    }
                }
            ))
            .disabled(store.storageBusy)

            Picker("Remove Notifications", selection: Binding(
                get: { store.autoCleanupPolicy.period },
                set: { period in
                    store.proposeAutoCleanup(period: period) { confirmation in
                        pendingAutoCleanupConfirmation = confirmation
                    }
                }
            )) {
                ForEach(StorageCleanupPeriod.ageRetentionOptions) { period in
                    Text(period.title).tag(period)
                }
            }
            .disabled(store.storageBusy)

            DisclosureGroup(isExpanded: $showAutoProtectionOptions) {
                Toggle("Keep Flagged", isOn: autoProtectionBinding(\.keepFlagged))
                Toggle("Keep Saved", isOn: autoProtectionBinding(\.keepSaved))
                Toggle("Keep Open Follow-Ups", isOn: autoProtectionBinding(\.keepOpenFollowUps))
                Toggle(isOn: autoProtectionBinding(\.keepLinkedToPeople)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Keep Linked to People")
                        Text("Includes manual & auto-matched alerts")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Button(store.autoCleanupPolicy.protection.isAllEnabled ? "Turn Off All Protections" : "Keep All 4 Categories") {
                    store.proposeAutoCleanup(
                        protection: store.autoCleanupPolicy.protection.isAllEnabled ? StorageProtectionOptions.none : StorageProtectionOptions.all
                    ) { confirmation in
                        pendingAutoCleanupConfirmation = confirmation
                    }
                }
                .font(.subheadline)
                .disabled(store.storageBusy)
            } label: {
                HStack {
                    Text("Keep Protected Alerts")
                    Spacer()
                    Text(store.autoCleanupPolicy.protection.summaryLabel)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(store.storageBusy)

            if let lastRun = store.lastAutoCleanupStatusText {
                LabeledContent("Last Automatic Cleanup", value: lastRun)
                    .font(.footnote)
            }
        } header: {
            Text("Automatic Cleanup")
        } footer: {
            Text(store.isSyncPaired
                 ? "Syncs across your paired devices via iCloud. Expired unprotected notifications are removed automatically each day while preserving People, notes, workspaces, and hide rules."
                 : "This device only. Expired unprotected notifications are removed automatically each day while preserving People, notes, workspaces, and hide rules.")
        }
    }

    private func autoProtectionBinding(_ keyPath: WritableKeyPath<StorageProtectionOptions, Bool>) -> Binding<Bool> {
        Binding(
            get: { store.autoCleanupPolicy.protection[keyPath: keyPath] },
            set: { newValue in
                var updated = store.autoCleanupPolicy.protection
                updated[keyPath: keyPath] = newValue
                store.proposeAutoCleanup(protection: updated) { confirmation in
                    pendingAutoCleanupConfirmation = confirmation
                }
            }
        )
    }

    private var olderHistorySection: some View {
        Section {
            Picker("Remove Notifications", selection: Binding(
                get: { store.selectedCleanupPeriod },
                set: { period in
                    store.selectedCleanupPeriod = period
                    Task { await store.refreshStoragePreview(for: period) }
                }
            )) {
                ForEach(StorageCleanupPeriod.ageRetentionOptions) { period in
                    Text(period.title).tag(period)
                }
            }
            .disabled(store.storageBusy)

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
                Button(store.cleanupProtectionOptions.isAllEnabled ? "Turn Off All Protections" : "Keep All 4 Categories") {
                    store.cleanupProtectionOptions = store.cleanupProtectionOptions.isAllEnabled ? .none : .all
                    Task { await store.refreshStoragePreview(for: store.selectedCleanupPeriod) }
                }
                .font(.subheadline)
                .disabled(store.storageBusy)
            } label: {
                HStack {
                    Text("Keep Protected Alerts")
                    Spacer()
                    Text(store.cleanupProtectionOptions.summaryLabel)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(store.storageBusy)

            if let preview = store.storagePreview {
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
                .disabled(store.storageBusy || preview.removableObservationCount == 0)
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
                store.prepareClearAllPreview { preview in
                    pendingConfirmation = preview
                }
            } label: {
                Label(clearAllButtonTitle, systemImage: "exclamationmark.triangle")
            }
            .disabled(store.storageBusy || (store.storageReport?.observationCount ?? 0) == 0)
        } header: {
            Text("Clear All History")
        } footer: {
            Text("This device only. Permanently removes all stored notifications from this iPhone and records a local watermark so older alerts are not re-downloaded. People, notes, workspaces, hide rules, and your paired Mac's history are preserved.")
        }
    }

    private var selectiveUserDataSection: some View {
        Section {
            ForEach(UserDataCleanupCategory.allCases) { category in
                let count = store.selectiveCounts?.count(for: category) ?? 0
                Button(role: .destructive) { pendingUserDataCategory = category } label: {
                    HStack {
                        Label("Clear \(category.title)…", systemImage: category.systemImage)
                        Spacer()
                        Text(count.formatted())
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(store.storageBusy || count == 0)
            }
        } header: {
            Text("Selective User Data Cleanup")
        } footer: {
            Text(store.isSyncPaired
                 ? "User-created data is never removed by notification history cleanup. Because iCloud Sync is paired, clearing a category here will also sync that deletion to your paired Mac."
                 : "User-created data is never removed by notification history cleanup. Each category requires explicit confirmation and currently affects this iPhone only (iCloud Sync is off).")
        }
    }

    private func matchingLabels(for appLabel: String) -> [String] {
        if let config = store.settings.appConfig(for: appLabel) {
            return Array(Set([config.name] + config.labels + [appLabel]))
        }
        return [appLabel]
    }

    private func protectionBinding(_ keyPath: WritableKeyPath<StorageProtectionOptions, Bool>) -> Binding<Bool> {
        Binding(
            get: { store.cleanupProtectionOptions[keyPath: keyPath] },
            set: { newValue in
                store.cleanupProtectionOptions[keyPath: keyPath] = newValue
                Task { await store.refreshStoragePreview(for: store.selectedCleanupPeriod) }
            }
        )
    }
}
