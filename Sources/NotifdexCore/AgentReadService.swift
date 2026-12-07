import Foundation

/// Explicit opt-in policy governing what a headless reader (e.g., CLI or MCP server)
/// is permitted to read from `CaptureStore`.
public struct AgentReadPolicy: Equatable, Sendable {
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

    internal var canonicalAllowedApps: Set<String>? {
        allowedApps.map { apps in
            Set(apps.map(SyncLogicalKey.canonicalAppName).filter { !$0.isEmpty })
        }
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
    public var order: InboxQuery.Order
    public var limit: Int

    public init(
        scope: AgentReadScope = .inbox(app: nil),
        readFilter: InboxQuery.ReadFilter = .all,
        search: String = "",
        workspaceID: String? = nil,
        order: InboxQuery.Order = .newestFirst,
        limit: Int = 50
    ) {
        self.scope = scope
        self.readFilter = readFilter
        self.search = search
        self.workspaceID = workspaceID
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

        // Over-fetch before post-filtering by app/workspace policy and cross-device collapse.
        let needsPostFilter = (canonicalAllowed != nil) || (policy.allowedWorkspaceIDs != nil && request.workspaceID == nil)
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
}
