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

    // MARK: - Contact Book Directory (Left Column)

    var peopleDirectoryPane: some View {
        let tokens = themeTokens
        let sections = model.peopleDirectorySections
        let totalVisible = sections.reduce(0) { $0 + $1.entries.count }
        let trimmedQuery = model.peopleDirectorySearch.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(totalVisible == 1 ? "1 contact" : "\(totalVisible) contacts")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                if !trimmedQuery.isEmpty {
                    Text("· filtered")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if model.people.contains(where: \.isAppleContact) {
                    Picker("Filter", selection: $model.peopleDirectoryFilter) {
                        ForEach(PeopleDirectoryFilter.allCases) { filter in
                            Text(filter.title).tag(filter)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .fixedSize()
                }
                Text(model.peopleDirectoryOrder.title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .overlay(alignment: .bottom) {
                Rectangle().fill(tokens.hairline).frame(height: 0.5)
            }

            if sections.isEmpty {
                peopleDirectoryFilteredEmptyState(tokens: tokens)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2, pinnedViews: [.sectionHeaders]) {
                        ForEach(sections) { section in
                            Section {
                                ForEach(section.entries) { entry in
                                    peopleDirectoryRow(entry, tokens: tokens)
                                }
                            } header: {
                                peopleDirectorySectionHeader(section, tokens: tokens)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 6)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .notifdexSurface(.inboxList)
    }

    private func peopleDirectorySectionHeader(_ section: PeopleDirectorySection, tokens: ThemeTokens) -> some View {
        HStack(spacing: 5) {
            if section.isPinnedSection {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(tokens.accent)
            }
            Text(section.title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.5)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .background(.ultraThinMaterial)
    }

    private func peopleDirectoryRow(_ entry: PeopleDirectoryEntry, tokens: ThemeTokens) -> some View {
        let isSelected = model.person == entry.person.id
        return Button {
            model.selectPerson(entry.person.id)
        } label: {
            HStack(spacing: 10) {
                PersonMonogram(
                    name: entry.person.name,
                    size: 32,
                    tokens: tokens,
                    prominent: isSelected || entry.pinned,
                    avatarData: model.appleContactAvatars[entry.person.id]
                )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(entry.person.name)
                            .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if entry.pinned {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(tokens.accent)
                                .accessibilityLabel("Pinned")
                        }
                    }

                    let subtitle = peopleDirectorySubtitle(for: entry)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

                Spacer(minLength: 4)

                VStack(alignment: .trailing, spacing: 2) {
                    if let lastAt = entry.lastInteractionAt {
                        Text(Date(timeIntervalSince1970: lastAt).formatted(.relative(presentation: .named)))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let topApp = entry.topApp {
                        Text(topApp)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(tokens.subtleFill))
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? tokens.selectionFill : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isSelected ? tokens.hairlineStrong : Color.clear, lineWidth: 0.75)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(entry.pinned ? "Unpin contact" : "Pin contact") {
                model.togglePinPerson(entry.person.id)
            }
            Button("Rename…") {
                model.selectPerson(entry.person.id)
                model.startRename(personID: entry.person.id, currentName: entry.person.name)
            }
            Divider()
            Button("Delete person…", role: .destructive) {
                model.personToDelete = entry.person
            }
        }
    }

    private func peopleDirectorySubtitle(for entry: PeopleDirectoryEntry) -> String {
        var parts: [String] = []
        if !entry.category.isEmpty {
            parts.append(entry.category)
        }
        if let firstWorkspace = entry.workspaceNames.first {
            parts.append(entry.workspaceNames.count > 1 ? "\(firstWorkspace) +\(entry.workspaceNames.count - 1)" : firstWorkspace)
        }
        if parts.isEmpty, let primaryHandle = entry.primaryHandle {
            parts.append(primaryHandle)
        }
        return parts.joined(separator: " · ")
    }

    private func peopleDirectoryFilteredEmptyState(tokens: ThemeTokens) -> some View {
        let trimmedQuery = model.peopleDirectorySearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeWorkspaceName = model.workspaces.first(where: { $0.id == model.workspaceID })?.name

        return VStack(spacing: 10) {
            Image(systemName: trimmedQuery.isEmpty ? "person.2" : "magnifyingglass")
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(.secondary)
            Text(trimmedQuery.isEmpty
                 ? "No contacts in \(activeWorkspaceName ?? "this view")"
                 : "No contacts match “\(trimmedQuery)”")
                .font(.callout.weight(.medium))
                .multilineTextAlignment(.center)
            HStack(spacing: 8) {
                if !trimmedQuery.isEmpty {
                    Button("Clear search") {
                        model.peopleDirectorySearch = ""
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                }
                if model.workspaceID != nil {
                    Button("All People") {
                        model.workspaceID = nil
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Contact Book Onboarding & Empty States

    var peopleEmptyOnboardingView: some View {
        let tokens = themeTokens
        return ScrollView {
            VStack(alignment: .center, spacing: 20) {
                VStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(tokens.accent.opacity(0.12))
                            .frame(width: 56, height: 56)
                        Image(systemName: "person.2.crop.square.stack")
                            .font(.system(size: 24, weight: .regular))
                            .foregroundStyle(tokens.accent)
                    }

                    Text("Your Contact Book")
                        .font(.system(size: 24, weight: .regular, design: .serif))

                    Text("Keep people, handles, personal notes, and their notification history together in one local-first directory.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 440)

                    HStack(spacing: 10) {
                        Button {
                            model.openAppleContactsSync()
                        } label: {
                            Label("Sync Apple Contacts", systemImage: "person.crop.circle.badge.checkmark")
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                        .disabled(!ready || model.busy)

                        Button {
                            model.openNewPersonPopover(for: nil, inPeopleBar: true)
                        } label: {
                            Label("New Person", systemImage: "person.badge.plus")
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                        .disabled(!ready || model.busy)

                        Button {
                            model.mode = .inbox
                        } label: {
                            Label("Browse Inbox", systemImage: "tray")
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                    }
                    .padding(.top, 4)
                }
                .padding(.top, 24)

                if !model.frequentUnlinkedSenders.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Frequent people from your notifications")
                                    .font(.headline)
                                Text("Add frequent senders to your contact book and automatically link their alerts.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }

                        Divider()

                        ForEach(model.frequentUnlinkedSenders) { sender in
                            HStack(spacing: 10) {
                                PersonMonogram(name: sender.title, size: 32, tokens: tokens, prominent: false)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(sender.title)
                                        .font(.callout.weight(.medium))
                                        .lineLimit(1)
                                    HStack(spacing: 6) {
                                        Text(sender.app)
                                            .font(.caption2.weight(.medium))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1.5)
                                            .background(Capsule().fill(tokens.subtleFill))
                                        Text(sender.alertCount == 1 ? "1 alert" : "\(sender.alertCount) alerts")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Text("· \(Date(timeIntervalSince1970: sender.lastCapturedAt).formatted(.relative(presentation: .named)))")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer(minLength: 8)
                                Button {
                                    model.quickAddFrequentSender(sender)
                                } label: {
                                    Label("Add", systemImage: "plus")
                                }
                                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                                .disabled(!ready || model.busy)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: 560, alignment: .leading)
                    .notifdexSurface(.card)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Getting started")
                            .font(.headline)
                        Label("Create a person card with New Person to track handles, workspaces, and notes.", systemImage: "person.badge.plus")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Label("Link any sender directly from Inbox to build a unified timeline across apps.", systemImage: "link")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Label("Pin important people to keep them at the top of your contact book and relationship map.", systemImage: "pin")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .padding(16)
                    .frame(maxWidth: 560, alignment: .leading)
                    .notifdexSurface(.card)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .notifdexSurface(.inboxList)
    }

    var peopleEmptyDetailState: some View {
        let tokens = themeTokens
        return VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(tokens.subtleFill)
                    .frame(width: 48, height: 48)
                Image(systemName: "person.text.rectangle")
                    .font(.system(size: 20, weight: .light))
                    .foregroundStyle(.secondary)
            }
            Text("Select a contact")
                .font(.system(size: 18, weight: .regular, design: .serif))
            Text("Choose a person from the directory to view their handles, recent notifications, and notes.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
            Button {
                model.openNewPersonPopover(for: nil, inPeopleBar: true)
            } label: {
                Label("New Person", systemImage: "person.badge.plus")
            }
            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
            .disabled(!ready || model.busy)
        }
        .padding(32)
        .frame(maxWidth: .infinity, minHeight: 280)
    }

    // MARK: - Templates & Relationship Activity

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
        .padding(12)
        .notifdexSurface(.card)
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
        .padding(12)
        .notifdexSurface(.card)
    }

    // MARK: - Contact Detail Card

    func personCard(id: String, name: String, showRecentActivity: Bool) -> some View {
        let tokens = themeTokens
        let cardIdentities = model.cardID == id ? model.identities : []
        let cardRules = model.cardID == id ? model.matchRules : []
        let isRenaming = model.renamingPersonID == id && !model.showingContactCardPopover
        let node = model.mode == .people
            ? model.relationshipSnapshot?.nodes.first(where: { $0.personID == id })
            : nil
        let isFullContactBook = model.mode == .people && !showRecentActivity

        return VStack(alignment: .leading, spacing: 14) {
            // Hero Header
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 12) {
                    PersonMonogram(
                        name: name,
                        size: isFullContactBook ? 46 : 32,
                        tokens: tokens,
                        prominent: true
                    )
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
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(name)
                                    .font(.system(size: isFullContactBook ? 22 : 18, weight: .regular, design: .serif))
                                    .lineLimit(1)
                                if node?.pinned == true {
                                    Image(systemName: "pin.fill")
                                        .font(.caption)
                                        .foregroundStyle(tokens.accent)
                                        .help("Pinned contact")
                                }
                            }
                            if isFullContactBook, let node {
                                HStack(spacing: 6) {
                                    if !node.category.isEmpty {
                                        Text(node.category)
                                            .font(.caption.weight(.medium))
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(Capsule().fill(tokens.subtleFill))
                                    }
                                    if let last = node.lastInteractionAt {
                                        Text("Active \(Date(timeIntervalSince1970: last).formatted(.relative(presentation: .named)))")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    } else {
                                        Text("No linked notifications yet")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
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
                            HStack(spacing: 6) {
                                Button {
                                    model.togglePinPerson(id)
                                } label: {
                                    Label(
                                        node?.pinned == true ? "Pinned" : "Pin",
                                        systemImage: node?.pinned == true ? "pin.fill" : "pin"
                                    )
                                    .font(.caption.weight(.medium))
                                }
                                .buttonStyle(NotifdexGlassButtonStyle(emphasis: node?.pinned == true ? .regular : .subtle))
                                .help(node?.pinned == true ? "Unpin contact" : "Pin contact to top of directory")

                                Button {
                                    model.openNote(personID: id, name: name)
                                } label: {
                                    Label("Add note", systemImage: "square.and.pencil")
                                        .font(.caption.weight(.medium))
                                }
                                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))

                                Menu {
                                    Button("Rename…") { model.startRename(personID: id, currentName: name) }
                                    Button("Merge with…") {
                                        if let current = model.people.first(where: { $0.id == id }) {
                                            model.mergeTargetSelectionID = ""
                                            model.personPendingMerge = current
                                        }
                                    }
                                    if let current = model.people.first(where: { $0.id == id }),
                                       current.isAppleContact || !current.sourceOrigin.isEmpty {
                                        Button("Unlink from Apple Contacts") {
                                            model.unlinkAppleContact(for: id)
                                        }
                                    }
                                    Button("Apply Founder Outreach") { model.applyFounderOutreach(to: id) }
                                    Divider()
                                    Button("Delete person…", role: .destructive) {
                                        model.personToDelete = PersonRecord(id: id, name: name)
                                    }
                                } label: {
                                    Image(systemName: "ellipsis.circle")
                                        .font(.system(size: 15))
                                        .foregroundStyle(.secondary)
                                }
                                .menuStyle(.borderlessButton)
                                .fixedSize()
                                .help("More contact actions")
                            }
                        }
                    }
                }

                if model.cardID == id {
                    if let currentPerson = model.people.first(where: { $0.id == id }) {
                        if currentPerson.isAppleContact || !currentPerson.sourceOrigin.isEmpty {
                            HStack(spacing: 6) {
                                Image(systemName: "person.crop.circle.badge.checkmark")
                                    .font(.caption2)
                                    .foregroundStyle(tokens.accent)
                                let originSuffix = currentPerson.sourceOrigin.isEmpty ? "" : " · \(currentPerson.sourceOrigin)"
                                Text("Synced from Apple Contacts\(originSuffix)")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(tokens.subtleFill))
                        }

                        if !model.dismissedMergeSuggestionPersonIDs.contains(id),
                           let candidate = AppleContactsSyncPlanner.suggestedMergeCandidate(
                               for: currentPerson,
                               allPeople: model.people,
                               identitiesByPerson: model.allIdentities
                           ) {
                            HStack(spacing: 8) {
                                Image(systemName: "arrow.triangle.merge")
                                    .font(.caption)
                                    .foregroundStyle(tokens.accent)
                                Text("Matches “\(candidate.name)” from Apple Contacts")
                                    .font(.caption)
                                Spacer()
                                Button("Merge") {
                                    model.mergePerson(sourceID: candidate.id, intoTargetID: currentPerson.id)
                                }
                                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                                .controlSize(.small)
                                Button {
                                    model.dismissedMergeSuggestionPersonIDs.insert(id)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.caption2)
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8).fill(tokens.subtleFill))
                        }
                    }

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
                }
            }
            .padding(isFullContactBook ? 14 : 0)
            .modifier(ContactBookCardModifier(enabled: isFullContactBook))

            // Channels & Handles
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
                .padding(isFullContactBook ? 14 : 0)
                .modifier(ContactBookCardModifier(enabled: isFullContactBook))
            }

            // Recent Notifications (embedded in Contact Book detail pane)
            if isFullContactBook {
                personRecentNotificationsCard(tokens: tokens)
            }

            // Personal Notes
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Notes").font(.headline)
                    Spacer()
                    Button("Add note…") { model.openNote(personID: id, name: name) }
                }
                if model.mode == .people, model.workspaceID != nil {
                    Text("Notes and template progress are shared across this person's workspaces.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if model.cardID == id && model.notes.isEmpty {
                    Text("No notes yet.").font(.callout).foregroundStyle(.secondary)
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
                    .padding(.vertical, 2)
                }
            }
            .padding(isFullContactBook ? 14 : 0)
            .modifier(ContactBookCardModifier(enabled: isFullContactBook))

            // Templates
            if model.mode == .people, model.cardID == id, let assignment = model.templateAssignment {
                templateProgress(assignment, for: id)
            }

            // Relationship Map & Activity Settings (collapsible in List mode, always visible in Map mode)
            if model.mode == .people, model.cardID == id, let node {
                if model.peopleDisplayMode == .map {
                    relationshipActivitySection(for: node, tokens: tokens)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Button {
                            model.showingRelationshipSettings.toggle()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: model.showingRelationshipSettings ? "chevron.down" : "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Text("Relationship map & category")
                                    .font(.callout.weight(.medium))
                                Spacer()
                                Text("\(node.interactionCount) in \(model.relationshipWindow.shortLabel)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if model.showingRelationshipSettings {
                            relationshipActivitySection(for: node, tokens: tokens)
                        }
                    }
                }
            }

            // Embedded timeline when shown inside Inbox alert detail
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

    private func personRecentNotificationsCard(tokens: ThemeTokens) -> some View {
        let rows = Array(model.visibleEntries.prefix(min(model.limit, 12)))
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Recent notifications")
                    .font(.headline)
                if !model.visibleEntries.isEmpty {
                    Text("\(model.visibleEntries.count)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(tokens.subtleFill))
                }
                Spacer()
            }

            if rows.isEmpty {
                Text("No linked notifications yet. Add a handle above or link an alert from Inbox.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(rows) { entry in
                        Button {
                            model.selected = entry.id
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Circle()
                                    .fill(entry.isRead ? Color.clear : tokens.accent)
                                    .frame(width: 6, height: 6)
                                    .padding(.top, 6)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(entry.app.isEmpty ? "Unknown app" : entry.app)
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                        Spacer(minLength: 4)
                                        Text(Date(timeIntervalSince1970: entry.capturedAt).formatted(.relative(presentation: .named)))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    if !entry.title.isEmpty {
                                        Text(entry.title)
                                            .font(.callout.weight(entry.isRead ? .regular : .medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                    }
                                    if !entry.body.isEmpty {
                                        Text(entry.body)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(tokens.subtleFill.opacity(0.6))
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                if model.visibleEntries.count > rows.count {
                    Button("Show more") {
                        model.loadMore()
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                    .font(.caption)
                }
            }
        }
        .padding(14)
        .notifdexSurface(.card)
    }
}

private struct ContactBookCardModifier: ViewModifier {
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.notifdexSurface(.card)
        } else {
            content
        }
    }
}
#endif
