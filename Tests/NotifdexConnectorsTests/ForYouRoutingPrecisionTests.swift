import XCTest
import Foundation
@testable import NotifdexArchive
@testable import NotifdexConnectors

final class ForYouRoutingPrecisionTests: XCTestCase {
    private let fixedNow = Date(timeIntervalSince1970: 1_766_900_000)

    // MARK: - 1. Bare sms: and mailto: Blank-Compose Traps Eliminated

    func testMessagesWithoutVerifiedTargetNeverEmitsBareSMS() {
        // Direct DeepLinkCatalog call with no handles
        XCTAssertNil(DeepLinkCatalog.handoffTarget(forAppID: "Messages", handles: []))
        XCTAssertNil(DeepLinkCatalog.handoffTarget(forAppID: "iMessage", handles: []))
        XCTAssertNil(DeepLinkCatalog.handoffTarget(forAppID: "com.apple.MobileSMS", handles: []))

        // Invalid / display-name-only handle
        let displayOnlyHandles = [
            ContactChannelHandle(platform: "Messages", identifier: "Alex Rivera")
        ]
        XCTAssertNil(DeepLinkCatalog.handoffTarget(forAppID: "Messages", handles: displayOnlyHandles))

        // ClosedAppsHandoffProvider with synthetic handoff thread ID
        let provider = ClosedAppsHandoffProvider(channel: .messages)
        let conv = ArchiveConversation(
            conversationID: "local::messages::1",
            accountID: "local::handoff::messages",
            appID: "Messages",
            providerThreadID: "handoff::obs::42",
            subject: "Alex Rivera",
            lastMessageAt: fixedNow
        )
        XCTAssertNil(provider?.draftHandoffTarget(conversation: conv, draftText: "Hello"))

        // ReplyRouter produces honest Tier 3 copyDraft with zero bare sms:
        let router = ReplyRouter(handoffProviders: ClosedAppsHandoffProvider.allProviders())
        let plan = router.resolve(appID: "Messages", conversation: conv, personHandles: displayOnlyHandles)
        XCTAssertFalse(plan.canReplyNatively)
        XCTAssertNil(plan.handoffTarget)
        XCTAssertEqual(plan.ctaTier, .copyDraft)
        XCTAssertEqual(plan.primaryActionLabel, "Copy draft")
        XCTAssertNil(plan.secondaryOpenLabel)
        XCTAssertNil(plan.secondaryOpenURL)
    }

    func testMailWithoutVerifiedEmailNeverEmitsBareMailto() {
        // Generic / Apple Mail without email -> nil (never bare mailto:)
        XCTAssertNil(DeepLinkCatalog.handoffTarget(forAppID: "Mail", handles: []))
        XCTAssertNil(DeepLinkCatalog.handoffTarget(forAppID: "com.apple.mail", handles: []))
        XCTAssertNil(DeepLinkCatalog.handoffTarget(forAppID: "Outlook", handles: []))

        let displayOnlyHandles = [
            ContactChannelHandle(platform: "Mail", identifier: "Maya Lin")
        ]
        let router = ReplyRouter(handoffProviders: ClosedAppsHandoffProvider.allProviders())
        let mailPlan = router.resolve(appID: "Mail", personHandles: displayOnlyHandles)
        XCTAssertNil(mailPlan.handoffTarget)
        XCTAssertEqual(mailPlan.ctaTier, .copyDraft)
        XCTAssertEqual(mailPlan.primaryActionLabel, "Copy draft")
        XCTAssertNil(mailPlan.secondaryOpenLabel)
        XCTAssertNil(mailPlan.secondaryOpenURL)

        // Gmail without verified email -> safe web inbox (https://mail.google.com/), never bare mailto:
        let gmailConv = ArchiveConversation(
            conversationID: "local::gmail::1",
            accountID: "local::handoff::mail",
            appID: "Gmail",
            providerThreadID: "handoff::obs::43",
            subject: "Weekly sync",
            lastMessageAt: fixedNow
        )
        let gmailPlan = router.resolve(appID: "Gmail", conversation: gmailConv, personHandles: [])
        XCTAssertEqual(gmailPlan.handoffTarget?.destinationURL.absoluteString, "https://mail.google.com/")
        XCTAssertEqual(gmailPlan.handoffTarget?.precision, .appInbox)
        XCTAssertEqual(gmailPlan.ctaTier, .copyDraft)
        XCTAssertEqual(gmailPlan.primaryActionLabel, "Copy draft")
        XCTAssertEqual(gmailPlan.secondaryOpenLabel, "Open Gmail")
        XCTAssertEqual(gmailPlan.secondaryOpenURL?.absoluteString, "https://mail.google.com/")
    }

    // MARK: - 2. threadWebURL-Before-Handle Precedence on Instagram & X

    func testInstagramPrioritizesThreadWebURLOverHandleAndMarksHandleOnlyAsAppInbox() throws {
        let threadURL = try XCTUnwrap(URL(string: "https://www.instagram.com/direct/t/17845678901234/"))
        let handles = [ContactChannelHandle(platform: "Instagram", identifier: "@maya_photos")]

        // Both handle and threadWebURL -> threadWebURL wins (.exactConversation)
        let directURLs = DeepLinkCatalog.instagramURLs(handle: "@maya_photos", threadWebURL: threadURL)
        XCTAssertEqual(directURLs.primary, threadURL)
        XCTAssertEqual(directURLs.fallback?.absoluteString, "https://www.instagram.com/direct/inbox/")

        let router = ReplyRouter(handoffProviders: ClosedAppsHandoffProvider.allProviders())
        let exactPlan = router.resolve(appID: "Instagram", personHandles: handles, threadWebURL: threadURL)
        XCTAssertEqual(exactPlan.handoffTarget?.destinationURL, threadURL)
        XCTAssertEqual(exactPlan.handoffTarget?.precision, .exactConversation)
        XCTAssertEqual(exactPlan.ctaTier, .copyAndOpenChat)
        XCTAssertEqual(exactPlan.primaryActionLabel, "Copy & Open Chat")
        XCTAssertNil(exactPlan.secondaryOpenLabel)

        // Handle only (profile link, NOT DM) -> .appInbox, Tier 3 Copy draft + Open Instagram
        let handleOnlyPlan = router.resolve(appID: "Instagram", personHandles: handles, threadWebURL: nil)
        XCTAssertEqual(handleOnlyPlan.handoffTarget?.destinationURL.absoluteString, "instagram://user?username=maya_photos")
        XCTAssertEqual(handleOnlyPlan.handoffTarget?.precision, .appInbox)
        XCTAssertEqual(handleOnlyPlan.ctaTier, .copyDraft)
        XCTAssertEqual(handleOnlyPlan.primaryActionLabel, "Copy draft")
        XCTAssertEqual(handleOnlyPlan.secondaryOpenLabel, "Open Instagram")
        XCTAssertEqual(handleOnlyPlan.secondaryOpenURL?.absoluteString, "instagram://user?username=maya_photos")
        XCTAssertEqual(handleOnlyPlan.secondaryOpenFallbackURL?.absoluteString, "https://www.instagram.com/maya_photos/")

        // Display-name only -> direct-inbox fallback, .appInbox, Tier 3 Copy draft + Open Instagram
        let displayOnlyPlan = router.resolve(appID: "Instagram", personHandles: [], threadWebURL: nil)
        XCTAssertEqual(displayOnlyPlan.handoffTarget?.destinationURL.absoluteString, "instagram://direct-inbox")
        XCTAssertEqual(displayOnlyPlan.handoffTarget?.precision, .appInbox)
        XCTAssertEqual(displayOnlyPlan.ctaTier, .copyDraft)
        XCTAssertEqual(displayOnlyPlan.primaryActionLabel, "Copy draft")
        XCTAssertEqual(displayOnlyPlan.secondaryOpenLabel, "Open Instagram")
    }

    func testXPrioritizesThreadWebURLOverHandleAndMarksHandleOnlyAsAppInbox() throws {
        let tweetURL = try XCTUnwrap(URL(string: "https://x.com/notifdex/status/1900000000000000001"))
        let handles = [ContactChannelHandle(platform: "X", identifier: "@notifdex")]

        // Both handle and threadWebURL -> threadWebURL wins (.exactConversation)
        let directURLs = DeepLinkCatalog.xURLs(handle: "@notifdex", threadWebURL: tweetURL)
        XCTAssertEqual(directURLs.primary, tweetURL)
        XCTAssertEqual(directURLs.fallback?.absoluteString, "https://x.com/notifications")

        let router = ReplyRouter(handoffProviders: ClosedAppsHandoffProvider.allProviders())
        let exactPlan = router.resolve(appID: "X", personHandles: handles, threadWebURL: tweetURL)
        XCTAssertEqual(exactPlan.handoffTarget?.destinationURL, tweetURL)
        XCTAssertEqual(exactPlan.handoffTarget?.precision, .exactConversation)
        XCTAssertEqual(exactPlan.ctaTier, .copyAndOpenChat)
        XCTAssertEqual(exactPlan.primaryActionLabel, "Copy & Open Chat")

        // Handle only (profile link, NOT DM/tweet) -> .appInbox, Tier 3 Copy draft + Open X
        let handleOnlyPlan = router.resolve(appID: "X", personHandles: handles, threadWebURL: nil)
        XCTAssertEqual(handleOnlyPlan.handoffTarget?.destinationURL.absoluteString, "twitter://user?screen_name=notifdex")
        XCTAssertEqual(handleOnlyPlan.handoffTarget?.precision, .appInbox)
        XCTAssertEqual(handleOnlyPlan.ctaTier, .copyDraft)
        XCTAssertEqual(handleOnlyPlan.primaryActionLabel, "Copy draft")
        XCTAssertEqual(handleOnlyPlan.secondaryOpenLabel, "Open X")

        // Cross-domain threadWebURL rejected -> does NOT claim .exactConversation
        let unrelatedURL = try XCTUnwrap(URL(string: "https://evil.example.com/status/123"))
        let rejectedPlan = router.resolve(appID: "X", personHandles: [], threadWebURL: unrelatedURL)
        XCTAssertEqual(rejectedPlan.handoffTarget?.destinationURL.absoluteString, "https://x.com/notifications")
        XCTAssertEqual(rejectedPlan.handoffTarget?.precision, .appInbox)
        XCTAssertEqual(rejectedPlan.ctaTier, .copyDraft)
    }

    // MARK: - 3. Slack & Linear Catalog + Provider Support

    func testSlackAndLinearVerifiedThreadVsDisplayNameOnlyFallbacks() throws {
        XCTAssertEqual(DeepLinkCatalog.channel(forAppID: "Slack"), .slack)
        XCTAssertEqual(DeepLinkCatalog.channel(forAppID: "com.tinyspeck.slackmacgap"), .slack)
        XCTAssertEqual(DeepLinkCatalog.channel(forAppID: "Linear"), .linear)
        XCTAssertEqual(DeepLinkCatalog.channel(forAppID: "com.linear"), .linear)

        XCTAssertNotNil(ClosedAppsHandoffProvider.provider(forAppID: "Slack"))
        XCTAssertNotNil(ClosedAppsHandoffProvider.provider(forAppID: "Linear"))

        let router = ReplyRouter(handoffProviders: ClosedAppsHandoffProvider.allProviders())

        // Slack: verified thread URL -> .exactConversation / Copy & Open Chat
        let slackThread = try XCTUnwrap(URL(string: "https://notifdex.slack.com/archives/C01234567/p1766900000123456"))
        let slackExact = router.resolve(appID: "Slack", threadWebURL: slackThread)
        XCTAssertEqual(slackExact.handoffTarget?.destinationURL, slackThread)
        XCTAssertEqual(slackExact.handoffTarget?.fallbackURL?.absoluteString, "https://app.slack.com/")
        XCTAssertEqual(slackExact.handoffTarget?.precision, .exactConversation)
        XCTAssertEqual(slackExact.ctaTier, .copyAndOpenChat)
        XCTAssertEqual(slackExact.primaryActionLabel, "Copy & Open Chat")

        // Slack: display-name only -> app inbox (https://app.slack.com/) / Copy draft + Open Slack
        let slackFallback = router.resolve(appID: "Slack")
        XCTAssertEqual(slackFallback.handoffTarget?.destinationURL.absoluteString, "https://app.slack.com/")
        XCTAssertEqual(slackFallback.handoffTarget?.precision, .appInbox)
        XCTAssertEqual(slackFallback.ctaTier, .copyDraft)
        XCTAssertEqual(slackFallback.primaryActionLabel, "Copy draft")
        XCTAssertEqual(slackFallback.secondaryOpenLabel, "Open Slack")
        XCTAssertEqual(slackFallback.secondaryOpenURL?.absoluteString, "https://app.slack.com/")

        // Linear: verified issue URL -> .exactConversation / Copy & Open Chat
        let linearIssue = try XCTUnwrap(URL(string: "https://linear.app/notifdex/issue/NDX-455/for-you-routing"))
        let linearExact = router.resolve(appID: "Linear", threadWebURL: linearIssue)
        XCTAssertEqual(linearExact.handoffTarget?.destinationURL, linearIssue)
        XCTAssertEqual(linearExact.handoffTarget?.fallbackURL?.absoluteString, "https://linear.app/")
        XCTAssertEqual(linearExact.handoffTarget?.precision, .exactConversation)
        XCTAssertEqual(linearExact.ctaTier, .copyAndOpenChat)
        XCTAssertEqual(linearExact.primaryActionLabel, "Copy & Open Chat")

        // Linear: display-name only -> app inbox (https://linear.app/) / Copy draft + Open Linear
        let linearFallback = router.resolve(appID: "Linear")
        XCTAssertEqual(linearFallback.handoffTarget?.destinationURL.absoluteString, "https://linear.app/")
        XCTAssertEqual(linearFallback.handoffTarget?.precision, .appInbox)
        XCTAssertEqual(linearFallback.ctaTier, .copyDraft)
        XCTAssertEqual(linearFallback.primaryActionLabel, "Copy draft")
        XCTAssertEqual(linearFallback.secondaryOpenLabel, "Open Linear")
        XCTAssertEqual(linearFallback.secondaryOpenURL?.absoluteString, "https://linear.app/")
    }

    // MARK: - 4. Complete 10-App Matrix Verification & 3-Tier CTAs

    func testAllTenAppsVerifiedVsDisplayNameOnlyAndThreeTierCTAs() throws {
        let tokenStore = InMemoryTokenStore(initialTokens: ["acct-gh-1": "gho_test_token"])
        let ghConnector = GitHubReplyConnector(tokenStore: tokenStore)
        var handoffProviders = ClosedAppsHandoffProvider.allProviders()
        handoffProviders[ghConnector.providerID] = ghConnector
        let router = ReplyRouter(nativeProviders: [ghConnector.providerID: ghConnector], handoffProviders: handoffProviders)

        // 1. GitHub: Tier 1 direct API vs Tier 2 read-only thread vs Tier 3 handle/display-only
        let ghWriteAccount = ConnectorAccount(
            accountID: "acct-gh-1",
            providerID: "github",
            accountHandle: "github:octocat",
            enabledCapabilities: [.historyRead, .nativeReply]
        )
        let ghReadAccount = ConnectorAccount(
            accountID: "acct-gh-ro",
            providerID: "github",
            accountHandle: "github:octocat",
            enabledCapabilities: [.historyRead]
        )
        let ghWriteConv = ArchiveConversation(
            conversationID: "acct-gh-1::github:notifdex/notifdex#455",
            accountID: "acct-gh-1",
            appID: "GitHub",
            providerThreadID: "github:notifdex/notifdex#455",
            subject: "For You Phase 1",
            lastMessageAt: fixedNow
        )
        let ghDirect = router.resolve(appID: "GitHub", conversation: ghWriteConv, connectedAccounts: [ghWriteAccount])
        XCTAssertEqual(ghDirect.ctaTier, .directAPI)
        XCTAssertEqual(ghDirect.primaryActionLabel, "Send reply")
        XCTAssertEqual(ghDirect.secondaryOpenLabel, "Open GitHub")
        XCTAssertEqual(ghDirect.secondaryOpenURL?.absoluteString, "https://github.com/notifdex/notifdex/issues/455")
        XCTAssertEqual(ghDirect.handoffTarget?.precision, .exactConversation)

        let ghReadConv = ArchiveConversation(
            conversationID: "acct-gh-ro::github:notifdex/notifdex#455",
            accountID: "acct-gh-ro",
            appID: "GitHub",
            providerThreadID: "github:notifdex/notifdex#455",
            subject: "For You Phase 1",
            lastMessageAt: fixedNow
        )
        let ghReadOnly = router.resolve(appID: "GitHub", conversation: ghReadConv, connectedAccounts: [ghReadAccount])
        XCTAssertEqual(ghReadOnly.ctaTier, .copyAndOpenChat)
        XCTAssertEqual(ghReadOnly.primaryActionLabel, "Copy & Open Chat")
        XCTAssertEqual(ghReadOnly.handoffTarget?.precision, .exactConversation)

        let ghHandleOnly = router.resolve(
            appID: "GitHub",
            personHandles: [ContactChannelHandle(platform: "GitHub", identifier: "octocat")]
        )
        XCTAssertEqual(ghHandleOnly.handoffTarget?.precision, .appInbox)
        XCTAssertEqual(ghHandleOnly.ctaTier, .copyDraft)
        XCTAssertEqual(ghHandleOnly.primaryActionLabel, "Copy draft")
        XCTAssertEqual(ghHandleOnly.secondaryOpenLabel, "Open GitHub")

        // 2. Messages: verified phone -> .exactConversation / Copy & Open Chat
        let msgVerified = router.resolve(
            appID: "Messages",
            personHandles: [ContactChannelHandle(platform: "Messages", identifier: "+1 415-555-0199")]
        )
        XCTAssertEqual(msgVerified.handoffTarget?.destinationURL.absoluteString, "sms:+14155550199")
        XCTAssertEqual(msgVerified.handoffTarget?.precision, .exactConversation)
        XCTAssertEqual(msgVerified.ctaTier, .copyAndOpenChat)
        XCTAssertEqual(msgVerified.primaryActionLabel, "Copy & Open Chat")

        // 3. WhatsApp: verified phone vs display-name only
        let waVerified = router.resolve(
            appID: "WhatsApp",
            personHandles: [ContactChannelHandle(platform: "WhatsApp", identifier: "+1 415-555-0199")]
        )
        XCTAssertEqual(waVerified.handoffTarget?.destinationURL.absoluteString, "whatsapp://send?phone=14155550199")
        XCTAssertEqual(waVerified.handoffTarget?.precision, .exactConversation)
        XCTAssertEqual(waVerified.ctaTier, .copyAndOpenChat)
        XCTAssertEqual(waVerified.primaryActionLabel, "Copy & Open Chat")

        let waDisplayOnly = router.resolve(appID: "WhatsApp")
        XCTAssertEqual(waDisplayOnly.handoffTarget?.destinationURL.absoluteString, "whatsapp://")
        XCTAssertEqual(waDisplayOnly.handoffTarget?.precision, .appInbox)
        XCTAssertEqual(waDisplayOnly.ctaTier, .copyDraft)
        XCTAssertEqual(waDisplayOnly.primaryActionLabel, "Copy draft")
        XCTAssertEqual(waDisplayOnly.secondaryOpenLabel, "Open WhatsApp")

        // 4. Mail: verified email -> .addressedCompose / Copy & Open Mail
        let mailVerified = router.resolve(
            appID: "Mail",
            personHandles: [ContactChannelHandle(platform: "Email", identifier: "maya@example.com")]
        )
        XCTAssertEqual(mailVerified.handoffTarget?.destinationURL.absoluteString, "mailto:maya@example.com")
        XCTAssertEqual(mailVerified.handoffTarget?.precision, .addressedCompose)
        XCTAssertEqual(mailVerified.ctaTier, .copyAndOpenChat)
        XCTAssertEqual(mailVerified.primaryActionLabel, "Copy & Open Mail")

        // 5. LinkedIn: verified thread URL vs handle-only profile vs display-name only
        let liThread = try XCTUnwrap(URL(string: "https://www.linkedin.com/messaging/thread/2-abc123/"))
        let liExact = router.resolve(
            appID: "LinkedIn",
            personHandles: [ContactChannelHandle(platform: "LinkedIn", identifier: "maya-lin")],
            threadWebURL: liThread
        )
        XCTAssertEqual(liExact.handoffTarget?.destinationURL, liThread)
        XCTAssertEqual(liExact.handoffTarget?.precision, .exactConversation)
        XCTAssertEqual(liExact.ctaTier, .copyAndOpenChat)
        XCTAssertEqual(liExact.primaryActionLabel, "Copy & Open Chat")

        let liHandleOnly = router.resolve(
            appID: "LinkedIn",
            personHandles: [ContactChannelHandle(platform: "LinkedIn", identifier: "maya-lin")]
        )
        XCTAssertEqual(liHandleOnly.handoffTarget?.destinationURL.absoluteString, "https://www.linkedin.com/in/maya-lin")
        XCTAssertEqual(liHandleOnly.handoffTarget?.precision, .appInbox)
        XCTAssertEqual(liHandleOnly.ctaTier, .copyDraft)
        XCTAssertEqual(liHandleOnly.primaryActionLabel, "Copy draft")
        XCTAssertEqual(liHandleOnly.secondaryOpenLabel, "Open LinkedIn")

        // 6. WeChat: always .appInbox -> Copy draft + Open WeChat
        let weChatPlan = router.resolve(
            appID: "WeChat",
            personHandles: [ContactChannelHandle(platform: "WeChat", identifier: "wx_maya")]
        )
        XCTAssertEqual(weChatPlan.handoffTarget?.destinationURL.absoluteString, "weixin://")
        XCTAssertEqual(weChatPlan.handoffTarget?.precision, .appInbox)
        XCTAssertEqual(weChatPlan.ctaTier, .copyDraft)
        XCTAssertEqual(weChatPlan.primaryActionLabel, "Copy draft")
        XCTAssertEqual(weChatPlan.secondaryOpenLabel, "Open WeChat")
    }

    // MARK: - 5. Router Conversation + ThreadWebURL Forwarding & Zero Draft Text Invariant

    func testRouterForwardsThreadWebURLAndNeverEmbedsDraftTextInAnyURL() throws {
        let secretDraft = "PRIVATE_DRAFT_TOKEN_XYZ_987654"
        let router = ReplyRouter(handoffProviders: ClosedAppsHandoffProvider.allProviders())

        // Verify ReplyRouter forwards threadWebURL even when conversation + ClosedAppsHandoffProvider are present
        let igConv = ArchiveConversation(
            conversationID: "local::ig::1",
            accountID: "local::handoff::instagram",
            appID: "Instagram",
            providerThreadID: "instagram:@maya_photos",
            subject: "Maya",
            lastMessageAt: fixedNow
        )
        let igThreadURL = try XCTUnwrap(URL(string: "https://www.instagram.com/direct/t/999888777/"))
        let igPlan = router.resolve(appID: "Instagram", conversation: igConv, threadWebURL: igThreadURL)
        XCTAssertEqual(igPlan.handoffTarget?.destinationURL, igThreadURL)
        XCTAssertEqual(igPlan.handoffTarget?.precision, .exactConversation)
        XCTAssertEqual(igPlan.ctaTier, .copyAndOpenChat)

        // Verify zero draft text in URLs across all 10 apps
        let tenApps: [(appID: String, threadID: String, webURL: URL?)] = [
            ("GitHub", "github:notifdex/notifdex#455", URL(string: "https://github.com/notifdex/notifdex/issues/455")),
            ("Linear", "handoff::linear::1", URL(string: "https://linear.app/notifdex/issue/NDX-1")),
            ("Messages", "sms:+14155550199", nil),
            ("WhatsApp", "whatsapp:+14155550199", nil),
            ("Mail", "mailto:maya@example.com", nil),
            ("Instagram", "instagram:@maya", URL(string: "https://www.instagram.com/direct/t/123/")),
            ("LinkedIn", "linkedin:maya", URL(string: "https://www.linkedin.com/messaging/thread/123/")),
            ("X", "x:@maya", URL(string: "https://x.com/maya/status/123")),
            ("Slack", "handoff::slack::1", URL(string: "https://notifdex.slack.com/archives/C1/p123")),
            ("WeChat", "wechat:maya_wx", nil)
        ]

        let ghConnector = GitHubReplyConnector(tokenStore: InMemoryTokenStore())

        for entry in tenApps {
            let conv = ArchiveConversation(
                conversationID: "conv::\(entry.appID)",
                accountID: "acct::\(entry.appID)",
                appID: entry.appID,
                providerThreadID: entry.threadID,
                subject: "Test",
                lastMessageAt: fixedNow
            )

            let target: HandoffReplyTarget?
            if entry.appID == "GitHub" {
                target = ghConnector.draftHandoffTarget(conversation: conv, draftText: secretDraft)
            } else {
                let provider = try XCTUnwrap(ClosedAppsHandoffProvider.provider(forAppID: entry.appID))
                target = provider.draftHandoffTarget(
                    conversation: conv,
                    handles: [],
                    threadWebURL: entry.webURL,
                    draftText: secretDraft
                )
            }

            let unwrapped = try XCTUnwrap(target, "Expected target for \(entry.appID)")
            let urls = [unwrapped.destinationURL, unwrapped.fallbackURL].compactMap { $0 }
            for url in urls {
                let raw = url.absoluteString
                XCTAssertFalse(raw.contains(secretDraft), "Draft text leaked in \(entry.appID) URL: \(raw)")
                XCTAssertFalse(raw.lowercased().contains("body="), "body= param leaked in \(entry.appID) URL: \(raw)")
                XCTAssertFalse(raw.lowercased().contains("text="), "text= param leaked in \(entry.appID) URL: \(raw)")
                XCTAssertNotEqual(raw.lowercased(), "sms:", "Bare sms: emitted for \(entry.appID)")
                XCTAssertNotEqual(raw.lowercased(), "mailto:", "Bare mailto: emitted for \(entry.appID)")
            }
        }
    }
}
