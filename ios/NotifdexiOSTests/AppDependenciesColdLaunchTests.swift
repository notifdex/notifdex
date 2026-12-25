import Foundation
import NotifdexCore
import XCTest
@testable import NotifdexiOS

/// Verifies Phase 4 (#406) cold-launch isolation:
/// Cold launching `AppDependencies` onto the Inbox tab triggers ONLY Inbox queries and
/// executes 0 queries against People, Today/Calendar, Notes, Settings, or Execution Logs.
final class AppDependenciesColdLaunchTests: XCTestCase {
    private var tempDir: URL!
    private var dbURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDependenciesColdLaunchTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        dbURL = tempDir.appendingPathComponent("ios-capture.db")
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    @MainActor
    func testColdLaunchOnInboxTriggersZeroQueriesOnOtherDomains() async throws {
        let legacyStore = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: legacyStore)

        // Seed data across every domain so non-empty tables exist.
        _ = try service.ingest(IncomingNotificationPayload(
            app: "Messages",
            title: "Maya Lin",
            subtitle: nil,
            body: "Cold launch isolation check",
            receivedAt: Date(timeIntervalSince1970: 1_766_500_000)
        ))
        _ = try service.createWorkspace(name: "Work")
        _ = try service.createPerson(name: "Maya Lin")
        try service.savePersonalNote(folderID: nil, title: "Private Note", body: "Should not load on cold launch")

        // Reset instrumentation before constructing AppDependencies.
        service.coordinator.resetReadCounts()

        let dependencies = AppDependencies(service: service, isScreenshotDemo: true)
        // Construction alone must perform 0 SQLite queries across all domains.
        XCTAssertTrue(
            service.coordinator.readCountsSnapshot().isEmpty,
            "AppDependencies.init must perform zero eager SQLite queries; got: \(service.coordinator.readCountsSnapshot())"
        )

        // Cold launch lands on Inbox tab: activate only inboxStore.
        dependencies.inboxStore.setActive(true)
        await dependencies.inboxStore.reloadAsync()

        XCTAssertEqual(dependencies.inboxStore.items.count, 1)

        let counts = service.coordinator.readCountsSnapshot()
        XCTAssertGreaterThan(counts[.inbox] ?? 0, 0, "Inbox tab should query InboxRepository")
        XCTAssertEqual(counts[.people] ?? 0, 0, "Cold launch on Inbox must trigger 0 People queries")
        XCTAssertEqual(counts[.followUps] ?? 0, 0, "Cold launch on Inbox must trigger 0 Today follow-up queries")
        XCTAssertEqual(counts[.calendar] ?? 0, 0, "Cold launch on Inbox must trigger 0 Calendar queries")
        XCTAssertEqual(counts[.notes] ?? 0, 0, "Cold launch on Inbox must trigger 0 Notes queries")
        XCTAssertEqual(counts[.settings] ?? 0, 0, "Cold launch on Inbox must trigger 0 Settings queries")
        XCTAssertEqual(counts[.logs] ?? 0, 0, "Cold launch on Inbox must trigger 0 Execution Log queries")
        XCTAssertEqual(counts[.storage] ?? 0, 0, "Cold launch on Inbox must trigger 0 Storage queries")

        // Switching to Notes activates only Notes without touching People or Today.
        dependencies.inboxStore.setActive(false)
        dependencies.notesStore.setActive(true)
        await dependencies.notesStore.reload()

        let afterNotes = service.coordinator.readCountsSnapshot()
        XCTAssertGreaterThan(afterNotes[.notes] ?? 0, 0)
        XCTAssertEqual(afterNotes[.people] ?? 0, 0)
        XCTAssertEqual(afterNotes[.followUps] ?? 0, 0)
        XCTAssertEqual(afterNotes[.logs] ?? 0, 0)
    }

    @MainActor
    func testMutationsAcrossInboxPeopleAndNotesTriggerAutoSyncAndPeopleForwardsToast() async throws {
        let legacyStore = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: legacyStore)
        _ = try service.ingest(IncomingNotificationPayload(
            app: "Messages",
            title: "Alex Rivera",
            subtitle: nil,
            body: "Wiring regression test",
            receivedAt: Date(timeIntervalSince1970: 1_766_500_100)
        ))

        let dependencies = AppDependencies(service: service, isScreenshotDemo: true)
        XCTAssertFalse(dependencies.inboxStore.hasCompletedInitialLoad)

        // Inbox load sets hasCompletedInitialLoad and populates items.
        dependencies.inboxStore.setActive(true)
        await dependencies.inboxStore.reloadAsync()
        XCTAssertTrue(dependencies.inboxStore.hasCompletedInitialLoad)
        let item = try XCTUnwrap(dependencies.inboxStore.items.first)

        // 1. Inbox mutation triggers .localEdit auto-sync.
        var inboxMutationCount = 0
        let isolatedInbox = InboxStore(
            repository: service.inboxRepository,
            changeBus: service.changeBus,
            defaults: nil,
            onLocalMutation: { inboxMutationCount += 1 }
        )
        isolatedInbox.toggleFlag(item.primary)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(inboxMutationCount, 1, "InboxStore mutation must invoke onLocalMutation")

        // Verify AppDependencies wired InboxStore -> triggerAutoSync(.localEdit).
        dependencies.inboxStore.toggleRead(item.primary)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertTrue(dependencies.triggeredAutoSyncReasons.contains(.localEdit))

        // 2. PeopleStore mutation invokes onLocalMutation AND forwards toast via onToast.
        var peopleToast: String?
        var peopleMutationCount = 0
        let isolatedPeople = PeopleStore(
            repository: service.peopleRepository,
            changeBus: service.changeBus,
            defaults: nil,
            onToast: { peopleToast = $0 },
            onLocalMutation: { peopleMutationCount += 1 }
        )
        _ = await isolatedPeople.createPerson(name: "Samira Patel")
        XCTAssertEqual(peopleToast, "Added Samira Patel")
        XCTAssertEqual(peopleMutationCount, 1)

        // Verify AppDependencies wired PeopleStore toast & sync trigger.
        let countBeforePeople = dependencies.triggeredAutoSyncReasons.count
        _ = await dependencies.peopleStore.createPerson(name: "Jordan Kim")
        XCTAssertEqual(dependencies.toastMessage, "Added Jordan Kim")
        XCTAssertEqual(dependencies.triggeredAutoSyncReasons.dropFirst(countBeforePeople).last, .localEdit)

        // 3. NotesStore mutation invokes onLocalMutation.
        var notesMutationCount = 0
        let isolatedNotes = NotesStore(
            repository: service.notesRepository,
            changeBus: service.changeBus,
            onLocalMutation: { notesMutationCount += 1 }
        )
        await isolatedNotes.savePersonalNote(folderID: nil, title: "Sync check", body: "Hello")
        XCTAssertEqual(notesMutationCount, 1, "NotesStore save must invoke onLocalMutation")
        let savedNote = try XCTUnwrap(try service.personalNotes().first)
        await isolatedNotes.deletePersonalNote(savedNote.id)
        XCTAssertEqual(notesMutationCount, 2, "NotesStore delete must invoke onLocalMutation")

        // Verify AppDependencies wired NotesStore -> triggerAutoSync(.localEdit).
        let countBeforeNotes = dependencies.triggeredAutoSyncReasons.count
        await dependencies.notesStore.savePersonalNote(folderID: nil, title: "AppDeps note", body: "Body")
        XCTAssertEqual(dependencies.triggeredAutoSyncReasons.dropFirst(countBeforeNotes).last, .localEdit)
    }

    @MainActor
    func testSceneActiveHydratesSyncFlagsAndConfiguresAutoSyncWhileInitDoesZeroReads() async throws {
        let legacyStore = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: legacyStore)

        // Pair local device and set capture paused before cold launch.
        try await service.settingsSyncRepository.enableAndPairLocalSync(displayName: "Test iPhone")
        try await service.settingsSyncRepository.setAutoSyncEnabled(true)
        _ = try await service.settingsSyncRepository.updateSettings { $0.paused = true }

        // Reset read counts right before cold-launch construction.
        service.coordinator.resetReadCounts()
        let dependencies = AppDependencies(service: service, isScreenshotDemo: false)

        // AppDependencies.init must still perform 0 SQLite reads.
        XCTAssertTrue(
            service.coordinator.readCountsSnapshot().isEmpty,
            "AppDependencies.init must perform zero eager SQLite queries; got: \(service.coordinator.readCountsSnapshot())"
        )
        XCTAssertFalse(dependencies.settingsStore.isSyncPaired)
        XCTAssertFalse(dependencies.peopleStore.isSyncPaired)

        // Activating the scene hydrates sync/capture flags off-main-thread and configures auto-sync.
        dependencies.handleScenePhase(.active)
        await dependencies.awaitSceneActivation()

        XCTAssertTrue(dependencies.settingsStore.isSyncPaired, "Scene activation must hydrate isSyncPaired")
        XCTAssertTrue(dependencies.settingsStore.autoSyncEnabled, "Scene activation must hydrate autoSyncEnabled")
        XCTAssertTrue(dependencies.settingsStore.settings.paused, "Scene activation must hydrate settings.paused")
        XCTAssertTrue(dependencies.peopleStore.isSyncPaired, "PeopleStore.isSyncPaired must stay in sync")
        XCTAssertEqual(dependencies.lastConfiguredAutoSync?.paired, true)
        XCTAssertTrue(dependencies.triggeredAutoSyncReasons.contains(.foreground))

        // Verify lightweight sync hydration did not touch inbox, people, notes, logs, or storage domains.
        let counts = service.coordinator.readCountsSnapshot()
        XCTAssertGreaterThan(counts[.sync] ?? 0, 0)
        XCTAssertEqual(counts[.inbox] ?? 0, 0)
        XCTAssertEqual(counts[.people] ?? 0, 0)
        XCTAssertEqual(counts[.notes] ?? 0, 0)
        XCTAssertEqual(counts[.logs] ?? 0, 0)
        XCTAssertEqual(counts[.storage] ?? 0, 0)
    }

    @MainActor
    func testBackgroundDarwinNotificationMarksDirtyAndSceneActiveReloadsActiveStore() async throws {
        let legacyStore = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: legacyStore)

        _ = try service.ingest(IncomingNotificationPayload(
            app: "Messages",
            title: "Maya Lin",
            subtitle: nil,
            body: "First alert before backgrounding",
            receivedAt: Date(timeIntervalSince1970: 1_766_500_200)
        ))

        let dependencies = AppDependencies(service: service, isScreenshotDemo: true)
        dependencies.inboxStore.setActive(true)
        await dependencies.inboxStore.reloadAsync()
        XCTAssertEqual(dependencies.inboxStore.items.count, 1)
        XCTAssertFalse(dependencies.inboxStore.needsReload)

        // Transition app to background while Inbox tab remains selected (isActive == true).
        dependencies.handleScenePhase(.background)
        service.coordinator.resetReadCounts()

        // Simulate a Shortcuts capture arriving in another process while the app is backgrounded.
        _ = try service.coreStore.recordDirectObservation(
            sourceID: "ios-shortcuts",
            originDeviceID: "ios-test-device",
            appLabel: "Messages",
            title: "Alex Rivera",
            subtitle: "",
            body: "Captured while backgrounded",
            capturedAt: 1_766_500_300,
            origin: .iphone,
            channel: .iosShortcuts,
            dedupWindowSeconds: 0
        )
        dependencies.handleDarwinChangeNotification(isForeground: false)

        // Affected stores must be marked dirty without executing background SQLite reads.
        XCTAssertTrue(dependencies.inboxStore.needsReload)
        XCTAssertTrue(dependencies.peopleStore.needsReload)
        XCTAssertTrue(dependencies.settingsStore.isDirty)
        XCTAssertNil(
            service.coordinator.readCountsSnapshot()[.inbox],
            "Background Darwin notification must mark stores dirty without triggering background SQLite reads"
        )
        XCTAssertEqual(dependencies.inboxStore.items.count, 1)

        // Foregrounding the scene must reload the active dirty InboxStore automatically.
        dependencies.handleScenePhase(.active)

        let deadline = DispatchTime.now().uptimeNanoseconds + 3_000_000_000
        while DispatchTime.now().uptimeNanoseconds < deadline,
              dependencies.inboxStore.items.count < 2 || dependencies.inboxStore.needsReload {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        XCTAssertEqual(dependencies.inboxStore.items.count, 2)
        XCTAssertFalse(dependencies.inboxStore.needsReload)
        XCTAssertTrue(dependencies.inboxStore.hasCompletedInitialLoad)
    }

    @MainActor
    func testBackgroundFailedInitialLoadRecoversAutomaticallyOnSceneActive() async throws {
        let legacyStore = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: legacyStore)

        _ = try service.ingest(IncomingNotificationPayload(
            app: "Messages",
            title: "Samira Patel",
            subtitle: nil,
            body: "Should load after foreground recovery",
            receivedAt: Date(timeIntervalSince1970: 1_766_500_400)
        ))

        // Simulate a transient SQLITE_BUSY failure during prewarmed/background launch.
        service.coordinator.setReadErrorInjectorForTesting { domain in
            domain == .inbox ? NSError(domain: "SQLite", code: 5, userInfo: [NSLocalizedDescriptionKey: "database is locked"]) : nil
        }

        let dependencies = AppDependencies(service: service, isScreenshotDemo: true)
        dependencies.inboxStore.setActive(true)
        await dependencies.inboxStore.reloadAsync()

        XCTAssertTrue(dependencies.inboxStore.items.isEmpty)
        XCTAssertFalse(dependencies.inboxStore.hasCompletedInitialLoad)
        XCTAssertTrue(dependencies.inboxStore.needsReload)
        XCTAssertNotNil(dependencies.inboxStore.errorMessage)

        // Clear transient error and foreground the app — active store must recover automatically.
        service.coordinator.setReadErrorInjectorForTesting(nil)
        dependencies.handleScenePhase(.active)

        let deadline = DispatchTime.now().uptimeNanoseconds + 3_000_000_000
        while DispatchTime.now().uptimeNanoseconds < deadline,
              !dependencies.inboxStore.hasCompletedInitialLoad {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        XCTAssertEqual(dependencies.inboxStore.items.count, 1)
        XCTAssertTrue(dependencies.inboxStore.hasCompletedInitialLoad)
        XCTAssertFalse(dependencies.inboxStore.needsReload)
        XCTAssertNil(dependencies.inboxStore.errorMessage)
    }
}
