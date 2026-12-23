#if os(macOS)
import AppKit
import SwiftUI
import NotifdexCore

@MainActor
struct PersonMonogram: View {
    let name: String
    let size: CGFloat
    let tokens: ThemeTokens
    var prominent: Bool = false
    var avatarData: Data? = nil

    var body: some View {
        if let avatarData, let image = NSImage(data: avatarData) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(Circle())
                .overlay {
                    Circle()
                        .strokeBorder(prominent ? tokens.accent : tokens.hairline, lineWidth: prominent ? 1.5 : 0.75)
                }
                .accessibilityHidden(true)
        } else {
            let letters = ContactSuggestions.initials(for: name)
            Circle()
                .fill(prominent ? tokens.accent : tokens.accent.opacity(0.16))
                .overlay {
                    Circle()
                        .strokeBorder(prominent ? Color.clear : tokens.accent.opacity(0.32), lineWidth: 0.75)
                }
                .overlay {
                    Text(letters)
                        .font(.system(size: max(9, size * 0.40), weight: .semibold, design: .rounded))
                        .foregroundStyle(prominent ? tokens.accentText : tokens.accent)
                }
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}

struct WrappingChipLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6

    private struct Row {
        var items: [(subview: LayoutSubview, size: CGSize)] = []
        var height: CGFloat = 0
        var width: CGFloat = 0
    }

    private func computeRows(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        let itemProposal = ProposedViewSize(
            width: maxWidth.isFinite ? maxWidth : nil,
            height: nil
        )
        var rows: [Row] = []
        var current = Row()

        for subview in subviews {
            let measured = subview.sizeThatFits(itemProposal)
            let clampedWidth = maxWidth.isFinite ? min(measured.width, maxWidth) : measured.width
            let size = CGSize(width: clampedWidth, height: measured.height)
            let nextWidth = current.items.isEmpty ? size.width : current.width + horizontalSpacing + size.width
            if !current.items.isEmpty, nextWidth > maxWidth {
                rows.append(current)
                current = Row(items: [(subview, size)], height: size.height, width: size.width)
            } else {
                current.items.append((subview, size))
                current.width = nextWidth
                current.height = max(current.height, size.height)
            }
        }
        if !current.items.isEmpty {
            rows.append(current)
        }
        return rows
    }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let rows = computeRows(maxWidth: maxWidth, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.enumerated().reduce(CGFloat(0)) { partial, pair in
            partial + pair.element.height + (pair.offset > 0 ? verticalSpacing : 0)
        }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let rows = computeRows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX
            for item in row.items {
                let itemY = y + (row.height - item.size.height) / 2
                item.subview.place(
                    at: CGPoint(x: x, y: itemY),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: item.size.width, height: item.size.height)
                )
                x += item.size.width + horizontalSpacing
            }
            y += row.height + verticalSpacing
        }
    }
}

@MainActor
struct ContactWorkspacesControl: View {
    @ObservedObject var model: WorkflowModel
    let target: WorkflowModel.WorkspaceChecklistTarget
    let selectedIDs: Set<String>
    let tokens: ThemeTokens
    let ready: Bool
    var prominentTitle: Bool = false
    let onToggleWorkspace: (WorkspaceRecord, Bool) -> Void

    private var selectedWorkspaces: [WorkspaceRecord] {
        ContactWorkspaceSelection.selectedWorkspaces(from: model.workspaces, selectedIDs: selectedIDs)
    }

    private var isOpen: Bool {
        model.isWorkspaceChecklistOpen(for: target)
    }

    var body: some View {
        let selected = selectedWorkspaces
        let summary = ContactWorkspaceSelection.accessibilitySummary(selectedWorkspaces: selected)

        VStack(alignment: .leading, spacing: 6) {
            Text(ContactWorkspaceSelection.controlTitle)
                .font(prominentTitle ? .headline : .caption.weight(.semibold))
                .foregroundStyle(prominentTitle ? .primary : .secondary)

            WrappingChipLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                if selected.isEmpty {
                    Text(ContactWorkspaceSelection.emptyStateText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 3)
                } else {
                    ForEach(selected) { workspace in
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(tokens.accent)
                                .accessibilityHidden(true)
                            Text(workspace.name)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background {
                            Capsule(style: .continuous)
                                .fill(tokens.accent.opacity(0.16))
                                .overlay {
                                    Capsule(style: .continuous)
                                        .strokeBorder(tokens.accent.opacity(0.55), lineWidth: 1)
                                }
                        }
                        .help(workspace.name)
                    }
                }

                Button {
                    model.toggleWorkspaceChecklist(target)
                } label: {
                    HStack(spacing: 4) {
                        Text(ContactWorkspaceSelection.editButtonTitle)
                        Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .accessibilityHidden(true)
                    }
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                .disabled(!ready || model.busy)
                .accessibilityLabel(ContactWorkspaceSelection.editButtonTitle)
                .accessibilityValue(summary)
                .accessibilityHint(isOpen ? "Closes workspace checklist" : "Opens workspace checklist")
            }

            if isOpen {
                checklistPanel
            }
        }
    }

    private var checklistPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Select workspaces")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(ContactWorkspaceSelection.doneButtonTitle) {
                    model.closeWorkspaceChecklist()
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                .disabled(model.busy)
            }

            if model.workspaces.isEmpty {
                Text("No workspaces yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 2)
            } else {
                Group {
                    if model.workspaces.count > 6 {
                        ScrollView {
                            checklistRows
                        }
                        .frame(minHeight: 132, idealHeight: 168, maxHeight: 190)
                    } else {
                        checklistRows
                    }
                }
            }

            Divider()

            if model.showingInlineNewWorkspace {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Workspace name", text: $model.inlineWorkspaceName)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            if !model.inlineWorkspaceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                model.createInlineWorkspace(for: target)
                            }
                        }
                    HStack(spacing: 6) {
                        Spacer()
                        Button("Cancel") {
                            model.cancelInlineNewWorkspace()
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                        Button("Add") {
                            model.createInlineWorkspace(for: target)
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                        .disabled(!ready || model.busy || model.inlineWorkspaceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    if let error = model.inlineWorkspaceError {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                Button {
                    model.startInlineNewWorkspace()
                } label: {
                    Label(ContactWorkspaceSelection.newWorkspaceButtonTitle, systemImage: "plus")
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                .disabled(!ready || model.busy)
            }
        }
        .padding(10)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.85))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(tokens.hairlineStrong, lineWidth: 1)
                }
        }
    }

    private var checklistRows: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(model.workspaces) { workspace in
                let isSelected = selectedIDs.contains(workspace.id)
                Button {
                    onToggleWorkspace(workspace, !isSelected)
                } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(isSelected ? tokens.accent : Color.secondary)
                            .padding(.top, 1)
                            .accessibilityHidden(true)
                        Text(workspace.name)
                            .font(.system(size: 12.5, weight: isSelected ? .medium : .regular))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(tokens.accent.opacity(0.16))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(tokens.accent.opacity(0.42), lineWidth: 0.75)
                                }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!ready || model.busy)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(workspace.name)
                .accessibilityValue(ContactWorkspaceSelection.checklistRowAccessibilityValue(isSelected: isSelected))
                .accessibilityHint(ContactWorkspaceSelection.checklistRowAccessibilityHint(workspaceName: workspace.name, isSelected: isSelected))
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
            }
        }
    }
}

@MainActor
struct NewPersonPopoverView: View {
    @ObservedObject var model: WorkflowModel
    let platforms: [String]
    let tokens: ThemeTokens
    let ready: Bool

    var body: some View {
        let linkingAlert = model.newPersonLinkingAlertID != nil
        let trimmedName = model.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedHandle = model.newPersonHandle.trimmingCharacters(in: .whitespacesAndNewlines)
        let canCopyName = !trimmedName.isEmpty && trimmedName != trimmedHandle
        let effectivePattern = model.effectiveNewPersonMatchPattern
        let showAutoLinkToggle = !effectivePattern.isEmpty && model.newPersonPlatform != "Unknown app"

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(linkingAlert ? "New Person & Link" : "New Person")
                    .font(.headline)
                Spacer()
                Button {
                    model.cancelNewPersonPopover()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("Display name")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("e.g. Maya Lin", text: $model.name)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        if !trimmedName.isEmpty && !model.isNewPersonMatchPatternTooShort {
                            model.submitNewPersonPopover()
                        }
                    }
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text("Handle or address (optional)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Button {
                        model.copyNewPersonNameToHandle()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: model.newPersonHandleCopied ? "checkmark" : "arrow.down.doc")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text(model.newPersonHandleCopied ? "Copied" : (trimmedName == trimmedHandle && !trimmedName.isEmpty ? "Matched" : "Use name"))
                                .font(.caption2.weight(.medium))
                        }
                        .foregroundStyle(
                            model.newPersonHandleCopied
                                ? Color.green
                                : (canCopyName ? tokens.accent : Color.secondary)
                        )
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                    .disabled(!ready || model.busy || !canCopyName)
                    .help("Copy display name into handle")
                    .accessibilityLabel("Use display name as handle")
                }

                HStack(spacing: 6) {
                    Picker("App", selection: $model.newPersonPlatform) {
                        ForEach(platforms, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .onChange(of: model.newPersonPlatform) { _, _ in
                        model.refreshNewPersonMatchPreviewCount()
                    }

                    Picker(
                        "Match",
                        selection: Binding(
                            get: { model.newPersonMatchMode },
                            set: { model.updateNewPersonMatchMode($0) }
                        )
                    ) {
                        ForEach(PersonMatchMode.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .help("How incoming \(model.newPersonPlatform) alert titles match this rule")

                    TextField("Handle or text", text: $model.newPersonHandle)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: model.newPersonHandle) { _, _ in
                            model.newPersonHandleCopied = false
                            model.refreshNewPersonMatchPreviewCount()
                        }
                }
            }

            ContactWorkspacesControl(
                model: model,
                target: .newPersonDraft,
                selectedIDs: model.newPersonWorkspaceIDs,
                tokens: tokens,
                ready: ready
            ) { workspace, _ in
                model.newPersonWorkspaceIDs = ContactWorkspaceSelection.toggling(
                    workspace.id,
                    in: model.newPersonWorkspaceIDs
                )
            }

            if showAutoLinkToggle {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(isOn: $model.newPersonRememberMatch) {
                        let countSuffix = model.newPersonRememberMatch
                            ? model.newPersonMatchPreviewCount.map { " · \($0) existing" } ?? ""
                            : ""
                        Text("Auto-link \(model.newPersonPlatform) alerts \(model.newPersonMatchMode.sentenceVerb) “\(effectivePattern)”\(countSuffix)")
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .toggleStyle(.checkbox)
                    .onChange(of: model.newPersonRememberMatch) { _, _ in
                        model.refreshNewPersonMatchPreviewCount()
                    }

                    if model.isNewPersonMatchPatternTooShort {
                        Text("\(model.newPersonMatchMode.displayName) rules need at least \(model.newPersonMatchMode.minimumLength) characters.")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .padding(.leading, 18)
                    }
                }
            }

            if let error = model.popoverError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button("Cancel") {
                    model.cancelNewPersonPopover()
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button(linkingAlert ? "Create & Link" : "Create") {
                    model.submitNewPersonPopover()
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                .keyboardShortcut(.defaultAction)
                .disabled(!ready || model.busy || trimmedName.isEmpty || model.isNewPersonMatchPatternTooShort)
            }
        }
        .padding(16)
        .frame(width: 368)
        .fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor
struct SearchablePersonPopoverView: View {
    enum Purpose {
        case linkAlert(InboxEntry)
        case switchPerson
    }

    @ObservedObject var model: WorkflowModel
    let purpose: Purpose
    let tokens: ThemeTokens
    let ready: Bool

    private var basePeople: [PersonRecord] {
        switch purpose {
        case .linkAlert: return model.people
        case .switchPerson: return model.visiblePeople
        }
    }

    private var trimmedQuery: String {
        model.personSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredPeople: [PersonRecord] {
        let query = trimmedQuery.lowercased()
        guard !query.isEmpty else { return basePeople }
        return basePeople.filter { person in
            if person.name.lowercased().contains(query) { return true }
            let handles = model.allIdentities[person.id] ?? []
            return handles.contains {
                $0.identifier.lowercased().contains(query) || $0.platform.lowercased().contains(query)
            }
        }
    }

    private var titleText: String {
        switch purpose {
        case .linkAlert(let alert):
            return alert.personID == nil ? "Add to Existing Person" : "Change Linked Person"
        case .switchPerson:
            return "Switch Person"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(titleText).font(.headline)
                Spacer()
                Button {
                    close()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField("Search name or handle…", text: $model.personSearchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                if !model.personSearchQuery.isEmpty {
                    Button {
                        model.personSearchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .notifdexSurface(.pill)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if filteredPeople.isEmpty && trimmedQuery.isEmpty {
                        Text("No people yet.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 12)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                    ForEach(filteredPeople) { person in
                        personRow(person)
                    }
                    if case .linkAlert(let alert) = purpose,
                       !trimmedQuery.isEmpty,
                       !filteredPeople.contains(where: { $0.name.caseInsensitiveCompare(trimmedQuery) == .orderedSame }) {
                        Divider().padding(.vertical, 4)
                        Button {
                            model.quickCreatePerson(named: trimmedQuery, linking: alert)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "plus.circle.fill")
                                    .foregroundStyle(tokens.accent)
                                Text("Create “\(trimmedQuery)” and link")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(tokens.accent)
                                    .lineLimit(1)
                                Spacer()
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 7)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!ready || model.busy)
                    }
                }
            }
            .frame(maxHeight: 240)

            if case .linkAlert(let alert) = purpose, alert.personID != nil {
                Divider()
                Button(role: .destructive) {
                    model.linkAlert(alert.id, to: nil)
                } label: {
                    Label("Unlink and skip matching rules", systemImage: "link.badge.plus")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.red)
                .disabled(!ready || model.busy)
            }
        }
        .padding(14)
        .frame(width: 300)
    }

    private func personRow(_ person: PersonRecord) -> some View {
        let handles = model.allIdentities[person.id] ?? []
        let handleSummary = handles.prefix(2).map { "\($0.platform) · \($0.identifier)" }.joined(separator: "  ")
        let isSelected: Bool = switch purpose {
        case .linkAlert(let alert): alert.personID == person.id
        case .switchPerson: model.person == person.id
        }

        return Button {
            switch purpose {
            case .linkAlert(let alert):
                model.linkAlert(alert.id, to: person.id)
            case .switchPerson:
                model.person = person.id
                model.selected = nil
                model.identifier = ""
                model.showingPeopleSwitcherPopover = false
            }
        } label: {
            HStack(spacing: 9) {
                PersonMonogram(name: person.name, size: 24, tokens: tokens, prominent: isSelected)
                VStack(alignment: .leading, spacing: 1) {
                    Text(person.name)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !handleSummary.isEmpty {
                        Text(handleSummary)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tokens.accent)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(tokens.selectionFill)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!ready || model.busy)
    }

    private func close() {
        switch purpose {
        case .linkAlert: model.showingExistingPersonPopover = false
        case .switchPerson: model.showingPeopleSwitcherPopover = false
        }
    }
}

@MainActor
struct ContactCardPopoverView: View {
    @ObservedObject var model: WorkflowModel
    let personID: String
    let personName: String
    let alert: InboxEntry
    let platforms: [String]
    let tokens: ThemeTokens
    let ready: Bool

    private var identities: [PersonIdentity] {
        model.cardID == personID ? model.identities : (model.allIdentities[personID] ?? [])
    }

    private var isRenaming: Bool {
        model.renamingPersonID == personID
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header: Monogram + Name / Inline Rename + Open in People
            HStack(alignment: .center, spacing: 10) {
                PersonMonogram(name: personName, size: 34, tokens: tokens, prominent: true)
                VStack(alignment: .leading, spacing: 2) {
                    if isRenaming {
                        HStack(spacing: 6) {
                            TextField("Display name", text: $model.renamePersonDraft)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit { model.commitRename() }
                            Button("Save") { model.commitRename() }
                                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                                .disabled(!ready || model.busy || model.renamePersonDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    } else {
                        HStack(spacing: 6) {
                            Text(personName)
                                .font(.system(size: 14, weight: .semibold))
                                .lineLimit(1)
                            Button {
                                model.startRename(personID: personID, currentName: personName)
                            } label: {
                                Image(systemName: "pencil")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Rename person")
                            .accessibilityLabel("Rename \(personName)")
                        }
                        Text("\(identities.count) \(identities.count == 1 ? "handle" : "handles") · \(model.notes.count) \(model.notes.count == 1 ? "note" : "notes")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                if !isRenaming {
                    Button {
                        model.jumpToPerson(personID)
                    } label: {
                        HStack(spacing: 3) {
                            Text("People")
                            Image(systemName: "arrow.right")
                                .font(.system(size: 10, weight: .medium))
                        }
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                    .help("Open full profile in People")
                }
            }

            Divider()

            // Unified per-app channels (handles + matching rules)
            PersonChannelsSection(
                model: model,
                personID: personID,
                identities: identities,
                matchRules: model.cardID == personID ? model.matchRules : [],
                platforms: platforms,
                defaultAddPlatform: ContactSuggestions.defaultPlatform(for: alert.app),
                addButtonTitle: "+ Add \(ContactSuggestions.defaultPlatform(for: alert.app)) handle",
                tokens: tokens,
                ready: ready,
                compact: true,
                allowsEditing: true
            )

            // Contact workspaces section
            ContactWorkspacesControl(
                model: model,
                target: .contactPopover(personID),
                selectedIDs: model.cardID == personID ? model.personWorkspaceIDs : [],
                tokens: tokens,
                ready: ready
            ) { workspace, isMember in
                model.edit({
                    try $0.setWorkspaceMembership(
                        person: personID,
                        workspace: workspace.id,
                        isMember: isMember
                    )
                }, inPopover: true)
            }

            if let error = model.popoverError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            // Footer actions
            HStack(spacing: 8) {
                Button {
                    model.showingContactCardPopover = false
                    model.openNote(personID: personID, name: personName)
                } label: {
                    Label("Add note…", systemImage: "square.and.pencil")
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))

                Spacer()

                Button("Change…") {
                    model.openExistingPersonPopover()
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))

                Button("Unlink") {
                    model.linkAlert(alert.id, to: nil)
                }
                .buttonStyle(.plain)
                .font(.caption.weight(.medium))
                .foregroundStyle(.red)
            }
            .disabled(!ready || model.busy)
        }
        .padding(16)
        .frame(width: 340)
    }
}
#endif
