import Foundation
import NotifdexCore
import SQLite3

public struct PeopleDirectorySnapshot: @unchecked Sendable {
    public let people: [PersonRecord]
    public let workspaces: [WorkspaceRecord]
    public let identitiesByPerson: [String: [PersonIdentity]]
    public let workspaceIDsByPerson: [String: Set<String>]
    public let directorySummariesByPerson: [String: PersonDirectorySummary]
    public let frequentUnlinkedSenders: [FrequentUnlinkedSender]
    public let appleContactsSyncStatus: AppleContactsSyncStatus

    public init(
        people: [PersonRecord],
        workspaces: [WorkspaceRecord],
        identitiesByPerson: [String: [PersonIdentity]],
        workspaceIDsByPerson: [String: Set<String>],
        directorySummariesByPerson: [String: PersonDirectorySummary] = [:],
        frequentUnlinkedSenders: [FrequentUnlinkedSender],
        appleContactsSyncStatus: AppleContactsSyncStatus
    ) {
        self.people = people
        self.workspaces = workspaces
        self.identitiesByPerson = identitiesByPerson
        self.workspaceIDsByPerson = workspaceIDsByPerson
        self.directorySummariesByPerson = directorySummariesByPerson
        self.frequentUnlinkedSenders = frequentUnlinkedSenders
        self.appleContactsSyncStatus = appleContactsSyncStatus
    }
}

public struct PersonProfileDetail: @unchecked Sendable {
    public let workspaces: [WorkspaceRecord]
    public let identities: [PersonIdentity]
    public let matchRules: [PersonMatchRule]
    public let notes: [PersonNote]
    public let alerts: [HybridInboxItem]
    public let relationshipProfile: RelationshipProfile
    public let loadErrors: [String]

    public init(
        workspaces: [WorkspaceRecord],
        identities: [PersonIdentity],
        matchRules: [PersonMatchRule],
        notes: [PersonNote],
        alerts: [HybridInboxItem],
        relationshipProfile: RelationshipProfile,
        loadErrors: [String] = []
    ) {
        self.workspaces = workspaces
        self.identities = identities
        self.matchRules = matchRules
        self.notes = notes
        self.alerts = alerts
        self.relationshipProfile = relationshipProfile
        self.loadErrors = loadErrors
    }
}

/// Async domain repository for People directory, workspaces, identities, on-demand Relationship Map,
/// Apple Contacts sync/merge, and `ContactAvatarCache`.
public final class PeopleRepository: @unchecked Sendable {
    private let coordinator: DatabaseCoordinator
    private let changeBus: StoreChangeBus
    public let avatarCache: ContactAvatarCache

    public init(coordinator: DatabaseCoordinator, changeBus: StoreChangeBus) {
        self.coordinator = coordinator
        self.changeBus = changeBus
        let dbPath = coordinator.coreDatabaseURL.path
        self.avatarCache = ContactAvatarCache { personID in
            try await Self.loadAvatarBlob(personID: personID, databasePath: dbPath)
        }
    }

    // MARK: - Queries

    /// Loads directory metadata without running the expensive relationship network graph calculation.
    public func fetchDirectory() async throws -> PeopleDirectorySnapshot {
        try await coordinator.read(domain: .people) { store in
            let people = try store.people(in: nil)
            let workspaces = (try? store.workspaces()) ?? []
            let identitiesByPerson = (try? store.allIdentitiesByPerson()) ?? [:]
            var wsMap: [String: Set<String>] = [:]
            for person in people {
                let ids = (try? store.workspaceIDs(for: person.id)) ?? []
                if !ids.isEmpty {
                    wsMap[person.id] = ids
                }
            }
            let directorySummaries = (try? store.peopleDirectorySummaries()) ?? [:]
            let frequentSenders = (try? store.frequentUnlinkedSenders(limit: 8)) ?? []
            let syncStatus = (try? store.appleContactsSyncStatus()) ?? AppleContactsSyncStatus()
            return PeopleDirectorySnapshot(
                people: people,
                workspaces: workspaces,
                identitiesByPerson: identitiesByPerson,
                workspaceIDsByPerson: wsMap,
                directorySummariesByPerson: directorySummaries,
                frequentUnlinkedSenders: frequentSenders,
                appleContactsSyncStatus: syncStatus
            )
        }
    }

    /// Computes the relationship network snapshot on demand (only when the Map tab or relationship UI requests it).
    public func fetchRelationshipSnapshot(
        window: RelationshipActivityWindow = .thirtyDays,
        includeExcluded: Bool = true
    ) async throws -> RelationshipNetworkSnapshot {
        try await coordinator.read(domain: .people) { store in
            try store.relationshipNetworkSnapshot(window: window, includeExcluded: includeExcluded)
        }
    }

    public func fetchPersonProfile(personID: String) async throws -> PersonProfileDetail {
        try await coordinator.read(domain: .people) { store in
            Self.buildPersonProfile(
                personID: personID,
                workspaces: {
                    let allWorkspaces = try store.workspaces()
                    let memberIDs = try store.workspaceIDs(for: personID)
                    return allWorkspaces.filter { memberIDs.contains($0.id) }
                },
                identities: { try store.identities(for: personID) },
                matchRules: { try store.personMatchRules(for: personID) },
                notes: { try store.personNotes(for: personID) },
                alerts: { try store.collapsedInbox(InboxQuery(scope: .person(personID), limit: 400)) },
                relationshipProfile: { try store.relationshipProfile(for: personID) }
            )
        }
    }

    /// Evaluates each profile section independently so an error in one sub-query does not
    /// silently discard `alerts` or other sections.
    static func buildPersonProfile(
        personID: String,
        workspaces: () throws -> [WorkspaceRecord],
        identities: () throws -> [PersonIdentity],
        matchRules: () throws -> [PersonMatchRule],
        notes: () throws -> [PersonNote],
        alerts: () throws -> [HybridInboxItem],
        relationshipProfile: () throws -> RelationshipProfile
    ) -> PersonProfileDetail {
        var errors: [String] = []

        func load<T>(_ label: String, fallback: T, _ block: () throws -> T) -> T {
            do {
                return try block()
            } catch {
                errors.append("\(label): \(error.localizedDescription)")
                return fallback
            }
        }

        let loadedWorkspaces = load("Workspaces", fallback: [], workspaces)
        let loadedIdentities = load("Handles", fallback: [], identities)
        let loadedMatchRules = load("Match rules", fallback: [], matchRules)
        let loadedNotes = load("Notes", fallback: [], notes)
        let loadedAlerts = load("Linked alerts", fallback: [], alerts)
        let loadedProfile = load("Relationship profile", fallback: RelationshipProfile(personID: personID), relationshipProfile)

        return PersonProfileDetail(
            workspaces: loadedWorkspaces,
            identities: loadedIdentities,
            matchRules: loadedMatchRules,
            notes: loadedNotes,
            alerts: loadedAlerts,
            relationshipProfile: loadedProfile,
            loadErrors: errors
        )
    }

    public func fetchAppleContactLinks() async throws -> [String: AppleContactLinkRecord] {
        try await coordinator.read(domain: .people) { store in
            try store.appleContactLinks()
        }
    }

    /// Reads saved `PersonNote` records for `personID` read-only off-main-actor and returns a bounded summary
    /// for grounding on-device reply drafts (#351).
    public func fetchPersonNotesSummary(personID: String, limit: Int = 5) async throws -> String? {
        let trimmedID = personID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else { return nil }
        let clampedLimit = max(1, min(limit, 20))
        return try await coordinator.read(domain: .people) { store in
            let notes = try store.personNotes(for: trimmedID)
            let formatted = notes.prefix(clampedLimit).compactMap { note -> String? in
                let title = note.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let body = note.body.trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty && !body.isEmpty {
                    return "\(title): \(body)"
                }
                if !body.isEmpty { return body }
                if !title.isEmpty { return title }
                return nil
            }.joined(separator: "\n")
            return formatted.isEmpty ? nil : formatted
        }
    }

    public func fetchAppleContactAvatarData(for personID: String) async throws -> Data? {
        coordinator.recordRead(domain: .people)
        return try await Self.loadAvatarBlob(personID: personID, databasePath: coordinator.coreDatabaseURL.path)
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
    ) async throws -> String {
        let id = try await coordinator.write { store, _ in
            try store.createPerson(
                name: name,
                linking: observationID,
                workspace: workspace,
                workspaces: workspaces,
                identity: identity,
                rememberMatch: rememberMatch,
                matchRule: matchRule
            )
        }
        changeBus.publish([.people, .inbox])
        return id
    }

    public func renamePerson(_ id: String, to newName: String) async throws {
        try await coordinator.write { store, _ in
            try store.renamePerson(id, to: newName)
        }
        changeBus.publish([.people, .inbox])
    }

    public func deletePerson(_ id: String) async throws {
        try await coordinator.write { store, _ in
            try store.deletePerson(id)
        }
        avatarCache.invalidate(personID: id)
        changeBus.publish([.people, .inbox])
    }

    @discardableResult
    public func createWorkspace(name: String) async throws -> String {
        let id = try await coordinator.write { store, _ in
            try store.createWorkspace(name: name)
        }
        changeBus.publish([.people, .followUps])
        return id
    }

    public func setWorkspaceMembership(personID: String, workspaceID: String, isMember: Bool) async throws {
        try await coordinator.write { store, _ in
            try store.setWorkspaceMembership(person: personID, workspace: workspaceID, isMember: isMember)
        }
        changeBus.publish([.people, .followUps])
    }

    public func addIdentity(
        personID: String,
        platform: String,
        identifier: String,
        createMatchRule: Bool = false,
        includeExisting: Bool = true
    ) async throws {
        try await coordinator.write { store, _ in
            try store.addIdentity(
                person: personID,
                platform: platform,
                identifier: identifier,
                createMatchRule: createMatchRule,
                includeExisting: includeExisting
            )
        }
        changeBus.publish([.people, .inbox])
    }

    public func removeIdentity(_ identityID: String, personID: String) async throws {
        try await coordinator.write { store, _ in
            try store.removeIdentity(identityID, person: personID)
        }
        changeBus.publish([.people])
    }

    public func addPersonMatchRule(
        personID: String,
        app: String,
        title: String,
        includeExisting: Bool = true
    ) async throws {
        try await coordinator.write { store, _ in
            try store.addPersonMatchRule(
                person: personID,
                app: app,
                title: title,
                includeExisting: includeExisting
            )
        }
        changeBus.publish([.people, .inbox])
    }

    public func removePersonMatchRule(_ ruleID: String) async throws {
        try await coordinator.write { store, _ in
            try store.removePersonMatchRule(ruleID)
        }
        changeBus.publish([.people])
    }

    public func setRelationshipProfile(
        for personID: String,
        pinned: Bool,
        manualRing: RelationshipRing?,
        category: String,
        excludedFromNetwork: Bool
    ) async throws {
        try await coordinator.write { store, _ in
            try store.setRelationshipProfile(
                for: personID,
                pinned: pinned,
                manualRing: manualRing,
                category: category,
                excludedFromNetwork: excludedFromNetwork
            )
        }
        changeBus.publish([.people])
    }

    public func addPersonNote(personID: String, title: String, body: String) async throws {
        try await coordinator.write { store, _ in
            _ = try store.addPersonNote(person: personID, title: title, body: body, at: Date().timeIntervalSince1970)
        }
        changeBus.publish([.people])
    }

    public func deletePersonNote(_ id: String, personID: String) async throws {
        try await coordinator.write { store, _ in
            try store.deletePersonNote(id, person: personID)
        }
        changeBus.publish([.people])
    }

    // MARK: - Apple Contacts Sync & Merge

    @discardableResult
    public func applyAppleContactsSync(
        plan: AppleContactsSyncPlan,
        includedAutoLinkIDs: Set<String>,
        nameMatchDecisions: [String: AppleContactMergeDecision],
        includedNewContactIDs: Set<String>,
        originLabel: String = "iPhone"
    ) async throws -> AppleContactsSyncResult {
        let result = try await coordinator.write { store, _ in
            try store.applyAppleContactsSync(
                plan: plan,
                includedAutoLinkIDs: includedAutoLinkIDs,
                nameMatchDecisions: nameMatchDecisions,
                includedNewContactIDs: includedNewContactIDs,
                originLabel: originLabel
            )
        }
        avatarCache.invalidateAll()
        changeBus.publish([.people, .inbox])
        return result
    }

    public func unlinkAppleContact(for personID: String) async throws {
        try await coordinator.write { store, _ in
            try store.unlinkAppleContact(for: personID)
        }
        avatarCache.invalidate(personID: personID)
        changeBus.publish([.people])
    }

    @discardableResult
    public func disconnectAppleContacts(removeUntouched: Bool) async throws -> AppleContactsDisconnectResult {
        let result = try await coordinator.write { store, _ in
            try store.disconnectAppleContacts(removeUntouched: removeUntouched)
        }
        avatarCache.invalidateAll()
        changeBus.publish([.people, .inbox])
        return result
    }

    public func mergePerson(sourceID: String, intoTargetID targetID: String) async throws {
        try await coordinator.write { store, _ in
            try store.mergePerson(sourceID: sourceID, intoTargetID: targetID)
        }
        avatarCache.invalidate(personID: sourceID)
        avatarCache.invalidate(personID: targetID)
        changeBus.publish([.people, .inbox])
    }

    // MARK: - Single-Person Avatar BLOB Read (Off-Main-Thread, Read-Only WAL)

    private static func loadAvatarBlob(personID: String, databasePath: String) async throws -> Data? {
        await Task.detached(priority: .utility) { () -> Data? in
            var db: OpaquePointer?
            guard sqlite3_open_v2(databasePath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
                  let handle = db else {
                if let db { sqlite3_close(db) }
                return nil
            }
            defer { sqlite3_close(handle) }
            sqlite3_busy_timeout(handle, 2000)

            var statement: OpaquePointer?
            let sql = """
                SELECT avatar_data
                FROM apple_contact_links
                WHERE person_id = ?1 AND avatar_data IS NOT NULL AND length(avatar_data) > 0
                LIMIT 1
                """
            guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK,
                  let stmt = statement else {
                return nil
            }
            defer { sqlite3_finalize(stmt) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(stmt, 1, personID, -1, transient)

            if sqlite3_step(stmt) == SQLITE_ROW, let blobPtr = sqlite3_column_blob(stmt, 0) {
                let count = Int(sqlite3_column_bytes(stmt, 0))
                if count > 0 {
                    return Data(bytes: blobPtr, count: count)
                }
            }
            return nil
        }.value
    }
}
