import Foundation
import XCTest
@testable import NotifdexCore

final class PeopleDirectoryTests: XCTestCase {
    private func makeNode(
        id: String,
        name: String,
        count: Int = 0,
        lastAt: Double? = nil,
        apps: [String: Int] = [:],
        workspaces: [String] = [],
        pinned: Bool = false,
        category: String = ""
    ) -> RelationshipNode {
        RelationshipNode(
            personID: id,
            displayName: name,
            interactionCount: count,
            previousWindowCount: 0,
            totalInteractionCount: count,
            lastInteractionAt: lastAt,
            appCounts: apps,
            workspaceIDs: workspaces,
            openFollowUpCount: 0,
            computedRing: RelationshipRing.classify(count: count, window: .thirtyDays),
            pinned: pinned,
            manualRing: nil,
            category: category,
            excludedFromNetwork: false
        )
    }

    func testAlphabeticalGroupingPlacesPinnedFirstThenAZAndHash() {
        let people = [
            PersonRecord(id: "z", name: "Zoe Lin"),
            PersonRecord(id: "a2", name: "anna chen"),
            PersonRecord(id: "a1", name: "Alex Park"),
            PersonRecord(id: "p1", name: "Sam Rivera"),
            PersonRecord(id: "n1", name: "42 Labs"),
        ]
        let nodes: [String: RelationshipNode] = [
            "p1": makeNode(id: "p1", name: "Sam Rivera", count: 6, lastAt: 500, apps: ["Messages": 6], pinned: true, category: "Founder"),
            "a1": makeNode(id: "a1", name: "Alex Park", count: 2, lastAt: 200, apps: ["X": 2]),
        ]
        let identities: [String: [PersonIdentity]] = [
            "p1": [PersonIdentity(id: "i1", platform: "Messages", identifier: "+15550101")],
        ]

        let sections = PeopleDirectory.sections(
            people: people,
            nodesByPersonID: nodes,
            identitiesByPersonID: identities,
            workspacesByID: [:],
            query: "",
            order: .alphabetical
        )

        XCTAssertEqual(sections.map(\.title), ["Pinned", "A", "Z", "#"])
        XCTAssertTrue(sections[0].isPinnedSection)
        XCTAssertEqual(sections[0].entries.map(\.person.id), ["p1"])
        XCTAssertEqual(sections[0].entries.first?.primaryHandle, "+15550101")
        XCTAssertEqual(sections[0].entries.first?.topApp, "Messages")
        XCTAssertEqual(sections[1].entries.map(\.person.id), ["a1", "a2"])
        XCTAssertEqual(sections[2].entries.map(\.person.id), ["z"])
        XCTAssertEqual(sections[3].entries.map(\.person.id), ["n1"])
    }

    func testRecentActivityGroupingSeparatesPinnedRecentAndQuiet() {
        let people = [
            PersonRecord(id: "q2", name: "Morgan"),
            PersonRecord(id: "q1", name: "Casey"),
            PersonRecord(id: "r1", name: "Jordan"),
            PersonRecord(id: "r2", name: "Taylor"),
            PersonRecord(id: "p1", name: "Avery"),
        ]
        let nodes: [String: RelationshipNode] = [
            "p1": makeNode(id: "p1", name: "Avery", count: 1, lastAt: 100, pinned: true),
            "r1": makeNode(id: "r1", name: "Jordan", count: 3, lastAt: 900),
            "r2": makeNode(id: "r2", name: "Taylor", count: 10, lastAt: 400),
            "q1": makeNode(id: "q1", name: "Casey", count: 0, lastAt: nil),
            "q2": makeNode(id: "q2", name: "Morgan", count: 0, lastAt: nil),
        ]

        let sections = PeopleDirectory.sections(
            people: people,
            nodesByPersonID: nodes,
            identitiesByPersonID: [:],
            workspacesByID: [:],
            query: "",
            order: .recentActivity
        )

        XCTAssertEqual(sections.map(\.title), ["Pinned", "Recent", "No recent activity"])
        XCTAssertEqual(sections[0].entries.map(\.person.id), ["p1"])
        XCTAssertEqual(sections[1].entries.map(\.person.id), ["r1", "r2"])
        XCTAssertEqual(sections[2].entries.map(\.person.id), ["q1", "q2"])
    }

    func testSearchMatchesNameCategoryWorkspaceAndHandles() {
        let people = [
            PersonRecord(id: "1", name: "Alex Park"),
            PersonRecord(id: "2", name: "Sam Rivera"),
            PersonRecord(id: "3", name: "Maya Patel"),
        ]
        let ws = WorkspaceRecord(id: "ws-1", name: "Design Team")
        let nodes: [String: RelationshipNode] = [
            "1": makeNode(id: "1", name: "Alex Park", workspaces: ["ws-1"], category: "Mentor"),
            "2": makeNode(id: "2", name: "Sam Rivera", category: "Investor"),
        ]
        let identities: [String: [PersonIdentity]] = [
            "3": [PersonIdentity(id: "id-1", platform: "X", identifier: "@mayap_dev")],
        ]

        let byCategory = PeopleDirectory.sections(
            people: people,
            nodesByPersonID: nodes,
            identitiesByPersonID: identities,
            workspacesByID: ["ws-1": ws],
            query: "  investor ",
            order: .alphabetical
        )
        XCTAssertEqual(byCategory.flatMap(\.entries).map(\.person.id), ["2"])

        let byWorkspace = PeopleDirectory.sections(
            people: people,
            nodesByPersonID: nodes,
            identitiesByPersonID: identities,
            workspacesByID: ["ws-1": ws],
            query: "design",
            order: .alphabetical
        )
        XCTAssertEqual(byWorkspace.flatMap(\.entries).map(\.person.id), ["1"])

        let byHandle = PeopleDirectory.sections(
            people: people,
            nodesByPersonID: nodes,
            identitiesByPersonID: identities,
            workspacesByID: ["ws-1": ws],
            query: "mayap_dev",
            order: .alphabetical
        )
        XCTAssertEqual(byHandle.flatMap(\.entries).map(\.person.id), ["3"])

        let noMatch = PeopleDirectory.sections(
            people: people,
            nodesByPersonID: nodes,
            identitiesByPersonID: identities,
            workspacesByID: ["ws-1": ws],
            query: "nonexistent-xyz",
            order: .alphabetical
        )
        XCTAssertTrue(noMatch.isEmpty)
    }

    func testDirectoryOrderPersistenceRoundTripAndFallback() {
        let suiteName = "notifdex.test.peopleDirectoryOrder.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(PeopleDirectoryOrder.load(from: defaults), .alphabetical)

        PeopleDirectoryOrder.recentActivity.save(to: defaults)
        XCTAssertEqual(PeopleDirectoryOrder.load(from: defaults), .recentActivity)

        defaults.set("invalid-order", forKey: PeopleDirectoryOrder.defaultsKey)
        XCTAssertEqual(PeopleDirectoryOrder.load(from: defaults), .alphabetical)
    }

    func testFrequentUnlinkedSendersDeduplicatesRevisionsAndExcludesKnownPeople() throws {
        let store = try CaptureStore(path: ":memory:")
        let run = try store.startRun(at: 100)

        func capture(eventID: String, app: String, title: String, body: String, at: Double) throws {
            try store.record(
                Observation(
                    sourceID: "mac",
                    sourceEventID: eventID,
                    capturedAt: at,
                    description: "\(app), \(title), \(body)",
                    title: title,
                    subtitle: "",
                    body: body,
                    explicitOrigin: .mac,
                    explicitAppLabel: app
                ),
                runID: run
            )
        }

        // Two revisions of the same banner for "Jamie Lee" -> should count as 1 distinct alert, plus 2 more = 3 total.
        try capture(eventID: "e1", app: "Messages", title: "Jamie Lee", body: "Preview 1", at: 1000)
        try capture(eventID: "e1", app: "Messages", title: "Jamie Lee", body: "Preview 2", at: 1005)
        try capture(eventID: "e2", app: "Messages", title: "Jamie Lee", body: "Second", at: 1100)
        try capture(eventID: "e3", app: "Messages", title: "Jamie Lee", body: "Third", at: 1200)

        // Twitter should normalize to X and rank second (2 alerts).
        try capture(eventID: "e4", app: "Twitter", title: "@dev_sam", body: "Replied", at: 1300)
        try capture(eventID: "e5", app: "X", title: "@dev_sam", body: "Liked", at: 1400)

        // Blank title should be skipped.
        try capture(eventID: "e6", app: "Messages", title: "   ", body: "Blank", at: 1500)

        // Already-known person by display name should be excluded.
        let existingPersonID = try store.createPerson(name: "Alex Park")
        try capture(eventID: "e7", app: "Messages", title: "alex park", body: "Hello", at: 1600)

        // Linked observation should be excluded.
        try capture(eventID: "e8", app: "WhatsApp", title: "Linked Sender", body: "Hi", at: 1700)
        let linkedID = try XCTUnwrap(store.inbox(InboxQuery(search: "Linked Sender")).first?.id)
        try store.link(linkedID, to: existingPersonID)

        let senders = try store.frequentUnlinkedSenders(limit: 5)
        XCTAssertEqual(senders.count, 2)
        XCTAssertEqual(senders[0].title, "Jamie Lee")
        XCTAssertEqual(senders[0].app, "Messages")
        XCTAssertEqual(senders[0].alertCount, 3)
        XCTAssertEqual(senders[0].lastCapturedAt, 1200)

        XCTAssertEqual(senders[1].title, "@dev_sam")
        XCTAssertEqual(senders[1].app, "X")
        XCTAssertEqual(senders[1].alertCount, 2)
        XCTAssertEqual(senders[1].lastCapturedAt, 1400)

        // Verify strictly read-only: no people auto-created.
        XCTAssertEqual(try store.people().map(\.id), [existingPersonID])
    }

    func testRecentActivityOrderReflectsAutoMatchedRuleNotifications() throws {
        let store = try CaptureStore(path: ":memory:")
        let now: Double = 1_760_000_000
        let day: Double = 86_400
        let run = try store.startRun(at: now - 30 * day)

        func capture(eventID: String, app: String, title: String, body: String, at: Double) throws -> Int64 {
            try store.record(
                Observation(
                    sourceID: "mac",
                    sourceEventID: eventID,
                    capturedAt: at,
                    description: "\(app), \(title), \(body)",
                    title: title,
                    subtitle: "",
                    body: body,
                    explicitOrigin: .mac,
                    explicitAppLabel: app
                ),
                runID: run
            )
            return try XCTUnwrap(store.inbox(InboxQuery(search: body)).first?.id)
        }

        let manualOnly = try store.createPerson(name: "Manual Contact")
        let autoMatched = try store.createPerson(name: "Auto Contact")

        // Manual Contact has a manually linked alert from 10 days ago.
        let manualObs = try capture(eventID: "m1", app: "Messages", title: "Manual Contact", body: "Ten days ago", at: now - 10 * day)
        try store.link(manualObs, to: manualOnly)

        // Auto Contact has a manually linked alert from 21 days ago, plus an auto-matched alert from yesterday.
        let oldAutoObs = try capture(eventID: "a1", app: "Messages", title: "Auto Contact", body: "Three weeks ago", at: now - 21 * day)
        try store.link(oldAutoObs, to: autoMatched)
        try store.addPersonMatchRule(person: autoMatched, app: "Messages", title: "Auto Contact", matchMode: .exact, includeExisting: false)
        _ = try capture(eventID: "a2", app: "Messages", title: "Auto Contact", body: "Yesterday via rule", at: now - 1 * day)

        let snapshot = try store.relationshipNetworkSnapshot(window: .thirtyDays, now: now)
        let nodesByID = Dictionary(uniqueKeysWithValues: snapshot.nodes.map { ($0.personID, $0) })
        let sections = PeopleDirectory.sections(
            people: try store.people(),
            nodesByPersonID: nodesByID,
            identitiesByPersonID: [:],
            workspacesByID: [:],
            query: "",
            order: .recentActivity
        )

        let recentSection = try XCTUnwrap(sections.first { $0.id == "recent" })
        XCTAssertEqual(recentSection.entries.map(\.person.id), [autoMatched, manualOnly])
        XCTAssertEqual(recentSection.entries.first?.lastInteractionAt, now - 1 * day)
    }

    func testPeopleDirectorySummariesExcludesHiddenNormalizesTwitterAndPreservesProfile() throws {
        let store = try CaptureStore(path: ":memory:")
        let now: Double = 1_766_500_000
        let run = try store.startRun(at: now - 600)

        func capture(eventID: String, app: String, title: String, body: String, at: Double) throws -> Int64 {
            try store.record(
                Observation(
                    sourceID: "mac",
                    sourceEventID: eventID,
                    capturedAt: at,
                    description: "\(app), \(title), \(body)",
                    title: title,
                    subtitle: "",
                    body: body,
                    explicitOrigin: .mac,
                    explicitAppLabel: app
                ),
                runID: run
            )
            return try XCTUnwrap(store.inbox(InboxQuery(search: body)).first?.id)
        }

        let personID = try store.createPerson(name: "Taylor Brooks")
        try store.setRelationshipProfile(
            for: personID,
            pinned: true,
            manualRing: .veryFrequent,
            category: "Client",
            excludedFromNetwork: false
        )

        let o1 = try capture(eventID: "t1", app: "Twitter", title: "Taylor Brooks", body: "Ping 1", at: now - 300)
        let o2 = try capture(eventID: "t2", app: "Twitter", title: "Taylor Brooks", body: "Ping 2", at: now - 200)
        let o3 = try capture(eventID: "m1", app: "Messages", title: "Taylor Brooks", body: "Ping 3", at: now - 100)
        let hiddenObs = try capture(eventID: "h1", app: "Messages", title: "Taylor Brooks", body: "Hidden ping", at: now - 10)
        try store.link(o1, to: personID)
        try store.link(o2, to: personID)
        try store.link(o3, to: personID)
        try store.link(hiddenObs, to: personID)
        try store.hideAlert(hiddenObs)

        let summaries = try store.peopleDirectorySummaries()
        let summary = try XCTUnwrap(summaries[personID])
        XCTAssertTrue(summary.pinned)
        XCTAssertEqual(summary.manualRing, .veryFrequent)
        XCTAssertEqual(summary.category, "Client")
        XCTAssertFalse(summary.excludedFromNetwork)
        XCTAssertEqual(summary.interactionCount, 3)
        XCTAssertEqual(summary.lastInteractionAt, now - 100)
        XCTAssertEqual(summary.topApp, "X")
    }
}
