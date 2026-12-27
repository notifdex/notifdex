#if os(macOS)
import NotifdexArchive
import NotifdexConnectors
import SwiftUI

/// Observable form state for `MacLinearAccountSection` (avoids `@State` per `test_macos_build_contract.py`).
@MainActor
final class MacLinearAccountFormState: ObservableObject {
    @Published var apiKeyDraft = ""
    @Published var isSubmitting = false
    @Published var localSyncingIDs: Set<String> = []
    @Published var inlineErrorCode: ConnectorErrorCode?
    @Published var statusNotice: String?
    @Published var pendingDisconnectAccount: ConnectorAccount?
}

/// macOS Settings section for the Wave 2 Linear read-only history connector (#334).
///
/// Security & privacy invariants:
/// - Strictly read-only GraphQL queries (issues, comments, notifications) — zero mutations.
/// - Linear Personal API Key uses `SecureField`, is saved strictly to Keychain, and is cleared immediately.
/// - Independent default-OFF "Allow Local MCP Archive Access" toggle (`providerID: "linear"`).
@MainActor
struct MacLinearAccountSection: View {
    let accounts: [ConnectorAccount]
    let syncingAccountIDs: Set<String>
    let isMCPArchiveAccessEnabled: (String) -> Bool
    let onSetMCPArchiveAccess: (String, Bool) -> Void
    let onConnectLinearAPIKey: @Sendable (String) async throws -> ConnectorAccount
    let onSyncAccount: @Sendable (String) async throws -> Void
    let onDisconnectAccount: @Sendable (String) async throws -> Void
    let onRefreshAccounts: (@MainActor () async -> Void)?

    @StateObject private var formState = MacLinearAccountFormState()

    @Environment(\.notifdexAppearanceConfig) private var appearanceConfig
    @Environment(\.colorScheme) private var colorScheme

    private var tokens: ThemeTokens {
        ThemeTokens(theme: appearanceConfig.colorTheme, dark: colorScheme == .dark)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Linear (Read-Only Wave 2 Pilot)")
                    .font(.headline)
                Text("Sync Linear issues, comments, and notifications read-only into your local archive. Your API key stays in this Mac's Keychain and never syncs to iCloud.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !accounts.isEmpty {
                connectedLinearCard
            }

            connectLinearCard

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
        .onDisappear {
            formState.apiKeyDraft = ""
        }
        .alert(
            "Disconnect \(formState.pendingDisconnectAccount?.accountHandle ?? "Linear account")?",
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
            Text("Deletes the Linear Keychain API key and removes locally archived Linear threads. Captured notifications, People, and Notes are untouched.")
        }
    }

    private var connectedLinearCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(accounts.enumerated()), id: \.element.accountID) { index, account in
                if index > 0 {
                    Divider().overlay(tokens.hairline)
                }
                linearAccountRow(account)
                    .padding(14)
            }
        }
        .notifdexSurface(.card)
    }

    private func linearAccountRow(_ account: ConnectorAccount) -> some View {
        let isSyncing = syncingAccountIDs.contains(account.accountID)
            || formState.localSyncingIDs.contains(account.accountID)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "square.stack.3d.up")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tokens.accent)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(tokens.accent.opacity(0.12)))

                VStack(alignment: .leading, spacing: 2) {
                    Text(account.accountHandle)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("Linear · \(lastSyncLabel(account.lastSyncAt))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                if let errorCode = account.lastErrorCode, !isSyncing {
                    Text(shortBadge(for: errorCode))
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.orange.opacity(0.16)))
                        .foregroundStyle(.orange)
                }

                Button {
                    Task { await sync(account) }
                } label: {
                    HStack(spacing: 4) {
                        if isSyncing {
                            ProgressView().controlSize(.small)
                        }
                        Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                    }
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

            VStack(alignment: .leading, spacing: 3) {
                Toggle(
                    "Allow Local MCP Archive Access (Linear)",
                    isOn: Binding(
                        get: { isMCPArchiveAccessEnabled(LinearConnector.providerIdentifier) },
                        set: { enabled in
                            onSetMCPArchiveAccess(LinearConnector.providerIdentifier, enabled)
                        }
                    )
                )
                .toggleStyle(.switch)
                .font(.callout)

                Text("Default off. Grants local-only, read-only Linear archive access to MCP tools — independent of your notification allowlists.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var connectLinearCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SecureField("Paste Linear Personal API Key (lin_api_…)", text: $formState.apiKeyDraft)
                    .textFieldStyle(.roundedBorder)
                    .disabled(formState.isSubmitting)

                Button {
                    Task { await connect() }
                } label: {
                    if formState.isSubmitting {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Connect Linear")
                    }
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                .disabled(
                    formState.isSubmitting
                        || formState.apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }

            Text("Create a Personal API Key in Linear Settings → Security & access. Notifdex issues read-only GraphQL queries only.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .notifdexSurface(.card)
    }

    // MARK: - Actions

    private func connect() async {
        let key = formState.apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        formState.isSubmitting = true
        formState.inlineErrorCode = nil
        formState.statusNotice = nil
        defer { formState.isSubmitting = false }

        do {
            let account = try await onConnectLinearAPIKey(key)
            formState.apiKeyDraft = ""
            formState.statusNotice = "Connected Linear (\(account.accountHandle))."
            await onRefreshAccounts?()
        } catch let error as ConnectorError {
            formState.inlineErrorCode = error.code
        } catch {
            formState.inlineErrorCode = .unknown
        }
    }

    private func sync(_ account: ConnectorAccount) async {
        formState.localSyncingIDs.insert(account.accountID)
        formState.inlineErrorCode = nil
        formState.statusNotice = nil
        defer { formState.localSyncingIDs.remove(account.accountID) }

        do {
            try await onSyncAccount(account.accountID)
            formState.statusNotice = "Linear sync completed."
            await onRefreshAccounts?()
        } catch let error as ConnectorError {
            formState.inlineErrorCode = error.code
        } catch {
            formState.inlineErrorCode = .unknown
        }
    }

    private func disconnect(_ account: ConnectorAccount) async {
        formState.localSyncingIDs.insert(account.accountID)
        formState.inlineErrorCode = nil
        formState.statusNotice = nil
        defer { formState.localSyncingIDs.remove(account.accountID) }

        do {
            try await onDisconnectAccount(account.accountID)
            onSetMCPArchiveAccess(LinearConnector.providerIdentifier, false)
            formState.statusNotice = "Disconnected Linear."
            await onRefreshAccounts?()
        } catch let error as ConnectorError {
            formState.inlineErrorCode = error.code
        } catch {
            formState.inlineErrorCode = .unknown
        }
    }

    // MARK: - Formatting

    private func lastSyncLabel(_ date: Date?) -> String {
        guard let date else { return "Never synced" }
        return "Synced \(date.formatted(date: .abbreviated, time: .shortened))"
    }

    private func shortBadge(for code: ConnectorErrorCode) -> String {
        switch code {
        case .unauthorized, .tokenExpired, .tokenMissing: return "Key Invalid"
        case .rateLimited: return "Rate Limited"
        case .networkUnavailable, .timeout: return "Offline"
        default: return "Sync Error"
        }
    }

    private func nonPIIErrorMessage(for code: ConnectorErrorCode) -> String {
        switch code {
        case .unauthorized, .tokenExpired, .tokenMissing:
            return "Linear API key was rejected or expired. Paste a new Personal API Key."
        case .forbidden:
            return "This Linear API key lacks permission to read issues or notifications."
        case .rateLimited:
            return "Linear rate limit reached. Try syncing again shortly."
        case .networkUnavailable, .timeout:
            return "Couldn't reach Linear. Check your connection and try again."
        case .serverError:
            return "Linear returned a temporary server error."
        default:
            return "Linear operation failed (\(code.rawValue))."
        }
    }
}
#endif
