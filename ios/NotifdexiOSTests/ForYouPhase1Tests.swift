import Foundation
import NotifdexArchive
import NotifdexConnectors
import NotifdexCore
import XCTest
@testable import NotifdexiOS

final class ForYouPhase1Tests: XCTestCase {

    // MARK: - Strict 4-Tab Bar & Global Utility Menu

    func testStrictFourTabBarAndDefaultTabIsForYou() {
        XCTAssertEqual(RootTabView.Tab.allCases, [.forYou, .inbox, .today, .people])
        XCTAssertEqual(RootTabView.Tab.allCases.count, 4)

        let coordinator = TabSelectionCoordinator()
        XCTAssertEqual(coordinator.selectedTab, .forYou)
    }

    func testGlobalUtilityMenuSectionsContainNotesAndSystemUtilities() {
        XCTAssertEqual(GlobalUtilityMenuLayout.primarySection, [.notes])
        XCTAssertEqual(
            GlobalUtilityMenuLayout.systemSection,
            [.captureSetup, .privacy, .storage, .settings]
        )
        XCTAssertTrue(
            GlobalUtilityMenuLayout.isCaptureSetupIncomplete(
                capturedCount: 0,
                isSyncPaired: false,
                inboxItemCount: 0,
                isScreenshotDemo: false
            )
        )
        XCTAssertFalse(
            GlobalUtilityMenuLayout.isCaptureSetupIncomplete(
                capturedCount: 3,
                isSyncPaired: false,
                inboxItemCount: 0,
                isScreenshotDemo: false
            )
        )
        XCTAssertFalse(
            GlobalUtilityMenuLayout.isCaptureSetupIncomplete(
                capturedCount: 0,
                isSyncPaired: true,
                inboxItemCount: 0,
                isScreenshotDemo: false
            )
        )
        XCTAssertFalse(
            GlobalUtilityMenuLayout.isCaptureSetupIncomplete(
                capturedCount: 0,
                isSyncPaired: false,
                inboxItemCount: 0,
                isScreenshotDemo: true
            )
        )
    }

    func testTodayOverflowMenuGatesFollowUpActionsToFollowUpsSegment() {
        XCTAssertTrue(TodayScreen.showsFollowUpMenuActions(for: .followUps))
        XCTAssertFalse(TodayScreen.showsFollowUpMenuActions(for: .calendar))
    }

    // MARK: - For You Queue Filtering & Ranking

    func testForYouQueuePartitionsActionableVsQuietAndRanksPriority() {
        let now = Date().timeIntervalSince1970
        let directMessage = makeHybridItem(
            id: 1,
            app: "Messages",
            title: "Alex Rivera",
            body: "Are we still on for coffee tomorrow?",
            capturedAt: now - 300
        )
        let flaggedPersonMessage = makeHybridItem(
            id: 2,
            app: "WhatsApp",
            title: "Maya Lin",
            body: "Can you review the deck before 3pm?",
            capturedAt: now - 600,
            isFlagged: true,
            personID: "person-maya",
            personName: "Maya Lin"
        )
        let readMessage = makeHybridItem(
            id: 3,
            app: "Messages",
            title: "Sam Chen",
            body: "Sounds good!",
            capturedAt: now - 100,
            isRead: true
        )
        let otpCode = makeHybridItem(
            id: 4,
            app: "Messages",
            title: "Bank Alert",
            body: "Your verification code is 482910.",
            capturedAt: now - 50
        )
        let calendarAlert = makeHybridItem(
            id: 5,
            app: "Calendar",
            title: "Design Sync",
            body: "Starts in 10 minutes",
            capturedAt: now - 20
        )
        let hiddenAlert = makeHybridItem(
            id: 6,
            app: "Slack",
            title: "Chris",
            body: "Ping",
            capturedAt: now - 10,
            hidden: true
        )

        let partition = ForYouQueueEngine.partition([
            directMessage,
            flaggedPersonMessage,
            readMessage,
            otpCode,
            calendarAlert,
            hiddenAlert
        ])

        XCTAssertEqual(partition.waitingItems.map(\.id), [2, 1])
        XCTAssertEqual(partition.waitingCount, 2)
        XCTAssertEqual(partition.quietItems.map(\.id), [3, 4, 5, 6])
        XCTAssertEqual(partition.quietCount, 4)
    }

    // MARK: - Honest 3-Tier CTAs

    func testThreeTierCTAResolutionMatchesReplyRoutePlan() {
        // Tier 1: Direct API
        let directTarget = HandoffReplyTarget(
            providerID: "github",
            destinationURL: URL(string: "https://github.com/owner/repo/issues/42")!,
            fallbackURL: nil,
            displayLabel: "Open in GitHub",
            precision: .exactConversation
        )
        let directPlan = ReplyRoutePlan(
            mode: .nativeAPI(providerID: "github", accountID: "acct-1", providerThreadID: "owner/repo#42"),
            handoffTarget: directTarget,
            quickActions: [],
            canReplyNatively: true,
            displayActionTitle: "Send reply"
        )
        let directCTA = ForYouCardCTAState.resolve(from: directPlan)
        XCTAssertEqual(directCTA.tier, .directAPI)
        XCTAssertEqual(directCTA.primaryLabel, "Send reply")
        XCTAssertEqual(directCTA.secondaryOpenLabel, "Open GitHub")
        XCTAssertEqual(directCTA.secondaryOpenURL, URL(string: "https://github.com/owner/repo/issues/42"))

        // Tier 2: Copy & Open Chat (verified exact conversation target)
        let exactChatTarget = HandoffReplyTarget(
            providerID: "messages",
            destinationURL: URL(string: "sms:+15551234567")!,
            fallbackURL: nil,
            displayLabel: "Open in Messages",
            precision: .exactConversation
        )
        let exactChatPlan = ReplyRoutePlan(
            mode: .handoffDeepLink(target: exactChatTarget),
            handoffTarget: exactChatTarget,
            quickActions: [],
            canReplyNatively: false,
            displayActionTitle: "Copy & Open Chat"
        )
        let exactChatCTA = ForYouCardCTAState.resolve(from: exactChatPlan)
        XCTAssertEqual(exactChatCTA.tier, .copyAndOpenChat)
        XCTAssertEqual(exactChatCTA.primaryLabel, "Copy & Open Chat")
        XCTAssertNil(exactChatCTA.secondaryOpenLabel)

        // Tier 3: Copy draft + quiet Open <App> (app inbox precision)
        let appInboxTarget = HandoffReplyTarget(
            providerID: "whatsapp",
            destinationURL: URL(string: "whatsapp://")!,
            fallbackURL: URL(string: "https://web.whatsapp.com/")!,
            displayLabel: "Open in WhatsApp",
            precision: .appInbox
        )
        let appInboxPlan = ReplyRoutePlan(
            mode: .handoffDeepLink(target: appInboxTarget),
            handoffTarget: appInboxTarget,
            quickActions: [],
            canReplyNatively: false,
            displayActionTitle: "Copy draft"
        )
        let appInboxCTA = ForYouCardCTAState.resolve(from: appInboxPlan)
        XCTAssertEqual(appInboxCTA.tier, .copyDraft)
        XCTAssertEqual(appInboxCTA.primaryLabel, "Copy draft")
        XCTAssertEqual(appInboxCTA.secondaryOpenLabel, "Open WhatsApp")
        XCTAssertEqual(appInboxCTA.secondaryOpenURL, URL(string: "whatsapp://"))
        XCTAssertEqual(appInboxCTA.secondaryOpenFallbackURL, URL(string: "https://web.whatsapp.com/"))

        // Tier 3: Copy draft with no secondary open URL (copyOnly / nil plan)
        let copyOnlyCTA = ForYouCardCTAState.resolve(from: nil)
        XCTAssertEqual(copyOnlyCTA.tier, .copyDraft)
        XCTAssertEqual(copyOnlyCTA.primaryLabel, "Copy draft")
        XCTAssertNil(copyOnlyCTA.secondaryOpenLabel)
        XCTAssertNil(copyOnlyCTA.secondaryOpenURL)
    }

    // MARK: - Provenance Assembly

    func testAssembleAndGenerateStyledReplyDraftsReturnsDeterministicProvenance() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-foryou-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let archiveURL = tempDir.appendingPathComponent("archive.sqlite")
        let bus = StoreChangeBus()
        let coordinator = ArchiveReplyCoordinator(
            databaseURL: archiveURL,
            changeBus: bus,
            draftEngine: ReplyDraftEngine.makeOnDeviceGroundedEngine()
        )
        defer { coordinator.closeStore() }

        let baseContext = ReplyDraftContext(
            appID: "Messages",
            conversationSubject: "Alex Rivera",
            notificationTitle: "Alex Rivera",
            notificationBody: "Can we move lunch to 1pm?",
            senderDisplayName: "Alex Rivera"
        )

        let (contextOnly, resultOnly) = try await coordinator.assembleAndGenerateStyledReplyDrafts(
            baseContext: baseContext
        )
        XCTAssertEqual(contextOnly.provenance.caption, "From alert only")
        XCTAssertFalse(resultOnly.options.isEmpty)

        try await coordinator.saveWritingStyleProfile(
            scopeKey: WritingStyleProfile.globalScopeKey,
            styleNotes: "Keep replies concise and warm."
        )

        let (contextStyled, resultStyled) = try await coordinator.assembleAndGenerateStyledReplyDrafts(
            baseContext: baseContext
        )
        XCTAssertEqual(contextStyled.provenance.caption, "From alert + your style")
        XCTAssertFalse(resultStyled.options.isEmpty)
    }

    // MARK: - Helpers

    private func makeHybridItem(
        id: Int64,
        app: String,
        title: String,
        subtitle: String = "",
        body: String,
        capturedAt: Double,
        isRead: Bool = false,
        isFlagged: Bool = false,
        hidden: Bool = false,
        done: Bool = false,
        personID: String? = nil,
        personName: String = ""
    ) -> HybridInboxItem {
        let entry = InboxEntry(
            id: id,
            app: app,
            title: title,
            subtitle: subtitle,
            body: body,
            capturedAt: capturedAt,
            saved: false,
            dueAt: nil,
            done: done,
            personID: personID,
            personName: personName,
            subject: subtitle,
            individuallyHidden: hidden,
            titleFiltered: false,
            bodyFiltered: false,
            appFiltered: false,
            customRuleFiltered: false,
            isRead: isRead,
            isFlagged: isFlagged,
            personRuleID: nil
        )
        return HybridInboxProjection.collapse([entry], provenanceByID: [:]).first!
    }
}
