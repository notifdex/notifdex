import NotifdexArchive
import NotifdexConnectors
import NotifdexCore
import SwiftUI

/// Focused iOS Settings `Section` for strictly read-only Linear issue & comment sync.
///
/// Security & privacy invariants:
/// - Personal API Key uses `SecureField`, is cleared immediately on submit/disappear, and is never displayed back.
/// - Credentials are stored strictly in this device's Keychain via `ArchiveRepository`.
/// - Status badges and error text map exclusively from non-PII `ConnectorErrorCode` values.
struct LinearConnectSection: View {
    let archiveRepository: ArchiveRepository
    let connector: LinearConnector?
    let onToast: ((String) -> Void)?

    @State private var accounts: [ConnectorAccount] = []
    @State private var hasLoaded = false
    @State private var syncingAccountIDs: Set<String> = []
    @State private var showingConnectForm = false
    @State private var apiKeyDraft = ""
    @State private var isSubmitting = false
    @State private var inlineErrorCode: ConnectorErrorCode?
    @State private var pendingDisconnectAccount: ConnectorAccount?

    init(
        archiveRepository: ArchiveRepository,
        connector: LinearConnector? = nil,
        onToast: ((String) -> Void)? = nil
    ) {
        self.archiveRepository = archiveRepository
        self.connector = connector
        self.onToast = onToast
    }

    var body: some View {
        Section {
            if !hasLoaded && accounts.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Loading Linear accounts…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else if accounts.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("No Linear account connected")
                        .font(.subheadline.weight(.medium))
                    Text("Connect Linear (read-only) to sync recent issues and comments locally. Your Personal API Key stays in this device's Keychain and never syncs to iCloud.")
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

            DisclosureGroup(isExpanded: $showingConnectForm) {
                connectForm
            } label: {
                Label(
                    accounts.isEmpty ? "Connect Linear (Read-Only)" : "Connect Another Linear Account",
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
            Text("Linear (Read-Only)")
        } footer: {
            Text("Notifdex only runs read-only GraphQL queries against Linear. Issue history stays local on this device and never syncs to iCloud.")
        }
        .confirmationDialog(
            "Disconnect \(pendingDisconnectAccount?.accountHandle ?? "Linear account")?",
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
            Text("Deletes the Keychain API key and locally archived Linear threads. Captured notifications, People, and Notes are untouched.")
        }
        .task {
            await loadAccounts()
            for await _ in archiveRepository.changeBus.events(matching: .archive) {
                if Task.isCancelled { break }
                await loadAccounts()
            }
        }
        .onDisappear {
            apiKeyDraft = ""
        }
    }

    // MARK: - Subviews

    private func accountRow(_ account: ConnectorAccount) -> some View {
        let isSyncing = syncingAccountIDs.contains(account.accountID)
        let badge = statusBadge(for: account, isSyncing: isSyncing)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NotifdexTheme.prussian)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(NotifdexTheme.prussian.opacity(0.12)))

                VStack(alignment: .leading, spacing: 2) {
                    Text(account.accountHandle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    HStack(spacing: 4) {
                        Text("Linear")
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

    private var connectForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            SecureField("Paste Linear Personal API Key", text: $apiKeyDraft)
                .textContentType(.password)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(isSubmitting)

            Text("Create a Personal API Key in Linear Settings → Account → Security & Access. Stored only in this device's Keychain, cleared from memory immediately on save, and never displayed again.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                submitAPIKey()
            } label: {
                HStack(spacing: 6) {
                    if isSubmitting {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(isSubmitting ? "Validating…" : "Validate & Connect")
                        .font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(NotifdexTheme.prussian)
            .disabled(isSubmitting || apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.vertical, 6)
    }

    // MARK: - Actions

    private func loadAccounts() async {
        do {
            let loaded = try await archiveRepository.connectedLinearAccounts()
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

    private func submitAPIKey() {
        let candidate = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        apiKeyDraft = ""
        guard !candidate.isEmpty else { return }

        inlineErrorCode = nil
        isSubmitting = true
        Task {
            defer { isSubmitting = false }
            do {
                _ = try await archiveRepository.connectLinearWithAPIKey(candidate, connector: connector)
                await loadAccounts()
                showingConnectForm = false
                onToast?("Linear account connected.")
            } catch {
                inlineErrorCode = extractErrorCode(error)
            }
        }
    }

    private func syncAccount(_ account: ConnectorAccount) async {
        inlineErrorCode = nil
        syncingAccountIDs.insert(account.accountID)
        defer { syncingAccountIDs.remove(account.accountID) }
        do {
            _ = try await archiveRepository.triggerIncrementalSync(accountID: account.accountID)
            await loadAccounts()
            onToast?("Synced Linear archive.")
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
            onToast?("Disconnected Linear account.")
        } catch {
            inlineErrorCode = extractErrorCode(error)
        }
    }

    // MARK: - Non-PII Status & Error Mapping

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
            return "Linear rejected the API key. Check your Personal API Key and try again."
        case .forbidden:
            return "Linear denied access to this workspace. Confirm your key has read permissions."
        case .rateLimited, .deviceAuthSlowDown:
            return "Linear API rate limit reached. Try again shortly."
        case .networkUnavailable, .timeout:
            return "Could not reach Linear. Check your network connection."
        case .serverError, .invalidResponse:
            return "Linear returned an unexpected response. Try again later."
        case .storageError:
            return "Local archive storage could not be updated."
        case .unsupportedCapability:
            return "Linear sync is not enabled in this build yet."
        case .deviceAuthPending, .deviceAuthExpired, .deviceAuthDenied, .cancelled, .unknown:
            return "Could not complete Linear sync. Please try again."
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
}
