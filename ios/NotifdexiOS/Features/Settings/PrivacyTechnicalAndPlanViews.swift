import NotifdexCore
import SwiftUI

enum IOSPrivacyCopy {
    static let nonLegalAdviceDisclaimer =
        "Informational overview only — not legal advice. Your obligations depend on your use case and the external services you connect."
    static let appTelemetryLabel = "Notifdex App Telemetry"
    static let appleOSCrashDiagnosticsLabel = "Apple OS Crash & Hang Diagnostics"
    static let whatSyncsSummary =
        "When paired, Notifdex syncs non-hidden alerts, read/flag/save/follow-up states, people, handles, notes, workspaces, templates, Hide Rules (including their filter text), and opaque hide markers through your Private Apple iCloud container. Hidden alert text stays strictly local."
    static let remoteSnapshotRetentionSummary =
        "Standard Apple CloudKit Private DB encryption applies (Apple manages keys unless you enabled Apple Advanced Data Protection). Revoking a device or clearing local storage stops future sync on this device without automatically deleting previously uploaded remote iCloud snapshots."
}
import UIKit

// MARK: - Layer 3 Drill-Down: Technical Details & Policy Export

struct IOSPrivacyTechnicalView: View {
    let store: SettingsSyncStore
    @State private var showingJSONExportSheet = false
    @State private var exportedJSON: String = ""
    @State private var exportError: String? = nil

    private var status: PrivacyRuntimeStatus {
        store.privacyRuntimeStatus
    }

    var body: some View {
        List {
            Section("Runtime Probes") {
                LabeledContent("Last Checked") {
                    if let probedAt = store.privacyProbedAt {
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
                    if let pruned = store.localPrunedBefore {
                        Text(Date(timeIntervalSince1970: pruned).formatted(date: .abbreviated, time: .shortened))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("None set")
                            .foregroundStyle(.secondary)
                    }
                }

                Button {
                    store.refreshPrivacyRuntimeStatus()
                } label: {
                    HStack {
                        Label("Re-check Now", systemImage: "arrow.clockwise")
                        if store.isProbingPrivacyStatus {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(store.isProbingPrivacyStatus)
            }

            Section {
                LabeledContent("Policy SHA-256") {
                    Text(String(store.privacyPolicyDigest.prefix(16)))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }

                Button {
                    do {
                        exportedJSON = try store.exportIOSPrivacyPolicyJSON()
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
            store.refreshPrivacyRuntimeStatus()
        }
        .sheet(isPresented: $showingJSONExportSheet) {
            IOSPolicyJSONExportSheet(
                jsonText: exportedJSON,
                onCopied: { store.onToast?("Copied iOS privacy policy JSON.") }
            )
        }
    }
}

// MARK: - Shared Native Plan/Diff Confirmation Sheet Content

struct PrivacyChangePlanSheetContent: View {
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
