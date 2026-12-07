import Foundation

/// Explicit opt-in policy governing what a headless reader (e.g., CLI or MCP server)
/// is permitted to read from `CaptureStore`.
public struct AgentReadPolicy: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var allowedApps: Set<String>?
    public var allowedWorkspaceIDs: Set<String>?
    public var maxLimit: Int

    public init(
        enabled: Bool = false,
        allowedApps: Set<String>? = nil,
        allowedWorkspaceIDs: Set<String>? = nil,
        maxLimit: Int = 50
    ) {
        self.enabled = enabled
        self.allowedApps = allowedApps
        self.allowedWorkspaceIDs = allowedWorkspaceIDs
        self.maxLimit = max(1, min(maxLimit, 200))
    }

    enum CodingKeys: String, CodingKey {
        case enabled, allowedApps, allowedWorkspaceIDs, maxLimit
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        self.allowedApps = try c.decodeIfPresent(Set<String>.self, forKey: .allowedApps)
        self.allowedWorkspaceIDs = try c.decodeIfPresent(Set<String>.self, forKey: .allowedWorkspaceIDs)
        let rawMax = try c.decodeIfPresent(Int.self, forKey: .maxLimit) ?? 50
        self.maxLimit = max(1, min(rawMax, 200))
    }

    internal var canonicalAllowedApps: Set<String>? {
        allowedApps.map { apps in
            Set(apps.map(SyncLogicalKey.canonicalAppName).filter { !$0.isEmpty })
        }
    }
}

/// Persists explicit opt-in Local Agent Access policy (`agent-access.json`, mode `0600`).
/// Missing file defaults strictly to `AgentReadPolicy(enabled: false)`.
public struct AgentAccessSettingsStore: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public static func defaultURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Notifdex", isDirectory: true)
            .appendingPathComponent("agent-access.json")
    }

    public static func defaultDatabaseURL() -> URL {
        defaultURL()
            .deletingLastPathComponent()
            .appendingPathComponent("capture.db")
    }

    public func load() throws -> AgentReadPolicy {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return AgentReadPolicy(enabled: false)
        }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(AgentReadPolicy.self, from: data)
    }

    public func save(_ policy: AgentReadPolicy) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(policy).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// Non-sensitive operational status snapshot containing zero private notification text.
public struct AgentStatusSnapshot: Codable, Equatable, Sendable {
    public let contractVersion: Int
    public let schemaVersion: Int
    public let agentAccessEnabled: Bool
    public let observationCount: Int
    public let peopleCount: Int
    public let workspaceCount: Int
    public let openFollowUpCount: Int
    public let syncPaired: Bool
    public let lastCapturedAt: Double?

    public init(
        contractVersion: Int = 1,
        schemaVersion: Int,
        agentAccessEnabled: Bool,
        observationCount: Int,
        peopleCount: Int,
        workspaceCount: Int,
        openFollowUpCount: Int,
        syncPaired: Bool,
        lastCapturedAt: Double?
    ) {
        self.contractVersion = contractVersion
        self.schemaVersion = schemaVersion
        self.agentAccessEnabled = agentAccessEnabled
        self.observationCount = observationCount
        self.peopleCount = peopleCount
        self.workspaceCount = workspaceCount
        self.openFollowUpCount = openFollowUpCount
        self.syncPaired = syncPaired
        self.lastCapturedAt = lastCapturedAt
    }
}

public enum AgentReadScope: Equatable, Sendable {
    case inbox(app: String? = nil)
    case flagged(app: String? = nil)
    case saved(app: String? = nil)
    case followUps
    case person(String)
}

public struct AgentReadQuery: Equatable, Sendable {
    public var scope: AgentReadScope
    public var readFilter: InboxQuery.ReadFilter
    public var search: String
    public var workspaceID: String?
    public var since: Double?
    public var order: InboxQuery.Order
    public var limit: Int

    public init(
        scope: AgentReadScope = .inbox(app: nil),
        readFilter: InboxQuery.ReadFilter = .all,
        search: String = "",
        workspaceID: String? = nil,
        since: Double? = nil,
        order: InboxQuery.Order = .newestFirst,
        limit: Int = 50
    ) {
        self.scope = scope
        self.readFilter = readFilter
        self.search = search
        self.workspaceID = workspaceID
        self.since = since
        self.order = order
        self.limit = limit
    }
}

/// Bounded, read-only query facade over `CaptureStore` shared by headless readers (#193)
/// and UI layers. Enforces `spec/AgentReadBoundary.tla`:
/// - `HiddenNeverLeaksToAgent` across all scopes (including saved, follow-ups, and person timelines)
/// - `AgentScopeRespected` (opt-in gate, app allowlist, workspace scope, bounded limit)
/// - `ReadOnlyAgentCannotMutateCore` (exposes zero write methods)
public final class NotifdexReadService {
    public let store: CaptureStore
    public let policy: AgentReadPolicy

    public init(store: CaptureStore, policy: AgentReadPolicy = AgentReadPolicy()) {
        self.store = store
        self.policy = policy
    }

    public func query(_ request: AgentReadQuery) throws -> [HybridInboxItem] {
        guard policy.enabled else { return [] }

        let boundedLimit = max(1, min(request.limit, policy.maxLimit))
        let canonicalAllowed = policy.canonicalAllowedApps
        if let canonicalAllowed, canonicalAllowed.isEmpty {
            return []
        }

        if let requestedWorkspace = request.workspaceID,
           let allowedWorkspaces = policy.allowedWorkspaceIDs,
           !allowedWorkspaces.contains(requestedWorkspace) {
            return []
        }

        let inboxScope: InboxQuery.Scope
        switch request.scope {
        case .inbox(let app):
            if let app, let canonicalAllowed, !canonicalAllowed.contains(SyncLogicalKey.canonicalAppName(app)) {
                return []
            }
            inboxScope = .inbox(app: app, saved: false)
        case .flagged(let app):
            if let app, let canonicalAllowed, !canonicalAllowed.contains(SyncLogicalKey.canonicalAppName(app)) {
                return []
            }
            inboxScope = .flagged(app: app)
        case .saved(let app):
            if let app, let canonicalAllowed, !canonicalAllowed.contains(SyncLogicalKey.canonicalAppName(app)) {
                return []
            }
            inboxScope = .inbox(app: app, saved: true)
        case .followUps:
            inboxScope = .followUps
        case .person(let personID):
            if let allowedWorkspaces = policy.allowedWorkspaceIDs {
                let memberships = try store.workspaceIDs(for: personID)
                if memberships.isDisjoint(with: allowedWorkspaces) {
                    return []
                }
            }
            inboxScope = .person(personID)
        }

        // Over-fetch before post-filtering by app/workspace/since policy and cross-device collapse.
        let needsPostFilter = (canonicalAllowed != nil)
            || (policy.allowedWorkspaceIDs != nil && request.workspaceID == nil)
            || (request.since != nil)
        let fetchLimit = needsPostFilter ? min(1000, max(boundedLimit * 4, 200)) : boundedLimit

        let collapsed = try store.collapsedInbox(
            InboxQuery(
                scope: inboxScope,
                search: request.search,
                limit: fetchLimit,
                readFilter: request.readFilter,
                order: request.order,
                workspaceID: request.workspaceID
            ),
            excludeHidden: true
        )

        var allowedPersonIDs: Set<String>? = nil
        if let allowedWorkspaces = policy.allowedWorkspaceIDs, request.workspaceID == nil {
            var permitted = Set<String>()
            for workspaceID in allowedWorkspaces {
                for person in try store.people(in: workspaceID) {
                    permitted.insert(person.id)
                }
            }
            allowedPersonIDs = permitted
        }

        var filtered: [HybridInboxItem] = []
        filtered.reserveCapacity(min(collapsed.count, boundedLimit))
        for item in collapsed {
            // Defense-in-depth enforcement of HiddenNeverLeaksToAgent.
            guard !item.primary.individuallyHidden, !item.primary.filtered else { continue }

            if let canonicalAllowed {
                guard canonicalAllowed.contains(SyncLogicalKey.canonicalAppName(item.primary.app)) else {
                    continue
                }
            }
            if let allowedPersonIDs {
                guard let personID = item.primary.personID, allowedPersonIDs.contains(personID) else {
                    continue
                }
            }
            if let since = request.since {
                guard item.primary.capturedAt >= since else { continue }
            }

            filtered.append(item)
            if filtered.count >= boundedLimit {
                break
            }
        }
        return filtered
    }

    public func followUps(limit: Int = 50) throws -> [HybridInboxItem] {
        try query(AgentReadQuery(scope: .followUps, order: .oldestFirst, limit: limit))
    }

    public func people(in workspaceID: String? = nil) throws -> [PersonRecord] {
        guard policy.enabled else { return [] }
        if let workspaceID {
            if let allowedWorkspaces = policy.allowedWorkspaceIDs, !allowedWorkspaces.contains(workspaceID) {
                return []
            }
            return try store.people(in: workspaceID)
        }
        if let allowedWorkspaces = policy.allowedWorkspaceIDs {
            var seen = Set<String>()
            var result: [PersonRecord] = []
            for ws in allowedWorkspaces.sorted() {
                for person in try store.people(in: ws) where seen.insert(person.id).inserted {
                    result.append(person)
                }
            }
            return result.sorted {
                let cmp = $0.name.localizedCaseInsensitiveCompare($1.name)
                return cmp == .orderedSame ? $0.id < $1.id : cmp == .orderedAscending
            }
        }
        return try store.people()
    }

    public func workspaces() throws -> [WorkspaceRecord] {
        guard policy.enabled else { return [] }
        let all = try store.workspaces()
        if let allowed = policy.allowedWorkspaceIDs {
            return all.filter { allowed.contains($0.id) }
        }
        return all
    }

    /// Returns non-sensitive operational counts & sync freshness without exposing any notification text.
    public func statusSnapshot() throws -> AgentStatusSnapshot {
        let schemaVersion = try store.scalar("PRAGMA user_version")
        let obsCount = try store.observationCount()
        let peopleCount = try store.people().count
        let workspaceCount = try store.workspaces().count
        let openFollowUps = try store.scalar(
            "SELECT count(*) FROM observation_work WHERE due_at IS NOT NULL AND done = 0"
        )
        let syncDevices = (try? store.syncDevices()) ?? []
        let syncPaired = syncDevices.contains { $0.status == .paired }
        let lastCaptured = try store.appSummaries().map(\.lastCapturedAt).max()
        return AgentStatusSnapshot(
            contractVersion: 1,
            schemaVersion: schemaVersion,
            agentAccessEnabled: policy.enabled,
            observationCount: obsCount,
            peopleCount: peopleCount,
            workspaceCount: workspaceCount,
            openFollowUpCount: openFollowUps,
            syncPaired: syncPaired,
            lastCapturedAt: lastCaptured
        )
    }

    /// Escapes ASCII control characters (including ANSI ESC `\u{001B}`, CR, LF, NUL) for safe
    /// human terminal output while leaving `--json` payloads untouched.
    public static func escapeTerminalText(_ raw: String) -> String {
        var out = ""
        out.reserveCapacity(raw.count)
        for scalar in raw.unicodeScalars {
            let v = scalar.value
            if v == 0x0A {
                out.append(" ")
            } else if v == 0x09 {
                out.append(" ")
            } else if v < 0x20 || v == 0x7F {
                out.append(String(format: "\\x%02X", v))
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }
}
