#if os(macOS)
import AppKit
import NotifdexArchive
import NotifdexConnectors
import NotifdexCore
import SwiftUI

/// Observable form state for `MacConnectedAccountsView` (avoids `@State` per `test_macos_build_contract.py`).
@MainActor
final class MacConnectedAccountsFormState: ObservableObject {
    enum AuthTab: String, CaseIterable, Identifiable {
        case pat = "Personal Access Token"
        case deviceFlow = "OAuth Device Flow"
        var id: String { rawValue }
    }

    @Published var authTab: AuthTab = .pat
    @Published var patDraft = ""
    @Published var clientIDDraft = ""
    @Published var isSubmittingAuth = false
    @Published var activeDeviceCode: GitHubDeviceCodeResponse?
    @Published var isPollingDeviceAuth = false
    @Published var localSyncingIDs: Set<String> = []
    @Published var updatingNativeReplyIDs: Set<String> = []
    @Published var inlineErrorCode: ConnectorErrorCode?
    @Published var statusNotice: String?
    @Published var pendingDisconnectAccount: ConnectorAccount?

    var deviceAuthTask: Task<Void, Never>?

    func cancelDeviceAuth() {
        deviceAuthTask?.cancel()
        deviceAuthTask = nil
        isSubmittingAuth = false
        isPollingDeviceAuth = false
        activeDeviceCode = nil
    }
}

/// Settings view for macOS managing local-only Archive Plane connectors (Phase 1: GitHub).
///
/// Security & privacy invariants:
/// - PAT input uses `SecureField`, is cleared immediately on save, and is never displayed back.
/// - Status badges and inline error text map strictly from non-PII `ConnectorErrorCode`.
/// - Per-connector "Allow Local MCP Archive Access" defaults OFF and is independent of notification allowlists (#334).
@MainActor
struct MacConnectedAccountsView: View {
    let accounts: [ConnectorAccount]
    let syncingAccountIDs: Set<String>
    let defaultGitHubClientID: String
    let isMCPArchiveAccessEnabled: (String) -> Bool
    let onSetMCPArchiveAccess: (String, Bool) -> Void
    let onSetNativeReplyEnabled: (@Sendable (String, Bool) async throws -> ConnectorAccount)?
    let onConnectGitHubPAT: @Sendable (String) async throws -> ConnectorAccount
    let onStartGitHubDeviceAuth: @Sendable (String) async throws -> GitHubDeviceCodeResponse
    let onCompleteGitHubDeviceAuth: @Sendable (String, GitHubDeviceCodeResponse) async throws -> ConnectorAccount
    let onSyncAccount: @Sendable (String) async throws -> Void
    let onDisconnectAccount: @Sendable (String) async throws -> Void
    let onRefreshAccounts: (@MainActor () async -> Void)?

    @StateObject private var formState = MacConnectedAccountsFormState()

    @Environment(\.notifdexAppearanceConfig) private var appearanceConfig
    @Environment(\.colorScheme) private var colorScheme

    init(
        accounts: [ConnectorAccount],
        syncingAccountIDs: Set<String> = [],
        defaultGitHubClientID: String = "",
        isMCPArchiveAccessEnabled: @escaping (String) -> Bool = { _ in false },
        onSetMCPArchiveAccess: @escaping (String, Bool) -> Void = { _, _ in },
        onSetNativeReplyEnabled: (@Sendable (String, Bool) async throws -> ConnectorAccount)? = nil,
        onConnectGitHubPAT: @escaping @Sendable (String) async throws -> ConnectorAccount,
        onStartGitHubDeviceAuth: @escaping @Sendable (String) async throws -> GitHubDeviceCodeResponse,
        onCompleteGitHubDeviceAuth: @escaping @Sendable (String, GitHubDeviceCodeResponse) async throws -> ConnectorAccount,
        onSyncAccount: @escaping @Sendable (String) async throws -> Void,
        onDisconnectAccount: @escaping @Sendable (String) async throws -> Void,
        onRefreshAccounts: (@MainActor () async -> Void)? = nil
    ) {
        self.accounts = accounts
        self.syncingAccountIDs = syncingAccountIDs
        self.defaultGitHubClientID = defaultGitHubClientID
        self.isMCPArchiveAccessEnabled = isMCPArchiveAccessEnabled
        self.onSetMCPArchiveAccess = onSetMCPArchiveAccess
        self.onSetNativeReplyEnabled = onSetNativeReplyEnabled
        self.onConnectGitHubPAT = onConnectGitHubPAT
        self.onStartGitHubDeviceAuth = onStartGitHubDeviceAuth
        self.onCompleteGitHubDeviceAuth = onCompleteGitHubDeviceAuth
        self.onSyncAccount = onSyncAccount
        self.onDisconnectAccount = onDisconnectAccount
        self.onRefreshAccounts = onRefreshAccounts
    }

    private var tokens: ThemeTokens {
        ThemeTokens(theme: appearanceConfig.colorTheme, dark: colorScheme == .dark)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Connect read-only official history sources to expand notifications into full 2-way threads locally. Tokens are stored only in this Mac's Keychain and never sync to iCloud.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)

            connectedAccountsCard
            connectGitHubCard

            if let notice = formState.statusNotice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let errorCode = formState.inlineErrorCode {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(nonPIIErrorMessage(for: errorCode))
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onAppear {
            if formState.clientIDDraft.isEmpty && !defaultGitHubClientID.isEmpty {
                formState.clientIDDraft = defaultGitHubClientID
            }
        }
        .onDisappear {
            formState.patDraft = ""
            formState.cancelDeviceAuth()
        }
        .alert(
            "Disconnect \(formState.pendingDisconnectAccount?.accountHandle ?? "account")?",
            isPresented: Binding(
                get: { formState.pendingDisconnectAccount != nil },
                set: { presented in
                    if !presented { formState.pendingDisconnectAccount = nil }
                }
            )
        ) {
            if let target = formState.pendingDisconnectAccount {
                Button("Disconnect", role: .destructive) {
                    formState.pendingDisconnectAccount = nil
                    Task { await disconnect(target) }
                }
            }
            Button("Cancel", role: .cancel) {
                formState.pendingDisconnectAccount = nil
            }
        } message: {
            Text("Deletes the Keychain credential and removes locally archived conversations for this connector. Captured notifications, People, and Notes are untouched.")
        }
    }

    // MARK: - Connected Accounts List

    private var connectedAccountsCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            if accounts.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "link.badge.plus")
                        .foregroundStyle(.secondary)
                    Text("No accounts connected yet.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(14)
            } else {
                ForEach(Array(accounts.enumerated()), id: \.element.accountID) { index, account in
                    if index > 0 {
                        Divider()
                            .overlay(tokens.hairline)
                    }
                    accountRow(account)
                        .padding(14)
                }
            }
        }
        .notifdexSurface(.card)
    }

    private func accountRow(_ account: ConnectorAccount) -> some View {
        let isSyncing = syncingAccountIDs.contains(account.accountID)
            || formState.localSyncingIDs.contains(account.accountID)
        let badge = statusBadge(for: account, isSyncing: isSyncing)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tokens.accent)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(tokens.accent.opacity(0.12)))

                VStack(alignment: .leading, spacing: 2) {
                    Text(account.accountHandle)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("\(providerDisplayName(account.providerID)) · \(lastSyncLabel(account.lastSyncAt))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                HStack(spacing: 5) {
                    if isSyncing {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(badge.label)
                        .font(.caption2.weight(.semibold))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(badge.tint.opacity(0.14)))
                .foregroundStyle(badge.tint)

                Button {
                    Task { await sync(account) }
                } label: {
                    Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                .controlSize(.small)
                .disabled(isSyncing)

                Button(role: .destructive) {
                    formState.pendingDisconnectAccount = account
                } label: {
                    Text("Disconnect")
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                .controlSize(.small)
                .disabled(isSyncing)
            }

            if account.providerID.lowercased() == "github" {
                let isUpdatingReply = formState.updatingNativeReplyIDs.contains(account.accountID)
                VStack(alignment: .leading, spacing: 3) {
                    Toggle(
                        "Enable In-App Replies",
                        isOn: Binding(
                            get: { account.enabledCapabilities.contains(.nativeReply) },
                            set: { enabled in
                                Task { await setNativeReply(enabled, for: account) }
                            }
                        )
                    )
                    .toggleStyle(.switch)
                    .font(.callout)
                    .disabled(isSyncing || isUpdatingReply || onSetNativeReplyEnabled == nil)

                    Text("Default off. Post GitHub comments directly from Notifdex. Requires repo (or public_repo) scope on your Classic PAT or OAuth App.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Toggle(
                    "Allow Local MCP Archive Access",
                    isOn: Binding(
                        get: { isMCPArchiveAccessEnabled(account.providerID) },
                        set: { enabled in
                            onSetMCPArchiveAccess(account.providerID, enabled)
                        }
                    )
                )
                .toggleStyle(.switch)
                .font(.callout)

                Text("Default off. Grants local-only, read-only archive access to MCP tools — independent of your notification allowlists.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Connect GitHub Card

    private var connectGitHubCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Connect GitHub")
                    .font(.headline)
                Spacer()
                Picker("Method", selection: $formState.authTab) {
                    ForEach(MacConnectedAccountsFormState.AuthTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 310)
            }

            if formState.authTab == .pat {
                patSection
            } else {
                deviceFlowSection
            }
        }
        .padding(14)
        .notifdexSurface(.card)
    }

    private var patSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SecureField("Paste GitHub Classic Personal Access Token", text: $formState.patDraft)
                    .textFieldStyle(.roundedBorder)

                Button(formState.isSubmittingAuth ? "Validating…" : "Validate & Connect") {
                    submitPAT()
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                .disabled(
                    formState.isSubmittingAuth
                        || formState.patDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }

            Text("Requires a Classic Personal Access Token with notifications and read:user scopes (plus optional repo for private repositories), or use OAuth Device Flow. Fine-Grained PATs are not supported by GitHub's /notifications endpoint. Stored only in macOS Keychain, cleared from memory immediately on save, and never displayed again.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var deviceFlowSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let code = formState.activeDeviceCode {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Enter this code on GitHub:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(code.userCode)
                            .font(.title3.monospaced().weight(.bold))
                            .textSelection(.enabled)
                    }
                    Spacer()
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(code.userCode, forType: .string)
                        formState.statusNotice = "Copied GitHub device code."
                    } label: {
                        Label("Copy Code", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))

                    Button {
                        NSWorkspace.shared.open(code.verificationURI)
                    } label: {
                        Label("Open GitHub", systemImage: "arrow.up.right.square")
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))

                    Button("Cancel") {
                        formState.cancelDeviceAuth()
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                }

                if formState.isPollingDeviceAuth {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Waiting for GitHub authorization…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    TextField("GitHub OAuth App Client ID", text: $formState.clientIDDraft)
                        .textFieldStyle(.roundedBorder)

                    Button(formState.isSubmittingAuth ? "Requesting…" : "Start Device Sign-In") {
                        startDeviceFlow()
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                    .disabled(
                        formState.isSubmittingAuth
                            || formState.clientIDDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }

                Text("Uses GitHub's public OAuth 2.0 Device Flow (no client secret). Read-only scopes: notifications, read:user.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Actions

    private func submitPAT() {
        let candidate = formState.patDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        // Clear secret draft immediately before any async work.
        formState.patDraft = ""
        guard !candidate.isEmpty else { return }

        formState.inlineErrorCode = nil
        formState.statusNotice = nil
        formState.isSubmittingAuth = true

        Task {
            defer { formState.isSubmittingAuth = false }
            do {
                _ = try await onConnectGitHubPAT(candidate)
                await onRefreshAccounts?()
                formState.statusNotice = "GitHub account connected."
            } catch {
                formState.inlineErrorCode = extractErrorCode(error)
            }
        }
    }

    private func startDeviceFlow() {
        let trimmedClientID = formState.clientIDDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedClientID.isEmpty else { return }

        formState.cancelDeviceAuth()
        formState.inlineErrorCode = nil
        formState.statusNotice = nil
        formState.isSubmittingAuth = true

        formState.deviceAuthTask = Task {
            do {
                let response = try await onStartGitHubDeviceAuth(trimmedClientID)
                guard !Task.isCancelled else { return }
                formState.isSubmittingAuth = false
                formState.activeDeviceCode = response
                formState.isPollingDeviceAuth = true

                _ = try await onCompleteGitHubDeviceAuth(trimmedClientID, response)
                guard !Task.isCancelled else { return }
                formState.isPollingDeviceAuth = false
                formState.activeDeviceCode = nil
                await onRefreshAccounts?()
                formState.statusNotice = "GitHub account connected."
            } catch {
                formState.isSubmittingAuth = false
                formState.isPollingDeviceAuth = false
                formState.activeDeviceCode = nil
                let code = extractErrorCode(error)
                if code != .cancelled {
                    formState.inlineErrorCode = code
                }
            }
        }
    }

    private func sync(_ account: ConnectorAccount) async {
        formState.inlineErrorCode = nil
        formState.localSyncingIDs.insert(account.accountID)
        defer { formState.localSyncingIDs.remove(account.accountID) }
        do {
            try await onSyncAccount(account.accountID)
            await onRefreshAccounts?()
            formState.statusNotice = "Synced \(providerDisplayName(account.providerID)) archive."
        } catch {
            await onRefreshAccounts?()
            formState.inlineErrorCode = extractErrorCode(error)
        }
    }

    private func setNativeReply(_ enabled: Bool, for account: ConnectorAccount) async {
        guard let onSetNativeReplyEnabled else { return }
        formState.inlineErrorCode = nil
        formState.updatingNativeReplyIDs.insert(account.accountID)
        defer { formState.updatingNativeReplyIDs.remove(account.accountID) }
        do {
            _ = try await onSetNativeReplyEnabled(account.accountID, enabled)
            await onRefreshAccounts?()
            formState.statusNotice = enabled
                ? "In-app replies enabled for \(providerDisplayName(account.providerID))."
                : "In-app replies disabled for \(providerDisplayName(account.providerID))."
        } catch {
            await onRefreshAccounts?()
            formState.inlineErrorCode = extractErrorCode(error)
        }
    }

    private func disconnect(_ account: ConnectorAccount) async {
        formState.inlineErrorCode = nil
        do {
            try await onDisconnectAccount(account.accountID)
            onSetMCPArchiveAccess(account.providerID, false)
            await onRefreshAccounts?()
            formState.statusNotice = "Disconnected \(providerDisplayName(account.providerID)) account."
        } catch {
            formState.inlineErrorCode = extractErrorCode(error)
        }
    }

    // MARK: - Non-PII Status Mapping

    private func statusBadge(
        for account: ConnectorAccount,
        isSyncing: Bool
    ) -> (label: String, tint: Color) {
        if isSyncing {
            return ("Syncing", tokens.accent)
        }
        guard let code = account.lastErrorCode else {
            return ("Ready", .green)
        }
        switch code {
        case .unauthorized, .forbidden, .tokenMissing, .tokenExpired, .deviceAuthDenied, .deviceAuthExpired:
            return ("Auth Needed", .red)
        case .rateLimited, .deviceAuthSlowDown:
            return ("Rate Limited", .orange)
        case .networkUnavailable, .timeout:
            return ("Offline", .orange)
        case .deviceAuthPending, .cancelled:
            return ("Paused", .secondary)
        case .serverError, .invalidResponse, .storageError, .unsupportedCapability, .unknown:
            return ("Sync Issue", .red)
        }
    }

    private func nonPIIErrorMessage(for code: ConnectorErrorCode) -> String {
        switch code {
        case .unauthorized, .tokenMissing, .tokenExpired:
            return "GitHub rejected the credential. Check your token or sign in again."
        case .forbidden:
            return "GitHub /notifications requires a Classic Personal Access Token (notifications and read:user scopes, plus optional repo for private repos) or OAuth Device Flow — Fine-Grained PATs are not supported."
        case .rateLimited, .deviceAuthSlowDown:
            return "GitHub API rate limit reached. Try again shortly."
        case .networkUnavailable, .timeout:
            return "Could not reach GitHub. Check your network connection."
        case .deviceAuthExpired:
            return "Device authorization code expired. Start sign-in again."
        case .deviceAuthDenied:
            return "Authorization was declined on GitHub."
        case .serverError, .invalidResponse:
            return "GitHub returned an unexpected response. Try again later."
        case .storageError:
            return "Local archive storage could not be updated."
        case .unsupportedCapability:
            return "This connector is not enabled in this build yet."
        case .deviceAuthPending, .cancelled, .unknown:
            return "Could not complete connection. Please try again."
        }
    }

    private func extractErrorCode(_ error: Error) -> ConnectorErrorCode {
        if let connectorError = error as? ConnectorError {
            return connectorError.code
        }
        if error is ArchiveDatabaseError {
            return .storageError
        }
        if error is CancellationError {
            return .cancelled
        }
        return .unknown
    }

    private func lastSyncLabel(_ date: Date?) -> String {
        guard let date else { return "Never synced" }
        return "Synced \(RelativeTimeFormat.elapsed(since: date))"
    }

    private func providerDisplayName(_ providerID: String) -> String {
        switch providerID.lowercased() {
        case "github":
            return "GitHub"
        default:
            return providerID.capitalized
        }
    }
}
#endif
