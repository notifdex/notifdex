import Foundation
import NotifdexCore

public struct NotesSnapshot: @unchecked Sendable {
    public let notes: [PersonalNote]
    public let folders: [NoteFolder]

    public init(notes: [PersonalNote], folders: [NoteFolder]) {
        self.notes = notes
        self.folders = folders
    }
}

/// Async domain repository for Personal Notes and one-level Note Folders CRUD.
public final class NotesRepository: @unchecked Sendable {
    private let coordinator: DatabaseCoordinator
    private let changeBus: StoreChangeBus

    public init(coordinator: DatabaseCoordinator, changeBus: StoreChangeBus) {
        self.coordinator = coordinator
        self.changeBus = changeBus
    }

    public func fetchNotesSnapshot() async throws -> NotesSnapshot {
        try await coordinator.read(domain: .notes) { store in
            let notes = try store.personalNotes()
            let folders = try store.noteFolders()
            return NotesSnapshot(notes: notes, folders: folders)
        }
    }

    public func savePersonalNote(
        id: String? = nil,
        folderID: String?,
        title: String,
        body: String
    ) async throws {
        let now = Date().timeIntervalSince1970
        try await coordinator.write { store, _ in
            _ = try store.savePersonalNote(id, folderID: folderID, title: title, body: body, at: now)
        }
        changeBus.publish([.notes])
    }

    public func deletePersonalNote(_ id: String) async throws {
        try await coordinator.write { store, _ in
            try store.deletePersonalNote(id)
        }
        changeBus.publish([.notes])
    }
}
