import NotifdexCore
import SwiftUI

/// Compatibility wrapper forwarding to `Features/Settings/StorageManagementScreen` until Phase 4 wires `AppDependencies`.
struct StorageManagementView: View {
    @ObservedObject var viewModel: AppViewModel
    private let initiallyExpandedProtectionOptions: Bool
    @State private var pendingConfirmation: StorageCleanupPreview?

    init(viewModel: AppViewModel, initiallyExpandedProtectionOptions: Bool = false) {
        self.viewModel = viewModel
        self.initiallyExpandedProtectionOptions = initiallyExpandedProtectionOptions
    }

    var body: some View {
        StorageManagementScreen(
            viewModel: viewModel,
            initiallyExpandedProtectionOptions: initiallyExpandedProtectionOptions,
            clearAllButtonTitle: "Clear All Notification History…",
            pendingConfirmation: $pendingConfirmation
        )
        .navigationTitle("Storage & Cleanup")
        .navigationBarTitleDisplayMode(.inline)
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
            Button("Cancel", role: .cancel) { pendingConfirmation = nil }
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
    }
}
