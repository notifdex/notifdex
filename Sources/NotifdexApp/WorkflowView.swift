#if os(macOS)
import AppKit
import SwiftUI
import NotifdexCore
import NotifdexMac

struct NoteDraft: Identifiable {
    let id = UUID()
    let personID: String?
    let personName: String?
    let noteID: String?
}

struct FolderDraft: Identifiable {
    let id = UUID()
    let folderID: String?
}

enum NoteCollection: String, CaseIterable, Identifiable {
    case mine = "My Notes"
    case people = "People Notes"

    var id: Self { self }
}

enum NoteFolderFilter: Hashable {
    case all
    case unfiled
    case folder(String)

    func includes(_ folderID: String?) -> Bool {
        switch self {
        case .all: true
        case .unfiled: folderID == nil
        case .folder(let id): folderID == id
        }
    }

    var folderID: String? {
        if case .folder(let id) = self { return id }
        return nil
    }
}

struct TemplateRemoval {
    let personID: String
    let definition: RelationshipTemplate
}

enum WorkflowMode: String, CaseIterable, Hashable, Identifiable {
    case inbox = "Inbox"
    case today = "Today"
    case people = "People"
    case notes = "Notes"
    case docs = "Docs"
    case flagged = "Flagged"
    case saved = "Saved"
    case hidden = "Hidden"

    var id: String { rawValue }
    var hasTriageControls: Bool { self == .inbox || self == .flagged }
    var isLibrary: Bool { self == .notes || self == .docs }

    var symbol: String {
        switch self {
        case .inbox: "tray"
        case .today: "calendar"
        case .people: "person.2"
        case .notes: "note.text"
        case .docs: "doc.text"
        case .flagged: "flag"
        case .saved: "bookmark"
        case .hidden: "eye.slash"
        }
    }
}

struct HideRulePreview: Identifiable {
    let id = UUID()
    let matches: [InboxRuleMatch]
    let count: Int

    init(match: InboxRuleMatch, count: Int) {
        self.matches = [match]
        self.count = count
    }

    init(matches: [InboxRuleMatch], count: Int) {
        self.matches = matches
        self.count = count
    }
}

enum InboxHide: Equatable {
    case alert(Int64)
    case alerts([Int64])
    case rule(InboxRuleMatch)
    case rules([InboxRuleMatch])

    var message: String {
        switch self {
        case .alert: return "Alert hidden."
        case .alerts(let ids): return ids.count == 1 ? "Alert hidden." : "\(ids.count) alerts hidden."
        case .rule: return "Matching alerts hidden."
        case .rules(let matches):
            return matches.count == 1 ? "Matching alerts hidden." : "Matching alerts hidden (\(matches.count) rules)."
        }
    }

    func apply(to store: CaptureStore) throws {
        switch self {
        case .alert(let id): try store.hideAlert(id)
        case .alerts(let ids): try store.hideAlerts(ids)
        case .rule(let match):
            guard try store.addHideRule(match) else {
                throw StoreError(description: "That hide rule already exists.")
            }
        case .rules(let matches):
            _ = try store.addHideRules(matches)
        }
    }

    func remove(from store: CaptureStore) throws {
        switch self {
        case .alert(let id): try store.restoreAlert(id)
        case .alerts(let ids): try store.restoreAlerts(ids)
        case .rule(let match): try store.removeHideRule(match)
        case .rules(let matches): try store.removeHideRules(matches)
        }
    }
}

@MainActor
final class WorkflowModel: ObservableObject {
    @Published var mode: WorkflowMode = .inbox
    @Published var app: String?
    @Published var search = ""
    @Published var inboxPresentation = InboxPresentation()
    @Published var readFilter: InboxQuery.ReadFilter = .all
    @Published var captureOrder: InboxQuery.Order = .newestFirst
    @Published var person: String?
    @Published var workspaceID: String?
    @Published var showingNewWorkspace = false
    @Published var workspaceName = ""
    @Published var selectedIDs: Set<Int64> = []
    @Published var inspectorPane = InspectorPaneState()
    @Published var inboxDetailWidth: CGFloat?
    @Published var hoveredMode: WorkflowMode?
    @Published var hoveredUtilityModal: UtilityModalKind?
    @Published var hoveredAppSection: String?
    @Published var hoveringDivider = false
    @Published var draggingDivider = false
    @Published var name = ""
    @Published var identityApp = "Messages"
    @Published var identifier = ""
    @Published var due = Date()
    @Published var matchPreview: PersonMatchPreview?
    @Published var hideRulePreview: HideRulePreview?
    @Published var noteDraft: NoteDraft?
    @Published var noteTitle = ""
    @Published var noteBody = ""
    @Published var noteFolderID: String?
    @Published var noteCollection: NoteCollection = .mine
    @Published var notebookFolder: NoteFolderFilter = .all
    @Published var notebookPersonID: String?
    @Published var folderDraft: FolderDraft?
    @Published var folderName = ""
    @Published var confirmingFolderDeletion = false
    @Published private(set) var noteFolders: [NoteFolder] = []
    @Published private(set) var personalNotes: [PersonalNote] = []
    @Published private(set) var notebookPeopleNotes: [PersonNote] = []
    @Published private var loadedNotebookPersonID: String?
    @Published var confirmingNoteDeletion = false
    @Published var templateRemoval: TemplateRemoval?
    @Published private(set) var notes: [PersonNote] = []
    @Published private(set) var templateAssignment: RelationshipTemplateAssignment?
    @Published private(set) var matchRules: [PersonMatchRule] = []
    @Published private(set) var limit = 50
    @Published private(set) var entries: [InboxEntry] = []
    @Published private(set) var provenanceBadgesByID: [Int64: [String]] = [:]
    @Published private(set) var rules: [InboxFilter] = []
    @Published private(set) var lastHide: InboxHide?
    @Published private(set) var loadedQuery: InboxQuery?
    @Published private var loadedAlert: InboxEntry?
    @Published private(set) var people: [PersonRecord] = []
    @Published private(set) var allIdentities: [String: [PersonIdentity]] = [:]
    @Published private(set) var inlineMatchPreview: PersonMatchPreview?
    @Published private(set) var workspaces: [WorkspaceRecord] = []
    @Published private(set) var personWorkspaceIDs: Set<String> = []
    @Published private var workspacePeople: [PersonRecord] = []
    @Published private(set) var cardID: String?
    @Published private(set) var identities: [PersonIdentity] = []
    @Published private(set) var timeline: [InboxEntry] = []
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    @Published private(set) var sheetError: String?
    @Published private(set) var popoverError: String?

    enum WorkspaceChecklistTarget: Equatable {
        case newPersonDraft
        case contactPopover(String)
        case personCard(String)
    }

    // Contact UX popover & inline edit state
    @Published var showingNewPersonPopover = false
    @Published var showingPeopleNewPersonPopover = false
    @Published var showingExistingPersonPopover = false
    @Published var showingContactCardPopover = false
    @Published var showingPeopleSwitcherPopover = false
    @Published var newPersonLinkingAlertID: Int64?
    @Published var newPersonWorkspaceIDs: Set<String> = []
    @Published var openWorkspaceChecklist: WorkspaceChecklistTarget?
    @Published var showingInlineNewWorkspace = false
    @Published var inlineWorkspaceName = ""
    @Published var inlineWorkspaceError: String?
    @Published var newPersonPlatform = "Messages"
    @Published var newPersonHandle = ""
    @Published var newPersonRememberMatch = false
    @Published var personSearchQuery = ""
    @Published var showingAddHandleInline = false
    @Published var renamingPersonID: String?
    @Published var renamePersonDraft = ""
    @Published var personToDelete: PersonRecord?
    @Published var dismissedSuggestionAlertIDs: Set<Int64> = []
    @Published var dismissedRuleBannerAlertIDs: Set<Int64> = []
    @Published var dismissedHandleBannerAlertIDs: Set<Int64> = []

    // Relationship Network & People Map state (#117)
    @Published var peopleDisplayMode: PeopleDisplayMode = .list
    @Published var relationshipWindow: RelationshipActivityWindow = .thirtyDays
    @Published var mapActivityFilter: PeopleMapActivityFilter = .all
    @Published var mapCategoryFilter: String?
    @Published private(set) var relationshipSnapshot: RelationshipNetworkSnapshot?
    @Published var mapZoom: CGFloat = 1.0
    @Published var mapOffset: CGSize = .zero
    @Published var mapDragStartOffset: CGSize = .zero
    @Published var hoveredMapPersonID: String?
    @Published var relationshipCategoryDraft = ""

    private let worker: CaptureWorker
    private let onLocalChange: (() -> Void)?
    private var generation = 0

    init(worker: CaptureWorker, onLocalChange: (() -> Void)? = nil) {
        self.worker = worker
        self.onLocalChange = onLocalChange
    }

    var scope: InboxQuery.Scope {
        switch mode {
        case .inbox, .saved: return .inbox(app: app, saved: mode == .saved)
        case .flagged: return .flagged(app: app)
        case .hidden: return .hidden(app: app)
        case .people: return .person(person ?? "")
        case .today: return .followUps
        case .notes, .docs: return .person("")
        }
    }

    var query: InboxQuery {
        InboxQuery(scope: scope, search: search, limit: limit + 1,
                   readFilter: mode.hasTriageControls ? readFilter : .all,
                   order: mode.hasTriageControls ? captureOrder : .newestFirst,
                   workspaceID: mode == .people ? workspaceID : nil)
    }

    private var isCurrentQuery: Bool {
        guard var previous = loadedQuery else { return false }
        previous.limit = query.limit
        return previous == query
    }

    var visibleEntries: [InboxEntry] { isCurrentQuery ? entries : [] }

    var visiblePeople: [PersonRecord] {
        guard let workspaceID else { return people }
        return loadedQuery?.workspaceID == workspaceID ? workspacePeople : []
    }

    var selected: Int64? {
        get { InboxSelectionState.autoMarkReadID(for: selectedIDs) }
        set { selectedIDs = newValue.map { [$0] } ?? [] }
    }

    var isMultiSelecting: Bool { selectedIDs.count > 1 }

    var selectedEntries: [InboxEntry] {
        InboxSelectionState.resolveTargets(ids: selectedIDs, visibleEntries: visibleEntries)
    }

    var selectedBulkSummary: InboxBulkActionSummary {
        InboxBulkActionSummary(entries: selectedEntries)
    }

    func clearSelection() {
        selectedIDs.removeAll()
    }

    func dismissInspector() {
        let nextSelection = inspectorPane.dismiss(
            isPeopleMode: mode == .people,
            currentSelection: selectedIDs
        )
        if selectedIDs != nextSelection {
            selectedIDs = nextSelection
        }
    }

    func toggleInspector() {
        guard !mode.isLibrary else { return }
        let visibleIDs = visibleEntries.prefix(limit).map(\.id)
        let nextSelection = inspectorPane.toggle(
            isPeopleMode: mode == .people,
            currentSelection: selectedIDs,
            visibleIDs: visibleIDs
        )
        if selectedIDs != nextSelection {
            selectedIDs = nextSelection
        }
    }

    func selectAllVisible() {
        selectedIDs = Set(visibleEntries.prefix(limit).map(\.id))
    }

    var alert: InboxEntry? {
        guard isCurrentQuery, let single = selected else { return nil }
        return entries.first { $0.id == single } ?? (loadedAlert?.id == single ? loadedAlert : nil)
    }

    func load(query: InboxQuery) {
        guard self.query == query else { return }
        generation += 1
        let request = generation
        guard mode != .docs else { return }
        if mode == .notes {
            loadNotebook(request: request)
            return
        }
        let mode = self.mode
        let selected = selected
        let person = person
        let isPeople = mode == .people
        let keepsOpenDetail = mode.hasTriageControls
        let relationshipWindow = self.relationshipWindow
        worker.withStore({ store in
            let fetchQuery = InboxQuery(
                scope: query.scope,
                search: query.search,
                limit: min(2000, query.limit * 2),
                readFilter: query.readFilter,
                order: query.order,
                workspaceID: query.workspaceID
            )
            let rawEntries = try store.inbox(fetchQuery)
            let provenance = try store.provenanceByObservationID()
            let collapsed = HybridInboxProjection.collapse(rawEntries, provenanceByID: provenance)
            let entries = Array(collapsed.prefix(query.limit)).map(\.primary)
            let badgesByID = Dictionary(uniqueKeysWithValues: collapsed.map { ($0.primary.id, $0.provenanceBadges) })
            var alert = entries.first { $0.id == selected }
                ?? collapsed.first { item in selected.map { item.observationIDs.contains($0) } ?? false }?.primary
            if alert == nil, keepsOpenDetail, let selected {
                alert = try store.selectedInboxEntry(selected, in: query)
            }
            let allPeople = try store.people()
            let allIdentities = try store.allIdentitiesByPerson()
            let scopedPeople = try query.workspaceID.map { try store.people(in: $0) } ?? allPeople
            let visiblePerson = scopedPeople.first { $0.id == person }?.id
            let card = isPeople ? visiblePerson : alert?.personID
            let rawTimeline = try (isPeople ? nil : card).map {
                try store.inbox(InboxQuery(scope: .person($0), limit: 24))
            } ?? []
            let timeline = Array(HybridInboxProjection.collapse(rawTimeline, provenanceByID: provenance).prefix(12)).map(\.primary)
            let identities = try card.map { try store.identities(for: $0) } ?? []
            let matches = try card.map { try store.personMatchRules(for: $0) } ?? []
            let notes = try card.map { try store.personNotes(for: $0) } ?? []
            let assignment = try (isPeople ? card : nil).flatMap { try store.templateAssignment(for: $0) }
            let membership = try card.map { try store.workspaceIDs(for: $0) } ?? []
            let inlineMatch: PersonMatchPreview? = {
                guard let alert, alert.personID != nil, alert.personRuleID == nil else { return nil }
                return try? store.previewPersonMatch(for: alert.id)
            }()
            let workspaceState = (options: try store.workspaces(), people: scopedPeople, memberships: membership)
            let snapshot = isPeople ? try store.relationshipNetworkSnapshot(window: relationshipWindow) : nil
            let contactExtras = (allIdentities: allIdentities, inlineMatch: inlineMatch, badgesByID: badgesByID, snapshot: snapshot)
            return (entries, allPeople, card, identities, timeline, try store.inboxFilters(),
                    matches, notes, alert, assignment, workspaceState, contactExtras)
        }, completion: { [weak self] result in
            guard let self, self.generation == request, self.mode == mode, self.query == query,
                  self.selected == selected else { return }
            switch result {
            case .success(let value):
                self.loadedQuery = query
                self.entries = value.0
                self.provenanceBadgesByID = value.11.badgesByID
                self.people = value.1
                self.cardID = value.2
                self.identities = value.3
                self.timeline = value.4
                self.rules = value.5
                self.matchRules = value.6
                self.notes = value.7
                self.loadedAlert = value.8
                self.templateAssignment = value.9
                self.workspaces = value.10.options
                self.workspacePeople = value.10.people
                self.personWorkspaceIDs = value.10.memberships
                self.allIdentities = value.11.allIdentities
                self.inlineMatchPreview = value.11.inlineMatch
                if let snapshot = value.11.snapshot {
                    self.relationshipSnapshot = snapshot
                    if let card = value.2,
                       let node = snapshot.nodes.first(where: { $0.personID == card }) {
                        self.relationshipCategoryDraft = node.category
                    } else if value.2 == nil {
                        self.relationshipCategoryDraft = ""
                    }
                }
                if isPeople, person != nil, value.2 == nil { self.person = nil }
                if isPeople, query.workspaceID != nil, selected != nil, value.8 == nil { self.selected = nil }
                if keepsOpenDetail, selected != nil, value.8 == nil { self.selected = nil }
                if self.selectedIDs.count > 1 {
                    let liveIDs = Set(value.0.map(\.id))
                    let pruned = self.selectedIDs.intersection(liveIDs)
                    if pruned != self.selectedIDs { self.selectedIDs = pruned }
                }
            case .failure(let error): self.error = String(describing: error)
            }
        })
    }

    func toggleAppSection(_ app: String) {
        inboxPresentation.toggle(app)
        clearSelectionIfCollapsed()
    }

    func clearSelectionIfCollapsed() {
        guard mode.hasTriageControls else { return }
        if let app = alert?.app, !inboxPresentation.isExpanded(app) {
            selected = nil
            return
        }
        let pruned = InboxSelectionState.pruningCollapsed(
            selection: selectedIDs,
            entries: entries,
            presentation: inboxPresentation
        )
        if pruned != selectedIDs { selectedIDs = pruned }
    }

    func loadMore() { limit = min(1000, limit + 50) }

    func edit(
        _ operation: @escaping (CaptureStore) throws -> Void,
        inSheet: Bool = false,
        inPopover: Bool = false,
        then: (() -> Void)? = nil
    ) {
        guard !busy else { return }
        busy = true
        if inSheet { sheetError = nil }
        else if inPopover { popoverError = nil }
        else { error = nil }
        worker.withStore(operation) { [weak self] result in
            guard let self else { return }
            self.busy = false
            switch result {
            case .success:
                if inSheet { self.sheetError = nil }
                if inPopover { self.popoverError = nil }
                then?()
                self.load(query: self.query)
                self.onLocalChange?()
            case .failure(let error):
                if inSheet { self.sheetError = String(describing: error) }
                else if inPopover { self.popoverError = String(describing: error) }
                else { self.error = String(describing: error) }
            }
        }
    }

    func applyFounderOutreach(to person: String) {
        edit({ store in
            let definition = try store.installTemplate(RelationshipTemplate.bundledFounderOutreach())
            try store.applyTemplate(definition, to: person)
        }, then: { [weak self] in
            guard let self, self.mode == .people, self.person == person else { return }
            self.selected = nil
        })
    }

    func removeTemplate(_ removal: TemplateRemoval) {
        edit { try $0.removeTemplate(removal.definition, from: removal.personID) }
    }

    var displayedNotebookPeopleNotes: [PersonNote] {
        loadedNotebookPersonID == notebookPersonID ? notebookPeopleNotes : []
    }

    private func loadNotebook(request: Int) {
        let personID = notebookPersonID
        worker.withStore({ store in
            let notes = try personID.map { try store.personNotes(for: $0) } ?? []
            return (try store.noteFolders(), try store.personalNotes(), try store.people(), notes)
        }, completion: { [weak self] result in
            guard let self, self.generation == request, self.mode == .notes,
                  self.notebookPersonID == personID else { return }
            switch result {
            case .success(let snapshot):
                self.noteFolders = snapshot.0
                self.personalNotes = snapshot.1
                self.people = snapshot.2
                self.notebookPeopleNotes = snapshot.3.sorted {
                    if $0.updatedAt == $1.updatedAt { return $0.id < $1.id }
                    return $0.updatedAt > $1.updatedAt
                }
                self.loadedNotebookPersonID = personID
                if let folderID = self.notebookFolder.folderID,
                   !snapshot.0.contains(where: { $0.id == folderID }) {
                    self.notebookFolder = .unfiled
                }
            case .failure(let error):
                self.error = String(describing: error)
            }
        })
    }

    func openNote(personID: String, name: String, note: PersonNote? = nil) {
        openNoteEditor(
            NoteDraft(personID: personID, personName: name, noteID: note?.id),
            title: note?.title ?? "", body: note?.body ?? "", folderID: nil
        )
    }

    func openPersonalNote(_ note: PersonalNote? = nil) {
        openNoteEditor(
            NoteDraft(personID: nil, personName: nil, noteID: note?.id),
            title: note?.title ?? "", body: note?.body ?? "",
            folderID: note == nil ? notebookFolder.folderID : note?.folderID
        )
    }

    private func openNoteEditor(_ draft: NoteDraft, title: String, body: String, folderID: String?) {
        sheetError = nil
        noteTitle = title
        noteBody = body
        noteFolderID = folderID
        confirmingNoteDeletion = false
        noteDraft = draft
    }

    func saveNote(_ draft: NoteDraft) {
        let title = noteTitle
        let body = noteBody
        let folderID = noteFolderID
        let time = Date().timeIntervalSince1970
        edit({ store in
            if let personID = draft.personID {
                if let id = draft.noteID {
                    try store.updatePersonNote(id, person: personID, title: title, body: body, at: time)
                } else {
                    try store.addPersonNote(person: personID, title: title, body: body, at: time)
                }
            } else {
                try store.savePersonalNote(draft.noteID, folderID: folderID, title: title, body: body, at: time)
            }
        }, inSheet: true, then: { [weak self] in self?.noteDraft = nil })
    }

    func deleteNote(_ draft: NoteDraft) {
        guard let id = draft.noteID else { return }
        edit({ store in
            if let personID = draft.personID {
                try store.deletePersonNote(id, person: personID)
            } else {
                try store.deletePersonalNote(id)
            }
        }, inSheet: true, then: { [weak self] in self?.noteDraft = nil })
    }

    func openFolderEditor(_ folder: NoteFolder? = nil) {
        sheetError = nil
        folderName = folder?.name ?? ""
        confirmingFolderDeletion = false
        folderDraft = FolderDraft(folderID: folder?.id)
    }

    func saveFolder(_ draft: FolderDraft) {
        let folderName = folderName
        edit({ store in
            try store.saveNoteFolder(draft.folderID, name: folderName)
        }, inSheet: true, then: { [weak self] in self?.folderDraft = nil })
    }

    func deleteFolder(_ draft: FolderDraft) {
        guard let id = draft.folderID else { return }
        edit({ try $0.deleteNoteFolder(id) }, inSheet: true, then: { [weak self] in
            self?.notebookFolder = .unfiled
            self?.folderDraft = nil
        })
    }

    func markOpened(_ alert: InboxEntry) {
        guard !alert.isRead else { return }
        worker.withStore({ try $0.setRead(alert.id, read: true) }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.load(query: self.query)
                self.onLocalChange?()
            case .failure(let error): self.error = String(describing: error)
            }
        }
    }

    func open(_ alert: InboxEntry) {
        let workspace = NSWorkspace.shared
        if let bundleID = InboxDestination.bundleIdentifier(for: alert.app),
           let appURL = workspace.urlForApplication(withBundleIdentifier: bundleID) {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            let appName = alert.app
            workspace.openApplication(at: appURL, configuration: configuration) { [weak self] _, openError in
                if openError != nil {
                    onAppMainLoop {
                        self?.error = "Could not open \(appName)."
                    }
                }
            }
            return
        }
        if let url = InboxDestination.nativeURL(for: alert.app),
           workspace.urlForApplication(toOpen: url) != nil, workspace.open(url) { return }
        if let url = InboxDestination.webURL(for: alert.app), workspace.open(url) { return }
        error = "Could not open \(alert.app)."
    }

    func hide(_ action: InboxHide) {
        edit({ try action.apply(to: $0) }) { [weak self] in self?.lastHide = action }
    }

    func restore(_ action: InboxHide) {
        edit({ try action.remove(from: $0) }) { [weak self] in
            guard self?.lastHide == action else { return }
            self?.lastHide = nil
        }
    }

    func setRead(_ ids: [Int64], read: Bool) {
        guard !ids.isEmpty else { return }
        edit { try $0.setRead(ids, read: read) }
    }

    func setFlag(_ ids: [Int64], flagged: Bool) {
        guard !ids.isEmpty else { return }
        edit { try $0.setFlag(ids, flagged: flagged) }
    }

    func setSaved(_ ids: [Int64], saved: Bool) {
        guard !ids.isEmpty else { return }
        edit { try $0.setSaved(ids, saved: saved) }
    }

    func hideAlerts(_ ids: [Int64]) {
        guard !ids.isEmpty else { return }
        let action: InboxHide = ids.count == 1 ? .alert(ids[0]) : .alerts(ids)
        edit({ try action.apply(to: $0) }) { [weak self] in
            self?.lastHide = action
            self?.selectedIDs.subtract(ids)
        }
    }

    func restoreAlerts(_ ids: [Int64]) {
        guard !ids.isEmpty else { return }
        let action: InboxHide = ids.count == 1 ? .alert(ids[0]) : .alerts(ids)
        edit({ try action.remove(from: $0) }) { [weak self] in
            if self?.lastHide == action { self?.lastHide = nil }
            self?.selectedIDs.subtract(ids)
        }
    }

    func reviewHideRule(_ match: InboxRuleMatch) {
        reviewHideRules([match])
    }

    func reviewHideRules(_ matches: [InboxRuleMatch]) {
        guard !busy, !matches.isEmpty else { return }
        busy = true
        error = nil
        worker.withStore({ try $0.previewHideRules(matches) }) { [weak self] result in
            guard let self else { return }
            self.busy = false
            switch result {
            case .success(let count): self.hideRulePreview = HideRulePreview(matches: matches, count: count)
            case .failure(let error): self.error = String(describing: error)
            }
        }
    }

    func applyHideRules(_ matches: [InboxRuleMatch]) {
        guard !matches.isEmpty else { return }
        if matches.count == 1 {
            hide(.rule(matches[0]))
            return
        }
        var added: [InboxRuleMatch] = []
        edit({ store in
            added = try store.addHideRules(matches)
        }) { [weak self] in
            guard !added.isEmpty else { return }
            self?.lastHide = added.count == 1 ? .rule(added[0]) : .rules(added)
            self?.clearSelection()
        }
    }

    func reviewMatch(for alert: InboxEntry) {
        guard !busy else { return }
        busy = true
        error = nil
        worker.withStore({ try $0.previewPersonMatch(for: alert.id) }) { [weak self] result in
            guard let self else { return }
            self.busy = false
            guard self.alert?.id == alert.id else { return }
            switch result {
            case .success(let preview): self.matchPreview = preview
            case .failure(let error): self.error = String(describing: error)
            }
        }
    }

    func confirmMatch(_ preview: PersonMatchPreview, includeExisting: Bool) {
        matchPreview = nil
        edit { try $0.confirmPersonMatch(preview, includeExisting: includeExisting) }
    }

    func openWorkspaceEditor() {
        sheetError = nil
        workspaceName = ""
        showingNewWorkspace = true
    }

    func createWorkspace() {
        let name = workspaceName
        edit({ store in _ = try store.createWorkspace(name: name) }, inSheet: true) { [weak self] in
            self?.showingNewWorkspace = false
        }
    }

    func resetLimit() { limit = 50 }

    func createPerson(linking id: Int64?) {
        let name = name
        let workspace = mode == .people ? workspaceID : nil
        edit({ store in _ = try store.createPerson(name: name, linking: id, workspace: workspace) }) { [weak self] in
            self?.name = ""
        }
    }

    func isWorkspaceChecklistOpen(for target: WorkspaceChecklistTarget) -> Bool {
        openWorkspaceChecklist == target
    }

    func toggleWorkspaceChecklist(_ target: WorkspaceChecklistTarget) {
        if openWorkspaceChecklist == target {
            closeWorkspaceChecklist()
        } else {
            openWorkspaceChecklist = target
            showingInlineNewWorkspace = false
            inlineWorkspaceName = ""
            inlineWorkspaceError = nil
        }
    }

    func closeWorkspaceChecklist() {
        openWorkspaceChecklist = nil
        showingInlineNewWorkspace = false
        inlineWorkspaceName = ""
        inlineWorkspaceError = nil
    }

    func startInlineNewWorkspace() {
        showingInlineNewWorkspace = true
        inlineWorkspaceName = ""
        inlineWorkspaceError = nil
    }

    func cancelInlineNewWorkspace() {
        showingInlineNewWorkspace = false
        inlineWorkspaceName = ""
        inlineWorkspaceError = nil
    }

    func createInlineWorkspace(for target: WorkspaceChecklistTarget) {
        guard !busy else { return }
        let name = inlineWorkspaceName
        busy = true
        inlineWorkspaceError = nil
        worker.withStore({ store -> String in
            let createdID = try store.createWorkspace(name: name)
            switch target {
            case .newPersonDraft:
                break
            case .contactPopover(let personID), .personCard(let personID):
                try store.setWorkspaceMembership(person: personID, workspace: createdID, isMember: true)
            }
            return createdID
        }) { [weak self] result in
            guard let self else { return }
            self.busy = false
            switch result {
            case .success(let createdID):
                if case .newPersonDraft = target {
                    self.newPersonWorkspaceIDs.insert(createdID)
                }
                self.showingInlineNewWorkspace = false
                self.inlineWorkspaceName = ""
                self.inlineWorkspaceError = nil
                self.load(query: self.query)
                self.onLocalChange?()
            case .failure(let error):
                self.inlineWorkspaceError = String(describing: error)
            }
        }
    }

    func closeContactPopovers() {
        showingNewPersonPopover = false
        showingPeopleNewPersonPopover = false
        showingExistingPersonPopover = false
        showingContactCardPopover = false
        showingPeopleSwitcherPopover = false
        closeWorkspaceChecklist()
        popoverError = nil
    }

    func cancelNewPersonPopover() {
        name = ""
        newPersonHandle = ""
        newPersonWorkspaceIDs = []
        newPersonRememberMatch = false
        newPersonLinkingAlertID = nil
        closeContactPopovers()
    }

    func openNewPersonPopover(for alert: InboxEntry?, inPeopleBar: Bool = false) {
        closeContactPopovers()
        if let alert {
            newPersonLinkingAlertID = alert.id
            newPersonPlatform = ContactSuggestions.defaultPlatform(for: alert.app)
            let trimmedTitle = alert.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if ContactSuggestions.looksLikeIdentifier(trimmedTitle) {
                name = ""
                newPersonHandle = trimmedTitle
            } else {
                name = trimmedTitle
                newPersonHandle = ""
            }
            newPersonWorkspaceIDs = ContactWorkspaceSelection.initialDraftSelection(
                alertWorkspaceID: alert.workspaceID,
                activePeopleWorkspaceID: workspaceID,
                isPeopleMode: false
            )
            newPersonRememberMatch = alert.app != "Unknown app" && !trimmedTitle.isEmpty
        } else {
            newPersonLinkingAlertID = nil
            name = ""
            newPersonPlatform = "Messages"
            newPersonHandle = ""
            newPersonWorkspaceIDs = ContactWorkspaceSelection.initialDraftSelection(
                alertWorkspaceID: nil,
                activePeopleWorkspaceID: workspaceID,
                isPeopleMode: mode == .people
            )
            newPersonRememberMatch = false
        }
        if inPeopleBar {
            showingPeopleNewPersonPopover = true
        } else {
            showingNewPersonPopover = true
        }
    }

    func openExistingPersonPopover(prefillQuery: String = "") {
        closeContactPopovers()
        personSearchQuery = prefillQuery
        showingExistingPersonPopover = true
    }

    func openContactCardPopover(for alert: InboxEntry) {
        closeContactPopovers()
        identityApp = ContactSuggestions.defaultPlatform(for: alert.app)
        identifier = ""
        showingAddHandleInline = false
        renamingPersonID = nil
        showingContactCardPopover = true
    }

    func openPeopleSwitcherPopover() {
        closeContactPopovers()
        personSearchQuery = ""
        showingPeopleSwitcherPopover = true
    }

    func submitNewPersonPopover() {
        let trimmedName = name
        let linkingID = newPersonLinkingAlertID
        let workspaces = newPersonWorkspaceIDs
        let platform = newPersonPlatform
        let handle = newPersonHandle.trimmingCharacters(in: .whitespacesAndNewlines)
        let remember = newPersonRememberMatch
        let isPeopleMode = mode == .people
        var createdPersonID: String?
        edit({ store in
            createdPersonID = try store.createPerson(
                name: trimmedName,
                linking: linkingID,
                workspaces: workspaces,
                identity: handle.isEmpty ? nil : (platform: platform, identifier: handle),
                rememberMatch: remember
            )
        }, inPopover: true) { [weak self] in
            guard let self else { return }
            self.name = ""
            self.newPersonHandle = ""
            self.newPersonWorkspaceIDs = []
            self.closeContactPopovers()
            if isPeopleMode, let createdPersonID {
                self.person = createdPersonID
                self.selected = nil
            }
        }
    }

    func quickCreatePerson(named personName: String, linking alert: InboxEntry) {
        let trimmedTitle = alert.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let identity: (platform: String, identifier: String)? = ContactSuggestions.looksLikeIdentifier(trimmedTitle)
            ? (platform: ContactSuggestions.defaultPlatform(for: alert.app), identifier: trimmedTitle)
            : nil
        edit({ store in
            _ = try store.createPerson(
                name: personName,
                linking: alert.id,
                workspace: alert.workspaceID,
                identity: identity,
                rememberMatch: false
            )
        }, inPopover: true) { [weak self] in
            self?.closeContactPopovers()
        }
    }

    func linkAlert(_ alertID: Int64, to personID: String?) {
        edit({ try $0.link(alertID, to: personID) }) { [weak self] in
            self?.closeContactPopovers()
        }
    }

    func saveObservedHandle(for alert: InboxEntry, personID: String) {
        let platform = ContactSuggestions.defaultPlatform(for: alert.app)
        let handle = alert.title.trimmingCharacters(in: .whitespacesAndNewlines)
        edit({ try $0.addIdentity(person: personID, platform: platform, identifier: handle) }) { [weak self] in
            self?.dismissedHandleBannerAlertIDs.insert(alert.id)
        }
    }

    func startRename(personID: String, currentName: String) {
        renamingPersonID = personID
        renamePersonDraft = currentName
        popoverError = nil
    }

    func cancelRename() {
        renamingPersonID = nil
        renamePersonDraft = ""
    }

    func commitRename() {
        guard let personID = renamingPersonID else { return }
        let updatedName = renamePersonDraft
        let inPopover = showingContactCardPopover
        edit({ try $0.renamePerson(personID, to: updatedName) }, inPopover: inPopover) { [weak self] in
            self?.renamingPersonID = nil
            self?.renamePersonDraft = ""
        }
    }

    func confirmDeletePerson(_ record: PersonRecord) {
        edit({ try $0.deletePerson(record.id) }) { [weak self] in
            guard let self else { return }
            if self.person == record.id {
                self.person = nil
                self.selected = nil
            }
            self.personToDelete = nil
            self.closeContactPopovers()
        }
    }

    func jumpToPerson(_ id: String) {
        closeContactPopovers()
        workspaceID = nil
        person = id
        selected = nil
        mode = .people
    }

    func addIdentity(to person: String, collapseAfter: Bool = false) {
        let platform = identityApp
        let identifier = identifier
        let inPopover = showingContactCardPopover
        edit({ try $0.addIdentity(person: person, platform: platform, identifier: identifier) }, inPopover: inPopover) { [weak self] in
            self?.identifier = ""
            if collapseAfter { self?.showingAddHandleInline = false }
        }
    }
}

@MainActor
struct WorkflowView<AppsContent: View, RecoveryContent: View>: View {
    @ObservedObject var appModel: AppModel
    @ObservedObject var appearance: AppearanceSettings
    @StateObject private var model: WorkflowModel
    @GestureState private var detailDragOffset: CGFloat = 0
    @Environment(\.notifdexAppearanceConfig) private var appearanceConfig
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let worker: CaptureWorker
    let ready: Bool
    let total: Int
    let apps: [String]
    let appsView: () -> AppsContent
    let recoveryView: () -> RecoveryContent

    init(
        appModel: AppModel,
        appearance: AppearanceSettings,
        worker: CaptureWorker,
        ready: Bool,
        total: Int,
        apps: [String],
        @ViewBuilder appsView: @escaping () -> AppsContent,
        @ViewBuilder recoveryView: @escaping () -> RecoveryContent
    ) {
        self.appModel = appModel
        self.appearance = appearance
        _model = StateObject(wrappedValue: WorkflowModel(worker: worker, onLocalChange: { [weak appModel] in
            appModel?.notifyLocalWorkflowChanged()
        }))
        self.worker = worker
        self.ready = ready
        self.total = total
        self.apps = apps
        self.appsView = appsView
        self.recoveryView = recoveryView
    }

    private var themeTokens: ThemeTokens {
        ThemeTokens(theme: appearanceConfig.colorTheme, dark: colorScheme == .dark)
    }

    private func handlePlatforms(including selectedPlatform: String? = nil) -> [String] {
        ContactSuggestions.availablePlatforms(
            configuredApps: appModel.state.settings?.apps ?? [],
            observedApps: apps,
            selectedPlatform: selectedPlatform
        )
    }

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 860
            let showsSidebar = !compact && !appModel.sidebarCollapsed
            ZStack {
                VStack(spacing: 0) {
                    Rectangle()
                        .fill(themeTokens.hairline)
                        .frame(height: 0.5)
                    HStack(alignment: .top, spacing: 0) {
                        if showsSidebar {
                            sidebar
                                .transition(reduceMotion ? .opacity : .move(edge: .leading).combined(with: .opacity))
                        }
                        VStack(alignment: .leading, spacing: 12) {
                            globalBanners
                            workflowHeader(compact: !showsSidebar)
                            if model.mode == .notes {
                                notebook
                            } else if model.mode == .docs {
                                UserGuideView(onShowSetupChecklist: {
                                    appModel.reopenOnboarding()
                                    model.mode = .inbox
                                })
                            } else if model.mode == .people {
                                if compact {
                                    compactContent
                                } else if model.inspectorPane.isDismissed {
                                    feed.frame(maxWidth: .infinity, maxHeight: .infinity)
                                } else {
                                    HSplitView {
                                        feed.frame(minWidth: 250, idealWidth: 550)
                                        inspector(compact: false)
                                            .frame(minWidth: 280, idealWidth: 320, maxWidth: 430)
                                    }
                                }
                            } else if geometry.size.width < 700 {
                                compactContent
                            } else {
                                inboxSplit
                            }
                        }
                        .padding(.top, 14)
                        .padding(.horizontal, 22)
                        .padding(.bottom, 16)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: showsSidebar)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: model.inspectorPane.isDismissed)
                }

                if let activeModal = appModel.activeUtilityModal {
                    UtilityModalOverlay(
                        kind: activeModal,
                        badgeText: activeModal == .apps && appModel.enabledAppCount > 0
                            ? "\(appModel.enabledAppCount) enabled"
                            : nil,
                        showsActivityDot: activeModal == .recovery && appModel.state.recovering,
                        containerSize: geometry.size,
                        onDismiss: { appModel.dismissUtilityModal() }
                    ) {
                        switch activeModal {
                        case .apps:
                            appsView()
                        case .recovery:
                            recoveryView()
                        }
                    }
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                    .zIndex(10)
                }
            }
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.88), value: appModel.activeUtilityModal)
        }
        .sheet(item: $model.matchPreview) { preview in
            matchReview(preview)
        }
        .sheet(item: $model.hideRulePreview) { preview in
            hideRuleReview(preview)
        }
        .sheet(item: $model.noteDraft) { draft in
            NoteEditor(model: model, draft: draft)
        }
        .sheet(item: $model.folderDraft) { draft in
            FolderEditor(model: model, draft: draft)
        }
        .sheet(isPresented: $model.showingNewWorkspace) {
            workspaceEditor
        }
        .alert("Remove template?", isPresented: Binding(
            get: { model.templateRemoval != nil },
            set: { if !$0 { model.templateRemoval = nil } }
        ), presenting: model.templateRemoval) { removal in
            Button("Cancel", role: .cancel) {}
            Button("Remove template", role: .destructive) { model.removeTemplate(removal) }
        } message: { removal in
            Text("Removing \(removal.definition.name) clears this person's stage and milestones.")
        }
        .alert("Delete person?", isPresented: Binding(
            get: { model.personToDelete != nil },
            set: { if !$0 { model.personToDelete = nil } }
        ), presenting: model.personToDelete) { person in
            Button("Cancel", role: .cancel) {}
            Button("Delete person", role: .destructive) { model.confirmDeletePerson(person) }
        } message: { person in
            Text("Deleting \(person.name) removes their handles, matching rules, and person notes. Captured notifications stay in your inbox as unlinked alerts.")
        }
        .task(id: model.query) {
            let query = model.query
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            if ready { model.load(query: query) }
        }
        .onChange(of: ready) { _, visible in
            if visible { model.load(query: model.query) }
        }
        .onChange(of: total) { _, _ in
            if ready { model.load(query: model.query) }
        }
        .onChange(of: appModel.syncDataRevision) { _, _ in
            if ready { model.load(query: model.query) }
        }
        .onChange(of: model.selectedIDs) { _, newSelection in
            model.inspectorPane.noteSelectionChanged(newSelection)
            model.name = ""
            model.identifier = ""
            model.closeContactPopovers()
            model.showingAddHandleInline = false
            model.cancelRename()
            if InboxSelectionState.autoMarkReadID(for: newSelection) != nil {
                if let alert = model.alert {
                    model.identityApp = ContactSuggestions.defaultPlatform(for: alert.app)
                }
                let defaultDue = Calendar.current.date(byAdding: .day, value: 1, to: .now) ?? .now
                model.due = model.alert?.dueAt.map { Date(timeIntervalSince1970: $0) } ?? defaultDue
                if ready {
                    if let alert = model.alert, !alert.isRead { model.markOpened(alert) }
                    else { model.load(query: model.query) }
                }
            } else if newSelection.isEmpty, ready {
                model.load(query: model.query)
            }
        }
        .onChange(of: showsWideInspector) { _, visible in
            if !visible { model.inboxDetailWidth = nil }
            if !visible {
                model.hoveringDivider = false
                model.draggingDivider = false
            }
        }
        .onChange(of: model.inboxPresentation.order) { _, _ in
            model.hoveredAppSection = nil
            model.clearSelectionIfCollapsed()
        }
        .onChange(of: model.notebookPersonID) { _, _ in
            if ready, model.mode == .notes { model.load(query: model.query) }
        }
        .onChange(of: model.relationshipWindow) { _, _ in
            if ready, model.mode == .people { model.load(query: model.query) }
        }
        .onChange(of: model.person) { _, next in
            if next != nil {
                model.inspectorPane.isDismissed = false
            }
            if let next,
               let node = model.relationshipSnapshot?.nodes.first(where: { $0.personID == next }) {
                model.relationshipCategoryDraft = node.category
            } else {
                model.relationshipCategoryDraft = ""
            }
        }
        .onChange(of: model.mode) { previous, next in
            model.inspectorPane.resetForModeChange()
            appModel.inspectorAvailable = !next.isLibrary
            model.selected = nil
            model.search = ""
            model.identifier = ""
            model.name = ""
            model.closeContactPopovers()
            model.showingAddHandleInline = false
            model.cancelRename()
            model.resetLimit()
            if ready, previous.isLibrary || next.isLibrary { model.load(query: model.query) }
        }
        .onChange(of: appModel.inspectorToggleRequestID) { _, _ in
            model.toggleInspector()
        }
        .onAppear {
            appModel.inspectorAvailable = !model.mode.isLibrary
        }
    }

    private var showsInspector: Bool {
        // Selection can outlive its visible row when opening an unread alert
        // or removing its flag. People also has a profile without an alert.
        (model.mode == .people || model.selected != nil) && !model.inspectorPane.isDismissed
    }

    @ViewBuilder private var globalBanners: some View {
        if let message = appModel.uiError ?? appModel.state.error {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .notifdexSurface(.card)
        }
        if !appModel.state.ready {
            HStack(spacing: 10) {
                Image(systemName: "bolt.slash")
                    .foregroundStyle(.orange)
                Text("Capture worker is not running.")
                    .font(.callout)
                Spacer()
                Button("Retry starting capture") { appModel.start() }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .notifdexSurface(.card)
        } else if !appModel.state.permissionGranted {
            HStack(spacing: 10) {
                Image(systemName: "lock.shield")
                    .foregroundStyle(themeTokens.accent)
                Text("Allow Notifdex in Privacy & Security → Accessibility.")
                    .font(.callout)
                Spacer()
                Button("Open Accessibility Settings") { appModel.permission() }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .notifdexSurface(.card)
        }
    }

    private var collectionIndicatorColor: Color {
        if !appModel.state.ready || !appModel.state.permissionGranted || appModel.state.error != nil {
            return Color(red: 0.84, green: 0.28, blue: 0.24)
        }
        if appModel.state.settings?.paused == true {
            return Color(red: 0.82, green: 0.56, blue: 0.24)
        }
        return Color(red: 0.34, green: 0.68, blue: 0.54)
    }

    private var compactCollectionTitle: String {
        if !appModel.state.ready { return "Offline" }
        if !appModel.state.permissionGranted { return "Needs access" }
        if appModel.state.settings?.paused == true { return "Paused" }
        if appModel.state.recovering { return "Recovering…" }
        return "Live"
    }

    private var collectionStatusPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(collectionIndicatorColor)
                    .frame(width: 7, height: 7)
                Text(appModel.state.status).font(.headline)
            }
            Text(appModel.state.lastScan)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Text("\(appModel.state.total) saved observations")
                .font(.caption)
                .foregroundStyle(.secondary)
            Divider()
            Toggle("Paused", isOn: appModel.pauseBinding)
                .toggleStyle(.switch)
                .disabled(!appModel.state.ready || appModel.saving)
        }
        .padding(16)
        .frame(width: 280)
    }

    private var sidebar: some View {
        let tokens = themeTokens
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(WorkflowMode.allCases) { mode in
                if mode == .flagged {
                    Spacer().frame(height: 14)
                }
                sidebarNavButton(mode, tokens: tokens)
            }

            Spacer(minLength: 16)
            Rectangle()
                .fill(tokens.hairline)
                .frame(height: 0.5)
                .padding(.horizontal, 12)
                .padding(.bottom, 10)

            ForEach(UtilityModalKind.allCases) { modal in
                sidebarUtilityButton(modal, tokens: tokens)
            }

            Rectangle()
                .fill(tokens.hairline)
                .frame(height: 0.5)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)

            sidebarFooter
        }
        .padding(.top, 12)
        .frame(width: CGFloat(WindowChromeState.sidebarWidth))
        .frame(maxHeight: .infinity)
        .notifdexSurface(.sidebar)
    }

    private var sidebarFooter: some View {
        HStack(spacing: 8) {
            Button {
                let next = !appModel.showingCollectionStatus
                if next {
                    appearance.showingStudio = false
                    appModel.dismissUtilityModal()
                }
                appModel.showingCollectionStatus = next
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(collectionIndicatorColor)
                        .frame(width: 6, height: 6)
                    Text("\(compactCollectionTitle) · \(total)")
                        .font(.system(size: 12.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Collection status and pause controls")
            .popover(isPresented: $appModel.showingCollectionStatus, arrowEdge: .trailing) {
                collectionStatusPopover
            }

            Spacer(minLength: 0)

            Button {
                let next = !appearance.showingStudio
                if next {
                    appModel.showingCollectionStatus = false
                    appModel.dismissUtilityModal()
                }
                appearance.showingStudio = next
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 13.5, weight: .light))
                    .foregroundStyle(.secondary)
                    .padding(5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Appearance & Settings")
            .help("Appearance, custom background & data folder")
            .popover(isPresented: $appearance.showingStudio, arrowEdge: .trailing) {
                AppearanceStudioView(appearance: appearance, dataDirectory: worker.directory)
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 14)
    }

    private func sidebarNavButton(_ mode: WorkflowMode, tokens: ThemeTokens) -> some View {
        let selected = model.mode == mode && appModel.activeUtilityModal == nil
        let hovered = model.hoveredMode == mode
        return Button {
            appModel.dismissUtilityModal()
            model.mode = mode
        } label: {
            HStack(spacing: 10) {
                Rectangle()
                    .fill(selected ? tokens.accent : Color.clear)
                    .frame(width: 2, height: 16)
                Image(systemName: mode.symbol)
                    .font(.system(size: 14, weight: selected ? .regular : .light))
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
                    .frame(width: 18)
                Text(mode.rawValue)
                    .font(.system(size: CGFloat(WindowChromeState.sidebarLabelFontSize), weight: selected ? .medium : .regular))
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
                Spacer(minLength: 4)
            }
            .padding(.leading, 10)
            .padding(.trailing, 14)
            .padding(.vertical, 7)
            .background {
                if selected {
                    Rectangle().fill(tokens.selectionFill)
                } else if hovered {
                    Rectangle().fill(tokens.hoverFill)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { model.hoveredMode = mode }
            else if model.hoveredMode == mode { model.hoveredMode = nil }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func sidebarUtilityButton(_ modal: UtilityModalKind, tokens: ThemeTokens) -> some View {
        let active = appModel.activeUtilityModal == modal
        let hovered = model.hoveredUtilityModal == modal
        return Button {
            appModel.toggleUtilityModal(modal)
        } label: {
            HStack(spacing: 10) {
                Rectangle()
                    .fill(active ? tokens.accent : Color.clear)
                    .frame(width: 2, height: 16)
                Image(systemName: modal.symbol)
                    .font(.system(size: 14, weight: active ? .regular : .light))
                    .foregroundStyle(active ? Color.primary : Color.secondary)
                    .frame(width: 18)
                Text(modal.title)
                    .font(.system(size: CGFloat(WindowChromeState.sidebarLabelFontSize), weight: active ? .medium : .regular))
                    .foregroundStyle(active ? Color.primary : Color.secondary)
                Spacer(minLength: 4)
                if modal == .apps && appModel.enabledAppCount > 0 {
                    Text("\(appModel.enabledAppCount)")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.tertiary)
                } else if modal == .recovery && appModel.state.recovering {
                    Circle()
                        .fill(tokens.accent)
                        .frame(width: 5.5, height: 5.5)
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 14)
            .padding(.vertical, 7)
            .background {
                if active {
                    Rectangle().fill(tokens.selectionFill)
                } else if hovered {
                    Rectangle().fill(tokens.hoverFill)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { model.hoveredUtilityModal = modal }
            else if model.hoveredUtilityModal == modal { model.hoveredUtilityModal = nil }
        }
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func searchField(tokens: ThemeTokens) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .light))
                .foregroundStyle(.secondary)
            TextField("Search captured alerts", text: $model.search)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
            if !model.search.isEmpty {
                Button {
                    model.search = ""
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.vertical, 5)
        .frame(minWidth: 130, maxWidth: 230)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(model.search.isEmpty ? tokens.hairline : tokens.hairlineStrong)
                .frame(height: 0.5)
        }
    }

    @ViewBuilder
    private func workflowHeader(compact: Bool) -> some View {
        let tokens = themeTokens
        let showsHeaderContent = compact
            || !model.mode.isLibrary
            || model.lastHide != nil
            || (model.mode == .hidden && !model.rules.isEmpty)
            || model.error != nil
        if showsHeaderContent {
            VStack(alignment: .leading, spacing: 12) {
                if compact {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Picker("View", selection: $model.mode) {
                            ForEach(WorkflowMode.allCases) { mode in
                                Label(mode.rawValue, systemImage: mode.symbol).tag(mode)
                            }
                        }
                        .pickerStyle(.menu)
                        .fixedSize()
                        Spacer(minLength: 12)
                        if !model.mode.isLibrary {
                            searchField(tokens: tokens)
                        }
                        Button {
                            let next = !appModel.showingCollectionStatus
                            if next {
                                appearance.showingStudio = false
                                appModel.dismissUtilityModal()
                            }
                            appModel.showingCollectionStatus = next
                        } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(collectionIndicatorColor)
                                    .frame(width: 5.5, height: 5.5)
                                Text(compactCollectionTitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                        .help("Collection status and pause controls")
                        .popover(isPresented: $appModel.showingCollectionStatus, arrowEdge: .bottom) {
                            collectionStatusPopover
                        }

                        ForEach(UtilityModalKind.allCases) { modal in
                            Button {
                                appModel.toggleUtilityModal(modal)
                            } label: {
                                Image(systemName: modal.symbol)
                                    .font(.system(size: 12, weight: appModel.activeUtilityModal == modal ? .medium : .light))
                                    .foregroundStyle(appModel.activeUtilityModal == modal ? tokens.accent : Color.secondary)
                                    .padding(5)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(modal.title)
                            .help(modal.title)
                        }

                        Button {
                            let next = !appearance.showingStudio
                            if next {
                                appModel.showingCollectionStatus = false
                                appModel.dismissUtilityModal()
                            }
                            appearance.showingStudio = next
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 12, weight: .light))
                                .foregroundStyle(.secondary)
                                .padding(5)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Appearance & Settings")
                        .help("Appearance, custom background & data folder")
                        .popover(isPresented: $appearance.showingStudio, arrowEdge: .bottom) {
                            AppearanceStudioView(appearance: appearance, dataDirectory: worker.directory)
                        }
                    }
                }
                if !model.mode.isLibrary { filterBar(includeSearch: !compact) }
                if let action = model.lastHide {
                    HStack {
                        Text(action.message).foregroundStyle(.secondary)
                        Button("Undo") { model.restore(action) }
                            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                            .disabled(!ready || model.busy)
                        Spacer()
                    }
                    .font(.callout)
                    .padding(.vertical, 4)
                }
                if model.mode == .hidden && !model.rules.isEmpty { hideRules }
                if let error = model.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            }
        }
    }

    private var showsWideInspector: Bool {
        !model.inspectorPane.isDismissed && (showsInspector || model.isMultiSelecting)
    }

    private var inboxSplit: some View {
        GeometryReader { geometry in
            let minimumFeedWidth: CGFloat = 250
            let dividerWidth: CGFloat = 12
            let rawMaximum = min(640, geometry.size.width - minimumFeedWidth - dividerWidth)
            let maximumWidth = max(0, rawMaximum)
            let clamped = { (width: CGFloat) in min(maximumWidth, max(min(300, maximumWidth), width)) }
            let startWidth = clamped(model.inboxDetailWidth ?? maximumWidth)
            let width = clamped(startWidth - detailDragOffset)
            let dividerActive = model.hoveringDivider || model.draggingDivider

            HStack(spacing: 0) {
                feed.frame(minWidth: minimumFeedWidth, maxWidth: .infinity)
                if showsWideInspector {
                    ZStack {
                        Color.black.opacity(0.001)
                        Rectangle()
                            .fill(dividerActive ? themeTokens.accent.opacity(0.85) : themeTokens.hairline)
                            .frame(width: dividerActive ? 2 : 0.5)
                        if dividerActive {
                            Capsule(style: .continuous)
                                .fill(themeTokens.accent)
                                .frame(width: 4, height: 34)
                        }
                    }
                    .animation(.easeOut(duration: 0.12), value: dividerActive)
                    .frame(width: 18)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .background {
                        ResizeCursorArea { inside in
                            model.hoveringDivider = inside
                        }
                    }
                    .highPriorityGesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                        .updating($detailDragOffset) { value, offset, _ in
                            offset = value.translation.width
                        }
                        .onChanged { _ in
                            if !model.draggingDivider { model.draggingDivider = true }
                        }
                        .onEnded { value in
                            model.draggingDivider = false
                            model.inboxDetailWidth = clamped(startWidth - value.translation.width)
                        })
                    .frame(width: dividerWidth)
                    .zIndex(10)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Notification detail width")
                    .accessibilityValue(Text("\(Int(width)) points"))
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: model.inboxDetailWidth = clamped(width + 24)
                        case .decrement: model.inboxDetailWidth = clamped(width - 24)
                        @unknown default: break
                        }
                    }
                    inspector(compact: false).frame(width: width)
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(reduceMotion || model.draggingDivider ? nil : .easeInOut(duration: 0.18), value: showsWideInspector)
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    @ViewBuilder private var compactContent: some View {
        if model.mode == .people {
            VSplitView {
                feed.frame(minHeight: 85, idealHeight: 155)
                inspector(compact: true).frame(minHeight: 100)
            }
        } else {
            ZStack {
                // Keep the List alive while showing the inspector so going
                // back returns to the same list and scroll position.
                feed
                    .opacity(showsInspector ? 0 : 1)
                    .allowsHitTesting(!showsInspector)
                    .accessibilityHidden(showsInspector)
                if showsInspector {
                    inspector(compact: true)
                }
            }
        }
    }

    private var notebook: some View {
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

    private var feed: some View {
        VStack(spacing: 6) {
            if model.mode == .inbox && appModel.shouldShowOnboardingChecklist {
                OnboardingChecklistView(appModel: appModel, model: model, tokens: themeTokens)
            }
            if model.mode == .today {
                Text("Open follow-ups · earliest due first")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if model.mode == .people && model.peopleDisplayMode == .map {
                PeopleMapView(model: model, tokens: themeTokens, ready: ready)
            } else {
                entryList
                if model.visibleEntries.count > model.limit {
                    if model.limit < 1000 { Button("Show more") { model.loadMore() } }
                    else { Text("Refine search to see more results.").font(.caption) }
                }
            }
        }
        .overlay(alignment: .bottom) {
            if model.isMultiSelecting, !(model.mode == .people && model.peopleDisplayMode == .map) {
                floatingBulkActionBar
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: model.isMultiSelecting)
    }

    private func inspector(compact: Bool) -> some View {
        let headerTitle: String = {
            if model.isMultiSelecting { return "Selection" }
            if model.mode == .people { return "Person" }
            return "Details"
        }()
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if model.mode == .people, model.alert != nil {
                    Button { model.selected = nil } label: {
                        Label("Back to person", systemImage: "chevron.left")
                    }
                    .buttonStyle(.plain)
                    .font(.callout)
                } else if compact, model.mode != .people {
                    Button { model.selected = nil } label: {
                        Label("Back to alerts", systemImage: "chevron.left")
                    }
                    .buttonStyle(.plain)
                    .font(.callout)
                } else {
                    Text(headerTitle)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if !compact || model.mode == .people {
                    Button {
                        model.dismissInspector()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close info pane")
                    .help("Close info pane (Esc or ⌥⌘I)")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()
            ScrollView { detail.padding(12).frame(maxWidth: .infinity, alignment: .leading) }
                .id(model.mode == .people ? model.selected : nil)
        }
        .onKeyPress(.escape) {
            model.dismissInspector()
            return .handled
        }
        .notifdexSurface(.inspector)
    }

    private func filterBar(includeSearch: Bool) -> some View {
        let tokens = themeTokens
        return HStack(spacing: 12) {
            if model.mode.hasTriageControls {
                HStack(spacing: 16) {
                    readFilterTab("All", filter: .all, tokens: tokens)
                    readFilterTab("Unread", filter: .unread, tokens: tokens)
                    readFilterTab("Read", filter: .read, tokens: tokens)
                }

                Menu("Sort & group") {
                    Picker("Group by", selection: $model.inboxPresentation.order) {
                        Text("None").tag(InboxPresentation.Order.recent)
                        Text("App").tag(InboxPresentation.Order.byApp)
                    }
                    Picker("Sort", selection: $model.captureOrder) {
                        Text("Newest first").tag(InboxQuery.Order.newestFirst)
                        Text("Oldest first").tag(InboxQuery.Order.oldestFirst)
                    }
                }
                .fixedSize()
            }
            if model.mode.hasTriageControls || model.mode == .saved || model.mode == .hidden {
                let categories = Set(apps.map { $0 == "Twitter" ? "X" : ($0.isEmpty ? "Unknown app" : $0) }).sorted()
                Picker("App", selection: $model.app) {
                    Text("All apps").tag(nil as String?)
                    ForEach(categories, id: \.self) { Text($0).tag(Optional($0)) }
                }
                .fixedSize()
            }
            if model.mode == .people {
                let activePerson = model.visiblePeople.first(where: { $0.id == model.person })
                Picker("People view", selection: $model.peopleDisplayMode) {
                    ForEach(PeopleDisplayMode.allCases) { displayMode in
                        Label(displayMode.rawValue, systemImage: displayMode.symbol).tag(displayMode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("Switch between People alert list and interactive Relationship Map")
                Picker("Workspace", selection: $model.workspaceID) {
                    Text("All People").tag(nil as String?)
                    ForEach(model.workspaces) { workspace in
                        Text(workspace.name).tag(Optional(workspace.id))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 145)
                .onChange(of: model.workspaceID) { _, _ in model.selected = nil }
                Button { model.openWorkspaceEditor() } label: {
                    Label("New workspace", systemImage: "plus")
                        .labelStyle(.iconOnly)
                }
                .help("Create a workspace")
                .disabled(!ready || model.busy)
                Button {
                    model.openPeopleSwitcherPopover()
                } label: {
                    HStack(spacing: 6) {
                        if let activePerson {
                            PersonMonogram(name: activePerson.name, size: 18, tokens: tokens, prominent: true)
                            Text(activePerson.name)
                                .lineLimit(1)
                        } else {
                            Image(systemName: "person.2")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Text("Choose a person")
                                .foregroundStyle(.secondary)
                        }
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                .disabled(!ready || model.busy)
                .help("Search and switch people")
                .popover(isPresented: $model.showingPeopleSwitcherPopover, arrowEdge: .bottom) {
                    SearchablePersonPopoverView(model: model, purpose: .switchPerson, tokens: tokens, ready: ready)
                }
                Menu("Templates") {
                    Button("Apply Founder Outreach") {
                        if let person = model.person { model.applyFounderOutreach(to: person) }
                    }
                }
                .fixedSize()
                .disabled(!ready || model.busy || model.person == nil || model.cardID != model.person)
                Button {
                    model.openNewPersonPopover(for: nil, inPeopleBar: true)
                } label: {
                    Label("New Person", systemImage: "person.badge.plus")
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                .disabled(!ready || model.busy)
                .help("Create a new person card")
                .popover(isPresented: $model.showingPeopleNewPersonPopover, arrowEdge: .bottom) {
                    NewPersonPopoverView(
                        model: model,
                        platforms: handlePlatforms(including: model.newPersonPlatform),
                        tokens: tokens,
                        ready: ready
                    )
                }
            }
            Spacer(minLength: 8)
            if includeSearch {
                searchField(tokens: tokens)
            }
        }
        .padding(.bottom, 6)
        .overlay(alignment: .bottom) {
            Rectangle().fill(tokens.hairline).frame(height: 0.5)
        }
    }

    private var entryList: some View {
        let rows = Array(model.visibleEntries.prefix(model.limit))
        let presentation = switch model.mode {
        case .inbox, .flagged: model.inboxPresentation
        case .saved, .hidden: InboxPresentation(order: .byApp)
        case .people, .today, .notes, .docs: InboxPresentation()
        }
        // SwiftUI may clear a selection when its row leaves the list. Keep the
        // single-alert detail open in Inbox and Flagged until the user chooses
        // another item or presses Escape.
        let visibleIDs = Set(rows.map(\.id))
        let selection = Binding<Set<Int64>>(
            get: { model.selectedIDs.intersection(visibleIDs) },
            set: { next in
                model.selectedIDs = InboxSelectionState.reconciledSelection(
                    current: model.selectedIDs,
                    proposed: next,
                    visibleIDs: visibleIDs,
                    retainsSingleMissingRow: model.mode.hasTriageControls
                )
            }
        )
        return List(selection: selection) {
            ForEach(presentation.sections(for: rows), id: \.app) { section in
                if let app = section.app {
                    Section {
                        if section.expanded { listedRows(section.rows) }
                    } header: {
                        if model.mode.hasTriageControls {
                            appSectionHeader(app: app, section: section)
                        } else {
                            Text(app)
                        }
                    }
                } else {
                    listedRows(section.rows)
                }
            }
        }
        .contextMenu(forSelectionType: Int64.self) { ids in
            alertContextMenu(for: ids, rows: rows)
        }
        .onKeyPress(.escape) {
            guard !model.selectedIDs.isEmpty || (model.mode == .people && !model.inspectorPane.isDismissed) else {
                return .ignored
            }
            model.dismissInspector()
            return .handled
        }
        .notifdexSurface(.inboxList)
        .overlay {
            if rows.isEmpty {
                Text(ready ? "No matching alerts" : "Opening inbox…").foregroundStyle(.secondary)
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private func alertContextMenu(for ids: Set<Int64>, rows: [InboxEntry]) -> some View {
        let targets = InboxSelectionState.resolveTargets(ids: ids, visibleEntries: rows)
        let summary = InboxBulkActionSummary(entries: targets)
        if summary.isSingle, let entry = targets.first {
            if model.mode != .hidden && InboxDestination.canOpen(entry.app) {
                Button("Open in \(entry.app)") { model.open(entry) }
                Divider()
            }
            Button(entry.isRead ? "Mark Unread" : "Mark Read") {
                model.setRead([entry.id], read: !entry.isRead)
            }
            .disabled(!ready || model.busy)
            Button(entry.isFlagged ? "Remove Flag" : "Flag Alert") {
                model.setFlag([entry.id], flagged: !entry.isFlagged)
            }
            .disabled(!ready || model.busy)
            Button(entry.saved ? "Remove from Saved" : "Save for Later") {
                model.setSaved([entry.id], saved: !entry.saved)
            }
            .disabled(!ready || model.busy)
            Divider()
            if model.mode == .hidden {
                if entry.individuallyHidden {
                    Button("Restore Alert") { model.restoreAlerts([entry.id]) }
                        .disabled(!ready || model.busy)
                }
                if entry.titleFiltered {
                    Button("Remove Matching Title Rule") {
                        model.restore(.rule(InboxRuleMatch(app: entry.app, field: .title, text: entry.title)))
                    }
                    .disabled(!ready || model.busy)
                }
                if entry.bodyFiltered {
                    Button("Remove Matching Body Rule") {
                        model.restore(.rule(InboxRuleMatch(app: entry.app, field: .body, text: entry.body)))
                    }
                    .disabled(!ready || model.busy)
                }
                if entry.appFiltered {
                    Button("Remove \(entry.app) App Hide Rule") {
                        model.restore(.rule(InboxRuleMatch(app: entry.app, field: .app, text: entry.app)))
                    }
                    .disabled(!ready || model.busy)
                }
            } else {
                Button("Hide Alert") { model.hideAlerts([entry.id]) }
                    .disabled(!ready || model.busy)
                if summary.canHideByTitle {
                    Button(summary.hideByTitleTitle) { model.reviewHideRules(summary.titleHideRules) }
                        .disabled(!ready || model.busy)
                }
                if summary.canHideByBody {
                    Button(summary.hideByBodyTitle) { model.reviewHideRules(summary.bodyHideRules) }
                        .disabled(!ready || model.busy)
                }
            }
        } else if summary.isMultiple {
            Section("\(summary.count) Alerts Selected") {
                if summary.canMarkRead {
                    Button(summary.markReadTitle) { model.setRead(summary.ids, read: true) }
                        .disabled(!ready || model.busy)
                }
                if summary.canMarkUnread {
                    Button(summary.markUnreadTitle) { model.setRead(summary.ids, read: false) }
                        .disabled(!ready || model.busy)
                }
            }
            Divider()
            if summary.canFlag {
                Button(summary.flagTitle) { model.setFlag(summary.ids, flagged: true) }
                    .disabled(!ready || model.busy)
            }
            if summary.canUnflag {
                Button(summary.unflagTitle) { model.setFlag(summary.ids, flagged: false) }
                    .disabled(!ready || model.busy)
            }
            if summary.canSave {
                Button(summary.saveTitle) { model.setSaved(summary.ids, saved: true) }
                    .disabled(!ready || model.busy)
            }
            if summary.canUnsave {
                Button(summary.unsaveTitle) { model.setSaved(summary.ids, saved: false) }
                    .disabled(!ready || model.busy)
            }
            Divider()
            if model.mode == .hidden {
                if summary.canRestore {
                    Button(summary.restoreTitle) { model.restoreAlerts(summary.individuallyHiddenIDs) }
                        .disabled(!ready || model.busy)
                }
            } else {
                Button(summary.hideTitle) { model.hideAlerts(summary.ids) }
                    .disabled(!ready || model.busy)
                if summary.canHideByTitle {
                    Button(summary.hideByTitleTitle) { model.reviewHideRules(summary.titleHideRules) }
                        .disabled(!ready || model.busy)
                }
                if summary.canHideByBody {
                    Button(summary.hideByBodyTitle) { model.reviewHideRules(summary.bodyHideRules) }
                        .disabled(!ready || model.busy)
                }
            }
        }
    }

    private var floatingBulkActionBar: some View {
        let summary = model.selectedBulkSummary
        let tokens = themeTokens
        return HStack(spacing: 8) {
            Text("\(summary.count) selected")
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(.primary)
                .padding(.leading, 4)

            Divider().frame(height: 14)

            Button {
                model.setRead(summary.ids, read: summary.bulkReadTarget)
            } label: {
                Label(summary.bulkReadTarget ? "Read" : "Unread",
                      systemImage: summary.bulkReadTarget ? "envelope.open" : "envelope.badge")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
            .help(summary.bulkReadTarget ? summary.markReadTitle : summary.markUnreadTitle)
            .disabled(!ready || model.busy || summary.isEmpty)

            Button {
                model.setFlag(summary.ids, flagged: summary.bulkFlagTarget)
            } label: {
                Label(summary.bulkFlagTarget ? "Flag" : "Unflag",
                      systemImage: summary.bulkFlagTarget ? "flag" : "flag.slash")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
            .help(summary.bulkFlagTarget ? summary.flagTitle : summary.unflagTitle)
            .disabled(!ready || model.busy || summary.isEmpty)

            Button {
                model.setSaved(summary.ids, saved: summary.bulkSaveTarget)
            } label: {
                Label(summary.bulkSaveTarget ? "Save" : "Unsave",
                      systemImage: summary.bulkSaveTarget ? "bookmark" : "bookmark.slash")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
            .help(summary.bulkSaveTarget ? summary.saveTitle : summary.unsaveTitle)
            .disabled(!ready || model.busy || summary.isEmpty)

            if model.mode == .hidden {
                if summary.canRestore {
                    Button {
                        model.restoreAlerts(summary.individuallyHiddenIDs)
                    } label: {
                        Label("Restore", systemImage: "arrow.uturn.backward")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                    .help(summary.restoreTitle)
                    .disabled(!ready || model.busy)
                }
            } else {
                Menu {
                    Button(summary.hideTitle) { model.hideAlerts(summary.ids) }
                    if summary.canHideByTitle {
                        Button(summary.hideByTitleTitle) { model.reviewHideRules(summary.titleHideRules) }
                    }
                    if summary.canHideByBody {
                        Button(summary.hideByBodyTitle) { model.reviewHideRules(summary.bodyHideRules) }
                    }
                } label: {
                    Label("Hide", systemImage: "eye.slash")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Hide selected alerts or hide all matching their titles or bodies")
                .disabled(!ready || model.busy || summary.isEmpty)
            }

            Divider().frame(height: 14)

            Button {
                model.clearSelection()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Clear selection")
            .help("Clear selection (Esc)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background {
            Capsule(style: .continuous)
                .fill(.regularMaterial)
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(tokens.hairline, lineWidth: 0.75)
                }
                .shadow(color: Color.black.opacity(0.16), radius: 10, x: 0, y: 4)
        }
    }

    private func appSectionHeader(app: String, section: InboxPresentation.Section) -> some View {
        let hovered = model.hoveredAppSection == app
        return Button {
            model.toggleAppSection(app)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 12, height: 12, alignment: .center)
                    .rotationEffect(.degrees(section.expanded ? 90 : 0))
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: section.expanded)
                Text(app)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text("\(section.rows.count)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(AppGroupDisclosureButtonStyle(hovered: hovered, tokens: themeTokens))
        .listRowInsets(EdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 6))
        .onHover { inside in
            if inside {
                model.hoveredAppSection = app
            } else if model.hoveredAppSection == app {
                model.hoveredAppSection = nil
            }
        }
        .accessibilityLabel(section.disclosureAccessibilityLabel)
        .accessibilityValue(section.disclosureAccessibilityValue)
        .accessibilityHint(section.disclosureAccessibilityHint)
        .accessibilityAddTraits(.isHeader)
    }

    private func listedRows(_ rows: [InboxEntry]) -> some View {
        ForEach(rows) { row in
            entryRow(row, showActions: model.mode.hasTriageControls)
                .notifdexAlertSelection(model.selectedIDs.contains(row.id))
                .listRowBackground(Color.clear)
                .tag(row.id)
        }
    }

    private func readFilterTab(_ title: String, filter: InboxQuery.ReadFilter, tokens: ThemeTokens) -> some View {
        let active = model.readFilter == filter
        return Button {
            model.readFilter = filter
        } label: {
            VStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 12.5, weight: active ? .medium : .regular))
                    .foregroundStyle(active ? Color.primary : Color.secondary)
                Rectangle()
                    .fill(active ? tokens.accent : Color.clear)
                    .frame(height: 1.5)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func entryRow(_ entry: InboxEntry, showActions: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                if !entry.isRead {
                    Circle()
                        .fill(themeTokens.accent)
                        .frame(width: 5, height: 5)
                        .accessibilityLabel("Unread")
                }
                Text(entry.title.isEmpty ? "Notification" : entry.title)
                    .font(.system(size: 13.5, weight: entry.isRead ? .regular : .medium))
                    .foregroundStyle(entry.isRead ? Color.secondary : Color.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Group {
                    if model.mode == .today, let due = entry.dueAt {
                        Text(Date(timeIntervalSince1970: due).formatted(date: .abbreviated, time: .shortened))
                    } else {
                        Text(Date(timeIntervalSince1970: entry.capturedAt).formatted(date: .abbreviated, time: .shortened))
                    }
                }
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.tertiary)
            }
            if !entry.body.isEmpty {
                Text(entry.body)
                    .font(.system(size: 12.5))
                    .lineSpacing(2)
                    .lineLimit(2)
                    .foregroundStyle(entry.isRead ? Color.secondary.opacity(0.68) : Color.primary.opacity(0.76))
            }
            HStack(spacing: 8) {
                Text(entry.app)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                if let badges = model.provenanceBadgesByID[entry.id],
                   badges.count > 1 || badges.contains("iPhone") {
                    Text("· \(badges.joined(separator: " + "))")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                if entry.personID != nil, !entry.personName.isEmpty {
                    let trimmedTitle = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    if entry.personName.caseInsensitiveCompare(trimmedTitle) != .orderedSame {
                        Text("· \(entry.personName)")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(themeTokens.accent)
                            .lineLimit(1)
                    } else {
                        Image(systemName: "person.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(themeTokens.accent.opacity(0.75))
                            .accessibilityLabel("Linked to \(entry.personName)")
                    }
                }
                Spacer()
                if entry.saved {
                    Image(systemName: "bookmark.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(themeTokens.accent)
                        .accessibilityLabel("Saved")
                }
                if showActions {
                    Button {
                        model.edit { try $0.setFlag(entry.id, flagged: !entry.isFlagged) }
                    } label: {
                        Image(systemName: entry.isFlagged ? "flag.fill" : "flag")
                            .font(.system(size: 10.5))
                            .foregroundStyle(entry.isFlagged ? themeTokens.accent : Color.secondary.opacity(0.7))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(entry.isFlagged ? "Remove flag" : "Flag alert")
                    .help(entry.isFlagged ? "Remove flag" : "Flag alert")
                    .disabled(!ready || model.busy)
                    hideMenu(entry)
                } else if entry.isFlagged {
                    Image(systemName: "flag.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(themeTokens.accent)
                        .accessibilityLabel("Flagged")
                }
            }
        }
        .padding(.vertical, 8)
    }

    private func hideMenu(_ entry: InboxEntry) -> some View {
        Menu {
            Button("Hide this alert") { model.hide(.alert(entry.id)) }
            if entry.app != "Unknown app" {
                ForEach([InboxRuleMatch.Field.title, .body]) { field in
                    let text = field == .title ? entry.title : entry.body
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button("Hide all with this \(field.rawValue)") {
                            model.reviewHideRule(InboxRuleMatch(app: entry.app, field: field, text: text))
                        }
                    }
                }
            }
        } label: {
            Label("Hide", systemImage: "eye.slash")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Hide this alert or hide all matching its title or body")
        .disabled(!ready || model.busy)
    }

    private var hideRules: some View {
        Menu("Hide rules") {
            ForEach(model.rules) { rule in
                let match = rule.match
                let summary = match.field == .app
                    ? "\(match.app) · All alerts"
                    : "\(match.app) · \(match.field.displayLabel) · \(match.text)"
                Menu(rule.enabled ? summary : "\(summary) (Paused)") {
                    Button(rule.enabled ? "Pause rule" : "Resume rule") {
                        let nextEnabled = !rule.enabled
                        model.edit { try $0.setHideRuleEnabled(match, enabled: nextEnabled) }
                    }
                    Button("Remove rule", role: .destructive) {
                        model.restore(.rule(match))
                    }
                }
            }
        }
        .disabled(!ready || model.busy)
        .help("Pause, resume, or remove hide rules. Rules sync across paired devices.")
    }

    @ViewBuilder private var detail: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.isMultiSelecting {
                multiSelectionDetail(model.selectedBulkSummary)
            } else if let alert = model.alert {
                alertDetail(alert)
                if model.mode != .people, let id = alert.personID {
                    Divider()
                    personCard(id: id, name: alert.personName, showRecentActivity: true)
                }
            } else if model.mode == .people {
                if let card = model.visiblePeople.first(where: { $0.id == model.person }) {
                    personCard(id: card.id, name: card.name, showRecentActivity: false)
                } else {
                    Text("Choose a person or create a card.").foregroundStyle(.secondary)
                    newPerson(linking: nil)
                }
            } else {
                Text("Select an alert to see details.").foregroundStyle(.secondary)
            }
        }
        .disabled(!ready || model.busy)
    }

    private func multiSelectionDetail(_ summary: InboxBulkActionSummary) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(summary.count) Alerts Selected")
                    .font(.system(size: 20, weight: .regular, design: .serif))
                Spacer()
                Button("Clear") { model.clearSelection() }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                    .help("Clear selection (Esc)")
            }

            Text("Right-click any selected alert or choose an action below.")
                .font(.callout)
                .foregroundStyle(.secondary)

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                if summary.canMarkRead {
                    Button {
                        model.setRead(summary.ids, read: true)
                    } label: {
                        Label(summary.markReadTitle, systemImage: "envelope.open")
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                }
                if summary.canMarkUnread {
                    Button {
                        model.setRead(summary.ids, read: false)
                    } label: {
                        Label(summary.markUnreadTitle, systemImage: "envelope.badge")
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                }
                if summary.canFlag {
                    Button {
                        model.setFlag(summary.ids, flagged: true)
                    } label: {
                        Label(summary.flagTitle, systemImage: "flag")
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                }
                if summary.canUnflag {
                    Button {
                        model.setFlag(summary.ids, flagged: false)
                    } label: {
                        Label(summary.unflagTitle, systemImage: "flag.slash")
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                }
                if summary.canSave {
                    Button {
                        model.setSaved(summary.ids, saved: true)
                    } label: {
                        Label(summary.saveTitle, systemImage: "bookmark")
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                }
                if summary.canUnsave {
                    Button {
                        model.setSaved(summary.ids, saved: false)
                    } label: {
                        Label(summary.unsaveTitle, systemImage: "bookmark.slash")
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                }
                if model.mode == .hidden {
                    if summary.canRestore {
                        Button {
                            model.restoreAlerts(summary.individuallyHiddenIDs)
                        } label: {
                            Label(summary.restoreTitle, systemImage: "arrow.uturn.backward")
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                    }
                } else {
                    Button {
                        model.hideAlerts(summary.ids)
                    } label: {
                        Label(summary.hideTitle, systemImage: "eye.slash")
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                    if summary.canHideByTitle {
                        Button {
                            model.reviewHideRules(summary.titleHideRules)
                        } label: {
                            Label(summary.hideByTitleTitle, systemImage: "text.badge.minus")
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                    }
                    if summary.canHideByBody {
                        Button {
                            model.reviewHideRules(summary.bodyHideRules)
                        } label: {
                            Label(summary.hideByBodyTitle, systemImage: "doc.badge.minus")
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                    }
                }
            }
        }
    }

    private func alertDetail(_ alert: InboxEntry) -> some View {
        let tokens = themeTokens
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(alert.title.isEmpty ? "Notification" : alert.title)
                        .font(.system(size: 20, weight: .regular, design: .serif))
                    let provenanceSuffix: String = {
                        guard let badges = model.provenanceBadgesByID[alert.id],
                              badges.count > 1 || badges.contains("iPhone") else {
                            return ""
                        }
                        return " · \(badges.joined(separator: " + "))"
                    }()
                    Text("\(alert.app) · \(Date(timeIntervalSince1970: alert.capturedAt).formatted(date: .abbreviated, time: .shortened))\(provenanceSuffix)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if let personID = alert.personID {
                    linkedContactPill(personID: personID, personName: alert.personName, alert: alert, tokens: tokens)
                }
            }

            alertContactBanners(alert, tokens: tokens)

            if !alert.subtitle.isEmpty { Text(alert.subtitle).textSelection(.enabled) }
            Text(alert.body.isEmpty ? "No preview was captured." : alert.body)
                .textSelection(.enabled)
            HStack {
                if InboxDestination.canOpen(alert.app) {
                    Button("Open in \(alert.app)") { model.open(alert) }
                        .help("Open the app or its inbox")
                }
                Button(alert.isRead ? "Mark unread" : "Mark read") {
                    model.edit { try $0.setRead(alert.id, read: !alert.isRead) }
                }
                Menu("More") {
                    Button(alert.isFlagged ? "Remove flag" : "Flag alert") {
                        model.edit { try $0.setFlag(alert.id, flagged: !alert.isFlagged) }
                    }
                    Button(alert.saved ? "Remove from Saved" : "Save for later") {
                        model.edit { try $0.setSaved(alert.id, saved: !alert.saved) }
                    }
                }
                .fixedSize()
            }
            let contactWorkspaceIDs: Set<String> = (alert.personID != nil && model.cardID == alert.personID)
                ? model.personWorkspaceIDs
                : []
            let showAlertWorkspace = ContactWorkspaceSelection.shouldShowAlertWorkspaceRouting(
                workspacesCount: model.workspaces.count,
                isLinkedToPerson: alert.personID != nil,
                contactWorkspaceCount: contactWorkspaceIDs.count,
                currentAlertWorkspaceID: alert.workspaceID
            )
            if showAlertWorkspace || model.mode == .hidden {
                Divider()
                Text("Context").font(.headline)
                if showAlertWorkspace {
                    let choices = ContactWorkspaceSelection.alertWorkspaceChoices(
                        allWorkspaces: model.workspaces,
                        contactWorkspaceIDs: contactWorkspaceIDs,
                        isLinkedToPerson: alert.personID != nil,
                        currentAlertWorkspaceID: alert.workspaceID
                    )
                    let defaultOption = ContactWorkspaceSelection.alertWorkspaceDefaultOptionTitle(
                        personName: alert.personID == nil ? nil : alert.personName
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        Picker("Alert workspace", selection: Binding(
                            get: { alert.workspaceID },
                            set: { workspace in model.edit { try $0.setAlertWorkspace(alert.id, to: workspace) } }
                        )) {
                            Text(defaultOption).tag(nil as String?)
                            ForEach(choices) { workspace in Text(workspace.name).tag(Optional(workspace.id)) }
                        }
                        .help("Route this alert independently of the person's workspace memberships.")
                        Text(ContactWorkspaceSelection.alertWorkspaceCaption)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if model.mode == .hidden {
                    if alert.individuallyHidden {
                        Button("Undo individual hide") { model.restore(.alert(alert.id)) }
                    }
                    if alert.titleFiltered {
                        Button("Remove matching title rule") {
                            model.restore(.rule(InboxRuleMatch(app: alert.app, field: .title, text: alert.title)))
                        }
                    }
                    if alert.bodyFiltered {
                        Button("Remove matching body rule") {
                            model.restore(.rule(InboxRuleMatch(app: alert.app, field: .body, text: alert.body)))
                        }
                    }
                    if alert.appFiltered {
                        Button("Remove \(alert.app) app hide rule") {
                            model.restore(.rule(InboxRuleMatch(app: alert.app, field: .app, text: alert.app)))
                        }
                    }
                }
            }
            Divider()
            Text("Follow-up").font(.headline)
            if alert.done {
                Label("Completed", systemImage: "checkmark.circle")
            } else if let due = alert.dueAt {
                Text("Due " + Date(timeIntervalSince1970: due).formatted(date: .abbreviated, time: .shortened))
            }
            DatePicker("Due", selection: $model.due)
            Button(alert.dueAt == nil ? "Add follow-up" : (alert.done ? "Reopen follow-up" : "Reschedule")) {
                let due = model.due.timeIntervalSince1970
                model.edit { try $0.schedule(alert.id, dueAt: due) }
            }
            if let due = alert.dueAt, !alert.done {
                HStack {
                    Button("Snooze a day") {
                        let date = max(Date(timeIntervalSince1970: due), .now)
                        let next = Calendar.current.date(byAdding: .day, value: 1, to: date)
                            ?? date.addingTimeInterval(86_400)
                        model.due = next
                        model.edit { try $0.schedule(alert.id, dueAt: next.timeIntervalSince1970) }
                    }
                    Button("Mark done") { model.edit { try $0.complete(alert.id) } }
                }
            }
        }
    }

    private func linkedContactPill(
        personID: String,
        personName: String,
        alert: InboxEntry,
        tokens: ThemeTokens
    ) -> some View {
        Button {
            if model.showingContactCardPopover {
                model.showingContactCardPopover = false
            } else {
                model.openContactCardPopover(for: alert)
            }
        } label: {
            HStack(spacing: 6) {
                PersonMonogram(name: personName, size: 20, tokens: tokens, prominent: true)
                Text(personName)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.leading, 4)
            .padding(.trailing, 9)
            .padding(.vertical, 4)
            .background {
                Capsule(style: .continuous)
                    .fill(model.showingContactCardPopover ? tokens.selectionFill : tokens.subtleFill)
                    .overlay {
                        Capsule(style: .continuous)
                            .strokeBorder(model.showingContactCardPopover ? tokens.accent.opacity(0.6) : tokens.hairline, lineWidth: 0.75)
                    }
            }
        }
        .buttonStyle(.plain)
        .help("View or update \(personName)")
        .accessibilityLabel("Contact card for \(personName)")
        .popover(isPresented: $model.showingContactCardPopover, arrowEdge: .bottom) {
            ContactCardPopoverView(
                model: model,
                personID: personID,
                personName: personName,
                alert: alert,
                platforms: handlePlatforms(including: model.identityApp),
                tokens: tokens,
                ready: ready
            )
        }
        .popover(isPresented: $model.showingExistingPersonPopover, arrowEdge: .bottom) {
            SearchablePersonPopoverView(
                model: model,
                purpose: .linkAlert(alert),
                tokens: tokens,
                ready: ready
            )
        }
    }

    @ViewBuilder
    private func alertContactBanners(_ alert: InboxEntry, tokens: ThemeTokens) -> some View {
        if alert.personID == nil {
            let suggestion = model.dismissedSuggestionAlertIDs.contains(alert.id)
                ? nil
                : ContactSuggestions.suggest(
                    for: alert,
                    people: model.people,
                    identitiesByPerson: model.allIdentities
                )
            switch suggestion {
            case .single(let match):
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 9) {
                        PersonMonogram(name: match.person.name, size: 28, tokens: tokens, prominent: true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Possible match: \(match.person.name)")
                                .font(.system(size: 12.5, weight: .semibold))
                            Text(suggestionReasonText(match))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Button {
                            model.dismissedSuggestionAlertIDs.insert(alert.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(4)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Dismiss suggestion")
                    }
                    HStack(spacing: 8) {
                        Button("Link to \(match.person.name)") {
                            model.linkAlert(alert.id, to: match.person.id)
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                        Button("Choose another…") {
                            model.openExistingPersonPopover()
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                        .popover(isPresented: $model.showingExistingPersonPopover, arrowEdge: .bottom) {
                            SearchablePersonPopoverView(model: model, purpose: .linkAlert(alert), tokens: tokens, ready: ready)
                        }
                        Button("New person…") {
                            model.openNewPersonPopover(for: alert)
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                        .popover(isPresented: $model.showingNewPersonPopover, arrowEdge: .bottom) {
                            NewPersonPopoverView(
                                model: model,
                                platforms: handlePlatforms(including: model.newPersonPlatform),
                                tokens: tokens,
                                ready: ready
                            )
                        }
                    }
                }
                .padding(10)
                .notifdexSurface(.card)
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(tokens.accent.opacity(0.35), lineWidth: 0.75)
                        .allowsHitTesting(false)
                }

            case .ambiguous(let candidates):
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: "person.2.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(tokens.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(candidates.count) people named “\(alert.title)”")
                                .font(.system(size: 12.5, weight: .semibold))
                            Text("Choose which person sent this \(alert.app) alert.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Button {
                            model.dismissedSuggestionAlertIDs.insert(alert.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(4)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Dismiss suggestion")
                    }
                    HStack(spacing: 8) {
                        Button("Choose person…") {
                            model.openExistingPersonPopover(prefillQuery: alert.title)
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                        .popover(isPresented: $model.showingExistingPersonPopover, arrowEdge: .bottom) {
                            SearchablePersonPopoverView(model: model, purpose: .linkAlert(alert), tokens: tokens, ready: ready)
                        }
                        Button("New person…") {
                            model.openNewPersonPopover(for: alert)
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                        .popover(isPresented: $model.showingNewPersonPopover, arrowEdge: .bottom) {
                            NewPersonPopoverView(
                                model: model,
                                platforms: handlePlatforms(including: model.newPersonPlatform),
                                tokens: tokens,
                                ready: ready
                            )
                        }
                    }
                }
                .padding(10)
                .notifdexSurface(.card)

            case nil:
                HStack(spacing: 8) {
                    Image(systemName: "person.crop.circle.badge.questionmark")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                    Text("Not linked to a person")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    Button("New Person…") {
                        model.openNewPersonPopover(for: alert)
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                    .popover(isPresented: $model.showingNewPersonPopover, arrowEdge: .bottom) {
                        NewPersonPopoverView(
                            model: model,
                            platforms: handlePlatforms(including: model.newPersonPlatform),
                            tokens: tokens,
                            ready: ready
                        )
                    }
                    Button("Add to Existing…") {
                        model.openExistingPersonPopover()
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                    .popover(isPresented: $model.showingExistingPersonPopover, arrowEdge: .bottom) {
                        SearchablePersonPopoverView(model: model, purpose: .linkAlert(alert), tokens: tokens, ready: ready)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .notifdexSurface(.card)
            }
        } else if let personID = alert.personID {
            let trimmedTitle = alert.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let identities = model.cardID == personID ? model.identities : (model.allIdentities[personID] ?? [])
            if ContactSuggestions.looksLikeIdentifier(trimmedTitle),
               !ContactSuggestions.hasMatchingHandle(trimmedTitle, app: alert.app, in: identities),
               !model.dismissedHandleBannerAlertIDs.contains(alert.id) {
                let platform = ContactSuggestions.defaultPlatform(for: alert.app)
                VStack(alignment: .leading, spacing: 7) {
                    Text("Add “\(trimmedTitle)” as a \(platform) handle for \(alert.personName)?")
                        .font(.caption.weight(.medium))
                    HStack(spacing: 8) {
                        Button("Add handle") {
                            model.saveObservedHandle(for: alert, personID: personID)
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                        Button("Dismiss") {
                            model.dismissedHandleBannerAlertIDs.insert(alert.id)
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .notifdexSurface(.card)
            }

            if alert.personRuleID != nil {
                Label("Linked by a matching rule", systemImage: "link")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let preview = model.inlineMatchPreview,
                      preview.observationID == alert.id,
                      !model.dismissedRuleBannerAlertIDs.contains(alert.id) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Always link \(preview.app) alerts from “\(preview.title)” to \(preview.personName)?")
                        .font(.caption.weight(.medium))
                    Text(preview.existingCount > 0
                         ? "\(preview.existingCount) existing unlinked \(preview.existingCount == 1 ? "alert also matches" : "alerts also match")."
                         : "Applies to future alerts with this exact app and title.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        if preview.existingCount > 0 {
                            Button("Existing & future") {
                                model.confirmMatch(preview, includeExisting: true)
                            }
                            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                            Button("Future only") {
                                model.confirmMatch(preview, includeExisting: false)
                            }
                            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
                        } else {
                            Button("Always link") {
                                model.confirmMatch(preview, includeExisting: false)
                            }
                            .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                        }
                        Button("Not now") {
                            model.dismissedRuleBannerAlertIDs.insert(alert.id)
                        }
                        .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .notifdexSurface(.card)
            }
        }
    }

    private func suggestionReasonText(_ match: PersonSuggestion) -> String {
        switch match.reason {
        case .savedHandle(let platform):
            return "Matches saved \(platform) handle"
        case .displayName:
            let platforms = Array(Set((model.allIdentities[match.person.id] ?? []).map(\.platform))).sorted()
            if platforms.isEmpty {
                return "Matches existing display name"
            }
            return "Same display name · Saved on \(platforms.joined(separator: ", "))"
        }
    }

    private func hideRuleReview(_ preview: HideRulePreview) -> some View {
        let matches = preview.matches
        let isSingle = matches.count == 1
        let first = matches.first
        let fieldLabel = first?.field.rawValue ?? "text"
        let heading: String = {
            if isSingle, let match = first {
                return match.field == .app
                    ? "Hide all alerts from \(match.app)?"
                    : "Hide all with this \(match.field.rawValue)?"
            }
            let pluralField = first?.field == .title ? "titles" : "bodies"
            return "Hide all matching these \(matches.count) \(pluralField)?"
        }()
        return VStack(alignment: .leading, spacing: 12) {
            Text(heading).font(.title2)
            if isSingle, let match = first {
                LabeledContent("App", value: match.app)
                if match.field != .app {
                    Text("Exact \(match.field.rawValue)")
                        .font(.headline)
                    ScrollView {
                        Text(verbatim: match.text)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 110)
                }
            } else {
                Text("Rules to add (\(matches.count))")
                    .font(.headline)
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(matches, id: \.self) { match in
                            Text("\(match.app) · \(match.text)")
                                .font(.callout)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .frame(maxHeight: 140)
            }
            Text("Stored alerts that match: \(preview.count)")
            Text(isSingle && first?.field == .app
                 ? "This rule hides stored and future alerts from \(first?.app ?? "") and syncs to your paired devices."
                 : (isSingle
                    ? "This rule also hides future alerts from \(first?.app ?? "") with the same \(fieldLabel) and syncs to your paired devices."
                    : "These rules also hide future matching alerts and sync to your paired devices."))
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("Cancel") { model.hideRulePreview = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Hide matching alerts") {
                    model.hideRulePreview = nil
                    model.applyHideRules(matches)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!ready || model.busy)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func matchReview(_ preview: PersonMatchPreview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Remember this match?").font(.title2)
            LabeledContent("App", value: preview.app)
            LabeledContent("Exact title", value: preview.title)
            LabeledContent("Link to", value: preview.personName)
            Text("Existing unlinked alerts that match: \(preview.existingCount)")
            Text("People can share a display name. Existing manual links and explicit unlinks take priority.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("Cancel") { model.matchPreview = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Future only") { model.confirmMatch(preview, includeExisting: false) }
                Button("Existing and future") { model.confirmMatch(preview, includeExisting: true) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private var workspaceEditor: some View {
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

    private func newPerson(linking id: Int64?) -> some View {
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

    private func relationshipActivitySection(for node: RelationshipNode, tokens: ThemeTokens) -> some View {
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

    private func personCard(id: String, name: String, showRecentActivity: Bool) -> some View {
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
            if !showRecentActivity || !cardIdentities.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Handles").font(.headline)
                        Spacer()
                        if !showRecentActivity {
                            Button {
                                let next = !model.showingAddHandleInline
                                model.showingAddHandleInline = next
                                if next {
                                    model.identityApp = ContactSuggestions.defaultPlatform(for: model.alert?.app ?? "Messages")
                                    model.identifier = ""
                                }
                            } label: {
                                Text(model.showingAddHandleInline ? "Cancel" : "+ Add handle")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(tokens.accent)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if cardIdentities.isEmpty && !model.showingAddHandleInline {
                        Text("No handles saved yet.").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(cardIdentities) { identity in
                        HStack(spacing: 8) {
                            Text("\(identity.platform) · \(identity.identifier)")
                                .font(.callout)
                                .textSelection(.enabled)
                            Spacer()
                            Button {
                                model.edit { try $0.removeIdentity(identity.id, person: id) }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Remove handle")
                            .accessibilityLabel("Remove \(identity.platform) handle")
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .notifdexSurface(.pill)
                    }
                    if !showRecentActivity && model.showingAddHandleInline {
                        HStack(spacing: 6) {
                            Picker("App", selection: $model.identityApp) {
                                ForEach(handlePlatforms(including: model.identityApp), id: \.self) { Text($0).tag($0) }
                            }
                            .labelsHidden()
                            .fixedSize()
                            TextField("Handle or address", text: $model.identifier)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit {
                                    if !model.identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        model.addIdentity(to: id, collapseAfter: true)
                                    }
                                }
                            Button("Add") { model.addIdentity(to: id, collapseAfter: true) }
                                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                                .disabled(model.identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
            }
            if model.cardID == id && !model.matchRules.isEmpty {
                Text("Matching rules").font(.headline)
                ForEach(model.matchRules) { rule in
                    HStack {
                        VStack(alignment: .leading) {
                            Text("\(rule.app) · \(rule.title)")
                            if rule.hasConflict {
                                Text("Paused: this title was linked to another person.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button("Remove rule") { model.edit { try $0.removePersonMatchRule(rule.id) } }
                            .help("Remove links made by this rule. Manual links stay.")
                    }
                }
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

@MainActor
private struct NoteEditor: View {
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
private struct FolderEditor: View {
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

@MainActor
private struct ResizeCursorArea: NSViewRepresentable {
    let onHoverChange: (Bool) -> Void

    func makeNSView(context: Context) -> ResizeCursorNSView {
        let view = ResizeCursorNSView()
        view.onHoverChange = onHoverChange
        return view
    }

    func updateNSView(_ view: ResizeCursorNSView, context: Context) {
        view.onHoverChange = onHoverChange
    }
}

@MainActor
private final class ResizeCursorNSView: NSView {
    var onHoverChange: ((Bool) -> Void)?
    private var trackingAreaRef: NSTrackingArea?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.invalidateCursorRects(for: self)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed {
            window?.invalidateCursorRects(for: self)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Keep SwiftUI's high-priority DragGesture as the sole mouse-down receiver
        // while AppKit cursor rects and tracking areas remain active across bounds.
        nil
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChange?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChange?(false)
    }
}

private struct AppGroupDisclosureButtonStyle: ButtonStyle {
    let hovered: Bool
    let tokens: ThemeTokens

    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let fill: Color = if configuration.isPressed {
            tokens.selectionFill
        } else if hovered {
            tokens.hoverFill
        } else {
            .clear
        }
        let stroke: Color = (contrast == .increased && (configuration.isPressed || hovered))
            ? tokens.hairlineStrong
            : .clear

        configuration.label
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background {
                shape.fill(fill)
                    .overlay {
                        shape.strokeBorder(stroke, lineWidth: 0.75)
                    }
            }
            .contentShape(Rectangle())
    }
}
#endif
