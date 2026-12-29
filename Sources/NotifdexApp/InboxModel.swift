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
    case forYou = "For You"
    case inbox = "Inbox"
    case today = "Today"
    case calendar = "Calendar"
    case people = "People"
    case notes = "Notes"
    case docs = "Docs"
    case flagged = "Flagged"
    case saved = "Saved"
    case hidden = "Hidden"
    case agents = "Agents"
    case privacy = "Privacy"

    var id: String { rawValue }
    var hasTriageControls: Bool { self == .inbox || self == .flagged }
    var isLibrary: Bool { self == .forYou || self == .calendar || self == .notes || self == .docs || self == .agents || self == .privacy }

    var symbol: String {
        switch self {
        case .forYou: "sparkles"
        case .inbox: "tray"
        case .today: "calendar"
        case .calendar: "calendar.day.timeline.left"
        case .people: "person.2"
        case .notes: "note.text"
        case .docs: "doc.text"
        case .flagged: "flag"
        case .saved: "bookmark"
        case .hidden: "eye.slash"
        case .agents: "terminal"
        case .privacy: "lock.shield"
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

@MainActor
final class CustomHideRuleEditorModel: ObservableObject, Identifiable {
    let id: String
    let isEditing: Bool
    @Published var allApps: Bool
    @Published var selectedApps: [String]
    @Published var customAppInput: String = ""
    @Published var combinator: CustomHideRuleCombinator
    @Published var conditions: [CustomHideRuleCondition]
    @Published var chipDraftInputs: [String: String] = [:]
    @Published var contactsAuthState: AppleContactsAuthorizationState
    @Published var quickPickContacts: [String]
    @Published var enabled: Bool
    @Published var preview: CustomHideRulePreview?
    @Published var validationError: String?
    let availableApps: [String]

    var previewCount: Int? { preview?.count }
    var usesContactsCondition: Bool {
        conditions.contains { $0.op.usesContactsLookup }
    }

    init(
        rule: CustomHideRule? = nil,
        availableApps: [String] = [],
        quickPickContacts: [String] = []
    ) {
        if let rule {
            self.id = rule.id
            self.isEditing = true
            self.allApps = rule.apps.isEmpty
            self.selectedApps = rule.apps
            let projected = rule.editableConditionsAndCombinator()
            self.combinator = projected.combinator
            self.conditions = projected.conditions
            self.enabled = rule.enabled
        } else {
            self.id = UUID().uuidString.lowercased()
            self.isEditing = false
            self.allApps = true
            self.selectedApps = []
            self.combinator = .all
            self.conditions = [CustomHideRuleCondition(field: .any, op: .contains, value: "")]
            self.enabled = true
        }
        self.contactsAuthState = MacAppleContactsAdapter.authorizationStatus()
        self.quickPickContacts = quickPickContacts
        var mergedApps = Set(availableApps)
        mergedApps.formUnion(rule?.apps ?? [])
        self.availableApps = CustomHideRule.normalizeApps(Array(mergedApps))
    }

    init(
        prefilledFrom entry: InboxEntry,
        availableApps: [String] = [],
        quickPickContacts: [String] = []
    ) {
        self.id = UUID().uuidString.lowercased()
        self.isEditing = false
        let validApp = entry.app != "Unknown app" && !entry.app.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        self.allApps = !validApp
        self.selectedApps = validApp ? [entry.app] : []
        self.combinator = .all
        let trimmedTitle = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBody = entry.body.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty {
            self.conditions = [CustomHideRuleCondition(field: .title, op: .contains, value: trimmedTitle)]
        } else if !trimmedBody.isEmpty {
            self.conditions = [CustomHideRuleCondition(field: .body, op: .contains, value: trimmedBody)]
        } else {
            self.conditions = [CustomHideRuleCondition(field: .any, op: .contains, value: "")]
        }
        self.contactsAuthState = MacAppleContactsAdapter.authorizationStatus()
        self.quickPickContacts = quickPickContacts
        self.enabled = true
        var mergedApps = Set(availableApps)
        if validApp { mergedApps.insert(entry.app) }
        self.availableApps = CustomHideRule.normalizeApps(Array(mergedApps))
    }

    init(
        prefilledFrom entries: [InboxEntry],
        availableApps: [String] = [],
        quickPickContacts: [String] = []
    ) {
        self.id = UUID().uuidString.lowercased()
        self.isEditing = false
        let validApps = CustomHideRule.normalizeApps(entries.map(\.app))
        self.allApps = validApps.isEmpty
        self.selectedApps = validApps
        self.combinator = .all

        var seenSenders = Set<String>()
        var uniqueSenders: [String] = []
        for entry in entries {
            let trimmed = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seenSenders.insert(key).inserted {
                uniqueSenders.append(trimmed)
            }
        }

        if uniqueSenders.count > 1 {
            self.conditions = [
                CustomHideRuleCondition(field: .sender, op: .isOneOf, value: "", values: uniqueSenders)
            ]
        } else if let singleSender = uniqueSenders.first {
            self.conditions = [
                CustomHideRuleCondition(field: .title, op: .contains, value: singleSender)
            ]
        } else if let firstBody = entries.first?.body.trimmingCharacters(in: .whitespacesAndNewlines), !firstBody.isEmpty {
            self.conditions = [
                CustomHideRuleCondition(field: .body, op: .contains, value: firstBody)
            ]
        } else {
            self.conditions = [
                CustomHideRuleCondition(field: .any, op: .contains, value: "")
            ]
        }

        self.contactsAuthState = MacAppleContactsAdapter.authorizationStatus()
        self.quickPickContacts = quickPickContacts
        self.enabled = true
        var mergedApps = Set(availableApps)
        mergedApps.formUnion(validApps)
        self.availableApps = CustomHideRule.normalizeApps(Array(mergedApps))
    }

    func toggleApp(_ app: String) {
        if selectedApps.contains(app) {
            selectedApps.removeAll { $0 == app }
        } else {
            selectedApps = CustomHideRule.normalizeApps(selectedApps + [app])
            allApps = false
        }
    }

    func addCustomApp() {
        let trimmed = customAppInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "Unknown app" else { return }
        selectedApps = CustomHideRule.normalizeApps(selectedApps + [trimmed])
        allApps = false
        customAppInput = ""
    }

    func addCondition() {
        let nextField: CustomHideRuleConditionField = conditions.isEmpty ? .any : .body
        conditions.append(CustomHideRuleCondition(field: nextField, op: .contains, value: ""))
    }

    func addContactsCondition() {
        conditions.append(CustomHideRuleCondition(field: .sender, op: .notInContacts, value: ""))
    }

    func addSenderListCondition() {
        conditions.append(CustomHideRuleCondition(field: .sender, op: .isOneOf, value: "", values: []))
    }

    func removeCondition(id: String) {
        conditions.removeAll { $0.id == id }
        chipDraftInputs.removeValue(forKey: id)
    }

    func updateConditionField(id: String, field: CustomHideRuleConditionField) {
        guard let idx = conditions.firstIndex(where: { $0.id == id }) else { return }
        conditions[idx].field = field
        if !field.supportedOperators.contains(conditions[idx].op) {
            conditions[idx].op = field.defaultOperator
        }
        if conditions[idx].op.usesContactsLookup {
            conditions[idx].value = ""
            conditions[idx].values = []
        } else if !conditions[idx].op.requiresValueList {
            conditions[idx].values = []
        }
    }

    func updateConditionOperator(id: String, op: CustomHideRuleConditionOperator) {
        guard let idx = conditions.firstIndex(where: { $0.id == id }) else { return }
        let prevValue = conditions[idx].trimmedValue
        let prevValues = conditions[idx].normalizedValues
        conditions[idx].op = op
        if op.usesContactsLookup {
            conditions[idx].value = ""
            conditions[idx].values = []
        } else if op.requiresValueList {
            conditions[idx].value = ""
            if prevValues.isEmpty && !prevValue.isEmpty {
                conditions[idx].values = [prevValue]
            }
        } else if op.requiresValue {
            conditions[idx].values = []
            if prevValue.isEmpty, let first = prevValues.first {
                conditions[idx].value = first
            }
        }
    }

    func updateConditionValue(id: String, value: String) {
        guard let idx = conditions.firstIndex(where: { $0.id == id }) else { return }
        conditions[idx].value = value
    }

    func addChip(conditionID: String, value: String) {
        guard let idx = conditions.firstIndex(where: { $0.id == conditionID }) else { return }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let existingLower = Set(conditions[idx].values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        guard !existingLower.contains(trimmed.lowercased()) else { return }
        conditions[idx].values.append(trimmed)
    }

    func addChipFromDraft(conditionID: String) {
        let draft = (chipDraftInputs[conditionID] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.isEmpty else { return }
        addChip(conditionID: conditionID, value: draft)
        chipDraftInputs[conditionID] = ""
    }

    func removeChip(conditionID: String, value: String) {
        guard let idx = conditions.firstIndex(where: { $0.id == conditionID }) else { return }
        conditions[idx].values.removeAll { $0.caseInsensitiveCompare(value) == .orderedSame }
    }

    func buildRule() -> CustomHideRule {
        let apps = allApps ? [] : selectedApps
        if conditions.isEmpty {
            return CustomHideRule(
                id: id,
                apps: apps,
                field: .app,
                matchMode: .exactPhrase,
                pattern: "",
                combinator: combinator,
                conditions: [],
                enabled: enabled
            )
        }
        let cleaned = conditions.map {
            CustomHideRuleCondition(
                id: $0.id,
                field: $0.field,
                op: $0.op,
                value: $0.trimmedValue,
                values: $0.normalizedValues
            )
        }
        return CustomHideRule(
            id: id,
            apps: apps,
            field: .any,
            matchMode: .exactPhrase,
            pattern: "",
            combinator: combinator,
            conditions: cleaned,
            enabled: enabled
        )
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

struct InboxBulkReadUndo: Equatable {
    let transitionedIDs: [Int64]
    let displayCount: Int
    let scopeLabel: String?

    var message: String {
        let count = max(1, displayCount)
        if let scopeLabel, !scopeLabel.isEmpty {
            return count == 1
                ? "Marked 1 \(scopeLabel) alert as read."
                : "Marked \(count) \(scopeLabel) alerts as read."
        }
        return count == 1 ? "Marked alert as read." : "Marked \(count) alerts as read."
    }
}

@MainActor
final class WorkflowModel: ObservableObject {
    @Published var mode: WorkflowMode = .inbox
    @Published var app: String?
    @Published var search = ""
    @Published var inboxPresentation: InboxPresentation {
        didSet { persistInboxSortPreferences() }
    }
    @Published var readFilter: InboxQuery.ReadFilter = .all {
        didSet {
            if oldValue != readFilter {
                unreadRetention.clear()
            }
        }
    }
    @Published var captureOrder: InboxQuery.Order {
        didSet { persistInboxSortPreferences() }
    }
    @Published var todayPresentation: InboxPresentation {
        didSet { persistTodaySortPreferences() }
    }
    @Published var todayOrder: InboxQuery.Order {
        didSet { persistTodaySortPreferences() }
    }
    @Published var person: String?
    @Published var workspaceID: String?
    @Published var todayWorkspaceID: String?
    @Published var showingNewWorkspace = false
    @Published var workspaceName = ""
    @Published var selectedIDs: Set<Int64> = []
    @Published var checkedIDs: Set<Int64> = []
    @Published var lastCheckedAnchorID: Int64?
    @Published var inspectorPane = InspectorPaneState()
    @Published var inboxDetailWidth: CGFloat?
    @Published var hoveredMode: WorkflowMode?
    @Published var hoveredUtilityModal: UtilityModalKind?
    @Published var hoveringDivider = false
    @Published var draggingDivider = false
    @Published var name = ""
    @Published var identityApp = "Messages"
    @Published var identifier = ""
    @Published var due = Date()
    @Published var matchPreview: PersonMatchPreview?
    @Published var hideRulePreview: HideRulePreview?
    @Published var showingHideRulesSheet = false
    @Published var hideRulesSearch = ""
    @Published var customRuleEditor: CustomHideRuleEditorModel?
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
    @Published private(set) var alertCalendarLinks: [CalendarEventLink] = []
    @Published var calendarComposerAlert: InboxEntry?
    @Published var calendarLinkAlert: InboxEntry?
    @Published private(set) var customRules: [CustomHideRule] = []
    @Published private(set) var lastHide: InboxHide?
    @Published private(set) var lastBulkRead: InboxBulkReadUndo?
    @Published private(set) var scopedUnreadCount = 0
    @Published private(set) var forYouWaitingCount = 0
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
    @Published var newPersonMatchMode: PersonMatchMode = .exact
    @Published var newPersonHandleCopied = false
    @Published private(set) var newPersonMatchPreviewCount: Int?
    @Published var newPersonRememberMatch = false
    @Published var personSearchQuery = ""
    @Published var showingAddHandleInline = false
    @Published var addHandleCreateMatchRule = false
    @Published var addHandleMatchMode: PersonMatchMode = .exact
    @Published var inlineMatchAlsoSaveHandle = true
    @Published var renamingPersonID: String?
    @Published var renamePersonDraft = ""
    @Published var personToDelete: PersonRecord?
    @Published var dismissedSuggestionAlertIDs: Set<Int64> = []
    @Published var dismissedRuleBannerAlertIDs: Set<Int64> = []
    @Published var dismissedHandleBannerAlertIDs: Set<Int64> = []

    // Relationship Network & People Map state (#117)
    @Published var peopleDisplayMode: PeopleDisplayMode = .list
    @Published var peopleDirectoryOrder: PeopleDirectoryOrder {
        didSet { peopleDirectoryOrder.save(to: defaults) }
    }
    @Published var peopleDirectorySearch = ""
    @Published private(set) var frequentUnlinkedSenders: [FrequentUnlinkedSender] = []
    @Published var showingRelationshipSettings = false
    @Published var relationshipWindow: RelationshipActivityWindow = .thirtyDays
    @Published var mapActivityFilter: PeopleMapActivityFilter = .all
    @Published var mapCategoryFilter: String?
    @Published private(set) var relationshipSnapshot: RelationshipNetworkSnapshot?
    @Published var mapZoom: CGFloat = 1.0
    @Published var mapOffset: CGSize = .zero
    @Published var mapDragStartOffset: CGSize = .zero
    @Published var hoveredMapPersonID: String?
    @Published var relationshipCategoryDraft = ""
    @Published var peopleDirectoryFilter: PeopleDirectoryFilter = .all
    @Published var appleContactAvatars: [String: Data] = [:]
    @Published var appleContactsSyncStatus: AppleContactsSyncStatus = AppleContactsSyncStatus()
    @Published var appleContactsSyncSheetModel: MacAppleContactsSyncSheetModel?
    @Published private(set) var contactsLookupAuthState: ContactsLookupAuthorizationState = MacAppleContactsAdapter.authorizationStatus().lookupAuthState
    @Published private(set) var quickPickContactNames: [String] = []
    @Published var personPendingMerge: PersonRecord?
    @Published var mergeTargetSelectionID: String = ""
    @Published var dismissedMergeSuggestionPersonIDs: Set<String> = []

    private let worker: CaptureWorker
    private let defaults: UserDefaults
    private let onLocalChange: (() -> Void)?
    private var contactsStoreObserver: NSObjectProtocol?
    private var generation = 0
    private var hasLoadedMetadata = false
    private var unreadRetention = UnreadSessionRetention()

    init(worker: CaptureWorker, defaults: UserDefaults = .standard, onLocalChange: (() -> Void)? = nil) {
        self.worker = worker
        self.defaults = defaults
        self.onLocalChange = onLocalChange
        let inboxPrefs = AlertListSortPreferences.loadInbox(from: defaults)
        self.inboxPresentation = InboxPresentation(order: inboxPrefs.groupOrder)
        self.captureOrder = inboxPrefs.sortOrder
        let todayPrefs = AlertListSortPreferences.loadToday(from: defaults)
        self.todayPresentation = InboxPresentation(order: todayPrefs.groupOrder)
        self.todayOrder = todayPrefs.sortOrder
        self.peopleDirectoryOrder = PeopleDirectoryOrder.load(from: defaults)
        self.contactsStoreObserver = MacAppleContactsAdapter.observeStoreChanges { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshContactsLookupIndex()
            }
        }
        refreshContactsLookupIndex()
    }

    deinit {
        if let observer = contactsStoreObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func persistInboxSortPreferences() {
        AlertListSortPreferences(groupOrder: inboxPresentation.order, sortOrder: captureOrder)
            .saveInbox(to: defaults)
    }

    private func persistTodaySortPreferences() {
        AlertListSortPreferences(groupOrder: todayPresentation.order, sortOrder: todayOrder)
            .saveToday(to: defaults)
    }

    var activePresentation: InboxPresentation {
        switch mode {
        case .inbox, .flagged: inboxPresentation
        case .today: todayPresentation
        case .saved, .hidden: InboxPresentation(order: .byApp)
        case .people, .forYou, .calendar, .notes, .docs, .agents, .privacy: InboxPresentation()
        }
    }

    var supportsScopedMarkAllRead: Bool {
        switch mode {
        case .inbox, .flagged, .saved, .today: true
        case .people: person != nil && peopleDisplayMode == .list
        case .hidden, .forYou, .calendar, .notes, .docs, .agents, .privacy: false
        }
    }

    var scopedMarkAllReadTitle: String {
        let trimmedSearch = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSearch.isEmpty {
            return InboxSelectionState.markAllReadButtonTitle(
                unreadCount: scopedUnreadCount,
                app: nil,
                search: trimmedSearch
            )
        }
        switch mode {
        case .inbox, .flagged:
            return InboxSelectionState.markAllReadButtonTitle(
                unreadCount: scopedUnreadCount,
                app: app,
                search: ""
            )
        case .saved:
            return InboxSelectionState.markAllReadButtonTitle(
                unreadCount: scopedUnreadCount,
                app: app ?? "Saved",
                search: ""
            )
        case .today:
            return InboxSelectionState.markAllReadButtonTitle(
                unreadCount: scopedUnreadCount,
                app: activeTodayWorkspaceName.map { "Today · \($0)" } ?? "Today",
                search: ""
            )
        case .people:
            let personName = visiblePeople.first(where: { $0.id == person })?.name
            return InboxSelectionState.markAllReadButtonTitle(
                unreadCount: scopedUnreadCount,
                app: personName,
                search: ""
            )
        case .hidden, .forYou, .calendar, .notes, .docs, .agents, .privacy:
            return ""
        }
    }
    var scope: InboxQuery.Scope {
        switch mode {
        case .inbox, .saved: return .inbox(app: app, saved: mode == .saved)
        case .flagged: return .flagged(app: app)
        case .hidden: return .hidden(app: app)
        case .people: return .person(person ?? "")
        case .today: return .followUps
        case .forYou, .calendar, .notes, .docs, .agents, .privacy: return .person("")
        }
    }

    var activeTodayWorkspaceName: String? {
        guard let todayWorkspaceID else { return nil }
        return workspaces.first(where: { $0.id == todayWorkspaceID })?.name
    }

    var query: InboxQuery {
        let activeWorkspaceID: String? = switch mode {
        case .people: workspaceID
        case .today: todayWorkspaceID
        default: nil
        }
        let activeOrder: InboxQuery.Order = switch mode {
        case .inbox, .flagged: captureOrder
        case .today: todayOrder
        default: .newestFirst
        }
        return InboxQuery(scope: scope, search: search, limit: limit + 1,
                          readFilter: mode.hasTriageControls ? readFilter : .all,
                          order: activeOrder,
                          workspaceID: activeWorkspaceID)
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

    var isCheckboxSelectionMode: Bool {
        !checkedIDs.isEmpty
    }

    var selected: Int64? {
        get {
            InboxSelectionState.autoMarkReadID(
                for: selectedIDs,
                isCheckboxSelectionMode: false
            )
        }
        set {
            selectedIDs = newValue.map { [$0] } ?? []
        }
    }

    var bulkSelectionIDs: Set<Int64> {
        InboxSelectionState.activeBulkSelectionIDs(
            checkedIDs: checkedIDs,
            listSelectionIDs: selectedIDs
        )
    }

    var isMultiSelecting: Bool {
        !bulkSelectionIDs.isEmpty
    }

    func isRowChecked(_ id: Int64) -> Bool {
        bulkSelectionIDs.contains(id)
    }

    var selectedEntries: [InboxEntry] {
        let targetIDs = bulkSelectionIDs.isEmpty ? selectedIDs : bulkSelectionIDs
        return InboxSelectionState.resolveTargets(ids: targetIDs, visibleEntries: visibleEntries)
    }

    var selectedBulkSummary: InboxBulkActionSummary {
        InboxBulkActionSummary(entries: selectedEntries)
    }

    func clearCheckedSelection() {
        checkedIDs.removeAll()
        lastCheckedAnchorID = nil
    }

    func clearSelection() {
        clearCheckedSelection()
        if selectedIDs.count > 1 {
            selectedIDs.removeAll()
        }
    }

    func toggleRowChecked(_ id: Int64, extendingRange: Bool = false) {
        let orderedIDs = visibleEntries.prefix(limit).map(\.id)
        let baseSelection = bulkSelectionIDs
        let result = InboxSelectionState.toggledCheckboxSelection(
            current: baseSelection,
            clickedID: id,
            anchorID: lastCheckedAnchorID,
            orderedIDs: orderedIDs,
            extendingRange: extendingRange
        )
        checkedIDs = result.selection
        lastCheckedAnchorID = result.nextAnchor
        if selectedIDs.count > 1 {
            selectedIDs.removeAll()
        }
    }

    func selectByPreset(_ preset: InboxSelectionPreset) {
        let visible = Array(visibleEntries.prefix(limit))
        let matched = preset.matchingIDs(in: visible)
        guard !matched.isEmpty else {
            clearSelection()
            return
        }
        checkedIDs = matched
        lastCheckedAnchorID = nil
        if selectedIDs.count > 1 {
            selectedIDs.removeAll()
        }
    }

    func toggleSelectAllVisible() {
        let visibleIDs = Set(visibleEntries.prefix(limit).map(\.id))
        let next = InboxSelectionState.toggledSelectAll(current: bulkSelectionIDs, visibleIDs: visibleIDs)
        if next.isEmpty {
            clearSelection()
        } else {
            checkedIDs = next
            lastCheckedAnchorID = nil
            if selectedIDs.count > 1 {
                selectedIDs.removeAll()
            }
        }
    }

    func expandAllAppSections() {
        if mode == .today {
            todayPresentation.expandAll()
        } else {
            inboxPresentation.expandAll()
        }
    }

    func collapseAllAppSections() {
        let visibleApps = Array(Set(visibleEntries.prefix(limit).map(\.app)))
        if mode == .today {
            todayPresentation.collapseAll(apps: visibleApps)
        } else {
            inboxPresentation.collapseAll(apps: visibleApps)
        }
        clearSelectionIfCollapsed()
    }

    func dismissInspector() {
        clearCheckedSelection()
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
        checkedIDs = Set(visibleEntries.prefix(limit).map(\.id))
        lastCheckedAnchorID = nil
        if selectedIDs.count > 1 {
            selectedIDs.removeAll()
        }
    }

    var alert: InboxEntry? {
        guard isCurrentQuery, let single = selected else { return nil }
        return entries.first { $0.id == single } ?? (loadedAlert?.id == single ? loadedAlert : nil)
    }

    func selectReadFilter(_ filter: InboxQuery.ReadFilter) {
        if readFilter == filter {
            guard !unreadRetention.isEmpty else { return }
            unreadRetention.clear()
            load(query: query, reloadMetadata: false)
        } else {
            clearCheckedSelection()
            unreadRetention.clear()
            readFilter = filter
        }
    }

    func updateForYouWaitingCount(_ count: Int) {
        let clamped = max(0, count)
        if forYouWaitingCount != clamped {
            forYouWaitingCount = clamped
        }
    }

    func clearUnreadRetention() {
        unreadRetention.clear()
    }

    func load(query: InboxQuery, reloadMetadata: Bool = true) {
        guard self.query == query else { return }
        generation += 1
        let request = generation
        guard mode != .docs && mode != .calendar else { return }
        if mode == .notes {
            loadNotebook(request: request)
            return
        }
        let mode = self.mode
        let selected = selected
        let person = person
        let isPeople = mode == .people
        let keepsOpenDetail = mode.hasTriageControls
        let pinnedUnreadIDs = unreadRetention.activePinnedIDs(
            readFilter: query.readFilter,
            hasTriageControls: keepsOpenDetail
        )
        let relationshipWindow = self.relationshipWindow
        let shouldReloadMetadata = reloadMetadata || !hasLoadedMetadata || isPeople || mode == .hidden || mode == .today
        let cachedPeople = self.people
        let cachedAllIdentities = self.allIdentities
        let cachedWorkspaces = self.workspaces
        let cachedRules = self.rules
        let cachedCustomRules = self.customRules
        worker.withStore({ store in
            let collapsed = try store.collapsedInbox(query, pinnedUnreadIDs: pinnedUnreadIDs)
            let entries = collapsed.map(\.primary)
            let badgesByID = Dictionary(uniqueKeysWithValues: collapsed.map { ($0.primary.id, $0.provenanceBadges) })
            var alert = entries.first { $0.id == selected }
                ?? collapsed.first { item in selected.map { item.observationIDs.contains($0) } ?? false }?.primary
            if alert == nil, keepsOpenDetail, let selected {
                alert = try store.selectedInboxEntry(selected, in: query)
            }
            let allPeople = shouldReloadMetadata ? try store.people() : cachedPeople
            let allIdentities = shouldReloadMetadata ? try store.allIdentitiesByPerson() : cachedAllIdentities
            let scopedPeople = try query.workspaceID.map { try store.people(in: $0) } ?? allPeople
            let visiblePerson = scopedPeople.first { $0.id == person }?.id
            let card = isPeople ? visiblePerson : alert?.personID
            let timeline = try (isPeople ? nil : card).map {
                try store.collapsedInbox(InboxQuery(scope: .person($0), limit: 12)).map(\.primary)
            } ?? []
            let identities = try card.map { try store.identities(for: $0) } ?? []
            let matches = try card.map { try store.personMatchRules(for: $0) } ?? []
            let notes = try card.map { try store.personNotes(for: $0) } ?? []
            let assignment = try (isPeople ? card : nil).flatMap { try store.templateAssignment(for: $0) }
            let membership = try card.map { try store.workspaceIDs(for: $0) } ?? []
            let inlineMatch: PersonMatchPreview? = {
                guard let alert, alert.personID != nil, alert.personRuleID == nil else { return nil }
                return try? store.previewPersonMatch(for: alert.id)
            }()
            let workspaceOptions = shouldReloadMetadata ? try store.workspaces() : cachedWorkspaces
            let workspaceState = (options: workspaceOptions, people: scopedPeople, memberships: membership)
            let snapshot = isPeople ? try store.relationshipNetworkSnapshot(window: relationshipWindow) : nil
            let frequentSenders = isPeople ? try store.frequentUnlinkedSenders(limit: 8) : []
            let countsUnread = mode != .hidden && (!isPeople || visiblePerson != nil)
            let unreadCount = countsUnread ? try store.countUnread(matching: query) : 0
            let inboxFilters = shouldReloadMetadata ? try store.inboxFilters() : cachedRules
            let customHideRules = shouldReloadMetadata ? try store.customHideRules() : cachedCustomRules
            let appleAvatars = (shouldReloadMetadata || isPeople) ? (try? store.appleContactAvatarsByPerson()) ?? [:] : nil
            let contactsStatus = (shouldReloadMetadata || isPeople) ? (try? store.appleContactsSyncStatus()) : nil
            let alertCalendarLinks = try alert.map { try store.calendarLinks(forObservationID: $0.id) } ?? []
            let unreadForYou = try store.collapsedInbox(
                InboxQuery(scope: .inbox(app: nil, saved: false), limit: 100, readFilter: .unread, order: .newestFirst)
            ).map(\.primary)
            let forYouWaiting = ForYouFeedClassifier.countActionable(unreadForYou)
            let contactExtras = (
                allIdentities: allIdentities,
                inlineMatch: inlineMatch,
                badgesByID: badgesByID,
                snapshot: snapshot,
                unreadCount: unreadCount,
                customHideRules: customHideRules,
                frequentSenders: frequentSenders,
                appleAvatars: appleAvatars,
                contactsStatus: contactsStatus,
                alertCalendarLinks: alertCalendarLinks,
                forYouWaiting: forYouWaiting
            )
            return (entries, allPeople, card, identities, timeline, inboxFilters,
                    matches, notes, alert, assignment, workspaceState, contactExtras)
        }, completion: { [weak self] result in
            guard let self, self.generation == request, self.mode == mode, self.query == query,
                  self.selected == selected else { return }
            switch result {
            case .success(let value):
                if shouldReloadMetadata { self.hasLoadedMetadata = true }
                if self.loadedQuery != query { self.loadedQuery = query }
                if self.entries != value.0 { self.entries = value.0 }
                if self.alertCalendarLinks != value.11.alertCalendarLinks { self.alertCalendarLinks = value.11.alertCalendarLinks }
                if self.provenanceBadgesByID != value.11.badgesByID { self.provenanceBadgesByID = value.11.badgesByID }
                if self.scopedUnreadCount != value.11.unreadCount { self.scopedUnreadCount = value.11.unreadCount }
                if self.forYouWaitingCount != value.11.forYouWaiting { self.forYouWaitingCount = value.11.forYouWaiting }
                if self.people != value.1 { self.people = value.1 }
                if self.cardID != value.2 { self.cardID = value.2 }
                if self.identities != value.3 { self.identities = value.3 }
                if self.timeline != value.4 { self.timeline = value.4 }
                if self.rules != value.5 { self.rules = value.5 }
                if self.customRules != value.11.customHideRules { self.customRules = value.11.customHideRules }
                if self.matchRules != value.6 { self.matchRules = value.6 }
                if !self.notes.isEmpty || !value.7.isEmpty { self.notes = value.7 }
                if self.loadedAlert != value.8 { self.loadedAlert = value.8 }
                if self.templateAssignment != value.9 { self.templateAssignment = value.9 }
                if self.workspaces != value.10.options { self.workspaces = value.10.options }
                if self.workspacePeople != value.10.people { self.workspacePeople = value.10.people }
                if self.personWorkspaceIDs != value.10.memberships { self.personWorkspaceIDs = value.10.memberships }
                if let activeTodayWS = self.todayWorkspaceID,
                   !self.workspaces.contains(where: { $0.id == activeTodayWS }) {
                    self.todayWorkspaceID = nil
                    if mode == .today {
                        self.load(query: self.query)
                        return
                    }
                }
                if let activePeopleWS = self.workspaceID,
                   !self.workspaces.contains(where: { $0.id == activePeopleWS }) {
                    self.workspaceID = nil
                    if isPeople {
                        self.load(query: self.query)
                        return
                    }
                }
                if self.allIdentities != value.11.allIdentities { self.allIdentities = value.11.allIdentities }
                if self.inlineMatchPreview != nil || value.11.inlineMatch != nil {
                    self.inlineMatchPreview = value.11.inlineMatch
                }
                if let snapshot = value.11.snapshot {
                    if self.relationshipSnapshot != snapshot { self.relationshipSnapshot = snapshot }
                    if let card = value.2,
                       let node = snapshot.nodes.first(where: { $0.personID == card }) {
                        if self.relationshipCategoryDraft != node.category {
                            self.relationshipCategoryDraft = node.category
                        }
                    } else if value.2 == nil, !self.relationshipCategoryDraft.isEmpty {
                        self.relationshipCategoryDraft = ""
                    }
                }
                if isPeople, self.frequentUnlinkedSenders != value.11.frequentSenders {
                    self.frequentUnlinkedSenders = value.11.frequentSenders
                }
                if let avatars = value.11.appleAvatars, self.appleContactAvatars != avatars {
                    self.appleContactAvatars = avatars
                }
                if let cStatus = value.11.contactsStatus, self.appleContactsSyncStatus != cStatus {
                    self.appleContactsSyncStatus = cStatus
                }
                if isPeople, person != nil, value.2 == nil { self.person = nil }
                if isPeople, self.peopleDisplayMode == .list, self.person == nil,
                   let firstEntry = self.peopleDirectorySections.first?.entries.first {
                    self.person = firstEntry.person.id
                    self.load(query: self.query)
                    return
                }
                if isPeople, query.workspaceID != nil, selected != nil, value.8 == nil { self.selected = nil }
                if keepsOpenDetail, selected != nil, value.8 == nil { self.selected = nil }
                if (!keepsOpenDetail && !self.selectedIDs.isEmpty)
                    || self.selectedIDs.count > 1 {
                    let liveIDs = Set(value.0.map(\.id))
                    let pruned = InboxSelectionState.pruningUnavailable(
                        selection: self.selectedIDs,
                        visibleIDs: liveIDs
                    )
                    if pruned != self.selectedIDs { self.selectedIDs = pruned }
                }
                if !self.checkedIDs.isEmpty {
                    let liveIDs = Set(value.0.map(\.id))
                    let prunedChecked = InboxSelectionState.pruningUnavailable(
                        selection: self.checkedIDs,
                        visibleIDs: liveIDs
                    )
                    if prunedChecked != self.checkedIDs { self.checkedIDs = prunedChecked }
                    if self.checkedIDs.isEmpty { self.lastCheckedAnchorID = nil }
                }
            case .failure(let error): self.error = String(describing: error)
            }
        })
    }

    func toggleAppSection(_ app: String) {
        if mode == .today {
            todayPresentation.toggle(app)
        } else {
            inboxPresentation.toggle(app)
        }
        clearSelectionIfCollapsed()
    }

    func clearSelectionIfCollapsed() {
        guard mode.hasTriageControls || mode == .today else { return }
        let presentation = activePresentation
        let prunedChecked = InboxSelectionState.pruningCollapsed(
            selection: checkedIDs,
            entries: entries,
            presentation: presentation
        )
        if prunedChecked != checkedIDs { checkedIDs = prunedChecked }
        if checkedIDs.isEmpty { lastCheckedAnchorID = nil }
        if let app = alert?.app, !presentation.isExpanded(app) {
            selected = nil
            return
        }
        let pruned = InboxSelectionState.pruningCollapsed(
            selection: selectedIDs,
            entries: entries,
            presentation: presentation
        )
        if pruned != selectedIDs { selectedIDs = pruned }
    }

    func loadMore() { limit = min(1000, limit + 50) }

    func edit(
        _ operation: @escaping (CaptureStore) throws -> Void,
        inSheet: Bool = false,
        inPopover: Bool = false,
        reloadMetadata: Bool = true,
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
                self.load(query: self.query, reloadMetadata: reloadMetadata)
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
        let activeMode = mode
        let activeReadFilter = readFilter
        unreadRetention.retainOpened(
            [alert.id],
            readFilter: activeReadFilter,
            hasTriageControls: activeMode.hasTriageControls
        )
        worker.withStore({ try $0.setReadReturningTransitioned([alert.id], read: true) }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let transitioned):
                if self.mode == activeMode, self.readFilter == activeReadFilter {
                    self.unreadRetention.retainOpened(
                        transitioned,
                        readFilter: self.readFilter,
                        hasTriageControls: self.mode.hasTriageControls
                    )
                }
                self.load(query: self.query, reloadMetadata: false)
                self.onLocalChange?()
            case .failure(let error): self.error = String(describing: error)
            }
        }
    }

    func toggleOpenAlertRead(_ alert: InboxEntry) {
        let targetRead = !alert.isRead
        let activeMode = mode
        let activeReadFilter = readFilter
        if targetRead {
            unreadRetention.retainOpened(
                [alert.id],
                readFilter: activeReadFilter,
                hasTriageControls: activeMode.hasTriageControls
            )
        }
        edit({ try $0.setRead(alert.id, read: targetRead) }, reloadMetadata: false)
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
        guard !ids.isEmpty, !busy else { return }
        busy = true
        error = nil
        let activeReadFilter = readFilter
        worker.withStore({ store in
            try store.setReadReturningTransitioned(ids, read: read)
        }, completion: { [weak self] result in
            guard let self else { return }
            self.busy = false
            switch result {
            case .success(let transitioned):
                if read, !transitioned.isEmpty {
                    if ids.count > 1 {
                        self.unreadRetention.remove(transitioned)
                    }
                    let retainedIDs = self.unreadRetention.activePinnedIDs(
                        readFilter: activeReadFilter,
                        hasTriageControls: self.mode.hasTriageControls
                    )
                    let pruned = InboxSelectionState.pruningAfterMarkingRead(
                        selection: self.selectedIDs,
                        markedReadIDs: transitioned,
                        readFilter: activeReadFilter,
                        retainedIDs: retainedIDs
                    )
                    if pruned != self.selectedIDs { self.selectedIDs = pruned }
                    let prunedChecked = InboxSelectionState.pruningAfterMarkingRead(
                        selection: self.checkedIDs,
                        markedReadIDs: transitioned,
                        readFilter: activeReadFilter,
                        retainedIDs: retainedIDs
                    )
                    if prunedChecked != self.checkedIDs { self.checkedIDs = prunedChecked }
                    if self.checkedIDs.isEmpty { self.lastCheckedAnchorID = nil }
                    if ids.count > 1 || (activeReadFilter == .unread && !retainedIDs.isSuperset(of: transitioned)) {
                        self.lastBulkRead = InboxBulkReadUndo(
                            transitionedIDs: transitioned,
                            displayCount: min(ids.count, transitioned.count),
                            scopeLabel: nil
                        )
                    }
                }
                self.load(query: self.query, reloadMetadata: false)
                self.onLocalChange?()
            case .failure(let error):
                self.error = String(describing: error)
            }
        })
    }

    func toggleRowReadInPlace(_ entry: InboxEntry) {
        guard !busy else { return }
        let targetRead = !entry.isRead
        busy = true
        error = nil
        let activeReadFilter = readFilter
        worker.withStore({ store in
            try store.setReadReturningTransitioned([entry.id], read: targetRead)
        }, completion: { [weak self] result in
            guard let self else { return }
            self.busy = false
            switch result {
            case .success(let transitioned):
                guard !transitioned.isEmpty else {
                    self.load(query: self.query, reloadMetadata: false)
                    return
                }
                if targetRead {
                    let retainedIDs = self.unreadRetention.activePinnedIDs(
                        readFilter: activeReadFilter,
                        hasTriageControls: self.mode.hasTriageControls
                    )
                    let pruned = InboxSelectionState.pruningAfterMarkingRead(
                        selection: self.selectedIDs,
                        markedReadIDs: transitioned,
                        readFilter: activeReadFilter,
                        retainedIDs: retainedIDs
                    )
                    if pruned != self.selectedIDs { self.selectedIDs = pruned }
                    let prunedChecked = InboxSelectionState.pruningAfterMarkingRead(
                        selection: self.checkedIDs,
                        markedReadIDs: transitioned,
                        readFilter: activeReadFilter,
                        retainedIDs: retainedIDs
                    )
                    if prunedChecked != self.checkedIDs { self.checkedIDs = prunedChecked }
                    if self.checkedIDs.isEmpty {
                        self.lastCheckedAnchorID = nil
                    }
                    if !retainedIDs.contains(entry.id) {
                        self.lastBulkRead = InboxBulkReadUndo(
                            transitionedIDs: transitioned,
                            displayCount: 1,
                            scopeLabel: nil
                        )
                    }
                }
                self.load(query: self.query, reloadMetadata: false)
                self.onLocalChange?()
            case .failure(let error):
                self.error = String(describing: error)
            }
        })
    }

    func toggleRowSavedInPlace(_ entry: InboxEntry) {
        edit({ try $0.setSaved(entry.id, saved: !entry.saved) }, reloadMetadata: false)
    }

    func markAllScopedRead() {
        guard supportsScopedMarkAllRead, scopedUnreadCount > 0, !busy else { return }
        busy = true
        error = nil
        let targetQuery = query
        let expectedCount = scopedUnreadCount
        let trimmedSearch = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let scopeLabel: String? = {
            guard trimmedSearch.isEmpty else { return nil }
            switch mode {
            case .inbox, .flagged: return app
            case .saved: return app ?? "Saved"
            case .today: return "Today"
            case .people: return visiblePeople.first(where: { $0.id == person })?.name
            case .hidden, .forYou, .calendar, .notes, .docs, .agents, .privacy: return nil
            }
        }()
        let activeReadFilter = mode.hasTriageControls ? readFilter : .all
        worker.withStore({ store in
            try store.markAllRead(matching: targetQuery)
        }, completion: { [weak self] result in
            guard let self else { return }
            self.busy = false
            switch result {
            case .success(let transitioned):
                guard !transitioned.isEmpty else {
                    self.unreadRetention.clear()
                    self.load(query: self.query)
                    return
                }
                self.unreadRetention.clear()
                let pruned = InboxSelectionState.pruningAfterMarkingRead(
                    selection: self.selectedIDs,
                    markedReadIDs: transitioned,
                    readFilter: activeReadFilter
                )
                if pruned != self.selectedIDs { self.selectedIDs = pruned }
                let prunedChecked = InboxSelectionState.pruningAfterMarkingRead(
                    selection: self.checkedIDs,
                    markedReadIDs: transitioned,
                    readFilter: activeReadFilter
                )
                if prunedChecked != self.checkedIDs { self.checkedIDs = prunedChecked }
                if self.checkedIDs.isEmpty { self.lastCheckedAnchorID = nil }
                if let open = self.loadedAlert, transitioned.contains(open.id), activeReadFilter == .unread {
                    self.loadedAlert = nil
                }
                self.lastBulkRead = InboxBulkReadUndo(
                    transitionedIDs: transitioned,
                    displayCount: min(expectedCount, transitioned.count),
                    scopeLabel: scopeLabel
                )
                self.load(query: self.query)
                self.onLocalChange?()
            case .failure(let error):
                self.error = String(describing: error)
            }
        })
    }

    func markAppSectionRead(_ appName: String) {
        if mode == .today {
            let unreadIDs = visibleEntries.prefix(limit)
                .filter { $0.app == appName && !$0.isRead }
                .map(\.id)
            guard !unreadIDs.isEmpty else { return }
            setRead(unreadIDs, read: true)
            return
        }
        guard mode.hasTriageControls, !busy else { return }
        busy = true
        error = nil
        let sectionScope: InboxQuery.Scope = mode == .flagged
            ? .flagged(app: appName)
            : .inbox(app: appName, saved: false)
        let targetQuery = InboxQuery(
            scope: sectionScope,
            search: search,
            limit: limit + 1,
            readFilter: .unread,
            order: captureOrder
        )
        let activeReadFilter = readFilter
        worker.withStore({ store in
            let count = try store.countUnread(matching: targetQuery)
            let transitioned = try store.markAllRead(matching: targetQuery)
            return (count, transitioned)
        }, completion: { [weak self] result in
            guard let self else { return }
            self.busy = false
            switch result {
            case .success(let value):
                let appRowIDs = self.entries.filter { $0.app == appName }.map(\.id)
                self.unreadRetention.remove(appRowIDs)
                self.unreadRetention.remove(value.1)
                guard !value.1.isEmpty else {
                    self.load(query: self.query)
                    return
                }
                let pruned = InboxSelectionState.pruningAfterMarkingRead(
                    selection: self.selectedIDs,
                    markedReadIDs: value.1,
                    readFilter: activeReadFilter
                )
                if pruned != self.selectedIDs { self.selectedIDs = pruned }
                let prunedChecked = InboxSelectionState.pruningAfterMarkingRead(
                    selection: self.checkedIDs,
                    markedReadIDs: value.1,
                    readFilter: activeReadFilter
                )
                if prunedChecked != self.checkedIDs { self.checkedIDs = prunedChecked }
                if self.checkedIDs.isEmpty { self.lastCheckedAnchorID = nil }
                if let open = self.loadedAlert, value.1.contains(open.id), activeReadFilter == .unread {
                    self.loadedAlert = nil
                }
                self.lastBulkRead = InboxBulkReadUndo(
                    transitionedIDs: value.1,
                    displayCount: max(1, value.0),
                    scopeLabel: appName
                )
                self.load(query: self.query)
                self.onLocalChange?()
            case .failure(let error):
                self.error = String(describing: error)
            }
        })
    }

    func undoLastBulkRead() {
        guard let undo = lastBulkRead, !undo.transitionedIDs.isEmpty, !busy else { return }
        let ids = undo.transitionedIDs
        edit({ store in
            _ = try store.setReadReturningTransitioned(ids, read: false)
        }, then: { [weak self] in
            if self?.lastBulkRead == undo {
                self?.lastBulkRead = nil
            }
        })
    }

    func dismissBulkReadUndo() {
        lastBulkRead = nil
    }

    func toggleSelectedReadState() {
        guard !mode.isLibrary else { return }
        let summary = selectedBulkSummary
        if !summary.isEmpty {
            setRead(summary.ids, read: summary.bulkReadTarget)
        } else if let open = alert {
            setRead([open.id], read: !open.isRead)
        }
    }

    func setFlag(_ ids: [Int64], flagged: Bool) {
        guard !ids.isEmpty else { return }
        edit({ try $0.setFlag(ids, flagged: flagged) }, reloadMetadata: false)
    }

    func setSaved(_ ids: [Int64], saved: Bool) {
        guard !ids.isEmpty else { return }
        edit({ try $0.setSaved(ids, saved: saved) }, reloadMetadata: false)
    }

    func completeFollowUps(_ ids: [Int64]) {
        guard !ids.isEmpty else { return }
        edit({ try $0.complete(ids) }) { [weak self] in
            guard let self else { return }
            if self.mode == .today {
                self.selectedIDs.subtract(ids)
                self.checkedIDs.subtract(ids)
                if self.checkedIDs.isEmpty { self.lastCheckedAnchorID = nil }
            }
        }
    }

    func scheduleFollowUps(_ ids: [Int64], dueAt: Double) {
        guard !ids.isEmpty else { return }
        edit { try $0.schedule(ids, dueAt: dueAt) }
    }

    func snoozeFollowUps(_ ids: [Int64], preset: FollowUpSnoozePreset, now: Date = .now) {
        guard !ids.isEmpty else { return }
        let targetDue = preset.targetDueAt(from: now)
        due = Date(timeIntervalSince1970: targetDue)
        scheduleFollowUps(ids, dueAt: targetDue)
    }

    func scheduleFollowUps(_ ids: [Int64], preset: FollowUpSchedulePreset, now: Date = .now) {
        guard !ids.isEmpty else { return }
        let targetDue = preset.targetDueAt(from: now)
        due = Date(timeIntervalSince1970: targetDue)
        scheduleFollowUps(ids, dueAt: targetDue)
    }

    func hideAlerts(_ ids: [Int64]) {
        guard !ids.isEmpty else { return }
        let action: InboxHide = ids.count == 1 ? .alert(ids[0]) : .alerts(ids)
        edit({ try action.apply(to: $0) }) { [weak self] in
            self?.lastHide = action
            self?.selectedIDs.subtract(ids)
            self?.checkedIDs.subtract(ids)
            if self?.checkedIDs.isEmpty == true { self?.lastCheckedAnchorID = nil }
        }
    }

    func restoreAlerts(_ ids: [Int64]) {
        guard !ids.isEmpty else { return }
        let action: InboxHide = ids.count == 1 ? .alert(ids[0]) : .alerts(ids)
        edit({ try action.remove(from: $0) }) { [weak self] in
            if self?.lastHide == action { self?.lastHide = nil }
            self?.selectedIDs.subtract(ids)
            self?.checkedIDs.subtract(ids)
            if self?.checkedIDs.isEmpty == true { self?.lastCheckedAnchorID = nil }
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

    func mergedQuickPickContactNames() -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in quickPickContactNames + people.map(\.name) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if seen.insert(trimmed.lowercased()).inserted {
                result.append(trimmed)
            }
            if result.count >= 24 { break }
        }
        return result
    }

    func refreshContactsLookupIndex(completion: (() -> Void)? = nil) {
        let auth = MacAppleContactsAdapter.authorizationStatus()
        contactsLookupAuthState = auth.lookupAuthState
        customRuleEditor?.contactsAuthState = auth

        if auth.canReadContacts {
            Task.detached(priority: .utility) { [weak self] in
                let contacts = (try? MacAppleContactsAdapter.fetchLookupContacts()) ?? []
                let names = contacts
                    .map(\.resolvedDisplayName)
                    .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.quickPickContactNames = names
                    if let editor = self.customRuleEditor {
                        editor.quickPickContacts = self.mergedQuickPickContactNames()
                    }
                    self.worker.withStore({
                        try $0.replaceAppleContactsLookupIndex(
                            contacts: contacts,
                            authState: auth.lookupAuthState
                        )
                    }) { [weak self] _ in
                        if let self {
                            self.load(query: self.query, reloadMetadata: false)
                        }
                        completion?()
                    }
                }
            }
        } else {
            worker.withStore({
                try $0.setAppleContactsLookupAuthState(auth.lookupAuthState)
            }) { _ in
                completion?()
            }
        }
    }

    func requestContactsAccessForHideRules() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let next = await MacAppleContactsAdapter.requestAccess()
            self.contactsLookupAuthState = next.lookupAuthState
            self.customRuleEditor?.contactsAuthState = next
            self.refreshContactsLookupIndex { [weak self] in
                guard let self, let editor = self.customRuleEditor else { return }
                self.refreshCustomRulePreview(for: editor)
            }
        }
    }

    func openContactsPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Contacts") {
            NSWorkspace.shared.open(url)
        }
    }

    func openHideRulesManager() {
        hideRulesSearch = ""
        refreshContactsLookupIndex()
        showingHideRulesSheet = true
    }

    func openNewCustomHideRule(prefilledFrom entry: InboxEntry? = nil, knownApps: [String] = []) {
        let quickPicks = mergedQuickPickContactNames()
        let editor = entry.map {
            CustomHideRuleEditorModel(prefilledFrom: $0, availableApps: knownApps, quickPickContacts: quickPicks)
        } ?? CustomHideRuleEditorModel(rule: nil, availableApps: knownApps, quickPickContacts: quickPicks)
        customRuleEditor = editor
        refreshContactsLookupIndex { [weak self, weak editor] in
            guard let self, let editor else { return }
            self.refreshCustomRulePreview(for: editor)
        }
        refreshCustomRulePreview(for: editor)
    }

    func openNewCustomHideRule(prefilledFrom entries: [InboxEntry], knownApps: [String] = []) {
        if entries.count <= 1 {
            openNewCustomHideRule(prefilledFrom: entries.first, knownApps: knownApps)
            return
        }
        let quickPicks = mergedQuickPickContactNames()
        let editor = CustomHideRuleEditorModel(
            prefilledFrom: entries,
            availableApps: knownApps,
            quickPickContacts: quickPicks
        )
        customRuleEditor = editor
        refreshContactsLookupIndex { [weak self, weak editor] in
            guard let self, let editor else { return }
            self.refreshCustomRulePreview(for: editor)
        }
        refreshCustomRulePreview(for: editor)
    }

    func openEditCustomHideRule(_ rule: CustomHideRule, knownApps: [String] = []) {
        let editor = CustomHideRuleEditorModel(
            rule: rule,
            availableApps: knownApps,
            quickPickContacts: mergedQuickPickContactNames()
        )
        customRuleEditor = editor
        refreshContactsLookupIndex { [weak self, weak editor] in
            guard let self, let editor else { return }
            self.refreshCustomRulePreview(for: editor)
        }
        refreshCustomRulePreview(for: editor)
    }

    func refreshCustomRulePreview(for editor: CustomHideRuleEditorModel) {
        let draft = editor.buildRule()
        do {
            try NotificationRuleMatcher.validate(draft)
            editor.validationError = nil
        } catch {
            editor.validationError = error.localizedDescription
            editor.preview = nil
            return
        }
        worker.withStore({ try $0.previewCustomHideRuleDetails(draft, sampleLimit: 3) }) { [weak editor] result in
            guard let editor, editor.buildRule() == draft else { return }
            switch result {
            case .success(let preview):
                editor.preview = preview
                editor.validationError = nil
            case .failure(let err):
                editor.preview = nil
                editor.validationError = err.localizedDescription
            }
        }
    }

    func saveCustomHideRule(from editor: CustomHideRuleEditorModel) {
        let draft = editor.buildRule()
        do {
            try NotificationRuleMatcher.validate(draft)
            editor.validationError = nil
        } catch {
            editor.validationError = error.localizedDescription
            return
        }
        edit({ store in
            try store.saveCustomHideRule(draft)
        }) { [weak self] in
            self?.customRuleEditor = nil
        }
    }

    func setCustomHideRuleEnabled(_ rule: CustomHideRule, enabled: Bool) {
        edit { try $0.setCustomHideRuleEnabled(id: rule.id, enabled: enabled) }
    }

    func removeCustomHideRule(_ rule: CustomHideRule) {
        edit { try $0.removeCustomHideRule(id: rule.id) }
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

    func confirmMatch(_ preview: PersonMatchPreview, includeExisting: Bool, alsoSaveHandle: Bool = false) {
        matchPreview = nil
        edit({ try $0.confirmPersonMatch(preview, includeExisting: includeExisting, alsoSaveHandle: alsoSaveHandle) }) { [weak self] in
            if alsoSaveHandle {
                self?.dismissedHandleBannerAlertIDs.insert(preview.observationID)
            }
        }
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
        worker.withStore({ store -> (createdID: String, workspaces: [WorkspaceRecord]) in
            let createdID = try store.createWorkspace(name: name)
            switch target {
            case .newPersonDraft:
                break
            case .contactPopover(let personID), .personCard(let personID):
                try store.setWorkspaceMembership(person: personID, workspace: createdID, isMember: true)
            }
            let updatedWorkspaces = try store.workspaces()
            return (createdID: createdID, workspaces: updatedWorkspaces)
        }) { [weak self] result in
            guard let self else { return }
            self.busy = false
            switch result {
            case .success(let created):
                self.workspaces = created.workspaces
                switch target {
                case .newPersonDraft:
                    self.newPersonWorkspaceIDs.insert(created.createdID)
                case .contactPopover(let personID), .personCard(let personID):
                    if self.cardID == personID {
                        self.personWorkspaceIDs.insert(created.createdID)
                    }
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
        newPersonMatchMode = .exact
        newPersonHandleCopied = false
        newPersonMatchPreviewCount = nil
        newPersonWorkspaceIDs = []
        newPersonRememberMatch = false
        newPersonLinkingAlertID = nil
        closeContactPopovers()
    }

    var effectiveNewPersonMatchPattern: String {
        let trimmedHandle = newPersonHandle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedHandle.isEmpty {
            return trimmedHandle
        }
        if let alert, newPersonLinkingAlertID == alert.id {
            return alert.title.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    var isNewPersonMatchPatternTooShort: Bool {
        let pattern = effectiveNewPersonMatchPattern
        guard newPersonRememberMatch, !pattern.isEmpty else { return false }
        return pattern.count < newPersonMatchMode.minimumLength
    }

    func copyNewPersonNameToHandle() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        newPersonHandle = trimmed
        newPersonHandleCopied = true
        refreshNewPersonMatchPreviewCount()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in
            self?.newPersonHandleCopied = false
        }
    }

    func updateNewPersonMatchMode(_ mode: PersonMatchMode) {
        newPersonMatchMode = mode
        if mode != .exact,
           newPersonHandle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedName.isEmpty {
                newPersonHandle = trimmedName
            }
        }
        refreshNewPersonMatchPreviewCount()
    }

    func refreshNewPersonMatchPreviewCount() {
        let pattern = effectiveNewPersonMatchPattern
        let platform = newPersonPlatform
        let mode = newPersonMatchMode
        guard newPersonRememberMatch,
              !pattern.isEmpty,
              pattern.count >= mode.minimumLength,
              platform != "Unknown app" else {
            newPersonMatchPreviewCount = nil
            return
        }
        worker.withStore({
            try $0.countUnlinkedAlertsMatchingRule(app: platform, title: pattern, matchMode: mode)
        }) { [weak self] result in
            guard let self else { return }
            guard self.newPersonPlatform == platform,
                  self.newPersonMatchMode == mode,
                  self.effectiveNewPersonMatchPattern == pattern else { return }
            if case .success(let count) = result {
                self.newPersonMatchPreviewCount = count
            }
        }
    }

    func openNewPersonPopover(for alert: InboxEntry?, inPeopleBar: Bool = false) {
        closeContactPopovers()
        newPersonMatchMode = .exact
        newPersonHandleCopied = false
        newPersonMatchPreviewCount = nil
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
                activePeopleWorkspaceID: workspaceID,
                isPeopleMode: mode == .people
            )
            newPersonRememberMatch = false
        }
        openWorkspaceChecklist = .newPersonDraft
        if inPeopleBar {
            showingPeopleNewPersonPopover = true
        } else {
            showingNewPersonPopover = true
        }
        refreshNewPersonMatchPreviewCount()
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
        addHandleCreateMatchRule = false
        addHandleMatchMode = .exact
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
        let matchMode = newPersonMatchMode
        let matchPattern = effectiveNewPersonMatchPattern
        let isPeopleMode = mode == .people
        let matchRule: (app: String, title: String, matchMode: PersonMatchMode)? =
            (remember && !matchPattern.isEmpty && platform != "Unknown app")
            ? (app: platform, title: matchPattern, matchMode: matchMode)
            : nil
        var createdPersonID: String?
        edit({ store in
            createdPersonID = try store.createPerson(
                name: trimmedName,
                linking: linkingID,
                workspaces: workspaces,
                identity: handle.isEmpty ? nil : (platform: platform, identifier: handle),
                rememberMatch: remember && matchRule == nil,
                matchRule: matchRule
            )
        }, inPopover: true) { [weak self] in
            guard let self else { return }
            self.name = ""
            self.newPersonHandle = ""
            self.newPersonMatchMode = .exact
            self.newPersonHandleCopied = false
            self.newPersonMatchPreviewCount = nil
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
        inspectorPane.isDismissed = false
        mode = .people
    }

    var peopleDirectorySections: [PeopleDirectorySection] {
        let nodesByID = Dictionary(
            uniqueKeysWithValues: (relationshipSnapshot?.nodes ?? []).map { ($0.personID, $0) }
        )
        let workspacesByID = Dictionary(
            uniqueKeysWithValues: workspaces.map { ($0.id, $0) }
        )
        return PeopleDirectory.sections(
            people: visiblePeople,
            nodesByPersonID: nodesByID,
            identitiesByPersonID: allIdentities,
            workspacesByID: workspacesByID,
            query: peopleDirectorySearch,
            order: peopleDirectoryOrder,
            filter: peopleDirectoryFilter
        )
    }

    func openAppleContactsSync() {
        appleContactsSyncSheetModel = MacAppleContactsSyncSheetModel(workflowModel: self)
    }

    func loadAppleContactLinks(completion: @escaping ([String: AppleContactLinkRecord]) -> Void) {
        worker.withStore({ store in
            (try? store.appleContactLinks()) ?? [:]
        }, completion: { result in
            if case .success(let links) = result {
                completion(links)
            } else {
                completion([:])
            }
        })
    }

    func applyAppleContactsSync(
        plan: AppleContactsSyncPlan,
        includedAutoLinkIDs: Set<String>,
        nameMatchDecisions: [String: AppleContactMergeDecision],
        includedNewContactIDs: Set<String>,
        originLabel: String,
        completion: @escaping (Result<AppleContactsSyncResult, Error>) -> Void
    ) {
        busy = true
        worker.withStore({ store in
            try store.applyAppleContactsSync(
                plan: plan,
                includedAutoLinkIDs: includedAutoLinkIDs,
                nameMatchDecisions: nameMatchDecisions,
                includedNewContactIDs: includedNewContactIDs,
                originLabel: originLabel
            )
        }, completion: { [weak self] result in
            guard let self else { return }
            self.busy = false
            switch result {
            case .success(let summary):
                self.hasLoadedMetadata = false
                self.onLocalChange?()
                self.load(query: self.query)
                completion(.success(summary))
            case .failure(let error):
                self.error = error.localizedDescription
                completion(.failure(error))
            }
        })
    }

    func disconnectAppleContacts(
        removeUntouched: Bool,
        completion: @escaping (Result<AppleContactsDisconnectResult, Error>) -> Void
    ) {
        busy = true
        worker.withStore({ store in
            try store.disconnectAppleContacts(removeUntouched: removeUntouched)
        }, completion: { [weak self] result in
            guard let self else { return }
            self.busy = false
            switch result {
            case .success(let summary):
                self.hasLoadedMetadata = false
                self.onLocalChange?()
                self.load(query: self.query)
                completion(.success(summary))
            case .failure(let error):
                self.error = error.localizedDescription
                completion(.failure(error))
            }
        })
    }

    func unlinkAppleContact(for personID: String) {
        edit { try $0.unlinkAppleContact(for: personID) }
    }

    func mergePerson(sourceID: String, intoTargetID targetID: String) {
        edit {
            try $0.mergePerson(sourceID: sourceID, intoTargetID: targetID)
        }
        if person == sourceID {
            person = targetID
        }
    }

    func selectPerson(_ id: String?) {
        selected = nil
        person = id
        if id != nil {
            inspectorPane.isDismissed = false
        }
    }

    func togglePinPerson(_ id: String) {
        let existing = relationshipSnapshot?.nodes.first(where: { $0.personID == id })
        let nextPinned = !(existing?.pinned ?? false)
        edit {
            try $0.setRelationshipProfile(
                for: id,
                pinned: nextPinned,
                manualRing: existing?.manualRing,
                category: existing?.category ?? "",
                excludedFromNetwork: existing?.excludedFromNetwork ?? false
            )
        }
    }

    func quickAddFrequentSender(_ sender: FrequentUnlinkedSender) {
        let trimmedTitle = sender.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return }
        let platform = ContactSuggestions.defaultPlatform(for: sender.app)
        let identity: (platform: String, identifier: String)? =
            ContactSuggestions.looksLikeIdentifier(trimmedTitle) ? (platform, trimmedTitle) : nil
        let targetWorkspace = workspaceID
        let query = self.query
        busy = true
        error = nil
        worker.withStore({ store in
            let personID = try store.createPerson(
                name: trimmedTitle,
                linking: sender.sampleObservationID,
                workspace: targetWorkspace,
                identity: identity,
                rememberMatch: true,
                matchRule: (app: platform, title: trimmedTitle, matchMode: .exact)
            )
            return personID
        }, completion: { [weak self] result in
            guard let self else { return }
            self.busy = false
            switch result {
            case .success(let personID):
                self.person = personID
                self.selected = nil
                self.inspectorPane.isDismissed = false
                self.onLocalChange?()
                self.load(query: self.query, reloadMetadata: true)
            case .failure(let error):
                self.error = String(describing: error)
                if self.query != query {
                    self.load(query: self.query)
                }
            }
        })
    }

    func addIdentity(to person: String, collapseAfter: Bool = false, createMatchRule: Bool = false) {
        let platform = identityApp
        let identifier = identifier
        let matchMode = addHandleMatchMode
        let inPopover = showingContactCardPopover
        edit(
            {
                try $0.addIdentity(
                    person: person,
                    platform: platform,
                    identifier: identifier,
                    createMatchRule: createMatchRule,
                    matchMode: matchMode
                )
            },
            inPopover: inPopover
        ) { [weak self] in
            self?.identifier = ""
            self?.addHandleCreateMatchRule = false
            self?.addHandleMatchMode = .exact
            if collapseAfter { self?.showingAddHandleInline = false }
        }
    }

    func saveHandleFromRule(_ rule: PersonMatchRule, personID: String, inPopover: Bool = false) {
        let platform = ContactSuggestions.defaultPlatform(for: rule.app)
        let handle = rule.title.trimmingCharacters(in: .whitespacesAndNewlines)
        edit({ try $0.addIdentity(person: personID, platform: platform, identifier: handle) }, inPopover: inPopover)
    }

    func createRuleFromIdentity(_ identity: PersonIdentity, personID: String, inPopover: Bool = false) {
        edit(
            { try $0.addPersonMatchRule(person: personID, app: identity.platform, title: identity.identifier, includeExisting: false) },
            inPopover: inPopover
        )
    }
}
#endif
