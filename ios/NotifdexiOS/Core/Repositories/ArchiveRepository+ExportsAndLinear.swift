import Foundation
import NotifdexArchive
import NotifdexConnectors
import NotifdexCore

/// Shared lazy Archive Plane repository extension for Wave 2 Linear read-only sync
/// and Official Data-Portability Export Imports.
///
/// Cold-launch & handle invariants:
/// - Reuses `ArchiveRepository`'s single lazy `ArchiveStore` via `performStoreRead` / `performStoreWrite`.
/// - Zero second `ArchiveStore` handles and zero eager SQLite I/O on init.
/// - Linear API keys are persisted strictly in `TokenStoreProtocol` (device-local Apple Keychain in production).
extension ArchiveRepository {
    public static let linearProviderID = LinearConnector.providerIdentifier

    /// Validates a Linear Personal API Key via `LinearConnector.validateAPIKey`, stores the secret
    /// strictly in `TokenStoreProtocol`, upserts the local read-only `ConnectorAccount`, and emits `.archive`.
    @discardableResult
    public func connectLinearWithAPIKey(
        _ apiKey: String,
        connector: LinearConnector? = nil
    ) async throws -> ConnectorAccount {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw ConnectorError(code: .tokenMissing, context: "linear_api_key_empty")
        }

        let resolvedConnector = connector ?? LinearConnector(
            tokenStore: KeychainTokenStore(),
            configuration: LinearConnectorConfiguration(cursorScope: ArchiveRepository.defaultCursorScope)
        )
        let viewer = try await resolvedConnector.validateAPIKey(trimmedKey)

        let existing = try await performStoreRead { store in
            try store.account(providerID: Self.linearProviderID, accountHandle: viewer.normalizedHandle)
        }
        let accountID = existing?.accountID ?? "\(Self.linearProviderID):\(viewer.id)"

        // Persist API key strictly in Keychain / TokenStore BEFORE recording metadata in SQLite.
        try resolvedConnector.tokenStore.saveToken(trimmedKey, forAccountID: accountID)

        let capabilities: [ConnectorCapability] = [.historyRead, .threadHydration]
            .sorted { $0.rawValue < $1.rawValue }
        let account = ConnectorAccount(
            accountID: accountID,
            providerID: Self.linearProviderID,
            accountHandle: viewer.normalizedHandle,
            enabledCapabilities: capabilities,
            lastSyncAt: existing?.lastSyncAt,
            lastErrorCode: nil
        )

        do {
            try await performStoreWrite { store in
                try store.upsertAccount(account)
            }
        } catch {
            if existing == nil {
                try? resolvedConnector.tokenStore.deleteToken(forAccountID: accountID)
            }
            throw error
        }

        if let connector {
            registerConnector(connector)
        }

        changeBus.publish([.archive])
        return account
    }

    /// Lists locally connected read-only Linear accounts.
    public func connectedLinearAccounts() async throws -> [ConnectorAccount] {
        try await performStoreRead { store in
            try store.listAccounts(providerID: Self.linearProviderID)
        }
    }

    /// Imports an official user data-portability export (LinkedIn, Instagram, WhatsApp, or Discord)
    /// into the single shared local `ArchiveStore`, handling security-scoped URL access cleanly.
    @discardableResult
    public func importOfficialExport(
        from url: URL,
        ownerHandleHint: String? = nil,
        importer: @escaping @Sendable (URL, ArchiveStore, String?) throws -> OfficialExportImportSummary
    ) async throws -> OfficialExportImportSummary {
        let trimmedHint = ownerHandleHint?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveHint = (trimmedHint?.isEmpty == false) ? trimmedHint : nil

        let summary = try await performStoreWrite { store in
            let didStartAccess = url.startAccessingSecurityScopedResource()
            defer {
                if didStartAccess {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            return try importer(url, store, effectiveHint)
        }

        await runExportImportReconcileIfConfigured(summary: summary)
        changeBus.publish([.archive])
        return summary
    }
}
