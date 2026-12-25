import Foundation
import CSQLite

public enum RelationshipActivityWindow: String, CaseIterable, Identifiable, Codable, Sendable {
    case sevenDays = "7d"
    case thirtyDays = "30d"
    case ninetyDays = "90d"
    case oneYear = "1y"

    public var id: String { rawValue }

    public var days: Int {
        switch self {
        case .sevenDays: 7
        case .thirtyDays: 30
        case .ninetyDays: 90
        case .oneYear: 365
        }
    }

    public var seconds: Double { Double(days) * 86_400 }

    public var shortLabel: String { rawValue }

    public var displayName: String {
        switch self {
        case .sevenDays: "Last 7 days"
        case .thirtyDays: "Last 30 days"
        case .ninetyDays: "Last 90 days"
        case .oneYear: "Last year"
        }
    }
}

public enum RelationshipRing: String, CaseIterable, Identifiable, Codable, Sendable, Comparable {
    case veryFrequent
    case frequent
    case occasional
    case infrequent
    case quiet

    public var id: String { rawValue }

    public var ringIndex: Int {
        switch self {
        case .veryFrequent: 0
        case .frequent: 1
        case .occasional: 2
        case .infrequent: 3
        case .quiet: 4
        }
    }

    public static func < (lhs: RelationshipRing, rhs: RelationshipRing) -> Bool {
        lhs.ringIndex < rhs.ringIndex
    }

    public var displayName: String {
        switch self {
        case .veryFrequent: "Very frequent"
        case .frequent: "Frequent"
        case .occasional: "Occasional"
        case .infrequent: "Infrequent"
        case .quiet: "No recent activity"
        }
    }

    public var shortLabel: String {
        switch self {
        case .veryFrequent: "Inner"
        case .frequent: "Frequent"
        case .occasional: "Occasional"
        case .infrequent: "Infrequent"
        case .quiet: "Quiet"
        }
    }

    /// Normalized radial distance from center (0.0 = user, 1.0 = outer edge).
    public var normalizedRadius: Double {
        switch self {
        case .veryFrequent: 0.25
        case .frequent: 0.42
        case .occasional: 0.59
        case .infrequent: 0.76
        case .quiet: 0.91
        }
    }

    /// Classifies an interaction count within a window into a frequency ring.
    /// Activity frequency is measured objectively and kept separate from manual importance.
    public static func classify(count: Int, window: RelationshipActivityWindow) -> RelationshipRing {
        guard count > 0 else { return .quiet }
        let normalizedMonthly = Double(count) * (30.0 / Double(window.days))
        if normalizedMonthly >= 12.0 { return .veryFrequent }
        if normalizedMonthly >= 5.0 { return .frequent }
        if normalizedMonthly >= 2.0 { return .occasional }
        return .infrequent
    }
}

public enum RelationshipTrend: String, Equatable, Sendable {
    case rising
    case steady
    case cooling
    case quiet

    public var displayName: String {
        switch self {
        case .rising: "Increasing"
        case .steady: "Steady"
        case .cooling: "Slowing down"
        case .quiet: "Quiet"
        }
    }

    public var symbol: String {
        switch self {
        case .rising: "arrow.up.right"
        case .steady: "arrow.right"
        case .cooling: "arrow.down.right"
        case .quiet: "moon.zzz"
        }
    }
}

public struct RelationshipProfile: Equatable, Sendable {
    public let personID: String
    public let pinned: Bool
    public let manualRing: RelationshipRing?
    public let category: String
    public let excludedFromNetwork: Bool
    public let updatedAt: Double

    public init(
        personID: String,
        pinned: Bool = false,
        manualRing: RelationshipRing? = nil,
        category: String = "",
        excludedFromNetwork: Bool = false,
        updatedAt: Double = 0
    ) {
        self.personID = personID
        self.pinned = pinned
        self.manualRing = manualRing
        self.category = category
        self.excludedFromNetwork = excludedFromNetwork
        self.updatedAt = updatedAt
    }
}

public struct RelationshipNode: Identifiable, Equatable, Sendable {
    public var id: String { personID }
    public let personID: String
    public let displayName: String
    public let interactionCount: Int
    public let previousWindowCount: Int
    public let totalInteractionCount: Int
    public let lastInteractionAt: Double?
    public let appCounts: [String: Int]
    public let workspaceIDs: [String]
    public let openFollowUpCount: Int
    public let computedRing: RelationshipRing
    public let pinned: Bool
    public let manualRing: RelationshipRing?
    public let category: String
    public let excludedFromNetwork: Bool

    public init(
        personID: String,
        displayName: String,
        interactionCount: Int,
        previousWindowCount: Int,
        totalInteractionCount: Int,
        lastInteractionAt: Double?,
        appCounts: [String: Int],
        workspaceIDs: [String],
        openFollowUpCount: Int,
        computedRing: RelationshipRing,
        pinned: Bool,
        manualRing: RelationshipRing?,
        category: String,
        excludedFromNetwork: Bool
    ) {
        self.personID = personID
        self.displayName = displayName
        self.interactionCount = interactionCount
        self.previousWindowCount = previousWindowCount
        self.totalInteractionCount = totalInteractionCount
        self.lastInteractionAt = lastInteractionAt
        self.appCounts = appCounts
        self.workspaceIDs = workspaceIDs
        self.openFollowUpCount = openFollowUpCount
        self.computedRing = computedRing
        self.pinned = pinned
        self.manualRing = manualRing
        self.category = category
        self.excludedFromNetwork = excludedFromNetwork
    }

    public var effectiveRing: RelationshipRing {
        manualRing ?? computedRing
    }

    public var isManualPlacement: Bool {
        manualRing != nil
    }

    public var trend: RelationshipTrend {
        if interactionCount == 0 {
            return previousWindowCount > 0 ? .cooling : .quiet
        }
        if previousWindowCount == 0 {
            return interactionCount >= 2 ? .rising : .steady
        }
        let riseThreshold = max(previousWindowCount + 1, Int((Double(previousWindowCount) * 1.4).rounded(.up)))
        if interactionCount >= riseThreshold {
            return .rising
        }
        if previousWindowCount >= 2 && interactionCount <= previousWindowCount / 2 {
            return .cooling
        }
        return .steady
    }

    /// True when the user previously communicated with this person, but has had
    /// zero interactions in the selected time window.
    public var isGoneQuiet: Bool {
        interactionCount == 0 && totalInteractionCount > 0
    }

    public var topApps: [(app: String, count: Int)] {
        appCounts
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key.localizedCaseInsensitiveCompare(rhs.key) == .orderedAscending
            }
            .map { (app: $0.key, count: $0.value) }
    }
}

public struct RelationshipNetworkSnapshot: Equatable, Sendable {
    public let window: RelationshipActivityWindow
    public let generatedAt: Double
    public let nodes: [RelationshipNode]
    public let categories: [String]

    public init(
        window: RelationshipActivityWindow,
        generatedAt: Double,
        nodes: [RelationshipNode],
        categories: [String]
    ) {
        self.window = window
        self.generatedAt = generatedAt
        self.nodes = nodes
        self.categories = categories
    }
}

public struct PositionedRelationshipNode: Identifiable, Equatable, Sendable {
    public var id: String { node.personID }
    public let node: RelationshipNode
    /// Normalized coordinates in [-1, 1] with (0, 0) at the center ("You").
    public let normalizedX: Double
    public let normalizedY: Double
    public let radius: Double
    public let angle: Double
    /// Visual scale factor for node diameter (0.88...1.32).
    public let nodeScale: Double
}

public struct RelationshipMapLayout: Equatable, Sendable {
    public let positionedNodes: [PositionedRelationshipNode]
    public let overflowCount: Int

    public static func compute(
        nodes: [RelationshipNode],
        maxVisibleNodes: Int = 48,
        workspaceOrder: [String] = []
    ) -> RelationshipMapLayout {
        let cap = max(1, maxVisibleNodes)
        let prioritized = nodes.sorted { lhs, rhs in
            if lhs.pinned != rhs.pinned { return lhs.pinned }
            if lhs.effectiveRing != rhs.effectiveRing { return lhs.effectiveRing < rhs.effectiveRing }
            if lhs.interactionCount != rhs.interactionCount { return lhs.interactionCount > rhs.interactionCount }
            if lhs.openFollowUpCount != rhs.openFollowUpCount { return lhs.openFollowUpCount > rhs.openFollowUpCount }
            let lhsLast = lhs.lastInteractionAt ?? -Double.greatestFiniteMagnitude
            let rhsLast = rhs.lastInteractionAt ?? -Double.greatestFiniteMagnitude
            if lhsLast != rhsLast { return lhsLast > rhsLast }
            return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }

        let visible = Array(prioritized.prefix(cap))
        let overflowCount = max(0, prioritized.count - visible.count)

        let workspaceRank: [String: Int] = Dictionary(
            uniqueKeysWithValues: workspaceOrder.enumerated().map { ($0.element, $0.offset) }
        )

        let maxInteractions = max(1, visible.map(\.interactionCount).max() ?? 1)
        var byRing: [RelationshipRing: [RelationshipNode]] = [:]
        for node in visible {
            byRing[node.effectiveRing, default: []].append(node)
        }

        var positioned: [PositionedRelationshipNode] = []
        positioned.reserveCapacity(visible.count)

        for ring in RelationshipRing.allCases {
            guard var ringNodes = byRing[ring], !ringNodes.isEmpty else { continue }
            // Group angularly by primary workspace so workspace clusters stay visually coherent.
            ringNodes.sort { lhs, rhs in
                let lhsRank = lhs.workspaceIDs.compactMap { workspaceRank[$0] }.min() ?? Int.max
                let rhsRank = rhs.workspaceIDs.compactMap { workspaceRank[$0] }.min() ?? Int.max
                if lhsRank != rhsRank { return lhsRank < rhsRank }
                if lhs.category != rhs.category { return lhs.category < rhs.category }
                if lhs.interactionCount != rhs.interactionCount { return lhs.interactionCount > rhs.interactionCount }
                return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
            }

            let count = ringNodes.count
            // Offset each ring slightly so nodes don't stack on identical radial spokes.
            let phaseOffset = -Double.pi / 2.0 + Double(ring.ringIndex) * 0.48
            let step = (2.0 * Double.pi) / Double(count)
            let baseRadius = ring.normalizedRadius
            let needsStagger = count > 10

            for (idx, node) in ringNodes.enumerated() {
                let angle = phaseOffset + Double(idx) * step
                let stagger = needsStagger ? ((idx % 2 == 0) ? -0.028 : 0.028) : 0.0
                let radius = min(0.95, max(0.18, baseRadius + stagger))
                let x = cos(angle) * radius
                let y = sin(angle) * radius

                let ratio = Double(node.interactionCount) / Double(maxInteractions)
                let baseScale = 0.88 + 0.34 * sqrt(ratio)
                let pinBoost = node.pinned ? 0.10 : 0.0
                let scale = min(1.32, baseScale + pinBoost)

                positioned.append(PositionedRelationshipNode(
                    node: node,
                    normalizedX: x,
                    normalizedY: y,
                    radius: radius,
                    angle: angle,
                    nodeScale: scale
                ))
            }
        }

        return RelationshipMapLayout(positionedNodes: positioned, overflowCount: overflowCount)
    }
}

public extension CaptureStore {
    func relationshipProfile(for personID: String) throws -> RelationshipProfile {
        let rows = try readRows("""
            SELECT pinned, manual_ring, category, excluded_from_network, updated_at
            FROM person_relationship_profiles
            WHERE person_id = ?
            LIMIT 1
            """, strings: [personID]) { row in
            RelationshipProfile(
                personID: personID,
                pinned: sqlite3_column_int(row, 0) != 0,
                manualRing: optionalColumnString(row, 1).flatMap(RelationshipRing.init(rawValue:)),
                category: columnString(row, 2),
                excludedFromNetwork: sqlite3_column_int(row, 3) != 0,
                updatedAt: sqlite3_column_double(row, 4)
            )
        }
        return rows.first ?? RelationshipProfile(personID: personID)
    }

    func setRelationshipProfile(
        for personID: String,
        pinned: Bool,
        manualRing: RelationshipRing?,
        category: String,
        excludedFromNetwork: Bool,
        updatedAt: Double = Date().timeIntervalSince1970
    ) throws {
        let cleanedCategory = category.trimmingCharacters(in: .whitespacesAndNewlines)
        try transaction {
            let exists = try scalar("SELECT count(*) FROM people WHERE id = ?", strings: [personID]) > 0
            guard exists else { throw StoreError(description: "Person not found") }
            if let manualRing {
                try execute("""
                    INSERT INTO person_relationship_profiles
                        (person_id, manual_ring, category, pinned, excluded_from_network, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?)
                    ON CONFLICT(person_id) DO UPDATE SET
                        pinned = excluded.pinned,
                        manual_ring = excluded.manual_ring,
                        category = excluded.category,
                        excluded_from_network = excluded.excluded_from_network,
                        updated_at = excluded.updated_at
                    """, strings: [personID, manualRing.rawValue, cleanedCategory],
                         numbers: [pinned ? 1 : 0, excludedFromNetwork ? 1 : 0, updatedAt])
            } else {
                try execute("""
                    INSERT INTO person_relationship_profiles
                        (person_id, category, pinned, excluded_from_network, updated_at, manual_ring)
                    VALUES (?, ?, ?, ?, ?, NULL)
                    ON CONFLICT(person_id) DO UPDATE SET
                        pinned = excluded.pinned,
                        manual_ring = NULL,
                        category = excluded.category,
                        excluded_from_network = excluded.excluded_from_network,
                        updated_at = excluded.updated_at
                    """, strings: [personID, cleanedCategory],
                         numbers: [pinned ? 1 : 0, excludedFromNetwork ? 1 : 0, updatedAt])
            }
        }
    }

    /// Lightweight per-person directory summary (persisted relationship settings + SQLite-aggregated
    /// linked-alert activity) for List mode without computing the full Relationship Map graph.
    func peopleDirectorySummaries() throws -> [String: PersonDirectorySummary] {
        let profiles = try readRows("""
            SELECT person_id, pinned, manual_ring, category, excluded_from_network, updated_at
            FROM person_relationship_profiles
            """) { row in
            RelationshipProfile(
                personID: columnString(row, 0),
                pinned: sqlite3_column_int(row, 1) != 0,
                manualRing: optionalColumnString(row, 2).flatMap(RelationshipRing.init(rawValue:)),
                category: columnString(row, 3),
                excludedFromNetwork: sqlite3_column_int(row, 4) != 0,
                updatedAt: sqlite3_column_double(row, 5)
            )
        }
        var profilesByID: [String: RelationshipProfile] = [:]
        profilesByID.reserveCapacity(profiles.count)
        for profile in profiles {
            profilesByID[profile.personID] = profile
        }

        refreshCustomHideRulesCacheIfNeeded()
        let appExpr = Self.appCategory
        let hiddenClause = """
            (EXISTS (SELECT 1 FROM hidden_observations h WHERE h.observation_id = o.id)
             OR EXISTS (SELECT 1 FROM inbox_filters f WHERE f.enabled = 1 AND f.app = \(appExpr) AND f.field = 'title' AND f.value = o.title)
             OR EXISTS (SELECT 1 FROM inbox_filters f WHERE f.enabled = 1 AND f.app = \(appExpr) AND f.field = 'body' AND f.value = o.body)
             OR EXISTS (SELECT 1 FROM inbox_filters f WHERE f.enabled = 1 AND f.app = \(appExpr) AND f.field = 'app')
             OR notifdex_custom_hide_match(\(appExpr), o.title, o.subtitle, o.body) = 1)
            """
        let ruleJoin = personMatchRuleJoinSQL(obsAlias: "o", manualLinkAlias: "l", ruleAlias: "m")

        struct AppActivityRow {
            let personID: String
            let app: String
            let count: Int
            let lastAt: Double
        }

        let activityRows = try readRows("""
            SELECT coalesce(l.person_id, m.person_id) AS resolved_person_id,
                   CASE WHEN COALESCE(NULLIF(o.app_label, ''), 'Unknown app') = 'Twitter'
                        THEN 'X'
                        ELSE COALESCE(NULLIF(o.app_label, ''), 'Unknown app')
                   END AS app_name,
                   COUNT(DISTINCT o.source_id || char(31) || o.source_event_id) AS event_count,
                   MAX(o.captured_at) AS last_at
            FROM observations o
            LEFT JOIN person_observations l ON l.observation_id = o.id
            \(ruleJoin)
            WHERE coalesce(l.person_id, m.person_id) IS NOT NULL
              AND NOT \(hiddenClause)
            GROUP BY resolved_person_id, app_name
            """) { row in
            AppActivityRow(
                personID: columnString(row, 0),
                app: columnString(row, 1),
                count: Int(sqlite3_column_int64(row, 2)),
                lastAt: sqlite3_column_double(row, 3)
            )
        }

        struct ActivityAccumulator {
            var totalCount: Int = 0
            var lastAt: Double? = nil
            var bestApp: String? = nil
            var bestAppCount: Int = -1
            var bestAppLastAt: Double = -Double.greatestFiniteMagnitude
        }

        var activityByPerson: [String: ActivityAccumulator] = [:]
        for row in activityRows {
            var acc = activityByPerson[row.personID] ?? ActivityAccumulator()
            acc.totalCount += row.count
            if let existing = acc.lastAt {
                if row.lastAt > existing { acc.lastAt = row.lastAt }
            } else {
                acc.lastAt = row.lastAt
            }
            let isBetterApp: Bool
            if row.count != acc.bestAppCount {
                isBetterApp = row.count > acc.bestAppCount
            } else if row.lastAt != acc.bestAppLastAt {
                isBetterApp = row.lastAt > acc.bestAppLastAt
            } else if let currentBest = acc.bestApp {
                isBetterApp = row.app < currentBest
            } else {
                isBetterApp = true
            }
            if isBetterApp {
                acc.bestApp = row.app
                acc.bestAppCount = row.count
                acc.bestAppLastAt = row.lastAt
            }
            activityByPerson[row.personID] = acc
        }

        let allIDs = Set(profilesByID.keys).union(activityByPerson.keys)
        var summaries: [String: PersonDirectorySummary] = [:]
        summaries.reserveCapacity(allIDs.count)
        for personID in allIDs {
            let profile = profilesByID[personID]
            let activity = activityByPerson[personID]
            summaries[personID] = PersonDirectorySummary(
                personID: personID,
                pinned: profile?.pinned ?? false,
                manualRing: profile?.manualRing,
                category: profile?.category ?? "",
                excludedFromNetwork: profile?.excludedFromNetwork ?? false,
                interactionCount: activity?.totalCount ?? 0,
                lastInteractionAt: activity?.lastAt,
                topApp: activity?.bestApp
            )
        }
        return summaries
    }

    /// Computes a snapshot of all people and their deduplicated communication activity
    /// over the requested time window.
    func relationshipNetworkSnapshot(
        window: RelationshipActivityWindow = .thirtyDays,
        now: Double = Date().timeIntervalSince1970,
        includeExcluded: Bool = true
    ) throws -> RelationshipNetworkSnapshot {
        let currentStart = now - window.seconds
        let previousStart = now - (window.seconds * 2.0)

        let allPeople = try people()

        // Deduplicate banner revisions by (person_id, source_id, source_event_id),
        // exclude hidden / hide-rule-matched observations, then collapse cross-device twins
        // (different source_id, same canonical logical key within 300s) so dual Mac + iPhone
        // captures are counted once.
        refreshCustomHideRulesCacheIfNeeded()
        let appExpr = Self.appCategory
        let hiddenClause = """
            (EXISTS (SELECT 1 FROM hidden_observations h WHERE h.observation_id = o.id)
             OR EXISTS (SELECT 1 FROM inbox_filters f WHERE f.enabled = 1 AND f.app = \(appExpr) AND f.field = 'title' AND f.value = o.title)
             OR EXISTS (SELECT 1 FROM inbox_filters f WHERE f.enabled = 1 AND f.app = \(appExpr) AND f.field = 'body' AND f.value = o.body)
             OR EXISTS (SELECT 1 FROM inbox_filters f WHERE f.enabled = 1 AND f.app = \(appExpr) AND f.field = 'app')
             OR notifdex_custom_hide_match(\(appExpr), o.title, o.subtitle, o.body) = 1)
            """
        struct DeduplicatedEvent {
            let personID: String
            let sourceID: String
            let app: String
            let logicalKey: String
            let capturedAt: Double
        }

        let ruleJoin = personMatchRuleJoinSQL(obsAlias: "o", manualLinkAlias: "l", ruleAlias: "m")
        let rawEvents = try readRows("""
            SELECT coalesce(l.person_id, m.person_id) AS resolved_person_id,
                   o.source_id,
                   COALESCE(NULLIF(MAX(o.app_label), ''), 'Unknown app') AS app_name,
                   MAX(o.title) AS title,
                   MAX(o.subtitle) AS subtitle,
                   MAX(o.body) AS body,
                   MAX(o.captured_at) AS event_time
            FROM observations o
            LEFT JOIN person_observations l ON l.observation_id = o.id
            \(ruleJoin)
            WHERE coalesce(l.person_id, m.person_id) IS NOT NULL
              AND NOT \(hiddenClause)
            GROUP BY resolved_person_id, o.source_id, o.source_event_id
            ORDER BY event_time DESC
            """) { row in
            let rawApp = columnString(row, 2)
            let app = rawApp == "Twitter" ? "X" : rawApp
            let title = columnString(row, 3)
            let subtitle = columnString(row, 4)
            let body = columnString(row, 5)
            return DeduplicatedEvent(
                personID: columnString(row, 0),
                sourceID: columnString(row, 1),
                app: app,
                logicalKey: SyncLogicalKey.make(appLabel: app, title: title, subtitle: subtitle, body: body),
                capturedAt: sqlite3_column_double(row, 6)
            )
        }

        // Collapse cross-device twins per person within 300s (mirrors HybridInboxProjection.collapse).
        var events: [DeduplicatedEvent] = []
        var groupedSourcesByEventIndex: [Set<String>] = []
        for event in rawEvents {
            if let idx = events.indices.first(where: { i in
                events[i].personID == event.personID
                    && events[i].logicalKey == event.logicalKey
                    && !groupedSourcesByEventIndex[i].contains(event.sourceID)
                    && abs(events[i].capturedAt - event.capturedAt) <= 300.0
            }) {
                groupedSourcesByEventIndex[idx].insert(event.sourceID)
            } else {
                events.append(event)
                groupedSourcesByEventIndex.append([event.sourceID])
            }
        }

        var currentCounts: [String: Int] = [:]
        var previousCounts: [String: Int] = [:]
        var totalCounts: [String: Int] = [:]
        var lastTimes: [String: Double] = [:]
        var appBreakdown: [String: [String: Int]] = [:]

        for event in events {
            totalCounts[event.personID, default: 0] += 1
            if let existingLast = lastTimes[event.personID] {
                if event.capturedAt > existingLast { lastTimes[event.personID] = event.capturedAt }
            } else {
                lastTimes[event.personID] = event.capturedAt
            }

            if event.capturedAt >= currentStart && event.capturedAt <= now + 300 {
                currentCounts[event.personID, default: 0] += 1
                appBreakdown[event.personID, default: [:]][event.app, default: 0] += 1
            } else if event.capturedAt >= previousStart && event.capturedAt < currentStart {
                previousCounts[event.personID, default: 0] += 1
            }
        }

        // Workspace memberships by person
        let workspacePairs = try readRows("""
            SELECT person_id, workspace_id FROM person_workspaces ORDER BY workspace_id
            """) { (personID: columnString($0, 0), workspaceID: columnString($0, 1)) }
        var workspacesByPerson: [String: [String]] = [:]
        for pair in workspacePairs {
            workspacesByPerson[pair.personID, default: []].append(pair.workspaceID)
        }

        // Open follow-ups by person (including auto-matched rules, excluding hidden observations, and collapsing cross-device twins)
        let rawFollowUps = try readRows("""
            SELECT coalesce(l.person_id, m.person_id) AS resolved_person_id,
                   o.source_id,
                   coalesce(nullif(o.app_label, ''), 'Unknown'),
                   o.title,
                   o.subtitle,
                   o.body,
                   o.captured_at
            FROM observation_work ow
            JOIN observations o ON o.id = ow.observation_id
            LEFT JOIN person_observations l ON l.observation_id = o.id
            \(ruleJoin)
            WHERE ow.due_at IS NOT NULL AND ow.done = 0
              AND coalesce(l.person_id, m.person_id) IS NOT NULL
              AND NOT \(hiddenClause)
            ORDER BY o.captured_at DESC
            """) { row -> DeduplicatedEvent in
            let rawApp = columnString(row, 2)
            let app = rawApp == "Twitter" ? "X" : rawApp
            return DeduplicatedEvent(
                personID: columnString(row, 0),
                sourceID: columnString(row, 1),
                app: app,
                logicalKey: SyncLogicalKey.make(
                    appLabel: app,
                    title: columnString(row, 3),
                    subtitle: columnString(row, 4),
                    body: columnString(row, 5)
                ),
                capturedAt: sqlite3_column_double(row, 6)
            )
        }
        var collapsedFollowUps: [DeduplicatedEvent] = []
        var followUpSourcesByIndex: [Set<String>] = []
        for item in rawFollowUps {
            if let idx = collapsedFollowUps.indices.first(where: { i in
                collapsedFollowUps[i].personID == item.personID
                    && collapsedFollowUps[i].logicalKey == item.logicalKey
                    && !followUpSourcesByIndex[i].contains(item.sourceID)
                    && abs(collapsedFollowUps[i].capturedAt - item.capturedAt) <= 300.0
            }) {
                followUpSourcesByIndex[idx].insert(item.sourceID)
            } else {
                collapsedFollowUps.append(item)
                followUpSourcesByIndex.append([item.sourceID])
            }
        }
        var followUpsByPerson: [String: Int] = [:]
        for item in collapsedFollowUps {
            followUpsByPerson[item.personID, default: 0] += 1
        }

        // Manual relationship profiles
        let profileRows = try readRows("""
            SELECT person_id, pinned, manual_ring, category, excluded_from_network, updated_at
            FROM person_relationship_profiles
            """) { row in
            RelationshipProfile(
                personID: columnString(row, 0),
                pinned: sqlite3_column_int(row, 1) != 0,
                manualRing: optionalColumnString(row, 2).flatMap(RelationshipRing.init(rawValue:)),
                category: columnString(row, 3),
                excludedFromNetwork: sqlite3_column_int(row, 4) != 0,
                updatedAt: sqlite3_column_double(row, 5)
            )
        }
        let profilesByPerson = Dictionary(uniqueKeysWithValues: profileRows.map { ($0.personID, $0) })

        var nodes: [RelationshipNode] = []
        nodes.reserveCapacity(allPeople.count)
        var categorySet: Set<String> = []

        for person in allPeople {
            let profile = profilesByPerson[person.id]
            let excluded = profile?.excludedFromNetwork ?? false
            if !includeExcluded && excluded { continue }

            let count = currentCounts[person.id] ?? 0
            let prevCount = previousCounts[person.id] ?? 0
            let totalCount = totalCounts[person.id] ?? 0
            let computedRing = RelationshipRing.classify(count: count, window: window)
            let category = profile?.category ?? ""
            if !category.isEmpty { categorySet.insert(category) }

            nodes.append(RelationshipNode(
                personID: person.id,
                displayName: person.name,
                interactionCount: count,
                previousWindowCount: prevCount,
                totalInteractionCount: totalCount,
                lastInteractionAt: lastTimes[person.id],
                appCounts: appBreakdown[person.id] ?? [:],
                workspaceIDs: workspacesByPerson[person.id] ?? [],
                openFollowUpCount: followUpsByPerson[person.id] ?? 0,
                computedRing: computedRing,
                pinned: profile?.pinned ?? false,
                manualRing: profile?.manualRing,
                category: category,
                excludedFromNetwork: excluded
            ))
        }

        nodes.sort { lhs, rhs in
            if lhs.effectiveRing != rhs.effectiveRing { return lhs.effectiveRing < rhs.effectiveRing }
            if lhs.pinned != rhs.pinned { return lhs.pinned }
            if lhs.interactionCount != rhs.interactionCount { return lhs.interactionCount > rhs.interactionCount }
            return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }

        return RelationshipNetworkSnapshot(
            window: window,
            generatedAt: now,
            nodes: nodes,
            categories: categorySet.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        )
    }
}
