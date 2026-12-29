import Foundation
import NotifdexArchive

/// Supported communication channels for quick-call and deep-link handoff targets (#352).
public enum CommunicationChannel: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case phone = "phone"
    case facetimeVideo = "facetime_video"
    case facetimeAudio = "facetime_audio"
    case messages = "messages"
    case mail = "mail"
    case whatsapp = "whatsapp"
    case linkedin = "linkedin"
    case instagram = "instagram"
    case x = "x"
    case wechat = "wechat"
    case github = "github"
    case slack = "slack"
    case linear = "linear"
}

/// Action kind exposed on quick-action bars and handoff buttons (#352).
public enum QuickActionKind: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case call = "call"
    case videoCall = "video_call"
    case audioCall = "audio_call"
    case message = "message"
    case email = "email"
    case openThread = "open_thread"
}

/// Lightweight platform + handle tuple passed into `DeepLinkCatalog` and `ReplyRouter`.
public struct ContactChannelHandle: Codable, Equatable, Hashable, Sendable {
    public let platform: String
    public let identifier: String

    public init(platform: String, identifier: String) {
        self.platform = platform
        self.identifier = identifier
    }
}

/// Concrete quick-call or deep-link handoff target with optional web fallback.
/// Security invariant: `primaryURL` and `fallbackURL` NEVER embed message bodies, drafts, or secrets.
public struct QuickActionTarget: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let channel: CommunicationChannel
    public let kind: QuickActionKind
    public let label: String
    public let primaryURL: URL
    public let fallbackURL: URL?
    public let requiresClipboardHandoff: Bool

    public init(
        id: String,
        channel: CommunicationChannel,
        kind: QuickActionKind,
        label: String,
        primaryURL: URL,
        fallbackURL: URL? = nil,
        requiresClipboardHandoff: Bool = false
    ) {
        self.id = id
        self.channel = channel
        self.kind = kind
        self.label = label
        self.primaryURL = primaryURL
        self.fallbackURL = fallbackURL
        self.requiresClipboardHandoff = requiresClipboardHandoff
    }
}

/// Pure-Swift catalog of safe communication URL builders and quick-action prioritization (#352).
///
/// Privacy guarantees:
/// - Never embeds message text, draft text, notification content, or credentials in any URL.
/// - Strictly sanitizes phone numbers, email addresses, and social handles before URL construction.
/// - Copy-to-clipboard + open-app (`requiresClipboardHandoff == true`) is the default for messaging handoffs.
public enum DeepLinkCatalog {

    // MARK: - Channel Normalization

    public static func channel(forAppID appID: String) -> CommunicationChannel? {
        let normalized = normalizeToken(appID)
        switch normalized {
        case "phone", "call", "mobile":
            return .phone
        case "facetime", "facetime_video", "facetimevideo":
            return .facetimeVideo
        case "facetime_audio", "facetimeaudio":
            return .facetimeAudio
        case "messages", "imessage", "sms", "text", "com.apple.mobilesms":
            return .messages
        case "mail", "email", "gmail", "outlook", "spark", "hey", "fastmail", "com.apple.mail":
            return .mail
        case "whatsapp", "wa", "net.whatsapp.whatsapp":
            return .whatsapp
        case "linkedin", "com.linkedin.linkedin":
            return .linkedin
        case "instagram", "ig", "com.burbn.instagram":
            return .instagram
        case "x", "twitter", "com.atebits.tweetie2":
            return .x
        case "wechat", "weixin", "com.tencent.xin":
            return .wechat
        case "github", "com.github.stormcrow":
            return .github
        case "slack", "com.tinyspeck.slackmacgap", "com.tinyspeck.chatlyio":
            return .slack
        case "linear", "com.linear":
            return .linear
        default:
            return nil
        }
    }

    // MARK: - Sanitization Helpers

    /// Sanitizes a phone number into E.164-compatible digits (optional leading `+` plus 3..20 ASCII digits).
    /// Returns `nil` for invalid or potentially unsafe strings.
    public static func sanitizePhoneNumber(_ raw: String) -> String? {
        let stripped = stripDirectionMarks(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else { return nil }

        let forbiddenChars = CharacterSet(charactersIn: "?&#/\\@;\"'<>[]{}`")
        if stripped.rangeOfCharacter(from: forbiddenChars) != nil {
            return nil
        }
        if stripped.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return nil
        }

        var hasLeadingPlus = false
        var digits = ""
        for (index, scalar) in stripped.unicodeScalars.enumerated() {
            if index == 0 && scalar == "+" {
                hasLeadingPlus = true
                continue
            }
            if scalar >= "0" && scalar <= "9" {
                digits.unicodeScalars.append(scalar)
            } else if scalar == " " || scalar == "-" || scalar == "(" || scalar == ")" || scalar == "." || scalar == "\u{00A0}" {
                continue
            } else {
                return nil
            }
        }

        guard digits.count >= 3 && digits.count <= 20 else { return nil }
        return hasLeadingPlus ? "+\(digits)" : digits
    }

    /// Extracts pure ASCII digits for endpoints such as `wa.me/<digits>` and `whatsapp://send?phone=<digits>`.
    public static func sanitizePhoneDigitsOnly(_ raw: String) -> String? {
        guard let sanitized = sanitizePhoneNumber(raw) else { return nil }
        return sanitized.hasPrefix("+") ? String(sanitized.dropFirst()) : sanitized
    }

    /// Sanitizes an email address (`local@domain.tld`) rejecting query/path/control injection characters.
    public static func sanitizeEmail(_ raw: String) -> String? {
        var cleaned = stripDirectionMarks(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.lowercased().hasPrefix("mailto:") {
            cleaned = String(cleaned.dropFirst("mailto:".count))
        }
        guard !cleaned.isEmpty, cleaned.count <= 254 else { return nil }

        let disallowed = CharacterSet.whitespacesAndNewlines
            .union(.controlCharacters)
            .union(CharacterSet(charactersIn: "?&#/\\;\"'<>[]{}()`"))
        guard cleaned.rangeOfCharacter(from: disallowed) == nil else { return nil }

        let parts = cleaned.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let local = String(parts[0])
        let domain = String(parts[1])
        guard !local.isEmpty,
              !domain.isEmpty,
              domain.contains("."),
              !domain.hasPrefix("."),
              !domain.hasSuffix("."),
              !domain.contains("..") else {
            return nil
        }
        return "\(local)@\(domain.lowercased())"
    }

    /// Sanitizes a social handle (strips leading `@` and optional `provider:` prefix; rejects path/query chars).
    public static func sanitizeHandle(_ raw: String, providerPrefix: String? = nil) -> String? {
        var cleaned = stripDirectionMarks(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        if let providerPrefix, !providerPrefix.isEmpty {
            let prefixToken = "\(providerPrefix.lowercased()):"
            if cleaned.lowercased().hasPrefix(prefixToken) {
                cleaned = String(cleaned.dropFirst(prefixToken.count))
            }
        }
        while cleaned.hasPrefix("@") {
            cleaned.removeFirst()
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.count <= 100, cleaned != ".", cleaned != ".." else { return nil }

        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        guard cleaned.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            return nil
        }
        return cleaned
    }

    /// Validates an existing thread web URL is `https://` or `http://` with a non-empty host.
    public static func sanitizeWebURL(_ url: URL?) -> URL? {
        guard let url,
              let scheme = url.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url
    }

    // MARK: - Safe URL Builders (Zero Message Text Embedded)

    public static func phoneCallURL(phoneNumber: String) -> URL? {
        guard let sanitized = sanitizePhoneNumber(phoneNumber) else { return nil }
        return URL(string: "tel:\(sanitized)")
    }

    public static func faceTimeVideoURL(destination: String) -> URL? {
        guard let target = sanitizePhoneNumber(destination) ?? sanitizeEmail(destination) else { return nil }
        return URL(string: "facetime:\(target)")
    }

    public static func faceTimeAudioURL(destination: String) -> URL? {
        guard let target = sanitizePhoneNumber(destination) ?? sanitizeEmail(destination) else { return nil }
        return URL(string: "facetime-audio:\(target)")
    }

    public static func messagesURL(destination: String) -> URL? {
        guard let target = sanitizePhoneNumber(destination) ?? sanitizeEmail(destination) else { return nil }
        return URL(string: "sms:\(target)")
    }

    public static func mailURL(email: String) -> URL? {
        guard let sanitized = sanitizeEmail(email) else { return nil }
        return URL(string: "mailto:\(sanitized)")
    }

    public static func whatsAppURLs(phoneNumber: String?) -> (primary: URL, fallback: URL?) {
        if let phoneNumber, let digits = sanitizePhoneDigitsOnly(phoneNumber),
           let primary = URL(string: "whatsapp://send?phone=\(digits)"),
           let fallback = URL(string: "https://wa.me/\(digits)") {
            return (primary, fallback)
        }
        return (
            URL(string: "whatsapp://")!,
            URL(string: "https://web.whatsapp.com/")
        )
    }

    public static func linkedInURLs(
        handle: String? = nil,
        threadWebURL: URL? = nil
    ) -> (primary: URL, fallback: URL?) {
        let messagingURL = URL(string: "https://www.linkedin.com/messaging/")!
        if let safeWeb = sanitizeWebURL(threadWebURL),
           hostMatchesDomain(safeWeb.host, domain: "linkedin.com") {
            return (safeWeb, messagingURL)
        }
        if let handle, let sanitized = sanitizeHandle(handle, providerPrefix: "linkedin"),
           let profileURL = URL(string: "https://www.linkedin.com/in/\(sanitized)") {
            return (profileURL, messagingURL)
        }
        return (messagingURL, nil)
    }

    public static func instagramURLs(
        handle: String? = nil,
        threadWebURL: URL? = nil
    ) -> (primary: URL, fallback: URL?) {
        let inboxWeb = URL(string: "https://www.instagram.com/direct/inbox/")!
        if let safeWeb = sanitizeWebURL(threadWebURL),
           hostMatchesDomain(safeWeb.host, domain: "instagram.com") {
            return (safeWeb, inboxWeb)
        }
        if let handle, let sanitized = sanitizeHandle(handle, providerPrefix: "instagram"),
           let appURL = URL(string: "instagram://user?username=\(sanitized)"),
           let webURL = URL(string: "https://www.instagram.com/\(sanitized)/") {
            return (appURL, webURL)
        }
        return (URL(string: "instagram://direct-inbox")!, inboxWeb)
    }

    public static func xURLs(
        handle: String? = nil,
        threadWebURL: URL? = nil
    ) -> (primary: URL, fallback: URL?) {
        let notificationsWeb = URL(string: "https://x.com/notifications")!
        if let safeWeb = sanitizeWebURL(threadWebURL),
           hostMatchesDomain(safeWeb.host, domain: "x.com") || hostMatchesDomain(safeWeb.host, domain: "twitter.com") {
            return (safeWeb, notificationsWeb)
        }
        if let handle, let sanitized = sanitizeHandle(handle, providerPrefix: "x")
            ?? sanitizeHandle(handle, providerPrefix: "twitter"),
           let appURL = URL(string: "twitter://user?screen_name=\(sanitized)"),
           let webURL = URL(string: "https://x.com/\(sanitized)") {
            return (appURL, webURL)
        }
        return (notificationsWeb, nil)
    }

    public static func weChatURLs(handle: String? = nil) -> (primary: URL, fallback: URL?) {
        _ = handle // WeChat has no safe public handle URL scheme; open app and let user paste.
        return (
            URL(string: "weixin://")!,
            URL(string: "https://www.wechat.com/")
        )
    }

    public static func gitHubURLs(
        providerThreadID: String? = nil,
        handle: String? = nil,
        threadWebURL: URL? = nil
    ) -> (primary: URL, fallback: URL?) {
        let notificationsWeb = URL(string: "https://github.com/notifications")!
        if let safeWeb = sanitizeWebURL(threadWebURL),
           hostMatchesDomain(safeWeb.host, domain: "github.com") {
            return (safeWeb, notificationsWeb)
        }
        if let providerThreadID,
           let reference = GitHubThreadReference.parse(providerThreadID),
           let htmlURL = reference.htmlURL {
            return (htmlURL, notificationsWeb)
        }
        if let handle, let sanitized = sanitizeHandle(handle, providerPrefix: "github"),
           let profileURL = URL(string: "https://github.com/\(sanitized)") {
            return (profileURL, notificationsWeb)
        }
        return (notificationsWeb, nil)
    }

    public static func slackURLs(
        threadWebURL: URL? = nil
    ) -> (primary: URL, fallback: URL?) {
        let appHome = URL(string: "https://app.slack.com/")!
        if let safeWeb = sanitizeWebURL(threadWebURL),
           hostMatchesDomain(safeWeb.host, domain: "slack.com") {
            return (safeWeb, appHome)
        }
        return (appHome, nil)
    }

    public static func linearURLs(
        threadWebURL: URL? = nil
    ) -> (primary: URL, fallback: URL?) {
        let appHome = URL(string: "https://linear.app/")!
        if let safeWeb = sanitizeWebURL(threadWebURL),
           hostMatchesDomain(safeWeb.host, domain: "linear.app") {
            return (safeWeb, appHome)
        }
        return (appHome, nil)
    }

    // MARK: - Default Handoff Target

    /// Builds a privacy-safe `HandoffReplyTarget` (copy-to-clipboard + open app/web) for `appID`.
    public static func handoffTarget(
        forAppID appID: String,
        handles: [ContactChannelHandle] = [],
        providerThreadID: String? = nil,
        threadWebURL: URL? = nil
    ) -> HandoffReplyTarget? {
        guard let resolvedChannel = channel(forAppID: appID) else {
            if let safeWeb = sanitizeWebURL(threadWebURL) {
                let label = appID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "Open Thread"
                    : "Open in \(appID)"
                return HandoffReplyTarget(
                    providerID: normalizeToken(appID),
                    destinationURL: safeWeb,
                    fallbackURL: nil,
                    supportsPrefilledDraft: false,
                    requiresClipboardHandoff: true,
                    displayLabel: label,
                    precision: .exactConversation
                )
            }
            return nil
        }

        let phone = bestPhoneNumber(in: handles, preferredPlatform: appID)
        let email = bestEmail(in: handles, preferredPlatform: appID)

        switch resolvedChannel {
        case .phone:
            guard let phone, let url = phoneCallURL(phoneNumber: phone) else { return nil }
            return HandoffReplyTarget(
                providerID: resolvedChannel.rawValue,
                destinationURL: url,
                fallbackURL: nil,
                supportsPrefilledDraft: false,
                requiresClipboardHandoff: false,
                displayLabel: "Call",
                precision: .exactConversation
            )
        case .facetimeVideo:
            guard let dest = phone ?? email, let url = faceTimeVideoURL(destination: dest) else { return nil }
            return HandoffReplyTarget(
                providerID: resolvedChannel.rawValue,
                destinationURL: url,
                fallbackURL: nil,
                supportsPrefilledDraft: false,
                requiresClipboardHandoff: false,
                displayLabel: "FaceTime Video",
                precision: .exactConversation
            )
        case .facetimeAudio:
            guard let dest = phone ?? email, let url = faceTimeAudioURL(destination: dest) else { return nil }
            return HandoffReplyTarget(
                providerID: resolvedChannel.rawValue,
                destinationURL: url,
                fallbackURL: nil,
                supportsPrefilledDraft: false,
                requiresClipboardHandoff: false,
                displayLabel: "FaceTime Audio",
                precision: .exactConversation
            )
        case .messages:
            let destination = bestDestination(in: handles, matching: .messages) ?? phone ?? email
            guard let url = destination.flatMap(messagesURL(destination:)) else {
                // Never emit bare `sms:` which triggers a blank compose trap.
                return nil
            }
            return HandoffReplyTarget(
                providerID: resolvedChannel.rawValue,
                destinationURL: url,
                fallbackURL: nil,
                supportsPrefilledDraft: false,
                requiresClipboardHandoff: true,
                displayLabel: "Open in Messages",
                precision: .exactConversation
            )
        case .mail:
            if let targetEmail = email, let url = mailURL(email: targetEmail) {
                return HandoffReplyTarget(
                    providerID: resolvedChannel.rawValue,
                    destinationURL: url,
                    fallbackURL: nil,
                    supportsPrefilledDraft: false,
                    requiresClipboardHandoff: true,
                    displayLabel: "Open in Mail",
                    precision: .addressedCompose
                )
            }
            if normalizeToken(appID) == "gmail" {
                return HandoffReplyTarget(
                    providerID: resolvedChannel.rawValue,
                    destinationURL: URL(string: "https://mail.google.com/")!,
                    fallbackURL: nil,
                    supportsPrefilledDraft: false,
                    requiresClipboardHandoff: true,
                    displayLabel: "Open in Gmail",
                    precision: .appInbox
                )
            }
            // Never emit bare `mailto:` which triggers a blank compose trap.
            return nil
        case .whatsapp:
            let waPhone = bestPhoneNumber(in: handles, preferredPlatform: "whatsapp") ?? phone
            let hasVerifiedPhone = waPhone.flatMap(sanitizePhoneDigitsOnly(_:)) != nil
            let urls = whatsAppURLs(phoneNumber: waPhone)
            return HandoffReplyTarget(
                providerID: resolvedChannel.rawValue,
                destinationURL: urls.primary,
                fallbackURL: urls.fallback,
                supportsPrefilledDraft: false,
                requiresClipboardHandoff: true,
                displayLabel: "Open in WhatsApp",
                precision: hasVerifiedPhone ? .exactConversation : .appInbox
            )
        case .linkedin:
            let handle = bestPlatformHandle(in: handles, channel: .linkedin)
            let hasExactThread = sanitizeWebURL(threadWebURL).map { hostMatchesDomain($0.host, domain: "linkedin.com") } ?? false
            let urls = linkedInURLs(handle: handle, threadWebURL: threadWebURL)
            return HandoffReplyTarget(
                providerID: resolvedChannel.rawValue,
                destinationURL: urls.primary,
                fallbackURL: urls.fallback,
                supportsPrefilledDraft: false,
                requiresClipboardHandoff: true,
                displayLabel: "Open in LinkedIn",
                precision: hasExactThread ? .exactConversation : .appInbox
            )
        case .instagram:
            let handle = bestPlatformHandle(in: handles, channel: .instagram)
            let hasExactThread = sanitizeWebURL(threadWebURL).map { hostMatchesDomain($0.host, domain: "instagram.com") } ?? false
            let urls = instagramURLs(handle: handle, threadWebURL: threadWebURL)
            return HandoffReplyTarget(
                providerID: resolvedChannel.rawValue,
                destinationURL: urls.primary,
                fallbackURL: urls.fallback,
                supportsPrefilledDraft: false,
                requiresClipboardHandoff: true,
                displayLabel: "Open in Instagram",
                precision: hasExactThread ? .exactConversation : .appInbox
            )
        case .x:
            let handle = bestPlatformHandle(in: handles, channel: .x)
            let hasExactThread = sanitizeWebURL(threadWebURL).map {
                hostMatchesDomain($0.host, domain: "x.com") || hostMatchesDomain($0.host, domain: "twitter.com")
            } ?? false
            let urls = xURLs(handle: handle, threadWebURL: threadWebURL)
            return HandoffReplyTarget(
                providerID: resolvedChannel.rawValue,
                destinationURL: urls.primary,
                fallbackURL: urls.fallback,
                supportsPrefilledDraft: false,
                requiresClipboardHandoff: true,
                displayLabel: "Open in X",
                precision: hasExactThread ? .exactConversation : .appInbox
            )
        case .wechat:
            let handle = bestPlatformHandle(in: handles, channel: .wechat)
            let urls = weChatURLs(handle: handle)
            return HandoffReplyTarget(
                providerID: resolvedChannel.rawValue,
                destinationURL: urls.primary,
                fallbackURL: urls.fallback,
                supportsPrefilledDraft: false,
                requiresClipboardHandoff: true,
                displayLabel: "Open in WeChat",
                precision: .appInbox
            )
        case .github:
            let handle = bestPlatformHandle(in: handles, channel: .github)
            let hasExactWebThread = sanitizeWebURL(threadWebURL).map { hostMatchesDomain($0.host, domain: "github.com") } ?? false
            let hasExactParsedThread = providerThreadID.flatMap { GitHubThreadReference.parse($0)?.htmlURL } != nil
            let urls = gitHubURLs(
                providerThreadID: providerThreadID,
                handle: handle,
                threadWebURL: threadWebURL
            )
            return HandoffReplyTarget(
                providerID: resolvedChannel.rawValue,
                destinationURL: urls.primary,
                fallbackURL: urls.fallback,
                supportsPrefilledDraft: false,
                requiresClipboardHandoff: true,
                displayLabel: "Open in GitHub",
                precision: (hasExactWebThread || hasExactParsedThread) ? .exactConversation : .appInbox
            )
        case .slack:
            let hasExactThread = sanitizeWebURL(threadWebURL).map { hostMatchesDomain($0.host, domain: "slack.com") } ?? false
            let urls = slackURLs(threadWebURL: threadWebURL)
            return HandoffReplyTarget(
                providerID: resolvedChannel.rawValue,
                destinationURL: urls.primary,
                fallbackURL: urls.fallback,
                supportsPrefilledDraft: false,
                requiresClipboardHandoff: true,
                displayLabel: "Open in Slack",
                precision: hasExactThread ? .exactConversation : .appInbox
            )
        case .linear:
            let hasExactThread = sanitizeWebURL(threadWebURL).map { hostMatchesDomain($0.host, domain: "linear.app") } ?? false
            let urls = linearURLs(threadWebURL: threadWebURL)
            return HandoffReplyTarget(
                providerID: resolvedChannel.rawValue,
                destinationURL: urls.primary,
                fallbackURL: urls.fallback,
                supportsPrefilledDraft: false,
                requiresClipboardHandoff: true,
                displayLabel: "Open in Linear",
                precision: hasExactThread ? .exactConversation : .appInbox
            )
        }
    }

    // MARK: - Prioritized Quick Actions (#352)

    /// Returns prioritized quick-call and handoff targets for an alert or person profile.
    public static func quickActions(
        forAppID appID: String,
        handles: [ContactChannelHandle],
        preferredChannel: CommunicationChannel? = nil,
        threadWebURL: URL? = nil
    ) -> [QuickActionTarget] {
        let activeChannel = preferredChannel ?? channel(forAppID: appID)
        let phone = bestPhoneNumber(in: handles, preferredPlatform: appID)
        let email = bestEmail(in: handles, preferredPlatform: appID)

        var candidates: [QuickActionTarget] = []
        var seenKeys = Set<String>()

        func appendUnique(_ target: QuickActionTarget) {
            let dedupKey = "\(target.channel.rawValue)::\(target.kind.rawValue)"
            guard seenKeys.insert(dedupKey).inserted else { return }
            candidates.append(target)
        }

        // 1. Call & FaceTime quick actions whenever a phone number or email destination is known.
        if let phone, let telURL = phoneCallURL(phoneNumber: phone) {
            appendUnique(QuickActionTarget(
                id: "call::phone",
                channel: .phone,
                kind: .call,
                label: "Call",
                primaryURL: telURL,
                fallbackURL: nil,
                requiresClipboardHandoff: false
            ))
        }
        if let ftDest = phone ?? email {
            if let audioURL = faceTimeAudioURL(destination: ftDest) {
                appendUnique(QuickActionTarget(
                    id: "audio_call::facetime_audio",
                    channel: .facetimeAudio,
                    kind: .audioCall,
                    label: "FaceTime Audio",
                    primaryURL: audioURL,
                    fallbackURL: nil,
                    requiresClipboardHandoff: false
                ))
            }
            if let videoURL = faceTimeVideoURL(destination: ftDest) {
                appendUnique(QuickActionTarget(
                    id: "video_call::facetime_video",
                    channel: .facetimeVideo,
                    kind: .videoCall,
                    label: "FaceTime Video",
                    primaryURL: videoURL,
                    fallbackURL: nil,
                    requiresClipboardHandoff: false
                ))
            }
        }

        // 2. Messaging & Mail actions from handles or active app channel.
        if let smsDest = bestDestination(in: handles, matching: .messages) ?? phone ?? email,
           let smsURL = messagesURL(destination: smsDest) {
            appendUnique(QuickActionTarget(
                id: "message::messages",
                channel: .messages,
                kind: .message,
                label: "Messages",
                primaryURL: smsURL,
                fallbackURL: nil,
                requiresClipboardHandoff: true
            ))
        }

        if let waPhone = bestPhoneNumber(in: handles, preferredPlatform: "whatsapp")
            ?? (activeChannel == .whatsapp ? phone : nil) {
            let urls = whatsAppURLs(phoneNumber: waPhone)
            appendUnique(QuickActionTarget(
                id: "message::whatsapp",
                channel: .whatsapp,
                kind: .message,
                label: "WhatsApp",
                primaryURL: urls.primary,
                fallbackURL: urls.fallback,
                requiresClipboardHandoff: true
            ))
        } else if activeChannel == .whatsapp {
            let urls = whatsAppURLs(phoneNumber: nil)
            appendUnique(QuickActionTarget(
                id: "message::whatsapp",
                channel: .whatsapp,
                kind: .message,
                label: "WhatsApp",
                primaryURL: urls.primary,
                fallbackURL: urls.fallback,
                requiresClipboardHandoff: true
            ))
        }

        if let email, let mailto = mailURL(email: email) {
            appendUnique(QuickActionTarget(
                id: "email::mail",
                channel: .mail,
                kind: .email,
                label: "Email",
                primaryURL: mailto,
                fallbackURL: nil,
                requiresClipboardHandoff: true
            ))
        }

        // 3. Social / web-thread channels (added when present in handles or matching activeChannel).
        let socialChannels: [CommunicationChannel] = [.github, .linear, .slack, .linkedin, .instagram, .x, .wechat]
        for social in socialChannels {
            let handle = bestPlatformHandle(in: handles, channel: social)
            let isRelevant = (activeChannel == social) || (handle != nil)
            guard isRelevant else { continue }
            let targetURLs: (primary: URL, fallback: URL?)
            let label: String
            let kind: QuickActionKind
            switch social {
            case .github:
                targetURLs = gitHubURLs(handle: handle, threadWebURL: activeChannel == .github ? threadWebURL : nil)
                label = "GitHub"
                kind = .openThread
            case .linear:
                targetURLs = linearURLs(threadWebURL: activeChannel == .linear ? threadWebURL : nil)
                label = "Linear"
                kind = .openThread
            case .slack:
                targetURLs = slackURLs(threadWebURL: activeChannel == .slack ? threadWebURL : nil)
                label = "Slack"
                kind = .openThread
            case .linkedin:
                targetURLs = linkedInURLs(handle: handle, threadWebURL: activeChannel == .linkedin ? threadWebURL : nil)
                label = "LinkedIn"
                kind = .openThread
            case .instagram:
                targetURLs = instagramURLs(handle: handle, threadWebURL: activeChannel == .instagram ? threadWebURL : nil)
                label = "Instagram"
                kind = .message
            case .x:
                targetURLs = xURLs(handle: handle, threadWebURL: activeChannel == .x ? threadWebURL : nil)
                label = "X"
                kind = .openThread
            case .wechat:
                targetURLs = weChatURLs(handle: handle)
                label = "WeChat"
                kind = .message
            default:
                continue
            }
            appendUnique(QuickActionTarget(
                id: "\(kind.rawValue)::\(social.rawValue)",
                channel: social,
                kind: kind,
                label: label,
                primaryURL: targetURLs.primary,
                fallbackURL: targetURLs.fallback,
                requiresClipboardHandoff: true
            ))
        }

        // Prioritize: preferred/active channel first, then call actions, then messages/email, then openThread.
        return candidates.sorted { lhs, rhs in
            let lhsRank = priorityRank(for: lhs, activeChannel: activeChannel)
            let rhsRank = priorityRank(for: rhs, activeChannel: activeChannel)
            if lhsRank != rhsRank {
                return lhsRank < rhsRank
            }
            return lhs.id < rhs.id
        }
    }

    // MARK: - Private Helpers

    private static func priorityRank(
        for target: QuickActionTarget,
        activeChannel: CommunicationChannel?
    ) -> Int {
        if let activeChannel, target.channel == activeChannel {
            return 0
        }
        switch target.kind {
        case .call:
            return 10
        case .audioCall:
            return 11
        case .videoCall:
            return 12
        case .message:
            return 20
        case .email:
            return 25
        case .openThread:
            return 30
        }
    }

    private static func hostMatchesDomain(_ host: String?, domain: String) -> Bool {
        guard let normalized = host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !normalized.isEmpty else {
            return false
        }
        return normalized == domain || normalized.hasSuffix(".\(domain)")
    }

    private static func normalizeToken(_ value: String) -> String {
        stripDirectionMarks(value)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    private static func stripDirectionMarks(_ value: String) -> String {
        let directionScalars: Set<Unicode.Scalar> = [
            "\u{200E}", "\u{200F}", "\u{202A}", "\u{202B}", "\u{202C}", "\u{202D}", "\u{202E}",
            "\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}"
        ]
        return String(value.unicodeScalars.filter { !directionScalars.contains($0) })
    }

    private static func bestPhoneNumber(
        in handles: [ContactChannelHandle],
        preferredPlatform: String?
    ) -> String? {
        if let preferredPlatform {
            let preferredKey = normalizeToken(preferredPlatform)
            for handle in handles where normalizeToken(handle.platform) == preferredKey {
                if let sanitized = sanitizePhoneNumber(handle.identifier) {
                    return sanitized
                }
            }
        }
        let phonePlatforms: Set<String> = ["phone", "mobile", "whatsapp", "messages", "imessage", "sms", "facetime"]
        for handle in handles where phonePlatforms.contains(normalizeToken(handle.platform)) {
            if let sanitized = sanitizePhoneNumber(handle.identifier) {
                return sanitized
            }
        }
        for handle in handles {
            if let sanitized = sanitizePhoneNumber(handle.identifier) {
                return sanitized
            }
        }
        return nil
    }

    private static func bestEmail(
        in handles: [ContactChannelHandle],
        preferredPlatform: String?
    ) -> String? {
        if let preferredPlatform {
            let preferredKey = normalizeToken(preferredPlatform)
            for handle in handles where normalizeToken(handle.platform) == preferredKey {
                if let sanitized = sanitizeEmail(handle.identifier) {
                    return sanitized
                }
            }
        }
        let emailPlatforms: Set<String> = ["email", "mail", "gmail", "outlook", "messages", "imessage", "facetime"]
        for handle in handles where emailPlatforms.contains(normalizeToken(handle.platform)) {
            if let sanitized = sanitizeEmail(handle.identifier) {
                return sanitized
            }
        }
        for handle in handles {
            if let sanitized = sanitizeEmail(handle.identifier) {
                return sanitized
            }
        }
        return nil
    }

    private static func bestDestination(
        in handles: [ContactChannelHandle],
        matching targetChannel: CommunicationChannel
    ) -> String? {
        for handle in handles where channel(forAppID: handle.platform) == targetChannel {
            if let phone = sanitizePhoneNumber(handle.identifier) {
                return phone
            }
            if let email = sanitizeEmail(handle.identifier) {
                return email
            }
        }
        return nil
    }

    private static func bestPlatformHandle(
        in handles: [ContactChannelHandle],
        channel targetChannel: CommunicationChannel
    ) -> String? {
        for handle in handles where channel(forAppID: handle.platform) == targetChannel {
            if let sanitized = sanitizeHandle(handle.identifier, providerPrefix: targetChannel.rawValue) {
                return sanitized
            }
        }
        return nil
    }
}
