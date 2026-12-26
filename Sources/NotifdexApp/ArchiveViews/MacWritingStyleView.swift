#if os(macOS)
import NotifdexArchive
import SwiftUI

/// Observable editor state for `MacWritingStyleSection` (avoids `@State` per `test_macos_build_contract.py`).
@MainActor
final class MacWritingStyleState: ObservableObject {
    @Published var styleNotes: String = ""
    @Published var savedNotes: String = ""
    @Published var updatedAt: Date?
    @Published var isLoading: Bool = false
    @Published var isSaving: Bool = false
    @Published var statusNotice: String?

    var hasUnsavedChanges: Bool {
        styleNotes.trimmingCharacters(in: .whitespacesAndNewlines) != savedNotes
    }
}

/// Local-only macOS Writing Style Notes editor backed by `writing_style_profiles` (#351).
/// Used for global defaults in Settings (`"global"`) and optional per-person overrides (`"person:<id>"`).
@MainActor
struct MacWritingStyleSection: View {
    let scopeKey: String
    let title: String
    let subtitle: String
    let loadProfile: @Sendable (String) async throws -> WritingStyleProfile?
    let saveProfile: @Sendable (String, String) async throws -> WritingStyleProfile
    let deleteProfile: @Sendable (String) async throws -> Void

    @StateObject private var uiState = MacWritingStyleState()
    @Environment(\.notifdexAppearanceConfig) private var appearanceConfig
    @Environment(\.colorScheme) private var colorScheme

    private var tokens: ThemeTokens {
        ThemeTokens(theme: appearanceConfig.colorTheme, dark: colorScheme == .dark)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if uiState.isLoading || uiState.isSaving {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            ZStack(alignment: .topLeading) {
                if uiState.styleNotes.isEmpty {
                    Text("e.g., Concise, warm tone; avoid exclamation marks; suggest concrete next steps.")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $uiState.styleNotes)
                    .font(.callout)
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .frame(minHeight: 74, maxHeight: 130)
                    .disabled(uiState.isSaving)
            }
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tokens.subtleFill))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(tokens.hairline, lineWidth: 0.75))

            HStack(spacing: 8) {
                Button {
                    Task { await save() }
                } label: {
                    Label("Save Style Notes", systemImage: "checkmark")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                .controlSize(.small)
                .disabled(uiState.isSaving || !uiState.hasUnsavedChanges)

                if !uiState.savedNotes.isEmpty {
                    Button(role: .destructive) {
                        Task { await clear() }
                    } label: {
                        Text("Clear")
                            .font(.caption)
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                    .controlSize(.small)
                    .disabled(uiState.isSaving)
                }

                Spacer(minLength: 8)

                if let status = uiState.statusNotice {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if let updatedAt = uiState.updatedAt {
                    Text("Updated \(updatedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(14)
        .notifdexSurface(.card)
        .task(id: scopeKey) {
            await load()
        }
    }

    private func load() async {
        uiState.isLoading = true
        defer { uiState.isLoading = false }
        if let profile = try? await loadProfile(scopeKey), !Task.isCancelled {
            uiState.styleNotes = profile.styleNotes
            uiState.savedNotes = profile.styleNotes
            uiState.updatedAt = profile.updatedAt
        }
    }

    private func save() async {
        uiState.isSaving = true
        uiState.statusNotice = nil
        defer { uiState.isSaving = false }
        let trimmed = uiState.styleNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if trimmed.isEmpty {
                try await deleteProfile(scopeKey)
                uiState.styleNotes = ""
                uiState.savedNotes = ""
                uiState.updatedAt = nil
                uiState.statusNotice = "Cleared"
            } else {
                let saved = try await saveProfile(scopeKey, trimmed)
                uiState.styleNotes = saved.styleNotes
                uiState.savedNotes = saved.styleNotes
                uiState.updatedAt = saved.updatedAt
                uiState.statusNotice = "Saved locally"
            }
        } catch {
            uiState.statusNotice = "Could not save style notes"
        }
    }

    private func clear() async {
        uiState.isSaving = true
        uiState.statusNotice = nil
        defer { uiState.isSaving = false }
        do {
            try await deleteProfile(scopeKey)
            uiState.styleNotes = ""
            uiState.savedNotes = ""
            uiState.updatedAt = nil
            uiState.statusNotice = "Cleared"
        } catch {
            uiState.statusNotice = "Could not clear style notes"
        }
    }
}
#endif
