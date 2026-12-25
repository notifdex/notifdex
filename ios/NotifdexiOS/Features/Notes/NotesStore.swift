import Foundation
import Observation
import struct NotifdexCore.NoteFolder
import struct NotifdexCore.PersonalNote

/// Feature-scoped observable store for Personal Notes and one-level Note Folders.
///
/// Lazily loads from `NotesRepository` only when the Notes screen becomes active (`isActive == true`)
/// and invalidates strictly on `.notes` domain events from `StoreChangeBus`.
@MainActor
@Observable
public final class NotesStore {
    public private(set) var personalNotes: [PersonalNote] = []
    public private(set) var noteFolders: [NoteFolder] = []
    public var searchText: String = ""

    public private(set) var isLoading: Bool = false
    public private(set) var hasLoaded: Bool = false
    public private(set) var isDirty: Bool = true
    public private(set) var isActive: Bool = false
    public private(set) var errorMessage: String? = nil
    public private(set) var lastToastMessage: String? = nil

    private let repository: NotesRepository
    private let changeBus: StoreChangeBus
    @ObservationIgnored private let onLocalMutation: (() -> Void)?
    @ObservationIgnored private var busTask: Task<Void, Never>?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var reloadGeneration: UInt64 = 0

    public init(
        repository: NotesRepository,
        changeBus: StoreChangeBus,
        onLocalMutation: (() -> Void)? = nil
    ) {
        self.repository = repository
        self.changeBus = changeBus
        self.onLocalMutation = onLocalMutation
        startObservingChangeBus()
    }

    public convenience init(
        service: CaptureService,
        onLocalMutation: (() -> Void)? = nil
    ) {
        self.init(
            repository: service.notesRepository,
            changeBus: service.changeBus,
            onLocalMutation: onLocalMutation
        )
    }

    deinit {
        busTask?.cancel()
        reloadTask?.cancel()
    }

    // MARK: - Derived State

    public static func filterNotes(_ notes: [PersonalNote], query: String) -> [PersonalNote] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return notes }
        return notes.filter {
            $0.title.localizedCaseInsensitiveContains(trimmed)
                || $0.body.localizedCaseInsensitiveContains(trimmed)
        }
    }

    public var filteredNotes: [PersonalNote] {
        Self.filterNotes(personalNotes, query: searchText)
    }

    public func folderName(for folderID: String?) -> String? {
        guard let folderID else { return nil }
        return noteFolders.first(where: { $0.id == folderID })?.name
    }

    // MARK: - Activation & Lazy Loading

    public func setActive(_ active: Bool) {
        isActive = active
        if active && (isDirty || !hasLoaded) && !isLoading {
            scheduleReload()
        }
    }

    public func markDirty() {
        isDirty = true
    }

    public func reloadIfNeeded() {
        guard isActive, isDirty || !hasLoaded, !isLoading else { return }
        scheduleReload()
    }

    public func reload() async {
        scheduleReload()
        while let active = reloadTask {
            await active.value
            if reloadTask == active { break }
        }
    }

    private func performReload() async {
        reloadGeneration &+= 1
        let generation = reloadGeneration
        isLoading = true
        if !hasLoaded {
            errorMessage = nil
        }
        defer {
            if reloadGeneration == generation {
                isLoading = false
            }
        }
        do {
            let snapshot = try await repository.fetchNotesSnapshot()
            guard !Task.isCancelled, reloadGeneration == generation else { return }
            personalNotes = snapshot.notes
            noteFolders = snapshot.folders
            hasLoaded = true
            isDirty = false
            errorMessage = nil
        } catch {
            guard !Task.isCancelled, reloadGeneration == generation else { return }
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Mutations

    public func savePersonalNote(
        id: String? = nil,
        folderID: String?,
        title: String,
        body: String
    ) async {
        do {
            try await repository.savePersonalNote(
                id: id,
                folderID: folderID,
                title: title,
                body: body
            )
            lastToastMessage = "Note saved."
            errorMessage = nil
            if isActive {
                await reload()
            } else {
                isDirty = true
            }
            onLocalMutation?()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func deletePersonalNote(_ id: String) async {
        do {
            try await repository.deletePersonalNote(id)
            errorMessage = nil
            if isActive {
                await reload()
            } else {
                isDirty = true
            }
            onLocalMutation?()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - StoreChangeBus Subscription

    private func startObservingChangeBus() {
        let stream = changeBus.events(matching: [.notes])
        busTask = Task { @MainActor [weak self] in
            for await _ in stream {
                guard let self, !Task.isCancelled else { break }
                self.isDirty = true
                if self.isActive {
                    self.scheduleReload()
                }
            }
        }
    }

    private func scheduleReload() {
        reloadTask?.cancel()
        isLoading = true
        reloadTask = Task { @MainActor [weak self] in
            await self?.performReload()
        }
    }
}
