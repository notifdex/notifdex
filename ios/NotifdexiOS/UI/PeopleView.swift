import NotifdexCore
import SwiftUI
import UIKit

struct PeopleView: View {
    @ObservedObject var viewModel: AppViewModel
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
                switch viewModel.peopleDisplayMode {
                case .list:
                    peopleListView
                case .map:
                    VStack(spacing: 0) {
                        workspaceFilterBar
                        PeopleMapView(viewModel: viewModel) { personID in
                            navigationPath.append(personID)
                        }
                    }
                }
            }
            .navigationTitle("People")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $viewModel.peopleSearchText, prompt: "Search people, handles, tags")
            .navigationDestination(for: String.self) { personID in
                personDestination(for: personID)
            }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("View", selection: $viewModel.peopleDisplayMode) {
                        ForEach(IOSPeopleDisplayMode.allCases) { mode in
                            Label(mode.rawValue, systemImage: mode.symbol)
                                .tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 180)
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    if viewModel.peopleDisplayMode == .list {
                        Menu {
                            Picker("Sort Contacts", selection: $viewModel.peopleDirectoryOrder) {
                                ForEach(PeopleDirectoryOrder.allCases) { order in
                                    Label(order.title, systemImage: order.symbol).tag(order)
                                }
                            }
                        } label: {
                            Image(systemName: "arrow.up.arrow.down")
                        }
                        .accessibilityLabel("Sort Contacts")
                    }

                    Menu {
                        Button {
                            showingAppleContactsSyncSheet = true
                        } label: {
                            Label("Sync Apple Contacts…", systemImage: "person.crop.circle.badge.checkmark")
                        }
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
                }
            }
            .sheet(isPresented: $showingNewPersonSheet) {
                NewPersonSheet(
                    viewModel: viewModel,
                    initialWorkspaceIDs: ContactWorkspaceSelection.initialDraftSelection(
                        activePeopleWorkspaceID: viewModel.selectedWorkspaceID,
                        isPeopleMode: true
                    )
                )
            }
            .sheet(isPresented: $showingAppleContactsSyncSheet) {
                IOSAppleContactsSyncSheet(viewModel: viewModel)
            }
            .alert("New Workspace", isPresented: $showingNewWorkspaceAlert) {
                TextField("Workspace Name (e.g. Work, Friends)", text: $newWorkspaceName)
                Button("Create") {
                    let name = newWorkspaceName
                    Task {
                        if let createdID = await viewModel.createWorkspaceAsync(name: name) {
                            viewModel.selectedWorkspaceID = createdID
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
                        viewModel.renamePerson(person.id, to: renameDraft)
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

    @ViewBuilder
    private func personDestination(for personID: String) -> some View {
        if let person = viewModel.people.first(where: { $0.id == personID }) {
            PersonProfileView(person: person, viewModel: viewModel)
        } else {
            ContentUnavailableView("Person Not Found", systemImage: "person.slash")
        }
    }

    private var peopleListView: some View {
        let sections = viewModel.peopleDirectorySections
        return List {
            if !viewModel.people.isEmpty {
                workspaceFilterBar
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            if viewModel.people.isEmpty {
                peopleEmptyOnboardingSection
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
                                personRow(entry)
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
                                    viewModel.togglePinPerson(entry.person.id)
                                } label: {
                                    Label(entry.pinned ? "Unpin" : "Pin", systemImage: entry.pinned ? "pin.slash" : "pin")
                                }
                                .tint(NotifdexTheme.sienna)
                            }
                            .contextMenu {
                                Button {
                                    viewModel.togglePinPerson(entry.person.id)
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
        .refreshable { viewModel.reload() }
    }

    @ViewBuilder
    private var peopleEmptyOnboardingSection: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(NotifdexTheme.prussian.opacity(0.14))
                    .frame(width: 60, height: 60)
                Image(systemName: "person.2.crop.square.stack")
                    .font(.system(size: 26))
                    .foregroundStyle(NotifdexTheme.prussian)
            }
            Text("Your Contact Book")
                .font(.title2.weight(.semibold))
            Text("Keep people, handles, notes, and their notification history together in one local-first directory.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
            Button {
                showingAppleContactsSyncSheet = true
            } label: {
                Label("Sync Apple Contacts", systemImage: "person.crop.circle.badge.checkmark")
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 4)

            Button {
                showingNewPersonSheet = true
            } label: {
                Label("New Person", systemImage: "person.badge.plus")
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)

        if !viewModel.frequentUnlinkedSenders.isEmpty {
            Section {
                ForEach(viewModel.frequentUnlinkedSenders) { sender in
                    HStack(spacing: 12) {
                        Circle()
                            .fill(NotifdexTheme.prussian.opacity(0.14))
                            .frame(width: 36, height: 36)
                            .overlay(
                                Text(ContactSuggestions.initials(for: sender.title))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NotifdexTheme.prussian)
                            )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(sender.title)
                                .font(.body.weight(.medium))
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                Text(sender.app)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().fill(NotifdexTheme.prussian.opacity(0.12)))
                                    .foregroundStyle(NotifdexTheme.prussian)
                                Text(sender.alertCount == 1 ? "1 alert" : "\(sender.alertCount) alerts")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 8)
                        Button {
                            Task {
                                if let newID = await viewModel.quickAddFrequentSender(sender) {
                                    navigationPath.append(newID)
                                }
                            }
                        } label: {
                            Label("Add", systemImage: "plus")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("Frequent people from your notifications")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var workspaceFilterBar: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    FilterChip(
                        title: "All People",
                        count: viewModel.people.count,
                        color: NotifdexTheme.prussian,
                        isSelected: viewModel.selectedWorkspaceID == nil
                    ) {
                        viewModel.selectedWorkspaceID = nil
                    }

                    ForEach(Array(viewModel.workspaces.enumerated()), id: \.element.id) { index, workspace in
                        let palette = PeopleMapView.workspacePalette
                        FilterChip(
                            title: workspace.name,
                            count: viewModel.workspaceMemberCount(workspace.id),
                            color: palette[index % palette.count],
                            isSelected: viewModel.selectedWorkspaceID == workspace.id
                        ) {
                            if viewModel.selectedWorkspaceID == workspace.id {
                                viewModel.selectedWorkspaceID = nil
                            } else {
                                viewModel.selectedWorkspaceID = workspace.id
                            }
                        }
                    }

                    Button {
                        newWorkspaceName = ""
                        showingNewWorkspaceAlert = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                                .font(.caption.weight(.semibold))
                            Text("Workspace")
                                .font(.subheadline.weight(.medium))
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(
                            Capsule()
                                .strokeBorder(Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                        )
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            Divider()
        }
    }

    private var filteredEmptyState: some View {
        let trimmedQuery = viewModel.peopleSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let workspaceName = viewModel.activeWorkspace?.name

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
                        viewModel.peopleSearchText = ""
                    }
                    .buttonStyle(.bordered)
                }
                if viewModel.selectedWorkspaceID != nil {
                    Button("All People") {
                        viewModel.selectedWorkspaceID = nil
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private func personRow(_ entry: PeopleDirectoryEntry) -> some View {
        HStack(spacing: 12) {
            ContactAvatarView(
                personID: entry.person.id,
                initials: entry.initials,
                size: 38,
                fillOpacity: entry.pinned ? 0.22 : 0.14,
                font: .subheadline.weight(.semibold),
                cache: viewModel.contactAvatarCache,
                cacheRevision: viewModel.avatarCacheRevision
            )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(entry.person.name)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    if entry.pinned {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(NotifdexTheme.sienna)
                    }
                }

                if !entry.workspaceNames.isEmpty || !entry.category.isEmpty {
                    HStack(spacing: 6) {
                        if !entry.category.isEmpty {
                            Text(entry.category)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        ForEach(entry.workspaceNames.prefix(2), id: \.self) { name in
                            Text(name)
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(NotifdexTheme.prussian.opacity(0.12)))
                                .foregroundStyle(NotifdexTheme.prussian)
                        }
                        if entry.workspaceNames.count > 2 {
                            Text("+\(entry.workspaceNames.count - 2)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if let primaryHandle = entry.primaryHandle {
                    Text(primaryHandle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            VStack(alignment: .trailing, spacing: 3) {
                if let lastAt = entry.lastInteractionAt {
                    Text(Date(timeIntervalSince1970: lastAt).formatted(.relative(presentation: .named)))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let topApp = entry.topApp {
                    Text(topApp)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.secondary.opacity(0.12)))
                }
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Person Profile View

struct PersonProfileView: View {
    let person: PersonRecord
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var showingAddNote = false
    @State private var noteTitle = ""
    @State private var noteBody = ""
    @State private var showingWorkspacesSheet = false
    @State private var showingAddHandleSheet = false
    @State private var showingRenameAlert = false
    @State private var renameDraft = ""
    @State private var showingCustomCategoryAlert = false
    @State private var customCategoryDraft = ""
    @State private var inspectedAlert: HybridInboxItem?
    @State private var confirmingDeletePerson = false
    @State private var showingRelationshipSettings = false
    @State private var showingMergeSheet = false
    @State private var dismissedMergeSuggestion = false

    @State private var workspaces: [WorkspaceRecord] = []
    @State private var identities: [PersonIdentity] = []
    @State private var matchRules: [PersonMatchRule] = []
    @State private var notes: [PersonNote] = []
    @State private var alerts: [HybridInboxItem] = []
    @State private var relationshipProfile: RelationshipProfile?

    private static let categoryPresets = ["Friend", "Family", "Coworker", "Founder", "Client", "Investor"]

    private var livePerson: PersonRecord {
        viewModel.people.first(where: { $0.id == person.id }) ?? person
    }

    private var relationshipNode: RelationshipNode? {
        viewModel.relationshipNode(for: person.id)
    }

    private var channelGroups: [PersonChannelGroup] {
        PersonChannels.groups(identities: identities, matchRules: matchRules)
    }

    var body: some View {
        List {
            profileHeroSection
            channelsSection
            linkedAlertsSection
            notesSection
            workspacesSection
            relationshipSection

            Section {
                if livePerson.isAppleContact || !livePerson.sourceOrigin.isEmpty {
                    let originSuffix = livePerson.sourceOrigin.isEmpty ? "" : " · \(livePerson.sourceOrigin)"
                    Label("Synced from Apple Contacts\(originSuffix)", systemImage: "person.crop.circle.badge.checkmark")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Button("Unlink from Apple Contacts") {
                        let personID = livePerson.id
                        Task {
                            await viewModel.unlinkAppleContact(for: personID)
                        }
                    }
                }

                if !dismissedMergeSuggestion,
                   let candidate = AppleContactsSyncPlanner.suggestedMergeCandidate(
                       for: livePerson,
                       allPeople: viewModel.people,
                       identitiesByPerson: viewModel.identitiesByPerson
                   ) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Matches “\(candidate.name)” from Apple Contacts")
                                .font(.subheadline.weight(.medium))
                            Text("Combine notes, alerts, and handles into one profile.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Merge") {
                            let sourceID = candidate.id
                            let targetID = livePerson.id
                            Task {
                                await viewModel.mergePerson(sourceID: sourceID, intoTargetID: targetID)
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                }

                Button {
                    showingMergeSheet = true
                } label: {
                    Label("Merge with another person…", systemImage: "arrow.triangle.merge")
                }

                Button(role: .destructive) {
                    confirmingDeletePerson = true
                } label: {
                    Label("Delete \(livePerson.name)…", systemImage: "trash")
                }
            }
        }
        .navigationTitle(livePerson.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Rename") {
                    renameDraft = livePerson.name
                    showingRenameAlert = true
                }
            }
        }
        .alert("Rename Person", isPresented: $showingRenameAlert) {
            TextField("Display Name", text: $renameDraft)
            Button("Save") {
                viewModel.renamePerson(livePerson.id, to: renameDraft)
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Relationship Category", isPresented: $showingCustomCategoryAlert) {
            TextField("Category (e.g. Mentor, Neighbor)", text: $customCategoryDraft)
            Button("Save") {
                updateRelationship(category: customCategoryDraft)
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "Delete \(livePerson.name)?",
            isPresented: $confirmingDeletePerson,
            titleVisibility: .visible
        ) {
            Button("Delete \(livePerson.name)", role: .destructive) {
                viewModel.deletePerson(livePerson)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(viewModel.isSyncPaired
                 ? "Deletes \(livePerson.name), their handles, and notes attached to them across your paired iCloud devices. Captured notifications remain in Inbox (unlinked)."
                 : "Deletes \(livePerson.name), their handles, and notes attached to them on this iPhone. Captured notifications remain in Inbox (unlinked).")
        }
        .task(id: "\(person.id):\(viewModel.dataRevision)") {
            await loadProfile()
        }
        .sheet(item: $inspectedAlert) { item in
            HybridNotificationDetailSheet(item: item, viewModel: viewModel)
        }
        .sheet(isPresented: $showingWorkspacesSheet) {
            PersonWorkspacesSheet(
                personID: livePerson.id,
                personName: livePerson.name,
                viewModel: viewModel
            )
        }
        .sheet(isPresented: $showingMergeSheet) {
            IOSMergePersonSheet(sourcePerson: livePerson, viewModel: viewModel) { _ in
                dismiss()
            }
        }
        .sheet(isPresented: $showingAddHandleSheet) {
            AddPersonHandleSheet(
                personID: livePerson.id,
                personName: livePerson.name,
                viewModel: viewModel
            )
        }
        .sheet(isPresented: $showingAddNote) {
            NavigationStack {
                Form {
                    TextField("Title (optional)", text: $noteTitle)
                    ZStack(alignment: .topLeading) {
                        if noteBody.isEmpty {
                            Text("Write a note about \(livePerson.name)…")
                                .foregroundStyle(.tertiary)
                                .padding(.top, 8)
                                .padding(.leading, 4)
                                .allowsHitTesting(false)
                        }
                        TextEditor(text: $noteBody)
                            .frame(minHeight: 140)
                    }
                }
                .navigationTitle("Note for \(livePerson.name)")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showingAddNote = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            viewModel.addPersonNote(personID: livePerson.id, title: noteTitle, body: noteBody)
                            showingAddNote = false
                        }
                        .disabled(noteBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }

    // MARK: - Profile Sections

    private var workspacesSection: some View {
        Section("Workspaces") {
            if workspaces.isEmpty {
                Text("Not assigned to any workspace.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(workspaces) { workspace in
                            Label(workspace.name, systemImage: "square.stack.fill")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(NotifdexTheme.prussian.opacity(0.14)))
                                .foregroundStyle(NotifdexTheme.prussian)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Button {
                showingWorkspacesSheet = true
            } label: {
                Label("Edit Workspaces…", systemImage: "square.stack.badge.plus")
            }
        }
    }

    private var profileHeroSection: some View {
        let profile = relationshipProfile ?? RelationshipProfile(personID: livePerson.id)
        let node = relationshipNode

        return Section {
            VStack(spacing: 10) {
                ContactAvatarView(
                    personID: livePerson.id,
                    initials: ContactSuggestions.initials(for: livePerson.name),
                    size: 64,
                    fillOpacity: 0.16,
                    font: .title2.weight(.semibold),
                    cache: viewModel.contactAvatarCache,
                    cacheRevision: viewModel.avatarCacheRevision
                )

                VStack(spacing: 4) {
                    Text(livePerson.name)
                        .font(.title2.weight(.semibold))
                        .multilineTextAlignment(.center)

                    HStack(spacing: 6) {
                        if !profile.category.isEmpty {
                            Text(profile.category)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(NotifdexTheme.prussian.opacity(0.12)))
                                .foregroundStyle(NotifdexTheme.prussian)
                        }
                        if let last = node?.lastInteractionAt {
                            Text("Active \(Date(timeIntervalSince1970: last).formatted(.relative(presentation: .named)))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("No linked alerts yet")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        updateRelationship(pinned: !profile.pinned)
                    } label: {
                        Label(profile.pinned ? "Pinned" : "Pin", systemImage: profile.pinned ? "pin.fill" : "pin")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(profile.pinned ? NotifdexTheme.sienna : NotifdexTheme.prussian)

                    Button {
                        noteTitle = ""
                        noteBody = ""
                        showingAddNote = true
                    } label: {
                        Label("Add Note", systemImage: "square.and.pencil")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(NotifdexTheme.prussian)
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
        .listRowBackground(Color.clear)
    }

    private var relationshipSection: some View {
        let profile = relationshipProfile ?? RelationshipProfile(personID: livePerson.id)
        let node = relationshipNode

        return Section {
            DisclosureGroup(isExpanded: $showingRelationshipSettings) {
                if let node {
                    LabeledContent("Activity (\(viewModel.mapActivityWindow.shortLabel))") {
                        HStack(spacing: 6) {
                            Text("\(node.interactionCount)")
                                .font(.body.monospacedDigit().weight(.semibold))
                            Label(node.trend.displayName, systemImage: node.trend.symbol)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Menu {
                    ForEach(Self.categoryPresets, id: \.self) { preset in
                        Button {
                            updateRelationship(category: preset)
                        } label: {
                            if profile.category.caseInsensitiveCompare(preset) == .orderedSame {
                                Label(preset, systemImage: "checkmark")
                            } else {
                                Text(preset)
                            }
                        }
                    }
                    Divider()
                    Button {
                        customCategoryDraft = profile.category
                        showingCustomCategoryAlert = true
                    } label: {
                        Label("Custom Category…", systemImage: "pencil")
                    }
                    if !profile.category.isEmpty {
                        Button(role: .destructive) {
                            updateRelationship(category: "")
                        } label: {
                            Label("Clear Category", systemImage: "xmark.circle")
                        }
                    }
                } label: {
                    LabeledContent("Category") {
                        Text(profile.category.isEmpty ? "None" : profile.category)
                            .foregroundStyle(profile.category.isEmpty ? .secondary : NotifdexTheme.prussian)
                    }
                }

                Toggle("Pin on People Map", isOn: Binding(
                    get: { profile.pinned },
                    set: { updateRelationship(pinned: $0) }
                ))

                Picker("Map Ring", selection: Binding<RelationshipRing?>(
                    get: { profile.manualRing },
                    set: { updateRelationship(manualRing: .some($0)) }
                )) {
                    Text(node.map { "Automatic (\($0.computedRing.shortLabel))" } ?? "Automatic")
                        .tag(Optional<RelationshipRing>.none)
                    ForEach(RelationshipRing.allCases) { ring in
                        Text(ring.displayName).tag(Optional(ring))
                    }
                }

                Toggle("Exclude from People Map", isOn: Binding(
                    get: { profile.excludedFromNetwork },
                    set: { updateRelationship(excludedFromNetwork: $0) }
                ))
            } label: {
                HStack {
                    Text("Relationship Map & Category")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    if let node {
                        Text("\(node.interactionCount) in \(viewModel.mapActivityWindow.shortLabel)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var channelsSection: some View {
        Section {
            if channelGroups.isEmpty {
                Text("No handles or auto-match rules yet.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(channelGroups) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        Label(group.platform, systemImage: NotifdexTheme.symbol(for: group.platform))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(NotifdexTheme.color(for: group.platform))

                        ForEach(group.handles) { handle in
                            handleChannelRow(handle)
                        }

                        ForEach(group.unpairedRules) { channelRule in
                            unpairedRuleRow(channelRule)
                        }
                    }
                    .padding(.vertical, 3)
                }
            }

            Button {
                showingAddHandleSheet = true
            } label: {
                Label("Add Handle…", systemImage: "at.badge.plus")
            }
        } header: {
            Text("Channels (Handles & Auto-Match)")
        }
    }

    private func handleChannelRow(_ handle: PersonChannelHandle) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(handle.identity.identifier)
                    .font(.subheadline.weight(.medium))
                    .textSelection(.enabled)

                if let rule = handle.matchedRule {
                    if rule.hasConflict {
                        Label("Conflict", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(NotifdexTheme.vermilion)
                    } else {
                        Label("Auto-link", systemImage: "bolt.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(NotifdexTheme.celadon)
                    }
                }

                Spacer()

                Menu {
                    if let rule = handle.matchedRule {
                        Button(role: .destructive) {
                            viewModel.removePersonMatchRule(rule.id)
                        } label: {
                            Label("Disable Auto-Link Rule", systemImage: "bolt.slash")
                        }
                    } else {
                        Button {
                            viewModel.addPersonMatchRule(
                                personID: livePerson.id,
                                app: handle.identity.platform,
                                title: handle.identity.identifier,
                                includeExisting: false
                            )
                        } label: {
                            Label("Enable Auto-Link", systemImage: "bolt.fill")
                        }
                    }
                    Divider()
                    Button(role: .destructive) {
                        viewModel.removeIdentity(handle.identity.id, personID: livePerson.id)
                    } label: {
                        Label("Remove Handle", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel("Channel actions for \(handle.identity.identifier)")
            }

            if handle.hasRuleConflict {
                Text("Another person also has a rule for this title; auto-linking is paused until one rule is removed.")
                    .font(.caption2)
                    .foregroundStyle(NotifdexTheme.vermilion)
            }
        }
    }

    private func unpairedRuleRow(_ channelRule: PersonChannelRule) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(channelRule.rule.title)
                        .font(.subheadline)
                    HStack(spacing: 4) {
                        if channelRule.rule.hasConflict {
                            Label("Rule conflict", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(NotifdexTheme.vermilion)
                        } else {
                            Label("Auto-match rule", systemImage: "bolt")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Spacer()

                Menu {
                    if channelRule.canSaveAsHandle {
                        Button {
                            viewModel.addIdentity(
                                personID: livePerson.id,
                                platform: channelRule.suggestedPlatform,
                                identifier: channelRule.rule.title,
                                createMatchRule: false
                            )
                        } label: {
                            Label("Save as Handle", systemImage: "at.badge.plus")
                        }
                    }
                    Button(role: .destructive) {
                        viewModel.removePersonMatchRule(channelRule.rule.id)
                    } label: {
                        Label("Remove Rule", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel("Rule actions for \(channelRule.rule.title)")
            }

            if channelRule.rule.hasConflict {
                Text("Conflicting auto-match rule with another person.")
                    .font(.caption2)
                    .foregroundStyle(NotifdexTheme.vermilion)
            }
        }
    }

    private var notesSection: some View {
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
                            viewModel.deletePersonNote(note.id, personID: livePerson.id)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    .contextMenu {
                        Button(role: .destructive) {
                            viewModel.deletePersonNote(note.id, personID: livePerson.id)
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
        }
    }

    private var linkedAlertsSection: some View {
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
                                CalmRelativeTimeText(timestamp: entry.capturedAt)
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
                    .contextMenu {
                        if viewModel.canOpenAlertApp(entry.app) {
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                viewModel.openAlertApp(entry.app)
                            } label: {
                                Label("Open in \(entry.app)", systemImage: "arrow.up.forward.app")
                            }
                            Divider()
                        }
                        Button {
                            viewModel.toggleRead(entry)
                        } label: {
                            Label(entry.isRead ? "Mark Unread" : "Mark Read",
                                  systemImage: entry.isRead ? "envelope.badge" : "envelope.open")
                        }
                        Button {
                            viewModel.toggleFlag(entry)
                        } label: {
                            Label(entry.isFlagged ? "Remove Flag" : "Flag Alert",
                                  systemImage: entry.isFlagged ? "flag.slash" : "flag")
                        }
                        Button {
                            viewModel.toggleSaved(entry)
                        } label: {
                            Label(entry.saved ? "Remove from Saved" : "Save for Later",
                                  systemImage: entry.saved ? "bookmark.slash" : "bookmark")
                        }
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private func updateRelationship(
        pinned: Bool? = nil,
        manualRing: RelationshipRing?? = nil,
        category: String? = nil,
        excludedFromNetwork: Bool? = nil
    ) {
        let current = relationshipProfile ?? RelationshipProfile(personID: livePerson.id)
        let nextPinned = pinned ?? current.pinned
        let nextRing = manualRing ?? current.manualRing
        let nextCategory = category ?? current.category
        let nextExcluded = excludedFromNetwork ?? current.excludedFromNetwork
        relationshipProfile = RelationshipProfile(
            personID: livePerson.id,
            pinned: nextPinned,
            manualRing: nextRing,
            category: nextCategory,
            excludedFromNetwork: nextExcluded,
            updatedAt: Date().timeIntervalSince1970
        )
        viewModel.setRelationshipProfile(
            for: livePerson.id,
            pinned: nextPinned,
            manualRing: nextRing,
            category: nextCategory,
            excludedFromNetwork: nextExcluded
        )
    }

    private func loadProfile() async {
        let service = viewModel.service
        let personID = person.id
        let allWorkspaces = viewModel.workspaces
        let loaded = await Task.detached(priority: .userInitiated) {
            let wsIDs = (try? service.workspaceIDs(for: personID)) ?? []
            let ws = allWorkspaces.filter { wsIDs.contains($0.id) }
            let ids = (try? service.identities(for: personID)) ?? []
            let rules = (try? service.personMatchRules(for: personID)) ?? []
            let personNotes = (try? service.personNotes(for: personID)) ?? []
            let linkedAlerts = (try? service.hybridAlerts(for: personID)) ?? []
            let relProfile = try? service.relationshipProfile(for: personID)
            return (ws, ids, rules, personNotes, linkedAlerts, relProfile)
        }.value
        guard !Task.isCancelled else { return }
        workspaces = loaded.0
        identities = loaded.1
        matchRules = loaded.2
        notes = loaded.3
        alerts = loaded.4
        relationshipProfile = loaded.5
    }
}

// MARK: - Reusable Sheets

struct PersonWorkspacesSheet: View {
    let personID: String
    let personName: String
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var newWorkspaceName = ""

    private var assignedIDs: Set<String> {
        viewModel.workspaceIDsByPerson[personID] ?? []
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Workspaces") {
                    if viewModel.workspaces.isEmpty {
                        Text("Create a workspace below to organize \(personName).")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(viewModel.workspaces, id: \.id) { workspace in
                            let isSelected = assignedIDs.contains(workspace.id)
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                viewModel.setWorkspaceMembership(
                                    personID: personID,
                                    workspaceID: workspace.id,
                                    isMember: !isSelected
                                )
                            } label: {
                                HStack {
                                    Text(workspace.name)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if isSelected {
                                        Image(systemName: "checkmark")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(NotifdexTheme.prussian)
                                    }
                                }
                            }
                            .accessibilityValue(ContactWorkspaceSelection.checklistRowAccessibilityValue(isSelected: isSelected))
                            .accessibilityHint(ContactWorkspaceSelection.checklistRowAccessibilityHint(workspaceName: workspace.name, isSelected: isSelected))
                        }
                    }
                }

                Section("Create New Workspace") {
                    HStack {
                        TextField("Workspace name", text: $newWorkspaceName)
                        Button("Add") {
                            let name = newWorkspaceName
                            newWorkspaceName = ""
                            Task {
                                if let createdID = await viewModel.createWorkspaceAsync(name: name) {
                                    viewModel.setWorkspaceMembership(personID: personID, workspaceID: createdID, isMember: true)
                                }
                            }
                        }
                        .disabled(newWorkspaceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .navigationTitle("\(personName)'s Workspaces")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

struct NewPersonSheet: View {
    @ObservedObject var viewModel: AppViewModel
    var linkingEntry: InboxEntry? = nil
    var initialWorkspaceIDs: Set<String> = []
    var onCreated: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var displayName: String
    @State private var selectedWorkspaceIDs: Set<String>
    @State private var newWorkspaceName = ""
    @State private var handlePlatform: String
    @State private var handleIdentifier: String
    @State private var rememberMatch: Bool

    init(
        viewModel: AppViewModel,
        linkingEntry: InboxEntry? = nil,
        initialWorkspaceIDs: Set<String> = [],
        onCreated: (() -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.linkingEntry = linkingEntry
        self.initialWorkspaceIDs = initialWorkspaceIDs
        self.onCreated = onCreated

        let defaultName = linkingEntry?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        _displayName = State(initialValue: defaultName)
        _selectedWorkspaceIDs = State(initialValue: initialWorkspaceIDs)

        let defaultPlatform = linkingEntry.map { ContactSuggestions.defaultPlatform(for: $0.app) }
            ?? viewModel.availableChannelPlatforms.first
            ?? "X"
        _handlePlatform = State(initialValue: defaultPlatform)

        let suggestedHandle: String
        if let title = linkingEntry?.title.trimmingCharacters(in: .whitespacesAndNewlines),
           ContactSuggestions.looksLikeIdentifier(title) {
            suggestedHandle = title
        } else {
            suggestedHandle = ""
        }
        _handleIdentifier = State(initialValue: suggestedHandle)
        _rememberMatch = State(initialValue: linkingEntry != nil)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Person") {
                    TextField("Display Name", text: $displayName)
                        .textContentType(.name)
                }

                Section("Workspaces") {
                    if viewModel.workspaces.isEmpty {
                        Text("No workspaces yet. Add one below if you want to group this person.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(viewModel.workspaces, id: \.id) { workspace in
                            let isSelected = selectedWorkspaceIDs.contains(workspace.id)
                            Button {
                                selectedWorkspaceIDs = ContactWorkspaceSelection.toggling(workspace.id, in: selectedWorkspaceIDs)
                            } label: {
                                HStack {
                                    Text(workspace.name)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if isSelected {
                                        Image(systemName: "checkmark")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(NotifdexTheme.prussian)
                                    }
                                }
                            }
                        }
                    }

                    HStack {
                        TextField("New workspace…", text: $newWorkspaceName)
                        Button("Add") {
                            let name = newWorkspaceName
                            newWorkspaceName = ""
                            Task {
                                if let createdID = await viewModel.createWorkspaceAsync(name: name) {
                                    selectedWorkspaceIDs.insert(createdID)
                                }
                            }
                        }
                        .disabled(newWorkspaceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                Section("Optional Handle") {
                    Picker("App", selection: $handlePlatform) {
                        ForEach(viewModel.availableChannelPlatforms, id: \.self) { platform in
                            Text(platform).tag(platform)
                        }
                    }
                    TextField("Handle, email, or phone (optional)", text: $handleIdentifier)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }

                if let entry = linkingEntry, !entry.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section {
                        Toggle("Remember this match", isOn: $rememberMatch)
                    } footer: {
                        Text("Automatically link future \(entry.app) alerts with title “\(entry.title)” to this person.")
                    }
                }
            }
            .navigationTitle(linkingEntry == nil ? "New Person" : "Create & Link Person")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(linkingEntry == nil ? "Create" : "Create & Link") {
                        let trimmedHandle = handleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
                        let identityPair: (platform: String, identifier: String)? = trimmedHandle.isEmpty
                            ? nil
                            : (platform: handlePlatform, identifier: trimmedHandle)
                        viewModel.createPerson(
                            name: displayName,
                            linking: linkingEntry?.id,
                            workspaces: selectedWorkspaceIDs,
                            identity: identityPair,
                            rememberMatch: linkingEntry != nil ? rememberMatch : false
                        )
                        onCreated?()
                        dismiss()
                    }
                    .disabled(displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

private struct AddPersonHandleSheet: View {
    let personID: String
    let personName: String
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var platform: String
    @State private var identifier = ""
    @State private var createMatchRule = true

    init(personID: String, personName: String, viewModel: AppViewModel) {
        self.personID = personID
        self.personName = personName
        self.viewModel = viewModel
        _platform = State(initialValue: viewModel.availableChannelPlatforms.first ?? "X")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Handle") {
                    Picker("App", selection: $platform) {
                        ForEach(viewModel.availableChannelPlatforms, id: \.self) { app in
                            Text(app).tag(app)
                        }
                    }
                    TextField("Handle, email, or phone", text: $identifier)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }

                Section {
                    Toggle("Auto-link future alerts", isOn: $createMatchRule)
                } footer: {
                    Text("Creates a matching rule so future \(platform) notifications with this exact title link to \(personName) automatically.")
                }
            }
            .navigationTitle("Add Handle")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        viewModel.addIdentity(
                            personID: personID,
                            platform: platform,
                            identifier: identifier,
                            createMatchRule: createMatchRule
                        )
                        dismiss()
                    }
                    .disabled(identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

private struct ContactAvatarView: View {
    let personID: String
    let initials: String
    let size: CGFloat
    let fillOpacity: Double
    let font: Font
    let cache: ContactAvatarCache
    let cacheRevision: Int

    @State private var image: UIImage?

    init(
        personID: String,
        initials: String,
        size: CGFloat,
        fillOpacity: Double,
        font: Font,
        cache: ContactAvatarCache,
        cacheRevision: Int
    ) {
        self.personID = personID
        self.initials = initials
        self.size = size
        self.fillOpacity = fillOpacity
        self.font = font
        self.cache = cache
        self.cacheRevision = cacheRevision
        _image = State(initialValue: cache.cachedImage(for: personID))
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(Circle())
            } else {
                Circle()
                    .fill(NotifdexTheme.prussian.opacity(fillOpacity))
                    .frame(width: size, height: size)
                    .overlay(
                        Text(initials)
                            .font(font)
                            .foregroundStyle(NotifdexTheme.prussian)
                    )
            }
        }
        .task(id: "\(personID):\(cacheRevision)") {
            let loaded = await cache.image(for: personID)
            if !Task.isCancelled {
                image = loaded
            }
        }
    }
}
