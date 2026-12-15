import Foundation

/// A curated iOS app launch target resolved from a notification's app label or bundle identifier.
///
/// All candidate URLs are static schemes (never interpolating captured notification text).
public struct IOSAppLaunchTarget: Equatable, Sendable {
    public let canonicalAppName: String
    public let candidateURLs: [URL]

    public var primaryURL: URL {
        candidateURLs[0]
    }

    public init?(canonicalAppName: String, candidateURLs: [URL]) {
        guard !candidateURLs.isEmpty else { return nil }
        self.canonicalAppName = canonicalAppName
        self.candidateURLs = candidateURLs
    }
}

/// Resolves normalized notification app labels and macOS/iOS bundle identifiers to public iOS URL schemes.
///
/// ## App Store Compliance Note
/// Launching uses direct `UIApplication.shared.open(_:options:completionHandler:)` on explicit user tap
/// rather than pre-flighting installed apps with `canOpenURL(_:)`. This avoids expanding
/// `LSApplicationQueriesSchemes` in `Info.plist` (preventing installed-app enumeration / fingerprinting
/// concerns during App Review) while still supporting sequential fallback across candidate schemes
/// (e.g., `x://` -> `twitter://`) and reporting failure cleanly when the app is not installed.
public enum IOSAppLaunchResolver {
    public typealias URLOpener = @MainActor (URL, @escaping @MainActor (Bool) -> Void) -> Void

    private struct AppMapping {
        let canonicalName: String
        let normalizedLabels: Set<String>
        let normalizedBundleIDs: Set<String>
        let schemeURLs: [String]
    }

    private static let mappings: [AppMapping] = [
        AppMapping(
            canonicalName: "Mail",
            normalizedLabels: ["mail", "apple mail"],
            normalizedBundleIDs: ["com.apple.mobilemail", "com.apple.mail"],
            schemeURLs: ["message://"]
        ),
        AppMapping(
            canonicalName: "Messages",
            normalizedLabels: ["messages", "imessage"],
            normalizedBundleIDs: ["com.apple.mobilesms", "com.apple.sms"],
            schemeURLs: ["sms://"]
        ),
        AppMapping(
            canonicalName: "Gmail",
            normalizedLabels: ["gmail", "google mail"],
            normalizedBundleIDs: ["com.google.gmail"],
            schemeURLs: ["googlegmail://"]
        ),
        AppMapping(
            canonicalName: "WhatsApp",
            normalizedLabels: ["whatsapp", "whatsapp business", "whatsapp messenger"],
            normalizedBundleIDs: [
                "net.whatsapp.whatsapp",
                "net.whatsapp.whatsapp.business",
                "desktop.whatsapp"
            ],
            schemeURLs: ["whatsapp://"]
        ),
        AppMapping(
            canonicalName: "Slack",
            normalizedLabels: ["slack"],
            normalizedBundleIDs: ["com.tinyspeck.chatlyio", "com.tinyspeck.slackmacgap"],
            schemeURLs: ["slack://"]
        ),
        AppMapping(
            canonicalName: "Discord",
            normalizedLabels: ["discord"],
            normalizedBundleIDs: ["com.hammerandchisel.discord", "com.hnc.discord"],
            schemeURLs: ["discord://"]
        ),
        AppMapping(
            canonicalName: "LinkedIn",
            normalizedLabels: ["linkedin"],
            normalizedBundleIDs: ["com.linkedin.linkedin"],
            schemeURLs: ["linkedin://"]
        ),
        AppMapping(
            canonicalName: "X",
            normalizedLabels: ["x", "twitter"],
            normalizedBundleIDs: ["com.atebits.tweetie2", "com.twitter.twitter-mac"],
            schemeURLs: ["x://", "twitter://"]
        ),
        AppMapping(
            canonicalName: "Telegram",
            normalizedLabels: ["telegram", "telegram lite"],
            normalizedBundleIDs: ["ph.telegra.telegraph", "ru.keepcoder.telegram"],
            schemeURLs: ["tg://", "telegram://"]
        ),
        AppMapping(
            canonicalName: "Outlook",
            normalizedLabels: ["outlook", "microsoft outlook"],
            normalizedBundleIDs: ["com.microsoft.office.outlook", "com.microsoft.outlook"],
            schemeURLs: ["ms-outlook://"]
        ),
        AppMapping(
            canonicalName: "Signal",
            normalizedLabels: ["signal"],
            normalizedBundleIDs: ["org.whispersystems.signal", "org.whispersystems.signal-desktop"],
            schemeURLs: ["sgnl://"]
        ),
        AppMapping(
            canonicalName: "Messenger",
            normalizedLabels: ["messenger", "facebook messenger"],
            normalizedBundleIDs: ["com.facebook.messenger", "com.facebook.archon"],
            schemeURLs: ["fb-messenger://"]
        ),
        AppMapping(
            canonicalName: "Instagram",
            normalizedLabels: ["instagram"],
            normalizedBundleIDs: ["com.burbn.instagram"],
            schemeURLs: ["instagram://"]
        ),
        AppMapping(
            canonicalName: "WeChat",
            normalizedLabels: ["wechat", "微信", "weixin"],
            normalizedBundleIDs: ["com.tencent.xin", "com.tencent.xinwechat"],
            schemeURLs: ["weixin://", "wechat://"]
        ),
        AppMapping(
            canonicalName: "Teams",
            normalizedLabels: ["teams", "microsoft teams"],
            normalizedBundleIDs: [
                "com.microsoft.skype.teams",
                "com.microsoft.teams",
                "com.microsoft.teams2"
            ],
            schemeURLs: ["msteams://"]
        ),
        AppMapping(
            canonicalName: "Calendar",
            normalizedLabels: ["calendar", "apple calendar"],
            normalizedBundleIDs: ["com.apple.mobilecal", "com.apple.ical"],
            schemeURLs: ["calshow://"]
        ),
        AppMapping(
            canonicalName: "Reminders",
            normalizedLabels: ["reminders"],
            normalizedBundleIDs: ["com.apple.reminders"],
            schemeURLs: ["x-apple-reminderkit://"]
        ),
        AppMapping(
            canonicalName: "Notes",
            normalizedLabels: ["notes", "apple notes"],
            normalizedBundleIDs: ["com.apple.mobilenotes", "com.apple.notes"],
            schemeURLs: ["mobilenotes://"]
        ),
        AppMapping(
            canonicalName: "FaceTime",
            normalizedLabels: ["facetime"],
            normalizedBundleIDs: ["com.apple.facetime"],
            schemeURLs: ["facetime://"]
        ),
        AppMapping(
            canonicalName: "Phone",
            normalizedLabels: ["phone"],
            normalizedBundleIDs: ["com.apple.mobilephone"],
            schemeURLs: ["mobilephone://"]
        )
    ]

    /// Resolves an app label and/or bundle ID to an ordered list of candidate iOS launch URLs.
    /// Returns `nil` for unknown, custom, or empty apps.
    public static func resolve(appLabel: String, bundleID: String? = nil) -> IOSAppLaunchTarget? {
        if let bundleID {
            let normalizedBundle = CaptureNormalizer.normalizeAppLabel(bundleID).lowercased()
            if !normalizedBundle.isEmpty,
               let match = mappings.first(where: { $0.normalizedBundleIDs.contains(normalizedBundle) }) {
                return target(from: match)
            }
        }

        let normalizedLabel = CaptureNormalizer.normalizeAppLabel(appLabel).lowercased()
        guard !normalizedLabel.isEmpty else { return nil }

        if let match = mappings.first(where: {
            $0.normalizedLabels.contains(normalizedLabel) || $0.normalizedBundleIDs.contains(normalizedLabel)
        }) {
            return target(from: match)
        }

        return nil
    }

    public static func canOpen(appLabel: String, bundleID: String? = nil) -> Bool {
        resolve(appLabel: appLabel, bundleID: bundleID) != nil
    }

    /// Attempts to open candidate URLs in order until one succeeds or all candidates fail.
    @MainActor
    public static func open(
        appLabel: String,
        bundleID: String? = nil,
        opener: @escaping URLOpener,
        completion: @escaping @MainActor (Bool) -> Void
    ) {
        guard let target = resolve(appLabel: appLabel, bundleID: bundleID) else {
            completion(false)
            return
        }
        openCandidates(target.candidateURLs, index: 0, opener: opener, completion: completion)
    }

    @MainActor
    private static func openCandidates(
        _ urls: [URL],
        index: Int,
        opener: @escaping URLOpener,
        completion: @escaping @MainActor (Bool) -> Void
    ) {
        guard index < urls.count else {
            completion(false)
            return
        }
        opener(urls[index]) { succeeded in
            if succeeded {
                completion(true)
            } else {
                openCandidates(urls, index: index + 1, opener: opener, completion: completion)
            }
        }
    }

    private static func target(from mapping: AppMapping) -> IOSAppLaunchTarget? {
        let urls = mapping.schemeURLs.compactMap(URL.init(string:))
        return IOSAppLaunchTarget(canonicalAppName: mapping.canonicalName, candidateURLs: urls)
    }
}
