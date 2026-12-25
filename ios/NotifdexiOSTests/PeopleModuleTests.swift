import Foundation
import NotifdexCore
import UIKit
import XCTest
@testable import NotifdexiOS

@MainActor
final class PeopleModuleTests: XCTestCase {
    private var tempDir: URL!
    private var dbURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PeopleModuleTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        dbURL = tempDir.appendingPathComponent("ios-capture.db")
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    private func makeService() throws -> CaptureService {
        let store = try NotificationStore(databaseURL: dbURL)
        return CaptureService(store: store)
    }

    private static func makeSyntheticPNGData(color: UIColor = .systemTeal) -> Data {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8))
        let image = renderer.image { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        return image.pngData() ?? Data()
    }

    // MARK: - 1. Lazy People Map Computation (Zero Relationship Queries on Directory Load)

    func testDirectoryLoadPerformsZeroRelationshipSnapshotQueriesUntilMapRequested() async throws {
        let service = try makeService()
        _ = try service.ingest(IncomingNotificationPayload(
            app: "Messages",
            title: "Elena Vance",
            subtitle: nil,
            body: "See you at the standup",
            receivedAt: Date().addingTimeInterval(-120)
        ))
        let page = try await service.inboxRepository.fetchPage(limit: 10)
        let obsID = try XCTUnwrap(page.items.first?.id)
        let wsID = try await service.peopleRepository.createWorkspace(name: "Work")
        let personID = try await service.peopleRepository.createPerson(
            name: "Elena Vance",
            linking: obsID,
            workspaces: [wsID]
        )

        let peopleStore = PeopleStore(
            repository: service.peopleRepository,
            changeBus: service.changeBus,
            defaults: nil
        )

        service.coordinator.resetReadCounts()
        await peopleStore.activate()

        // Directory loaded cleanly without computing the Relationship Map graph.
        XCTAssertEqual(peopleStore.people.map(\.id), [personID])
        XCTAssertEqual(peopleStore.workspaces.map(\.id), [wsID])
        XCTAssertFalse(peopleStore.needsReload)
        XCTAssertNil(peopleStore.relationshipSnapshot)
        XCTAssertEqual(peopleStore.relationshipSnapshotLoadCount, 0)
        XCTAssertEqual(service.coordinator.readCountsSnapshot()[.people], 1)

        // Opening People Map lazily computes the relationship snapshot on demand.
        await peopleStore.loadRelationshipSnapshotIfNeeded()
        XCTAssertNotNil(peopleStore.relationshipSnapshot)
        XCTAssertEqual(peopleStore.relationshipSnapshotLoadCount, 1)
        XCTAssertEqual(peopleStore.relationshipNode(for: personID)?.interactionCount, 1)
        XCTAssertEqual(service.coordinator.readCountsSnapshot()[.people], 2)

        // Repeated call while clean is a no-op (zero extra SQLite reads).
        await peopleStore.loadRelationshipSnapshotIfNeeded()
        XCTAssertEqual(peopleStore.relationshipSnapshotLoadCount, 1)
        XCTAssertEqual(service.coordinator.readCountsSnapshot()[.people], 2)
    }

    // MARK: - 2. StoreChangeBus Dirty-Flag Reload Behavior

    func testInactiveStoreMarksDirtyWithoutQueryingAndRefreshesOnActivate() async throws {
        let service = try makeService()
        let peopleStore = PeopleStore(
            repository: service.peopleRepository,
            changeBus: service.changeBus,
            defaults: nil
        )

        // Wait for StoreChangeBus subscription to register.
        for _ in 0..<50 where service.changeBus.subscriberCount < 1 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }

        // Initial load while inactive clears needsReload.
        await peopleStore.loadDirectory()
        XCTAssertFalse(peopleStore.needsReload)
        XCTAssertTrue(peopleStore.people.isEmpty)

        // Unrelated domains must NOT mark PeopleStore dirty.
        service.coordinator.resetReadCounts()
        service.changeBus.publish([.inbox, .notes, .followUps])
        try? await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertFalse(peopleStore.needsReload)
        XCTAssertNil(service.coordinator.readCountsSnapshot()[.people])

        // Mutating People via repository while store is inactive marks dirty with zero UI reads.
        let createdID = try await service.peopleRepository.createPerson(name: "Marcus Chen")
        for _ in 0..<50 where !peopleStore.needsReload {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(peopleStore.needsReload)
        XCTAssertTrue(peopleStore.needsRelationshipReload)
        XCTAssertTrue(peopleStore.people.isEmpty)
        XCTAssertNil(service.coordinator.readCountsSnapshot()[.people])

        // Activating the tab performs the deferred directory reload and clears needsReload.
        await peopleStore.activate()
        XCTAssertFalse(peopleStore.needsReload)
        XCTAssertEqual(peopleStore.people.map(\.id), [createdID])
        XCTAssertNil(peopleStore.relationshipSnapshot)
        XCTAssertEqual(peopleStore.relationshipSnapshotLoadCount, 0)
        XCTAssertEqual(service.coordinator.readCountsSnapshot()[.people], 1)

        // While active, a subsequent .people bus event triggers an automatic refresh.
        let secondID = try await service.peopleRepository.createPerson(name: "Nadia Patel")
        for _ in 0..<80 where peopleStore.people.count < 2 {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(Set(peopleStore.people.map(\.id)), [createdID, secondID])
        XCTAssertFalse(peopleStore.needsReload)
        XCTAssertNil(peopleStore.relationshipSnapshot, "Active list refresh must not compute lazy Map snapshot")
    }

    // MARK: - 3. Async Apple Contacts 3-Tier Apply, Merge, Unlink & Disconnect

    func testAsyncAppleContactsThreeTierSyncMergeAndDisconnect() async throws {
        let service = try makeService()
        let peopleStore = PeopleStore(
            repository: service.peopleRepository,
            changeBus: service.changeBus,
            defaults: nil
        )
        await peopleStore.activate()

        // Existing person 1: matches Tier 1 (auto-link by email).
        let tier1Created = await peopleStore.createPerson(
            name: "Grace Hopper",
            identity: (platform: "Gmail", identifier: "grace@example.com")
        )
        let tier1PersonID = try XCTUnwrap(tier1Created)
        // Existing person 2: matches Tier 2 (name match only, explicit user decision required).
        let tier2Created = await peopleStore.createPerson(name: "Alan Turing")
        let tier2PersonID = try XCTUnwrap(tier2Created)
        // Add a note to Alan so he is considered "touched" during disconnect(removeUntouched: true).
        await peopleStore.addPersonNote(personID: tier2PersonID, title: "Context", body: "Met at conference")

        let avatarPNG = Self.makeSyntheticPNGData(color: .systemIndigo)
        let contacts = [
            // Tier 1: auto-link via email
            AppleContactRecord(
                id: "cn-tier1",
                displayName: "Grace Hopper",
                phoneNumbers: ["+14155550101"],
                emailAddresses: ["grace@example.com"],
                thumbnailImageData: avatarPNG
            ),
            // Tier 2: name-only match
            AppleContactRecord(
                id: "cn-tier2",
                displayName: "Alan Turing",
                phoneNumbers: ["+14155550102"],
                emailAddresses: ["alan@example.com"]
            ),
            // Tier 3: brand-new contact (untouched after import)
            AppleContactRecord(
                id: "cn-tier3",
                displayName: "Katherine Johnson",
                phoneNumbers: ["+14155550103"],
                emailAddresses: ["katherine@example.com"],
                thumbnailImageData: avatarPNG
            ),
        ]

        let existingLinks = await peopleStore.fetchAppleContactLinks()
        let plan = AppleContactsSyncPlanner.plan(
            contacts: contacts,
            existingPeople: peopleStore.people,
            identitiesByPerson: peopleStore.identitiesByPerson,
            existingLinks: existingLinks,
            frequentSenders: peopleStore.frequentUnlinkedSenders,
            scope: .all
        )

        XCTAssertEqual(plan.autoLinked.count, 1)
        XCTAssertEqual(plan.nameMatches.count, 1)
        XCTAssertEqual(plan.newContacts.count, 1)

        let nameMatchID = try XCTUnwrap(plan.nameMatches.first?.id)
        let applyResult = await peopleStore.applyAppleContactsSync(
            plan: plan,
            includedAutoLinkIDs: Set(plan.autoLinked.map(\.id)),
            nameMatchDecisions: [nameMatchID: .merge(intoPersonID: tier2PersonID)],
            includedNewContactIDs: Set(plan.newContacts.map(\.id))
        )

        XCTAssertNotNil(applyResult)
        XCTAssertTrue(peopleStore.appleContactsSyncStatus.isConnected)
        XCTAssertEqual(peopleStore.appleContactsSyncStatus.linkedCount, 3)
        XCTAssertEqual(peopleStore.people.count, 3)

        // Avatar loads lazily off main thread for synced contact.
        let tier1Avatar = await peopleStore.avatarCache.image(for: tier1PersonID)
        XCTAssertNotNil(tier1Avatar)

        // Unlinking Tier 1 clears its link and invalidates cached avatar.
        await peopleStore.unlinkAppleContact(for: tier1PersonID)
        XCTAssertNil(peopleStore.avatarCache.cachedImage(for: tier1PersonID))
        let linksAfterUnlink = await peopleStore.fetchAppleContactLinks()
        XCTAssertEqual(linksAfterUnlink.count, 2)

        // Manual merge combines a newly created duplicate into Tier 1 cleanly.
        let duplicateCreated = await peopleStore.createPerson(name: "Grace H.")
        let duplicateID = try XCTUnwrap(duplicateCreated)
        await peopleStore.addPersonNote(personID: duplicateID, title: "Note", body: "Transferred on merge")
        await peopleStore.mergePerson(sourceID: duplicateID, intoTargetID: tier1PersonID)
        XCTAssertFalse(peopleStore.people.contains(where: { $0.id == duplicateID }))
        let mergedProfile = try await peopleStore.fetchPersonProfile(personID: tier1PersonID)
        XCTAssertTrue(mergedProfile.notes.contains(where: { $0.body == "Transferred on merge" }))

        // Disconnect with removeUntouched: true removes Katherine (untouched) while preserving Alan (has note) & Grace.
        let disconnectResult = await peopleStore.disconnectAppleContacts(removeUntouched: true)
        XCTAssertEqual(disconnectResult?.removedUntouchedCount, 1)
        XCTAssertFalse(peopleStore.appleContactsSyncStatus.isConnected)
        XCTAssertEqual(Set(peopleStore.people.map(\.id)), [tier1PersonID, tier2PersonID])
        XCTAssertNil(peopleStore.avatarCache.cachedImage(for: tier1PersonID))
    }

    // MARK: - 4. Async Per-Person Profile Loading

    func testFetchPersonProfileLoadsWorkspacesHandlesNotesAndAlertsForSinglePerson() async throws {
        let service = try makeService()
        let peopleStore = PeopleStore(
            repository: service.peopleRepository,
            changeBus: service.changeBus,
            defaults: nil
        )

        _ = try service.ingest(IncomingNotificationPayload(
            app: "Messages",
            title: "Devon Brooks",
            subtitle: nil,
            body: "Design review moved to 3pm",
            receivedAt: Date().addingTimeInterval(-180)
        ))
        let page = try await service.inboxRepository.fetchPage(limit: 10)
        let obsID = try XCTUnwrap(page.items.first?.id)
        let wsCreated = await peopleStore.createWorkspace(name: "Design")
        let wsID = try XCTUnwrap(wsCreated)
        let personCreated = await peopleStore.createPerson(
            name: "Devon Brooks",
            linking: obsID,
            workspaces: [wsID],
            identity: (platform: "Slack", identifier: "@devon"),
            rememberMatch: true
        )
        let personID = try XCTUnwrap(personCreated)
        await peopleStore.addPersonNote(personID: personID, title: "Role", body: "Staff Product Designer")

        let detail = try await peopleStore.fetchPersonProfile(personID: personID)
        XCTAssertEqual(detail.workspaces.map(\.id), [wsID])
        XCTAssertEqual(detail.identities.map(\.identifier), ["@devon"])
        XCTAssertEqual(detail.notes.count, 1)
        XCTAssertEqual(detail.alerts.count, 1)
        XCTAssertEqual(detail.alerts.first?.primary.title, "Devon Brooks")
    }

    // MARK: - 5. Issue #419 Regressions: List-Mode Activity Metadata, Toggle Pin, and Live Capture Invalidation

    func testListModeDirectoryShowsActivityMetadataWorkspacePillsAndRecentOrderWithoutMapSnapshot() async throws {
        let service = try makeService()
        let olderTime = Date().addingTimeInterval(-3600)
        let newerTime = Date().addingTimeInterval(-60)

        _ = try service.ingest(IncomingNotificationPayload(
            app: "Messages",
            title: "Elena Vance",
            subtitle: nil,
            body: "Older check-in",
            receivedAt: olderTime
        ))
        _ = try service.ingest(IncomingNotificationPayload(
            app: "Mail",
            title: "Marcus Chen",
            subtitle: nil,
            body: "Latest update",
            receivedAt: newerTime
        ))

        let page = try await service.inboxRepository.fetchPage(limit: 10)
        let elenaObs = try XCTUnwrap(page.items.first(where: { $0.primary.title == "Elena Vance" })?.id)
        let marcusObs = try XCTUnwrap(page.items.first(where: { $0.primary.title == "Marcus Chen" })?.id)

        let workWS = try await service.peopleRepository.createWorkspace(name: "Work")
        let elenaID = try await service.peopleRepository.createPerson(
            name: "Elena Vance",
            linking: elenaObs,
            workspaces: [workWS]
        )
        let marcusID = try await service.peopleRepository.createPerson(
            name: "Marcus Chen",
            linking: marcusObs,
            workspaces: [workWS]
        )
        try await service.peopleRepository.setRelationshipProfile(
            for: elenaID,
            pinned: true,
            manualRing: .veryFrequent,
            category: "Founder",
            excludedFromNetwork: false
        )

        let peopleStore = PeopleStore(
            repository: service.peopleRepository,
            changeBus: service.changeBus,
            defaults: nil
        )
        await peopleStore.activate()

        // Strictly lazy Map: zero relationship snapshot queries on List load.
        XCTAssertNil(peopleStore.relationshipSnapshot)
        XCTAssertEqual(peopleStore.relationshipSnapshotLoadCount, 0)

        // List mode immediately populates pinned, category, workspaces, lastInteractionAt, and topApp.
        let alphaSections = peopleStore.peopleDirectorySections
        XCTAssertEqual(alphaSections.first?.isPinnedSection, true)
        let elenaEntry = try XCTUnwrap(alphaSections.flatMap(\.entries).first(where: { $0.person.id == elenaID }))
        XCTAssertTrue(elenaEntry.pinned)
        XCTAssertEqual(elenaEntry.category, "Founder")
        XCTAssertEqual(elenaEntry.workspaceNames, ["Work"])
        XCTAssertEqual(elenaEntry.topApp, "Messages")
        XCTAssertNotNil(elenaEntry.lastInteractionAt)
        XCTAssertGreaterThanOrEqual(elenaEntry.interactionCount, 1)

        let marcusEntry = try XCTUnwrap(alphaSections.flatMap(\.entries).first(where: { $0.person.id == marcusID }))
        XCTAssertEqual(marcusEntry.topApp, "Mail")
        XCTAssertEqual(marcusEntry.workspaceNames, ["Work"])
        XCTAssertNotNil(marcusEntry.lastInteractionAt)

        // Recently Active ordering and Active filter work in List mode without Map.
        peopleStore.directoryOrder = .recentActivity
        peopleStore.directoryFilter = .active
        let recentSections = peopleStore.peopleDirectorySections
        XCTAssertEqual(recentSections.map(\.title), ["Pinned", "Recent"])
        XCTAssertEqual(recentSections[0].entries.map(\.person.id), [elenaID])
        XCTAssertEqual(recentSections[1].entries.map(\.person.id), [marcusID])
        XCTAssertNil(peopleStore.relationshipSnapshot)
    }

    func testTogglePinInListModePreservesCategoryAndManualRingWithoutMapSnapshot() async throws {
        let service = try makeService()
        let personID = try await service.peopleRepository.createPerson(name: "Nadia Patel")
        try await service.peopleRepository.setRelationshipProfile(
            for: personID,
            pinned: false,
            manualRing: .frequent,
            category: "Mentor",
            excludedFromNetwork: false
        )

        let peopleStore = PeopleStore(
            repository: service.peopleRepository,
            changeBus: service.changeBus,
            defaults: nil
        )
        await peopleStore.activate()
        XCTAssertNil(peopleStore.relationshipSnapshot)

        // Pin from List mode without opening Map.
        await peopleStore.togglePinPerson(personID)
        let afterPin = try await peopleStore.fetchPersonProfile(personID: personID).relationshipProfile
        XCTAssertTrue(afterPin.pinned)
        XCTAssertEqual(afterPin.category, "Mentor")
        XCTAssertEqual(afterPin.manualRing, .frequent)

        // Unpin from List mode without opening Map.
        await peopleStore.togglePinPerson(personID)
        let afterUnpin = try await peopleStore.fetchPersonProfile(personID: personID).relationshipProfile
        XCTAssertFalse(afterUnpin.pinned)
        XCTAssertEqual(afterUnpin.category, "Mentor")
        XCTAssertEqual(afterUnpin.manualRing, .frequent)
        XCTAssertNil(peopleStore.relationshipSnapshot)
    }

    func testAutoLinkedCaptureInvalidatesPeopleStoreAndBumpsProfileRevision() async throws {
        let service = try makeService()
        let t1 = Date().addingTimeInterval(-300)
        let t2 = Date().addingTimeInterval(-30)

        _ = try service.ingest(IncomingNotificationPayload(
            app: "Messages",
            title: "Jordan Kim",
            subtitle: nil,
            body: "First message",
            receivedAt: t1
        ))
        let page = try await service.inboxRepository.fetchPage(limit: 10)
        let obsID = try XCTUnwrap(page.items.first?.id)
        let personID = try await service.peopleRepository.createPerson(
            name: "Jordan Kim",
            linking: obsID,
            rememberMatch: true
        )

        let peopleStore = PeopleStore(
            repository: service.peopleRepository,
            changeBus: service.changeBus,
            defaults: nil
        )
        for _ in 0..<50 where service.changeBus.subscriberCount < 1 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }

        await peopleStore.activate()
        let initialRevision = peopleStore.profileRevision

        // Capture a second notification that auto-links to Jordan Kim via the saved match rule.
        _ = try service.ingest(IncomingNotificationPayload(
            app: "Messages",
            title: "Jordan Kim",
            subtitle: nil,
            body: "Follow-up message",
            receivedAt: t2
        ))

        for _ in 0..<80 where peopleStore.profileRevision <= initialRevision {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        XCTAssertGreaterThan(peopleStore.profileRevision, initialRevision)
        let detail = try await peopleStore.fetchPersonProfile(personID: personID)
        XCTAssertEqual(detail.alerts.count, 2)
        XCTAssertNil(peopleStore.relationshipSnapshot)
    }

    func testFetchPersonProfileIsolatesSubQueryFailureWithoutZeroingLinkedAlerts() async throws {
        let service = try makeService()
        _ = try service.ingest(IncomingNotificationPayload(
            app: "Messages",
            title: "Samira Rao",
            subtitle: nil,
            body: "Dinner at 7?",
            receivedAt: Date().addingTimeInterval(-90)
        ))
        let page = try await service.inboxRepository.fetchPage(limit: 10)
        let obsID = try XCTUnwrap(page.items.first?.id)
        let personID = try await service.peopleRepository.createPerson(
            name: "Samira Rao",
            linking: obsID
        )
        let linkedAlerts = try service.hybridAlerts(for: personID)
        XCTAssertEqual(linkedAlerts.count, 1)

        struct SyntheticQueryError: LocalizedError {
            var errorDescription: String? { "simulated sub-query failure" }
        }

        let detail = PeopleRepository.buildPersonProfile(
            personID: personID,
            workspaces: { throw SyntheticQueryError() },
            identities: { [] },
            matchRules: { [] },
            notes: { throw SyntheticQueryError() },
            alerts: { linkedAlerts },
            relationshipProfile: { RelationshipProfile(personID: personID, pinned: true, category: "Friend") }
        )

        XCTAssertEqual(detail.alerts.count, 1)
        XCTAssertEqual(detail.alerts.first?.primary.title, "Samira Rao")
        XCTAssertTrue(detail.relationshipProfile.pinned)
        XCTAssertEqual(detail.relationshipProfile.category, "Friend")
        XCTAssertEqual(detail.loadErrors.count, 2)
    }

    // MARK: - 6. Issue #428 Regressions: Profile Foreground Refresh & Handle Auto-Link Backfill

    func testBackgroundShortcutsCaptureBumpsProfileRevisionAndReloadsActivePeopleStoreOnForeground() async throws {
        let service = try makeService()
        let t1 = Date(timeIntervalSince1970: 1_766_600_000)
        _ = try service.ingest(IncomingNotificationPayload(
            app: "Messages",
            title: "Jordan Kim",
            subtitle: nil,
            body: "Initial message",
            receivedAt: t1
        ))
        let firstPage = try await service.inboxRepository.fetchPage(limit: 10)
        let obsID = try XCTUnwrap(firstPage.items.first?.id)
        let personID = try await service.peopleRepository.createPerson(
            name: "Jordan Kim",
            linking: obsID,
            rememberMatch: true
        )

        let dependencies = AppDependencies(service: service, isScreenshotDemo: true)
        await dependencies.peopleStore.activate()
        XCTAssertEqual(dependencies.peopleStore.directorySummariesByPerson[personID]?.interactionCount, 1)
        let revisionBeforeBackground = dependencies.peopleStore.profileRevision

        // App goes to background while PersonProfileView is open (People tab stays active).
        dependencies.handleScenePhase(.background)

        // Shortcuts captures a second alert in another process while backgrounded.
        _ = try service.coreStore.recordDirectObservation(
            sourceID: "ios-shortcuts",
            originDeviceID: "ios-test-device",
            appLabel: "Messages",
            title: "Jordan Kim",
            subtitle: "",
            body: "Captured in background",
            capturedAt: t1.timeIntervalSince1970 + 60,
            origin: .iphone,
            channel: .iosShortcuts,
            dedupWindowSeconds: 0
        )
        dependencies.handleDarwinChangeNotification(isForeground: false)

        // markNeedsReload() must bump profileRevision so open PersonProfileView invalidates immediately.
        XCTAssertTrue(dependencies.peopleStore.needsReload)
        XCTAssertGreaterThan(
            dependencies.peopleStore.profileRevision,
            revisionBeforeBackground,
            "markNeedsReload() must increment profileRevision so open PersonProfileView refreshes"
        )

        // Foregrounding reloads the active PeopleStore automatically.
        dependencies.handleScenePhase(.active)
        let deadline = DispatchTime.now().uptimeNanoseconds + 3_000_000_000
        while DispatchTime.now().uptimeNanoseconds < deadline,
              dependencies.peopleStore.needsReload || (dependencies.peopleStore.directorySummariesByPerson[personID]?.interactionCount ?? 0) < 2 {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        XCTAssertFalse(dependencies.peopleStore.needsReload)
        XCTAssertEqual(dependencies.peopleStore.directorySummariesByPerson[personID]?.interactionCount, 2)
        let detail = try await dependencies.peopleStore.fetchPersonProfile(personID: personID)
        XCTAssertEqual(detail.alerts.count, 2)
    }

    func testEnablingHandleAutoLinkBackfillsExistingMatchingAlerts() async throws {
        let service = try makeService()
        _ = try service.ingest(IncomingNotificationPayload(
            app: "Messages",
            title: "+1 (415) 555-0192",
            subtitle: nil,
            body: "Existing message before handle auto-link",
            receivedAt: Date(timeIntervalSince1970: 1_766_601_000)
        ))

        let peopleStore = PeopleStore(
            repository: service.peopleRepository,
            changeBus: service.changeBus,
            defaults: nil
        )
        await peopleStore.activate()

        let created = await peopleStore.createPerson(name: "Maya Lin")
        let personID = try XCTUnwrap(created)
        let initialProfile = try await peopleStore.fetchPersonProfile(personID: personID)
        XCTAssertTrue(initialProfile.alerts.isEmpty)

        // Enabling Auto-Link on a handle with default iOS backfill links existing matching alerts immediately.
        await peopleStore.addPersonMatchRule(
            personID: personID,
            app: "Messages",
            title: "+14155550192"
        )

        let detail = try await peopleStore.fetchPersonProfile(personID: personID)
        XCTAssertEqual(detail.alerts.count, 1)
        XCTAssertEqual(detail.alerts.first?.primary.body, "Existing message before handle auto-link")
        XCTAssertEqual(peopleStore.directorySummariesByPerson[personID]?.interactionCount, 1)

        // Adding a handle with createMatchRule: true also backfills existing alerts by default on iOS.
        _ = try await service.settingsSyncRepository.enableOrAddApp(named: "WhatsApp")
        _ = try service.ingest(IncomingNotificationPayload(
            app: "WhatsApp",
            title: "\u{200E}Maya Lin\u{200E}",
            subtitle: nil,
            body: "Existing WhatsApp message",
            receivedAt: Date(timeIntervalSince1970: 1_766_601_100)
        ))
        await peopleStore.addIdentity(
            personID: personID,
            platform: "WhatsApp",
            identifier: "Maya Lin",
            createMatchRule: true
        )
        let detailAfterHandle = try await peopleStore.fetchPersonProfile(personID: personID)
        XCTAssertEqual(detailAfterHandle.alerts.count, 2)
        XCTAssertEqual(peopleStore.directorySummariesByPerson[personID]?.interactionCount, 2)
    }

    func testCancelledViewTaskDuringLoadDirectoryDoesNotLeavePeopleStoreEmpty() async throws {
        let service = try makeService()
        let personID = try await service.peopleRepository.createPerson(name: "Elena Vance")

        let peopleStore = PeopleStore(
            repository: service.peopleRepository,
            changeBus: service.changeBus,
            defaults: nil
        )

        // Simulate a SwiftUI sheet/view .task calling loadDirectory() and being cancelled mid-flight.
        let cancelledViewTask = Task { @MainActor in
            await peopleStore.loadDirectory()
        }
        cancelledViewTask.cancel()
        await cancelledViewTask.value

        // Switching to the People tab afterward must still populate the directory reliably.
        peopleStore.setActive(true)
        let deadline = DispatchTime.now().uptimeNanoseconds + 3_000_000_000
        while DispatchTime.now().uptimeNanoseconds < deadline,
              !peopleStore.hasCompletedInitialLoad || peopleStore.people.isEmpty {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        XCTAssertTrue(peopleStore.hasCompletedInitialLoad)
        XCTAssertEqual(peopleStore.people.map(\.id), [personID])
    }
}
