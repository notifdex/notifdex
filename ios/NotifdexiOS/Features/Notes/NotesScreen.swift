import NotifdexCore
import SwiftUI

struct NotesScreen: View {
    @Bindable var store: NotesStore
    var onToast: ((String) -> Void)? = nil
    var onDismiss: (() -> Void)? = nil

    @State private var showingEditor = false
    @State private var editingNote: PersonalNote?
    @State private var noteTitle = ""
    @State private var noteBody = ""

    var body: some View {
        NavigationStack {
            Group {
                if store.personalNotes.isEmpty {
                    switch InitialLoadEmptyState.resolve(
                        hasCompletedInitialLoad: store.hasLoaded,
                        errorMessage: store.errorMessage
                    ) {
                    case .loading:
                        VStack(spacing: 12) {
                            ProgressView()
                            Text("Loading notes…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    case .error(let message):
                        ContentUnavailableView {
                            Label("Couldn't Load Notes", systemImage: "exclamationmark.triangle")
                        } description: {
                            Text(message)
                        } actions: {
                            Button("Retry") {
                                Task { await store.reload() }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    case .empty:
                        ContentUnavailableView {
                            Label("No Notes Yet", systemImage: "note.text")
                        } description: {
                            Text("Capture quick private notes on your iPhone. With opt-in CloudKit Sync enabled, notes sync with Notifdex on your Mac.")
                        } actions: {
                            Button("New Note") {
                                openNewNote()
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                } else if store.filteredNotes.isEmpty {
                    ContentUnavailableView {
                        Label("No Matching Notes", systemImage: "magnifyingglass")
                    } description: {
                        Text("No notes match \"\(store.searchText.trimmingCharacters(in: .whitespacesAndNewlines))\".")
                    } actions: {
                        Button("Clear Search") {
                            store.searchText = ""
                        }
                        .buttonStyle(.bordered)
                    }
                } else {
                    List {
                        ForEach(store.filteredNotes) { note in
                            NotesListRow(
                                note: note,
                                folderName: store.folderName(for: note.folderID),
                                onSelect: {
                                    editingNote = note
                                    noteTitle = note.title
                                    noteBody = note.body
                                    showingEditor = true
                                },
                                onDelete: {
                                    Task { await store.deletePersonalNote(note.id) }
                                }
                            )
                        }
                    }
                    .refreshable {
                        await store.reload()
                    }
                }
            }
            .navigationTitle("Notes")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $store.searchText, prompt: "Search notes")
            .toolbar {
                if let onDismiss {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done", action: onDismiss)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        openNewNote()
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .accessibilityLabel("New Note")
                }
            }
            .sheet(isPresented: $showingEditor) {
                NoteEditorSheet(
                    isEditing: editingNote != nil,
                    noteTitle: $noteTitle,
                    noteBody: $noteBody,
                    onCancel: { showingEditor = false },
                    onSave: {
                        let targetID = editingNote?.id
                        let targetFolderID = editingNote?.folderID
                        let title = noteTitle
                        let body = noteBody
                        showingEditor = false
                        Task {
                            await store.savePersonalNote(
                                id: targetID,
                                folderID: targetFolderID,
                                title: title,
                                body: body
                            )
                            if let toast = store.lastToastMessage {
                                onToast?(toast)
                            }
                        }
                    }
                )
            }
        }
        .onAppear {
            store.setActive(true)
        }
        .onDisappear {
            store.setActive(false)
        }
    }

    private func openNewNote() {
        editingNote = nil
        noteTitle = ""
        noteBody = ""
        showingEditor = true
    }
}

private struct NotesListRow: View {
    let note: PersonalNote
    let folderName: String?
    let onSelect: () -> Void
    let onDelete: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(note.title.isEmpty ? "Untitled Note" : note.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer()
                    if let folderName {
                        Label(folderName, systemImage: "folder")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color(.secondarySystemFill)))
                            .foregroundStyle(.secondary)
                    }
                }
                Text(note.body)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Text(Date(timeIntervalSince1970: note.updatedAt).formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive, action: onDelete) {
                Label("Delete", systemImage: "trash")
            }
        }
        .contextMenu {
            Button(role: .destructive, action: onDelete) {
                Label("Delete Note", systemImage: "trash")
            }
        }
    }
}

private struct NoteEditorSheet: View {
    let isEditing: Bool
    @Binding var noteTitle: String
    @Binding var noteBody: String
    let onCancel: () -> Void
    let onSave: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                TextField("Title", text: $noteTitle)
                ZStack(alignment: .topLeading) {
                    if noteBody.isEmpty {
                        Text("Write your note…")
                            .foregroundStyle(.tertiary)
                            .padding(.top, 8)
                            .padding(.leading, 4)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $noteBody)
                        .frame(minHeight: 180)
                }
            }
            .navigationTitle(isEditing ? "Edit Note" : "New Note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: onSave)
                        .disabled(noteBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
