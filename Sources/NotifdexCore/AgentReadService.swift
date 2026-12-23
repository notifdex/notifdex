import Foundation

/// Explicit opt-in policy governing what a headless reader (e.g., CLI or MCP server)
/// is permitted to read from `CaptureStore`. Persisted as `agent-access.json` (mode `0600`).
public struct AgentReadPolicy: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 2

    public var schemaVersion: Int
    public var enabled: Bool
    /// `nil` = unrestricted (legacy v1 only); empty `Set()` = default-deny (v2 default).
    public var allowedApps: Set<String>?
    public var allowedWorkspaceIDs: Set<String>?
    public var maxLimit: Int
    /// Maximum history lookback window in hours (`nil` = All time).
    public var maxLookbackHours: Int?
    public var protections: AgentProtectionFlags
    public var blockedWords: [String]
    /// Per-app field visibility and optional redaction/blocked-word overrides keyed by canonical app name.
    public var appOverrides: [String: AgentAppPolicyOverride]
    /// When `false` (default), Apple Contacts imported without linked notifications are excluded from MCP `search_people`.
    public var includeSyncedContacts: Bool

    public init(
        schemaVersion: Int = AgentReadPolicy.currentSchemaVersion,
        enabled: Bool = false,
        allowedApps: Set<String>? = nil,
        allowedWorkspaceIDs: Set<String>? = nil,
        maxLimit: Int = 50,
        maxLookbackHours: Int? = nil,
        protections: AgentProtectionFlags = AgentProtectionFlags(),
        blockedWords: [String] = [],
        appOverrides: [String: AgentAppPolicyOverride] = [:],
        includeSyncedContacts: Bool = false
    ) {
        self.schemaVersion = schemaVersion
        self.enabled = enabled
        self.allowedApps = allowedApps
        self.allowedWorkspaceIDs = allowedWorkspaceIDs
        self.maxLimit = max(1, min(maxLimit, 200))
        if let maxLookbackHours {
            self.maxLookbackHours = maxLookbackHours > 0 ? maxLookbackHours : nil
        } else {
            self.maxLookbackHours = nil
        }
        self.protections = protections
        self.blockedWords = blockedWords
        var normalizedOverrides: [String: AgentAppPolicyOverride] = [:]
        for (app, override) in appOverrides {
            let key = SyncLogicalKey.canonicalAppName(app)
            if !key.isEmpty {
                normalizedOverrides[key] = override
            }
        }
        self.appOverrides = normalizedOverrides
        self.includeSyncedContacts = includeSyncedContacts
    }

    /// Secure default-deny v2 policy for fresh installations:
    /// disabled, empty allowlist (`[]`), 7-day lookback, 25/page, all local protections enabled.
    public static func defaultSecure(enabled: Bool = false) -> AgentReadPolicy {
        AgentReadPolicy(
            schemaVersion: currentSchemaVersion,
            enabled: enabled,
            allowedApps: [],
            allowedWorkspaceIDs: nil,
            maxLimit: 25,
            maxLookbackHours: 168,
            protections: AgentProtectionFlags(),
            blockedWords: [],
            appOverrides: [:]
        )
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case enabled
        case allowedApps
        case allowedWorkspaceIDs
        case maxLimit
        case maxLookbackHours
        case protections
        case blockedWords
        case appOverrides
        case includeSyncedContacts
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        self.schemaVersion = decodedVersion
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        self.allowedApps = try c.decodeIfPresent(Set<String>.self, forKey: .allowedApps)
        self.allowedWorkspaceIDs = try c.decodeIfPresent(Set<String>.self, forKey: .allowedWorkspaceIDs)
        let rawMax = try c.decodeIfPresent(Int.self, forKey: .maxLimit) ?? (decodedVersion >= 2 ? 25 : 50)
        self.maxLimit = max(1, min(rawMax, 200))
        if let rawHours = try c.decodeIfPresent(Int.self, forKey: .maxLookbackHours), rawHours > 0 {
            self.maxLookbackHours = rawHours
        } else {
            self.maxLookbackHours = nil
        }
        self.protections = try c.decodeIfPresent(AgentProtectionFlags.self, forKey: .protections)
            ?? AgentProtectionFlags()
        self.blockedWords = try c.decodeIfPresent([String].self, forKey: .blockedWords) ?? []
        let rawOverrides = try c.decodeIfPresent([String: AgentAppPolicyOverride].self, forKey: .appOverrides) ?? [:]
        var normalized: [String: AgentAppPolicyOverride] = [:]
        for (app, ov) in rawOverrides {
            let key = SyncLogicalKey.canonicalAppName(app)
            if !key.isEmpty { normalized[key] = ov }
        }
        self.appOverrides = normalized
        self.includeSyncedContacts = try c.decodeIfPresent(Bool.self, forKey: .includeSyncedContacts) ?? false
    }

    public var canonicalAllowedApps: Set<String>? {
        allowedApps.map { apps in
            Set(apps.map(SyncLogicalKey.canonicalAppName).filter { !$0.isEmpty })
        }
    }

    public func isAppAllowed(_ appName: String) -> Bool {
        let key = SyncLogicalKey.canonicalAppName(appName)
        guard !key.isEmpty else { return false }
        guard let canonical = canonicalAllowedApps else { return true }
        return canonical.contains(key)
    }

    public mutating func setAppAllowed(_ appName: String, allowed: Bool, allKnownApps: [String] = []) {
        let trimmed = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var current: Set<String>
        if let existing = allowedApps {
            current = existing
        } else if !allowed {
            current = Set(
                allKnownApps
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            )
        } else {
            current = []
        }
        if allowed {
            current.insert(trimmed)
        } else {
            let targetKey = SyncLogicalKey.canonicalAppName(trimmed)
            current = Set(current.filter { SyncLogicalKey.canonicalAppName($0) != targetKey })
        }
        allowedApps = current
        schemaVersion = Self.currentSchemaVersion
    }

    public func appOverride(forApp appName: String) -> AgentAppPolicyOverride? {
        appOverrides[SyncLogicalKey.canonicalAppName(appName)]
    }

    public mutating func setAppOverride(_ override: AgentAppPolicyOverride, forApp appName: String) {
        let key = SyncLogicalKey.canonicalAppName(appName)
        guard !key.isEmpty else { return }
        appOverrides[key] = override
        schemaVersion = Self.currentSchemaVersion
    }

    public func effectiveFields(forApp appName: String) -> AgentAppFieldVisibility {
        appOverride(forApp: appName)?.fields ?? .all
    }

    public func effectiveProtections(forApp appName: String) -> AgentProtectionFlags {
        guard let override = appOverride(forApp: appName) else { return protections }
        switch override.protectionMode {
        case .global:
            return protections
        case .custom:
            return override.customProtections ?? protections
        }
    }

    public func effectiveBlockedWords(forApp appName: String) -> [String] {
        guard let override = appOverride(forApp: appName) else { return blockedWords }
        switch override.protectionMode {
        case .global:
            return blockedWords
        case .custom:
            var result: [String] = []
            if override.includeGlobalBlockedWords {
                let ignored = Set(override.ignoredGlobalBlockedWords.map { $0.lowercased() })
                for word in blockedWords where !ignored.contains(word.lowercased()) {
                    result.append(word)
                }
            }
            for word in override.blockedWords where !result.contains(where: { $0.caseInsensitiveCompare(word) == .orderedSame }) {
                result.append(word)
            }
            return result
        }
    }
}

/// Persists explicit opt-in Local Agent Access policy (`agent-access.json`, mode `0600`).
/// Missing file defaults strictly to `AgentReadPolicy.defaultSecure(enabled: false)`.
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

    public static func defaultAuditDatabaseURL() -> URL {
        defaultURL()
            .deletingLastPathComponent()
            .appendingPathComponent("mcp-audit.db")
    }

    public func load() throws -> AgentReadPolicy {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return AgentReadPolicy.defaultSecure(enabled: false)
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
        contractVersion: Int = 2,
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
    public var until: Double?
    public var cursorObservationID: Int64?
    public var order: InboxQuery.Order
    public var limit: Int

    public init(
        scope: AgentReadScope = .inbox(app: nil),
        readFilter: InboxQuery.ReadFilter = .all,
        search: String = "",
        workspaceID: String? = nil,
        since: Double? = nil,
        until: Double? = nil,
        cursorObservationID: Int64? = nil,
        order: InboxQuery.Order = .newestFirst,
        limit: Int = 25
    ) {
        self.scope = scope
        self.readFilter = readFilter
        self.search = search
        self.workspaceID = workspaceID
        self.since = since
        self.until = until
        self.cursorObservationID = cursorObservationID
        self.order = order
        self.limit = limit
    }
}

public struct AgentPagedEvaluatedResult: Equatable {
    public let allowed: [AgentEvaluatedItem]
    public let blocked: [AgentEvaluatedItem]
    public let pageSize: Int
    public let hasMore: Bool
    public let nextCursor: String?

    public init(
        allowed: [AgentEvaluatedItem],
        blocked: [AgentEvaluatedItem],
        pageSize: Int,
        hasMore: Bool,
        nextCursor: String?
    ) {
        self.allowed = allowed
        self.blocked = blocked
        self.pageSize = pageSize
        self.hasMore = hasMore
        self.nextCursor = nextCursor
    }
}

/// Bounded, read-only query facade over `CaptureStore` shared by headless readers (#193/#317)
/// and UI layers. Enforces `spec/AgentReadBoundary.tla`:
/// - `HiddenNeverLeaksToAgent` across all scopes
/// - `EgressBlockedNeverLeaks` (fail-closed OTP/financial/keyword blocking)
/// - `AgentScopeRespected` (opt-in gate, default-deny app allowlist, lookback window, workspace scope, maxLimit)
/// - `ReadOnlyAgentCannotMutateCore` (exposes zero write methods)
public final class NotifdexReadService {
    public let store: CaptureStore
    public let policy: AgentReadPolicy

    public init(store: CaptureStore, policy: AgentReadPolicy = AgentReadPolicy.defaultSecure()) {
        self.store = store
        self.policy = policy
    }

    public func query(_ request: AgentReadQuery, now: Double = Date().timeIntervalSince1970) throws -> [HybridInboxItem] {
        try queryEvaluated(request, now: now).allowed.map(\.item)
    }

    public func queryEvaluated(
        _ request: AgentReadQuery,
        now: Double = Date().timeIntervalSince1970
    ) throws -> AgentPagedEvaluatedResult {
        let boundedLimit = max(1, min(request.limit, policy.maxLimit))
        guard policy.enabled else {
            return AgentPagedEvaluatedResult(allowed: [], blocked: [], pageSize: boundedLimit, hasMore: false, nextCursor: nil)
        }

        let canonicalAllowed = policy.canonicalAllowedApps
        if let canonicalAllowed, canonicalAllowed.isEmpty {
            return AgentPagedEvaluatedResult(allowed: [], blocked: [], pageSize: boundedLimit, hasMore: false, nextCursor: nil)
        }

        if let requestedWorkspace = request.workspaceID,
           let allowedWorkspaces = policy.allowedWorkspaceIDs,
           !allowedWorkspaces.contains(requestedWorkspace) {
            return AgentPagedEvaluatedResult(allowed: [], blocked: [], pageSize: boundedLimit, hasMore: false, nextCursor: nil)
        }

        let inboxScope: InboxQuery.Scope
        switch request.scope {
        case .inbox(let app):
            if let app, let canonicalAllowed, !canonicalAllowed.contains(SyncLogicalKey.canonicalAppName(app)) {
                return AgentPagedEvaluatedResult(allowed: [], blocked: [], pageSize: boundedLimit, hasMore: false, nextCursor: nil)
            }
            inboxScope = .inbox(app: app, saved: false)
        case .flagged(let app):
            if let app, let canonicalAllowed, !canonicalAllowed.contains(SyncLogicalKey.canonicalAppName(app)) {
                return AgentPagedEvaluatedResult(allowed: [], blocked: [], pageSize: boundedLimit, hasMore: false, nextCursor: nil)
            }
            inboxScope = .flagged(app: app)
        case .saved(let app):
            if let app, let canonicalAllowed, !canonicalAllowed.contains(SyncLogicalKey.canonicalAppName(app)) {
                return AgentPagedEvaluatedResult(allowed: [], blocked: [], pageSize: boundedLimit, hasMore: false, nextCursor: nil)
            }
            inboxScope = .inbox(app: app, saved: true)
        case .followUps:
            inboxScope = .followUps
        case .person(let personID):
            if let allowedWorkspaces = policy.allowedWorkspaceIDs {
                let memberships = try store.workspaceIDs(for: personID)
                if memberships.isDisjoint(with: allowedWorkspaces) {
                    return AgentPagedEvaluatedResult(allowed: [], blocked: [], pageSize: boundedLimit, hasMore: false, nextCursor: nil)
                }
            }
            inboxScope = .person(personID)
        }

        let fetchLimit = min(1000, max(boundedLimit * 6, 250))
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

        // Apply cursor positioning cleanly over deterministic collapsed ordering.
        let candidates: ArraySlice<HybridInboxItem>
        if let cursorID = request.cursorObservationID,
           let idx = collapsed.firstIndex(where: { $0.id == cursorID }) {
            let nextStart = collapsed.index(after: idx)
            candidates = nextStart < collapsed.endIndex ? collapsed[nextStart...] : []
        } else {
            candidates = collapsed[...]
        }

        var allowed: [AgentEvaluatedItem] = []
        var blocked: [AgentEvaluatedItem] = []
        var hasMore = false

        for item in candidates {
            if let allowedPersonIDs {
                guard let personID = item.primary.personID, allowedPersonIDs.contains(personID) else {
                    continue
                }
            }
            if let since = request.since, item.primary.capturedAt < since {
                continue
            }
            if let until = request.until, item.primary.capturedAt > until {
                continue
            }

            let decision = AgentEgressEvaluator.evaluate(item, policy: policy, now: now, enforceEnabledGate: true)
            switch decision {
            case .allowed:
                if allowed.count < boundedLimit {
                    allowed.append(AgentEvaluatedItem(item: item, decision: decision))
                } else {
                    hasMore = true
                    break
                }
            case .blocked:
                if blocked.count < 50 {
                    blocked.append(AgentEvaluatedItem(item: item, decision: decision))
                }
            }
            if hasMore { break }
        }

        let nextCursor = hasMore ? allowed.last.map { "obs_\($0.id)" } : nil
        return AgentPagedEvaluatedResult(
            allowed: allowed,
            blocked: blocked,
            pageSize: boundedLimit,
            hasMore: hasMore,
            nextCursor: nextCursor
        )
    }

    /// Read-only dry-run preview over recent notifications (including hidden/rule-filtered items)
    /// using the exact same `AgentEgressEvaluator` as runtime MCP, ignoring `policy.enabled` so
    /// users can edit and preview safely while access is paused.
    public func previewRecent(
        limit: Int = 120,
        now: Double = Date().timeIntervalSince1970
    ) throws -> [AgentEvaluatedItem] {
        let clamped = max(1, min(limit, 300))
        let visible = try store.collapsedInbox(
            InboxQuery(scope: .inbox(app: nil, saved: false), limit: clamped, order: .newestFirst),
            excludeHidden: false
        )
        let hidden = try store.collapsedInbox(
            InboxQuery(scope: .hidden(app: nil), limit: clamped, order: .newestFirst),
            excludeHidden: false
        )
        var seen = Set<Int64>()
        var combined: [HybridInboxItem] = []
        for item in (visible + hidden) {
            if seen.insert(item.id).inserted {
                combined.append(item)
            }
        }
        combined.sort {
            if $0.primary.capturedAt == $1.primary.capturedAt { return $0.id > $1.id }
            return $0.primary.capturedAt > $1.primary.capturedAt
        }
        return combined.prefix(clamped).map { item in
            let decision = AgentEgressEvaluator.evaluate(item, policy: policy, now: now, enforceEnabledGate: false)
            return AgentEvaluatedItem(item: item, decision: decision)
        }
    }

    public func followUps(limit: Int = 25, now: Double = Date().timeIntervalSince1970) throws -> [HybridInboxItem] {
        try query(AgentReadQuery(scope: .followUps, order: .oldestFirst, limit: limit), now: now)
    }

    public func people(in workspaceID: String? = nil) throws -> [PersonRecord] {
        guard policy.enabled else { return [] }
        if let canonicalAllowed = policy.canonicalAllowedApps, canonicalAllowed.isEmpty {
            return []
        }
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
            contractVersion: 2,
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
