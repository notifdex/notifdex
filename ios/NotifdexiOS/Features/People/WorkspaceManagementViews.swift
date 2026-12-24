import NotifdexCore
import SwiftUI
import UIKit

struct PeopleWorkspaceFilterBar: View {
    @Bindable var store: PeopleStore
    let onNewWorkspace: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    FilterChip(
                        title: "All People",
                        count: store.people.count,
                        color: NotifdexTheme.prussian,
                        isSelected: store.selectedWorkspaceID == nil
                    ) {
                        store.selectedWorkspaceID = nil
                    }

                    ForEach(Array(store.workspaces.enumerated()), id: \.element.id) { index, workspace in
                        let palette = PeopleMapScreen.workspacePalette
                        FilterChip(
                            title: workspace.name,
                            count: store.workspaceMemberCount(workspace.id),
                            color: palette[index % palette.count],
                            isSelected: store.selectedWorkspaceID == workspace.id
                        ) {
                            if store.selectedWorkspaceID == workspace.id {
                                store.selectedWorkspaceID = nil
                            } else {
                                store.selectedWorkspaceID = workspace.id
                            }
                        }
                    }

                    Button(action: onNewWorkspace) {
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
                                .strokeBorder(
                                    Color.secondary.opacity(0.35),
                                    style: StrokeStyle(lineWidth: 1, dash: [3, 2])
                                )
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
}

struct PersonWorkspacesSheetView: View {
    let personID: String
    let personName: String
    let store: PeopleStore
    @Environment(\.dismiss) private var dismiss
    @State private var newWorkspaceName = ""

    private var assignedIDs: Set<String> {
        store.workspaceIDsByPerson[personID] ?? []
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Workspaces") {
                    if store.workspaces.isEmpty {
                        Text("Create a workspace below to organize \(personName).")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.workspaces, id: \.id) { workspace in
                            let isSelected = assignedIDs.contains(workspace.id)
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                Task {
                                    await store.setWorkspaceMembership(
                                        personID: personID,
                                        workspaceID: workspace.id,
                                        isMember: !isSelected
                                    )
                                }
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
                                if let createdID = await store.createWorkspace(name: name) {
                                    await store.setWorkspaceMembership(
                                        personID: personID,
                                        workspaceID: createdID,
                                        isMember: true
                                    )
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
            .task {
                if store.needsReload {
                    await store.loadDirectory()
                }
            }
        }
    }
}

struct NewPersonSheetView: View {
    let store: PeopleStore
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
        store: PeopleStore,
        linkingEntry: InboxEntry? = nil,
        initialWorkspaceIDs: Set<String> = [],
        onCreated: (() -> Void)? = nil
    ) {
        self.store = store
        self.linkingEntry = linkingEntry
        self.initialWorkspaceIDs = initialWorkspaceIDs
        self.onCreated = onCreated

        let defaultName = linkingEntry?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        _displayName = State(initialValue: defaultName)
        _selectedWorkspaceIDs = State(initialValue: initialWorkspaceIDs)

        let defaultPlatform = linkingEntry.map { ContactSuggestions.defaultPlatform(for: $0.app) }
            ?? store.availableChannelPlatforms.first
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
                    if store.workspaces.isEmpty {
                        Text("No workspaces yet. Add one below if you want to group this person.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.workspaces, id: \.id) { workspace in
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
                                if let createdID = await store.createWorkspace(name: name) {
                                    selectedWorkspaceIDs.insert(createdID)
                                }
                            }
                        }
                        .disabled(newWorkspaceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                Section("Optional Handle") {
                    Picker("App", selection: $handlePlatform) {
                        ForEach(store.availableChannelPlatforms, id: \.self) { platform in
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
                        let nameToCreate = displayName
                        let linkedID = linkingEntry?.id
                        let chosenWorkspaces = selectedWorkspaceIDs
                        let shouldRemember = linkingEntry != nil ? rememberMatch : false
                        Task {
                            _ = await store.createPerson(
                                name: nameToCreate,
                                linking: linkedID,
                                workspaces: chosenWorkspaces,
                                identity: identityPair,
                                rememberMatch: shouldRemember
                            )
                            onCreated?()
                            dismiss()
                        }
                    }
                    .disabled(displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .task {
                if store.needsReload {
                    await store.loadDirectory()
                }
            }
        }
    }
}
