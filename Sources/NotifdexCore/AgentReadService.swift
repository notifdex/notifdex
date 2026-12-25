import Foundation
import NotifdexArchive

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
    /// Independent default-deny per-provider archive access allowlist (e.g. `["github": true]`).
    /// Strictly decoupled from notification `allowedApps`: enabling an app in `allowedApps`
    /// MUST NEVER automatically grant archive access. Missing/absent keys always evaluate to `false`.
    public var archiveAccessEnabled: [String: Bool]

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
        includeSyncedContacts: Bool = false,
        archiveAccessEnabled: [String: Bool] = [:]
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
        self.archiveAccessEnabled = Self.normalizeArchiveAccess(archiveAccessEnabled)
    }

    /// Secure default-deny v2 policy for fresh installations:
    /// disabled, empty allowlist (`[]`), empty archive allowlist (`[:]`), 7-day lookback, 25/page, all local protections enabled.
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
            appOverrides: [:],
            archiveAccessEnabled: [:]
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
        case archiveAccessEnabled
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
        let rawArchiveAccess = try c.decodeIfPresent([String: Bool].self, forKey: .archiveAccessEnabled) ?? [:]
        self.archiveAccessEnabled = Self.normalizeArchiveAccess(rawArchiveAccess)
    }

    public static func normalizeArchiveProviderID(_ providerID: String) -> String {
        providerID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static func normalizeArchiveAccess(_ raw: [String: Bool]) -> [String: Bool] {
        var normalized: [String: Bool] = [:]
        for (provider, isEnabled) in raw {
            let key = normalizeArchiveProviderID(provider)
            guard !key.isEmpty else { continue }
            normalized[key] = isEnabled
        }
        return normalized
    }

    /// Fail-closed check for connector archive access.
    /// Requires both the global local-agent kill-switch (`enabled == true`) AND an explicit
    /// `archiveAccessEnabled[normalizedProvider] == true`. Never inherits from `allowedApps`.
    public func isArchiveAccessEnabled(forProvider providerID: String) -> Bool {
        guard enabled else { return false }
        let key = Self.normalizeArchiveProviderID(providerID)
        guard !key.isEmpty else { return false }
        return archiveAccessEnabled[key] == true
    }

    public mutating func setArchiveAccessEnabled(_ isEnabled: Bool, forProvider providerID: String) {
        let key = Self.normalizeArchiveProviderID(providerID)
        guard !key.isEmpty else { return }
        archiveAccessEnabled[key] = isEnabled
        schemaVersion = Self.currentSchemaVersion
    }

    public var enabledArchiveProviders: Set<String> {
        guard enabled else { return [] }
        return Set(archiveAccessEnabled.compactMap { key, value in
            let normalized = Self.normalizeArchiveProviderID(key)
            return (!normalized.isEmpty && value) ? normalized : nil
        })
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

    public static func defaultArchiveDatabaseURL() -> URL {
        defaultURL()
            .deletingLastPathComponent()
            .appendingPathComponent("archive.sqlite")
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

// MARK: - Archive Egress Firewall, Limits & DTOs (Issue #435)

public enum ArchiveEgressLimits {
    public static let defaultListLimit = 25
    public static let hardMaxListLimit = 50
    public static let defaultMaxMessages = 20
    public static let hardMaxMessages = 50
    public static let defaultMaxChars = 8_000
    public static let hardMaxChars = 16_000
    public static let maxSubjectChars = 200
    public static let maxPreviewChars = 280
    public static let truncationMarker = " [truncated]"
}

public enum AgentArchiveAccessError: Error, LocalizedError, Equatable, Sendable {
    case agentAccessDisabled
    case archiveAccessDisabled(providerID: String?)
    case invalidArguments(String)
    case conversationNotFound

    public var ruleID: String {
        switch self {
        case .agentAccessDisabled:
            return "policy:disabled"
        case .archiveAccessDisabled:
            return "policy:archive_access_denied"
        case .invalidArguments:
            return "validation:invalid_arguments"
        case .conversationNotFound:
            return "archive:not_found"
        }
    }

    public var errorDescription: String? {
        switch self {
        case .agentAccessDisabled:
            return "Read-only local agent access is disabled in Notifdex. Enable it in Notifdex → Agents to allow read-only queries."
        case .archiveAccessDisabled(let providerID):
            if let providerID, !providerID.isEmpty {
                let safeProvider = SafeErrorFormatter.sanitizeIdentifierToken(providerID)
                return "Archive access for provider '\(safeProvider)' is disabled (default-deny). Enable archive access for '\(safeProvider)' in Notifdex privacy settings."
            }
            return "Archive access is disabled for all providers (default-deny). Enable archive access for a specific provider in Notifdex privacy settings."
        case .invalidArguments(let detail):
            return detail
        case .conversationNotFound:
            return "No matching archive conversation was found."
        }
    }
}

public struct AgentArchiveParticipantDTO: Codable, Equatable, Sendable {
    public let displayName: String
    public let handle: String?

    public init(displayName: String, handle: String?) {
        self.displayName = displayName
        self.handle = handle
    }
}

public struct AgentArchiveConversationDTO: Codable, Equatable, Sendable {
    public let conversationID: String
    public let providerID: String
    public let appID: String
    public let subject: String?
    public let lastMessageAt: Double
    public let lastMessageAtISO: String
    public let isGroup: Bool
    public let messageCount: Int
    public let latestMessagePreview: String?
    public let latestSenderHandle: String?
    public let participantCount: Int
    public let participants: [AgentArchiveParticipantDTO]
    public let redactions: [String]?
    public let truncated: Bool
    public let untrustedArchiveContent: Bool

    public init(
        conversationID: String,
        providerID: String,
        appID: String,
        subject: String?,
        lastMessageAt: Double,
        lastMessageAtISO: String,
        isGroup: Bool,
        messageCount: Int,
        latestMessagePreview: String?,
        latestSenderHandle: String?,
        participantCount: Int,
        participants: [AgentArchiveParticipantDTO],
        redactions: [String]?,
        truncated: Bool,
        untrustedArchiveContent: Bool = true
    ) {
        self.conversationID = conversationID
        self.providerID = providerID
        self.appID = appID
        self.subject = subject
        self.lastMessageAt = lastMessageAt
        self.lastMessageAtISO = lastMessageAtISO
        self.isGroup = isGroup
        self.messageCount = messageCount
        self.latestMessagePreview = latestMessagePreview
        self.latestSenderHandle = latestSenderHandle
        self.participantCount = participantCount
        self.participants = participants
        self.redactions = redactions
        self.truncated = truncated
        self.untrustedArchiveContent = untrustedArchiveContent
    }
}

extension AgentArchiveConversationDTO: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "AgentArchiveConversationDTO(providerID: \(providerID), messageCount: \(messageCount), truncated: \(truncated), content: <redacted>)"
    }
    public var debugDescription: String { description }
}

public struct AgentArchiveConversationPage: Codable, Equatable, Sendable {
    public let items: [AgentArchiveConversationDTO]
    public let pageSize: Int
    public let hasMore: Bool
    public let nextCursor: String?
    public let truncated: Bool
    public let untrustedArchiveContent: Bool

    public init(
        items: [AgentArchiveConversationDTO],
        pageSize: Int,
        hasMore: Bool,
        nextCursor: String?,
        truncated: Bool,
        untrustedArchiveContent: Bool = true
    ) {
        self.items = items
        self.pageSize = pageSize
        self.hasMore = hasMore
        self.nextCursor = nextCursor
        self.truncated = truncated
        self.untrustedArchiveContent = untrustedArchiveContent
    }
}

extension AgentArchiveConversationPage: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "AgentArchiveConversationPage(count: \(items.count), pageSize: \(pageSize), hasMore: \(hasMore), truncated: \(truncated))"
    }
    public var debugDescription: String { description }
}

public struct AgentArchiveMessageDTO: Codable, Equatable, Sendable {
    public let messageID: String
    public let direction: String
    public let sourceTier: String
    public let senderHandle: String?
    public let body: String
    public let sentAt: Double
    public let sentAtISO: String
    public let redactions: [String]?
    public let truncated: Bool
    public let untrustedArchiveContent: Bool

    public init(
        messageID: String,
        direction: String,
        sourceTier: String,
        senderHandle: String?,
        body: String,
        sentAt: Double,
        sentAtISO: String,
        redactions: [String]?,
        truncated: Bool,
        untrustedArchiveContent: Bool = true
    ) {
        self.messageID = messageID
        self.direction = direction
        self.sourceTier = sourceTier
        self.senderHandle = senderHandle
        self.body = body
        self.sentAt = sentAt
        self.sentAtISO = sentAtISO
        self.redactions = redactions
        self.truncated = truncated
        self.untrustedArchiveContent = untrustedArchiveContent
    }
}

extension AgentArchiveMessageDTO: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "AgentArchiveMessageDTO(direction: \(direction), sentAt: \(Int64(sentAt)), truncated: \(truncated), content: <redacted>)"
    }
    public var debugDescription: String { description }
}

public struct AgentArchiveThread: Codable, Equatable, Sendable {
    public let conversationID: String
    public let providerID: String
    public let appID: String
    public let subject: String?
    public let lastMessageAt: Double
    public let lastMessageAtISO: String
    public let isGroup: Bool
    public let participantCount: Int
    public let participants: [AgentArchiveParticipantDTO]
    public let messages: [AgentArchiveMessageDTO]
    public let matchedObservationID: Int64?
    public let totalReturnedChars: Int
    public let maxMessagesApplied: Int
    public let maxCharsApplied: Int
    public let truncated: Bool
    public let truncatedByMessageLimit: Bool
    public let truncatedByCharLimit: Bool
    public let redactions: [String]?
    public let blockedMessageCount: Int
    public let untrustedArchiveContent: Bool

    public init(
        conversationID: String,
        providerID: String,
        appID: String,
        subject: String?,
        lastMessageAt: Double,
        lastMessageAtISO: String,
        isGroup: Bool,
        participantCount: Int,
        participants: [AgentArchiveParticipantDTO],
        messages: [AgentArchiveMessageDTO],
        matchedObservationID: Int64?,
        totalReturnedChars: Int,
        maxMessagesApplied: Int,
        maxCharsApplied: Int,
        truncated: Bool,
        truncatedByMessageLimit: Bool,
        truncatedByCharLimit: Bool,
        redactions: [String]?,
        blockedMessageCount: Int,
        untrustedArchiveContent: Bool = true
    ) {
        self.conversationID = conversationID
        self.providerID = providerID
        self.appID = appID
        self.subject = subject
        self.lastMessageAt = lastMessageAt
        self.lastMessageAtISO = lastMessageAtISO
        self.isGroup = isGroup
        self.participantCount = participantCount
        self.participants = participants
        self.messages = messages
        self.matchedObservationID = matchedObservationID
        self.totalReturnedChars = totalReturnedChars
        self.maxMessagesApplied = maxMessagesApplied
        self.maxCharsApplied = maxCharsApplied
        self.truncated = truncated
        self.truncatedByMessageLimit = truncatedByMessageLimit
        self.truncatedByCharLimit = truncatedByCharLimit
        self.redactions = redactions
        self.blockedMessageCount = blockedMessageCount
        self.untrustedArchiveContent = untrustedArchiveContent
    }
}

extension AgentArchiveThread: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "AgentArchiveThread(providerID: \(providerID), messages: \(messages.count), totalReturnedChars: \(totalReturnedChars), truncated: \(truncated), content: <redacted>)"
    }
    public var debugDescription: String { description }
}

/// Deterministic archive content firewall that chains secret/PAT/token/OTP stripping,
/// `AgentEgressEvaluator` redaction & blocked-word checks, bounded character truncation,
/// and prompt-injection-resistant untrusted-content delimiters.
public enum ArchiveContentFirewall {
    public static let untrustedContentStartDelimiter = "<<<UNTRUSTED_ARCHIVE_CONTENT>>>"
    public static let untrustedContentEndDelimiter = "<<<END_UNTRUSTED_ARCHIVE_CONTENT>>>"

    private static let pemPrivateKeyRegex = try? NSRegularExpression(
        pattern: #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----"#
    )
    private static let githubTokenRegex = try? NSRegularExpression(
        pattern: #"\b(?:gh[pousr]_[A-Za-z0-9_]{20,255}|github_pat_[A-Za-z0-9_]{20,255})\b"#
    )
    private static let providerTokenRegex = try? NSRegularExpression(
        pattern: #"\b(?:glpat-[A-Za-z0-9_\-]{16,}|xox[baprs]-[A-Za-z0-9\-]{10,}|sk-(?:proj-|ant-|live-|test-)?[A-Za-z0-9_\-]{16,}|(?:AKIA|ASIA)[0-9A-Z]{16}|AIza[0-9A-Za-z_\-]{30,})\b"#
    )
    private static let jwtRegex = try? NSRegularExpression(
        pattern: #"\beyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\b"#
    )
    private static let authHeaderRegex = try? NSRegularExpression(
        pattern: #"(?i)\bAuthorization\s*:\s*(?:Bearer|Basic|Token)\s+[A-Za-z0-9._~+/=\-]{8,}"#
    )
    private static let bearerTokenRegex = try? NSRegularExpression(
        pattern: #"(?i)\bBearer\s+[A-Za-z0-9._~+/=\-]{8,}\b"#
    )
    private static let keyValueSecretRegex = try? NSRegularExpression(
        pattern: #"(?i)\b(?:api[-_]?key|access[-_]?token|auth[-_]?token|refresh[-_]?token|secret[-_]?key|client[-_]?secret|private[-_]?key|password|passwd|bearer[-_]?token|secret)\s*[:=]\s*["']?[A-Za-z0-9._~+/=\-]{8,}["']?"#
    )
    private static let otpCueRegex = try? NSRegularExpression(
        pattern: #"(?i)\b(verification\s+code|security\s+code|login\s+code|sign-?in\s+code|one-?time\s+(?:password|passcode|code)|passcode|2fa|otp|two-?factor|auth(?:entication)?\s+code|c[óo]digo|验证码|認証コード)\b"#
    )
    private static let otpDigitsRegex = try? NSRegularExpression(
        pattern: #"\b(?:\d{4,8}|\d{3}[\s-]\d{3})\b"#
    )
    private static let financialCueRegex = try? NSRegularExpression(
        pattern: #"(?i)(charge\s+of\s+\$|payment\s+of\s+\$|withdrawal\s+of\s+\$|card\s+ending\s+in\s+\d{4}|balance\s*:|wire\s+transfer|direct\s+deposit|statement\s+ready|transaction\s+alert|declined\s+at\s+)"#
    )

    public struct SanitizedText: Equatable, Sendable {
        public let text: String
        public let redactionLabels: [String]
        public let redactionRuleIDs: [String]
        public let blockedByPolicy: Bool
        public let blockRuleID: String?
    }

    /// Runs fail-closed archive redaction: PEM private keys, PATs/API tokens, Bearer/Authorization
    /// headers, generic secret assignments, OTP/2FA codes, and `AgentEgressEvaluator.redact`.
    public static func sanitize(
        _ rawText: String,
        policy: AgentReadPolicy,
        extraOTPCuePresent: Bool = false
    ) -> SanitizedText {
        guard !rawText.isEmpty else {
            return SanitizedText(text: "", redactionLabels: [], redactionRuleIDs: [], blockedByPolicy: false, blockRuleID: nil)
        }

        // Check user-configured global blocked words first (fail closed).
        let lowered = rawText.lowercased()
        for word in policy.blockedWords {
            if AgentEgressEvaluator.matchesBlockedWord(lowered, rule: word) {
                return SanitizedText(
                    text: "[blocked by keyword policy]",
                    redactionLabels: ["Blocked word"],
                    redactionRuleIDs: ["filter:keyword"],
                    blockedByPolicy: true,
                    blockRuleID: "filter:keyword"
                )
            }
        }

        // Check financial alert blocking when enabled.
        if policy.protections.blockFinancialAlerts {
            guard let finRegex = financialCueRegex else {
                return SanitizedText(
                    text: "[blocked by financial alert policy]",
                    redactionLabels: ["Financial alert blocked"],
                    redactionRuleIDs: ["filter:financial"],
                    blockedByPolicy: true,
                    blockRuleID: "filter:financial"
                )
            }
            let nsRange = NSRange(rawText.startIndex..<rawText.endIndex, in: rawText)
            if finRegex.firstMatch(in: rawText, range: nsRange) != nil {
                return SanitizedText(
                    text: "[blocked by financial alert policy]",
                    redactionLabels: ["Financial alert blocked"],
                    redactionRuleIDs: ["filter:financial"],
                    blockedByPolicy: true,
                    blockRuleID: "filter:financial"
                )
            }
        }

        var out = rawText
        var labels: [String] = []
        var ruleIDs: [String] = []

        func appendTag(_ label: String, ruleID: String) {
            if !labels.contains(label) { labels.append(label) }
            if !ruleIDs.contains(ruleID) { ruleIDs.append(ruleID) }
        }

        // Always scrub hard credentials & tokens before egress (defense-in-depth).
        let credentialRules: [(NSRegularExpression?, String, String, String)] = [
            (pemPrivateKeyRegex, "[secret redacted]", "Secret redacted", "redact:secret"),
            (githubTokenRegex, "[token redacted]", "Token redacted", "redact:token"),
            (providerTokenRegex, "[token redacted]", "Token redacted", "redact:token"),
            (jwtRegex, "[token redacted]", "Token redacted", "redact:token"),
            (authHeaderRegex, "Authorization: [token redacted]", "Token redacted", "redact:token"),
            (bearerTokenRegex, "Bearer [token redacted]", "Token redacted", "redact:token"),
            (keyValueSecretRegex, "[secret redacted]", "Secret redacted", "redact:secret")
        ]

        for (regex, replacement, label, ruleID) in credentialRules {
            guard let regex else {
                // Fail closed if any security regex failed to compile.
                return SanitizedText(
                    text: "[redacted]",
                    redactionLabels: ["Secret redacted"],
                    redactionRuleIDs: ["redact:fail_closed"],
                    blockedByPolicy: false,
                    blockRuleID: nil
                )
            }
            let (next, changed) = replaceMatches(in: out, regex: regex, replacement: replacement)
            if changed {
                out = next
                appendTag(label, ruleID: ruleID)
            }
        }

        // Apply shared AgentEgressEvaluator redaction (magic links, cards, SSNs, emails, phones)
        // before OTP digit scrubbing so phone numbers, SSNs, and card digits are classified accurately.
        let egressRedacted = AgentEgressEvaluator.redact(out, flags: policy.protections)
        out = egressRedacted.text
        for label in egressRedacted.labels {
            let mappedRuleID: String
            switch label.lowercased() {
            case let s where s.contains("link"): mappedRuleID = "redact:link"
            case let s where s.contains("card"): mappedRuleID = "redact:card"
            case let s where s.contains("ssn"): mappedRuleID = "redact:ssn"
            case let s where s.contains("email"): mappedRuleID = "redact:email"
            case let s where s.contains("phone"): mappedRuleID = "redact:phone"
            default: mappedRuleID = "redact:egress"
            }
            appendTag(label, ruleID: mappedRuleID)
        }

        // Scrub OTP / 2FA codes when blockOTPCodes is active.
        if policy.protections.blockOTPCodes {
            guard let cueRegex = otpCueRegex, let digitsRegex = otpDigitsRegex else {
                return SanitizedText(
                    text: "[otp redacted]",
                    redactionLabels: ["OTP redacted"],
                    redactionRuleIDs: ["redact:otp"],
                    blockedByPolicy: false,
                    blockRuleID: nil
                )
            }
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            let hasCue = extraOTPCuePresent || cueRegex.firstMatch(in: out, range: range) != nil
            if hasCue {
                let (next, changed) = replaceMatches(in: out, regex: digitsRegex, replacement: "[otp redacted]")
                if changed {
                    out = next
                    appendTag("OTP redacted", ruleID: "redact:otp")
                }
            }
        }

        return SanitizedText(
            text: out,
            redactionLabels: labels,
            redactionRuleIDs: ruleIDs,
            blockedByPolicy: false,
            blockRuleID: nil
        )
    }

    public static func containsOTPCue(_ text: String) -> Bool {
        guard !text.isEmpty, let cueRegex = otpCueRegex else { return false }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return cueRegex.firstMatch(in: text, range: range) != nil
    }

    public static func truncate(_ text: String, maxChars: Int) -> (text: String, truncated: Bool) {
        let cap = max(0, maxChars)
        if text.count <= cap {
            return (text, false)
        }
        guard cap > 0 else { return ("", true) }
        let marker = ArchiveEgressLimits.truncationMarker
        if cap > marker.count {
            return (String(text.prefix(cap - marker.count)) + marker, true)
        }
        return (String(text.prefix(cap)), true)
    }

    /// Wraps untrusted archive text in explicit prompt-injection delimiters,
    /// neutralizing any embedded copies of the delimiter tokens first.
    public static func wrapUntrustedContent(_ text: String) -> String {
        let neutralized = text
            .replacingOccurrences(of: untrustedContentStartDelimiter, with: "[delimiter removed]")
            .replacingOccurrences(of: untrustedContentEndDelimiter, with: "[delimiter removed]")
        return "\(untrustedContentStartDelimiter)\n\(neutralized)\n\(untrustedContentEndDelimiter)"
    }

    private static func replaceMatches(
        in input: String,
        regex: NSRegularExpression,
        replacement: String
    ) -> (String, Bool) {
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        guard regex.firstMatch(in: input, range: range) != nil else {
            return (input, false)
        }
        let replaced = regex.stringByReplacingMatches(in: input, range: range, withTemplate: replacement)
        return (replaced, replaced != input)
    }
}

/// Bounded, read-only query facade over `CaptureStore` (and optional read-only `ArchiveStore`)
/// shared by headless readers (#193/#317/#435) and UI layers. Enforces `spec/AgentReadBoundary.tla`:
/// - `HiddenNeverLeaksToAgent` across all scopes
/// - `EgressBlockedNeverLeaks` (fail-closed OTP/financial/keyword blocking)
/// - `AgentScopeRespected` (opt-in gate, default-deny app allowlist, independent archive allowlist, lookback window, workspace scope, maxLimit)
/// - `ReadOnlyAgentCannotMutateCore` (exposes zero write methods)
public final class NotifdexReadService {
    public let store: CaptureStore
    public let policy: AgentReadPolicy
    public let archiveStore: ArchiveStore?
    public let archiveDatabasePath: String?
    public let auditStore: MCPAuditStore?

    public init(
        store: CaptureStore,
        policy: AgentReadPolicy = AgentReadPolicy.defaultSecure(),
        archiveStore: ArchiveStore? = nil,
        archiveDatabasePath: String? = nil,
        auditStore: MCPAuditStore? = nil
    ) {
        self.store = store
        self.policy = policy
        self.archiveStore = archiveStore
        self.archiveDatabasePath = archiveDatabasePath
        self.auditStore = auditStore
    }

    public convenience init(
        store: CaptureStore,
        policy: AgentReadPolicy = AgentReadPolicy.defaultSecure(),
        archiveDatabaseURL: URL?,
        auditStore: MCPAuditStore? = nil
    ) {
        self.init(
            store: store,
            policy: policy,
            archiveStore: nil,
            archiveDatabasePath: archiveDatabaseURL?.path,
            auditStore: auditStore
        )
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

    // MARK: - Read-Only Archive Queries (Issue #435)

    /// Lists bounded, paginated, redacted conversations from `archive.sqlite` (read-only WAL).
    /// Enforces `policy.enabled` AND independent default-deny `policy.isArchiveAccessEnabled(forProvider:)`.
    /// Never inherits permission from notification `allowedApps`.
    public func listConversations(
        providerID: String? = nil,
        limit: Int = ArchiveEgressLimits.defaultListLimit,
        cursor: String? = nil,
        clientName: String = "MCP Client",
        now: Double = Date().timeIntervalSince1970
    ) throws -> AgentArchiveConversationPage {
        let boundedLimit = max(1, min(limit, min(policy.maxLimit, ArchiveEgressLimits.hardMaxListLimit)))
        let trimmedProvider = providerID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let requestedProvider: String? = (trimmedProvider?.isEmpty == false)
            ? AgentReadPolicy.normalizeArchiveProviderID(trimmedProvider!)
            : nil
        let safeProviderToken = requestedProvider.map { SafeErrorFormatter.sanitizeIdentifierToken($0) }
        let argsSummary = Self.archiveListArgsSummary(
            providerToken: safeProviderToken,
            limit: boundedLimit,
            hasCursor: cursor?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        )

        guard policy.enabled else {
            recordArchiveAudit(
                now: now,
                clientName: clientName,
                toolName: "list_conversations",
                argsSummary: argsSummary,
                events: [MCPAuditEventRecord(
                    appLabel: safeProviderToken.map { "archive:\($0)" } ?? "archive",
                    decision: .blocked,
                    ruleID: "policy:disabled",
                    detail: "Archive read blocked: local agent access disabled"
                )]
            )
            throw AgentArchiveAccessError.agentAccessDisabled
        }

        if let requestedProvider {
            guard policy.isArchiveAccessEnabled(forProvider: requestedProvider) else {
                recordArchiveAudit(
                    now: now,
                    clientName: clientName,
                    toolName: "list_conversations",
                    argsSummary: argsSummary,
                    events: [MCPAuditEventRecord(
                        appLabel: "archive:\(safeProviderToken ?? "unknown")",
                        decision: .blocked,
                        ruleID: "policy:archive_access_denied",
                        detail: "Archive access denied for provider (default-deny)"
                    )]
                )
                throw AgentArchiveAccessError.archiveAccessDisabled(providerID: safeProviderToken)
            }
        } else if policy.enabledArchiveProviders.isEmpty {
            recordArchiveAudit(
                now: now,
                clientName: clientName,
                toolName: "list_conversations",
                argsSummary: argsSummary,
                events: [MCPAuditEventRecord(
                    appLabel: "archive",
                    decision: .blocked,
                    ruleID: "policy:archive_access_denied",
                    detail: "Archive access denied: no providers enabled (default-deny)"
                )]
            )
            throw AgentArchiveAccessError.archiveAccessDisabled(providerID: nil)
        }

        return try withReadOnlyArchiveStore { archive in
            guard let archive else {
                recordArchiveAudit(
                    now: now,
                    clientName: clientName,
                    toolName: "list_conversations",
                    argsSummary: argsSummary,
                    events: [MCPAuditEventRecord(
                        appLabel: safeProviderToken.map { "archive:\($0)" } ?? "archive",
                        decision: .shared,
                        ruleID: "policy:archive_allowlisted",
                        detail: "Listed 0 conversation(s) (archive unavailable)"
                    )]
                )
                return AgentArchiveConversationPage(
                    items: [],
                    pageSize: boundedLimit,
                    hasMore: false,
                    nextCursor: nil,
                    truncated: false
                )
            }

            let allAccounts = try archive.listAccounts(providerID: nil)
            let allowedAccounts = allAccounts.filter { account in
                let normalized = AgentReadPolicy.normalizeArchiveProviderID(account.providerID)
                guard policy.isArchiveAccessEnabled(forProvider: normalized) else { return false }
                if let requestedProvider {
                    return normalized == requestedProvider
                }
                return true
            }

            var accountProviderByID: [String: String] = [:]
            for account in allowedAccounts {
                accountProviderByID[account.accountID] = AgentReadPolicy.normalizeArchiveProviderID(account.providerID)
            }

            var summaries: [ArchiveConversationSummary] = []
            for account in allowedAccounts {
                let perAccount = try archive.listConversations(accountID: account.accountID, appID: nil, limit: 500)
                summaries.append(contentsOf: perAccount)
            }

            // Deterministic ordering across accounts: newest lastMessageAt first, tie-break by conversationID.
            summaries.sort { lhs, rhs in
                if lhs.conversation.lastMessageAt != rhs.conversation.lastMessageAt {
                    return lhs.conversation.lastMessageAt > rhs.conversation.lastMessageAt
                }
                return lhs.conversation.conversationID < rhs.conversation.conversationID
            }

            let cursorConvID = Self.parseConversationCursor(cursor)
            let candidates: ArraySlice<ArchiveConversationSummary>
            if let cursorConvID,
               let idx = summaries.firstIndex(where: { $0.conversation.conversationID == cursorConvID }) {
                let nextStart = summaries.index(after: idx)
                candidates = nextStart < summaries.endIndex ? summaries[nextStart...] : []
            } else {
                candidates = summaries[...]
            }

            let isoFormatter = ISO8601DateFormatter()
            var dtos: [AgentArchiveConversationDTO] = []
            var hasMore = false
            var anyTruncated = false
            var redactedCount = 0
            var allRuleIDs: [String] = []
            var observedProviders: Set<String> = []

            for summary in candidates {
                // Defense-in-depth provider verification per conversation.
                guard let provider = accountProviderByID[summary.conversation.accountID],
                      policy.isArchiveAccessEnabled(forProvider: provider) else {
                    continue
                }

                if dtos.count >= boundedLimit {
                    hasMore = true
                    break
                }

                observedProviders.insert(SafeErrorFormatter.sanitizeIdentifierToken(provider))

                let subjectRaw = summary.conversation.subject.trimmingCharacters(in: .whitespacesAndNewlines)
                let previewRaw = summary.latestMessagePreview?.trimmingCharacters(in: .whitespacesAndNewlines)
                let combinedCue = ArchiveContentFirewall.containsOTPCue(subjectRaw)
                    || ArchiveContentFirewall.containsOTPCue(previewRaw ?? "")

                var itemLabels: [String] = []
                var itemRuleIDs: [String] = []
                var itemTruncated = false

                let wrappedSubject: String?
                if !subjectRaw.isEmpty {
                    let sanitized = ArchiveContentFirewall.sanitize(subjectRaw, policy: policy, extraOTPCuePresent: combinedCue)
                    for l in sanitized.redactionLabels where !itemLabels.contains(l) { itemLabels.append(l) }
                    for r in sanitized.redactionRuleIDs where !itemRuleIDs.contains(r) { itemRuleIDs.append(r) }
                    let (bounded, wasTruncated) = ArchiveContentFirewall.truncate(sanitized.text, maxChars: ArchiveEgressLimits.maxSubjectChars)
                    if wasTruncated { itemTruncated = true }
                    wrappedSubject = ArchiveContentFirewall.wrapUntrustedContent(bounded)
                } else {
                    wrappedSubject = nil
                }

                let wrappedPreview: String?
                if let previewRaw, !previewRaw.isEmpty {
                    let sanitized = ArchiveContentFirewall.sanitize(previewRaw, policy: policy, extraOTPCuePresent: combinedCue)
                    for l in sanitized.redactionLabels where !itemLabels.contains(l) { itemLabels.append(l) }
                    for r in sanitized.redactionRuleIDs where !itemRuleIDs.contains(r) { itemRuleIDs.append(r) }
                    let (bounded, wasTruncated) = ArchiveContentFirewall.truncate(sanitized.text, maxChars: ArchiveEgressLimits.maxPreviewChars)
                    if wasTruncated { itemTruncated = true }
                    wrappedPreview = ArchiveContentFirewall.wrapUntrustedContent(bounded)
                } else {
                    wrappedPreview = nil
                }

                let (safeParticipants, safeLatestSender, contactsRedacted) = Self.redactArchiveParticipantsAndSender(
                    participants: summary.participants,
                    senderHandle: summary.latestSenderHandle,
                    policy: policy
                )
                if contactsRedacted {
                    if !itemLabels.contains("Contacts redacted") { itemLabels.append("Contacts redacted") }
                    if !itemRuleIDs.contains("redact:contacts") { itemRuleIDs.append("redact:contacts") }
                }

                if !itemLabels.isEmpty {
                    redactedCount += 1
                    for r in itemRuleIDs where !allRuleIDs.contains(r) { allRuleIDs.append(r) }
                }
                if itemTruncated { anyTruncated = true }

                dtos.append(AgentArchiveConversationDTO(
                    conversationID: summary.conversation.conversationID,
                    providerID: provider,
                    appID: summary.conversation.appID,
                    subject: wrappedSubject,
                    lastMessageAt: summary.conversation.lastMessageAt.timeIntervalSince1970,
                    lastMessageAtISO: isoFormatter.string(from: summary.conversation.lastMessageAt),
                    isGroup: summary.conversation.isGroup,
                    messageCount: summary.messageCount,
                    latestMessagePreview: wrappedPreview,
                    latestSenderHandle: safeLatestSender,
                    participantCount: summary.participants.count,
                    participants: safeParticipants,
                    redactions: itemLabels.isEmpty ? nil : itemLabels,
                    truncated: itemTruncated,
                    untrustedArchiveContent: true
                ))
            }

            let nextCursor = hasMore ? dtos.last.map { "conv_\($0.conversationID)" } : nil
            let auditAppLabel: String
            if let safeProviderToken {
                auditAppLabel = "archive:\(safeProviderToken)"
            } else if observedProviders.count == 1, let only = observedProviders.first {
                auditAppLabel = "archive:\(only)"
            } else {
                auditAppLabel = "archive"
            }

            recordArchiveAudit(
                now: now,
                clientName: clientName,
                toolName: "list_conversations",
                argsSummary: argsSummary,
                events: [MCPAuditEventRecord(
                    appLabel: auditAppLabel,
                    decision: redactedCount > 0 ? .redacted : .shared,
                    ruleID: redactedCount > 0 ? allRuleIDs.joined(separator: ",") : "policy:archive_allowlisted",
                    detail: "Listed \(dtos.count) conversation(s) (redacted=\(redactedCount), has_more=\(hasMore), truncated=\(anyTruncated))"
                )]
            )

            return AgentArchiveConversationPage(
                items: dtos,
                pageSize: boundedLimit,
                hasMore: hasMore,
                nextCursor: nextCursor,
                truncated: anyTruncated,
                untrustedArchiveContent: true
            )
        }
    }

    /// Fetches a bounded, redacted conversation thread from `archive.sqlite` (read-only WAL)
    /// by `conversationID` or linked `observationID` (via `observation_archive_links`).
    /// Resolves the owning account's `providerID` and verifies `policy.isArchiveAccessEnabled(forProvider:)`
    /// BEFORE returning any message data.
    public func getConversationThread(
        observationID: String? = nil,
        conversationID: String? = nil,
        maxMessages: Int = ArchiveEgressLimits.defaultMaxMessages,
        maxChars: Int = ArchiveEgressLimits.defaultMaxChars,
        clientName: String = "MCP Client",
        now: Double = Date().timeIntervalSince1970
    ) throws -> AgentArchiveThread {
        let effectiveMaxMessages = max(1, min(maxMessages, ArchiveEgressLimits.hardMaxMessages))
        let effectiveMaxChars = max(1, min(maxChars, ArchiveEgressLimits.hardMaxChars))

        let trimmedConvID = conversationID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasConvID = trimmedConvID?.isEmpty == false
        let trimmedObsID = observationID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasObsID = trimmedObsID?.isEmpty == false
        let parsedObsID = Self.parseObservationID(trimmedObsID)

        let lookupKind: String = hasConvID ? "conversation_id" : (hasObsID ? "observation_id" : "none")
        let argsSummary = "lookup: \(lookupKind) · max_messages: \(effectiveMaxMessages) · max_chars: \(effectiveMaxChars)"

        guard policy.enabled else {
            recordArchiveAudit(
                now: now,
                clientName: clientName,
                toolName: "get_conversation_thread",
                argsSummary: argsSummary,
                events: [MCPAuditEventRecord(
                    observationID: parsedObsID,
                    appLabel: "archive",
                    decision: .blocked,
                    ruleID: "policy:disabled",
                    detail: "Archive thread read blocked: local agent access disabled"
                )]
            )
            throw AgentArchiveAccessError.agentAccessDisabled
        }

        if !hasConvID && !hasObsID {
            recordArchiveAudit(
                now: now,
                clientName: clientName,
                toolName: "get_conversation_thread",
                argsSummary: argsSummary,
                events: [MCPAuditEventRecord(
                    appLabel: "archive",
                    decision: .blocked,
                    ruleID: "validation:invalid_arguments",
                    detail: "Missing required observation_id or conversation_id"
                )]
            )
            throw AgentArchiveAccessError.invalidArguments("Provide either 'conversation_id' or 'observation_id'.")
        }

        if !hasConvID && hasObsID && parsedObsID == nil {
            recordArchiveAudit(
                now: now,
                clientName: clientName,
                toolName: "get_conversation_thread",
                argsSummary: argsSummary,
                events: [MCPAuditEventRecord(
                    appLabel: "archive",
                    decision: .blocked,
                    ruleID: "validation:invalid_arguments",
                    detail: "Invalid observation_id format"
                )]
            )
            throw AgentArchiveAccessError.invalidArguments("Invalid 'observation_id' argument.")
        }

        // Fail closed before touching archive.sqlite when no archive providers are enabled at all
        // (prevents existence-oracle probing across disabled archives).
        if policy.enabledArchiveProviders.isEmpty {
            recordArchiveAudit(
                now: now,
                clientName: clientName,
                toolName: "get_conversation_thread",
                argsSummary: argsSummary,
                events: [MCPAuditEventRecord(
                    observationID: parsedObsID,
                    appLabel: "archive",
                    decision: .blocked,
                    ruleID: "policy:archive_access_denied",
                    detail: "Archive thread access denied: no providers enabled (default-deny)"
                )]
            )
            throw AgentArchiveAccessError.archiveAccessDisabled(providerID: nil)
        }

        return try withReadOnlyArchiveStore { archive in
            guard let archive else {
                recordArchiveAudit(
                    now: now,
                    clientName: clientName,
                    toolName: "get_conversation_thread",
                    argsSummary: argsSummary,
                    events: [MCPAuditEventRecord(
                        observationID: parsedObsID,
                        appLabel: "archive",
                        decision: .blocked,
                        ruleID: "archive:not_found",
                        detail: "Archive database unavailable"
                    )]
                )
                throw AgentArchiveAccessError.conversationNotFound
            }

            let fetchCount = effectiveMaxMessages + 1
            let resolvedThread: ArchiveThread?
            if let trimmedConvID, !trimmedConvID.isEmpty {
                resolvedThread = try archive.thread(forConversationID: trimmedConvID, maxMessages: fetchCount)
            } else if let parsedObsID {
                resolvedThread = try archive.thread(forObservationID: parsedObsID, maxMessages: fetchCount)
            } else {
                resolvedThread = nil
            }

            guard let thread = resolvedThread else {
                recordArchiveAudit(
                    now: now,
                    clientName: clientName,
                    toolName: "get_conversation_thread",
                    argsSummary: argsSummary,
                    events: [MCPAuditEventRecord(
                        observationID: parsedObsID,
                        appLabel: "archive",
                        decision: .blocked,
                        ruleID: "archive:not_found",
                        detail: "Archive conversation not found"
                    )]
                )
                throw AgentArchiveAccessError.conversationNotFound
            }

            // Resolve owning account's providerID and fail closed BEFORE inspecting/returning any message data.
            guard let account = try archive.account(id: thread.conversation.accountID) else {
                recordArchiveAudit(
                    now: now,
                    clientName: clientName,
                    toolName: "get_conversation_thread",
                    argsSummary: argsSummary,
                    events: [MCPAuditEventRecord(
                        observationID: thread.matchedLink?.observationID ?? parsedObsID,
                        appLabel: "archive",
                        decision: .blocked,
                        ruleID: "policy:archive_access_denied",
                        detail: "Archive thread access denied: owning account not found"
                    )]
                )
                throw AgentArchiveAccessError.archiveAccessDisabled(providerID: nil)
            }

            let providerID = AgentReadPolicy.normalizeArchiveProviderID(account.providerID)
            let safeProvider = SafeErrorFormatter.sanitizeIdentifierToken(providerID)
            guard policy.isArchiveAccessEnabled(forProvider: providerID) else {
                recordArchiveAudit(
                    now: now,
                    clientName: clientName,
                    toolName: "get_conversation_thread",
                    argsSummary: argsSummary,
                    events: [MCPAuditEventRecord(
                        observationID: thread.matchedLink?.observationID ?? parsedObsID,
                        appLabel: "archive:\(safeProvider)",
                        decision: .blocked,
                        ruleID: "policy:archive_access_denied",
                        detail: "Archive thread access denied for provider (default-deny)"
                    )]
                )
                throw AgentArchiveAccessError.archiveAccessDisabled(providerID: safeProvider)
            }

            let truncatedByMessageLimit = thread.messages.count > effectiveMaxMessages
            let boundedMessages = truncatedByMessageLimit
                ? Array(thread.messages.suffix(effectiveMaxMessages))
                : thread.messages

            var allLabels: [String] = []
            var allRuleIDs: [String] = []
            var blockedMessageCount = 0

            func collectTags(labels: [String], ruleIDs: [String]) {
                for l in labels where !allLabels.contains(l) { allLabels.append(l) }
                for r in ruleIDs where !allRuleIDs.contains(r) { allRuleIDs.append(r) }
            }

            let subjectRaw = thread.conversation.subject.trimmingCharacters(in: .whitespacesAndNewlines)
            let subjectHasOTPCue = ArchiveContentFirewall.containsOTPCue(subjectRaw)

            var truncatedByCharLimit = false
            let wrappedSubject: String?
            if !subjectRaw.isEmpty {
                let sanitized = ArchiveContentFirewall.sanitize(subjectRaw, policy: policy, extraOTPCuePresent: subjectHasOTPCue)
                collectTags(labels: sanitized.redactionLabels, ruleIDs: sanitized.redactionRuleIDs)
                let (bounded, wasTruncated) = ArchiveContentFirewall.truncate(sanitized.text, maxChars: ArchiveEgressLimits.maxSubjectChars)
                if wasTruncated { truncatedByCharLimit = true }
                wrappedSubject = ArchiveContentFirewall.wrapUntrustedContent(bounded)
            } else {
                wrappedSubject = nil
            }

            let (safeParticipants, _, participantsRedacted) = Self.redactArchiveParticipantsAndSender(
                participants: thread.participants,
                senderHandle: nil,
                policy: policy
            )
            if participantsRedacted {
                collectTags(labels: ["Contacts redacted"], ruleIDs: ["redact:contacts"])
            }

            let isoFormatter = ISO8601DateFormatter()
            var remainingChars = effectiveMaxChars
            var totalReturnedChars = 0
            var messageDTOs: [AgentArchiveMessageDTO] = []

            for message in boundedMessages {
                let sanitized = ArchiveContentFirewall.sanitize(
                    message.bodyPlain,
                    policy: policy,
                    extraOTPCuePresent: subjectHasOTPCue
                )
                var msgLabels = sanitized.redactionLabels
                var msgRuleIDs = sanitized.redactionRuleIDs
                if sanitized.blockedByPolicy {
                    blockedMessageCount += 1
                }

                let (_, safeSender, senderRedacted) = Self.redactArchiveParticipantsAndSender(
                    participants: [],
                    senderHandle: message.senderHandle,
                    policy: policy
                )
                if senderRedacted {
                    if !msgLabels.contains("Contacts redacted") { msgLabels.append("Contacts redacted") }
                    if !msgRuleIDs.contains("redact:contacts") { msgRuleIDs.append("redact:contacts") }
                }

                collectTags(labels: msgLabels, ruleIDs: msgRuleIDs)

                if remainingChars <= 0 {
                    truncatedByCharLimit = true
                    break
                }

                let (boundedBody, bodyTruncated) = ArchiveContentFirewall.truncate(sanitized.text, maxChars: remainingChars)
                if bodyTruncated {
                    truncatedByCharLimit = true
                    remainingChars = 0
                } else {
                    remainingChars -= boundedBody.count
                }
                totalReturnedChars += boundedBody.count

                messageDTOs.append(AgentArchiveMessageDTO(
                    messageID: message.messageID,
                    direction: message.direction.rawValue,
                    sourceTier: message.sourceTier.rawValue,
                    senderHandle: safeSender,
                    body: ArchiveContentFirewall.wrapUntrustedContent(boundedBody),
                    sentAt: message.sentAt.timeIntervalSince1970,
                    sentAtISO: isoFormatter.string(from: message.sentAt),
                    redactions: msgLabels.isEmpty ? nil : msgLabels,
                    truncated: bodyTruncated,
                    untrustedArchiveContent: true
                ))
            }

            let truncated = truncatedByMessageLimit || truncatedByCharLimit
            let anyRedaction = !allLabels.isEmpty || blockedMessageCount > 0
            let decision: MCPAuditDecision = anyRedaction ? .redacted : .shared

            recordArchiveAudit(
                now: now,
                clientName: clientName,
                toolName: "get_conversation_thread",
                argsSummary: argsSummary,
                events: [MCPAuditEventRecord(
                    observationID: thread.matchedLink?.observationID ?? parsedObsID,
                    appLabel: "archive:\(safeProvider)",
                    decision: decision,
                    ruleID: anyRedaction ? allRuleIDs.joined(separator: ",") : "policy:archive_allowlisted",
                    detail: "Returned \(messageDTOs.count) message(s) (redactions=\(allLabels.count), blocked=\(blockedMessageCount), truncated=\(truncated))"
                )]
            )

            return AgentArchiveThread(
                conversationID: thread.conversation.conversationID,
                providerID: providerID,
                appID: thread.conversation.appID,
                subject: wrappedSubject,
                lastMessageAt: thread.conversation.lastMessageAt.timeIntervalSince1970,
                lastMessageAtISO: isoFormatter.string(from: thread.conversation.lastMessageAt),
                isGroup: thread.conversation.isGroup,
                participantCount: thread.participants.count,
                participants: safeParticipants,
                messages: messageDTOs,
                matchedObservationID: thread.matchedLink?.observationID,
                totalReturnedChars: totalReturnedChars,
                maxMessagesApplied: effectiveMaxMessages,
                maxCharsApplied: effectiveMaxChars,
                truncated: truncated,
                truncatedByMessageLimit: truncatedByMessageLimit,
                truncatedByCharLimit: truncatedByCharLimit,
                redactions: allLabels.isEmpty ? nil : allLabels,
                blockedMessageCount: blockedMessageCount,
                untrustedArchiveContent: true
            )
        }
    }

    private func withReadOnlyArchiveStore<T>(_ body: (ArchiveStore?) throws -> T) throws -> T {
        if let archiveStore {
            return try body(archiveStore)
        }
        guard let archiveDatabasePath, !archiveDatabasePath.isEmpty else {
            return try body(nil)
        }
        // Gracefully handle missing archive.sqlite without ever creating a writable DB.
        guard FileManager.default.fileExists(atPath: archiveDatabasePath) else {
            return try body(nil)
        }
        let opened = try ArchiveStore(path: archiveDatabasePath, readOnly: true, readPoolSize: 1, busyTimeoutMs: 5000)
        defer { opened.close() }
        return try body(opened)
    }

    private func recordArchiveAudit(
        now: Double,
        clientName: String,
        toolName: String,
        argsSummary: String,
        events: [MCPAuditEventRecord]
    ) {
        guard let auditStore else { return }
        try? auditStore.recordQuery(
            occurredAt: now,
            clientName: clientName,
            toolName: toolName,
            argsSummary: argsSummary,
            events: events
        )
    }

    private static func archiveListArgsSummary(
        providerToken: String?,
        limit: Int,
        hasCursor: Bool
    ) -> String {
        var parts: [String] = []
        if let providerToken, !providerToken.isEmpty {
            parts.append("provider: \(providerToken)")
        }
        parts.append("limit: \(limit)")
        if hasCursor {
            parts.append("cursor: present")
        }
        return parts.joined(separator: " · ")
    }

    private static func parseConversationCursor(_ cursor: String?) -> String? {
        guard let cursor else { return nil }
        let trimmed = cursor.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("conv_") {
            let dropped = String(trimmed.dropFirst(5))
            return dropped.isEmpty ? nil : dropped
        }
        return trimmed
    }

    public static func parseObservationID(_ raw: String?) -> Int64? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("obs_") {
            return Int64(trimmed.dropFirst(4))
        }
        return Int64(trimmed)
    }

    private static func redactArchiveParticipantsAndSender(
        participants: [ArchiveParticipant],
        senderHandle: String?,
        policy: AgentReadPolicy
    ) -> (participants: [AgentArchiveParticipantDTO], senderHandle: String?, contactsRedacted: Bool) {
        let trimmedSender = senderHandle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasSender = trimmedSender?.isEmpty == false

        if policy.protections.redactContacts {
            let redactedAny = !participants.isEmpty || hasSender
            return (participants: [], senderHandle: nil, contactsRedacted: redactedAny)
        }

        let safeParticipants: [AgentArchiveParticipantDTO] = participants.map { p in
            let safeName = ArchiveContentFirewall.sanitize(p.displayName, policy: policy).text
            let safeHandle = ArchiveContentFirewall.sanitize(p.normalizedHandle, policy: policy).text
            return AgentArchiveParticipantDTO(displayName: safeName, handle: safeHandle)
        }
        let safeSender: String? = hasSender
            ? ArchiveContentFirewall.sanitize(trimmedSender!, policy: policy).text
            : nil
        return (participants: safeParticipants, senderHandle: safeSender, contactsRedacted: false)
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
