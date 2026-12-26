import XCTest
import Foundation
@testable import NotifdexArchive
@testable import NotifdexConnectors

private struct StubNativeReplyConnector: NativeReplyConnector {
    let providerID: String
    let displayName: String
    let sourceTier: ArchiveSourceTier = .officialAPI
    let capabilities: Set<ConnectorCapability>

    func sendReply(_ draft: NativeReplyDraft) async throws -> NativeReplyReceipt {
        NativeReplyReceipt(providerMessageID: "stub:\(draft.clientIdempotencyKey)", sentAt: Date())
    }
}

private struct StubHandoffProvider: HandoffReplyProvider {
    let providerID: String
    let displayName: String
    let sourceTier: ArchiveSourceTier = .officialAPI
    let capabilities: Set<ConnectorCapability> = [.handoffReply]
    let supportsHandoffReply: Bool
    let targetURL: URL

    func draftHandoffTarget(conversation: ArchiveConversation, draftText: String?) -> HandoffReplyTarget? {
        HandoffReplyTarget(
            providerID: providerID,
            destinationURL: targetURL,
            fallbackURL: nil,
            supportsPrefilledDraft: false,
            requiresClipboardHandoff: true,
            displayLabel: "Custom Handoff \(displayName)"
        )
    }
}

private struct FailingDraftGenerator: ReplyDraftGenerating {
    var generatorKind: ReplyDraftGeneratorKind { .appleFoundationModels }

    func generateDrafts(context: ReplyDraftContext) async throws -> ReplyDraftResult {
        throw ConnectorError(code: .unavailableFallbackSentinel, context: "test_failure")
    }
}

private extension ConnectorErrorCode {
    static let unavailableFallbackSentinel: ConnectorErrorCode = .unknown
}

final class ReplyFoundationTests: XCTestCase {

    // MARK: - 1. DeepLinkCatalog URL Builders, Sanitization & Privacy

    func testDeepLinkCatalogBuildsSafeURLsAndRejectsInjection() {
        // Phone & FaceTime & SMS with formatting + Unicode direction mark (U+200E)
        let messyPhone = "\u{200E}+1 (415) 555-0199"
        XCTAssertEqual(DeepLinkCatalog.phoneCallURL(phoneNumber: messyPhone)?.absoluteString, "tel:+14155550199")
        XCTAssertEqual(DeepLinkCatalog.faceTimeAudioURL(destination: messyPhone)?.absoluteString, "facetime-audio:+14155550199")
        XCTAssertEqual(DeepLinkCatalog.faceTimeVideoURL(destination: messyPhone)?.absoluteString, "facetime:+14155550199")
        XCTAssertEqual(DeepLinkCatalog.messagesURL(destination: messyPhone)?.absoluteString, "sms:+14155550199")

        // Mail & FaceTime via email
        XCTAssertEqual(DeepLinkCatalog.mailURL(email: "Alice@Example.COM")?.absoluteString, "mailto:Alice@example.com")
        XCTAssertEqual(DeepLinkCatalog.faceTimeVideoURL(destination: "Alice@Example.COM")?.absoluteString, "facetime:Alice@example.com")

        // WhatsApp primary + web fallback (digits only, zero text= query parameter)
        let wa = DeepLinkCatalog.whatsAppURLs(phoneNumber: messyPhone)
        XCTAssertEqual(wa.primary.absoluteString, "whatsapp://send?phone=14155550199")
        XCTAssertEqual(wa.fallback?.absoluteString, "https://wa.me/14155550199")
        XCTAssertFalse(wa.primary.absoluteString.contains("text="))

        let waNoPhone = DeepLinkCatalog.whatsAppURLs(phoneNumber: nil)
        XCTAssertEqual(waNoPhone.primary.absoluteString, "whatsapp://")
        XCTAssertEqual(waNoPhone.fallback?.absoluteString, "https://web.whatsapp.com/")

        // Social & GitHub builders
        let li = DeepLinkCatalog.linkedInURLs(handle: "@alex-rivera")
        XCTAssertEqual(li.primary.absoluteString, "https://www.linkedin.com/in/alex-rivera")
        XCTAssertEqual(li.fallback?.absoluteString, "https://www.linkedin.com/messaging/")

        let ig = DeepLinkCatalog.instagramURLs(handle: "instagram:@alex.r")
        XCTAssertEqual(ig.primary.absoluteString, "instagram://user?username=alex.r")
        XCTAssertEqual(ig.fallback?.absoluteString, "https://www.instagram.com/alex.r/")

        let x = DeepLinkCatalog.xURLs(handle: "@octocat")
        XCTAssertEqual(x.primary.absoluteString, "twitter://user?screen_name=octocat")
        XCTAssertEqual(x.fallback?.absoluteString, "https://x.com/octocat")

        let wc = DeepLinkCatalog.weChatURLs(handle: "wx_user")
        XCTAssertEqual(wc.primary.absoluteString, "weixin://")
        XCTAssertEqual(wc.fallback?.absoluteString, "https://www.wechat.com/")

        let gh = DeepLinkCatalog.gitHubURLs(providerThreadID: "github:notifdex/notifdex#347")
        XCTAssertEqual(gh.primary.absoluteString, "https://github.com/notifdex/notifdex/issues/347")
        XCTAssertEqual(gh.fallback?.absoluteString, "https://github.com/notifications")

        // Reject query/path/header injection in phone, email, and social handles
        XCTAssertNil(DeepLinkCatalog.phoneCallURL(phoneNumber: "+14155550199?body=secret"))
        XCTAssertNil(DeepLinkCatalog.messagesURL(destination: "+14155550199&body=secret"))
        XCTAssertNil(DeepLinkCatalog.mailURL(email: "alice@example.com?subject=secret&body=leaked"))
        XCTAssertNil(DeepLinkCatalog.sanitizeHandle("../admin", providerPrefix: "github"))
        XCTAssertNil(DeepLinkCatalog.sanitizeHandle("user?text=secret", providerPrefix: "x"))
    }

    func testDeepLinkCatalogQuickActionsPrioritizationAndDeduplication() {
        let handles = [
            ContactChannelHandle(platform: "WhatsApp", identifier: "+1 415-555-0199"),
            ContactChannelHandle(platform: "Phone", identifier: "+1 415-555-0199"),
            ContactChannelHandle(platform: "Email", identifier: "alex@example.com"),
            ContactChannelHandle(platform: "GitHub", identifier: "github:alexr")
        ]

        let actions = DeepLinkCatalog.quickActions(
            forAppID: "WhatsApp",
            handles: handles
        )

        // WhatsApp matches active appID so it ranks first; call actions follow; no duplicates.
        XCTAssertEqual(actions.first?.channel, .whatsapp)
        XCTAssertEqual(actions.first?.requiresClipboardHandoff, true)
        let channels = actions.map(\.channel)
        XCTAssertTrue(channels.contains(.phone))
        XCTAssertTrue(channels.contains(.facetimeAudio))
        XCTAssertTrue(channels.contains(.facetimeVideo))
        XCTAssertTrue(channels.contains(.messages))
        XCTAssertTrue(channels.contains(.mail))
        XCTAssertTrue(channels.contains(.github))
        XCTAssertEqual(Set(actions.map(\.id)).count, actions.count)

        // Ensure zero message-body query parameters exist in any generated quick-action URL.
        for action in actions {
            let urls = [action.primaryURL, action.fallbackURL].compactMap { $0 }
            for url in urls {
                let raw = url.absoluteString.lowercased()
                XCTAssertFalse(raw.contains("body="), "URL must never embed message body: \(raw)")
                XCTAssertFalse(raw.contains("text="), "URL must never embed message text: \(raw)")
            }
        }
    }

    // MARK: - 2. ReplyRouter Capability Resolution

    func testReplyRouterResolvesNativeAPIOnlyWhenBothAccountAndConnectorSupportNativeReply() {
        let githubConnector = StubNativeReplyConnector(
            providerID: "github",
            displayName: "GitHub",
            capabilities: [.historyRead, .threadHydration, .nativeReply]
        )
        let router = ReplyRouter(nativeConnectors: [githubConnector])

        let writableAccount = ConnectorAccount(
            accountID: "acct-gh-write",
            providerID: "github",
            accountHandle: "github:octocat",
            enabledCapabilities: [.historyRead, .threadHydration, .nativeReply]
        )
        let readOnlyAccount = ConnectorAccount(
            accountID: "acct-gh-ro",
            providerID: "github",
            accountHandle: "github:octocat",
            enabledCapabilities: [.historyRead, .threadHydration]
        )

        let writableConv = ArchiveConversation(
            conversationID: "acct-gh-write::github:notifdex/notifdex#347",
            accountID: writableAccount.accountID,
            appID: "GitHub",
            providerThreadID: "github:notifdex/notifdex#347",
            subject: "Reply Router",
            lastMessageAt: Date()
        )
        let readOnlyConv = ArchiveConversation(
            conversationID: "acct-gh-ro::github:notifdex/notifdex#347",
            accountID: readOnlyAccount.accountID,
            appID: "GitHub",
            providerThreadID: "github:notifdex/notifdex#347",
            subject: "Reply Router",
            lastMessageAt: Date()
        )

        // 1. Both account and connector support nativeReply -> .nativeAPI with fallback web handoff
        let nativePlan = router.resolve(
            appID: "GitHub",
            conversation: writableConv,
            connectedAccounts: [writableAccount]
        )
        XCTAssertTrue(nativePlan.canReplyNatively)
        XCTAssertEqual(
            nativePlan.mode,
            .nativeAPI(
                providerID: "github",
                accountID: writableAccount.accountID,
                providerThreadID: "github:notifdex/notifdex#347"
            )
        )
        XCTAssertEqual(nativePlan.nativeAccount, writableAccount)
        XCTAssertEqual(nativePlan.displayActionTitle, "Reply via GitHub")
        XCTAssertEqual(
            nativePlan.handoffTarget?.destinationURL.absoluteString,
            "https://github.com/notifdex/notifdex/issues/347"
        )

        // 2. Read-only account degrades cleanly to .handoffDeepLink
        let readOnlyPlan = router.resolve(
            appID: "GitHub",
            conversation: readOnlyConv,
            connectedAccounts: [readOnlyAccount]
        )
        XCTAssertFalse(readOnlyPlan.canReplyNatively)
        if case let .handoffDeepLink(target) = readOnlyPlan.mode {
            XCTAssertEqual(target.destinationURL.absoluteString, "https://github.com/notifdex/notifdex/issues/347")
            XCTAssertTrue(target.requiresClipboardHandoff)
        } else {
            XCTFail("Expected handoffDeepLink for read-only account, got \(readOnlyPlan.mode)")
        }

        // 3. No registered native connector degrades cleanly to .handoffDeepLink even if account lists .nativeReply
        let handoffOnlyRouter = ReplyRouter()
        let noConnectorPlan = handoffOnlyRouter.resolve(
            appID: "GitHub",
            conversation: writableConv,
            connectedAccounts: [writableAccount]
        )
        XCTAssertFalse(noConnectorPlan.canReplyNatively)
        if case .handoffDeepLink = noConnectorPlan.mode {
            // Expected
        } else {
            XCTFail("Expected handoffDeepLink when native connector is unregistered")
        }
    }

    func testReplyRouterResolvesCustomHandoffAndCallActions() throws {
        let customURL = try XCTUnwrap(URL(string: "https://github.com/notifdex/notifdex/pull/438"))
        let customHandoff = StubHandoffProvider(
            providerID: "github",
            displayName: "GitHub",
            supportsHandoffReply: true,
            targetURL: customURL
        )
        let router = ReplyRouter(handoffProviders: ["github": customHandoff])

        let conv = ArchiveConversation(
            conversationID: "acct-1::github:notifdex/notifdex#438",
            accountID: "acct-1",
            appID: "GitHub",
            providerThreadID: "github:notifdex/notifdex#438",
            subject: "Phase 1 PR",
            lastMessageAt: Date()
        )
        let handoffPlan = router.resolve(appID: "GitHub", conversation: conv)
        XCTAssertFalse(handoffPlan.canReplyNatively)
        XCTAssertEqual(handoffPlan.handoffTarget?.destinationURL, customURL)
        XCTAssertEqual(handoffPlan.displayActionTitle, "Custom Handoff GitHub")

        // Phone channel with phone handle resolves to .callAction
        let handles = [ContactChannelHandle(platform: "Phone", identifier: "+1 415-555-0100")]
        let callPlan = router.resolve(
            appID: "Phone",
            personHandles: handles,
            preferredChannel: .phone
        )
        XCTAssertFalse(callPlan.canReplyNatively)
        if case let .callAction(actions) = callPlan.mode {
            XCTAssertEqual(actions.first?.channel, .phone)
            XCTAssertEqual(actions.first?.primaryURL.absoluteString, "tel:+14155550100")
        } else {
            XCTFail("Expected callAction for Phone channel, got \(callPlan.mode)")
        }

        // WhatsApp with phone handle resolves to .handoffDeepLink + exposes quick call actions
        let waPlan = router.resolve(appID: "WhatsApp", personHandles: handles)
        XCTAssertFalse(waPlan.canReplyNatively)
        if case let .handoffDeepLink(target) = waPlan.mode {
            XCTAssertEqual(target.destinationURL.absoluteString, "whatsapp://send?phone=14155550100")
            XCTAssertEqual(target.fallbackURL?.absoluteString, "https://wa.me/14155550100")
            XCTAssertTrue(target.requiresClipboardHandoff)
        } else {
            XCTFail("Expected handoffDeepLink for WhatsApp, got \(waPlan.mode)")
        }
        XCTAssertTrue(waPlan.quickActions.contains(where: { $0.channel == .phone && $0.kind == .call }))
    }

    // MARK: - 3. ReplyDraftEngine On-Device & Local Fallback

    func testLocalDeterministicDraftGeneratorRespectsStyleScopesAndContext() async throws {
        let generator = LocalDeterministicDraftGenerator()

        let questionContext = ReplyDraftContext(
            appID: "Messages",
            conversationSubject: "Friday lunch",
            notificationBody: "Are we still on for 12:30?",
            senderDisplayName: "Alex Rivera",
            globalStyleNotes: "Keep messages brief and friendly.",
            personStyleNotes: "No exclamation marks."
        )

        let result = try await generator.generateDrafts(context: questionContext)
        XCTAssertEqual(result.generatorKind, .localDeterministic)
        XCTAssertEqual(result.usedStyleScope, .personAndGlobal)
        XCTAssertEqual(result.options.count, 3)
        XCTAssertTrue(result.options.allSatisfy { $0.body.contains("Alex") })
        XCTAssertTrue(result.options.allSatisfy { !$0.body.contains("!") })
        XCTAssertEqual(result.options[1].label, "Answer / Check")

        // Formal global-only style
        let formalContext = ReplyDraftContext(
            appID: "Mail",
            conversationSubject: "Q4 Planning",
            senderDisplayName: "Dr. Patel",
            globalStyleNotes: "Formal professional tone."
        )
        let formalResult = try await generator.generateDrafts(context: formalContext)
        XCTAssertEqual(formalResult.usedStyleScope, .global)
        XCTAssertTrue(formalResult.options[0].body.contains("Hello"))
    }

    func testReplyDraftEngineFallsBackCleanlyWhenPrimaryFails() async throws {
        let engine = ReplyDraftEngine(
            primaryGenerator: FailingDraftGenerator(),
            fallbackGenerator: LocalDeterministicDraftGenerator()
        )
        let context = ReplyDraftContext(
            appID: "GitHub",
            conversationSubject: "Fix outbox retry",
            senderDisplayName: "Mona"
        )

        let result = try await engine.generateDrafts(context: context)
        XCTAssertEqual(result.generatorKind, .localDeterministic)
        XCTAssertEqual(result.usedStyleScope, .none)
        XCTAssertEqual(result.options.count, 3)
        XCTAssertTrue(result.options.allSatisfy { !$0.body.isEmpty })
    }

    func testDefaultReplyDraftEngineSmokeTestProducesNonEmptyDraftsOffline() async throws {
        let engine = ReplyDraftEngine()
        let context = ReplyDraftContext(
            appID: "GitHub",
            conversationSubject: "Archive v2 migration",
            notificationBody: "Can you double-check the v1->v2 upgrade test?",
            senderDisplayName: "Sam"
        )
        let result = try await engine.generateDrafts(context: context)
        XCTAssertFalse(result.options.isEmpty)
        XCTAssertTrue(result.options.allSatisfy { !$0.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
    }
}
