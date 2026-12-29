import Foundation
import NotifdexArchive

/// Privacy-safe handoff reply provider for closed consumer communication apps (#347, #352).
///
/// Supported channels:
/// Messages, Phone, FaceTime (Video & Audio), WhatsApp, Mail, LinkedIn, Instagram, X, and WeChat.
///
/// Security & zero-ban invariants:
/// - Never scrapes private APIs or issues automated sends to closed consumer apps.
/// - Never embeds `draftText`, captured notification text, or secrets in deep-link or fallback URLs.
/// - Journals user-initiated handoffs as `.outboundHandoffUnconfirmed` in `ArchiveStore`.
public struct ClosedAppsHandoffProvider: HandoffReplyProvider, Equatable, Hashable, Sendable {
    /// All closed consumer & read-only handoff channels backed by `DeepLinkCatalog` (excludes official write API channels such as GitHub).
    public static let supportedChannels: [CommunicationChannel] = [
        .messages,
        .phone,
        .facetimeVideo,
        .facetimeAudio,
        .whatsapp,
        .mail,
        .linkedin,
        .instagram,
        .x,
        .wechat,
        .slack,
        .linear
    ]

    public let channel: CommunicationChannel
    public let providerID: String
    public let displayName: String
    public let sourceTier: ArchiveSourceTier = .notificationObserved
    public let capabilities: Set<ConnectorCapability> = [.handoffReply]
    public let supportsHandoffReply: Bool = true

    public init?(channel: CommunicationChannel) {
        guard Self.supportedChannels.contains(channel) else {
            return nil
        }
        self.channel = channel
        self.providerID = channel.rawValue
        self.displayName = Self.displayName(for: channel)
    }

    // MARK: - Provider Registry Helpers

    /// Returns a map of normalized provider keys -> `HandoffReplyProvider` ready to pass to `ReplyRouter`.
    public static func allProviders() -> [String: any HandoffReplyProvider] {
        var providers: [String: any HandoffReplyProvider] = [:]
        for channel in supportedChannels {
            if let provider = ClosedAppsHandoffProvider(channel: channel) {
                providers[channel.rawValue] = provider
            }
        }
        if let faceTimeDefault = ClosedAppsHandoffProvider(channel: .facetimeVideo) {
            providers["facetime"] = faceTimeDefault
            providers["facetime video"] = faceTimeDefault
        }
        if let faceTimeAudio = ClosedAppsHandoffProvider(channel: .facetimeAudio) {
            providers["facetime audio"] = faceTimeAudio
        }
        return providers
    }

    /// Resolves the `ClosedAppsHandoffProvider` for any recognized app name, alias, or bundle ID.
    /// Returns `nil` for unrecognized apps or official API providers (such as GitHub).
    public static func provider(forAppID appID: String) -> ClosedAppsHandoffProvider? {
        let resolvedChannel: CommunicationChannel?
        if let direct = DeepLinkCatalog.channel(forAppID: appID) {
            resolvedChannel = direct
        } else {
            let normalized = appID
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .replacingOccurrences(of: " ", with: "_")
                .replacingOccurrences(of: "-", with: "_")
            resolvedChannel = DeepLinkCatalog.channel(forAppID: normalized)
        }
        guard let channel = resolvedChannel else { return nil }
        return ClosedAppsHandoffProvider(channel: channel)
    }

    // MARK: - HandoffReplyProvider

    /// Builds a privacy-safe primary + fallback handoff target from `conversation` metadata.
    /// Security invariant: `draftText` is never embedded into destination or fallback URLs.
    public func draftHandoffTarget(
        conversation: ArchiveConversation,
        draftText: String?
    ) -> HandoffReplyTarget? {
        draftHandoffTarget(
            conversation: conversation,
            handles: [],
            threadWebURL: nil,
            draftText: draftText
        )
    }

    /// Extended handoff builder accepting explicit person contact handles and/or thread web URL alongside
    /// `conversation` metadata. Explicit `handles` and `threadWebURL` take precedence over inferred values.
    public func draftHandoffTarget(
        conversation: ArchiveConversation,
        handles: [ContactChannelHandle],
        threadWebURL: URL? = nil,
        draftText: String? = nil
    ) -> HandoffReplyTarget? {
        _ = draftText
        let inferred = Self.inferSignals(from: conversation.providerThreadID, channel: channel)
        let combinedHandles = handles + inferred.handles
        let effectiveWebURL = DeepLinkCatalog.sanitizeWebURL(threadWebURL) ?? inferred.threadWebURL

        let effectiveAppID: String = (DeepLinkCatalog.channel(forAppID: conversation.appID) == channel)
            ? conversation.appID
            : channel.rawValue

        return DeepLinkCatalog.handoffTarget(
            forAppID: effectiveAppID,
            handles: combinedHandles,
            providerThreadID: conversation.providerThreadID,
            threadWebURL: effectiveWebURL
        )
    }

    // MARK: - Unconfirmed Handoff Journaling

    /// Journals a user-initiated handoff reply as `.outboundHandoffUnconfirmed` in `ArchiveStore` with zero ban risk.
    @discardableResult
    public static func recordHandoff(
        store: ArchiveStore,
        conversationID: String,
        accountID: String? = nil,
        appID: String,
        providerThreadID: String? = nil,
        subject: String = "",
        senderHandle: String = "self",
        bodyPlain: String,
        sentAt: Date = Date(),
        observationID: Int64? = nil,
        participants: [ArchiveParticipant] = []
    ) throws -> ArchiveMessage {
        try store.recordHandoffReply(
            conversationID: conversationID,
            accountID: accountID,
            appID: appID,
            providerThreadID: providerThreadID,
            subject: subject,
            senderHandle: senderHandle,
            bodyPlain: bodyPlain,
            sourceTier: .notificationObserved,
            sentAt: sentAt,
            observationID: observationID,
            participants: participants
        )
    }

    /// Instance convenience wrapper journaling an `.outboundHandoffUnconfirmed` reply for this provider's app.
    @discardableResult
    public func recordHandoff(
        store: ArchiveStore,
        conversationID: String,
        accountID: String? = nil,
        appID: String? = nil,
        providerThreadID: String? = nil,
        subject: String = "",
        senderHandle: String = "self",
        bodyPlain: String,
        sentAt: Date = Date(),
        observationID: Int64? = nil,
        participants: [ArchiveParticipant] = []
    ) throws -> ArchiveMessage {
        let trimmedApp = appID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedAppID = (trimmedApp?.isEmpty == false) ? trimmedApp! : displayName
        return try Self.recordHandoff(
            store: store,
            conversationID: conversationID,
            accountID: accountID,
            appID: resolvedAppID,
            providerThreadID: providerThreadID,
            subject: subject,
            senderHandle: senderHandle,
            bodyPlain: bodyPlain,
            sentAt: sentAt,
            observationID: observationID,
            participants: participants
        )
    }

    // MARK: - Private Helpers

    private static func displayName(for channel: CommunicationChannel) -> String {
        switch channel {
        case .messages:
            return "Messages"
        case .phone:
            return "Phone"
        case .facetimeVideo:
            return "FaceTime"
        case .facetimeAudio:
            return "FaceTime Audio"
        case .whatsapp:
            return "WhatsApp"
        case .mail:
            return "Mail"
        case .linkedin:
            return "LinkedIn"
        case .instagram:
            return "Instagram"
        case .x:
            return "X"
        case .wechat:
            return "WeChat"
        case .github:
            return "GitHub"
        case .slack:
            return "Slack"
        case .linear:
            return "Linear"
        }
    }

    private static func inferSignals(
        from rawThreadID: String,
        channel: CommunicationChannel
    ) -> (handles: [ContactChannelHandle], threadWebURL: URL?) {
        let trimmed = rawThreadID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ([], nil) }

        // Ignore local synthetic thread identifiers created by archive journaling/outbox.
        let lowercased = trimmed.lowercased()
        if lowercased.hasPrefix("handoff::")
            || lowercased.hasPrefix("local::")
            || lowercased.hasPrefix("pending::")
            || lowercased.hasPrefix("outbox::") {
            return ([], nil)
        }

        // 1. Existing web thread URL (https/http).
        if let candidateURL = URL(string: trimmed),
           let safeWeb = DeepLinkCatalog.sanitizeWebURL(candidateURL) {
            return ([], safeWeb)
        }

        // 2. Strip known scheme/provider prefixes before extracting phone/email/handle.
        let stripped = stripKnownPrefix(trimmed)
        guard !stripped.isEmpty else { return ([], nil) }

        if let phone = DeepLinkCatalog.sanitizePhoneNumber(stripped) {
            return ([ContactChannelHandle(platform: channel.rawValue, identifier: phone)], nil)
        }
        if let email = DeepLinkCatalog.sanitizeEmail(stripped) {
            return ([ContactChannelHandle(platform: channel.rawValue, identifier: email)], nil)
        }

        switch channel {
        case .linkedin, .instagram, .x, .wechat:
            if let handle = DeepLinkCatalog.sanitizeHandle(stripped, providerPrefix: channel.rawValue) {
                return ([ContactChannelHandle(platform: channel.rawValue, identifier: handle)], nil)
            }
        default:
            break
        }

        return ([], nil)
    }

    private static func stripKnownPrefix(_ raw: String) -> String {
        let knownPrefixes = [
            "facetime-audio:",
            "facetime_audio:",
            "facetime_video:",
            "facetime:",
            "whatsapp:",
            "instagram:",
            "linkedin:",
            "messages:",
            "imessage:",
            "twitter:",
            "wechat:",
            "weixin:",
            "mailto:",
            "phone:",
            "mail:",
            "sms:",
            "tel:",
            "wa:",
            "ig:",
            "x:"
        ]
        let lowered = raw.lowercased()
        for prefix in knownPrefixes where lowered.hasPrefix(prefix) {
            return String(raw.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return raw
    }
}
