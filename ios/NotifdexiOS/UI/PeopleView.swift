import NotifdexCore
import SwiftUI

struct PeopleView: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var showingNewPerson = false
    @State private var newName = ""
    @State private var personPendingDelete: PersonRecord?

    var body: some View {
        NavigationStack {
            List(viewModel.filteredPeople) { person in
                NavigationLink(value: person.id) {
                    HStack(spacing: 12) {
                        Circle()
                            .fill(NotifdexTheme.prussian.opacity(0.16))
                            .frame(width: 34, height: 34)
                            .overlay(
                                Text(String(person.name.prefix(1)).uppercased())
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NotifdexTheme.prussian)
                            )
                        Text(person.name)
                            .font(.body.weight(.medium))
                    }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        personPendingDelete = person
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
                .contextMenu {
                    Button(role: .destructive) {
                        personPendingDelete = person
                    } label: {
                        Label("Delete \(person.name)…", systemImage: "trash")
                    }
                }
            }
            .refreshable { viewModel.reload() }
            .overlay {
                if viewModel.people.isEmpty {
                    ContentUnavailableView {
                        Label("No People Yet", systemImage: "person.2")
                    } description: {
                        Text("Link alerts across X, Gmail, WeChat, and Messages to a person to keep their timeline and notes together.")
                    } actions: {
                        Button("New Person") {
                            newName = ""
                            showingNewPerson = true
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else if viewModel.filteredPeople.isEmpty {
                    ContentUnavailableView {
                        Label("No Matching People", systemImage: "magnifyingglass")
                    } description: {
                        Text("No people match \"\(viewModel.peopleSearchText.trimmingCharacters(in: .whitespacesAndNewlines))\".")
                    } actions: {
                        Button("Clear Search") {
                            viewModel.peopleSearchText = ""
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            .navigationTitle("People")
            .searchable(text: $viewModel.peopleSearchText, prompt: "Search people")
            .navigationDestination(for: String.self) { personID in
                if let person = viewModel.people.first(where: { $0.id == personID }) {
                    PersonProfileView(person: person, viewModel: viewModel)
                } else {
                    ContentUnavailableView("Person Not Found", systemImage: "person.slash")
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        newName = ""
                        showingNewPerson = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .alert("New Person", isPresented: $showingNewPerson) {
                TextField("Display Name", text: $newName)
                Button("Create") {
                    viewModel.createPerson(name: newName)
                }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog(
                personPendingDelete.map { "Delete \($0.name)?" } ?? "Delete person?",
                isPresented: Binding(
                    get: { personPendingDelete != nil },
                    set: { if !$0 { personPendingDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let person = personPendingDelete {
                    Button("Delete \(person.name)", role: .destructive) {
                        personPendingDelete = nil
                        viewModel.deletePerson(person)
                    }
                }
                Button("Cancel", role: .cancel) {
                    personPendingDelete = nil
                }
            } message: {
                if let person = personPendingDelete {
                    Text(viewModel.isSyncPaired
                         ? "Deletes \(person.name), their handles, and notes attached to them across your paired iCloud devices. Captured notifications remain in Inbox (unlinked)."
                         : "Deletes \(person.name), their handles, and notes attached to them on this iPhone. Captured notifications remain in Inbox (unlinked).")
                }
            }
        }
    }
}

private struct PersonProfileView: View {
    let person: PersonRecord
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var showingAddNote = false
    @State private var noteTitle = ""
    @State private var noteBody = ""
    @State private var inspectedAlert: HybridInboxItem?
    @State private var confirmingDeletePerson = false
    @State private var workspaces: [WorkspaceRecord] = []
    @State private var identities: [PersonIdentity] = []
    @State private var notes: [PersonNote] = []
    @State private var alerts: [HybridInboxItem] = []

    var body: some View {
        List {
            if !workspaces.isEmpty {
                Section("Workspaces") {
                    ForEach(workspaces) { workspace in
                        Label(workspace.name, systemImage: "square.stack.fill")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(NotifdexTheme.prussian)
                    }
                }
            }

            if !identities.isEmpty {
                Section("Handles & Identities") {
                    ForEach(identities) { identity in
                        LabeledContent {
                            Text(identity.identifier)
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                        } label: {
                            Label(identity.platform, systemImage: NotifdexTheme.symbol(for: identity.platform))
                                .foregroundStyle(NotifdexTheme.color(for: identity.platform))
                        }
                    }
                }
            }

            Section {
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
                                viewModel.deletePersonNote(note.id, personID: person.id)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                        .contextMenu {
                            Button(role: .destructive) {
                                viewModel.deletePersonNote(note.id, personID: person.id)
                            } label: {
                                Label("Delete Note", systemImage: "trash")
                            }
                        }
                    }
                }
                Button {
                    noteTitle = ""
                    noteBody = ""
                    showingAddNote = true
                } label: {
                    Label("Add Note", systemImage: "square.and.pencil")
                }
            } header: {
                Text("Notes")
            }

            Section("Linked Alerts (\(alerts.count))") {
                if alerts.isEmpty {
                    Text("No linked notifications yet.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(alerts) { item in
                        let entry = item.primary
                        Button {
                            inspectedAlert = item
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(entry.app)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(NotifdexTheme.color(for: entry.app))
                                    ForEach(item.provenanceBadges, id: \.self) { badge in
                                        Text(badge)
                                            .font(.caption2.weight(.medium))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Capsule().fill(Color(.secondarySystemFill)))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(Date(timeIntervalSince1970: entry.capturedAt), style: .relative)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Text(entry.title.isEmpty ? entry.app : entry.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text(entry.body.isEmpty ? "No message body exposed" : entry.body)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(3)
                            }
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            Section {
                Button(role: .destructive) {
                    confirmingDeletePerson = true
                } label: {
                    Label("Delete \(person.name)…", systemImage: "trash")
                }
            }
        }
        .navigationTitle(person.name)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "Delete \(person.name)?",
            isPresented: $confirmingDeletePerson,
            titleVisibility: .visible
        ) {
            Button("Delete \(person.name)", role: .destructive) {
                viewModel.deletePerson(person)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(viewModel.isSyncPaired
                 ? "Deletes \(person.name), their handles, and notes attached to them across your paired iCloud devices. Captured notifications remain in Inbox (unlinked)."
                 : "Deletes \(person.name), their handles, and notes attached to them on this iPhone. Captured notifications remain in Inbox (unlinked).")
        }
        .task(id: "\(person.id):\(viewModel.dataRevision)") {
            await loadProfile()
        }
        .sheet(item: $inspectedAlert) { item in
            HybridNotificationDetailSheet(item: item, viewModel: viewModel)
        }
        .sheet(isPresented: $showingAddNote) {
            NavigationStack {
                Form {
                    TextField("Title (optional)", text: $noteTitle)
                    ZStack(alignment: .topLeading) {
                        if noteBody.isEmpty {
                            Text("Write a note about \(person.name)…")
                                .foregroundStyle(.tertiary)
                                .padding(.top, 8)
                                .padding(.leading, 4)
                                .allowsHitTesting(false)
                        }
                        TextEditor(text: $noteBody)
                            .frame(minHeight: 140)
                    }
                }
                .navigationTitle("Note for \(person.name)")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showingAddNote = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            viewModel.addPersonNote(personID: person.id, title: noteTitle, body: noteBody)
                            showingAddNote = false
                        }
                        .disabled(noteBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }

    private func loadProfile() async {
        let service = viewModel.service
        let personID = person.id
        let allWorkspaces = viewModel.workspaces
        let loaded = await Task.detached(priority: .userInitiated) {
            let wsIDs = (try? service.workspaceIDs(for: personID)) ?? []
            let ws = allWorkspaces.filter { wsIDs.contains($0.id) }
            let ids = (try? service.identities(for: personID)) ?? []
            let personNotes = (try? service.personNotes(for: personID)) ?? []
            let linkedAlerts = (try? service.hybridAlerts(for: personID)) ?? []
            return (ws, ids, personNotes, linkedAlerts)
        }.value
        guard !Task.isCancelled else { return }
        workspaces = loaded.0
        identities = loaded.1
        notes = loaded.2
        alerts = loaded.3
    }
}
