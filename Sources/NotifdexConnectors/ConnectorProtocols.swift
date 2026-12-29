import Foundation
import NotifdexArchive

/// Strictly non-PII structured error emitted by archive connectors and auth clients.
/// Never carries tokens, usernames, handles, subjects, message bodies, or raw HTTP response payloads.
public struct ConnectorError: Error, LocalizedError, Equatable, Sendable, CustomStringConvertible {
    public let code: ConnectorErrorCode
    public let httpStatus: Int?
    public let retryAfterSeconds: TimeInterval?
    public let context: String?

    public init(
        code: ConnectorErrorCode,
        httpStatus: Int? = nil,
        retryAfterSeconds: TimeInterval? = nil,
        context: String? = nil
    ) {
        self.code = code
        self.httpStatus = httpStatus
        self.retryAfterSeconds = retryAfterSeconds
        self.context = context
    }

    public var description: String {
        var parts = ["connector_error(code=\(code.rawValue)"]
        if let httpStatus {
            parts.append("http=\(httpStatus)")
        }
        if let retryAfterSeconds {
            parts.append("retry_after=\(Int(retryAfterSeconds))s")
        }
        if let context, !context.isEmpty {
            parts.append("ctx=\(context)")
        }
        return parts.joined(separator: ",") + ")"
    }

    public var errorDescription: String? { description }
}

/// Base metadata descriptor implemented by every Archive Plane connector.
public protocol ArchiveSource: Sendable {
    var providerID: String { get }
    var displayName: String { get }
    var sourceTier: ArchiveSourceTier { get }
    var capabilities: Set<ConnectorCapability> { get }
}

/// Output of an incremental history sync pass from a `HistorySyncConnector`.
public struct HistorySyncBatch: Equatable, Sendable {
    public let conversations: [ArchiveConversation]
    public let messages: [ArchiveMessage]
    public let participants: [ArchiveParticipant]
    public let nextCursor: ConnectorCursor?
    public let hasMore: Bool
    public let fetchedAt: Date

    public init(
        conversations: [ArchiveConversation],
        messages: [ArchiveMessage],
        participants: [ArchiveParticipant],
        nextCursor: ConnectorCursor? = nil,
        hasMore: Bool = false,
        fetchedAt: Date = Date()
    ) {
        self.conversations = conversations
        self.messages = messages
        self.participants = participants
        self.nextCursor = nextCursor
        self.hasMore = hasMore
        self.fetchedAt = fetchedAt
    }
}

/// Full hydrated conversation payload returned on demand for thread inspection.
public struct HydratedConversation: Equatable, Sendable {
    public let conversation: ArchiveConversation
    public let messages: [ArchiveMessage]
    public let participants: [ArchiveParticipant]

    public init(
        conversation: ArchiveConversation,
        messages: [ArchiveMessage],
        participants: [ArchiveParticipant]
    ) {
        self.conversation = conversation
        self.messages = messages
        self.participants = participants
    }
}

/// Read-only official history synchronization contract implemented by Phase 1 connectors (e.g. GitHub).
public protocol HistorySyncConnector: ArchiveSource {
    func syncIncremental(accountID: String, cursor: ConnectorCursor?) async throws -> HistorySyncBatch
    func hydrateConversation(accountID: String, providerThreadID: String) async throws -> HydratedConversation
}

public extension HistorySyncConnector {
    func syncIncremental(accountID: String, checkpoint: ConnectorCursor?) async throws -> HistorySyncBatch {
        try await syncIncremental(accountID: accountID, cursor: checkpoint)
    }
}

/// Outbound reply draft payload for Phase 2 native replies (#347).
public struct NativeReplyDraft: Equatable, Sendable {
    public let accountID: String
    public let conversationID: String
    public let providerThreadID: String
    public let bodyPlain: String
    public let inReplyToProviderMessageID: String?
    public let clientIdempotencyKey: String

    public init(
        accountID: String,
        conversationID: String,
        providerThreadID: String,
        bodyPlain: String,
        inReplyToProviderMessageID: String? = nil,
        clientIdempotencyKey: String = UUID().uuidString
    ) {
        self.accountID = accountID
        self.conversationID = conversationID
        self.providerThreadID = providerThreadID
        self.bodyPlain = bodyPlain
        self.inReplyToProviderMessageID = inReplyToProviderMessageID
        self.clientIdempotencyKey = clientIdempotencyKey
    }
}

/// Server-acknowledged receipt returned by Phase 2 native reply connectors (#347).
public struct NativeReplyReceipt: Equatable, Sendable {
    public let providerMessageID: String
    public let sentAt: Date
    public let webURL: URL?

    public init(providerMessageID: String, sentAt: Date, webURL: URL? = nil) {
        self.providerMessageID = providerMessageID
        self.sentAt = sentAt
        self.webURL = webURL
    }
}

/// Phase 2 native reply capability contract (#347).
public protocol NativeReplyConnector: ArchiveSource {
    func sendReply(_ draft: NativeReplyDraft) async throws -> NativeReplyReceipt
}

/// Target precision of a handoff destination, used to render honest 3-tier reply CTAs.
public enum HandoffTargetPrecision: String, Sendable, Equatable, Hashable, Codable {
    /// Deep link opens the exact thread, issue, PR, or direct conversation.
    case exactConversation = "exact_conversation"
    /// Deep link opens a pre-addressed compose sheet (e.g. `mailto:user@example.com`).
    case addressedCompose = "addressed_compose"
    /// Deep link opens an app inbox/home or user profile (not a specific conversation).
    case appInbox = "app_inbox"
    /// No safe deep-link destination is available; copy draft only.
    case copyOnly = "copy_only"
}

/// Descriptor for handing a user off to a native app or static web destination to reply.
/// Security invariant: never embed captured notification text or secrets in destination URLs.
public struct HandoffReplyTarget: Equatable, Sendable {
    public let providerID: String
    public let destinationURL: URL
    public let fallbackURL: URL?
    public let supportsPrefilledDraft: Bool
    public let requiresClipboardHandoff: Bool
    public let displayLabel: String
    public let precision: HandoffTargetPrecision

    public init(
        providerID: String,
        destinationURL: URL,
        fallbackURL: URL? = nil,
        supportsPrefilledDraft: Bool = false,
        requiresClipboardHandoff: Bool = true,
        displayLabel: String,
        precision: HandoffTargetPrecision = .exactConversation
    ) {
        self.providerID = providerID
        self.destinationURL = destinationURL
        self.fallbackURL = fallbackURL
        self.supportsPrefilledDraft = supportsPrefilledDraft
        self.requiresClipboardHandoff = requiresClipboardHandoff
        self.displayLabel = displayLabel
        self.precision = precision
    }
}

/// Optional handoff reply descriptor implemented by connectors that can deep-link to a thread in the official app/web UI.
public protocol HandoffReplyProvider: ArchiveSource {
    var supportsHandoffReply: Bool { get }
    func draftHandoffTarget(conversation: ArchiveConversation, draftText: String?) -> HandoffReplyTarget?
}
