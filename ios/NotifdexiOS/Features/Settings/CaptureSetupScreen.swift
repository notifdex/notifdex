import NotifdexCore
import SwiftUI

struct CaptureSetupScreen: View {
    private static let topAnchorID = "capture-setup-top-anchor"

    let store: SettingsSyncStore
    var embedded: Bool = false
    var scrollToTopToken: Int = 0
    let onInstallShortcut: (Bool) -> Void
    let onWatchWalkthrough: (Bool) -> Void
    let onOpenShortcuts: () -> Void

    @State private var showingGuideSheet = false
    @State private var showingAddAppAlert = false
    @State private var customAppName = ""
    @State private var appPendingRemoval: CaptureAppConfig?
    @State private var pendingAppHistoryClear: AppStorageCleanupPreview?
    @State private var confirmingResetDefaults = false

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
        ScrollViewReader { proxy in
            List {
                shortcutsHeaderSection
                skippedSuggestionsSection
                configuredAppsSection

                if let error = store.errorMessage {
                    Section {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(NotifdexTheme.vermilion)
                    }
                }
            }
            .onChange(of: scrollToTopToken) { _, _ in
                withAnimation(.snappy(duration: 0.24)) {
                    proxy.scrollTo(Self.topAnchorID, anchor: .top)
                }
            }
        }
        .sheet(isPresented: $showingGuideSheet) {
            ShortcutsGuideSheet(
                onInstallShortcut: { onInstallShortcut(true) },
                onWatchWalkthrough: { onWatchWalkthrough(true) },
                onOpenShortcuts: onOpenShortcuts
            )
        }
        .alert("Add Custom App", isPresented: $showingAddAppAlert) {
            TextField("Exact App Name (e.g. Telegram)", text: $customAppName)
            Button("Add") {
                let name = customAppName
                Task { await store.addCustomApp(name: name) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Match the App label exposed by your iOS 27 / iPadOS 27 Shortcuts Notification automation.")
        }
        .confirmationDialog(
            appPendingRemoval.map { "Remove \($0.name) from Capture?" } ?? "Remove custom app?",
            isPresented: Binding(
                get: { appPendingRemoval != nil },
                set: { if !$0 { appPendingRemoval = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let app = appPendingRemoval {
                Button("Remove \(app.name)", role: .destructive) {
                    appPendingRemoval = nil
                    Task { await store.removeCustomApp(app) }
                }
            }
            Button("Cancel", role: .cancel) { appPendingRemoval = nil }
        } message: {
            if let app = appPendingRemoval {
                Text("This device only: removes \(app.name) from your Capture list. Any alerts already captured from \(app.name) remain in your Inbox unless you clear them separately.")
            }
        }
        .confirmationDialog(
            pendingAppHistoryClear.map { "Clear alerts from \($0.appLabel)?" } ?? "Clear app alerts?",
            isPresented: Binding(
                get: { pendingAppHistoryClear != nil },
                set: { if !$0 { pendingAppHistoryClear = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let preview = pendingAppHistoryClear {
                if preview.removableObservationCount > 0 {
                    Button(
                        preview.protectedObservationCount > 0
                            ? "Clear \(preview.removableObservationCount) Alerts (Keep \(preview.protectedObservationCount) Protected)"
                            : "Clear \(preview.removableObservationCount) Alerts",
                        role: .destructive
                    ) {
                        let target = preview
                        pendingAppHistoryClear = nil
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
                        pendingAppHistoryClear = nil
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
            Button("Cancel", role: .cancel) { pendingAppHistoryClear = nil }
        } message: {
            if let preview = pendingAppHistoryClear {
                Text("This device only: removes stored \(preview.appLabel) alerts from this iPhone without affecting your paired Mac, People, Notes, or Hide Rules. Found \(preview.removableObservationCount) disposable and \(preview.protectedObservationCount) protected alert(s).")
            }
        }
        .confirmationDialog(
            "Reset Capture apps to defaults?",
            isPresented: $confirmingResetDefaults,
            titleVisibility: .visible
        ) {
            Button("Reset to Defaults", role: .destructive) {
                Task { await store.resetCaptureAppsToDefaults() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This device only: restores Mail, Messages, and Phone enabled, removes other apps, and clears dismissed skipped-app suggestions. No captured notifications will be deleted.")
        }
    }

    private var shortcutsHeaderSection: some View {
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
                        get: { !store.settings.paused },
                        set: { enabled in Task { await store.setPaused(!enabled) } }
                    ))
                    .labelsHidden()
                }

                Text("Requires iOS 27 / iPadOS 27 or later (Apple's Shortcuts Notification trigger requires OS 27+). Install Notifdex's pre-wired shortcut in one tap, then toggle apps below anytime without re-editing Shortcuts.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                CaptureShortcutActionButtons(
                    onInstallShortcut: { onInstallShortcut(false) },
                    onWatchWalkthrough: { onWatchWalkthrough(false) },
                    onOpenShortcuts: onOpenShortcuts,
                    onShowGuide: { showingGuideSheet = true }
                )

                VStack(alignment: .leading, spacing: 6) {
                    Text("After adding the shortcut:")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    postImportChecklistRow(1, "Toggle the imported automation ON in Shortcuts.")
                    postImportChecklistRow(2, "Tap the Notification trigger and select apps to capture.")
                    postImportChecklistRow(3, "Set Automation: ON, Notify: OFF, and enable Allow Running When Locked under ⓘ → Privacy (tap Always Allow on first capture if prompted).")
                }
                .padding(.top, 4)
            }
            .padding(.vertical, 6)
            .id(Self.topAnchorID)
        }
    }

    @ViewBuilder
    private var skippedSuggestionsSection: some View {
        if !store.skippedAppSuggestions.isEmpty {
            Section {
                ForEach(store.skippedAppSuggestions) { suggestion in
                    SkippedAppSuggestionRow(
                        suggestion: suggestion,
                        onEnable: { Task { await store.enableSkippedApp(suggestion) } },
                        onDismiss: { Task { await store.dismissSkippedApp(suggestion) } }
                    )
                }
            } header: {
                Text("Skipped from Shortcuts")
            } footer: {
                Text("Apple Shortcuts forwarded alerts from these apps, but capture is turned off for them in Notifdex.")
            }
        }
    }

    private var configuredAppsSection: some View {
        Section {
            ForEach(store.settings.apps) { app in
                let capturedCount = store.capturedCount(for: app)
                CaptureAppRow(
                    app: app,
                    status: store.automationStatus(for: app),
                    onToggle: { Task { await store.toggleApp(id: app.id) } }
                )
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if !app.isBuiltIn {
                        Button(role: .destructive) { appPendingRemoval = app } label: {
                            Label("Remove", systemImage: "trash")
                        }
                    }
                    if capturedCount > 0 {
                        Button {
                            let labels = Array(Set([app.name] + app.labels))
                            store.prepareAppCleanupPreview(appLabel: app.name, appLabels: labels) { preview in
                                pendingAppHistoryClear = preview
                            }
                        } label: {
                            Label("Clear Alerts", systemImage: "tray.and.arrow.up")
                        }
                        .tint(NotifdexTheme.sienna)
                    }
                }
                .contextMenu {
                    if capturedCount > 0 {
                        Button(role: .destructive) {
                            let labels = Array(Set([app.name] + app.labels))
                            store.prepareAppCleanupPreview(appLabel: app.name, appLabels: labels) { preview in
                                pendingAppHistoryClear = preview
                            }
                        } label: {
                            Label("Clear Alerts from \(app.name)…", systemImage: "trash")
                        }
                    }
                    if !app.isBuiltIn {
                        Button(role: .destructive) { appPendingRemoval = app } label: {
                            Label("Remove Custom App", systemImage: "minus.circle")
                        }
                    }
                }
            }

            Button {
                customAppName = ""
                showingAddAppAlert = true
            } label: {
                Label("Add Custom App", systemImage: "plus.circle.fill")
            }

            Button { confirmingResetDefaults = true } label: {
                Label("Reset Capture Apps to Defaults", systemImage: "arrow.counterclockwise")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Apps in Notifdex")
        } footer: {
            Text("A toggle only controls whether Notifdex stores alerts it receives. Swipe left or long-press an app to clear its alerts or remove custom apps.")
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
