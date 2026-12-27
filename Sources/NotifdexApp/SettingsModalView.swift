#if os(macOS)
import NotifdexArchive
import NotifdexConnectors
import NotifdexCore
import SwiftUI

@MainActor
struct SettingsModalView: View {
    @ObservedObject var model: AppModel
    let geometry: UtilityModalGeometry
    let showsActivityDot: Bool
    let onDismiss: () -> Void

    @Environment(\.notifdexAppearanceConfig) private var appearanceConfig
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var dark: Bool { colorScheme == .dark }

    private var tokens: ThemeTokens {
        ThemeTokens(theme: appearanceConfig.colorTheme, dark: dark)
    }

    var body: some View {
        Group {
            if let sidebarWidth = geometry.sidebarWidth {
                twoColumnLayout(sidebarWidth: CGFloat(sidebarWidth))
            } else {
                compactPinnedLayout
            }
        }
        .onAppear {
            model.refreshLoginState()
            model.refreshSyncState()
            model.refreshStorageUsage()
            model.refreshAgentAccess()
            model.refreshArchiveAccounts()
            model.refreshLocalCollectorsStatus()
        }
    }

    private func twoColumnLayout(sidebarWidth: CGFloat) -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 7) {
                    Image(systemName: UtilityModalKind.settings.symbol)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(tokens.accent)
                    Text("Settings")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                        .tracking(0.5)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.top, 15)
                .padding(.bottom, 10)

                VStack(alignment: .leading, spacing: 2) {
                    ForEach(SettingsModalTab.allCases) { tab in
                        sidebarTabButton(tab)
                    }
                }
                .padding(.horizontal, 8)

                Spacer(minLength: 0)
            }
            .frame(width: sidebarWidth)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .background(sidebarBackground)

            Rectangle()
                .fill(tokens.hairline)
                .frame(width: 0.5)

            VStack(alignment: .leading, spacing: 0) {
                paneHeader(title: model.settingsTab.paneTitle)

                Rectangle()
                    .fill(tokens.hairline)
                    .frame(height: 0.5)

                scrollablePaneBody
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var compactPinnedLayout: some View {
        VStack(alignment: .leading, spacing: 0) {
            paneHeader(title: model.settingsTab.paneTitle)

            compactTabStrip
                .padding(.horizontal, 14)
                .padding(.bottom, 10)

            Rectangle()
                .fill(tokens.hairline)
                .frame(height: 0.5)

            scrollablePaneBody
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var sidebarBackground: Color {
        if reduceTransparency || contrast == .increased {
            return tokens.subtleFill
        }
        return dark ? Color.black.opacity(0.16) : Color.black.opacity(0.03)
    }

    private func paneHeader(title: String) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Text(title)
                .font(.system(size: 16, weight: .regular, design: .serif))
                .foregroundStyle(.primary)
                .lineLimit(1)

            Spacer(minLength: 8)

            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background {
                        Circle()
                            .fill(tokens.subtleFill)
                            .overlay {
                                Circle().strokeBorder(tokens.hairline, lineWidth: 0.5)
                            }
                    }
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close Settings")
            .help("Close Settings (Esc)")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private func sidebarTabButton(_ tab: SettingsModalTab) -> some View {
        let selected = model.settingsTab == tab
        return Button {
            model.selectSettingsTab(tab)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: tab.symbol)
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? tokens.accent : Color.secondary)
                    .frame(width: 16, alignment: .center)
                Text(tab.title)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
                Spacer(minLength: 4)
                if tab == .recovery && showsActivityDot {
                    Circle()
                        .fill(tokens.accent)
                        .frame(width: 6, height: 6)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(tokens.selectionFill)
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(tokens.hairline, lineWidth: 0.5)
                        }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var compactTabStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(SettingsModalTab.allCases) { tab in
                    let selected = model.settingsTab == tab
                    Button {
                        model.selectSettingsTab(tab)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: tab.symbol)
                                .font(.system(size: 11, weight: selected ? .semibold : .regular))
                            Text(tab.title)
                                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                        }
                        .foregroundStyle(selected ? Color.primary : Color.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(tokens.selectionFill)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    private var scrollablePaneBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                switch model.settingsTab {
                case .recovery:
                    recoveryTab
                case .sync:
                    syncTab
                case .accounts:
                    MacConnectedAccountsView(
                        accounts: model.archiveAccounts.filter {
                            ArchiveHandleNormalizer.normalize($0.providerID) == "github"
                        },
                        syncingAccountIDs: model.syncingArchiveAccountIDs,
                        isMCPArchiveAccessEnabled: { model.isMCPArchiveAccessEnabled(forProvider: $0) },
                        onSetMCPArchiveAccess: { model.setMCPArchiveAccess($1, forProvider: $0) },
                        onSetNativeReplyEnabled: { accountID, enabled in
                            try await model.setArchiveNativeReplyEnabled(enabled, accountID: accountID)
                        },
                        onConnectGitHubPAT: { pat in
                            try await model.connectGitHubArchiveAccount(pat: pat)
                        },
                        onStartGitHubDeviceAuth: { clientID in
                            try await model.startGitHubArchiveDeviceAuth(clientID: clientID)
                        },
                        onCompleteGitHubDeviceAuth: { clientID, response in
                            try await model.completeGitHubArchiveDeviceAuth(clientID: clientID, response: response)
                        },
                        onSyncAccount: { accountID in
                            try await model.syncArchiveAccount(accountID: accountID)
                        },
                        onDisconnectAccount: { accountID in
                            try await model.disconnectArchiveAccount(accountID: accountID)
                        },
                        onRefreshAccounts: {
                            await model.refreshArchiveAccountsAsync()
                        }
                    )
                    MacLinearAccountSection(
                        accounts: model.archiveAccounts.filter {
                            ArchiveHandleNormalizer.normalize($0.providerID) == LinearConnector.providerIdentifier
                        },
                        syncingAccountIDs: model.syncingArchiveAccountIDs,
                        isMCPArchiveAccessEnabled: { model.isMCPArchiveAccessEnabled(forProvider: $0) },
                        onSetMCPArchiveAccess: { model.setMCPArchiveAccess($1, forProvider: $0) },
                        onConnectLinearAPIKey: { apiKey in
                            try await model.connectLinearArchiveAccount(apiKey: apiKey)
                        },
                        onSyncAccount: { accountID in
                            try await model.syncArchiveAccount(accountID: accountID)
                        },
                        onDisconnectAccount: { accountID in
                            try await model.disconnectArchiveAccount(accountID: accountID)
                        },
                        onRefreshAccounts: {
                            await model.refreshArchiveAccountsAsync()
                        }
                    )
                    MacLocalCollectorsSection(
                        sources: model.localCollectorSources,
                        hasFullDiskAccess: model.localCollectorsHasFullDiskAccess,
                        syncingProviderIDs: model.syncingLocalCollectorIDs,
                        isMCPArchiveAccessEnabled: { model.isMCPArchiveAccessEnabled(forProvider: $0) },
                        onSetSourceEnabled: { providerID, enabled in
                            try await model.setLocalCollectorEnabled(enabled, providerID: providerID)
                        },
                        onSyncSource: { providerID in
                            try await model.syncLocalCollector(providerID: providerID)
                        },
                        onSetMCPArchiveAccess: { model.setMCPArchiveAccess($1, forProvider: $0) },
                        onOpenFullDiskAccessSettings: {
                            model.requestOpenFullDiskAccessSettings()
                        },
                        onRefresh: {
                            await model.refreshLocalCollectorsStatusAsync()
                            await model.refreshArchiveAccountsAsync()
                        }
                    )
                    MacExportImportView(
                        isMCPArchiveAccessEnabled: { model.isMCPArchiveAccessEnabled(forProvider: $0) },
                        onSetMCPArchiveAccess: { model.setMCPArchiveAccess($1, forProvider: $0) },
                        onImportExportFile: { url, ownerHandleHint in
                            try await model.importOfficialArchiveExport(url: url, ownerHandleHint: ownerHandleHint)
                        },
                        onRefresh: {
                            await model.refreshArchiveAccountsAsync()
                        }
                    )
                    MacWritingStyleSection(
                        scopeKey: WritingStyleProfile.globalScopeKey,
                        title: "Global Writing Style Notes",
                        subtitle: "Stored locally in archive.sqlite to guide on-device reply drafts. Per-person notes override these defaults.",
                        loadProfile: { [weak model] scopeKey in
                            guard let model else { return nil }
                            return try await model.loadWritingStyleProfile(scopeKey: scopeKey)
                        },
                        saveProfile: { [weak model] scopeKey, notes in
                            guard let model else {
                                throw ArchiveDatabaseError.databaseClosed
                            }
                            return try await model.saveWritingStyleProfile(scopeKey: scopeKey, styleNotes: notes)
                        },
                        deleteProfile: { [weak model] scopeKey in
                            guard let model else { return }
                            try await model.deleteWritingStyleProfile(scopeKey: scopeKey)
                        }
                    )
                case .storage:
                    StorageManagementView(model: model)
                case .agents:
                    LocalAgentAccessView(model: model)
                case .appearance:
                    AppearanceStudioView(
                        appearance: model.appearance,
                        dataDirectory: model.worker.directory
                    )
                case .shortcuts:
                    KeyboardShortcutsReferenceList(compact: true)
                case .general:
                    generalTab
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
    }

    private var recoveryTab: some View {
        let summary = model.recoveryPresentation
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(toneColor(summary.tone))
                            .frame(width: 7, height: 7)
                        Text(summary.headline)
                            .font(.system(size: 15, weight: .regular, design: .serif))
                    }
                    Text(summary.detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    Button(model.state.recovering ? "Checking…" : summary.actionTitle) {
                        model.worker.recoverNow()
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                    .disabled(!model.recoveryEnabled)

                    if summary.suggestsAccessibilitySettings {
                        Button("Open Accessibility Settings") {
                            model.permission()
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                    }

                    Spacer(minLength: 0)
                }
            }
            .padding(14)
            .notifdexSurface(.card)

            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 8) {
                        Image(systemName: model.state.recoveryMode == .silentDatabase ? "checkmark.shield.fill" : "eye")
                            .font(.system(size: 13))
                            .foregroundStyle(model.state.recoveryMode == .silentDatabase ? Color(red: 0.34, green: 0.68, blue: 0.54) : tokens.accent)
                        Text(model.state.recoveryMode == .silentDatabase
                             ? "Silent Recovery active (Full Disk Access)"
                             : "Visual Recovery active (Accessibility only)")
                            .font(.callout.weight(.medium))
                        Spacer(minLength: 0)
                    }

                    if model.state.recoveryMode == .silentDatabase {
                        Text("Reads retained macOS notifications silently in the background—including rolled-up stacks—without opening Notification Center or interrupting your work.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("Works without Full Disk Access. Briefly opens Notification Center when scanning, and some rolled-up stacks may need a click. Opening Notification Center yourself also captures revealed alerts automatically.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)

                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Want invisible background recovery?")
                                    .font(.caption.weight(.semibold))
                                Text("Grant optional Full Disk Access to read missed alerts silently without opening Notification Center.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineSpacing(1.5)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 8)
                            Button("Full Disk Access") {
                                model.requestOpenFullDiskAccessSettings()
                            }
                            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                            .fixedSize()
                        }
                        .padding(11)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(tokens.subtleFill)
                        )
                    }

                    if model.privacyRuntimeStatus.fullDiskAccessGranted == true || model.state.recoveryMode == .silentDatabase {
                        Rectangle().fill(tokens.hairline).frame(height: 0.5).padding(.top, 4)
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Silent database recovery (usernoted)")
                                    .font(.callout)
                                Text("Pause reading macOS usernoted/db2/db without revoking Full Disk Access.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 8)
                            Toggle("Silent database recovery", isOn: Binding(
                                get: { model.state.settings?.silentDatabaseRecoveryEnabled ?? true },
                                set: { enabled in model.requestSilentDatabaseRecoveryChange(enabled) }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .disabled(!model.state.ready || model.saving)
                        }
                        .padding(.top, 4)
                    }
                }
                .padding(14)

                Rectangle().fill(tokens.hairline).frame(height: 0.5)

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.state.recoveryMode == .silentDatabase
                             ? "Automatic background recovery"
                             : "Automatic idle recovery")
                            .font(.callout)
                        Text(model.state.recoveryMode == .silentDatabase
                             ? "Check for missed alerts automatically after launch and wake."
                             : "Scan when idle after launch, wake, or enabling an app.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Toggle(model.state.recoveryMode == .silentDatabase
                           ? "Automatically check for missed alerts after launch and wake"
                           : "Automatically scan when idle after launch, wake, or enabling an app",
                           isOn: Binding(
                            get: { model.state.settings?.automaticRecovery ?? false },
                            set: { enabled in model.change { $0.automaticRecovery = enabled } }
                           ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .disabled(!model.state.ready || model.saving)
                }
                .padding(14)
            }
            .notifdexSurface(.card)

            DisclosureGroup("Diagnostics & technical details", isExpanded: $model.showingRecoveryDiagnostics) {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent("Last recovery output") {
                        Text(model.state.recoveryStatus)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                            .textSelection(.enabled)
                    }
                    if let blocker = model.state.recoveryBlocker {
                        LabeledContent("Blocker") {
                            Text(blocker)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.trailing)
                                .textSelection(.enabled)
                        }
                    }
                    if let saved = model.state.lastSavedAt {
                        LabeledContent("Last new capture this session") {
                            Text(saved.formatted(date: .abbreviated, time: .standard))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let issue = model.state.lastCaptureIssue {
                        LabeledContent("Last scan issue") {
                            Text(issue)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.trailing)
                                .textSelection(.enabled)
                        }
                    }
                    Text("Cleared, hidden, or undelivered alerts may be unavailable. A completed scan leaves upstream delivery coverage unknown.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineSpacing(1.5)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 10)
            }
            .font(.callout)
            .padding(14)
            .notifdexSurface(.card)
        }
    }

    private var syncTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Opt-in private CloudKit sync between macOS and Notifdex iOS. Alerts, read/flag/save states, hide rules, people, workspaces, and notes sync automatically; locally hidden Mac alert text and per-device capture/window settings stay local.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sync status")
                            .font(.callout)
                        Text(model.syncPaired ? (model.autoSyncEnabled ? "Paired · Auto-sync on" : "Paired · Manual only") : "Local-only")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 12)
                    if !model.syncPaired {
                        Button("Enable & Pair") {
                            model.requestEnableCloudKitSync()
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                    } else {
                        Button(model.syncBusy ? "Syncing…" : "Sync Now") {
                            model.syncNowWithCloudKit()
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                        .disabled(model.syncBusy)
                    }
                }
                .padding(14)

                if model.syncPaired {
                    Rectangle().fill(tokens.hairline).frame(height: 0.5)
                    Toggle("Automatic iCloud Sync", isOn: Binding(
                        get: { model.autoSyncEnabled },
                        set: { enabled in model.requestAutoSyncChange(enabled) }
                    ))
                    .toggleStyle(.switch)
                    .padding(14)

                    if let lastSyncedAt = model.lastSyncedAt {
                        Rectangle().fill(tokens.hairline).frame(height: 0.5)
                        LabeledContent("Last synced") {
                            Text(lastSyncedAt.formatted(date: .omitted, time: .standard))
                                .foregroundStyle(.secondary)
                        }
                        .padding(14)
                    }
                }
            }
            .notifdexSurface(.card)

            if let syncMessage = model.syncMessage {
                Text(syncMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let syncError = model.syncError {
                Text(syncError)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
            }
            if let health = model.forwardingHealth, health.status == .degraded {
                VStack(alignment: .leading, spacing: 4) {
                    Label(health.summary, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.orange)
                    if let hint = health.remediationHint {
                        Text(hint)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineSpacing(1.5)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(14)
                .notifdexSurface(.card)
            }

            if !model.syncDevices.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(model.syncDevices.enumerated()), id: \.element.id) { index, device in
                        if index > 0 {
                            Rectangle().fill(tokens.hairline).frame(height: 0.5)
                        }
                        HStack {
                            Text("\(device.displayName) (\(device.platform.displayLabel) · \(device.status.rawValue))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if device.status == .paired {
                                Button("Revoke") {
                                    model.revokeSyncDevice(device.deviceID)
                                }
                                .font(.caption)
                            }
                        }
                        .padding(14)
                    }
                }
                .notifdexSurface(.card)
            }
        }
    }

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Launch at login", isOn: Binding(
                        get: { model.loginEnabled },
                        set: { enabled in model.setLogin(enabled) }
                    ))
                    .toggleStyle(.switch)
                    .disabled(model.loginPending)
                    if model.loginPending {
                        Text("Updating login item…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(14)

                Rectangle().fill(tokens.hairline).frame(height: 0.5)

                LabeledContent("Local data folder") {
                    Button("Show in Finder") {
                        model.revealDataFolder()
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                }
                .padding(14)

                Rectangle().fill(tokens.hairline).frame(height: 0.5)

                LabeledContent("Saved source identity") {
                    Text(model.state.settings?.sourceID ?? "pending")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                .padding(14)
            }
            .notifdexSurface(.card)

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Software Updates")
                                .font(.callout.weight(.medium))
                            Text(model.currentAppVersionDisplay)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(tokens.subtleFill))
                        }
                        if let statusMsg = model.updateCheckStatusMessage {
                            Text(statusMsg)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else if let errorMsg = model.updateCheckError {
                            Text(errorMsg)
                                .font(.caption)
                                .foregroundStyle(.orange)
                        } else if let lastChecked = model.updateCheckCache.lastCheckedAt {
                            Text("Last checked \(lastChecked.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Checks GitHub Releases directly with zero telemetry.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer(minLength: 8)

                    Button(model.updateCheckInFlight ? "Checking…" : "Check for Updates…") {
                        model.checkForUpdatesManually()
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                    .disabled(model.updateCheckInFlight)
                }
                .padding(14)

                Rectangle().fill(tokens.hairline).frame(height: 0.5)

                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Automatically check for updates", isOn: Binding(
                        get: { model.automaticUpdateChecksEnabled },
                        set: { enabled in model.requestAutomaticUpdateChecksChange(enabled) }
                    ))
                    .toggleStyle(.switch)

                    Text("Sends an anonymous, ETag-cached HTTPS GET to GitHub's public /releases/latest API at most once every 24 hours. Off by default under Local Only.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineSpacing(1.5)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)

                if let release = model.latestAvailableUpdate {
                    Rectangle().fill(tokens.hairline).frame(height: 0.5)

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.system(size: 12.5))
                                .foregroundStyle(tokens.accent)
                            Text("Notifdex \(release.tagName) is available")
                                .font(.callout.weight(.medium))
                            Spacer(minLength: 0)
                        }

                        HStack(spacing: 8) {
                            Button(model.updateBrewCopied ? "Copied brew command" : "Copy brew upgrade") {
                                model.copyBrewUpgradeCommand()
                            }
                            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                            .help(UpdateChecker.brewUpgradeCommand)

                            Button("View Release") {
                                model.openLatestReleasePage()
                            }
                            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                        }

                        Text(UpdateChecker.brewUpgradeCommand)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    .padding(14)
                }
            }
            .notifdexSurface(.card)
        }
    }

    private func toneColor(_ tone: RecoveryStatusPresentation.Tone) -> Color {
        switch tone {
        case .neutral:
            return Color.secondary
        case .active:
            return tokens.accent
        case .positive:
            return Color(red: 0.34, green: 0.68, blue: 0.54)
        case .attention:
            return Color(red: 0.86, green: 0.54, blue: 0.22)
        }
    }
}
#endif
