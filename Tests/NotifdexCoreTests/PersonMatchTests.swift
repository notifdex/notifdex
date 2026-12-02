import Foundation
import XCTest
@testable import NotifdexCore

final class PersonMatchTests: XCTestCase {
    func testRememberMatchBackfillsAndPreservesExplicitChoices() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("capture.db").path
        let store = try CaptureStore(path: path)
        let run = try store.startRun(at: 1)
        func capture(_ tag: String, app: String = "X", title: String = "Alex") throws -> Int64 {
            try store.record(Observation(sourceID: "phone", sourceEventID: tag, capturedAt: 2,
                                         description: "\(app), \(title), \(tag), from iPhone",
                                         title: title, body: tag), runID: run)
            return try XCTUnwrap(store.inbox(InboxQuery(search: tag)).first?.id)
        }

        let older = try capture("older-fixture")
        let anchor = try capture("anchor-fixture")
        let blocked = try capture("blocked-fixture")
        let otherApp = try capture("other-app", app: "Gmail")
        let engagement = try capture("engagement-one", title: "Liked by Alex")
        let alex = try store.createPerson(name: "Alex", linking: anchor)
        let anotherAlex = try store.createPerson(name: "Alex")
        try store.link(blocked, to: nil)
        let preview = try store.previewPersonMatch(for: anchor)
        XCTAssertEqual(preview.existingCount, 1)
        try store.confirmPersonMatch(preview, includeExisting: true)
        XCTAssertThrowsError(try store.confirmPersonMatch(preview, includeExisting: true))
        let future = try capture("future-fixture", app: "Twitter")

        let reopened = try CaptureStore(path: path)
        let matches = try reopened.inbox(InboxQuery(scope: .person(alex)))
        XCTAssertEqual(matches.map(\.id), [future, anchor, older])
        XCTAssertNotNil(matches[0].personRuleID)
        XCTAssertNil(matches[1].personRuleID)
        XCTAssertFalse(matches.contains { [blocked, otherApp, engagement].contains($0.id) })

        // A manual correction pauses ambiguous matches across this key.
        try reopened.link(older, to: anotherAlex)
        let rule = try XCTUnwrap(reopened.personMatchRules(for: alex).first)
        XCTAssertTrue(rule.hasConflict)
        XCTAssertEqual(try reopened.inbox(InboxQuery(scope: .person(alex))).map(\.id), [anchor])
        XCTAssertEqual(try reopened.inbox(InboxQuery(scope: .person(anotherAlex))).map(\.id), [older])

        try reopened.link(older, to: nil)
        XCTAssertEqual(try reopened.inbox(InboxQuery(scope: .person(alex))).map(\.id), [future, anchor])
        try reopened.removePersonMatchRule(rule.id)
        XCTAssertEqual(try reopened.inbox(InboxQuery(scope: .person(alex))).map(\.id), [anchor])
        try reopened.link(engagement, to: anotherAlex)
        let engagementPreview = try reopened.previewPersonMatch(for: engagement)
        XCTAssertEqual(engagementPreview.title, "Liked by Alex")
        let oldEngagement = try capture("engagement-old", title: "Liked by Alex")
        try reopened.confirmPersonMatch(engagementPreview, includeExisting: false)
        let newEngagement = try capture("engagement-new", title: "Liked by Alex")
        XCTAssertEqual(try reopened.inbox(InboxQuery(scope: .person(anotherAlex))).map(\.id),
                       [newEngagement, engagement])
        XCTAssertFalse(try reopened.inbox(InboxQuery(scope: .person(anotherAlex))).contains { $0.id == oldEngagement })
        let newer = try reopened.previewPersonMatch(for: anchor)
        XCTAssertEqual(newer.existingCount, 1) // Prior explicit unlinks stay excluded across rule recreation.
    }

    func testAddIdentityWithOptInMatchRuleAppliesToFutureAlertsOnly() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try CaptureStore(path: folder.appendingPathComponent("capture.db").path)
        let run = try store.startRun(at: 1)

        func capture(_ tag: String, app: String = "Messages", title: String = "+1 (415) 555-0192") throws -> Int64 {
            try store.record(
                Observation(
                    sourceID: "phone",
                    sourceEventID: tag,
                    capturedAt: 2,
                    description: "\(app), \(title), \(tag), from iPhone",
                    title: title,
                    body: tag
                ),
                runID: run
            )
            return try XCTUnwrap(store.inbox(InboxQuery(search: tag)).first?.id)
        }

        let maya = try store.createPerson(name: "Maya Lin")
        let older = try capture("older-msg")

        // Adding a handle without opt-in must never silently create a matching rule.
        try store.addIdentity(person: maya, platform: "Gmail", identifier: "maya@acme.io")
        XCTAssertTrue(try store.personMatchRules(for: maya).isEmpty)

        // Adding a handle with opt-in creates both handle and future-only rule atomically.
        try store.addIdentity(
            person: maya,
            platform: "Messages",
            identifier: "+1 (415) 555-0192",
            createMatchRule: true
        )
        XCTAssertEqual(try store.identities(for: maya).count, 2)
        let rules = try store.personMatchRules(for: maya)
        XCTAssertEqual(rules.count, 1)
        XCTAssertEqual(rules.first?.app, "Messages")
        XCTAssertEqual(rules.first?.title, "+1 (415) 555-0192")

        // Older alert captured before rule creation stays unlinked (future-only default).
        XCTAssertTrue(try store.inbox(InboxQuery(scope: .person(maya))).isEmpty)

        // Future alert with exact app & title auto-links.
        let future = try capture("future-msg")
        let otherApp = try capture("other-app", app: "WhatsApp")
        let linked = try store.inbox(InboxQuery(scope: .person(maya)))
        XCTAssertEqual(linked.map(\.id), [future])
        XCTAssertNotNil(linked.first?.personRuleID)
        XCTAssertFalse(linked.contains { [older, otherApp].contains($0.id) })

        // Removing the handle leaves the matching rule intact (independent storage).
        let msgHandle = try XCTUnwrap(store.identities(for: maya).first { $0.platform == "Messages" })
        try store.removeIdentity(msgHandle.id, person: maya)
        XCTAssertEqual(try store.personMatchRules(for: maya).count, 1)
        let afterHandleRemoved = try capture("after-handle-removed")
        XCTAssertEqual(try store.inbox(InboxQuery(scope: .person(maya))).map(\.id), [afterHandleRemoved, future])
    }

    func testAddPersonMatchRuleRejectsConflictsDuplicatesAndRollsBackAtomicHandleAdd() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try CaptureStore(path: folder.appendingPathComponent("capture.db").path)
        let run = try store.startRun(at: 1)

        try store.record(
            Observation(
                sourceID: "phone",
                sourceEventID: "x-1",
                capturedAt: 2,
                description: "Twitter, @alexchen, Hello, from iPhone",
                title: "@alexchen",
                body: "Hello"
            ),
            runID: run
        )
        let obs1 = try XCTUnwrap(store.inbox(InboxQuery(search: "Hello")).first?.id)
        let alex = try store.createPerson(name: "Alex Chen")
        let other = try store.createPerson(name: "Other Alex")

        // Invalid inputs rejected.
        XCTAssertThrowsError(try store.addPersonMatchRule(person: alex, app: "Unknown app", title: "@alexchen"))
        XCTAssertThrowsError(try store.addPersonMatchRule(person: alex, app: "   ", title: "@alexchen"))
        XCTAssertThrowsError(try store.addPersonMatchRule(person: alex, app: "X", title: "   "))
        XCTAssertThrowsError(try store.addPersonMatchRule(person: "missing-person", app: "X", title: "@alexchen"))

        // Manual link to another person blocks rule creation AND rolls back atomic addIdentity(..., createMatchRule: true).
        try store.link(obs1, to: other)
        XCTAssertThrowsError(
            try store.addIdentity(person: alex, platform: "X", identifier: "@alexchen", createMatchRule: true)
        )
        XCTAssertTrue(try store.identities(for: alex).isEmpty)
        XCTAssertTrue(try store.personMatchRules(for: alex).isEmpty)

        // Unlinking obs1 adds it to person_match_exclusions; now rule creation succeeds with Twitter -> X normalization.
        try store.link(obs1, to: nil)
        try store.addPersonMatchRule(person: alex, app: "Twitter", title: "@alexchen", includeExisting: true)
        let rules = try store.personMatchRules(for: alex)
        XCTAssertEqual(rules.count, 1)
        XCTAssertEqual(rules.first?.app, "X")
        // Explicit unlink exclusion still prevents obs1 from being matched.
        XCTAssertTrue(try store.inbox(InboxQuery(scope: .person(alex))).isEmpty)

        // Duplicate rule on same (app, title) rejected for both same and other person.
        XCTAssertThrowsError(try store.addPersonMatchRule(person: alex, app: "X", title: "@alexchen"))
        XCTAssertThrowsError(try store.addPersonMatchRule(person: other, app: "X", title: "@alexchen"))
    }

    func testConfirmPersonMatchWithAlsoSaveHandleIsAtomicAndIdempotent() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try CaptureStore(path: folder.appendingPathComponent("capture.db").path)
        let run = try store.startRun(at: 1)

        try store.record(
            Observation(
                sourceID: "phone",
                sourceEventID: "g-1",
                capturedAt: 2,
                description: "Gmail, alex@acme.io, Ping, from iPhone",
                title: "alex@acme.io",
                body: "Ping"
            ),
            runID: run
        )
        let obs1 = try XCTUnwrap(store.inbox(InboxQuery(search: "Ping")).first?.id)
        let alex = try store.createPerson(name: "Alex", linking: obs1)
        let other = try store.createPerson(name: "Other")

        // If another person already owns the handle, confirmPersonMatch(alsoSaveHandle: true) rolls back atomically.
        try store.addIdentity(person: other, platform: "Gmail", identifier: "alex@acme.io")
        let preview = try store.previewPersonMatch(for: obs1)
        XCTAssertThrowsError(try store.confirmPersonMatch(preview, includeExisting: false, alsoSaveHandle: true))
        XCTAssertTrue(try store.personMatchRules(for: alex).isEmpty)

        // Once freed, confirmPersonMatch(alsoSaveHandle: true) saves both rule and handle atomically.
        let otherHandle = try XCTUnwrap(store.identities(for: other).first)
        try store.removeIdentity(otherHandle.id, person: other)
        try store.confirmPersonMatch(preview, includeExisting: false, alsoSaveHandle: true)
        XCTAssertEqual(try store.personMatchRules(for: alex).count, 1)
        XCTAssertEqual(try store.identities(for: alex).map(\.identifier), ["alex@acme.io"])
        XCTAssertEqual(try store.identities(for: alex).map(\.platform), ["Gmail"])
    }
}
