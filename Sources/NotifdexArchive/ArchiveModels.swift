import Foundation

/// Provenance tier for archived messages.
public enum ArchiveSourceTier: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case officialAPI = "official_api"
    case localBridge = "local_bridge"
    case notificationObserved = "notification_observed"
    case userExport = "user_export"
}

/// Direction of an archived message relative to the connected account.
public enum ArchiveMessageDirection: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case inbound = "inbound"
    case outbound = "outbound"
    case outboundHandoffUnconfirmed = "outbound_handoff_unconfirmed"
}

/// Delivery state of an archived message.
public enum ArchiveSendState: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case synced = "synced"
    case sending = "sending"
    case failed = "failed"
}

/// Feature capability declared or enabled on a connector account.
public enum ConnectorCapability: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case historyRead = "history_read"
    case threadHydration = "thread_hydration"
    case handoffReply = "handoff_reply"
    case nativeReply = "native_reply"
}

/// Strictly non-PII error codes persisted on `connector_accounts.last_error_code` and surfaced by connectors.
public enum ConnectorErrorCode: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case unauthorized = "unauthorized"
    case forbidden = "forbidden"
    case rateLimited = "rate_limited"
    case networkUnavailable = "network_unavailable"
    case timeout = "timeout"
    case serverError = "server_error"
    case invalidResponse = "invalid_response"
    case tokenMissing = "token_missing"
    case tokenExpired = "token_expired"
    case deviceAuthPending = "device_auth_pending"
    case deviceAuthSlowDown = "device_auth_slow_down"
    case deviceAuthExpired = "device_auth_expired"
    case deviceAuthDenied = "device_auth_denied"
    case cancelled = "cancelled"
    case storageError = "storage_error"
    case unsupportedCapability = "unsupported_capability"
    case unknown = "unknown"
}

/// Extensible method identifier describing how a captured notification observation was reconciled to an archive message.
public struct ArchiveLinkMatchMethod: RawRepresentable, Codable, Equatable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static let providerThreadID = ArchiveLinkMatchMethod(rawValue: "provider_thread_id")
    public static let providerMessageID = ArchiveLinkMatchMethod(rawValue: "provider_message_id")
    public static let subjectAndTimestamp = ArchiveLinkMatchMethod(rawValue: "subject_and_timestamp")
    public static let senderAndSnippet = ArchiveLinkMatchMethod(rawValue: "sender_and_snippet")
    public static let handleAndWindow = ArchiveLinkMatchMethod(rawValue: "handle_and_window")
    public static let manual = ArchiveLinkMatchMethod(rawValue: "manual")
}

/// Clamped `[0.0, 1.0]` reconciliation confidence score for `observation_archive_links`.
public struct ArchiveLinkConfidence: Codable, Equatable, Hashable, Comparable, Sendable {
    public enum Tier: String, Codable, Equatable, Hashable, Sendable {
        case high
        case medium
        case low
    }

    public let score: Double

    public init(_ score: Double) {
        if score.isNaN {
            self.score = 0.0
        } else {
            self.score = min(1.0, max(0.0, score))
        }
    }

    public var tier: Tier {
        if score >= 0.85 {
            return .high
        } else if score >= 0.60 {
            return .medium
        } else {
            return .low
        }
    }

    public static let exact = ArchiveLinkConfidence(1.0)
    public static let high = ArchiveLinkConfidence(0.9)
    public static let medium = ArchiveLinkConfidence(0.7)
    public static let low = ArchiveLinkConfidence(0.4)

    public static func < (lhs: ArchiveLinkConfidence, rhs: ArchiveLinkConfidence) -> Bool {
        lhs.score < rhs.score
    }
}

/// Canonical handle normalization helpers (e.g. `github:octocat`).
public enum ArchiveHandleNormalizer {
    public static func normalize(_ handle: String) -> String {
        handle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static func normalize(provider: String, handle: String) -> String {
        let p = normalize(provider)
        var h = normalize(handle)
        if h.hasPrefix("@") {
            h.removeFirst()
        }
        guard !p.isEmpty else { return h }
        if h.hasPrefix("\(p):") {
            return h
        }
        return "\(p):\(h)"
    }
}

/// Row model for `connector_accounts`. Never contains tokens or credentials.
public struct ConnectorAccount: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let accountID: String
    public let providerID: String
    public let accountHandle: String
    public let enabledCapabilities: [ConnectorCapability]
    public let lastSyncAt: Date?
    public let lastErrorCode: ConnectorErrorCode?

    public var id: String { accountID }

    public init(
        accountID: String,
        providerID: String,
        accountHandle: String,
        enabledCapabilities: [ConnectorCapability] = [.historyRead],
        lastSyncAt: Date? = nil,
        lastErrorCode: ConnectorErrorCode? = nil
    ) {
        self.accountID = accountID
        self.providerID = providerID
        self.accountHandle = accountHandle
        self.enabledCapabilities = enabledCapabilities
        self.lastSyncAt = lastSyncAt
        self.lastErrorCode = lastErrorCode
    }
}

/// Row model for `archive_conversations`.
public struct ArchiveConversation: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let conversationID: String
    public let accountID: String
    public let appID: String
    public let providerThreadID: String
    public let subject: String
    public let lastMessageAt: Date
    public let isGroup: Bool

    public var id: String { conversationID }

    public init(
        conversationID: String,
        accountID: String,
        appID: String,
        providerThreadID: String,
        subject: String,
        lastMessageAt: Date,
        isGroup: Bool = false
    ) {
        self.conversationID = conversationID
        self.accountID = accountID
        self.appID = appID
        self.providerThreadID = providerThreadID
        self.subject = subject
        self.lastMessageAt = lastMessageAt
        self.isGroup = isGroup
    }
}

/// Row model for `archive_messages`.
public struct ArchiveMessage: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let messageID: String
    public let conversationID: String
    public let providerMessageID: String
    public let sourceTier: ArchiveSourceTier
    public let direction: ArchiveMessageDirection
    public let senderHandle: String
    public let bodyPlain: String
    public let bodyHTMLRef: String?
    public let sentAt: Date
    public let sendState: ArchiveSendState

    public var id: String { messageID }

    public init(
        messageID: String,
        conversationID: String,
        providerMessageID: String,
        sourceTier: ArchiveSourceTier,
        direction: ArchiveMessageDirection,
        senderHandle: String,
        bodyPlain: String,
        bodyHTMLRef: String? = nil,
        sentAt: Date,
        sendState: ArchiveSendState = .synced
    ) {
        self.messageID = messageID
        self.conversationID = conversationID
        self.providerMessageID = providerMessageID
        self.sourceTier = sourceTier
        self.direction = direction
        self.senderHandle = senderHandle
        self.bodyPlain = bodyPlain
        self.bodyHTMLRef = bodyHTMLRef
        self.sentAt = sentAt
        self.sendState = sendState
    }
}

/// Row model for `archive_participants`.
public struct ArchiveParticipant: Codable, Equatable, Hashable, Sendable {
    public let conversationID: String
    public let normalizedHandle: String
    public let displayName: String

    public init(
        conversationID: String,
        normalizedHandle: String,
        displayName: String = ""
    ) {
        self.conversationID = conversationID
        self.normalizedHandle = ArchiveHandleNormalizer.normalize(normalizedHandle)
        self.displayName = displayName
    }
}

/// Row model for `connector_cursors`. `cursorToken` is an opaque sync/pagination cursor only (never a credential).
public struct ConnectorCursor: Codable, Equatable, Hashable, Sendable {
    public let accountID: String
    public let scope: String
    public let cursorToken: String
    public let updatedAt: Date

    public init(
        accountID: String,
        scope: String,
        cursorToken: String,
        updatedAt: Date
    ) {
        self.accountID = accountID
        self.scope = scope
        self.cursorToken = cursorToken
        self.updatedAt = updatedAt
    }
}

/// Row model for `observation_archive_links`.
public struct ObservationArchiveLink: Codable, Equatable, Hashable, Sendable {
    public let observationID: Int64
    public let archiveMessageID: String
    public let conversationID: String
    public let matchMethod: ArchiveLinkMatchMethod
    public let confidence: ArchiveLinkConfidence

    public init(
        observationID: Int64,
        archiveMessageID: String,
        conversationID: String,
        matchMethod: ArchiveLinkMatchMethod,
        confidence: ArchiveLinkConfidence
    ) {
        self.observationID = observationID
        self.archiveMessageID = archiveMessageID
        self.conversationID = conversationID
        self.matchMethod = matchMethod
        self.confidence = confidence
    }
}

/// Summary representation of a conversation with latest message metadata and participants.
public struct ArchiveConversationSummary: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let conversation: ArchiveConversation
    public let messageCount: Int
    public let latestMessagePreview: String?
    public let latestSenderHandle: String?
    public let participants: [ArchiveParticipant]

    public var id: String { conversation.conversationID }

    public init(
        conversation: ArchiveConversation,
        messageCount: Int,
        latestMessagePreview: String? = nil,
        latestSenderHandle: String? = nil,
        participants: [ArchiveParticipant] = []
    ) {
        self.conversation = conversation
        self.messageCount = messageCount
        self.latestMessagePreview = latestMessagePreview
        self.latestSenderHandle = latestSenderHandle
        self.participants = participants
    }
}

/// Hydrated archive conversation thread with messages in chronological order (`sentAt ASC`).
public struct ArchiveThread: Codable, Equatable, Hashable, Sendable {
    public let conversation: ArchiveConversation
    public let messages: [ArchiveMessage]
    public let participants: [ArchiveParticipant]
    public let matchedLink: ObservationArchiveLink?

    public init(
        conversation: ArchiveConversation,
        messages: [ArchiveMessage],
        participants: [ArchiveParticipant],
        matchedLink: ObservationArchiveLink? = nil
    ) {
        self.conversation = conversation
        self.messages = messages
        self.participants = participants
        self.matchedLink = matchedLink
    }
}

/// Cross-conversation timeline item returned for participant/handle queries (e.g., People profile & MCP reads).
public struct ArchiveTimelineItem: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let message: ArchiveMessage
    public let conversation: ArchiveConversation
    public let participants: [ArchiveParticipant]

    public var id: String { message.messageID }

    public init(
        message: ArchiveMessage,
        conversation: ArchiveConversation,
        participants: [ArchiveParticipant]
    ) {
        self.message = message
        self.conversation = conversation
        self.participants = participants
    }
}

/// Row model for `writing_style_profiles` (`"global"` or `"person:<id>"`).
/// Local-only writing style instructions used by on-device reply drafting (#351).
public struct WritingStyleProfile: Codable, Equatable, Hashable, Identifiable, Sendable {
    public static let globalScopeKey = "global"

    public static func personScopeKey(personID: String) -> String {
        let trimmed = personID.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("person:") {
            return trimmed
        }
        return "person:\(trimmed)"
    }

    public let scopeKey: String
    public let styleNotes: String
    public let updatedAt: Date

    public var id: String { scopeKey }

    public init(
        scopeKey: String,
        styleNotes: String,
        updatedAt: Date = Date()
    ) {
        self.scopeKey = scopeKey
        self.styleNotes = styleNotes
        self.updatedAt = updatedAt
    }
}

/// Row model for `reply_outbox`.
/// Tracks pending and failed optimistic native replies keyed by `clientIdempotencyKey` (#347).
/// Completed replies are removed from `reply_outbox` once confirmed via `confirmSentReply`.
public struct ReplyOutboxEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let clientIdempotencyKey: String
    public let messageID: String
    public let conversationID: String
    public let accountID: String?
    public let providerID: String
    public let retryCount: Int
    public let lastErrorCode: ConnectorErrorCode?
    public let createdAt: Date
    public let updatedAt: Date

    public var id: String { clientIdempotencyKey }

    public init(
        clientIdempotencyKey: String,
        messageID: String,
        conversationID: String,
        accountID: String? = nil,
        providerID: String,
        retryCount: Int = 0,
        lastErrorCode: ConnectorErrorCode? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.clientIdempotencyKey = clientIdempotencyKey
        self.messageID = messageID
        self.conversationID = conversationID
        self.accountID = accountID
        self.providerID = providerID
        self.retryCount = max(0, retryCount)
        self.lastErrorCode = lastErrorCode
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// Paired optimistic `ArchiveMessage` and `ReplyOutboxEntry` returned when queuing or retrying a native reply.
public struct OptimisticReplyRecord: Codable, Equatable, Hashable, Sendable {
    public let message: ArchiveMessage
    public let outboxEntry: ReplyOutboxEntry

    public init(message: ArchiveMessage, outboxEntry: ReplyOutboxEntry) {
        self.message = message
        self.outboxEntry = outboxEntry
    }
}
