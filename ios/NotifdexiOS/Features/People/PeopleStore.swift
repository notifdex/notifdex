import Foundation
import Observation
import enum NotifdexCore.AppleContactMergeDecision
import struct NotifdexCore.AppleContactLinkRecord
import struct NotifdexCore.AppleContactsDisconnectResult
import struct NotifdexCore.AppleContactsSyncPlan
import struct NotifdexCore.AppleContactsSyncResult
import struct NotifdexCore.AppleContactsSyncStatus
import enum NotifdexCore.ContactSuggestions
import struct NotifdexCore.FrequentUnlinkedSender
import enum NotifdexCore.PeopleDirectory
import enum NotifdexCore.PeopleDirectoryFilter
import enum NotifdexCore.PeopleDirectoryOrder
import struct NotifdexCore.PeopleDirectorySection
import struct NotifdexCore.PersonDirectorySummary
import struct NotifdexCore.PersonIdentity
import enum NotifdexCore.PersonMatchMode
import struct NotifdexCore.PersonRecord
import enum NotifdexCore.RelationshipActivityWindow
import struct NotifdexCore.RelationshipNetworkSnapshot
import struct NotifdexCore.RelationshipNode
import enum NotifdexCore.RelationshipRing
import struct NotifdexCore.WorkspaceRecord

/// `@Observable` feature store for the People tab, directory, profile, Relationship Map,
/// and Apple Contacts sync/merge.
///
/// Key invariants:
/// - Backed by async `PeopleRepository`, `ContactAvatarCache`, and `StoreChangeBus`.
/// - `relationshipSnapshot` is strictly **lazy**: never computed on directory load or app launch;
///   only computed when People Map (or explicit relationship UI) requests it.
/// - Subscribes to `StoreChangeBus` for `.people` events, marking `needsReload = true` and
///   only hitting SQLite immediately when `isActive == true`.
@MainActor
@Observable
public final class PeopleStore {
    public var people: [PersonRecord] = []
    public var workspaces: [WorkspaceRecord] = []
    public var identitiesByPerson: [String: [PersonIdentity]] = [:]
    public var workspaceIDsByPerson: [String: Set<String>] = [:]
    public var directorySummariesByPerson: [String: PersonDirectorySummary] = [:]
    public var frequentUnlinkedSenders: [FrequentUnlinkedSender] = []
    public var appleContactsSyncStatus: AppleContactsSyncStatus = AppleContactsSyncStatus()

    public var directoryOrder: PeopleDirectoryOrder {
        didSet {
            if directoryOrder != oldValue, let defaults {
                directoryOrder.save(to: defaults)
            }
        }
    }
    public var directoryFilter: PeopleDirectoryFilter = .all
    public var searchText: String = ""
    public var selectedWorkspaceID: String? = nil
    var displayMode: IOSPeopleDisplayMode = .list

    public var mapActivityWindow: RelationshipActivityWindow = .thirtyDays {
        didSet {
            if mapActivityWindow != oldValue {
                needsRelationshipReload = true
                if isActive && (displayMode == .map || relationshipSnapshot != nil) {
                    scheduleRelationshipReload()
                }
            }
        }
    }
    var mapActivityFilter: IOSPeopleMapActivityFilter = .all
    public var mapCategoryFilter: String? = nil

    /// Lazily populated only when People Map is opened or `loadRelationshipSnapshotIfNeeded()` is called.
    public private(set) var relationshipSnapshot: RelationshipNetworkSnapshot? = nil
    public private(set) var isLoadingDirectory: Bool = false
    public private(set) var hasCompletedInitialLoad: Bool = false
    public private(set) var isLoadingRelationshipSnapshot: Bool = false
    public private(set) var relationshipSnapshotLoadCount: Int = 0

    public var isActive: Bool = false {
        didSet {
            guard isActive && !oldValue && !isActivating else { return }
            if (needsReload || !hasCompletedInitialLoad) && !isLoadingDirectory {
                scheduleDirectoryReload()
            }
            if displayMode == .map && (relationshipSnapshot == nil || needsRelationshipReload) && !isLoadingRelationshipSnapshot {
                scheduleRelationshipReload()
            }
        }
    }
    public private(set) var needsReload: Bool = true
    public private(set) var needsRelationshipReload: Bool = true

    public private(set) var avatarCacheRevision: Int = 0
    public private(set) var profileRevision: Int = 0
    public var isSyncPaired: Bool
    public var observedApps: [String]
    public var errorMessage: String? = nil
    public var toastMessage: String? = nil

    public let repository: PeopleRepository
    public let changeBus: StoreChangeBus
    public var avatarCache: ContactAvatarCache { repository.avatarCache }

    private let defaults: UserDefaults?
    private let onToast: (@MainActor (String) -> Void)?
    private let onLocalMutation: (@MainActor () -> Void)?

    @ObservationIgnored private var busTask: Task<Void, Never>?
    @ObservationIgnored private var directoryReloadTask: Task<Void, Never>?
    @ObservationIgnored private var relationshipReloadTask: Task<Void, Never>?
    @ObservationIgnored private var directoryGeneration: UInt64 = 0
    @ObservationIgnored private var relationshipGeneration: UInt64 = 0
    @ObservationIgnored private var isActivating: Bool = false
    @ObservationIgnored private var isApplyingLocalMutation: Bool = false

    public init(
        repository: PeopleRepository,
        changeBus: StoreChangeBus,
        defaults: UserDefaults? = .standard,
        isSyncPaired: Bool = false,
        observedApps: [String] = [],
        onToast: (@MainActor (String) -> Void)? = nil,
        onLocalMutation: (@MainActor () -> Void)? = nil
    ) {
        self.repository = repository
        self.changeBus = changeBus
        self.defaults = defaults
        self.isSyncPaired = isSyncPaired
        self.observedApps = observedApps
        self.onToast = onToast
        self.onLocalMutation = onLocalMutation
        self.directoryOrder = defaults.map { PeopleDirectoryOrder.load(from: $0) } ?? .alphabetical
        startObservingChangeBus()
    }

    public convenience init(
        service: CaptureService,
        defaults: UserDefaults? = .standard,
        isSyncPaired: Bool = false,
        observedApps: [String] = [],
        onToast: (@MainActor (String) -> Void)? = nil,
        onLocalMutation: (@MainActor () -> Void)? = nil
    ) {
        self.init(
            repository: service.peopleRepository,
            changeBus: service.changeBus,
            defaults: defaults,
            isSyncPaired: isSyncPaired,
            observedApps: observedApps,
            onToast: onToast,
            onLocalMutation: onLocalMutation
        )
    }

    deinit {
        busTask?.cancel()
        directoryReloadTask?.cancel()
        relationshipReloadTask?.cancel()
    }

    // MARK: - StoreChangeBus Subscription

    private func startObservingChangeBus() {
        let stream = changeBus.events(matching: [.people])
        busTask = Task { @MainActor [weak self] in
            for await _ in stream {
                guard let self, !Task.isCancelled else { break }
                self.handlePeopleDomainInvalidation()
            }
        }
    }

    private func handlePeopleDomainInvalidation() {
        needsReload = true
        needsRelationshipReload = true
        profileRevision &+= 1
        guard isActive, !isApplyingLocalMutation else { return }
        scheduleDirectoryReload()
        if displayMode == .map {
            scheduleRelationshipReload()
        }
    }

    // MARK: - Lifecycle & Loading

    public func activate() async {
        isActivating = true
        isActive = true
        isActivating = false
        if needsReload || !hasCompletedInitialLoad {
            if let existing = directoryReloadTask, isLoadingDirectory {
                await existing.value
            } else {
                await loadDirectory()
            }
        }
        if displayMode == .map && (relationshipSnapshot == nil || needsRelationshipReload) {
            await loadRelationshipSnapshotIfNeeded()
        }
    }

    public func deactivate() {
        isActive = false
    }

    public func setActive(_ active: Bool) {
        if active {
            isActivating = true
            isActive = true
            isActivating = false
            if (needsReload || !hasCompletedInitialLoad) && !isLoadingDirectory {
                scheduleDirectoryReload()
            }
            if displayMode == .map && (relationshipSnapshot == nil || needsRelationshipReload) && !isLoadingRelationshipSnapshot {
                scheduleRelationshipReload()
            }
        } else {
            deactivate()
        }
    }

    public func markNeedsReload() {
        needsReload = true
        needsRelationshipReload = true
        profileRevision &+= 1
    }

    public func reloadIfNeeded() {
        guard isActive else { return }
        if (needsReload || !hasCompletedInitialLoad) && !isLoadingDirectory {
            scheduleDirectoryReload()
        }
        if displayMode == .map && (relationshipSnapshot == nil || needsRelationshipReload) && !isLoadingRelationshipSnapshot {
            scheduleRelationshipReload()
        }
    }

    public func reload() async {
        await loadDirectory()
    }

    /// Loads directory metadata via a store-owned task so SwiftUI view/sheet `.task` cancellations
    /// never abort or discard an in-flight reload.
    public func loadDirectory() async {
        scheduleDirectoryReload()
        if let task = directoryReloadTask {
            await task.value
        }
    }

    /// Lazily loads the relationship network snapshot only if not yet loaded or marked stale.
    public func loadRelationshipSnapshotIfNeeded() async {
        guard relationshipSnapshot == nil || needsRelationshipReload else { return }
        await reloadRelationshipSnapshot()
    }

    /// Recomputes the relationship network snapshot on demand for `mapActivityWindow`.
    public func reloadRelationshipSnapshot() async {
        relationshipGeneration &+= 1
        let generation = relationshipGeneration
        let window = mapActivityWindow
        isLoadingRelationshipSnapshot = true
        do {
            let snapshot = try await repository.fetchRelationshipSnapshot(window: window, includeExcluded: true)
            guard !Task.isCancelled, generation == relationshipGeneration else { return }
            relationshipSnapshot = snapshot
            relationshipSnapshotLoadCount += 1
            needsRelationshipReload = false
            isLoadingRelationshipSnapshot = false
        } catch {
            guard generation == relationshipGeneration else { return }
            isLoadingRelationshipSnapshot = false
            errorMessage = error.localizedDescription
        }
    }

    public func fetchPersonProfile(personID: String) async throws -> PersonProfileDetail {
        try await repository.fetchPersonProfile(personID: personID)
    }

    public func fetchAppleContactLinks() async -> [String: AppleContactLinkRecord] {
        (try? await repository.fetchAppleContactLinks()) ?? [:]
    }

    private func scheduleDirectoryReload() {
        directoryReloadTask?.cancel()
        directoryGeneration &+= 1
        let generation = directoryGeneration
        isLoadingDirectory = true
        if !hasCompletedInitialLoad {
            errorMessage = nil
        }
        directoryReloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if generation == self.directoryGeneration {
                    self.isLoadingDirectory = false
                }
            }
            do {
                let snapshot = try await self.repository.fetchDirectory()
                guard !Task.isCancelled, generation == self.directoryGeneration else { return }
                self.applyDirectorySnapshot(snapshot)
                self.needsReload = false
                self.hasCompletedInitialLoad = true
                self.errorMessage = nil
            } catch {
                guard !Task.isCancelled, generation == self.directoryGeneration else { return }
                self.errorMessage = error.localizedDescription
            }
        }
    }

    private func scheduleRelationshipReload() {
        relationshipReloadTask?.cancel()
        relationshipReloadTask = Task { @MainActor [weak self] in
            await self?.reloadRelationshipSnapshot()
        }
    }

    private func applyDirectorySnapshot(_ snapshot: PeopleDirectorySnapshot) {
        people = snapshot.people
        workspaces = snapshot.workspaces
        identitiesByPerson = snapshot.identitiesByPerson
        workspaceIDsByPerson = snapshot.workspaceIDsByPerson
        directorySummariesByPerson = snapshot.directorySummariesByPerson
        frequentUnlinkedSenders = snapshot.frequentUnlinkedSenders
        appleContactsSyncStatus = snapshot.appleContactsSyncStatus
        if let selected = selectedWorkspaceID,
           !snapshot.workspaces.contains(where: { $0.id == selected }) {
            selectedWorkspaceID = nil
        }
        profileRevision &+= 1
    }

    // MARK: - Derived Projections

    public var activeWorkspace: WorkspaceRecord? {
        guard let selectedWorkspaceID else { return nil }
        return workspaces.first(where: { $0.id == selectedWorkspaceID })
    }

    public func workspaceMemberCount(_ workspaceID: String) -> Int {
        people.reduce(into: 0) { count, person in
            if workspaceIDsByPerson[person.id]?.contains(workspaceID) == true {
                count += 1
            }
        }
    }

    public var availableChannelPlatforms: [String] {
        ContactSuggestions.availablePlatforms(
            configuredApps: [],
            observedApps: observedApps
        )
    }

    public var peopleDirectorySections: [PeopleDirectorySection] {
        let workspaceScoped: [PersonRecord]
        if let selectedWorkspaceID {
            workspaceScoped = people.filter { workspaceIDsByPerson[$0.id]?.contains(selectedWorkspaceID) == true }
        } else {
            workspaceScoped = people
        }
        let workspacesByID = Dictionary(
            uniqueKeysWithValues: workspaces.map { ($0.id, $0) }
        )
        return PeopleDirectory.sections(
            people: workspaceScoped,
            summariesByPersonID: directorySummariesByPerson,
            workspaceIDsByPersonID: workspaceIDsByPerson,
            identitiesByPersonID: identitiesByPerson,
            workspacesByID: workspacesByID,
            query: searchText,
            order: directoryOrder,
            filter: directoryFilter
        )
    }

    public var filteredMapNodes: [RelationshipNode] {
        guard let snapshot = relationshipSnapshot else { return [] }
        return Self.filterMapNodes(
            snapshot.nodes,
            workspaceID: selectedWorkspaceID,
            activityFilter: mapActivityFilter,
            categoryFilter: mapCategoryFilter,
            query: searchText
        )
    }

    public func relationshipNode(for personID: String) -> RelationshipNode? {
        relationshipSnapshot?.nodes.first(where: { $0.personID == personID })
    }

    static func filterPeople(
        _ people: [PersonRecord],
        workspaceID: String? = nil,
        workspaceIDsByPerson: [String: Set<String>] = [:],
        query: String
    ) -> [PersonRecord] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return people.filter { person in
            if let workspaceID {
                guard workspaceIDsByPerson[person.id]?.contains(workspaceID) == true else {
                    return false
                }
            }
            guard !trimmed.isEmpty else { return true }
            return person.name.localizedCaseInsensitiveContains(trimmed)
        }
    }

    static func filterMapNodes(
        _ nodes: [RelationshipNode],
        workspaceID: String?,
        activityFilter: IOSPeopleMapActivityFilter,
        categoryFilter: String?,
        query: String
    ) -> [RelationshipNode] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return nodes.filter { node in
            if node.excludedFromNetwork { return false }
            if let workspaceID, !node.workspaceIDs.contains(workspaceID) { return false }
            if let categoryFilter, node.category.caseInsensitiveCompare(categoryFilter) != .orderedSame {
                return false
            }
            switch activityFilter {
            case .all:
                break
            case .active:
                if node.interactionCount == 0 && !node.isManualPlacement { return false }
            case .goneQuiet:
                if !node.isGoneQuiet { return false }
            case .pinned:
                if !node.pinned { return false }
            case .needsFollowUp:
                if node.openFollowUpCount == 0 { return false }
            }
            if !search.isEmpty {
                let matchesName = node.displayName.lowercased().contains(search)
                let matchesCategory = node.category.lowercased().contains(search)
                let matchesApp = node.appCounts.keys.contains { $0.lowercased().contains(search) }
                if !matchesName && !matchesCategory && !matchesApp { return false }
            }
            return true
        }
    }

    // MARK: - People & Workspace Mutations

    @discardableResult
    public func createPerson(
        name: String,
        linking observationID: Int64? = nil,
        workspace: String? = nil,
        workspaces: Set<String> = [],
        identity: (platform: String, identifier: String)? = nil,
        rememberMatch: Bool = false,
        matchRule: (app: String, title: String, matchMode: PersonMatchMode)? = nil
    ) async -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        do {
            let id = try await withLocalMutation {
                try await repository.createPerson(
                    name: trimmed,
                    linking: observationID,
                    workspace: workspace,
                    workspaces: workspaces,
                    identity: identity,
                    rememberMatch: rememberMatch,
                    matchRule: matchRule
                )
            }
            await finishMutation(toast: "Added \(trimmed)")
            return id
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    public func quickAddFrequentSender(_ sender: FrequentUnlinkedSender) async -> String? {
        let trimmedTitle = sender.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return nil }
        let platform = ContactSuggestions.defaultPlatform(for: sender.app)
        let identity: (platform: String, identifier: String)? =
            ContactSuggestions.looksLikeIdentifier(trimmedTitle) ? (platform, trimmedTitle) : nil
        return await createPerson(
            name: trimmedTitle,
            linking: sender.sampleObservationID,
            workspace: selectedWorkspaceID,
            identity: identity,
            rememberMatch: true,
            matchRule: (app: platform, title: trimmedTitle, matchMode: .exact)
        )
    }

    public func renamePerson(_ id: String, to newName: String) async {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try await withLocalMutation {
                try await repository.renamePerson(id, to: trimmed)
            }
            await finishMutation(toast: "Renamed to \(trimmed)")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func deletePerson(_ person: PersonRecord) async {
        do {
            try await withLocalMutation {
                try await repository.deletePerson(person.id)
            }
            avatarCacheRevision &+= 1
            await finishMutation(toast: "Deleted \(person.name)")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @discardableResult
    public func createWorkspace(name: String) async -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        do {
            let id = try await withLocalMutation {
                try await repository.createWorkspace(name: trimmed)
            }
            await finishMutation(toast: "Created workspace \(trimmed)")
            return id
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    public func setWorkspaceMembership(personID: String, workspaceID: String, isMember: Bool) async {
        do {
            try await withLocalMutation {
                try await repository.setWorkspaceMembership(personID: personID, workspaceID: workspaceID, isMember: isMember)
            }
            await finishMutation()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func addIdentity(
        personID: String,
        platform: String,
        identifier: String,
        createMatchRule: Bool = false,
        includeExisting: Bool = true
    ) async {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try await withLocalMutation {
                try await repository.addIdentity(
                    personID: personID,
                    platform: platform,
                    identifier: trimmed,
                    createMatchRule: createMatchRule,
                    includeExisting: includeExisting
                )
            }
            await finishMutation()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func removeIdentity(_ identityID: String, personID: String) async {
        do {
            try await withLocalMutation {
                try await repository.removeIdentity(identityID, personID: personID)
            }
            await finishMutation()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func addPersonMatchRule(
        personID: String,
        app: String,
        title: String,
        includeExisting: Bool = true
    ) async {
        do {
            try await withLocalMutation {
                try await repository.addPersonMatchRule(
                    personID: personID,
                    app: app,
                    title: title,
                    includeExisting: includeExisting
                )
            }
            await finishMutation()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func removePersonMatchRule(_ ruleID: String) async {
        do {
            try await withLocalMutation {
                try await repository.removePersonMatchRule(ruleID)
            }
            await finishMutation()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func setRelationshipProfile(
        for personID: String,
        pinned: Bool,
        manualRing: RelationshipRing?,
        category: String,
        excludedFromNetwork: Bool
    ) async {
        do {
            try await withLocalMutation {
                try await repository.setRelationshipProfile(
                    for: personID,
                    pinned: pinned,
                    manualRing: manualRing,
                    category: category,
                    excludedFromNetwork: excludedFromNetwork
                )
            }
            await finishMutation()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func togglePinPerson(_ personID: String) async {
        let summary = directorySummariesByPerson[personID]
        let node = relationshipNode(for: personID)
        let currentPinned = summary?.pinned ?? node?.pinned ?? false
        let currentManualRing = summary?.manualRing ?? node?.manualRing
        let currentCategory = summary?.category ?? node?.category ?? ""
        let currentExcluded = summary?.excludedFromNetwork ?? node?.excludedFromNetwork ?? false
        await setRelationshipProfile(
            for: personID,
            pinned: !currentPinned,
            manualRing: currentManualRing,
            category: currentCategory,
            excludedFromNetwork: currentExcluded
        )
    }

    public func addPersonNote(personID: String, title: String, body: String) async {
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBody.isEmpty else { return }
        do {
            try await withLocalMutation {
                try await repository.addPersonNote(personID: personID, title: title, body: trimmedBody)
            }
            await finishMutation()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func deletePersonNote(_ id: String, personID: String) async {
        do {
            try await withLocalMutation {
                try await repository.deletePersonNote(id, personID: personID)
            }
            await finishMutation()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Apple Contacts Sync & Merge

    @discardableResult
    public func applyAppleContactsSync(
        plan: AppleContactsSyncPlan,
        includedAutoLinkIDs: Set<String>,
        nameMatchDecisions: [String: AppleContactMergeDecision],
        includedNewContactIDs: Set<String>,
        originLabel: String = "iPhone"
    ) async -> AppleContactsSyncResult? {
        do {
            let result = try await withLocalMutation {
                try await repository.applyAppleContactsSync(
                    plan: plan,
                    includedAutoLinkIDs: includedAutoLinkIDs,
                    nameMatchDecisions: nameMatchDecisions,
                    includedNewContactIDs: includedNewContactIDs,
                    originLabel: originLabel
                )
            }
            avatarCacheRevision &+= 1
            let total = result.createdCount + result.updatedCount + result.mergedCount
            await finishMutation(toast: total == 1 ? "Synced 1 contact" : "Synced \(total) contacts")
            return result
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    public func unlinkAppleContact(for personID: String) async {
        do {
            try await withLocalMutation {
                try await repository.unlinkAppleContact(for: personID)
            }
            avatarCacheRevision &+= 1
            await finishMutation(toast: "Unlinked from Apple Contacts")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @discardableResult
    public func disconnectAppleContacts(removeUntouched: Bool) async -> AppleContactsDisconnectResult? {
        do {
            let result = try await withLocalMutation {
                try await repository.disconnectAppleContacts(removeUntouched: removeUntouched)
            }
            avatarCacheRevision &+= 1
            let msg = (removeUntouched && result.removedUntouchedCount > 0)
                ? "Disconnected · Removed \(result.removedUntouchedCount) untouched"
                : "Disconnected Apple Contacts"
            await finishMutation(toast: msg)
            return result
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    public func mergePerson(sourceID: String, intoTargetID targetID: String) async {
        do {
            try await withLocalMutation {
                try await repository.mergePerson(sourceID: sourceID, intoTargetID: targetID)
            }
            avatarCacheRevision &+= 1
            await finishMutation(toast: "Merged contacts")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func withLocalMutation<T>(_ work: () async throws -> T) async throws -> T {
        isApplyingLocalMutation = true
        defer { isApplyingLocalMutation = false }
        return try await work()
    }

    private func finishMutation(toast: String? = nil) async {
        isApplyingLocalMutation = true
        defer { isApplyingLocalMutation = false }
        if let toast {
            toastMessage = toast
            onToast?(toast)
        }
        needsReload = true
        needsRelationshipReload = true
        profileRevision &+= 1
        directoryReloadTask?.cancel()
        await loadDirectory()
        if displayMode == .map {
            relationshipReloadTask?.cancel()
            await reloadRelationshipSnapshot()
        }
        onLocalMutation?()
    }
}
