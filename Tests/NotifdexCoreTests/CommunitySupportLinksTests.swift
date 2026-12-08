import XCTest
@testable import NotifdexCore

final class CommunitySupportLinksTests: XCTestCase {
    func testExpectedCommunityAndSupportURLs() {
        XCTAssertEqual(NotifdexCommunityLinks.slackURL.absoluteString, "https://notifdex.com/slack")
        XCTAssertEqual(NotifdexCommunityLinks.xURL.absoluteString, "https://x.com/notifdex")
        XCTAssertEqual(NotifdexCommunityLinks.supportEmailURL.absoluteString, "mailto:support@notifdex.com")
        XCTAssertEqual(NotifdexCommunityLinks.githubIssuesURL.absoluteString, "https://github.com/notifdex/notifdex/issues")
    }

    func testAllLinksOrderingSymbolsAndNoRawSlackInvite() {
        let links = NotifdexCommunityLinks.all
        XCTAssertEqual(links.map(\.id), ["slack", "x", "support-email", "github-issues"])
        XCTAssertEqual(links.map(\.title), [
            "Join Slack Community",
            "Follow on X (@notifdex)",
            "Email Support",
            "GitHub Issues",
        ])
        XCTAssertEqual(links.map(\.systemImage), [
            "bubble.left.and.bubble.right",
            "at",
            "envelope",
            "exclamationmark.bubble",
        ])
        for link in links {
            XCTAssertFalse(link.url.absoluteString.contains("join.slack.com"))
        }
    }
}
