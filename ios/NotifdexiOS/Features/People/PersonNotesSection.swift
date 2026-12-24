import NotifdexCore
import SwiftUI

struct PersonNotesSection: View {
    let personID: String
    let notes: [PersonNote]
    let onAddNote: () -> Void
    let onDeleteNote: (String) -> Void

    var body: some View {
        Section("Notes") {
            if notes.isEmpty {
                Text("No notes yet.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(notes) { note in
                    VStack(alignment: .leading, spacing: 4) {
                        if !note.title.isEmpty {
                            Text(note.title)
                                .font(.subheadline.weight(.semibold))
                        }
                        Text(note.body)
                            .font(.subheadline)
                        Text(Date(timeIntervalSince1970: note.updatedAt).formatted(date: .abbreviated, time: .shortened))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            onDeleteNote(note.id)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    .contextMenu {
                        Button(role: .destructive) {
                            onDeleteNote(note.id)
                        } label: {
                            Label("Delete Note", systemImage: "trash")
                        }
                    }
                }
            }
            Button(action: onAddNote) {
                Label("Add Note", systemImage: "square.and.pencil")
            }
        }
    }
}

struct AddPersonNoteSheet: View {
    let personName: String
    let onSave: (String, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var noteTitle = ""
    @State private var noteBody = ""

    var body: some View {
        NavigationStack {
            Form {
                TextField("Title (optional)", text: $noteTitle)
                ZStack(alignment: .topLeading) {
                    if noteBody.isEmpty {
                        Text("Write a note about \(personName)…")
                            .foregroundStyle(.tertiary)
                            .padding(.top, 8)
                            .padding(.leading, 4)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $noteBody)
                        .frame(minHeight: 140)
                }
            }
            .navigationTitle("Note for \(personName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(noteTitle, noteBody)
                        dismiss()
                    }
                    .disabled(noteBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
