import NotifdexCore
import SwiftUI

enum StorageCleanupFormatter {
    static func historyRangeText(oldest: Double?, newest: Double?) -> String {
        guard let oldest, let newest else { return "No notifications" }
        let start = Date(timeIntervalSince1970: oldest).formatted(date: .abbreviated, time: .omitted)
        let end = Date(timeIntervalSince1970: newest).formatted(date: .abbreviated, time: .omitted)
        return start == end ? start : "\(start) – \(end)"
    }

    static func previewSummary(_ preview: StorageCleanupPreview) -> String {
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

    static func userDataConfirmationMessage(
        for category: UserDataCleanupCategory,
        selectiveCounts: SelectiveCleanupCounts?,
        isSyncPaired: Bool
    ) -> String {
        let count = selectiveCounts?.count(for: category) ?? 0
        let syncScope = isSyncPaired
            ? "iCloud Sync impact: this deletion will also sync to your paired devices."
            : "This device only (iCloud Sync is not paired)."
        switch category {
        case .hideRules:
            return "Permanently deletes all \(count) hide rule(s). Previously hidden alerts matching those rules will appear in Inbox again. \(syncScope)"
        case .people:
            return "Permanently deletes all \(count) person profile(s), along with their handles, match rules, and person-attached notes. Captured notifications stay intact (unlinked). \(syncScope)"
        case .notes:
            let personal = selectiveCounts?.personalNotesCount ?? 0
            let personNotes = selectiveCounts?.personNotesCount ?? 0
            return "Permanently deletes all \(count) note(s) (\(personal) personal, \(personNotes) attached to people). Captured notifications and People profiles stay intact. \(syncScope)"
        case .followUps:
            return "Clears schedules from all \(count) open follow-up(s) so Today is empty. Saved alerts and notification history stay intact. \(syncScope)"
        }
    }
}

struct StorageOverviewSection: View {
    let report: StorageUsageReport?
    let storageBusy: Bool
    let onRefresh: () -> Void

    var body: some View {
        Section {
            if let report {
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
                LabeledContent(
                    "History Range",
                    value: StorageCleanupFormatter.historyRangeText(
                        oldest: report.oldestObservationAt,
                        newest: report.newestObservationAt
                    )
                )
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

            Button(action: onRefresh) {
                HStack {
                    Label("Refresh Storage Usage", systemImage: "arrow.clockwise")
                    if storageBusy {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(storageBusy)
        } header: {
            Text("Overview")
        }
    }
}

struct StorageBreakdownSection: View {
    let report: StorageUsageReport
    let storageBusy: Bool
    @Binding var showBreakdown: Bool
    let onCompact: () -> Void

    var body: some View {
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

            Button(action: onCompact) {
                Label("Compact Database", systemImage: "arrow.down.right.and.arrow.up.left")
            }
            .disabled(storageBusy)
        }
    }
}
