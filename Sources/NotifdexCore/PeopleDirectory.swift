import Foundation

/// Filter mode for the People contact-book directory.
public enum PeopleDirectoryFilter: String, CaseIterable, Identifiable, Codable, Sendable {
    case all
    case active
    case appleContacts

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: "All"
        case .active: "Active"
        case .appleContacts: "Apple Contacts"
        }
    }
}

/// Ordering mode for the People contact-book directory.
public enum PeopleDirectoryOrder: String, CaseIterable, Identifiable, Codable, Sendable {
    case alphabetical
    case recentActivity

    public static let defaultsKey = "notifdex.people.directoryOrder"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .alphabetical: "A–Z"
        case .recentActivity: "Recent activity"
        }
    }

    public var symbol: String {
        switch self {
        case .alphabetical: "textformat.abc"
        case .recentActivity: "clock"
        }
    }

    public static func load(from defaults: UserDefaults = .standard) -> PeopleDirectoryOrder {
        guard let raw = defaults.string(forKey: defaultsKey),
              let parsed = PeopleDirectoryOrder(rawValue: raw) else {
            return .alphabetical
        }
        return parsed
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }
}

/// Scannable contact-book row projection combining a person record with relationship activity,
/// workspaces, and saved handles.
public struct PeopleDirectoryEntry: Identifiable, Equatable {
    public var id: String { person.id }
    public let person: PersonRecord
    public let initials: String
    public let pinned: Bool
    public let category: String
    public let workspaceNames: [String]
    public let interactionCount: Int
    public let lastInteractionAt: Double?
    public let topApp: String?
    public let handlesCount: Int
    public let primaryHandle: String?

    public init(
        person: PersonRecord,
        initials: String,
        pinned: Bool,
        category: String,
        workspaceNames: [String],
        interactionCount: Int,
        lastInteractionAt: Double?,
        topApp: String?,
        handlesCount: Int,
        primaryHandle: String?
    ) {
        self.person = person
        self.initials = initials
        self.pinned = pinned
        self.category = category
        self.workspaceNames = workspaceNames
        self.interactionCount = interactionCount
        self.lastInteractionAt = lastInteractionAt
        self.topApp = topApp
        self.handlesCount = handlesCount
        self.primaryHandle = primaryHandle
    }
}

/// Section of contacts inside the People contact-book directory.
public struct PeopleDirectorySection: Identifiable, Equatable {
    public let id: String
    public let title: String
    public let isPinnedSection: Bool
    public let entries: [PeopleDirectoryEntry]

    public init(
        id: String,
        title: String,
        isPinnedSection: Bool,
        entries: [PeopleDirectoryEntry]
    ) {
        self.id = id
        self.title = title
        self.isPinnedSection = isPinnedSection
        self.entries = entries
    }
}

/// Read-only suggestion for an unlinked sender who appears frequently in captured notifications.
/// Never auto-creates or auto-merges people; callers require explicit user action.
public struct FrequentUnlinkedSender: Identifiable, Equatable, Sendable {
    public var id: String { "\(app.lowercased())\u{001F}\(title.lowercased())" }
    public let title: String
    public let app: String
    public let alertCount: Int
    public let lastCapturedAt: Double
    public let sampleObservationID: Int64

    public init(
        title: String,
        app: String,
        alertCount: Int,
        lastCapturedAt: Double,
        sampleObservationID: Int64
    ) {
        self.title = title
        self.app = app
        self.alertCount = alertCount
        self.lastCapturedAt = lastCapturedAt
        self.sampleObservationID = sampleObservationID
    }
}

/// Lightweight per-person summary for the People contact-book directory (List mode).
/// Captures persisted relationship settings and aggregated linked-alert activity without
/// computing the full Relationship Map network snapshot.
public struct PersonDirectorySummary: Equatable, Sendable {
    public let personID: String
    public let pinned: Bool
    public let manualRing: RelationshipRing?
    public let category: String
    public let excludedFromNetwork: Bool
    public let interactionCount: Int
    public let lastInteractionAt: Double?
    public let topApp: String?

    public init(
        personID: String,
        pinned: Bool = false,
        manualRing: RelationshipRing? = nil,
        category: String = "",
        excludedFromNetwork: Bool = false,
        interactionCount: Int = 0,
        lastInteractionAt: Double? = nil,
        topApp: String? = nil
    ) {
        self.personID = personID
        self.pinned = pinned
        self.manualRing = manualRing
        self.category = category
        self.excludedFromNetwork = excludedFromNetwork
        self.interactionCount = interactionCount
        self.lastInteractionAt = lastInteractionAt
        self.topApp = topApp
    }
}

/// Pure, read-only contact-book directory projection for macOS and iOS People views.
public enum PeopleDirectory {
    public static func alphabeticalKey(for name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, first.isLetter else { return "#" }
        return String(first).uppercased()
    }

    public static func sections(
        people: [PersonRecord],
        nodesByPersonID: [String: RelationshipNode],
        identitiesByPersonID: [String: [PersonIdentity]],
        workspacesByID: [String: WorkspaceRecord],
        query: String,
        order: PeopleDirectoryOrder,
        filter: PeopleDirectoryFilter = .all
    ) -> [PeopleDirectorySection] {
        var summaries: [String: PersonDirectorySummary] = [:]
        summaries.reserveCapacity(nodesByPersonID.count)
        var workspaceIDsByPerson: [String: Set<String>] = [:]
        workspaceIDsByPerson.reserveCapacity(nodesByPersonID.count)
        for (personID, node) in nodesByPersonID {
            summaries[personID] = PersonDirectorySummary(
                personID: personID,
                pinned: node.pinned,
                manualRing: node.manualRing,
                category: node.category,
                excludedFromNetwork: node.excludedFromNetwork,
                interactionCount: node.interactionCount,
                lastInteractionAt: node.lastInteractionAt,
                topApp: node.topApps.first?.app
            )
            if !node.workspaceIDs.isEmpty {
                workspaceIDsByPerson[personID] = Set(node.workspaceIDs)
            }
        }
        return sections(
            people: people,
            summariesByPersonID: summaries,
            workspaceIDsByPersonID: workspaceIDsByPerson,
            identitiesByPersonID: identitiesByPersonID,
            workspacesByID: workspacesByID,
            query: query,
            order: order,
            filter: filter
        )
    }

    public static func sections(
        people: [PersonRecord],
        summariesByPersonID: [String: PersonDirectorySummary],
        workspaceIDsByPersonID: [String: Set<String>],
        identitiesByPersonID: [String: [PersonIdentity]],
        workspacesByID: [String: WorkspaceRecord],
        query: String,
        order: PeopleDirectoryOrder,
        filter: PeopleDirectoryFilter = .all
    ) -> [PeopleDirectorySection] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let entries: [PeopleDirectoryEntry] = people.compactMap { person in
            let summary = summariesByPersonID[person.id]
            let identities = identitiesByPersonID[person.id] ?? []
            let interactionCount = summary?.interactionCount ?? 0
            let lastInteractionAt = summary?.lastInteractionAt
            let isPinned = summary?.pinned ?? false

            switch filter {
            case .all:
                break
            case .active:
                guard isPinned || interactionCount > 0 || lastInteractionAt != nil else {
                    return nil
                }
            case .appleContacts:
                guard person.isAppleContact else {
                    return nil
                }
            }
            let workspaceNames: [String] = (workspaceIDsByPersonID[person.id] ?? [])
                .compactMap { workspacesByID[$0]?.name }
                .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            let category = summary?.category.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            if !needle.isEmpty {
                let matchesName = person.name.lowercased().contains(needle)
                let matchesCategory = category.lowercased().contains(needle)
                let matchesWorkspace = workspaceNames.contains { $0.lowercased().contains(needle) }
                let matchesHandle = identities.contains {
                    $0.identifier.lowercased().contains(needle)
                        || $0.platform.lowercased().contains(needle)
                }
                guard matchesName || matchesCategory || matchesWorkspace || matchesHandle else {
                    return nil
                }
            }

            return PeopleDirectoryEntry(
                person: person,
                initials: ContactSuggestions.initials(for: person.name),
                pinned: isPinned,
                category: category,
                workspaceNames: workspaceNames,
                interactionCount: interactionCount,
                lastInteractionAt: lastInteractionAt,
                topApp: summary?.topApp,
                handlesCount: identities.count,
                primaryHandle: identities.first?.identifier
            )
        }

        guard !entries.isEmpty else { return [] }

        let pinned = entries.filter(\.pinned)
        let unpinned = entries.filter { !$0.pinned }
        var result: [PeopleDirectorySection] = []

        switch order {
        case .alphabetical:
            if !pinned.isEmpty {
                result.append(PeopleDirectorySection(
                    id: "pinned",
                    title: "Pinned",
                    isPinnedSection: true,
                    entries: pinned.sorted(by: alphabeticalComparator)
                ))
            }

            let grouped = Dictionary(grouping: unpinned) { alphabeticalKey(for: $0.person.name) }
            let sortedKeys = grouped.keys.sorted { lhs, rhs in
                if lhs == "#" { return false }
                if rhs == "#" { return true }
                return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
            }
            for key in sortedKeys {
                guard let groupEntries = grouped[key], !groupEntries.isEmpty else { continue }
                result.append(PeopleDirectorySection(
                    id: "alpha-\(key)",
                    title: key,
                    isPinnedSection: false,
                    entries: groupEntries.sorted(by: alphabeticalComparator)
                ))
            }

        case .recentActivity:
            if !pinned.isEmpty {
                result.append(PeopleDirectorySection(
                    id: "pinned",
                    title: "Pinned",
                    isPinnedSection: true,
                    entries: pinned.sorted(by: recentActivityComparator)
                ))
            }

            let active = unpinned
                .filter { $0.lastInteractionAt != nil || $0.interactionCount > 0 }
                .sorted(by: recentActivityComparator)
            if !active.isEmpty {
                result.append(PeopleDirectorySection(
                    id: "recent",
                    title: "Recent",
                    isPinnedSection: false,
                    entries: active
                ))
            }

            let quiet = unpinned
                .filter { $0.lastInteractionAt == nil && $0.interactionCount == 0 }
                .sorted(by: alphabeticalComparator)
            if !quiet.isEmpty {
                result.append(PeopleDirectorySection(
                    id: "quiet",
                    title: "No recent activity",
                    isPinnedSection: false,
                    entries: quiet
                ))
            }
        }

        return result
    }

    private static func alphabeticalComparator(_ lhs: PeopleDirectoryEntry, _ rhs: PeopleDirectoryEntry) -> Bool {
        let cmp = lhs.person.name.localizedCaseInsensitiveCompare(rhs.person.name)
        if cmp != .orderedSame { return cmp == .orderedAscending }
        return lhs.person.id < rhs.person.id
    }

    private static func recentActivityComparator(_ lhs: PeopleDirectoryEntry, _ rhs: PeopleDirectoryEntry) -> Bool {
        let lTime = lhs.lastInteractionAt ?? -Double.greatestFiniteMagnitude
        let rTime = rhs.lastInteractionAt ?? -Double.greatestFiniteMagnitude
        if lTime != rTime { return lTime > rTime }
        if lhs.interactionCount != rhs.interactionCount { return lhs.interactionCount > rhs.interactionCount }
        return alphabeticalComparator(lhs, rhs)
    }
}
