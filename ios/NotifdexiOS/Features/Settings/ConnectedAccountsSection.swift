import NotifdexArchive
import NotifdexConnectors
import NotifdexCore
import SwiftUI
import UIKit

/// Settings section for managing local-only official history connectors (Phase 1: GitHub).
///
/// Security & privacy invariants:
/// - Tokens are validated and stored strictly in `KeychainTokenStore` via `ArchiveRepository`.
/// - PAT input is cleared from memory immediately on save and never displayed back.
/// - Status badges map strictly from non-PII `ConnectorErrorCode` values.
struct ConnectedAccountsSection: View {
    private enum AuthMode: String, CaseIterable, Identifiable {
        case pat = "Classic PAT"
        case deviceFlow = "OAuth Device Flow"
        var id: String { rawValue }
    }

    let archiveRepository: ArchiveRepository
    let defaultGitHubClientID: String
    let onToast: ((String) -> Void)?

    @Environment(\.openURL) private var openURL

    @State private var accounts: [ConnectorAccount] = []
    @State private var hasLoaded = false
    @State private var syncingAccountIDs: Set<String> = []
    @State private var updatingNativeReplyIDs: Set<String> = []
    @State private var showingConnectControls = false
    @State private var authMode: AuthMode = .pat
    @State private var patDraft = ""
    @State private var clientIDDraft: String
    @State private var isSubmittingAuth = false
    @State private var activeDeviceCode: GitHubDeviceCodeResponse?
    @State private var isPollingDeviceAuth = false
    @State private var deviceAuthTask: Task<Void, Never>?
    @State private var inlineErrorCode: ConnectorErrorCode?
    @State private var pendingDisconnectAccount: ConnectorAccount?

    init(
        archiveRepository: ArchiveRepository,
        defaultGitHubClientID: String = "",
        onToast: ((String) -> Void)? = nil
    ) {
        self.archiveRepository = archiveRepository
        self.defaultGitHubClientID = defaultGitHubClientID
        self.onToast = onToast
        _clientIDDraft = State(initialValue: defaultGitHubClientID)
    }

    var body: some View {
        Section {
            if !hasLoaded && accounts.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Loading connected accounts…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else if accounts.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("No connected archive accounts")
                        .font(.subheadline.weight(.medium))
                    Text("Connect GitHub (read-only) to hydrate full 2-way threads locally. Credentials stay in this device's Keychain and never sync to iCloud.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            } else {
                ForEach(accounts) { account in
                    accountRow(account)
                }
            }

            DisclosureGroup(isExpanded: $showingConnectControls) {
                connectGitHubForm
            } label: {
                Label(
                    accounts.isEmpty ? "Connect GitHub Account" : "Connect Another GitHub Account",
                    systemImage: "plus.circle"
                )
                .font(.subheadline.weight(.medium))
            }

            if let inlineErrorCode {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(NotifdexTheme.vermilion)
                        .padding(.top, 1)
                    Text(nonPIIErrorMessage(for: inlineErrorCode))
                        .font(.caption)
                        .foregroundStyle(NotifdexTheme.vermilion)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("Connected Accounts")
        } footer: {
            Text("Archive history is stored locally on this device and never uploaded to iCloud.")
        }
        .confirmationDialog(
            "Disconnect \(pendingDisconnectAccount?.accountHandle ?? "account")?",
            isPresented: Binding(
                get: { pendingDisconnectAccount != nil },
                set: { presented in
                    if !presented { pendingDisconnectAccount = nil }
                }
            ),
            titleVisibility: .visible
        ) {
            if let target = pendingDisconnectAccount {
                Button("Disconnect Account", role: .destructive) {
                    pendingDisconnectAccount = nil
                    Task { await disconnect(target) }
                }
            }
            Button("Cancel", role: .cancel) {
                pendingDisconnectAccount = nil
            }
        } message: {
            Text("Removes the Keychain token and local archive cache for this connector. Captured notifications, People, and Notes are untouched.")
        }
        .task {
            await loadAccounts()
            for await _ in archiveRepository.changeBus.events(matching: .archive) {
                if Task.isCancelled { break }
                await loadAccounts()
            }
        }
        .onDisappear {
            patDraft = ""
            cancelDeviceAuth()
        }
    }

    // MARK: - Account Row

    private func accountRow(_ account: ConnectorAccount) -> some View {
        let isSyncing = syncingAccountIDs.contains(account.accountID)
        let badge = statusBadge(for: account, isSyncing: isSyncing)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NotifdexTheme.prussian)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(NotifdexTheme.prussian.opacity(0.12)))

                VStack(alignment: .leading, spacing: 2) {
                    Text(account.accountHandle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    HStack(spacing: 4) {
                        Text(providerDisplayName(account.providerID))
                        Text("·")
                        if let lastSyncAt = account.lastSyncAt {
                            Text("Synced")
                            CalmRelativeTimeText(date: lastSyncAt)
                        } else {
                            Text("Never synced")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer(minLength: 6)

                HStack(spacing: 4) {
                    if isSyncing {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    Text(badge.label)
                        .font(.caption2.weight(.semibold))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(badge.tint.opacity(0.14)))
                .foregroundStyle(badge.tint)
            }

            if account.providerID.lowercased() == ArchiveRepository.githubProviderID {
                let isUpdatingReply = updatingNativeReplyIDs.contains(account.accountID)
                VStack(alignment: .leading, spacing: 3) {
                    Toggle(
                        "Enable In-App Replies",
                        isOn: Binding(
                            get: { account.enabledCapabilities.contains(.nativeReply) },
                            set: { enabled in Task { await setNativeReply(enabled, for: account) } }
                        )
                    )
                    .font(.subheadline)
                    .tint(NotifdexTheme.prussian)
                    .disabled(isSyncing || isUpdatingReply)

                    Text("Default off. Requires repo (or public_repo) scope on your Classic PAT or OAuth App to post GitHub comments.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 10) {
                Button {
                    Task { await syncAccount(account) }
                } label: {
                    Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isSyncing)

                Spacer(minLength: 8)

                Button(role: .destructive) {
                    pendingDisconnectAccount = account
                } label: {
                    Label("Disconnect", systemImage: "xmark.circle")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .disabled(isSyncing)
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Connect GitHub Form

    private var connectGitHubForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Authentication", selection: $authMode) {
                ForEach(AuthMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: authMode) { _, _ in
                inlineErrorCode = nil
                patDraft = ""
            }

            if authMode == .pat {
                patConnectForm
            } else {
                deviceFlowConnectForm
            }
        }
        .padding(.vertical, 6)
    }

    private var patConnectForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            SecureField("Paste GitHub Classic Personal Access Token", text: $patDraft)
                .textContentType(.password)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            Text("Requires a Classic Personal Access Token with notifications and read:user scopes (plus optional repo for private repositories), or use OAuth Device Flow. Fine-Grained PATs are not supported by GitHub's /notifications endpoint. Stored only in this device's Keychain, cleared from memory immediately on save, and never displayed again.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                submitPAT()
            } label: {
                HStack(spacing: 6) {
                    if isSubmittingAuth {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(isSubmittingAuth ? "Validating…" : "Validate & Connect")
                        .font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(NotifdexTheme.prussian)
            .disabled(isSubmittingAuth || patDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var deviceFlowConnectForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let deviceCode = activeDeviceCode {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Enter this code on GitHub:")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack {
                        Text(deviceCode.userCode)
                            .font(.title3.monospaced().weight(.bold))
                            .textSelection(.enabled)
                        Spacer()
                        Button {
                            UIPasteboard.general.string = deviceCode.userCode
                            onToast?("Copied GitHub device code.")
                        } label: {
                            Label("Copy", systemImage: "doc.on.doc")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    HStack(spacing: 10) {
                        Button {
                            openURL(deviceCode.verificationURI)
                        } label: {
                            Label("Open GitHub", systemImage: "safari")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(NotifdexTheme.prussian)
                        .controlSize(.small)

                        Button("Cancel", role: .cancel) {
                            cancelDeviceAuth()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if isPollingDeviceAuth {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Waiting for GitHub authorization…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                TextField("GitHub OAuth App Client ID", text: $clientIDDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                Text("Uses GitHub's public OAuth 2.0 Device Flow (no client secret). Read-only scopes: notifications, read:user.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    startDeviceFlow()
                } label: {
                    HStack(spacing: 6) {
                        if isSubmittingAuth {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(isSubmittingAuth ? "Requesting Code…" : "Start Device Sign-In")
                            .font(.subheadline.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(NotifdexTheme.prussian)
                .disabled(isSubmittingAuth || clientIDDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    // MARK: - Actions

    private func loadAccounts() async {
        do {
            let loaded = try await archiveRepository.connectedAccounts(providerID: ArchiveRepository.githubProviderID)
            if !Task.isCancelled {
                accounts = loaded
                hasLoaded = true
            }
        } catch {
            if !Task.isCancelled {
                hasLoaded = true
            }
        }
    }

    private func submitPAT() {
        let candidate = patDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        // Clear secret draft from UI state immediately before awaiting network/keychain work.
        patDraft = ""
        guard !candidate.isEmpty else { return }

        inlineErrorCode = nil
        isSubmittingAuth = true
        Task {
            defer { isSubmittingAuth = false }
            do {
                _ = try await archiveRepository.connectGitHubWithPAT(candidate)
                await loadAccounts()
                showingConnectControls = false
                onToast?("GitHub account connected.")
            } catch {
                inlineErrorCode = extractErrorCode(error)
            }
        }
    }

    private func startDeviceFlow() {
        let trimmedClientID = clientIDDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedClientID.isEmpty else { return }

        cancelDeviceAuth()
        inlineErrorCode = nil
        isSubmittingAuth = true

        deviceAuthTask = Task {
            do {
                let codeResponse = try await archiveRepository.startGitHubDeviceAuth(clientID: trimmedClientID)
                guard !Task.isCancelled else { return }
                isSubmittingAuth = false
                activeDeviceCode = codeResponse
                isPollingDeviceAuth = true

                _ = try await archiveRepository.completeGitHubDeviceAuth(
                    clientID: trimmedClientID,
                    response: codeResponse
                )
                guard !Task.isCancelled else { return }
                isPollingDeviceAuth = false
                activeDeviceCode = nil
                showingConnectControls = false
                await loadAccounts()
                onToast?("GitHub account connected.")
            } catch {
                isSubmittingAuth = false
                isPollingDeviceAuth = false
                activeDeviceCode = nil
                let code = extractErrorCode(error)
                if code != .cancelled {
                    inlineErrorCode = code
                }
            }
        }
    }

    private func cancelDeviceAuth() {
        deviceAuthTask?.cancel()
        deviceAuthTask = nil
        isSubmittingAuth = false
        isPollingDeviceAuth = false
        activeDeviceCode = nil
    }

    private func syncAccount(_ account: ConnectorAccount) async {
        inlineErrorCode = nil
        syncingAccountIDs.insert(account.accountID)
        defer { syncingAccountIDs.remove(account.accountID) }
        do {
            _ = try await archiveRepository.triggerIncrementalSync(accountID: account.accountID)
            inlineErrorCode = nil
            await loadAccounts()
            onToast?("Synced \(providerDisplayName(account.providerID)) archive.")
        } catch {
            await loadAccounts()
            inlineErrorCode = extractErrorCode(error)
        }
    }

    private func setNativeReply(_ enabled: Bool, for account: ConnectorAccount) async {
        inlineErrorCode = nil
        updatingNativeReplyIDs.insert(account.accountID)
        defer { updatingNativeReplyIDs.remove(account.accountID) }
        do {
            _ = try await archiveRepository.setNativeReplyEnabled(enabled, accountID: account.accountID)
            await loadAccounts()
            onToast?(enabled ? "In-app replies enabled for GitHub." : "In-app replies disabled for GitHub.")
        } catch {
            await loadAccounts()
            inlineErrorCode = extractErrorCode(error)
        }
    }

    private func disconnect(_ account: ConnectorAccount) async {
        inlineErrorCode = nil
        do {
            try await archiveRepository.disconnectAccount(accountID: account.accountID)
            await loadAccounts()
            onToast?("Disconnected \(providerDisplayName(account.providerID)) account.")
        } catch {
            inlineErrorCode = extractErrorCode(error)
        }
    }

    // MARK: - Non-PII Status Mapping

    private func statusBadge(
        for account: ConnectorAccount,
        isSyncing: Bool
    ) -> (label: String, tint: Color) {
        if isSyncing {
            return ("Syncing", NotifdexTheme.prussian)
        }
        guard let code = account.lastErrorCode else {
            return ("Ready", NotifdexTheme.celadon)
        }
        switch code {
        case .unauthorized, .forbidden, .tokenMissing, .tokenExpired, .deviceAuthDenied, .deviceAuthExpired:
            return ("Auth Needed", NotifdexTheme.vermilion)
        case .rateLimited, .deviceAuthSlowDown:
            return ("Rate Limited", NotifdexTheme.sienna)
        case .networkUnavailable, .timeout:
            return ("Offline", NotifdexTheme.sienna)
        case .deviceAuthPending, .cancelled:
            return ("Paused", NotifdexTheme.mineral)
        case .serverError, .invalidResponse, .storageError, .unsupportedCapability, .unknown:
            return ("Sync Issue", NotifdexTheme.vermilion)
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

    private func providerDisplayName(_ providerID: String) -> String {
        switch providerID.lowercased() {
        case "github":
            return "GitHub"
        default:
            return providerID.capitalized
        }
    }
}
