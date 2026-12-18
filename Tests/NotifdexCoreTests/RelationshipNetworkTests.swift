import XCTest
import CSQLite
@testable import NotifdexCore

final class RelationshipNetworkTests: XCTestCase {
    private var directory: URL!
    private var store: CaptureStore!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = try CaptureStore(path: directory.appendingPathComponent("capture.db").path)
    }

    override func tearDownWithError() throws {
        store = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func recordObservation(
        runID: String,
        eventID: String,
        app: String,
        title: String,
        body: String,
        at timestamp: Double,
        sourceID: String = "device:notificationcenter"
    ) throws -> Int64 {
        let obs = Observation(
            sourceID: sourceID,
            sourceEventID: eventID,
            capturedAt: timestamp,
            description: "\(app), \(title), \(body), from iPhone",
            title: title,
            subtitle: "",
            body: body,
            explicitOrigin: .iphone,
            explicitAppLabel: app
        )
        try store.record(obs, runID: runID)
        let entries = try store.inbox(InboxQuery(scope: .inbox(app: nil, saved: false), limit: 500))
        guard let match = entries.first(where: { $0.title == title && $0.body == body && abs($0.capturedAt - timestamp) < 0.001 }) else {
            throw StoreError(description: "Recorded observation not found")
        }
        return match.id
    }

    func testActivityAggregationDeduplicatesEventRevisionsAndComputesRingsAndTrends() throws {
        let now: Double = 1_760_000_000
        let day: Double = 86_400
        let runID = try store.startRun(at: now - 40 * day)

        let alexID = try store.createPerson(name: "Alex Rivera")
        let samID = try store.createPerson(name: "Sam Patel")
        let jordanID = try store.createPerson(name: "Jordan Lee")
        let quietID = try store.createPerson(name: "Taylor Quiet")

        let workID = try store.createWorkspace(name: "Work")
        let personalID = try store.createWorkspace(name: "Personal")
        try store.setWorkspaceMembership(person: alexID, workspace: workID, isMember: true)
        try store.setWorkspaceMembership(person: alexID, workspace: personalID, isMember: true)
        try store.setWorkspaceMembership(person: samID, workspace: workID, isMember: true)

        // Alex: 16 distinct events in last 30 days, plus a duplicate revision of event #0
        // that should NOT be double-counted.
        for i in 0..<16 {
            let t = now - Double(i) * day
            let id = try recordObservation(
                runID: runID,
                eventID: "alex-evt-\(i)",
                app: i % 2 == 0 ? "Messages" : "WhatsApp",
                title: "Alex",
                body: "Message \(i)",
                at: t
            )
            try store.link(id, to: alexID)
        }
        // Revision of alex-evt-0 (same source_id + source_event_id, different body)
        let revID = try recordObservation(
            runID: runID,
            eventID: "alex-evt-0",
            app: "Messages",
            title: "Alex",
            body: "Message 0 (unredacted revision)",
            at: now + 5
        )
        try store.link(revID, to: alexID)

        // Sam: 5 events in current 30d window, 1 in previous 30d window -> rising, frequent
        for i in 0..<5 {
            let id = try recordObservation(
                runID: runID,
                eventID: "sam-cur-\(i)",
                app: "Gmail",
                title: "Sam",
                body: "Thread \(i)",
                at: now - Double(i + 1) * day
            )
            try store.link(id, to: samID)
        }
        let samPrev = try recordObservation(
            runID: runID,
            eventID: "sam-prev-0",
            app: "Gmail",
            title: "Sam",
            body: "Older thread",
            at: now - 40 * day
        )
        try store.link(samPrev, to: samID)
        try store.schedule(samPrev, dueAt: now + day)

        // Jordan: 0 events in current 30d window, 4 in previous 30d window -> gone quiet / cooling
        for i in 0..<4 {
            let id = try recordObservation(
                runID: runID,
                eventID: "jordan-prev-\(i)",
                app: "X",
                title: "Jordan",
                body: "DM \(i)",
                at: now - Double(35 + i) * day
            )
            try store.link(id, to: jordanID)
        }

        // Taylor Quiet: 0 events ever

        let snapshot = try store.relationshipNetworkSnapshot(window: .thirtyDays, now: now)
        XCTAssertEqual(snapshot.nodes.count, 4)

        let alexNode = try XCTUnwrap(snapshot.nodes.first { $0.personID == alexID })
        XCTAssertEqual(alexNode.interactionCount, 16, "Duplicate banner revision must not double-count")
        XCTAssertEqual(alexNode.computedRing, .veryFrequent)
        XCTAssertEqual(alexNode.effectiveRing, .veryFrequent)
        XCTAssertEqual(alexNode.appCounts["Messages"], 8)
        XCTAssertEqual(alexNode.appCounts["WhatsApp"], 8)
        XCTAssertEqual(Set(alexNode.workspaceIDs), Set([workID, personalID]))

        let samNode = try XCTUnwrap(snapshot.nodes.first { $0.personID == samID })
        XCTAssertEqual(samNode.interactionCount, 5)
        XCTAssertEqual(samNode.previousWindowCount, 1)
        XCTAssertEqual(samNode.computedRing, .frequent)
        XCTAssertEqual(samNode.trend, .rising)
        XCTAssertEqual(samNode.openFollowUpCount, 1)

        let jordanNode = try XCTUnwrap(snapshot.nodes.first { $0.personID == jordanID })
        XCTAssertEqual(jordanNode.interactionCount, 0)
        XCTAssertEqual(jordanNode.previousWindowCount, 4)
        XCTAssertEqual(jordanNode.totalInteractionCount, 4)
        XCTAssertEqual(jordanNode.computedRing, .quiet)
        XCTAssertEqual(jordanNode.trend, .cooling)
        XCTAssertTrue(jordanNode.isGoneQuiet)

        let quietNode = try XCTUnwrap(snapshot.nodes.first { $0.personID == quietID })
        XCTAssertEqual(quietNode.interactionCount, 0)
        XCTAssertEqual(quietNode.totalInteractionCount, 0)
        XCTAssertEqual(quietNode.computedRing, .quiet)
        XCTAssertFalse(quietNode.isGoneQuiet)
    }

    func testManualRelationshipProfileOverridesPersistAndReset() throws {
        let now: Double = 1_760_000_000
        let personID = try store.createPerson(name: "Mentor Dana")

        try store.setRelationshipProfile(
            for: personID,
            pinned: true,
            manualRing: .veryFrequent,
            category: "Mentor",
            excludedFromNetwork: false,
            updatedAt: now
        )

        let snapshot = try store.relationshipNetworkSnapshot(window: .thirtyDays, now: now)
        let node = try XCTUnwrap(snapshot.nodes.first { $0.personID == personID })
        XCTAssertEqual(node.computedRing, .quiet)
        XCTAssertEqual(node.manualRing, .veryFrequent)
        XCTAssertEqual(node.effectiveRing, .veryFrequent)
        XCTAssertTrue(node.isManualPlacement)
        XCTAssertTrue(node.pinned)
        XCTAssertEqual(node.category, "Mentor")
        XCTAssertFalse(node.excludedFromNetwork)
        XCTAssertEqual(snapshot.categories, ["Mentor"])

        // Reset manual ring while preserving pin & category
        try store.setRelationshipProfile(
            for: personID,
            pinned: true,
            manualRing: nil,
            category: "Mentor",
            excludedFromNetwork: false,
            updatedAt: now + 10
        )
        let afterReset = try store.relationshipNetworkSnapshot(window: .thirtyDays, now: now + 10)
        let resetNode = try XCTUnwrap(afterReset.nodes.first { $0.personID == personID })
        XCTAssertNil(resetNode.manualRing)
        XCTAssertEqual(resetNode.effectiveRing, .quiet)
        XCTAssertFalse(resetNode.isManualPlacement)
        XCTAssertTrue(resetNode.pinned)
        XCTAssertEqual(resetNode.category, "Mentor")
    }

    func testRelationshipProfileSyncsAcrossDevicesAndBackwardsCompatDecodes() throws {
        let now: Double = 1_760_000_000
        try store.pairDevice(deviceID: "mac-a", displayName: "Mac", platform: .mac, at: now)
        let personID = try store.createPerson(name: "Sync Contact")
        try store.setRelationshipProfile(
            for: personID,
            pinned: true,
            manualRing: .frequent,
            category: "Founder",
            excludedFromNetwork: false,
            updatedAt: now
        )

        let batch = try store.exportSyncBatch(deviceID: "mac-a", at: now)
        let exported = try XCTUnwrap(batch.people.first { $0.id == personID })
        XCTAssertEqual(exported.pinned, true)
        XCTAssertEqual(exported.manualRing, "frequent")
        XCTAssertEqual(exported.relationshipCategory, "Founder")
        XCTAssertEqual(exported.excludedFromNetwork, false)

        // Import into a second fresh store
        let otherStore = try CaptureStore(path: directory.appendingPathComponent("other.db").path)
        try otherStore.pairDevice(deviceID: "ios-b", displayName: "iPhone", platform: .iphone, at: now)
        _ = try otherStore.applySyncBatch(batch, localDeviceID: "ios-b", at: now + 5)

        let otherSnapshot = try otherStore.relationshipNetworkSnapshot(window: .thirtyDays, now: now + 5)
        let syncedNode = try XCTUnwrap(otherSnapshot.nodes.first { $0.personID == personID })
        XCTAssertTrue(syncedNode.pinned)
        XCTAssertEqual(syncedNode.manualRing, .frequent)
        XCTAssertEqual(syncedNode.category, "Founder")

        // Verify legacy v13 JSON payload without relationship fields still decodes cleanly
        let legacyJSON = #"{"id":"p1","displayName":"Legacy Person","updatedAt":100}"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(SyncedPersonRecord.self, from: legacyJSON)
        XCTAssertEqual(decoded.id, "p1")
        XCTAssertEqual(decoded.pinned, false)
        XCTAssertNil(decoded.manualRing)
        XCTAssertEqual(decoded.relationshipCategory, "")
        XCTAssertEqual(decoded.excludedFromNetwork, false)
    }

    func testRadialLayoutPositionsNodesOnConcentricRingsWithoutCollisionsAndCapsLargeNetworks() throws {
        var nodes: [RelationshipNode] = []
        for i in 0..<80 {
            let ring = RelationshipRing.allCases[i % RelationshipRing.allCases.count]
            nodes.append(RelationshipNode(
                personID: "p-\(i)",
                displayName: "Person \(i)",
                interactionCount: max(0, 80 - i),
                previousWindowCount: 5,
                totalInteractionCount: max(1, 80 - i),
                lastInteractionAt: 1_760_000_000 - Double(i) * 3600,
                appCounts: ["Messages": max(1, 80 - i)],
                workspaceIDs: [],
                openFollowUpCount: 0,
                computedRing: ring,
                pinned: i < 2,
                manualRing: nil,
                category: "",
                excludedFromNetwork: false
            ))
        }

        let layout = RelationshipMapLayout.compute(nodes: nodes, maxVisibleNodes: 48)
        XCTAssertEqual(layout.positionedNodes.count, 48)
        XCTAssertEqual(layout.overflowCount, 32)
        XCTAssertTrue(layout.positionedNodes.contains { $0.node.personID == "p-0" })
        XCTAssertTrue(layout.positionedNodes.contains { $0.node.personID == "p-1" })
        for i in 0..<layout.positionedNodes.count {
            let a = layout.positionedNodes[i]
            XCTAssertTrue(a.normalizedX.isFinite && a.normalizedY.isFinite)
            for j in (i + 1)..<layout.positionedNodes.count {
                let b = layout.positionedNodes[j]
                let dist = hypot(a.normalizedX - b.normalizedX, a.normalizedY - b.normalizedY)
                XCTAssertGreaterThan(dist, 0.01, "Nodes \(a.node.personID) and \(b.node.personID) collapsed to same point")
            }
        }
    }

    func testRelationshipNetworkCountsDualCapturedPhoneFormatTwinsOnce() throws {
        let now: Double = 1_760_000_000
        let runID = try store.startRun(at: now - 60)
        let personID = try store.createPerson(name: "Unsaved Contact")

        // Mac Messages banner uses compact E.164 phone number; iPhone Shortcuts uses formatted NANP.
        let macID = try recordObservation(
            runID: runID,
            eventID: "mac-msg-1",
            app: "Messages",
            title: "+15555550192",
            body: "See you at 5!",
            at: now - 10,
            sourceID: "device:notificationcenter"
        )
        let iosID = try recordObservation(
            runID: runID,
            eventID: "ios-msg-1",
            app: "Messages",
            title: "+1 (555) 555-0192",
            body: "See you at 5!",
            at: now - 8,
            sourceID: "iphone-17:ios_shortcuts"
        )
        try store.link(macID, to: personID)
        try store.link(iosID, to: personID)

        let snapshot = try store.relationshipNetworkSnapshot(window: .thirtyDays, now: now)
        let node = try XCTUnwrap(snapshot.nodes.first { $0.personID == personID })
        XCTAssertEqual(node.interactionCount, 1, "Mac + iPhone twin of the same Messages alert should count once")
        XCTAssertEqual(node.totalInteractionCount, 1)
    }

    func testRelationshipNetworkCountsDualCapturedDiscordTwinsOnce() throws {
        let now: Double = 1_760_000_000
        let runID = try store.startRun(at: now - 60)
        let personID = try store.createPerson(name: "Sam Dev")

        let macID = try recordObservation(
            runID: runID,
            eventID: "mac-discord-1",
            app: "Discord",
            title: "\u{2068}sam_dev\u{2069} (\u{2068}#releases\u{2069}, \u{2068}NEWS CATEGORY\u{2069})",
            body: "# Release 4.2 is live today\u{FFFC} \n**Highlights include faster incremental builds, lower memory overhead across workspaces, and improved diagnostics for distributed teams shipping daily updates across macOS and iOS.**",
            at: now - 25,
            sourceID: "mac-mini:notificationcenter"
        )
        let iosID = try recordObservation(
            runID: runID,
            eventID: "ios-discord-1",
            app: "Discord",
            title: "\u{2068}sam_dev\u{2069} (\u{2068}#releases\u{2069}, \u{2068}Acme Developer Guild\u{2069})",
            body: "# Release 4.2 is live today\u{2068}:LaunchArrow:\u{2069} \n**Highlights include faster incremental builds, lower memory overhead across workspaces, and improved diagnostics for distributed teams shipping daily updates across macOS and...",
            at: now - 2,
            sourceID: "iphone-17:ios_shortcuts"
        )
        try store.link(macID, to: personID)
        try store.link(iosID, to: personID)

        let snapshot = try store.relationshipNetworkSnapshot(window: .thirtyDays, now: now)
        let node = try XCTUnwrap(snapshot.nodes.first { $0.personID == personID })
        XCTAssertEqual(node.interactionCount, 1, "Native Mac + iPhone twin of the same Discord alert should count once")
        XCTAssertEqual(node.totalInteractionCount, 1)
        XCTAssertEqual(node.appCounts["Discord"], 1)
    }

    func testRelationshipNetworkIncludesAutoMatchedPersonMatchRulesAndRespectsExclusionsPrecedenceAndHides() throws {
        let now: Double = 1_760_000_000
        let day: Double = 86_400
        let runID = try store.startRun(at: now - 30 * day)

        let alexID = try store.createPerson(name: "Alex Rivera")
        let alexChenID = try store.createPerson(name: "Alex Chen")
        let samChenID = try store.createPerson(name: "Sam Chen")

        // Manual older observation for Alex Rivera (21 days ago).
        let oldManualID = try recordObservation(
            runID: runID,
            eventID: "alex-old-manual",
            app: "Messages",
            title: "Alex Rivera",
            body: "Old manual message",
            at: now - 21 * day
        )
        try store.link(oldManualID, to: alexID)

        // Future-only rule for Alex Rivera on Messages (exact) and X (startsWith).
        let beforeRuleID = try recordObservation(
            runID: runID,
            eventID: "alex-before-rule",
            app: "Messages",
            title: "Alex Rivera",
            body: "Captured before rule creation",
            at: now - 15 * day
        )
        _ = beforeRuleID

        try store.addPersonMatchRule(
            person: alexID,
            app: "Messages",
            title: "Alex Rivera",
            matchMode: .exact,
            includeExisting: false
        )
        try store.addPersonMatchRule(
            person: alexID,
            app: "X",
            title: "Alex Rivera",
            matchMode: .startsWith,
            includeExisting: true
        )

        // Recent auto-matched notifications via exact rule and substring rule (with Twitter -> X normalization).
        let recentExactID = try recordObservation(
            runID: runID,
            eventID: "alex-auto-exact",
            app: "Messages",
            title: "Alex Rivera",
            body: "Checking in yesterday",
            at: now - 1 * day
        )
        try store.schedule(recentExactID, dueAt: now + day)

        _ = try recordObservation(
            runID: runID,
            eventID: "alex-auto-sub",
            app: "Twitter",
            title: "Alex Rivera liked your post",
            body: "Nice launch!",
            at: now - 12 * 3600
        )

        // Explicitly unlinked observation must remain excluded even though it matches the rule.
        let unlinkedID = try recordObservation(
            runID: runID,
            eventID: "alex-unlinked",
            app: "Messages",
            title: "Alex Rivera",
            body: "Not actually Alex",
            at: now - 2 * 3600
        )
        try store.link(unlinkedID, to: nil)

        // Hidden observations (individual hide, legacy inbox_filters, and custom hide rule) must stay excluded.
        let individuallyHiddenID = try recordObservation(
            runID: runID,
            eventID: "alex-hidden-individual",
            app: "Messages",
            title: "Alex Rivera",
            body: "Hidden individually",
            at: now - 3600
        )
        try store.hideAlerts([individuallyHiddenID])

        _ = try recordObservation(
            runID: runID,
            eventID: "alex-hidden-legacy",
            app: "Messages",
            title: "Alex Rivera",
            body: "PROMO_LEGACY_HIDE",
            at: now - 1800
        )
        try store.addHideRule(InboxRuleMatch(app: "Messages", field: .body, text: "PROMO_LEGACY_HIDE"))

        _ = try recordObservation(
            runID: runID,
            eventID: "alex-hidden-custom",
            app: "Messages",
            title: "Alex Rivera",
            body: "Automated digest #42",
            at: now - 900
        )
        try store.saveCustomHideRule(CustomHideRule(
            apps: ["Messages"],
            field: .body,
            matchMode: .exactPhrase,
            pattern: "Automated digest"
        ))

        // Exact-over-substring precedence & ambiguous cross-person substring rejection on Slack.
        try store.addPersonMatchRule(person: alexID, app: "Slack", title: "Alex", matchMode: .startsWith, includeExisting: true)
        try store.addPersonMatchRule(person: alexChenID, app: "Slack", title: "Alex Chen", matchMode: .exact, includeExisting: true)
        try store.addPersonMatchRule(person: samChenID, app: "Slack", title: "Chen", matchMode: .contains, includeExisting: true)

        _ = try recordObservation(
            runID: runID,
            eventID: "slack-exact-chen",
            app: "Slack",
            title: "Alex Chen",
            body: "Direct ping",
            at: now - 6 * 3600
        )
        _ = try recordObservation(
            runID: runID,
            eventID: "slack-ambiguous",
            app: "Slack",
            title: "Alex Chen in #general",
            body: "Should stay unlinked",
            at: now - 3 * 3600
        )

        let snapshot = try store.relationshipNetworkSnapshot(window: .thirtyDays, now: now)

        let alexNode = try XCTUnwrap(snapshot.nodes.first { $0.personID == alexID })
        // Expected for Alex Rivera: oldManualID + recentExactID + alex-auto-sub = 3 total & 3 in 30d window.
        // Excluded: beforeRuleID (after_observation_id), unlinkedID, 3 hidden alerts, slack-exact-chen (exact wins), slack-ambiguous.
        XCTAssertEqual(alexNode.interactionCount, 3)
        XCTAssertEqual(alexNode.totalInteractionCount, 3)
        XCTAssertEqual(alexNode.lastInteractionAt, now - 12 * 3600)
        XCTAssertEqual(alexNode.appCounts["Messages"], 2)
        XCTAssertEqual(alexNode.appCounts["X"], 1)
        XCTAssertEqual(alexNode.openFollowUpCount, 1)
        XCTAssertEqual(alexNode.computedRing, .occasional)

        let alexChenNode = try XCTUnwrap(snapshot.nodes.first { $0.personID == alexChenID })
        XCTAssertEqual(alexChenNode.interactionCount, 1)
        XCTAssertEqual(alexChenNode.lastInteractionAt, now - 6 * 3600)
        XCTAssertEqual(alexChenNode.appCounts["Slack"], 1)
        XCTAssertEqual(alexChenNode.computedRing, .infrequent)

        let samChenNode = try XCTUnwrap(snapshot.nodes.first { $0.personID == samChenID })
        XCTAssertEqual(samChenNode.interactionCount, 0)
        XCTAssertNil(samChenNode.lastInteractionAt)
        XCTAssertEqual(samChenNode.computedRing, .quiet)
    }
}
