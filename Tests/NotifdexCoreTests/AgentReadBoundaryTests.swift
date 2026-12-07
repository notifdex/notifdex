import Foundation
import NotifdexCore
import XCTest

final class AgentReadBoundaryTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-agent-read-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeStore(_ name: String = "agent.db") throws -> CaptureStore {
        try CaptureStore(path: directory.appendingPathComponent(name).path)
    }

    func testHiddenAndRuleFilteredAlertsNeverLeakAcrossAnyAgentScope() throws {
        let store = try makeStore()
        let now: Double = 1_760_000_000

        let (visibleID, _, _) = try store.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "Messages", title: "Maya", subtitle: "", body: "Coffee at 10?",
            capturedAt: now - 40, origin: .iphone, channel: .macosAX
        )
        let (individuallyHiddenID, _, _) = try store.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "Messages", title: "Private OTP", subtitle: "", body: "Code 123456",
            capturedAt: now - 30, origin: .iphone, channel: .macosAX
        )
        let (titleRuleHiddenID, _, _) = try store.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "Gmail", title: "Security Alert", subtitle: "", body: "Login from new device",
            capturedAt: now - 20, origin: .iphone, channel: .macosAX
        )
        let (appRuleHiddenID, _, _) = try store.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "Slack", title: "Ops Bot", subtitle: "", body: "Deploy complete",
            capturedAt: now - 10, origin: .mac, channel: .macosAX
        )

        let personID = try store.createPerson(name: "Maya Lin", linking: visibleID)
        for id in [visibleID, individuallyHiddenID, titleRuleHiddenID, appRuleHiddenID] {
            try store.setSaved(id, saved: true)
            try store.setFlag(id, flagged: true)
            try store.schedule(id, dueAt: now + 3600)
            try store.link(id, to: personID)
        }

        // Hide via individual hide, title rule, and app rule.
        try store.hideAlert(individuallyHiddenID, at: now)
        _ = try store.addHideRule(InboxRuleMatch(app: "Gmail", field: .title, text: "Security Alert"), at: now)
        _ = try store.addHideRule(InboxRuleMatch(app: "Slack", field: .app, text: "Slack"), at: now)

        let service = NotifdexReadService(store: store, policy: AgentReadPolicy(enabled: true, maxLimit: 50))

        // Every scope must return ONLY visibleID (never any individually hidden or rule-hidden alert).
        XCTAssertEqual(try service.query(AgentReadQuery(scope: .inbox())).map(\.id), [visibleID])
        XCTAssertEqual(try service.query(AgentReadQuery(scope: .flagged())).map(\.id), [visibleID])
        XCTAssertEqual(try service.query(AgentReadQuery(scope: .saved())).map(\.id), [visibleID])
        XCTAssertEqual(try service.query(AgentReadQuery(scope: .followUps)).map(\.id), [visibleID])
        XCTAssertEqual(try service.query(AgentReadQuery(scope: .person(personID))).map(\.id), [visibleID])
        XCTAssertEqual(try service.followUps().map(\.id), [visibleID])
    }

    func testAgentReadPolicyEnforcesOptInAppAllowlistWorkspaceScopeAndMaxLimit() throws {
        let store = try makeStore("policy.db")
        let now: Double = 1_760_000_000

        let (mailID, _, _) = try store.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "Mail", title: "Work Partner", subtitle: "", body: "Contract review",
            capturedAt: now - 30, origin: .mac, channel: .macosAX
        )
        let (msgID, _, _) = try store.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "Messages", title: "Friend", subtitle: "", body: "Dinner tonight?",
            capturedAt: now - 20, origin: .iphone, channel: .macosAX
        )
        let (msg2ID, _, _) = try store.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "Messages", title: "Friend 2", subtitle: "", body: "See you soon",
            capturedAt: now - 10, origin: .iphone, channel: .macosAX
        )

        let workWS = try store.createWorkspace(name: "Work")
        let personalWS = try store.createWorkspace(name: "Personal")
        let workPerson = try store.createPerson(name: "Dana", linking: mailID, workspace: workWS)
        let friendPerson = try store.createPerson(name: "Sam", linking: msgID, workspace: personalWS)
        try store.link(msg2ID, to: friendPerson)

        // 1. Disabled policy returns empty for all queries and people.
        let disabled = NotifdexReadService(store: store, policy: AgentReadPolicy(enabled: false))
        XCTAssertTrue(try disabled.query(AgentReadQuery()).isEmpty)
        XCTAssertTrue(try disabled.people().isEmpty)

        // 2. App allowlist restricts results to Mail only.
        let mailOnly = NotifdexReadService(
            store: store,
            policy: AgentReadPolicy(enabled: true, allowedApps: ["Mail"], maxLimit: 50)
        )
        XCTAssertEqual(try mailOnly.query(AgentReadQuery(scope: .inbox())).map(\.id), [mailID])
        XCTAssertTrue(try mailOnly.query(AgentReadQuery(scope: .inbox(app: "Messages"))).isEmpty)

        // 3. Workspace allowlist restricts both alerts and people to Work workspace.
        let workOnly = NotifdexReadService(
            store: store,
            policy: AgentReadPolicy(enabled: true, allowedWorkspaceIDs: [workWS], maxLimit: 50)
        )
        XCTAssertEqual(try workOnly.query(AgentReadQuery(scope: .inbox())).map(\.id), [mailID])
        XCTAssertEqual(try workOnly.people().map(\.id), [workPerson])
        XCTAssertTrue(try workOnly.people(in: personalWS).isEmpty)
        XCTAssertTrue(try workOnly.query(AgentReadQuery(scope: .person(friendPerson))).isEmpty)

        // 4. maxLimit bounds result count even when caller requests more.
        let bounded = NotifdexReadService(
            store: store,
            policy: AgentReadPolicy(enabled: true, maxLimit: 1)
        )
        XCTAssertEqual(try bounded.query(AgentReadQuery(limit: 25)).count, 1)
    }

    func testAgentReadCollapsesCrossDeviceTwinsAndRelationshipNetworkExcludesHiddenAndTwinDoubleCounts() throws {
        let store = try makeStore("collapse-and-network.db")
        let now: Double = 1_760_000_000

        // Dual-captured Messages alert (Mac AX + iOS Shortcuts) for the same person.
        let (macID, _, _) = try store.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "Messages", title: "+1 (555) 555-0192", subtitle: "", body: "Lunch at noon",
            capturedAt: now - 60, origin: .iphone, channel: .macosAX
        )
        let (iosID, _, _) = try store.recordDirectObservation(
            sourceID: "ios-1:ios_shortcuts", originDeviceID: "ios-1",
            appLabel: "Messages", title: "+15555550192", subtitle: "", body: "Lunch at noon",
            capturedAt: now - 58, origin: .iphone, channel: .iosShortcuts
        )
        let (hiddenID, _, _) = try store.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "Messages", title: "+1 (555) 555-0192", subtitle: "", body: "Secret hidden note",
            capturedAt: now - 40, origin: .iphone, channel: .macosAX
        )

        let personID = try store.createPerson(name: "Alex", linking: macID)
        try store.link(iosID, to: personID)
        try store.link(hiddenID, to: personID)
        try store.schedule(macID, dueAt: now + 3600)
        try store.schedule(hiddenID, dueAt: now + 7200)
        try store.hideAlert(hiddenID, at: now)

        let service = NotifdexReadService(store: store, policy: AgentReadPolicy(enabled: true, maxLimit: 50))
        let items = try service.query(AgentReadQuery(scope: .inbox()))
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(Set(items[0].observationIDs), Set([macID, iosID]))

        let snapshot = try store.relationshipNetworkSnapshot(window: .thirtyDays, now: now)
        let alexNode = try XCTUnwrap(snapshot.nodes.first(where: { $0.personID == personID }))
        XCTAssertEqual(alexNode.interactionCount, 1, "Hidden alerts must be excluded and cross-device twins collapsed.")
        XCTAssertEqual(alexNode.openFollowUpCount, 1, "Dual-captured follow-ups must collapse to 1 and exclude hidden alerts.")
    }
}
