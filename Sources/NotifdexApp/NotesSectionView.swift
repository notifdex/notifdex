#if os(macOS)
import AppKit
import SwiftUI
import NotifdexCore
import NotifdexMac

extension WorkflowView {
    var notebook: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Notebook", selection: $model.noteCollection) {
                ForEach(NoteCollection.allCases) { collection in
                    Text(collection.rawValue).tag(collection)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(!ready || model.busy)

            if model.noteCollection == .mine {
                HStack {
                    Picker("Folder", selection: $model.notebookFolder) {
                        Text("All Notes").tag(NoteFolderFilter.all)
                        Text("Unfiled").tag(NoteFolderFilter.unfiled)
                        ForEach(model.noteFolders) { folder in
                            Text(folder.name).tag(NoteFolderFilter.folder(folder.id))
                        }
                    }
                    .frame(maxWidth: 220)
                    Button("New folder…") { model.openFolderEditor() }
                    if let folder = model.noteFolders.first(where: { $0.id == model.notebookFolder.folderID }) {
                        Button("Edit folder…") { model.openFolderEditor(folder) }
                    }
                    Spacer()
                    Button("New note…") { model.openPersonalNote() }
                }
                let notes = model.personalNotes.filter { model.notebookFolder.includes($0.folderID) }
                List(notes) { note in
                    notebookRow(title: note.title, body: note.body, updatedAt: note.updatedAt) {
                        model.openPersonalNote(note)
                    }
                }
                .notifdexSurface(.inboxList)
                .overlay {
                    if notes.isEmpty { Text("No notes here yet.").foregroundStyle(.secondary).allowsHitTesting(false) }
                }
            } else {
                HStack {
                    Picker("Person", selection: $model.notebookPersonID) {
                        Text("Choose a person").tag(nil as String?)
                        ForEach(model.people) { person in Text(person.name).tag(Optional(person.id)) }
                    }
                    .frame(maxWidth: 280)
                    Spacer()
                    if let person = model.people.first(where: { $0.id == model.notebookPersonID }) {
                        Button("New note…") { model.openNote(personID: person.id, name: person.name) }
                    }
                }
                let notes = model.displayedNotebookPeopleNotes
                List(notes) { note in
                    notebookRow(title: note.title, body: note.body, updatedAt: note.updatedAt) {
                        if let person = model.people.first(where: { $0.id == model.notebookPersonID }) {
                            model.openNote(personID: person.id, name: person.name, note: note)
                        }
                    }
                }
                .notifdexSurface(.inboxList)
                .overlay {
                    if notes.isEmpty {
                        Text(model.notebookPersonID == nil ? "Choose a person to see their notes." : "No notes for this person yet.")
                            .foregroundStyle(.secondary)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
        .disabled(!ready || model.busy)
    }

    private func notebookRow(title: String, body: String, updatedAt: Double, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title.isEmpty ? "Untitled" : title).font(.headline).lineLimit(1)
                    Text(body).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Text(Date(timeIntervalSince1970: updatedAt), style: .date)
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Color.clear)
    }
}

@MainActor
struct NoteEditor: View {
    @ObservedObject var model: WorkflowModel
    let draft: NoteDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(draft.personName.map { "Note for \($0)" } ?? "My Note")
                .font(.headline)
            TextField("Title", text: $model.noteTitle)
            if draft.personID == nil {
                Picker("Folder", selection: $model.noteFolderID) {
                    Text("Unfiled").tag(nil as String?)
                    ForEach(model.noteFolders) { folder in Text(folder.name).tag(Optional(folder.id)) }
                }
            }
            TextEditor(text: $model.noteBody)
                .font(.body)
                .accessibilityLabel("Note")
                .frame(minHeight: 120)
                .disabled(model.busy)
            if let error = model.sheetError {
                Text(error).foregroundStyle(.red)
            }
            HStack {
                if draft.noteID != nil {
                    Button("Delete Note…", role: .destructive) { model.confirmingNoteDeletion = true }
                }
                Spacer()
                Button("Cancel") { model.noteDraft = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { model.saveNote(draft) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.noteBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .disabled(model.busy)
        }
        .padding()
        .frame(minWidth: 380)
        .interactiveDismissDisabled(model.busy)
        .alert("Delete this note?", isPresented: $model.confirmingNoteDeletion) {
            Button("Delete", role: .destructive) { model.deleteNote(draft) }
            Button("Cancel", role: .cancel) {}
        }
    }
}
@MainActor
struct FolderEditor: View {
    @ObservedObject var model: WorkflowModel
    let draft: FolderDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(draft.folderID == nil ? "New folder" : "Edit folder").font(.headline)
            TextField("Folder name", text: $model.folderName)
            if let error = model.sheetError {
                Text(error).foregroundStyle(.red)
            }
            HStack {
                if draft.folderID != nil {
                    Button("Delete folder…", role: .destructive) { model.confirmingFolderDeletion = true }
                }
                Spacer()
                Button("Cancel") { model.folderDraft = nil }.keyboardShortcut(.cancelAction)
                Button("Save") { model.saveFolder(draft) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.folderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding()
        .frame(minWidth: 380)
        .disabled(model.busy)
        .interactiveDismissDisabled(model.busy)
        .alert("Delete this folder?", isPresented: $model.confirmingFolderDeletion) {
            Button("Delete folder", role: .destructive) { model.deleteFolder(draft) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its notes will move to Unfiled.")
        }
    }
}
#endif
