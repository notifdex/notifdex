import Foundation
import NotifdexArchive

/// Resolved execution strategy for replying to or contacting a thread/person (#347, #352).
public enum ReplyExecutionMode: Equatable, Sendable {
    case nativeAPI(providerID: String, accountID: String, providerThreadID: String)
    case handoffDeepLink(target: HandoffReplyTarget)
    case callAction(actions: [QuickActionTarget])
}

/// Honest 3-tier CTA model for reply composers across macOS and iOS.
public enum ReplyCTATier: String, Sendable, Equatable, Hashable, Codable {
    /// Tier 1: Verified official write API with valid capability and thread reference.
    case directAPI = "direct_api"
    /// Tier 2: Verified deep link that opens the exact conversation or pre-addressed compose sheet.
    case copyAndOpenChat = "copy_and_open_chat"
    /// Tier 3: App inbox/profile or no safe deep-link destination; copy draft only (+ optional quiet Open <App>).
    case copyDraft = "copy_draft"
}

/// Complete capability-driven routing plan consumed by macOS & iOS reply composers.
public struct ReplyRoutePlan: Equatable, Sendable {
    public let mode: ReplyExecutionMode
    public let nativeAccount: ConnectorAccount?
    public let handoffTarget: HandoffReplyTarget?
    public let quickActions: [QuickActionTarget]
    public let canReplyNatively: Bool
    public let displayActionTitle: String

    public init(
        mode: ReplyExecutionMode,
        nativeAccount: ConnectorAccount? = nil,
        handoffTarget: HandoffReplyTarget? = nil,
        quickActions: [QuickActionTarget] = [],
        canReplyNatively: Bool,
        displayActionTitle: String
    ) {
        self.mode = mode
        self.nativeAccount = nativeAccount
        self.handoffTarget = handoffTarget
        self.quickActions = quickActions
        self.canReplyNatively = canReplyNatively
        self.displayActionTitle = displayActionTitle
    }

    /// Honest 3-tier CTA classification shared by macOS and iOS composers.
    public var ctaTier: ReplyCTATier {
        if canReplyNatively {
            return .directAPI
        }
        if let target = handoffTarget,
           (target.precision == .exactConversation || target.precision == .addressedCompose) {
            return .copyAndOpenChat
        }
        return .copyDraft
    }

    /// Primary button label matching `ctaTier`.
    public var primaryActionLabel: String {
        switch ctaTier {
        case .directAPI:
            return "Send reply"
        case .copyAndOpenChat:
            if handoffTarget?.precision == .addressedCompose
                || handoffTarget?.providerID == CommunicationChannel.mail.rawValue {
                return "Copy & Open Mail"
            }
            return "Copy & Open Chat"
        case .copyDraft:
            return "Copy draft"
        }
    }

    /// Optional quiet secondary button label (e.g. `"Open GitHub"`, `"Open Slack"`, `"Open WhatsApp"`).
    /// Present for `.directAPI` and `.copyDraft` when a safe app/web open URL is available.
    public var secondaryOpenLabel: String? {
        switch ctaTier {
        case .directAPI, .copyDraft:
            guard let target = handoffTarget, target.precision != .copyOnly else { return nil }
            return "Open \(Self.appDisplayName(for: target))"
        case .copyAndOpenChat:
            return nil
        }
    }

    /// Primary URL for the quiet secondary open action when `secondaryOpenLabel != nil`.
    public var secondaryOpenURL: URL? {
        switch ctaTier {
        case .directAPI, .copyDraft:
            guard let target = handoffTarget, target.precision != .copyOnly else { return nil }
            return target.destinationURL
        case .copyAndOpenChat:
            return nil
        }
    }

    /// Optional web fallback URL for the quiet secondary open action when `secondaryOpenLabel != nil`.
    public var secondaryOpenFallbackURL: URL? {
        switch ctaTier {
        case .directAPI, .copyDraft:
            guard let target = handoffTarget, target.precision != .copyOnly else { return nil }
            return target.fallbackURL
        case .copyAndOpenChat:
            return nil
        }
    }

    private static func appDisplayName(for target: HandoffReplyTarget) -> String {
        let trimmedLabel = target.displayLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedLabel.hasPrefix("Open in ") {
            let remainder = String(trimmedLabel.dropFirst("Open in ".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !remainder.isEmpty {
                return remainder
            }
        }
        if trimmedLabel.hasPrefix("Open ") {
            let remainder = String(trimmedLabel.dropFirst("Open ".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !remainder.isEmpty {
                return remainder
            }
        }
        switch CommunicationChannel(rawValue: target.providerID.lowercased()) {
        case .messages: return "Messages"
        case .phone: return "Phone"
        case .facetimeVideo: return "FaceTime"
        case .facetimeAudio: return "FaceTime Audio"
        case .whatsapp: return "WhatsApp"
        case .mail: return "Mail"
        case .linkedin: return "LinkedIn"
        case .instagram: return "Instagram"
        case .x: return "X"
        case .wechat: return "WeChat"
        case .github: return "GitHub"
        case .slack: return "Slack"
        case .linear: return "Linear"
        case nil:
            return trimmedLabel.isEmpty ? target.providerID : trimmedLabel
        }
    }
}

/// Capability-driven reply router inspecting connected accounts, registered native/handoff
/// providers, archive conversation metadata, and person contact handles (#347, #352).
public struct ReplyRouter: Sendable {
    public let nativeProviders: [String: any NativeReplyConnector]
    public let handoffProviders: [String: any HandoffReplyProvider]

    public init(
        nativeProviders: [String: any NativeReplyConnector] = [:],
        handoffProviders: [String: any HandoffReplyProvider] = [:]
    ) {
        var normalizedNative: [String: any NativeReplyConnector] = [:]
        for (key, value) in nativeProviders {
            normalizedNative[key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] = value
        }
        var normalizedHandoff: [String: any HandoffReplyProvider] = [:]
        for (key, value) in handoffProviders {
            normalizedHandoff[key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] = value
        }
        self.nativeProviders = normalizedNative
        self.handoffProviders = normalizedHandoff
    }

    public init(
        nativeConnectors: [any NativeReplyConnector],
        handoffProviders: [any HandoffReplyProvider] = []
    ) {
        let nativeMap = Dictionary(
            uniqueKeysWithValues: nativeConnectors.map { ($0.providerID.lowercased(), $0) }
        )
        let handoffMap = Dictionary(
            uniqueKeysWithValues: handoffProviders.map { ($0.providerID.lowercased(), $0) }
        )
        self.init(nativeProviders: nativeMap, handoffProviders: handoffMap)
    }

    /// Resolves the best reply or quick-call execution plan for a notification, conversation, or person.
    ///
    /// Resolution order:
    /// 1. `.nativeAPI` when a conversation has a connected `ConnectorAccount` with `.nativeReply` enabled
    ///    AND a matching registered `NativeReplyConnector` declaring `.nativeReply`.
    /// 2. `.callAction` when the active/preferred channel is a call channel (`.phone`, `.facetimeAudio`,
    ///    `.facetimeVideo`) and call quick actions are available.
    /// 3. `.handoffDeepLink` when a registered `HandoffReplyProvider` or `DeepLinkCatalog` can produce
    ///    a privacy-safe deep-link / web handoff target.
    /// 4. `.callAction` fallback with any remaining quick actions.
    public func resolve(
        appID: String,
        conversation: ArchiveConversation? = nil,
        connectedAccounts: [ConnectorAccount] = [],
        personHandles: [ContactChannelHandle] = [],
        preferredChannel: CommunicationChannel? = nil,
        threadWebURL: URL? = nil
    ) -> ReplyRoutePlan {
        let effectiveAppID = appID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (conversation?.appID ?? "")
            : appID
        let quickActions = DeepLinkCatalog.quickActions(
            forAppID: effectiveAppID,
            handles: personHandles,
            preferredChannel: preferredChannel,
            threadWebURL: threadWebURL
        )

        let matchedAccount = resolveAccount(
            for: conversation,
            connectedAccounts: connectedAccounts
        )
        let providerKey = matchedAccount?.providerID.lowercased()
            ?? DeepLinkCatalog.channel(forAppID: effectiveAppID)?.rawValue
            ?? effectiveAppID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // Always compute a fallback handoff target so native-reply UIs still have an "Open in App/Web" option.
        let handoffTarget = resolveHandoffTarget(
            providerKey: providerKey,
            appID: effectiveAppID,
            conversation: conversation,
            personHandles: personHandles,
            threadWebURL: threadWebURL
        )

        // 1. Native official API reply (strictly gated on runtime account + connector capabilities).
        if let conversation,
           !conversation.providerThreadID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let account = matchedAccount,
           account.enabledCapabilities.contains(.nativeReply),
           let nativeConnector = nativeProviders[account.providerID.lowercased()],
           nativeConnector.capabilities.contains(.nativeReply) {
            return ReplyRoutePlan(
                mode: .nativeAPI(
                    providerID: account.providerID,
                    accountID: account.accountID,
                    providerThreadID: conversation.providerThreadID
                ),
                nativeAccount: account,
                handoffTarget: handoffTarget,
                quickActions: quickActions,
                canReplyNatively: true,
                displayActionTitle: "Reply via \(nativeConnector.displayName)"
            )
        }

        // 2. Call-first channel (Phone / FaceTime Audio / FaceTime Video).
        let activeChannel = preferredChannel ?? DeepLinkCatalog.channel(forAppID: effectiveAppID)
        let callQuickActions = quickActions.filter {
            $0.kind == .call || $0.kind == .audioCall || $0.kind == .videoCall
        }
        if let activeChannel,
           (activeChannel == .phone || activeChannel == .facetimeAudio || activeChannel == .facetimeVideo),
           !callQuickActions.isEmpty {
            return ReplyRoutePlan(
                mode: .callAction(actions: callQuickActions),
                nativeAccount: matchedAccount,
                handoffTarget: handoffTarget,
                quickActions: quickActions,
                canReplyNatively: false,
                displayActionTitle: callQuickActions.first?.label ?? "Call"
            )
        }

        // 3. Privacy-safe deep-link / web handoff.
        if let handoffTarget {
            return ReplyRoutePlan(
                mode: .handoffDeepLink(target: handoffTarget),
                nativeAccount: matchedAccount,
                handoffTarget: handoffTarget,
                quickActions: quickActions,
                canReplyNatively: false,
                displayActionTitle: handoffTarget.displayLabel
            )
        }

        // 4. Fallback to any available quick actions (e.g., unknown app with phone/FaceTime handles).
        return ReplyRoutePlan(
            mode: .callAction(actions: quickActions),
            nativeAccount: matchedAccount,
            handoffTarget: nil,
            quickActions: quickActions,
            canReplyNatively: false,
            displayActionTitle: quickActions.first?.label ?? "Quick Actions"
        )
    }

    // MARK: - Private Helpers

    private func resolveAccount(
        for conversation: ArchiveConversation?,
        connectedAccounts: [ConnectorAccount]
    ) -> ConnectorAccount? {
        guard let conversation else { return nil }
        return connectedAccounts.first { $0.accountID == conversation.accountID }
    }

    private func resolveHandoffTarget(
        providerKey: String,
        appID: String,
        conversation: ArchiveConversation?,
        personHandles: [ContactChannelHandle],
        threadWebURL: URL?
    ) -> HandoffReplyTarget? {
        if let conversation,
           let provider = handoffProviders[providerKey],
           provider.supportsHandoffReply {
            if let closedProvider = provider as? ClosedAppsHandoffProvider {
                if let target = closedProvider.draftHandoffTarget(
                    conversation: conversation,
                    handles: personHandles,
                    threadWebURL: threadWebURL,
                    draftText: nil
                ) {
                    return target
                }
            } else if let target = provider.draftHandoffTarget(conversation: conversation, draftText: nil) {
                return target
            }
        }

        return DeepLinkCatalog.handoffTarget(
            forAppID: appID,
            handles: personHandles,
            providerThreadID: conversation?.providerThreadID,
            threadWebURL: threadWebURL
        )
    }
}
