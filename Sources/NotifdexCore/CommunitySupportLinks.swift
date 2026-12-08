import Foundation

/// A single external community or support channel surfaced in the iOS and macOS apps.
public struct CommunitySupportLink: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let systemImage: String
    public let url: URL

    public init(id: String, title: String, subtitle: String, systemImage: String, url: URL) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.url = url
    }
}

/// Shared Community & Support URLs used by both the iOS and macOS apps.
///
/// Slack is routed through `https://notifdex.com/slack` so invite rotations on
/// Cloudflare Pages never break older shipped builds. Native Apple SF Symbols are
/// used rather than bundled third-party trademarked logos.
public enum NotifdexCommunityLinks {
    public static let slackURL = URL(string: "https://notifdex.com/slack")!
    public static let xURL = URL(string: "https://x.com/notifdex")!
    public static let supportEmailURL = URL(string: "mailto:support@notifdex.com")!
    public static let githubIssuesURL = URL(string: "https://github.com/notifdex/notifdex/issues")!

    public static let slack = CommunitySupportLink(
        id: "slack",
        title: "Join Slack Community",
        subtitle: "Ask questions and share feedback",
        systemImage: "bubble.left.and.bubble.right",
        url: slackURL
    )

    public static let x = CommunitySupportLink(
        id: "x",
        title: "Follow on X (@notifdex)",
        subtitle: "Product updates and release notes",
        systemImage: "at",
        url: xURL
    )

    public static let supportEmail = CommunitySupportLink(
        id: "support-email",
        title: "Email Support",
        subtitle: "support@notifdex.com",
        systemImage: "envelope",
        url: supportEmailURL
    )

    public static let githubIssues = CommunitySupportLink(
        id: "github-issues",
        title: "GitHub Issues",
        subtitle: "Report bugs or request features",
        systemImage: "exclamationmark.bubble",
        url: githubIssuesURL
    )

    public static let all: [CommunitySupportLink] = [
        slack,
        x,
        supportEmail,
        githubIssues,
    ]
}
