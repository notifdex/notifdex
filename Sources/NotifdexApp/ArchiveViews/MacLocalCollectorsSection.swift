#if os(macOS)
import AppKit
import NotifdexCore
import NotifdexLocalCollectors
import SwiftUI

/// Read accessibility state rendered for a Tier 2 passive local Mac database source.
enum MacLocalCollectorAvailability: String, Equatable, Sendable {
    case available
    case missingDatabase
    case fullDiskAccessDenied
    case unreadable
}

/// Pure view-state snapshot for a Tier 2 passive local Mac DB source (Apple Messages / WhatsApp Desktop).
struct MacLocalCollectorSourceState: Identifiable, Equatable, Sendable {
    static let messagesProviderID = "imessage"
    static let whatsAppLocalProviderID = "whatsapp_local"

    let providerID: String
    let displayName: String
    let databaseLabel: String
    let isEnabled: Bool
    let availability: MacLocalCollectorAvailability
    let lastSyncAt: Date?
    let lastConversationsSynced: Int?
    let lastMessagesIngested: Int?
    let lastHandoffsUpgraded: Int?
    let lastErrorCode: String?

    var id: String { providerID }

    init(
        providerID: String,
        displayName: String,
        databaseLabel: String,
        isEnabled: Bool = false,
        availability: MacLocalCollectorAvailability = .missingDatabase,
        lastSyncAt: Date? = nil,
        lastConversationsSynced: Int? = nil,
        lastMessagesIngested: Int? = nil,
        lastHandoffsUpgraded: Int? = nil,
        lastErrorCode: String? = nil
    ) {
        self.providerID = providerID
        self.displayName = displayName
        self.databaseLabel = databaseLabel
        self.isEnabled = isEnabled
        self.availability = availability
        self.lastSyncAt = lastSyncAt
        self.lastConversationsSynced = lastConversationsSynced
        self.lastMessagesIngested = lastMessagesIngested
        self.lastHandoffsUpgraded = lastHandoffsUpgraded
        self.lastErrorCode = lastErrorCode
    }

    static func defaultSources(
        messagesEnabled: Bool = false,
        messagesAvailability: MacLocalCollectorAvailability = .fullDiskAccessDenied,
        whatsAppEnabled: Bool = false,
        whatsAppAvailability: MacLocalCollectorAvailability = .missingDatabase
    ) -> [MacLocalCollectorSourceState] {
        [
            MacLocalCollectorSourceState(
                providerID: messagesProviderID,
                displayName: "Apple Messages",
                databaseLabel: "chat.db",
                isEnabled: messagesEnabled,
                availability: messagesAvailability
            ),
            MacLocalCollectorSourceState(
                providerID: whatsAppLocalProviderID,
                displayName: "WhatsApp Desktop",
                databaseLabel: "ChatStorage.sqlite",
                isEnabled: whatsAppEnabled,
                availability: whatsAppAvailability
            )
        ]
    }
}

/// Observable UI state for `MacLocalCollectorsSection` (avoids `@State` per `test_macos_build_contract.py`).
@MainActor
final class MacLocalCollectorsSectionState: ObservableObject {
    @Published var localSyncingIDs: Set<String> = []
    @Published var togglingIDs: Set<String> = []
    @Published var statusNotice: String?
    @Published var inlineErrorMessage: String?
}

/// macOS Settings section for Tier 2 passive read-only Local Mac DB Collectors
/// (Apple Messages `chat.db` & WhatsApp Desktop `ChatStorage.sqlite`).
///
/// Privacy & safety invariants:
/// - Default-OFF opt-in toggle per source; strictly read-only (`SQLITE_OPEN_READONLY`) on local Mac DBs.
/// - Independent default-OFF "Allow Local MCP Archive Access" toggle per source (`imessage`, `whatsapp_local`).
/// - Status badges and error copy are strictly non-PII (never display paths, handles, or message content).
@MainActor
struct MacLocalCollectorsSection: View {
    static let fullDiskAccessSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
    )!

    let sources: [MacLocalCollectorSourceState]
    let hasFullDiskAccess: Bool
    let syncingProviderIDs: Set<String>
    let isMCPArchiveAccessEnabled: (String) -> Bool
    let onSetSourceEnabled: @Sendable (String, Bool) async throws -> Void
    let onSyncSource: @Sendable (String) async throws -> String?
    let onSetMCPArchiveAccess: (String, Bool) -> Void
    let onOpenFullDiskAccessSettings: (() -> Void)?
    let onRefresh: (@MainActor () async -> Void)?

    @StateObject private var uiState = MacLocalCollectorsSectionState()

    @Environment(\.notifdexAppearanceConfig) private var appearanceConfig
    @Environment(\.colorScheme) private var colorScheme

    init(
        sources: [MacLocalCollectorSourceState] = MacLocalCollectorSourceState.defaultSources(),
        hasFullDiskAccess: Bool = false,
        syncingProviderIDs: Set<String> = [],
        isMCPArchiveAccessEnabled: @escaping (String) -> Bool = { _ in false },
        onSetSourceEnabled: @escaping @Sendable (String, Bool) async throws -> Void,
        onSyncSource: @escaping @Sendable (String) async throws -> String?,
        onSetMCPArchiveAccess: @escaping (String, Bool) -> Void = { _, _ in },
        onOpenFullDiskAccessSettings: (() -> Void)? = nil,
        onRefresh: (@MainActor () async -> Void)? = nil
    ) {
        self.sources = sources
        self.hasFullDiskAccess = hasFullDiskAccess
        self.syncingProviderIDs = syncingProviderIDs
        self.isMCPArchiveAccessEnabled = isMCPArchiveAccessEnabled
        self.onSetSourceEnabled = onSetSourceEnabled
        self.onSyncSource = onSyncSource
        self.onSetMCPArchiveAccess = onSetMCPArchiveAccess
        self.onOpenFullDiskAccessSettings = onOpenFullDiskAccessSettings
        self.onRefresh = onRefresh
    }

    private var tokens: ThemeTokens {
        ThemeTokens(theme: appearanceConfig.colorTheme, dark: colorScheme == .dark)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Local Mac Database Collectors (Read-Only)")
                    .font(.headline)
                Text("Optionally mirror local Apple Messages and WhatsApp Desktop history into archive.sqlite using read-only snapshots. Nothing is modified in third-party databases or synced to iCloud.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            fullDiskAccessCard
            sourcesCard

            if let notice = uiState.statusNotice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let errorMessage = uiState.inlineErrorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: - Full Disk Access Banner Card

    private var fullDiskAccessCard: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: hasFullDiskAccess ? "checkmark.shield.fill" : "lock.shield")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(hasFullDiskAccess ? .green : .orange)
                .frame(width: 28, height: 28)
                .background(Circle().fill((hasFullDiskAccess ? Color.green : Color.orange).opacity(0.14)))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Full Disk Access")
                        .font(.callout.weight(.semibold))
                    Text(hasFullDiskAccess ? "Granted" : "Permission Needed")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill((hasFullDiskAccess ? Color.green : Color.orange).opacity(0.14)))
                        .foregroundStyle(hasFullDiskAccess ? .green : .orange)
                }
                Text(hasFullDiskAccess
                     ? "macOS permits read-only access to protected local message databases."
                     : "Required by macOS to read ~/Library/Messages/chat.db in read-only mode.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Button("Open Full Disk Access Settings") {
                openFullDiskAccessSettings()
            }
            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
            .controlSize(.small)
        }
        .padding(14)
        .notifdexSurface(.card)
    }

    // MARK: - Local Collector Rows

    private var sourcesCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(sources.enumerated()), id: \.element.id) { index, source in
                if index > 0 {
                    Divider()
                        .overlay(tokens.hairline)
                }
                sourceRow(source)
                    .padding(14)
            }
        }
        .notifdexSurface(.card)
    }

    private func sourceRow(_ source: MacLocalCollectorSourceState) -> some View {
        let isSyncing = syncingProviderIDs.contains(source.providerID)
            || uiState.localSyncingIDs.contains(source.providerID)
        let isToggling = uiState.togglingIDs.contains(source.providerID)
        let badge = statusBadge(for: source, isSyncing: isSyncing)
        let canSync = source.isEnabled && source.availability == .available && !isSyncing

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: iconName(for: source.providerID))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tokens.accent)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(tokens.accent.opacity(0.12)))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(source.displayName)
                            .font(.callout.weight(.semibold))
                        Text(source.databaseLabel)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(tokens.subtleFill))
                    }
                    Text(subtitleText(for: source))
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
                    Task { await sync(source) }
                } label: {
                    Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                .controlSize(.small)
                .disabled(!canSync)
            }

            Toggle(
                "Enable Read-Only Local Sync (Default Off)",
                isOn: Binding(
                    get: { source.isEnabled },
                    set: { enabled in Task { await setEnabled(enabled, for: source) } }
                )
            )
            .toggleStyle(.switch)
            .font(.callout)
            .disabled(isSyncing || isToggling)

            VStack(alignment: .leading, spacing: 3) {
                Toggle(
                    "Allow Local MCP Archive Access",
                    isOn: Binding(
                        get: { isMCPArchiveAccessEnabled(source.providerID) },
                        set: { enabled in onSetMCPArchiveAccess(source.providerID, enabled) }
                    )
                )
                .toggleStyle(.switch)
                .font(.callout)

                Text("Default off. Independently grants local-only, read-only MCP access for \(source.displayName) archive threads.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Actions

    private func openFullDiskAccessSettings() {
        if let onOpenFullDiskAccessSettings {
            onOpenFullDiskAccessSettings()
        } else {
            NSWorkspace.shared.open(Self.fullDiskAccessSettingsURL)
        }
    }

    private func setEnabled(_ enabled: Bool, for source: MacLocalCollectorSourceState) async {
        uiState.inlineErrorMessage = nil
        uiState.togglingIDs.insert(source.providerID)
        defer { uiState.togglingIDs.remove(source.providerID) }
        do {
            try await onSetSourceEnabled(source.providerID, enabled)
            if !enabled {
                onSetMCPArchiveAccess(source.providerID, false)
            }
            await onRefresh?()
            uiState.statusNotice = enabled
                ? "Enabled read-only local sync for \(source.displayName)."
                : "Disabled read-only local sync for \(source.displayName)."
        } catch {
            await onRefresh?()
            uiState.inlineErrorMessage = "Could not update local collector setting for \(source.displayName)."
        }
    }

    private func sync(_ source: MacLocalCollectorSourceState) async {
        uiState.inlineErrorMessage = nil
        uiState.statusNotice = nil
        uiState.localSyncingIDs.insert(source.providerID)
        defer { uiState.localSyncingIDs.remove(source.providerID) }
        do {
            let notice = try await onSyncSource(source.providerID)
            await onRefresh?()
            uiState.statusNotice = notice ?? "Synced \(source.displayName) local archive."
        } catch {
            let errorCode = LocalCollectorError.nonPIIErrorCode(from: error)
            await onRefresh?()
            uiState.inlineErrorMessage = nonPIIErrorMessage(forCode: errorCode)
        }
    }

    // MARK: - Non-PII Formatting

    private func iconName(for providerID: String) -> String {
        switch providerID.lowercased() {
        case MacLocalCollectorSourceState.messagesProviderID:
            return "message.fill"
        case MacLocalCollectorSourceState.whatsAppLocalProviderID:
            return "bubble.left.and.bubble.right.fill"
        default:
            return "internaldrive"
        }
    }

    private func subtitleText(for source: MacLocalCollectorSourceState) -> String {
        let syncPart: String
        if let lastSyncAt = source.lastSyncAt {
            syncPart = "Synced \(RelativeTimeFormat.elapsed(since: lastSyncAt))"
        } else {
            syncPart = "Never synced"
        }
        if let messages = source.lastMessagesIngested, messages > 0 {
            return "\(syncPart) · \(messages) messages"
        }
        return syncPart
    }

    private func statusBadge(
        for source: MacLocalCollectorSourceState,
        isSyncing: Bool
    ) -> (label: String, tint: Color) {
        if isSyncing {
            return ("Syncing", tokens.accent)
        }
        if let errorCode = source.lastErrorCode, !errorCode.isEmpty {
            return (badgeLabelForErrorCode(errorCode), .red)
        }
        switch source.availability {
        case .available:
            return source.isEnabled ? ("Ready", .green) : ("Off", .secondary)
        case .fullDiskAccessDenied:
            return ("FDA Needed", .orange)
        case .missingDatabase:
            return ("Not Found", .secondary)
        case .unreadable:
            return ("Unreadable", .orange)
        }
    }

    private func badgeLabelForErrorCode(_ code: String) -> String {
        switch code {
        case "full_disk_access_denied":
            return "FDA Needed"
        case "database_not_found":
            return "Not Found"
        case "database_locked":
            return "DB Busy"
        case "schema_drift":
            return "Schema Drift"
        default:
            return "Sync Issue"
        }
    }

    private func nonPIIErrorMessage(forCode code: String?) -> String {
        switch code {
        case "full_disk_access_denied":
            return "Full Disk Access is required before Notifdex can read this local database."
        case "database_not_found":
            return "Local database was not found on this Mac."
        case "database_locked":
            return "Local database is currently busy. Try again in a moment."
        case "schema_drift":
            return "Local database schema changed in a newer app version; read-only sync paused safely."
        default:
            return "Local read-only sync could not be completed. Check Full Disk Access and try again."
        }
    }
}
#endif
