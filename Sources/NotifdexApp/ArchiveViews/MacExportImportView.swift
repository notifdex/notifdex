#if os(macOS)
import NotifdexArchive
import SwiftUI
import UniformTypeIdentifiers

/// Observable UI state for `MacExportImportView` (avoids `@State` per `test_macos_build_contract.py`).
@MainActor
final class MacExportImportState: ObservableObject {
    @Published var isShowingFileImporter = false
    @Published var isImporting = false
    @Published var ownerHandleHint = ""
    @Published var lastSummary: OfficialExportImportSummary?
    @Published var statusNotice: String?
    @Published var inlineErrorMessage: String?
}

/// macOS Settings view for Official Data-Portability Export Imports (LinkedIn, Instagram, WhatsApp, Discord)
/// and per-export-provider Local MCP Archive Access controls.
///
/// Privacy & safety invariants:
/// - Imports run strictly locally into `archive.sqlite`; never uploaded to iCloud.
/// - Independent default-OFF "Allow Local MCP Archive Access" toggle per export provider
///   (`linkedin_export`, `instagram_export`, `whatsapp_export`, `discord_export`).
/// - Surfaces strictly non-PII import summaries and error codes (never file paths or message text).
@MainActor
struct MacExportImportView: View {
    private static let supportedContentTypes: [UTType] = [
        .zip,
        .commaSeparatedText,
        .json,
        .plainText
    ]

    let isMCPArchiveAccessEnabled: (String) -> Bool
    let onSetMCPArchiveAccess: (String, Bool) -> Void
    let onImportExportFile: @Sendable (URL, String?) async throws -> OfficialExportImportSummary
    let onRefresh: (@MainActor () async -> Void)?

    @StateObject private var uiState = MacExportImportState()

    @Environment(\.notifdexAppearanceConfig) private var appearanceConfig
    @Environment(\.colorScheme) private var colorScheme

    init(
        isMCPArchiveAccessEnabled: @escaping (String) -> Bool = { _ in false },
        onSetMCPArchiveAccess: @escaping (String, Bool) -> Void = { _, _ in },
        onImportExportFile: @escaping @Sendable (URL, String?) async throws -> OfficialExportImportSummary,
        onRefresh: (@MainActor () async -> Void)? = nil
    ) {
        self.isMCPArchiveAccessEnabled = isMCPArchiveAccessEnabled
        self.onSetMCPArchiveAccess = onSetMCPArchiveAccess
        self.onImportExportFile = onImportExportFile
        self.onRefresh = onRefresh
    }

    private var tokens: ThemeTokens {
        ThemeTokens(theme: appearanceConfig.colorTheme, dark: colorScheme == .dark)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Official Data-Portability Export Imports")
                    .font(.headline)
                Text("Import your own official exports from LinkedIn (CSV/ZIP), Instagram (JSON/ZIP), WhatsApp (TXT/ZIP), or Discord (ZIP) into your local archive.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            importCard
            mcpExportAccessCard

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
        .fileImporter(
            isPresented: $uiState.isShowingFileImporter,
            allowedContentTypes: Self.supportedContentTypes
        ) { result in
            handleFileSelection(result)
        }
    }

    // MARK: - Import Card

    private var importCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TextField("Your name or handle (optional, marks outbound messages)", text: $uiState.ownerHandleHint)
                    .textFieldStyle(.roundedBorder)
                    .disabled(uiState.isImporting)

                Button {
                    uiState.inlineErrorMessage = nil
                    uiState.isShowingFileImporter = true
                } label: {
                    HStack(spacing: 6) {
                        if uiState.isImporting {
                            ProgressView()
                                .controlSize(.small)
                            Text("Importing…")
                        } else {
                            Label("Import Export…", systemImage: "square.and.arrow.down")
                        }
                    }
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                .disabled(uiState.isImporting)
            }

            Text("Accepted formats: .zip, .csv, .json, .txt. Archives are verified against zip-slip and size caps before reading; duplicate messages are skipped automatically.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let summary = uiState.lastSummary {
                Divider()
                    .overlay(tokens.hairline)
                summaryBanner(summary)
            }
        }
        .padding(14)
        .notifdexSurface(.card)
    }

    private func summaryBanner(_ summary: OfficialExportImportSummary) -> some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.green)

            VStack(alignment: .leading, spacing: 2) {
                Text("Imported \(summary.sourceKind.displayName) Export")
                    .font(.callout.weight(.semibold))
                Text("\(summary.conversationsImported) threads · \(summary.messagesImported) messages imported · \(summary.duplicatesSkipped) duplicates skipped")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)
        }
    }

    // MARK: - Per-Export MCP Access Card

    private var mcpExportAccessCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Allow Local MCP Archive Access for Imported Exports")
                    .font(.callout.weight(.semibold))
                Text("Default off. Independently controls read-only local MCP archive visibility per export source, separate from notification allowlists.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)

            ForEach(OfficialExportSourceKind.allCases, id: \.rawValue) { kind in
                Divider()
                    .overlay(tokens.hairline)

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(kind.displayName) Export")
                            .font(.callout)
                        Text(kind.providerID)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 8)

                    Toggle(
                        "Allow Local MCP Archive Access for \(kind.displayName)",
                        isOn: Binding(
                            get: { isMCPArchiveAccessEnabled(kind.providerID) },
                            set: { enabled in onSetMCPArchiveAccess(kind.providerID, enabled) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .notifdexSurface(.card)
    }

    // MARK: - Import Handling

    private func handleFileSelection(_ result: Result<URL, Error>) {
        switch result {
        case let .success(url):
            let trimmedHint = uiState.ownerHandleHint.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveHint = trimmedHint.isEmpty ? nil : trimmedHint

            uiState.isImporting = true
            uiState.inlineErrorMessage = nil
            uiState.statusNotice = nil

            Task {
                defer { uiState.isImporting = false }
                let didStartAccess = url.startAccessingSecurityScopedResource()
                defer {
                    if didStartAccess {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                do {
                    let summary = try await onImportExportFile(url, effectiveHint)
                    uiState.lastSummary = summary
                    uiState.statusNotice = "Imported \(summary.messagesImported) \(summary.sourceKind.displayName) messages."
                    await onRefresh?()
                } catch {
                    uiState.inlineErrorMessage = nonPIIErrorMessage(for: error)
                }
            }
        case .failure:
            uiState.inlineErrorMessage = "Could not open the selected export file. Choose a valid export archive."
        }
    }

    // MARK: - Non-PII Error Mapping

    private func nonPIIErrorMessage(for error: Error) -> String {
        if let exportError = error as? OfficialExportImportError {
            switch exportError {
            case .unsupportedFormat:
                return "Unsupported export format. Choose an official LinkedIn CSV, Instagram JSON/ZIP, WhatsApp TXT/ZIP, or Discord ZIP export."
            case .invalidArchive:
                return "The ZIP archive could not be verified. Download a fresh export and try again."
            case .zipSlipDetected:
                return "Import blocked because the archive contains an unsafe file path."
            case .archiveTooLarge:
                return "This export archive exceeds the safe local import size limit."
            case .entryTooLarge:
                return "A file inside this export exceeds the safe single-file size limit."
            case .tooManyEntries:
                return "This archive contains too many files to import safely."
            case .malformedContent:
                return "The export file could not be parsed cleanly. Confirm it is an unmodified official export."
            case .emptyExport:
                return "No messages were found in the selected export file."
            case .fileReadFailed:
                return "Could not read the selected file from disk."
            }
        }
        if error is ArchiveDatabaseError {
            return "Local archive storage could not be updated."
        }
        return "Export import could not be completed. Please verify the file and try again."
    }
}
#endif
