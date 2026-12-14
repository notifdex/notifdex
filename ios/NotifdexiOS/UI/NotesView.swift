import NotifdexCore
import SwiftUI

struct NotesView: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var showingEditor = false
    @State private var editingNote: PersonalNote?
    @State private var noteTitle = ""
    @State private var noteBody = ""

    var body: some View {
        NavigationStack {
            Group {
                if viewModel.personalNotes.isEmpty {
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
                } else if viewModel.filteredNotes.isEmpty {
                    ContentUnavailableView {
                        Label("No Matching Notes", systemImage: "magnifyingglass")
                    } description: {
                        Text("No notes match \"\(viewModel.notesSearchText.trimmingCharacters(in: .whitespacesAndNewlines))\".")
                    } actions: {
                        Button("Clear Search") {
                            viewModel.notesSearchText = ""
                        }
                        .buttonStyle(.bordered)
                    }
                } else {
                    List {
                        ForEach(viewModel.filteredNotes) { note in
                            Button {
                                editingNote = note
                                noteTitle = note.title
                                noteBody = note.body
                                showingEditor = true
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(note.title.isEmpty ? "Untitled Note" : note.title)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Spacer()
                                        if let folderName = viewModel.folderName(for: note.folderID) {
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
                                Button(role: .destructive) {
                                    viewModel.deletePersonalNote(note.id)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                            .contextMenu {
                                Button(role: .destructive) {
                                    viewModel.deletePersonalNote(note.id)
                                } label: {
                                    Label("Delete Note", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .refreshable { viewModel.reload() }
                }
            }
            .navigationTitle("Notes")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $viewModel.notesSearchText, prompt: "Search notes")
            .toolbar {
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
                    .navigationTitle(editingNote == nil ? "New Note" : "Edit Note")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { showingEditor = false }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save") {
                                viewModel.savePersonalNote(
                                    id: editingNote?.id,
                                    folderID: editingNote?.folderID,
                                    title: noteTitle,
                                    body: noteBody
                                )
                                showingEditor = false
                            }
                            .disabled(noteBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
            }
        }
    }

    private func openNewNote() {
        editingNote = nil
        noteTitle = ""
        noteBody = ""
        showingEditor = true
    }
}
