import XCTest
import Foundation
@testable import NotifdexArchive

final class ArchiveReconcilerTests: XCTestCase {
    private let baseTime = Date(timeIntervalSince1970: 1_766_700_000)

    private func makeSeededStore() throws -> ArchiveStore {
        let store = try ArchiveStore.inMemory()
        try store.upsertAccount(ConnectorAccount(
            accountID: "acct-gh-1",
            providerID: "github",
            accountHandle: "github:octocat",
            enabledCapabilities: [.historyRead, .threadHydration]
        ))

        let conv1 = ArchiveConversation(
            conversationID: "acct-gh-1::github:notifdex/notifdex#434",
            accountID: "acct-gh-1",
            appID: "GitHub",
            providerThreadID: "github:notifdex/notifdex#434",
            subject: "Read-only GitHub connector and archive reconciler",
            lastMessageAt: baseTime.addingTimeInterval(120),
            isGroup: true
        )
        let conv2 = ArchiveConversation(
            conversationID: "acct-gh-1::github:notifdex/notifdex#500",
            accountID: "acct-gh-1",
            appID: "GitHub",
            providerThreadID: "github:notifdex/notifdex#500",
            subject: "CloudKit quota audit",
            lastMessageAt: baseTime.addingTimeInterval(60),
            isGroup: false
        )

        let messages: [ArchiveMessage] = [
            ArchiveMessage(
                messageID: "acct-gh-1::github:notifdex/notifdex#434::issue:1001",
                conversationID: conv1.conversationID,
                providerMessageID: "issue:1001",
                sourceTier: .officialAPI,
                direction: .inbound,
                senderHandle: "github:alice",
                bodyPlain: "Please implement the bounded 30-day GitHub sync and offline reconciler.",
                sentAt: baseTime
            ),
            ArchiveMessage(
                messageID: "acct-gh-1::github:notifdex/notifdex#434::comment:2002",
                conversationID: conv1.conversationID,
                providerMessageID: "comment:2002",
                sourceTier: .officialAPI,
                direction: .inbound,
                senderHandle: "github:bob",
                bodyPlain: "Make sure 304 Not Modified preserves the existing cursor token without deleting cache.",
                sentAt: baseTime.addingTimeInterval(120)
            ),
            ArchiveMessage(
                messageID: "acct-gh-1::github:notifdex/notifdex#434::review_comment:3003",
                conversationID: conv1.conversationID,
                providerMessageID: "review_comment:3003",
                sourceTier: .officialAPI,
                direction: .outbound,
                senderHandle: "github:octocat",
                bodyPlain: "Confirmed GET-only invariant across all GitHub API client methods.",
                sentAt: baseTime.addingTimeInterval(240)
            ),
            ArchiveMessage(
                messageID: "acct-gh-1::github:notifdex/notifdex#500::issue:5001",
                conversationID: conv2.conversationID,
                providerMessageID: "issue:5001",
                sourceTier: .officialAPI,
                direction: .inbound,
                senderHandle: "github:carol",
                bodyPlain: "Archive SQLite stays strictly local and never uploads to CloudKit.",
                sentAt: baseTime.addingTimeInterval(60)
            )
        ]

        let participants: [ArchiveParticipant] = [
            ArchiveParticipant(conversationID: conv1.conversationID, normalizedHandle: "github:alice", displayName: "Alice Smith"),
            ArchiveParticipant(conversationID: conv1.conversationID, normalizedHandle: "github:bob", displayName: "Bob Jones"),
            ArchiveParticipant(conversationID: conv1.conversationID, normalizedHandle: "github:octocat", displayName: "The Octocat"),
            ArchiveParticipant(conversationID: conv2.conversationID, normalizedHandle: "github:carol", displayName: "Carol White")
        ]

        try store.applySyncBatch(
            accountID: "acct-gh-1",
            conversations: [conv1, conv2],
            messages: messages,
            participants: participants,
            syncedAt: baseTime.addingTimeInterval(300)
        )
        return store
    }

    // MARK: - 1. Exact Provider Message ID & GitHub URL Fragment Matching

    func testExactProviderMessageIDAndURLFragmentMatching() throws {
        let store = try makeSeededStore()
        defer { store.close() }
        let reconciler = ArchiveReconciler(store: store)

        // Explicit providerMessageID match
        let obsByMessageID = ArchiveObservationDescriptor(
            observationID: 101,
            appID: "github",
            title: "GitHub",
            bodyPreview: "Unrelated truncated text",
            observedAt: baseTime.addingTimeInterval(7200), // even outside heuristic window, exact ID wins
            providerMessageID: "comment:2002"
        )
        let link1 = try XCTUnwrap(try reconciler.reconcile(obsByMessageID))
        XCTAssertEqual(link1.archiveMessageID, "acct-gh-1::github:notifdex/notifdex#434::comment:2002")
        XCTAssertEqual(link1.matchMethod, .providerMessageID)
        XCTAssertEqual(link1.confidence, .exact)

        // GitHub URL with #issuecomment-2002 fragment
        let obsByCommentURL = ArchiveObservationDescriptor(
            observationID: 102,
            appID: "GitHub",
            title: "Comment notification",
            bodyPreview: "",
            observedAt: baseTime.addingTimeInterval(500),
            sourceURL: URL(string: "https://github.com/notifdex/notifdex/issues/434#issuecomment-2002")
        )
        let link2 = try XCTUnwrap(try reconciler.reconcile(obsByCommentURL))
        XCTAssertEqual(link2.archiveMessageID, "acct-gh-1::github:notifdex/notifdex#434::comment:2002")
        XCTAssertEqual(link2.matchMethod, .providerMessageID)
        XCTAssertEqual(link2.confidence, .exact)

        // GitHub PR URL with #discussion_r3003 review comment fragment
        let obsByReviewURL = ArchiveObservationDescriptor(
            observationID: 103,
            appID: "GitHub",
            title: "PR review comment",
            bodyPreview: "",
            observedAt: baseTime.addingTimeInterval(500),
            sourceURL: URL(string: "https://github.com/notifdex/notifdex/pull/434#discussion_r3003")
        )
        let link3 = try XCTUnwrap(try reconciler.reconcile(obsByReviewURL))
        XCTAssertEqual(link3.archiveMessageID, "acct-gh-1::github:notifdex/notifdex#434::review_comment:3003")
        XCTAssertEqual(link3.matchMethod, .providerMessageID)
        XCTAssertEqual(link3.confidence, .exact)
    }

    // MARK: - 2. Exact Provider Thread ID & GitHub Issue/PR URL Matching

    func testExactProviderThreadIDAndGitHubThreadURLMatching() throws {
        let store = try makeSeededStore()
        defer { store.close() }
        let reconciler = ArchiveReconciler(store: store)

        // Match via GitHub PR URL without comment fragment -> selects closest matching comment in thread
        let obsByThreadURL = ArchiveObservationDescriptor(
            observationID: 201,
            appID: "GitHub",
            senderHandle: "@bob",
            title: "notifdex/notifdex#434",
            bodyPreview: "Make sure 304 Not Modified preserves the existing cursor...",
            observedAt: baseTime.addingTimeInterval(130),
            sourceURL: URL(string: "https://github.com/notifdex/notifdex/pull/434")
        )
        let link = try XCTUnwrap(try reconciler.reconcile(obsByThreadURL))
        XCTAssertEqual(link.conversationID, "acct-gh-1::github:notifdex/notifdex#434")
        XCTAssertEqual(link.archiveMessageID, "acct-gh-1::github:notifdex/notifdex#434::comment:2002")
        XCTAssertEqual(link.matchMethod, .providerThreadID)
        XCTAssertEqual(link.confidence.tier, .high)

        // Match via explicit providerThreadID
        let obsByThreadID = ArchiveObservationDescriptor(
            observationID: 202,
            appID: "github",
            title: "CloudKit quota audit",
            bodyPreview: "",
            observedAt: baseTime.addingTimeInterval(65),
            providerThreadID: "notifdex/notifdex#500"
        )
        let link2 = try XCTUnwrap(try reconciler.reconcile(obsByThreadID))
        XCTAssertEqual(link2.conversationID, "acct-gh-1::github:notifdex/notifdex#500")
        XCTAssertEqual(link2.archiveMessageID, "acct-gh-1::github:notifdex/notifdex#500::issue:5001")
        XCTAssertEqual(link2.matchMethod, .providerThreadID)
        XCTAssertGreaterThanOrEqual(link2.confidence.score, 0.90)
    }

    // MARK: - 3. Heuristic Matching (±5 min Window, Case-Insensitive AppID, Sender/Subject/Snippet)

    func testHeuristicMatchingWithin5MinuteWindow() throws {
        let store = try makeSeededStore()
        defer { store.close() }
        let reconciler = ArchiveReconciler(store: store)

        // A. Sender handle + preview snippet overlap (.senderAndSnippet)
        let obsSenderSnippet = ArchiveObservationDescriptor(
            observationID: 301,
            appID: "github", // lowercase matches "GitHub"
            senderHandle: "@bob",
            title: "New GitHub comment",
            bodyPreview: "Make sure 304 Not Modified preserves the existing cursor…",
            observedAt: baseTime.addingTimeInterval(160) // +40s from comment:2002
        )
        let linkA = try XCTUnwrap(try reconciler.reconcile(obsSenderSnippet))
        XCTAssertEqual(linkA.archiveMessageID, "acct-gh-1::github:notifdex/notifdex#434::comment:2002")
        XCTAssertEqual(linkA.matchMethod, .senderAndSnippet)
        XCTAssertGreaterThanOrEqual(linkA.confidence.score, 0.75)

        // B. Repo/subject + snippet overlap without sender handle (.subjectAndTimestamp)
        let obsSubjectSnippet = ArchiveObservationDescriptor(
            observationID: 302,
            appID: "GITHUB",
            title: "[notifdex/notifdex] CloudKit quota audit (#500)",
            bodyPreview: "Archive SQLite stays strictly local and never uploads",
            observedAt: baseTime.addingTimeInterval(180) // +120s from issue:5001
        )
        let linkB = try XCTUnwrap(try reconciler.reconcile(obsSubjectSnippet))
        XCTAssertEqual(linkB.archiveMessageID, "acct-gh-1::github:notifdex/notifdex#500::issue:5001")
        XCTAssertEqual(linkB.matchMethod, .subjectAndTimestamp)
        XCTAssertGreaterThanOrEqual(linkB.confidence.score, 0.70)

        // C. Normalized handle + empty preview within window (.handleAndWindow)
        let obsHandleOnly = ArchiveObservationDescriptor(
            observationID: 303,
            appID: "GitHub",
            senderHandle: "github:carol",
            title: "GitHub Notification",
            bodyPreview: "",
            observedAt: baseTime.addingTimeInterval(90) // +30s from carol's message
        )
        let linkC = try XCTUnwrap(try reconciler.reconcile(obsHandleOnly))
        XCTAssertEqual(linkC.archiveMessageID, "acct-gh-1::github:notifdex/notifdex#500::issue:5001")
        XCTAssertEqual(linkC.matchMethod, .handleAndWindow)
        XCTAssertGreaterThanOrEqual(linkC.confidence.score, 0.64)
    }

    func testCombinedTitlePreservesSubtitleWhenBodyIsNonEmpty() throws {
        // Verify helper formatting edge cases
        XCTAssertEqual(
            ArchiveObservationDescriptor.combinedTitle(title: "  monalisa  ", subtitle: "  CloudKit quota audit  "),
            "monalisa — CloudKit quota audit"
        )
        XCTAssertEqual(
            ArchiveObservationDescriptor.combinedTitle(title: "CloudKit quota audit", subtitle: "cloudkit quota audit"),
            "CloudKit quota audit"
        )
        XCTAssertEqual(
            ArchiveObservationDescriptor.combinedTitle(title: "monalisa", subtitle: "   "),
            "monalisa"
        )
        XCTAssertEqual(
            ArchiveObservationDescriptor.combinedTitle(title: "  ", subtitle: "notifdex/notifdex#500"),
            "notifdex/notifdex#500"
        )
        XCTAssertEqual(
            ArchiveObservationDescriptor.combinedTitle(title: " ", subtitle: ""),
            ""
        )

        let store = try makeSeededStore()
        defer { store.close() }
        let reconciler = ArchiveReconciler(store: store)

        // 1. Generic title + repo/subject in subtitle + non-empty body snippet -> reconciles cleanly
        let obsGenericTitleWithSubtitle = ArchiveObservationDescriptor(
            observationID: 351,
            appID: "GitHub",
            senderDisplayName: "GitHub Notifications",
            senderHandle: nil,
            title: ArchiveObservationDescriptor.combinedTitle(
                title: "GitHub Notifications",
                subtitle: "[notifdex/notifdex] CloudKit quota audit (#500)"
            ),
            bodyPreview: "Archive SQLite stays strictly local and never uploads",
            observedAt: baseTime.addingTimeInterval(90)
        )
        let link1 = try XCTUnwrap(try reconciler.reconcile(obsGenericTitleWithSubtitle))
        XCTAssertEqual(link1.conversationID, "acct-gh-1::github:notifdex/notifdex#500")
        XCTAssertEqual(link1.archiveMessageID, "acct-gh-1::github:notifdex/notifdex#500::issue:5001")
        XCTAssertEqual(link1.matchMethod, .subjectAndTimestamp)
        XCTAssertEqual(try store.links(observationID: 351).count, 1)

        // 2. Sender display name in title + truncated subject in subtitle + non-overlapping non-empty body
        let obsTruncatedSubtitle = ArchiveObservationDescriptor(
            observationID: 352,
            appID: "GitHub",
            senderDisplayName: "Alice Smith",
            senderHandle: nil,
            title: ArchiveObservationDescriptor.combinedTitle(
                title: "Alice Smith",
                subtitle: "Read-only GitHub connector"
            ),
            bodyPreview: "Mentioned you on an issue in notifdex/notifdex",
            observedAt: baseTime.addingTimeInterval(30)
        )
        let link2 = try XCTUnwrap(try reconciler.reconcile(obsTruncatedSubtitle))
        XCTAssertEqual(link2.conversationID, "acct-gh-1::github:notifdex/notifdex#434")
        XCTAssertEqual(link2.archiveMessageID, "acct-gh-1::github:notifdex/notifdex#434::issue:1001")
        XCTAssertEqual(link2.matchMethod, .subjectAndTimestamp)
        XCTAssertEqual(try store.links(observationID: 352).count, 1)

        // Contrast: without preserving subtitle, the same non-empty body observation would not match.
        let obsDroppedSubtitle = ArchiveObservationDescriptor(
            observationID: 353,
            appID: "GitHub",
            senderDisplayName: "Alice Smith",
            senderHandle: nil,
            title: "Alice Smith",
            bodyPreview: "Mentioned you on an issue in notifdex/notifdex",
            observedAt: baseTime.addingTimeInterval(30)
        )
        XCTAssertNil(try reconciler.reconcile(obsDroppedSubtitle))
    }

    // MARK: - 4. Idempotency & Non-Destructive Invariant

    func testReconcileIsIdempotentAndLeavesArchiveMessagesUnchanged() throws {
        let store = try makeSeededStore()
        defer { store.close() }
        let reconciler = ArchiveReconciler(store: store)

        let obs = ArchiveObservationDescriptor(
            observationID: 401,
            appID: "GitHub",
            senderHandle: "github:alice",
            title: "Read-only GitHub connector and archive reconciler",
            bodyPreview: "Please implement the bounded 30-day GitHub sync",
            observedAt: baseTime.addingTimeInterval(20)
        )

        let beforeMessages = try store.messages(conversationID: "acct-gh-1::github:notifdex/notifdex#434", limit: 20)
        let firstLink = try XCTUnwrap(try reconciler.reconcile(obs))
        let secondLink = try XCTUnwrap(try reconciler.reconcile(obs))

        XCTAssertEqual(firstLink, secondLink)
        let storedLinks = try store.links(observationID: 401)
        XCTAssertEqual(storedLinks.count, 1)
        XCTAssertEqual(storedLinks.first, firstLink)

        let afterMessages = try store.messages(conversationID: "acct-gh-1::github:notifdex/notifdex#434", limit: 20)
        XCTAssertEqual(beforeMessages, afterMessages)

        // Verify thread(forObservationID:) resolves cleanly via the persisted link
        let resolvedThread = try XCTUnwrap(try store.thread(forObservationID: 401, maxMessages: 20))
        XCTAssertEqual(resolvedThread.matchedLink, firstLink)
        XCTAssertEqual(resolvedThread.messages.count, 3)
    }

    // MARK: - 5. Negative Cases: Out-of-Window, Wrong App, and Ambiguous Candidates

    func testRejectsOutOfWindowWrongAppAndAmbiguousCandidates() throws {
        let store = try makeSeededStore()
        defer { store.close() }
        let reconciler = ArchiveReconciler(store: store)

        // A. Out of ±5 min window (301s after message) -> rejected
        let outOfWindow = ArchiveObservationDescriptor(
            observationID: 501,
            appID: "GitHub",
            senderHandle: "github:carol",
            title: "CloudKit quota audit",
            bodyPreview: "Archive SQLite stays strictly local and never uploads to CloudKit.",
            observedAt: baseTime.addingTimeInterval(60 + 301)
        )
        XCTAssertNil(try reconciler.reconcile(outOfWindow))
        XCTAssertTrue(try store.links(observationID: 501).isEmpty)

        // B. Wrong appID -> rejected
        let wrongApp = ArchiveObservationDescriptor(
            observationID: 502,
            appID: "Slack",
            senderHandle: "github:carol",
            title: "CloudKit quota audit",
            bodyPreview: "Archive SQLite stays strictly local and never uploads to CloudKit.",
            observedAt: baseTime.addingTimeInterval(65)
        )
        XCTAssertNil(try reconciler.reconcile(wrongApp))
        XCTAssertTrue(try store.links(observationID: 502).isEmpty)

        // C. Ambiguous tie between two identical candidates at the same timestamp -> rejected cleanly
        let convA = ArchiveConversation(
            conversationID: "acct-gh-1::github:org/repo-a#1",
            accountID: "acct-gh-1",
            appID: "GitHub",
            providerThreadID: "github:org/repo-a#1",
            subject: "Deploy pipeline check",
            lastMessageAt: baseTime.addingTimeInterval(1000)
        )
        let convB = ArchiveConversation(
            conversationID: "acct-gh-1::github:org/repo-b#1",
            accountID: "acct-gh-1",
            appID: "GitHub",
            providerThreadID: "github:org/repo-b#1",
            subject: "Deploy pipeline check",
            lastMessageAt: baseTime.addingTimeInterval(1000)
        )
        try store.applySyncBatch(
            accountID: "acct-gh-1",
            conversations: [convA, convB],
            messages: [
                ArchiveMessage(
                    messageID: "ambig-msg-a",
                    conversationID: convA.conversationID,
                    providerMessageID: "comment:9001",
                    sourceTier: .officialAPI,
                    direction: .inbound,
                    senderHandle: "github:deploybot",
                    bodyPlain: "Build succeeded and artifacts are ready for review.",
                    sentAt: baseTime.addingTimeInterval(1000)
                ),
                ArchiveMessage(
                    messageID: "ambig-msg-b",
                    conversationID: convB.conversationID,
                    providerMessageID: "comment:9002",
                    sourceTier: .officialAPI,
                    direction: .inbound,
                    senderHandle: "github:deploybot",
                    bodyPlain: "Build succeeded and artifacts are ready for review.",
                    sentAt: baseTime.addingTimeInterval(1000)
                )
            ],
            participants: [],
            syncedAt: baseTime.addingTimeInterval(1000)
        )

        let ambiguousObs = ArchiveObservationDescriptor(
            observationID: 503,
            appID: "GitHub",
            senderHandle: "github:deploybot",
            title: "Deploy pipeline check",
            bodyPreview: "Build succeeded and artifacts are ready for review.",
            observedAt: baseTime.addingTimeInterval(1005)
        )
        let result = try reconciler.reconcileWithDetails(ambiguousObs)
        XCTAssertNil(result.link)
        XCTAssertTrue(result.wasRejectedAsAmbiguous)
        XCTAssertTrue(try store.links(observationID: 503).isEmpty)
    }

    // MARK: - 6. PersonChannels Participant Handle Descriptor Mapping

    func testParticipantHandleDescriptorMapping() {
        let participants = [
            ArchiveParticipant(conversationID: "c1", normalizedHandle: "GitHub:OctoCat", displayName: "The Octocat"),
            ArchiveParticipant(conversationID: "c2", normalizedHandle: "github:octocat", displayName: "The Octocat"),
            ArchiveParticipant(conversationID: "c1", normalizedHandle: "github:alice", displayName: ""),
            ArchiveParticipant(conversationID: "c1", normalizedHandle: "slack:u12345", displayName: "Bob Slack"),
            ArchiveParticipant(conversationID: "c1", normalizedHandle: "x:jack", displayName: "Jack")
        ]

        let single = ArchiveReconciler.handleDescriptor(for: participants[0])
        XCTAssertEqual(single.channelKind, "GitHub")
        XCTAssertEqual(single.normalizedHandle, "github:octocat")
        XCTAssertEqual(single.rawHandle, "octocat")
        XCTAssertEqual(single.displayName, "The Octocat")

        let descriptors = ArchiveReconciler.handleDescriptors(for: participants)
        XCTAssertEqual(descriptors.count, 4, "Duplicate handles must be deduplicated")
        XCTAssertEqual(
            descriptors,
            [
                ArchiveParticipantHandleDescriptor(
                    channelKind: "GitHub",
                    normalizedHandle: "github:alice",
                    rawHandle: "alice",
                    displayName: "alice"
                ),
                ArchiveParticipantHandleDescriptor(
                    channelKind: "GitHub",
                    normalizedHandle: "github:octocat",
                    rawHandle: "octocat",
                    displayName: "The Octocat"
                ),
                ArchiveParticipantHandleDescriptor(
                    channelKind: "Slack",
                    normalizedHandle: "slack:u12345",
                    rawHandle: "u12345",
                    displayName: "Bob Slack"
                ),
                ArchiveParticipantHandleDescriptor(
                    channelKind: "X",
                    normalizedHandle: "x:jack",
                    rawHandle: "jack",
                    displayName: "Jack"
                )
            ]
        )
    }
}
