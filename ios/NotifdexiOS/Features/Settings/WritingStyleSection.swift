import NotifdexArchive
import SwiftUI

/// Reusable SwiftUI `Section` for configuring local-only writing style preferences (#351).
///
/// Supports both global defaults in Settings (`scopeKey == WritingStyleProfile.globalScopeKey`)
/// and per-person overrides in `PersonProfileView` (`WritingStyleProfile.personScopeKey(personID:)`).
struct WritingStyleSection: View {
    private struct StylePreset: Identifiable {
        let id: String
        let title: String
        let instruction: String
    }

    private static let presets: [StylePreset] = [
        StylePreset(
            id: "concise_executive",
            title: "Concise & Executive",
            instruction: "Brief, direct, and professional tone. Avoid exclamation marks."
        ),
        StylePreset(
            id: "warm_casual",
            title: "Warm & Casual",
            instruction: "Warm, friendly, and conversational tone."
        ),
        StylePreset(
            id: "bullet_actions",
            title: "Bullet Action Items",
            instruction: "Concise replies structured around clear next steps and action items."
        ),
        StylePreset(
            id: "formal_direct",
            title: "Formal & Direct",
            instruction: "Formal, polite, and structured wording suitable for external partners."
        )
    ]

    private let scopeKey: String
    private let personDisplayName: String?
    private let loadProfile: @Sendable (String) async throws -> WritingStyleProfile?
    private let saveProfile: @Sendable (String, String) async throws -> WritingStyleProfile
    private let deleteProfile: @Sendable (String) async throws -> Void
    private let onToast: ((String) -> Void)?

    @State private var styleNotes = ""
    @State private var savedNotes = ""
    @State private var hasLoaded = false
    @State private var isSaving = false
    @State private var inlineError: String?

    init(
        scopeKey: String = WritingStyleProfile.globalScopeKey,
        personDisplayName: String? = nil,
        replyCoordinator: ArchiveReplyCoordinator,
        onToast: ((String) -> Void)? = nil
    ) {
        self.scopeKey = scopeKey
        self.personDisplayName = personDisplayName
        self.loadProfile = { key in
            try await replyCoordinator.writingStyleProfile(scopeKey: key)
        }
        self.saveProfile = { key, notes in
            try await replyCoordinator.saveWritingStyleProfile(scopeKey: key, styleNotes: notes)
        }
        self.deleteProfile = { key in
            try await replyCoordinator.deleteWritingStyleProfile(scopeKey: key)
        }
        self.onToast = onToast
    }

    init(
        scopeKey: String = WritingStyleProfile.globalScopeKey,
        personDisplayName: String? = nil,
        loadProfile: @escaping @Sendable (String) async throws -> WritingStyleProfile?,
        saveProfile: @escaping @Sendable (String, String) async throws -> WritingStyleProfile,
        deleteProfile: @escaping @Sendable (String) async throws -> Void,
        onToast: ((String) -> Void)? = nil
    ) {
        self.scopeKey = scopeKey
        self.personDisplayName = personDisplayName
        self.loadProfile = loadProfile
        self.saveProfile = saveProfile
        self.deleteProfile = deleteProfile
        self.onToast = onToast
    }

    private var isPersonScope: Bool {
        scopeKey != WritingStyleProfile.globalScopeKey
    }

    private var trimmedDraft: String {
        styleNotes.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasUnsavedChanges: Bool {
        trimmedDraft != savedNotes.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasSavedValue: Bool {
        !savedNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        Section {
            if !hasLoaded {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Loading writing style…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                presetsStrip

                TextField(placeholderText, text: $styleNotes, axis: .vertical)
                    .lineLimit(3...6)
                    .font(.callout)
                    .disabled(isSaving)

                HStack(spacing: 10) {
                    Button {
                        Task { await persistStyle() }
                    } label: {
                        if isSaving {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text("Saving…")
                            }
                        } else {
                            Label("Save Style", systemImage: "checkmark.circle")
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(NotifdexTheme.prussian)
                    .controlSize(.small)
                    .disabled(!hasUnsavedChanges || trimmedDraft.isEmpty || isSaving)

                    if hasSavedValue || !trimmedDraft.isEmpty {
                        Button(role: .destructive) {
                            Task { await clearStyle() }
                        } label: {
                            Text("Clear")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .disabled(isSaving)
                    }

                    Spacer(minLength: 4)

                    if hasSavedValue && !hasUnsavedChanges {
                        Label("Saved", systemImage: "checkmark")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(NotifdexTheme.celadon)
                    }
                }

                if let inlineError {
                    Text(inlineError)
                        .font(.caption)
                        .foregroundStyle(NotifdexTheme.vermilion)
                }
            }
        } header: {
            Text(sectionTitle)
        } footer: {
            Text(footerCopy)
        }
        .task(id: scopeKey) {
            await loadExistingProfile()
        }
    }

    private var presetsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Self.presets) { preset in
                    let isActive = styleNotes.localizedCaseInsensitiveContains(preset.instruction)
                    Button {
                        applyPreset(preset)
                    } label: {
                        Text(preset.title)
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                Capsule().fill(
                                    isActive
                                        ? NotifdexTheme.prussian.opacity(0.18)
                                        : Color(.secondarySystemFill)
                                )
                            )
                            .foregroundStyle(isActive ? NotifdexTheme.prussian : .primary)
                    }
                    .buttonStyle(.plain)
                    .disabled(isSaving)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var sectionTitle: String {
        if isPersonScope {
            if let name = personDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                return "Writing Style for \(name)"
            }
            return "Person Writing Style"
        }
        return "Default Writing Style"
    }

    private var placeholderText: String {
        if isPersonScope {
            return "Optional tone override for this person (e.g. casual, short replies, no jargon)…"
        }
        return "Describe your preferred reply tone (e.g. concise, warm, bullet points)…"
    }

    private var footerCopy: String {
        if isPersonScope {
            return "Overrides your default writing style for this person. Stored locally on this device for on-device reply drafting only — never sent to external servers or synced to iCloud."
        }
        return "Stored locally on this device in your private archive. Used only for on-device reply drafting and never sent to external servers or synced to iCloud."
    }

    private func applyPreset(_ preset: StylePreset) {
        inlineError = nil
        if trimmedDraft.isEmpty {
            styleNotes = preset.instruction
        } else if !styleNotes.localizedCaseInsensitiveContains(preset.instruction) {
            styleNotes = "\(trimmedDraft) \(preset.instruction)"
        }
    }

    private func loadExistingProfile() async {
        inlineError = nil
        do {
            let profile = try await loadProfile(scopeKey)
            if !Task.isCancelled {
                let notes = profile?.styleNotes ?? ""
                styleNotes = notes
                savedNotes = notes
                hasLoaded = true
            }
        } catch {
            if !Task.isCancelled {
                hasLoaded = true
                inlineError = "Could not load saved writing style."
            }
        }
    }

    private func persistStyle() async {
        let notes = trimmedDraft
        guard !notes.isEmpty else { return }
        isSaving = true
        inlineError = nil
        defer { isSaving = false }
        do {
            let saved = try await saveProfile(scopeKey, notes)
            if !Task.isCancelled {
                styleNotes = saved.styleNotes
                savedNotes = saved.styleNotes
                onToast?("Writing style saved on this device.")
            }
        } catch {
            if !Task.isCancelled {
                inlineError = "Could not save writing style."
            }
        }
    }

    private func clearStyle() async {
        isSaving = true
        inlineError = nil
        defer { isSaving = false }
        do {
            try await deleteProfile(scopeKey)
            if !Task.isCancelled {
                styleNotes = ""
                savedNotes = ""
                onToast?("Writing style cleared.")
            }
        } catch {
            if !Task.isCancelled {
                inlineError = "Could not clear writing style."
            }
        }
    }
}
