#if os(macOS)
import NotifdexCore
import SwiftUI

struct CalmRelativeTimeText: View {
    let date: Date

    init(date: Date) {
        self.date = date
    }

    init(timestamp: Double) {
        self.date = Date(timeIntervalSince1970: timestamp)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            Text(RelativeTimeFormat.elapsed(since: date, now: context.date))
        }
    }
}

@MainActor
struct StorageManagementView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Review local database space and safely clear older notifications while keeping people, notes, workspaces, and hide rules.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)

            if let report = model.storageReport {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .center, spacing: 12) {
                        LabeledContent("Total storage used") {
                            Text(report.formattedTotalSize)
                                .fontWeight(.medium)
                                .monospacedDigit()
                        }
                        Button(model.storageBusy ? "Calculating…" : "Refresh") {
                            model.refreshStorageUsage()
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                        .disabled(model.storageBusy || !model.state.ready)
                        .fixedSize()
                    }
                    .padding(14)

                    Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5)

                    LabeledContent("Stored notifications") {
                        Text("\(report.observationCount.formatted()) (\(report.protectedObservationCount.formatted()) protected)")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .padding(14)

                    Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5)

                    LabeledContent("History range") {
                        Text(historyRangeText(oldest: report.oldestObservationAt, newest: report.newestObservationAt))
                            .foregroundStyle(.secondary)
                    }
                    .padding(14)

                    Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5)

                    LabeledContent("Last calculated") {
                        CalmRelativeTimeText(timestamp: report.calculatedAt)
                            .foregroundStyle(.secondary)
                    }
                    .padding(14)

                    Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5)

                    DisclosureGroup("Storage breakdown", isExpanded: $model.showingStorageBreakdown) {
                        VStack(alignment: .leading, spacing: 8) {
                            LabeledContent("Notification content & payloads") {
                                Text(report.formattedContentAndPayloads).foregroundStyle(.secondary).monospacedDigit()
                            }
                            LabeledContent("Records & metadata") {
                                Text(report.formattedRecordsAndMetadata).foregroundStyle(.secondary).monospacedDigit()
                            }
                            LabeledContent("Media & attachments") {
                                Text(report.formattedAttachmentsAndMedia).foregroundStyle(.secondary).monospacedDigit()
                            }
                            LabeledContent("Indexes & database overhead") {
                                Text(report.formattedIndexesAndOverhead).foregroundStyle(.secondary).monospacedDigit()
                            }
                            HStack(spacing: 12) {
                                Text("Includes SQLite WAL/SHM sidecars (\(StorageUsageReport.formatBytes(report.walBytes + report.shmBytes))) and \(report.formattedFreelistSize) reclaimable pages.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 8)
                                Button("Compact database") {
                                    model.compactStorageDatabase()
                                }
                                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                                .disabled(model.storageBusy || !model.state.ready)
                                .fixedSize()
                            }
                            .padding(.top, 4)
                        }
                        .padding(.top, 10)
                    }
                    .font(.callout)
                    .padding(14)
                }
                .notifdexSurface(.card)

                automaticCleanupCard

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        Picker("Remove notifications", selection: Binding(
                            get: { model.selectedCleanupPeriod },
                            set: { newPeriod in
                                model.selectedCleanupPeriod = newPeriod
                                model.refreshStoragePreview(for: newPeriod)
                            }
                        )) {
                            ForEach(StorageCleanupPeriod.ageRetentionOptions) { period in
                                Text(period.title).tag(period)
                            }
                        }
                        .pickerStyle(.menu)
                        .disabled(model.storageBusy)

                        Spacer(minLength: 8)

                        Button("Review & Clean Up…") {
                            model.requestCleanupConfirmation(for: model.selectedCleanupPeriod)
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                        .disabled(
                            model.storageBusy
                                || !model.state.ready
                                || (model.storagePreview?.removableObservationCount ?? 0) == 0
                        )
                        .fixedSize()
                    }

                    DisclosureGroup(isExpanded: Binding(
                        get: { model.showingCleanupProtectionOptions },
                        set: { model.showingCleanupProtectionOptions = $0 }
                    )) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 16) {
                                Toggle("Flagged", isOn: protectionBinding(\.keepFlagged))
                                Toggle("Saved", isOn: protectionBinding(\.keepSaved))
                                Toggle("Open follow-ups", isOn: protectionBinding(\.keepOpenFollowUps))
                            }
                            .toggleStyle(.checkbox)

                            HStack(spacing: 12) {
                                Toggle("Linked to People (manual & auto-matched)", isOn: protectionBinding(\.keepLinkedToPeople))
                                    .toggleStyle(.checkbox)
                                Spacer(minLength: 8)
                                Button(model.cleanupProtectionOptions.isAllEnabled ? "Uncheck all" : "Keep all 4") {
                                    model.cleanupProtectionOptions = model.cleanupProtectionOptions.isAllEnabled ? .none : .all
                                    model.refreshStoragePreview(for: model.selectedCleanupPeriod)
                                }
                                .buttonStyle(.link)
                                .font(.caption)
                                .disabled(model.storageBusy)
                            }

                            Text("Uncheck any category to allow removing those older alerts during age-based cleanup.")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.top, 6)
                        .disabled(model.storageBusy)
                    } label: {
                        HStack {
                            Text("Keep protected alerts")
                                .font(.callout)
                            Spacer()
                            Text(model.cleanupProtectionOptions.summaryLabel)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let preview = model.storagePreview {
                        Text(previewSummaryText(preview))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineSpacing(1.5)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack {
                        Button("Clear all notification history…", role: .destructive) {
                            model.requestCleanupConfirmation(for: .allHistory)
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                        .disabled(model.storageBusy || !model.state.ready || report.observationCount == 0)
                        Spacer()
                    }
                    .padding(.top, 2)
                }
                .padding(14)
                .notifdexSurface(.card)
            } else {
                Text(model.storageBusy ? "Calculating local storage usage…" : "Storage usage will appear once the database is ready.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let message = model.storageResultMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let error = model.storageError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
            }
        }
        .sheet(item: Binding(
            get: { model.confirmingStorageCleanup },
            set: { model.confirmingStorageCleanup = $0 }
        )) { preview in
            cleanupConfirmationSheet(preview)
        }
        .sheet(item: Binding(
            get: { model.confirmingAutoCleanup },
            set: { model.confirmingAutoCleanup = $0 }
        )) { confirmation in
            autoCleanupConfirmationSheet(confirmation)
        }
    }

    private var automaticCleanupCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Automatic Cleanup")
                    .font(.headline)
                Spacer()
                Text(model.syncPaired ? "iCloud Sync" : "This Mac only")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
            }

            Toggle("Automatically remove older notifications", isOn: Binding(
                get: { model.autoCleanupPolicy.enabled },
                set: { newValue in
                    model.proposeAutoCleanupChange(enabled: newValue)
                }
            ))
            .disabled(model.storageBusy || !model.state.ready)

            HStack(spacing: 12) {
                Picker("Remove notifications", selection: Binding(
                    get: { model.autoCleanupPolicy.period },
                    set: { newPeriod in
                        model.proposeAutoCleanupChange(period: newPeriod)
                    }
                )) {
                    ForEach(StorageCleanupPeriod.ageRetentionOptions) { period in
                        Text(period.title).tag(period)
                    }
                }
                .pickerStyle(.menu)
                .disabled(model.storageBusy || !model.state.ready)
                Spacer(minLength: 8)
            }

            DisclosureGroup(isExpanded: Binding(
                get: { model.showingAutoCleanupProtectionOptions },
                set: { model.showingAutoCleanupProtectionOptions = $0 }
            )) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 16) {
                        Toggle("Flagged", isOn: autoProtectionBinding(\.keepFlagged))
                        Toggle("Saved", isOn: autoProtectionBinding(\.keepSaved))
                        Toggle("Open follow-ups", isOn: autoProtectionBinding(\.keepOpenFollowUps))
                    }
                    .toggleStyle(.checkbox)

                    HStack(spacing: 12) {
                        Toggle("Linked to People (manual & auto-matched)", isOn: autoProtectionBinding(\.keepLinkedToPeople))
                            .toggleStyle(.checkbox)
                        Spacer(minLength: 8)
                        Button(model.autoCleanupPolicy.protection.isAllEnabled ? "Uncheck all" : "Keep all 4") {
                            model.proposeAutoCleanupChange(
                                protection: model.autoCleanupPolicy.protection.isAllEnabled ? StorageProtectionOptions.none : StorageProtectionOptions.all
                            )
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                        .disabled(model.storageBusy)
                    }

                    Text("Protected categories are preserved across automatic cleanups and synced devices.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .padding(.top, 6)
                .disabled(model.storageBusy || !model.state.ready)
            } label: {
                HStack {
                    Text("Keep protected alerts")
                        .font(.callout)
                    Spacer()
                    Text(model.autoCleanupPolicy.protection.summaryLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Text(model.syncPaired
                 ? "Syncs across your paired devices via iCloud. People, notes, workspaces, and hide rules are always preserved."
                 : "Applies to this Mac only. People, notes, workspaces, and hide rules are always preserved.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let status = model.lastAutoCleanupStatusText {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(14)
        .notifdexSurface(.card)
    }

    private func autoCleanupConfirmationSheet(_ confirmation: AppModel.AutoCleanupConfirmationPresentation) -> some View {
        let preview = confirmation.preview
        let policy = confirmation.proposedPolicy
        return VStack(alignment: .leading, spacing: 14) {
            Text(confirmation.isInitialEnable
                 ? "Enable automatic cleanup (\(policy.period.title.lowercased()))?"
                 : "Update automatic cleanup (\(policy.period.title.lowercased()))?")
                .font(.title2)

            Text("Notifdex will immediately remove \(preview.removableObservationCount.formatted()) older notification\(preview.removableObservationCount == 1 ? "" : "s") and continue removing expired alerts daily.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("Notifications to remove now", value: preview.removableObservationCount.formatted())
                if preview.preservedObservationCount > 0 {
                    LabeledContent("Protected alerts kept", value: "\(preview.preservedObservationCount.formatted()) (\(preview.protection.shortDescription))")
                }
                LabeledContent("Estimated space reclaimed", value: preview.formattedEstimatedReclaim)
                LabeledContent("User data preserved", value: preservedUserDataText(preview))
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))

            Text(model.syncPaired
                 ? "iCloud Sync is active: this retention policy and cleanup will also apply to your paired iPhone and Apple Watch."
                 : "iCloud Sync is off: this policy applies to this Mac only.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("Cancel") {
                    model.confirmingAutoCleanup = nil
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button(confirmation.isInitialEnable ? "Enable & Clean Up Now" : "Apply & Clean Up Now", role: .destructive) {
                    model.confirmingAutoCleanup = nil
                    model.commitAutoCleanupPolicy(policy, runImmediately: true)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(model.storageBusy)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private func autoProtectionBinding(_ keyPath: WritableKeyPath<StorageProtectionOptions, Bool>) -> Binding<Bool> {
        Binding(
            get: { model.autoCleanupPolicy.protection[keyPath: keyPath] },
            set: { newValue in
                var updated = model.autoCleanupPolicy.protection
                updated[keyPath: keyPath] = newValue
                model.proposeAutoCleanupChange(protection: updated)
            }
        )
    }

    private func cleanupConfirmationSheet(_ preview: StorageCleanupPreview) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(preview.period.isClearAll
                 ? "Clear all notification history?"
                 : "Clean up notifications \(preview.period.title.lowercased())?")
                .font(.title2)

            if preview.period.isClearAll {
                Text("This permanently deletes all \(preview.removableObservationCount.formatted()) stored notifications from this Mac, including saved, flagged, follow-up, and linked alerts. This action cannot be undone.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if preview.protection.isNoneEnabled {
                Text("This permanently deletes all \(preview.removableObservationCount.formatted()) notifications \(preview.period.title.lowercased()), including any flagged, saved, follow-up, or person-linked alerts, and compacts the local database.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("This permanently deletes \(preview.removableObservationCount.formatted()) older notifications and compacts the local database.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("Notifications to remove", value: preview.removableObservationCount.formatted())
                if !preview.period.isClearAll && preview.preservedObservationCount > 0 {
                    LabeledContent("Protected alerts kept", value: "\(preview.preservedObservationCount.formatted()) (\(preview.protection.shortDescription))")
                }
                LabeledContent("Estimated space reclaimed", value: preview.formattedEstimatedReclaim)
                LabeledContent("User data preserved", value: preservedUserDataText(preview))
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))

            Text("People, notes, workspaces, and hide rules are always preserved. Cleaning up this Mac does not delete history stored on your paired iPhone.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("Cancel") {
                    model.confirmingStorageCleanup = nil
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button(preview.period.isClearAll ? "Clear All History" : "Delete & Reclaim Space", role: .destructive) {
                    let period = preview.period
                    let protection = preview.protection
                    model.confirmingStorageCleanup = nil
                    model.executeStorageCleanup(period, protection: protection)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(model.storageBusy)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private func historyRangeText(oldest: Double?, newest: Double?) -> String {
        guard let oldest, let newest else { return "No notifications stored" }
        let start = Date(timeIntervalSince1970: oldest).formatted(date: .abbreviated, time: .omitted)
        let end = Date(timeIntervalSince1970: newest).formatted(date: .abbreviated, time: .omitted)
        return start == end ? start : "\(start) – \(end)"
    }

    private func protectionBinding(_ keyPath: WritableKeyPath<StorageProtectionOptions, Bool>) -> Binding<Bool> {
        Binding(
            get: { model.cleanupProtectionOptions[keyPath: keyPath] },
            set: { newValue in
                model.cleanupProtectionOptions[keyPath: keyPath] = newValue
                model.refreshStoragePreview(for: model.selectedCleanupPeriod)
            }
        )
    }

    private func previewSummaryText(_ preview: StorageCleanupPreview) -> String {
        if preview.removableObservationCount == 0 {
            if preview.preservedObservationCount > 0 {
                return "No disposable alerts \(preview.period.title.lowercased()). \(preview.preservedObservationCount) older alert(s) kept (\(preview.protection.shortDescription))."
            }
            return "No notifications found \(preview.period.title.lowercased())."
        }
        var parts = [
            "\(preview.removableObservationCount.formatted()) alert(s) eligible for removal",
            "estimated ~\(preview.formattedEstimatedReclaim) reclaimed"
        ]
        if preview.preservedObservationCount > 0 {
            parts.append("\(preview.preservedObservationCount.formatted()) protected alert(s) kept")
        } else if !preview.period.isClearAll && preview.protection.isNoneEnabled {
            parts.append("no protected categories kept")
        }
        return parts.joined(separator: " · ") + "."
    }

    private func preservedUserDataText(_ preview: StorageCleanupPreview) -> String {
        "\(preview.preservedPeopleCount) people · \(preview.preservedNotesCount) notes · \(preview.preservedWorkspacesCount) workspaces · \(preview.preservedHideRulesCount) rules"
    }
}

extension StorageCleanupPreview: Identifiable {
    public var id: String { "\(period.rawValue)-\(removableObservationCount)-\(estimatedReclaimableBytes)" }
}
#endif
