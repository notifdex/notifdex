#if os(macOS)
import AppKit
import SwiftUI
import NotifdexCore
import NotifdexMac

extension WorkflowView {
    var workspaceEditor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New workspace").font(.title2)
            TextField("Workspace name", text: $model.workspaceName)
            if let error = model.sheetError { Text(error).foregroundStyle(.red) }
            HStack {
                Button("Cancel") { model.showingNewWorkspace = false }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Create") { model.createWorkspace() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.busy || model.workspaceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
    }

    func newPerson(linking id: Int64?) -> some View {
        HStack {
            TextField("New person name", text: $model.name)
            Button(id == nil ? "Create" : "Create and link") { model.createPerson(linking: id) }
                .disabled(model.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func templateProgress(_ assignment: RelationshipTemplateAssignment, for person: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(assignment.definition.name).font(.headline)
                Text("v\(assignment.definition.version)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Remove template…") {
                    model.templateRemoval = TemplateRemoval(personID: person, definition: assignment.definition)
                }
            }
            Picker("Stage", selection: Binding(
                get: { assignment.stageID },
                set: { stage in model.edit { try $0.setTemplateStage(stage, for: person) } }
            )) {
                ForEach(assignment.definition.stages) { stage in Text(stage.name).tag(stage.id) }
            }
            ForEach(assignment.definition.milestones) { milestone in
                Toggle(milestone.name, isOn: Binding(
                    get: { assignment.completedMilestones.contains(milestone.id) },
                    set: { completed in
                        model.edit { try $0.setTemplateMilestone(milestone.id, completed: completed, for: person) }
                    }
                ))
                .toggleStyle(.checkbox)
            }
        }
        .disabled(!ready || model.busy)
    }

    func relationshipActivitySection(for node: RelationshipNode, tokens: ThemeTokens) -> some View {
        let presetCategories = ["Friend", "Family", "Coworker", "Founder", "Investor", "Mentor", "Client"]
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Relationship activity")
                    .font(.headline)
                Spacer()
                Label(node.trend.displayName, systemImage: node.trend.symbol)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(node.trend == .rising ? Color.green : (node.trend == .cooling ? Color.orange : .secondary))
            }

            HStack(spacing: 6) {
                Text("\(node.interactionCount) in \(model.relationshipWindow.shortLabel)")
                    .font(.caption.weight(.medium))
                if let last = node.lastInteractionAt {
                    Text("· Last \(Date(timeIntervalSince1970: last).formatted(.relative(presentation: .named)))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("· No linked alerts yet")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if !node.topApps.isEmpty {
                HStack(spacing: 6) {
                    ForEach(node.topApps.prefix(4), id: \.app) { item in
                        Text("\(item.app) \(item.count)")
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(tokens.subtleFill))
                    }
                }
            }

            Toggle("Pin on relationship map", isOn: Binding(
                get: { node.pinned },
                set: { pinned in
                    model.edit {
                        try $0.setRelationshipProfile(
                            for: node.personID,
                            pinned: pinned,
                            manualRing: node.manualRing,
                            category: node.category,
                            excludedFromNetwork: node.excludedFromNetwork
                        )
                    }
                }
            ))
            .toggleStyle(.checkbox)

            HStack(spacing: 8) {
                Picker("Map ring", selection: Binding<RelationshipRing?>(
                    get: { node.manualRing },
                    set: { ring in
                        model.edit {
                            try $0.setRelationshipProfile(
                                for: node.personID,
                                pinned: node.pinned,
                                manualRing: ring,
                                category: node.category,
                                excludedFromNetwork: node.excludedFromNetwork
                            )
                        }
                    }
                )) {
                    Text("Auto (\(node.computedRing.shortLabel))").tag(nil as RelationshipRing?)
                    Divider()
                    ForEach(RelationshipRing.allCases) { ring in
                        Text(ring.displayName).tag(Optional(ring))
                    }
                }
                .help("Override automatic frequency placement without losing calculated activity.")

                if node.isManualPlacement {
                    Button("Reset") {
                        model.edit {
                            try $0.setRelationshipProfile(
                                for: node.personID,
                                pinned: node.pinned,
                                manualRing: nil,
                                category: node.category,
                                excludedFromNetwork: node.excludedFromNetwork
                            )
                        }
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                    .help("Return to automatically calculated activity ring")
                }
            }

            HStack(spacing: 6) {
                TextField("Category (e.g. Friend, Founder)", text: $model.relationshipCategoryDraft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        let draft = model.relationshipCategoryDraft
                        model.edit {
                            try $0.setRelationshipProfile(
                                for: node.personID,
                                pinned: node.pinned,
                                manualRing: node.manualRing,
                                category: draft,
                                excludedFromNetwork: node.excludedFromNetwork
                            )
                        }
                    }
                Menu {
                    ForEach(presetCategories, id: \.self) { preset in
                        Button(preset) {
                            model.relationshipCategoryDraft = preset
                            model.edit {
                                try $0.setRelationshipProfile(
                                    for: node.personID,
                                    pinned: node.pinned,
                                    manualRing: node.manualRing,
                                    category: preset,
                                    excludedFromNetwork: node.excludedFromNetwork
                                )
                            }
                        }
                    }
                    if !node.category.isEmpty {
                        Divider()
                        Button("Clear category") {
                            model.relationshipCategoryDraft = ""
                            model.edit {
                                try $0.setRelationshipProfile(
                                    for: node.personID,
                                    pinned: node.pinned,
                                    manualRing: node.manualRing,
                                    category: "",
                                    excludedFromNetwork: node.excludedFromNetwork
                                )
                            }
                        }
                    }
                } label: {
                    Image(systemName: "tag")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Choose a preset relationship category")
                if model.relationshipCategoryDraft.trimmingCharacters(in: .whitespacesAndNewlines) != node.category {
                    Button("Save") {
                        let draft = model.relationshipCategoryDraft
                        model.edit {
                            try $0.setRelationshipProfile(
                                for: node.personID,
                                pinned: node.pinned,
                                manualRing: node.manualRing,
                                category: draft,
                                excludedFromNetwork: node.excludedFromNetwork
                            )
                        }
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                }
            }

            Toggle("Exclude from relationship map", isOn: Binding(
                get: { node.excludedFromNetwork },
                set: { excluded in
                    model.edit {
                        try $0.setRelationshipProfile(
                            for: node.personID,
                            pinned: node.pinned,
                            manualRing: node.manualRing,
                            category: node.category,
                            excludedFromNetwork: excluded
                        )
                    }
                }
            ))
            .toggleStyle(.checkbox)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(10)
        .notifdexSurface(.card)
    }

    func personCard(id: String, name: String, showRecentActivity: Bool) -> some View {
        let tokens = themeTokens
        let cardIdentities = model.cardID == id ? model.identities : []
        let isRenaming = model.renamingPersonID == id && !model.showingContactCardPopover
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                PersonMonogram(name: name, size: 32, tokens: tokens, prominent: true)
                if isRenaming {
                    TextField("Display name", text: $model.renamePersonDraft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { model.commitRename() }
                    Button("Save") { model.commitRename() }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                        .disabled(model.renamePersonDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Cancel") { model.cancelRename() }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                } else {
                    Text(name)
                        .font(.system(size: 18, weight: .regular, design: .serif))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if showRecentActivity {
                        Button {
                            model.jumpToPerson(id)
                        } label: {
                            HStack(spacing: 4) {
                                Text("Open in People")
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 10, weight: .medium))
                            }
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                    } else {
                        Menu {
                            Button("Rename…") { model.startRename(personID: id, currentName: name) }
                            Divider()
                            Button("Delete person…", role: .destructive) {
                                model.personToDelete = PersonRecord(id: id, name: name)
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("Rename or delete person")
                    }
                }
            }
            if model.cardID == id {
                ContactWorkspacesControl(
                    model: model,
                    target: .personCard(id),
                    selectedIDs: model.personWorkspaceIDs,
                    tokens: tokens,
                    ready: ready,
                    prominentTitle: true
                ) { workspace, isMember in
                    model.edit {
                        try $0.setWorkspaceMembership(person: id, workspace: workspace.id, isMember: isMember)
                    }
                }
                if model.mode == .people,
                   let node = model.relationshipSnapshot?.nodes.first(where: { $0.personID == id }) {
                    relationshipActivitySection(for: node, tokens: tokens)
                }
            }
            let cardRules = model.cardID == id ? model.matchRules : []
            if !showRecentActivity || !cardIdentities.isEmpty || !cardRules.isEmpty {
                PersonChannelsSection(
                    model: model,
                    personID: id,
                    identities: cardIdentities,
                    matchRules: cardRules,
                    platforms: handlePlatforms(including: model.identityApp),
                    defaultAddPlatform: ContactSuggestions.defaultPlatform(for: model.alert?.app ?? "Messages"),
                    addButtonTitle: "+ Add handle",
                    tokens: tokens,
                    ready: ready,
                    compact: false,
                    allowsEditing: !showRecentActivity
                )
            }
            if model.mode == .people, model.workspaceID != nil {
                Text("Notes and template progress are shared across this person's workspaces.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if model.mode == .people, model.cardID == id, let assignment = model.templateAssignment {
                templateProgress(assignment, for: id)
            }
            HStack {
                Text("Notes").font(.headline)
                Spacer()
                Button("Add note…") { model.openNote(personID: id, name: name) }
            }
            if model.cardID == id && model.notes.isEmpty {
                Text("No notes yet.").foregroundStyle(.secondary)
            }
            ForEach(model.cardID == id ? model.notes : []) { note in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(Date(timeIntervalSince1970: note.createdAt).formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary)
                        if !note.title.isEmpty { Text(note.title).font(.headline) }
                        Text(note.body).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button("Edit…") { model.openNote(personID: id, name: name, note: note) }
                        .accessibilityLabel("Edit note from \(Date(timeIntervalSince1970: note.createdAt).formatted())")
                }
            }
            if showRecentActivity {
                Text("Recent activity").font(.headline)
                if model.cardID == id && model.timeline.isEmpty {
                    Text("No linked alerts yet.").foregroundStyle(.secondary)
                }
                ForEach(model.cardID == id ? model.timeline : []) { entry in
                    Divider()
                    entryRow(entry)
                }
            }
        }
    }
}
#endif
