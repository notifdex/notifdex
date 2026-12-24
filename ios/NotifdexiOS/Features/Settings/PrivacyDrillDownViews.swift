import NotifdexCore
import SwiftUI

// MARK: - Layer 2 Drill-Down: On-Device Capture & Storage

struct IOSPrivacyCaptureStorageView: View {
    let store: SettingsSyncStore
    var onOpenCapture: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    private var spec: PrivacyPolicySpec {
        store.privacyPolicySpec
    }

    private var status: PrivacyRuntimeStatus {
        store.privacyRuntimeStatus
    }

    var body: some View {
        List {
            Section {
                Toggle("Shortcuts Capture", isOn: Binding(
                    get: { !store.settings.paused },
                    set: { enabled in Task { await store.setPaused(!enabled) } }
                ))
                LabeledContent("Enabled Apps", value: "\(spec.capture.enabledAppLabels.count)")
                LabeledContent("Verified via Shortcuts", value: "\(store.settings.verifiedAppLabels.count)")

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
                LabeledContent("Database Size", value: store.databaseFileSizeDescription)
                LabeledContent("Stored Alerts", value: status.observationCount.formatted())
                LabeledContent("File Protection", value: "After First Unlock")

                NavigationLink {
                    StorageManagementScreen(store: store)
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

struct IOSPrivacyCloudWatchView: View {
    let store: SettingsSyncStore
    var onOpenSync: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    private var status: PrivacyRuntimeStatus {
        store.privacyRuntimeStatus
    }

    var body: some View {
        List {
            Section("Sync Status") {
                LabeledContent("Mode") {
                    Text(store.isSyncPaired
                         ? (store.autoSyncEnabled ? "Paired · Automatic" : "Paired · Manual")
                         : "Local Only")
                        .foregroundStyle(store.isSyncPaired ? NotifdexTheme.celadon : .secondary)
                }
                LabeledContent("iCloud Account", value: status.cloudKitAccountStatus.displayLabel)
                LabeledContent("Synced Hide Rules", value: "\(store.hideRules.count)")

                if !store.isSyncPaired {
                    Button {
                        store.requestEnableCloudKitSync()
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

            if !store.syncDevices.isEmpty {
                Section("Paired Devices") {
                    ForEach(store.syncDevices) { device in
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
                                    Task { await store.revokeSyncDevice(device.deviceID) }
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
                    Text(IOSPrivacyCopy.whatSyncsSummary)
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
                    Text(IOSPrivacyCopy.remoteSnapshotRetentionSummary)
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

struct IOSPrivacyTelemetryView: View {
    var body: some View {
        List {
            Section {
                LabeledContent(IOSPrivacyCopy.appTelemetryLabel) {
                    Text("None")
                        .fontWeight(.semibold)
                        .foregroundStyle(NotifdexTheme.celadon)
                }
            } footer: {
                Text("Notifdex includes zero analytics, crash-reporting, or advertising SDKs and operates zero developer servers.")
            }

            Section {
                LabeledContent(IOSPrivacyCopy.appleOSCrashDiagnosticsLabel, value: "iOS-Controlled")
            } footer: {
                Text("For App Store builds, sharing is opt-in under Settings → Privacy & Security → Analytics & Improvements → Share With App Developers (automatic for TestFlight beta builds). Apple delivers scrubbed crash stack traces—not notification contents or database files. Notifdex cannot override this OS setting. \(IOSPrivacyCopy.nonLegalAdviceDisclaimer)")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Telemetry & Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
    }
}
