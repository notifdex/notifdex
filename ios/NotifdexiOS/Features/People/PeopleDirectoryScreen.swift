import NotifdexCore
import SwiftUI

struct PeopleDirectoryScreen: View {
    @Bindable var store: PeopleStore
    var alertActions: PersonProfileAlertActions = PersonProfileAlertActions()
    var archiveRepository: ArchiveRepository? = nil
    var replyCoordinator: ArchiveReplyCoordinator? = nil
    var onToast: ((String) -> Void)? = nil
    var captureSetupIncomplete: Bool = false
    var onOpenUtility: ((GlobalUtilityDestination) -> Void)? = nil

    @State private var navigationPath = NavigationPath()
    @State private var showingNewPersonSheet = false
    @State private var showingAppleContactsSyncSheet = false
    @State private var showingNewWorkspaceAlert = false
    @State private var newWorkspaceName = ""
    @State private var personPendingRename: PersonRecord?
    @State private var renameDraft = ""
    @State private var personPendingDelete: PersonRecord?

    var body: some View {
        NavigationStack(path: $navigationPath) {
            Group {
                switch store.displayMode {
                case .list:
                    peopleListView
                case .map:
                    VStack(spacing: 0) {
                        PeopleWorkspaceFilterBar(store: store) {
                            newWorkspaceName = ""
                            showingNewWorkspaceAlert = true
                        }
                        PeopleMapScreen(store: store) { personID in
                            navigationPath.append(personID)
                        }
                    }
                }
            }
            .navigationTitle("People")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $store.searchText, prompt: "Search people, handles, tags")
            .navigationDestination(for: String.self) { personID in
                personDestination(for: personID)
            }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("View", selection: $store.displayMode) {
                        ForEach(IOSPeopleDisplayMode.allCases) { mode in
                            Label(mode.rawValue, systemImage: mode.symbol)
                                .tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 180)
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            showingNewPersonSheet = true
                        } label: {
                            Label("New Person…", systemImage: "person.badge.plus")
                        }
                        Button {
                            newWorkspaceName = ""
                            showingNewWorkspaceAlert = true
                        } label: {
                            Label("New Workspace…", systemImage: "square.stack.badge.plus")
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add Person or Workspace")

                    Menu {
                        if store.displayMode == .list {
                            Menu {
                                Picker("Sort Contacts", selection: $store.directoryOrder) {
                                    ForEach(PeopleDirectoryOrder.allCases) { order in
                                        Label(order.title, systemImage: order.symbol).tag(order)
                                    }
                                }
                            } label: {
                                Label("Sort Contacts", systemImage: "arrow.up.arrow.down")
                            }
                        }

                        Button {
                            showingAppleContactsSyncSheet = true
                        } label: {
                            Label("Sync Apple Contacts…", systemImage: "person.crop.circle.badge.checkmark")
                        }

                        if let onOpenUtility {
                            GlobalUtilityMenuSections(
                                captureSetupIncomplete: captureSetupIncomplete,
                                onSelect: onOpenUtility
                            )
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("People options")
                }
            }
            .sheet(isPresented: $showingNewPersonSheet) {
                NewPersonSheetView(
                    store: store,
                    initialWorkspaceIDs: ContactWorkspaceSelection.initialDraftSelection(
                        activePeopleWorkspaceID: store.selectedWorkspaceID,
                        isPeopleMode: true
                    )
                )
            }
            .sheet(isPresented: $showingAppleContactsSyncSheet) {
                AppleContactsSyncSheetView(store: store)
            }
            .alert("New Workspace", isPresented: $showingNewWorkspaceAlert) {
                TextField("Workspace Name (e.g. Work, Friends)", text: $newWorkspaceName)
                Button("Create") {
                    let name = newWorkspaceName
                    Task {
                        if let createdID = await store.createWorkspace(name: name) {
                            store.selectedWorkspaceID = createdID
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
            .alert(
                "Rename Person",
                isPresented: Binding(
                    get: { personPendingRename != nil },
                    set: { if !$0 { personPendingRename = nil } }
                )
            ) {
                TextField("Display Name", text: $renameDraft)
                Button("Save") {
                    if let person = personPendingRename {
                        let draft = renameDraft
                        Task { await store.renamePerson(person.id, to: draft) }
                    }
                    personPendingRename = nil
                }
                Button("Cancel", role: .cancel) {
                    personPendingRename = nil
                }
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
                        Task { await store.deletePerson(person) }
                    }
                }
                Button("Cancel", role: .cancel) {
                    personPendingDelete = nil
                }
            } message: {
                if let person = personPendingDelete {
                    Text(store.isSyncPaired
                         ? "Deletes \(person.name), their handles, and notes attached to them across your paired iCloud devices. Captured notifications remain in Inbox (unlinked)."
                         : "Deletes \(person.name), their handles, and notes attached to them on this iPhone. Captured notifications remain in Inbox (unlinked).")
                }
            }
            .task {
                await store.activate()
            }
        }
    }

    @ViewBuilder
    private func personDestination(for personID: String) -> some View {
        if let person = store.people.first(where: { $0.id == personID }) {
            PersonProfileView(
                person: person,
                store: store,
                alertActions: alertActions,
                archiveRepository: archiveRepository,
                replyCoordinator: replyCoordinator,
                onToast: onToast
            )
        } else {
            ContentUnavailableView("Person Not Found", systemImage: "person.slash")
        }
    }

    private var peopleListView: some View {
        let sections = store.peopleDirectorySections
        return List {
            if !store.people.isEmpty {
                PeopleWorkspaceFilterBar(store: store) {
                    newWorkspaceName = ""
                    showingNewWorkspaceAlert = true
                }
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }

            if store.people.isEmpty {
                switch InitialLoadEmptyState.resolve(
                    hasCompletedInitialLoad: store.hasCompletedInitialLoad,
                    errorMessage: store.errorMessage
                ) {
                case .loading:
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Loading people…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 56)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                case .error(let message):
                    ContentUnavailableView {
                        Label("Couldn't Load People", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("Retry") {
                            Task { await store.loadDirectory() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                case .empty:
                    PeopleDirectoryOnboardingSection(
                        frequentUnlinkedSenders: store.frequentUnlinkedSenders,
                        onSyncAppleContacts: { showingAppleContactsSyncSheet = true },
                        onNewPerson: { showingNewPersonSheet = true },
                        onQuickAddSender: { sender in
                            Task {
                                if let newID = await store.quickAddFrequentSender(sender) {
                                    navigationPath.append(newID)
                                }
                            }
                        }
                    )
                }
            } else if sections.isEmpty {
                filteredEmptyState
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else {
                ForEach(sections) { section in
                    Section {
                        ForEach(section.entries) { entry in
                            NavigationLink(value: entry.person.id) {
                                PeopleDirectoryRow(entry: entry, store: store)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    personPendingDelete = entry.person
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                Button {
                                    renameDraft = entry.person.name
                                    personPendingRename = entry.person
                                } label: {
                                    Label("Rename", systemImage: "pencil")
                                }
                                .tint(NotifdexTheme.prussian)
                            }
                            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                Button {
                                    Task { await store.togglePinPerson(entry.person.id) }
                                } label: {
                                    Label(entry.pinned ? "Unpin" : "Pin", systemImage: entry.pinned ? "pin.slash" : "pin")
                                }
                                .tint(NotifdexTheme.sienna)
                            }
                            .contextMenu {
                                Button {
                                    Task { await store.togglePinPerson(entry.person.id) }
                                } label: {
                                    Label(entry.pinned ? "Unpin Contact" : "Pin Contact", systemImage: entry.pinned ? "pin.slash" : "pin")
                                }
                                Button {
                                    renameDraft = entry.person.name
                                    personPendingRename = entry.person
                                } label: {
                                    Label("Rename \(entry.person.name)…", systemImage: "pencil")
                                }
                                Button(role: .destructive) {
                                    personPendingDelete = entry.person
                                } label: {
                                    Label("Delete \(entry.person.name)…", systemImage: "trash")
                                }
                            }
                        }
                    } header: {
                        HStack(spacing: 5) {
                            if section.isPinnedSection {
                                Image(systemName: "pin.fill")
                                    .font(.caption2)
                                    .foregroundStyle(NotifdexTheme.sienna)
                            }
                            Text(section.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .refreshable { await store.loadDirectory() }
    }

    private var filteredEmptyState: some View {
        let trimmedQuery = store.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let workspaceName = store.activeWorkspace?.name

        return ContentUnavailableView {
            Label(
                trimmedQuery.isEmpty ? "No People in \(workspaceName ?? "Workspace")" : "No Matching People",
                systemImage: trimmedQuery.isEmpty ? "square.stack" : "magnifyingglass"
            )
        } description: {
            if !trimmedQuery.isEmpty, let workspaceName {
                Text("No people match \"\(trimmedQuery)\" in \(workspaceName).")
            } else if !trimmedQuery.isEmpty {
                Text("No people match \"\(trimmedQuery)\".")
            } else if let workspaceName {
                Text("Add someone to \(workspaceName) or switch back to All People.")
            } else {
                Text("No people match the current filter.")
            }
        } actions: {
            HStack(spacing: 10) {
                if !trimmedQuery.isEmpty {
                    Button("Clear Search") {
                        store.searchText = ""
                    }
                    .buttonStyle(.bordered)
                }
                if store.selectedWorkspaceID != nil {
                    Button("All People") {
                        store.selectedWorkspaceID = nil
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
    }

}
