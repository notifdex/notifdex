import Foundation
import XCTest
@testable import NotifdexCore

final class AppleContactsSyncTests: XCTestCase {
    private func makeStore() throws -> CaptureStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-contacts-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return try CaptureStore(path: dir.appendingPathComponent("capture.db").path)
    }

    private func recordAlert(
        store: CaptureStore,
        runID: String,
        eventID: String,
        app: String,
        title: String,
        body: String = "Hello",
        at time: Double = 1_700_000_000
    ) throws -> Int64 {
        let obs = Observation(
            sourceID: "mac-test",
            sourceEventID: eventID,
            capturedAt: time,
            description: "\(app), \(title), \(body)",
            title: title,
            subtitle: "",
            body: body,
            explicitOrigin: .iphone,
            explicitAppLabel: app
        )
        XCTAssertTrue(try store.record(obs, runID: runID))
        let entries = try store.inbox(InboxQuery())
        return try XCTUnwrap(entries.first(where: { $0.title == title && $0.body == body })?.id)
    }

    func testThreeTierPlannerSeparatesAutoLinkNameMatchAndNew() throws {
        let store = try makeStore()
        let aliceID = try store.createPerson(name: "Alice Manual")
        try store.addIdentity(person: aliceID, platform: "Messages", identifier: "(415) 555-0142")

        let alexID = try store.createPerson(name: "Alex Chen")
        let existingPeople = try store.people()
        let identitiesByPerson = try store.identitiesByPerson()

        let contacts = [
            // Exact normalized phone match -> Tier 1 autoLinked
            AppleContactRecord(
                id: "cn-alice",
                displayName: "Alice Johnson",
                phoneNumbers: ["+1 415-555-0142"],
                emailAddresses: ["alice@example.com"],
                groupIDs: ["grp-vip"]
            ),
            // Name-only match (no shared phone/email) -> Tier 2 nameMatches (never auto-merged!)
            AppleContactRecord(
                id: "cn-alex",
                displayName: "Alex Chen",
                phoneNumbers: ["+1 650-555-0199"],
                groupIDs: ["grp-vip"]
            ),
            // Net-new contact -> Tier 3 newContacts
            AppleContactRecord(
                id: "cn-ben",
                displayName: "Ben Park",
                emailAddresses: ["ben@example.com"],
                groupIDs: ["grp-work"]
            ),
        ]

        let plan = AppleContactsSyncPlanner.plan(
            contacts: contacts,
            existingPeople: existingPeople,
            identitiesByPerson: identitiesByPerson,
            existingLinks: [:],
            frequentSenders: [],
            scope: .all
        )

        XCTAssertEqual(plan.autoLinked.count, 1)
        XCTAssertEqual(plan.autoLinked.first?.existingPerson.id, aliceID)
        XCTAssertEqual(plan.nameMatches.count, 1)
        XCTAssertEqual(plan.nameMatches.first?.contact.id, "cn-alex")
        XCTAssertEqual(plan.nameMatches.first?.candidatePeople.map(\.id), [alexID])
        XCTAssertEqual(plan.newContacts.map(\.id), ["cn-ben"])

        // Group scope filters to only VIP group
        let vipPlan = AppleContactsSyncPlanner.plan(
            contacts: contacts,
            existingPeople: existingPeople,
            identitiesByPerson: identitiesByPerson,
            existingLinks: [:],
            frequentSenders: [],
            scope: .groups(["grp-vip"])
        )
        XCTAssertEqual(vipPlan.totalScopedCount, 2)
        XCTAssertTrue(vipPlan.newContacts.isEmpty)

        // Matched + frequent senders scope includes Ben if Ben is a frequent unlinked sender
        let smartPlan = AppleContactsSyncPlanner.plan(
            contacts: contacts,
            existingPeople: existingPeople,
            identitiesByPerson: identitiesByPerson,
            existingLinks: [:],
            frequentSenders: [
                FrequentUnlinkedSender(
                    title: "Ben Park",
                    app: "Messages",
                    alertCount: 5,
                    lastCapturedAt: 1_700_000_000,
                    sampleObservationID: 1
                )
            ],
            scope: .matchedAndSenders
        )
        XCTAssertEqual(smartPlan.totalScopedCount, 3)
    }

    func testApplySyncIsNonDestructiveAndPreservesNotesAndManualHandles() throws {
        let store = try makeStore()
        let aliceID = try store.createPerson(name: "Alice Custom Name")
        try store.addIdentity(person: aliceID, platform: "Messages", identifier: "+1 415-555-0142")
        try store.addIdentity(person: aliceID, platform: "X", identifier: "@alice_manual")
        let wsID = try store.createWorkspace(name: "VIP")
        try store.setWorkspaceMembership(person: aliceID, workspace: wsID, isMember: true)
        let noteID = try store.addPersonNote(person: aliceID, title: "Intro", body: "Met at coffee shop", at: 1_700_000_000)

        let avatarBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x01, 0x02])
        let contacts = [
            AppleContactRecord(
                id: "cn-alice",
                displayName: "Alice Johnson",
                phoneNumbers: ["+1 415-555-0142"],
                emailAddresses: ["alice@example.com"],
                socialProfiles: [AppleContactSocialProfile(platform: "LinkedIn", handle: "alice-j")],
                thumbnailImageData: avatarBytes
            ),
            AppleContactRecord(
                id: "cn-new",
                displayName: "Clara Lee",
                phoneNumbers: ["+1 212-555-0188"],
                emailAddresses: ["clara@example.com"]
            )
        ]

        let plan = AppleContactsSyncPlanner.plan(
            contacts: contacts,
            existingPeople: try store.people(),
            identitiesByPerson: try store.identitiesByPerson(),
            existingLinks: try store.appleContactLinks(),
            scope: .all
        )

        let result = try store.applyAppleContactsSync(
            plan: plan,
            originLabel: "iPhone",
            at: 1_700_000_100
        )

        XCTAssertEqual(result.updatedCount, 1)
        XCTAssertEqual(result.createdCount, 1)

        // Manual display name, note, workspace, and manual X handle are preserved
        let updatedAlice = try XCTUnwrap(try store.people().first(where: { $0.id == aliceID }))
        XCTAssertEqual(updatedAlice.name, "Alice Custom Name")
        XCTAssertEqual(updatedAlice.source, .manual)
        XCTAssertEqual(updatedAlice.sourceOrigin, "iPhone")

        let aliceNotes = try store.personNotes(for: aliceID)
        XCTAssertEqual(aliceNotes.map(\.id), [noteID])
        XCTAssertEqual(try store.workspaceIDs(for: aliceID), [wsID])

        let aliceHandles = try store.identities(for: aliceID)
        XCTAssertTrue(aliceHandles.contains(where: { $0.platform == "X" && $0.identifier == "@alice_manual" }))
        XCTAssertTrue(aliceHandles.contains(where: { $0.platform == "Email" && $0.identifier == "alice@example.com" }))
        XCTAssertTrue(aliceHandles.contains(where: { $0.platform == "LinkedIn" && $0.identifier == "alice-j" }))

        // Local avatar cached without bloating CloudKit
        let avatars = try store.appleContactAvatarsByPerson()
        XCTAssertEqual(avatars[aliceID], avatarBytes)

        // Newly created contact has apple_contacts provenance
        let clara = try XCTUnwrap(try store.people().first(where: { $0.name == "Clara Lee" }))
        XCTAssertEqual(clara.source, .appleContacts)
        XCTAssertEqual(clara.sourceOrigin, "iPhone")

        // Cross-device dedup: syncing from Mac with a DIFFERENT deviceContactID auto-links to Clara
        let macContact = AppleContactRecord(
            id: "mac-different-cn-id",
            displayName: "Clara Lee",
            phoneNumbers: ["(212) 555-0188"]
        )
        let macPlan = AppleContactsSyncPlanner.plan(
            contacts: [macContact],
            existingPeople: try store.people(),
            identitiesByPerson: try store.identitiesByPerson(),
            existingLinks: [:], // simulate fresh second device with no local links
            scope: .all
        )
        XCTAssertEqual(macPlan.autoLinked.count, 1)
        XCTAssertEqual(macPlan.autoLinked.first?.existingPerson.id, clara.id)
        XCTAssertTrue(macPlan.newContacts.isEmpty)
    }

    func testLosslessMergePersonCombinesAllDataAndEmitsTombstone() throws {
        let store = try makeStore()
        let runID = try store.startRun(at: 1_700_000_000)
        let obs1 = try recordAlert(store: store, runID: runID, eventID: "e1", app: "Messages", title: "Alex")
        let obs2 = try recordAlert(store: store, runID: runID, eventID: "e2", app: "WhatsApp", title: "Alex C")

        let manualID = try store.createPerson(name: "Alex")
        let syncedID = try store.createPerson(name: "Alex Chen")
        let ws1 = try store.createWorkspace(name: "Friends")
        let ws2 = try store.createWorkspace(name: "Work")

        try store.link(obs1, to: manualID)
        try store.link(obs2, to: syncedID)
        try store.setWorkspaceMembership(person: manualID, workspace: ws1, isMember: true)
        try store.setWorkspaceMembership(person: syncedID, workspace: ws2, isMember: true)
        try store.addIdentity(person: manualID, platform: "Messages", identifier: "+1 415-555-0100")
        try store.addIdentity(person: syncedID, platform: "Email", identifier: "alex@example.com")
        _ = try store.addPersonNote(person: manualID, title: "Note 1", body: "Manual note", at: 1_700_000_001)
        _ = try store.addPersonNote(person: syncedID, title: "Note 2", body: "Synced note", at: 1_700_000_002)

        // Self-merge rejected
        XCTAssertThrowsError(try store.mergePerson(sourceID: manualID, intoTargetID: manualID))

        // Merge syncedID into manualID
        try store.mergePerson(sourceID: syncedID, intoTargetID: manualID, at: 1_700_000_010)

        let remainingPeople = try store.people()
        XCTAssertEqual(remainingPeople.map(\.id), [manualID])
        XCTAssertEqual(try store.workspaceIDs(for: manualID), [ws1, ws2])
        XCTAssertEqual(try store.personNotes(for: manualID).count, 2)
        XCTAssertEqual(try store.identities(for: manualID).count, 2)
        XCTAssertEqual(try store.inbox(InboxQuery(scope: .person(manualID))).count, 2)
    }

    func testDisconnectRemovesOnlyUntouchedAppleContacts() throws {
        let store = try makeStore()
        let runID = try store.startRun(at: 1_700_000_000)
        let obsID = try recordAlert(store: store, runID: runID, eventID: "e1", app: "Messages", title: "Dana")

        let contacts = [
            AppleContactRecord(id: "cn-1", displayName: "Dana Active", phoneNumbers: ["+1 555-111-2222"]),
            AppleContactRecord(id: "cn-2", displayName: "Evan Untouched", phoneNumbers: ["+1 555-333-4444"]),
        ]
        let plan = AppleContactsSyncPlanner.plan(
            contacts: contacts,
            existingPeople: [],
            identitiesByPerson: [:],
            existingLinks: [:],
            scope: .all
        )
        try store.applyAppleContactsSync(plan: plan, originLabel: "Mac", at: 1_700_000_000)

        let dana = try XCTUnwrap(try store.people().first(where: { $0.name == "Dana Active" }))
        try store.link(obsID, to: dana.id)

        let disconnect = try store.disconnectAppleContacts(removeUntouched: true, at: 1_700_000_050)
        XCTAssertEqual(disconnect.unlinkedCount, 2)
        XCTAssertEqual(disconnect.removedUntouchedCount, 1)

        // Dana (linked to an alert) is preserved and converted to manual; Evan (untouched) was removed
        let remaining = try store.people()
        XCTAssertEqual(remaining.map(\.id), [dana.id])
        XCTAssertEqual(remaining.first?.source, .manual)
        XCTAssertTrue(try store.appleContactLinks().isEmpty)
    }

    func testMCPSearchPeopleExcludesUnlinkedAppleContactsByDefault() throws {
        let store = try makeStore()
        let runID = try store.startRun(at: 1_700_000_000)
        let obsID = try recordAlert(store: store, runID: runID, eventID: "e1", app: "Messages", title: "Grace")

        let manualID = try store.createPerson(name: "Manual Friend")
        let contacts = [
            AppleContactRecord(id: "cn-grace", displayName: "Grace Linked", phoneNumbers: ["+1 555-222-3333"]),
            AppleContactRecord(id: "cn-hidden", displayName: "Hidden Dentist", phoneNumbers: ["+1 555-444-5555"]),
        ]
        let plan = AppleContactsSyncPlanner.plan(
            contacts: contacts,
            existingPeople: try store.people(),
            identitiesByPerson: [:],
            existingLinks: [:],
            scope: .all
        )
        try store.applyAppleContactsSync(plan: plan, originLabel: "Mac", at: 1_700_000_000)
        let grace = try XCTUnwrap(try store.people().first(where: { $0.name == "Grace Linked" }))
        try store.link(obsID, to: grace.id)

        // Default policy: includeSyncedContacts == false
        var defaultPolicy = AgentReadPolicy.defaultSecure(enabled: true)
        defaultPolicy.allowedApps = ["Messages"]
        XCTAssertFalse(defaultPolicy.includeSyncedContacts)
        let mcpDefault = AgentMCPHandler(store: store, policyProvider: { defaultPolicy })
        let req = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"search_people","arguments":{}}}"#
        let respDefaultData = try XCTUnwrap(mcpDefault.handleMessageData(Data(req.utf8)))
        let respDefault = String(decoding: respDefaultData, as: UTF8.self)
        XCTAssertTrue(respDefault.contains("Manual Friend"))
        XCTAssertTrue(respDefault.contains("Grace Linked"))
        XCTAssertFalse(respDefault.contains("Hidden Dentist"))

        // Opt-in policy: includeSyncedContacts == true
        var optInPolicy = defaultPolicy
        optInPolicy.includeSyncedContacts = true
        let mcpOptIn = AgentMCPHandler(store: store, policyProvider: { optInPolicy })
        let respOptInData = try XCTUnwrap(mcpOptIn.handleMessageData(Data(req.utf8)))
        let respOptIn = String(decoding: respOptInData, as: UTF8.self)
        XCTAssertTrue(respOptIn.contains("Manual Friend"))
        XCTAssertTrue(respOptIn.contains("Grace Linked"))
        XCTAssertTrue(respOptIn.contains("Hidden Dentist"))
        _ = manualID
    }

    func testSelfHealingMigrationRepairsV17DatabaseMissingAppleContactsSchema() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-v17-repair-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let dbPath = dir.appendingPathComponent("capture.db").path

        // Create a valid store, then simulate a pre-existing v17 DB whose apple_contact_links table is missing.
        do {
            let initial = try CaptureStore(path: dbPath)
            try initial.execute("DROP TABLE apple_contact_links")
            XCTAssertFalse(try initial.tableExists("apple_contact_links"))
        }

        // Reopening must self-heal even though PRAGMA user_version is already 17.
        let repaired = try CaptureStore(path: dbPath)
        XCTAssertTrue(try repaired.tableExists("apple_contact_links"))

        let contact = AppleContactRecord(id: "cn-repair", displayName: "Repaired Contact", phoneNumbers: ["+1 555-999-0000"])
        let plan = AppleContactsSyncPlanner.plan(
            contacts: [contact],
            existingPeople: [],
            identitiesByPerson: [:],
            existingLinks: try repaired.appleContactLinks(),
            scope: .all
        )
        let result = try repaired.applyAppleContactsSync(plan: plan, originLabel: "Mac")
        XCTAssertEqual(result.createdCount, 1)
    }
}
