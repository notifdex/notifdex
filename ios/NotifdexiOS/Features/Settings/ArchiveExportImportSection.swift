import NotifdexArchive
import SwiftUI
import UniformTypeIdentifiers

/// Focused iOS Settings `Section` for Official Data-Portability Export Imports.
///
/// Supports user-exported archives from LinkedIn (CSV/ZIP), Instagram (JSON/ZIP),
/// WhatsApp (TXT/ZIP), and Discord (ZIP). Imports run strictly locally on this device
/// via an injected importer closure and surface strictly non-PII summary/error text.
struct ArchiveExportImportSection: View {
    private static let supportedContentTypes: [UTType] = [
        .zip,
        .commaSeparatedText,
        .json,
        .plainText
    ]

    let archiveRepository: ArchiveRepository
    let importer: @Sendable (URL, ArchiveStore, String?) throws -> OfficialExportImportSummary
    let onToast: ((String) -> Void)?

    @State private var isShowingFileImporter = false
    @State private var isImporting = false
    @State private var ownerHandleHint = ""
    @State private var lastSummary: OfficialExportImportSummary?
    @State private var inlineErrorMessage: String?

    init(
        archiveRepository: ArchiveRepository,
        importer: @escaping @Sendable (URL, ArchiveStore, String?) throws -> OfficialExportImportSummary,
        onToast: ((String) -> Void)? = nil
    ) {
        self.archiveRepository = archiveRepository
        self.importer = importer
        self.onToast = onToast
    }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("Import Official Data Exports")
                    .font(.subheadline.weight(.medium))
                Text("Bring your own official account exports from LinkedIn (CSV/ZIP), Instagram (JSON/ZIP), WhatsApp (TXT/ZIP), or Discord (ZIP) into your local conversation archive.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2)

            TextField("Your name or handle (optional, marks sent messages)", text: $ownerHandleHint)
                .font(.callout)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(isImporting)

            Button {
                inlineErrorMessage = nil
                isShowingFileImporter = true
            } label: {
                HStack(spacing: 6) {
                    if isImporting {
                        ProgressView()
                            .controlSize(.small)
                        Text("Importing export…")
                            .font(.subheadline.weight(.semibold))
                    } else {
                        Label("Import Export File…", systemImage: "square.and.arrow.down")
                            .font(.subheadline.weight(.semibold))
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(NotifdexTheme.prussian)
            .disabled(isImporting)

            if let summary = lastSummary {
                summaryRow(summary)
            }

            if let inlineErrorMessage {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(NotifdexTheme.vermilion)
                        .padding(.top, 1)
                    Text(inlineErrorMessage)
                        .font(.caption)
                        .foregroundStyle(NotifdexTheme.vermilion)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("Official Export Imports")
        } footer: {
            Text("Parsed and stored strictly locally on this device. Imported messages are deduplicated automatically and never uploaded to iCloud or external servers.")
        }
        .fileImporter(
            isPresented: $isShowingFileImporter,
            allowedContentTypes: Self.supportedContentTypes
        ) { result in
            handleFileSelection(result)
        }
    }

    // MARK: - Subviews

    private func summaryRow(_ summary: OfficialExportImportSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(NotifdexTheme.celadon)
                Text("Imported \(summary.sourceKind.displayName) Export")
                    .font(.subheadline.weight(.semibold))
            }

            HStack(spacing: 12) {
                statPill(label: "Threads", value: summary.conversationsImported)
                statPill(label: "Messages", value: summary.messagesImported)
                statPill(label: "Duplicates Skipped", value: summary.duplicatesSkipped)
            }
        }
        .padding(.vertical, 4)
    }

    private func statPill(label: String, value: Int) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("\(value)")
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(.primary)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Import Action

    private func handleFileSelection(_ result: Result<URL, Error>) {
        switch result {
        case let .success(url):
            let hint = ownerHandleHint.trimmingCharacters(in: .whitespacesAndNewlines)
            isImporting = true
            inlineErrorMessage = nil
            Task {
                defer { isImporting = false }
                do {
                    let summary = try await archiveRepository.importOfficialExport(
                        from: url,
                        ownerHandleHint: hint.isEmpty ? nil : hint,
                        importer: importer
                    )
                    if !Task.isCancelled {
                        lastSummary = summary
                        onToast?("Imported \(summary.messagesImported) \(summary.sourceKind.displayName) messages.")
                    }
                } catch {
                    if !Task.isCancelled {
                        inlineErrorMessage = nonPIIErrorMessage(for: error)
                    }
                }
            }
        case .failure:
            inlineErrorMessage = "Could not open the selected export file. Please choose a valid archive."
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
        return "Import could not be completed. Please verify the file and try again."
    }
}
