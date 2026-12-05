import SwiftUI

struct CaptureSetupView: View {
    @ObservedObject var viewModel: AppViewModel
    var embedded: Bool = false
    @State private var showingGuideSheet = false
    @State private var showingAddAppAlert = false
    @State private var customAppName = ""

    var body: some View {
        Group {
            if embedded {
                contentList
            } else {
                NavigationStack {
                    contentList
                        .navigationTitle("Capture")
                }
            }
        }
    }

    private var contentList: some View {
        List {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Image(systemName: "bolt.badge.automatic.fill")
                                .font(.title3)
                                .foregroundStyle(NotifdexTheme.prussian)
                            Text("iOS 27 Shortcuts Capture")
                                .font(.headline)
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { !viewModel.settings.paused },
                                set: { viewModel.setPaused(!$0) }
                            ))
                            .labelsHidden()
                        }

                        Text("Requires iOS 27 / iPadOS 27 or later (Apple's Shortcuts Notification trigger requires OS 27+). Install Notifdex's pre-wired shortcut in one tap, then toggle apps below anytime without re-editing Shortcuts.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        VStack(spacing: 8) {
                            Button {
                                viewModel.openShortcutInstallLink()
                            } label: {
                                Label("Add Notifdex Shortcut", systemImage: "plus.app.fill")
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)

                            Button {
                                viewModel.openShortcutsAutomations()
                            } label: {
                                Label("Open Shortcuts", systemImage: "arrow.up.forward.app.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)

                            Button {
                                showingGuideSheet = true
                            } label: {
                                Label("Setup Guide", systemImage: "list.number")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                        }
                        .labelStyle(.titleAndIcon)
                        .padding(.top, 4)

                        VStack(alignment: .leading, spacing: 6) {
                            Text("After adding the shortcut:")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            postImportChecklistRow(1, "Toggle the imported automation ON in Shortcuts.")
                            postImportChecklistRow(2, "Tap the Notification trigger and select apps to capture.")
                            postImportChecklistRow(3, "Confirm Confirm Before Run is off and Allow Running When Locked is enabled under ⓘ → Privacy (tap Always Allow on first capture if prompted).")
                        }
                        .padding(.top, 4)
                    }
                    .padding(.vertical, 6)
                }

                if !viewModel.skippedAppSuggestions.isEmpty {
                    Section {
                        ForEach(viewModel.skippedAppSuggestions) { suggestion in
                            SkippedAppSuggestionRow(
                                suggestion: suggestion,
                                onEnable: { viewModel.enableSkippedApp(suggestion) },
                                onDismiss: { viewModel.dismissSkippedApp(suggestion) }
                            )
                        }
                    } header: {
                        Text("Skipped from Shortcuts")
                    } footer: {
                        Text("Apple Shortcuts forwarded alerts from these apps, but capture is turned off for them in Notifdex.")
                    }
                }

                Section {
                    ForEach(viewModel.settings.apps) { app in
                        CaptureAppRow(
                            app: app,
                            status: viewModel.automationStatus(for: app),
                            onToggle: { viewModel.toggleApp(id: app.id) }
                        )
                    }

                    Button {
                        customAppName = ""
                        showingAddAppAlert = true
                    } label: {
                        Label("Add Custom App", systemImage: "plus.circle.fill")
                    }
                } header: {
                    Text("Apps in Notifdex")
                } footer: {
                    Text("A toggle only controls whether Notifdex stores alerts it receives. \"Selected · Awaiting Shortcut\" means the app is enabled here, but no Shortcuts automation has delivered a notification for it yet.")
                }

                if let error = viewModel.errorMessage {
                    Section {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(NotifdexTheme.vermilion)
                    }
                }
            }
            .sheet(isPresented: $showingGuideSheet) {
                ShortcutsGuideSheet(
                    onInstallShortcut: { viewModel.openShortcutInstallLink(afterSheetDismissal: true) },
                    onOpenShortcuts: { viewModel.openShortcutsAutomations() }
                )
            }
            .alert("Add Custom App", isPresented: $showingAddAppAlert) {
                TextField("Exact App Name (e.g. Telegram)", text: $customAppName)
                Button("Add") {
                    viewModel.addCustomApp(name: customAppName)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Match the App label exposed by your iOS 27 / iPadOS 27 Shortcuts Notification automation.")
            }
    }

    private func postImportChecklistRow(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(number).")
                .font(.caption.weight(.semibold))
                .foregroundStyle(NotifdexTheme.prussian)
                .frame(width: 14, alignment: .leading)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

private struct SkippedAppSuggestionRow: View {
    let suggestion: SkippedAppSuggestion
    let onEnable: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(NotifdexTheme.color(for: suggestion.appLabel).opacity(0.14))
                        .frame(width: 30, height: 30)
                    Image(systemName: NotifdexTheme.symbol(for: suggestion.appLabel))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(NotifdexTheme.color(for: suggestion.appLabel))
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Shortcuts sent alerts from \(suggestion.appLabel)")
                        .font(.subheadline.weight(.medium))
                    Text(suggestion.skippedCount == 1 ? "1 alert skipped · Enable capture?" : "\(suggestion.skippedCount) alerts skipped · Enable capture?")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                Button(suggestion.isConfiguredInCatalog ? "Enable" : "Add & Enable") {
                    onEnable()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button("Dismiss") {
                    onDismiss()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct CaptureAppRow: View {
    let app: CaptureAppConfig
    let status: AppAutomationStatus
    let onToggle: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(NotifdexTheme.color(for: app.name).opacity(0.14))
                    .frame(width: 34, height: 34)
                Image(systemName: NotifdexTheme.symbol(for: app.name))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(NotifdexTheme.color(for: app.name))
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(app.name)
                    .font(.body.weight(.medium))
                statusLine
            }

            Spacer()

            Toggle("", isOn: Binding(get: { app.enabled }, set: { _ in onToggle() }))
                .labelsHidden()
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var statusLine: some View {
        switch status {
        case .active(let lastCapturedAt, let count):
            HStack(spacing: 4) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(NotifdexTheme.celadon)
                if lastCapturedAt > 0 {
                    Text("Active via Shortcuts · \(count) saved")
                } else {
                    Text("Active via Shortcuts")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

        case .awaitingShortcut:
            HStack(spacing: 4) {
                Image(systemName: "clock.badge.questionmark")
                    .foregroundStyle(NotifdexTheme.sienna)
                Text("Selected · Awaiting Shortcut")
            }
            .font(.caption)
            .foregroundStyle(.secondary)

        case .paused(let count):
            HStack(spacing: 4) {
                Image(systemName: "pause.circle")
                    .foregroundStyle(.secondary)
                Text(count > 0 ? "Paused in Notifdex · \(count) saved" : "Paused in Notifdex")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

private struct ShortcutsGuideSheet: View {
    let onInstallShortcut: () -> Void
    let onOpenShortcuts: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var showManualSetup = false

    var body: some View {
        NavigationStack {
            List {
                Section("1-Tap Shortcut Install (Recommended)") {
                    Button {
                        dismiss()
                        onInstallShortcut()
                    } label: {
                        Label("Add Notifdex Shortcut", systemImage: "plus.app.fill")
                            .labelStyle(.titleAndIcon)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)

                    stepRow(1, "Toggle the imported automation ON in Shortcuts (shared automations arrive disabled by default).")
                    stepRow(2, "Tap the Notification trigger and select the apps you want to capture.")
                    stepRow(3, "Confirm Confirm Before Run is off and Allow Running When Locked is enabled under ⓘ → Privacy (tap Always Allow on first capture if prompted).")
                }

                Section {
                    DisclosureGroup("Manual Setup (Fallback)", isExpanded: $showManualSetup) {
                        stepRow(1, "Open Apple Shortcuts and tap the Automation tab.")
                        stepRow(2, "Tap + → choose Notification.")
                        stepRow(3, "Select all apps you want to track (e.g. Mail, Messages, Gmail, Slack, X), leave text filters empty, and choose Run Immediately.")
                        stepRow(4, "Tap Next → New Blank Automation → search for Notifdex → Capture Notification.")
                        stepRow(5, "Map the Notification variable into the 4 fields on that single action: App → App, Title → Title, Subtitle → Subtitle, Body → Body.")
                        stepRow(6, "Tap Done. Send a test alert — the app row in Notifdex will switch to Active via Shortcuts.")
                    }
                }

                Section("Known iOS Limitations") {
                    Text("• Requires iOS 27 / iPadOS 27 or later for Apple's Shortcuts Notification automation trigger.")
                    Text("• Notifdex cannot silently create or toggle Apple Shortcuts automations on your behalf.")
                    Text("• Capture is forward-only: it records alerts as they arrive, not older Notification Center history.")
                    Text("• If iOS Show Previews is set to Never or When Unlocked, lock-screen triggers may omit the message body.")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)

                Section {
                    Button {
                        dismiss()
                        onOpenShortcuts()
                    } label: {
                        Label("Open Apple Shortcuts", systemImage: "arrow.up.forward.app.fill")
                            .labelStyle(.titleAndIcon)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .navigationTitle("Shortcuts Setup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func stepRow(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(number)")
                .font(.caption.weight(.bold))
                .frame(width: 22, height: 22)
                .background(Circle().fill(NotifdexTheme.prussian.opacity(0.16)))
                .foregroundStyle(NotifdexTheme.prussian)
            Text(text)
                .font(.subheadline)
        }
        .padding(.vertical, 2)
    }
}
