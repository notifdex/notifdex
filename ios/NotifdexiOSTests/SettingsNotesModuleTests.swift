import Foundation
import NotifdexCore
import XCTest
@testable import NotifdexiOS

final class SettingsNotesModuleTests: XCTestCase {
    private var tempDir: URL!
    private var dbURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SettingsNotesModuleTests-\(UUID().uuidString)", isDirectory: true)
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

    private func waitUntil(
        timeoutSeconds: TimeInterval = 2.0,
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if await condition() {
                return true
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return await condition()
    }

    // MARK: - NotesStore Lazy Loading & .notes-Only Invalidation

    @MainActor
    func testNotesStoreExecutesZeroQueriesWhenInactiveAndInvalidatesOnlyOnNotesDomain() async throws {
        let service = try makeService()
        try await service.notesRepository.savePersonalNote(
            folderID: nil,
            title: "Launch Checklist",
            body: "Verify lazy loading on iOS"
        )
        service.coordinator.resetReadCounts()

        let notesStore = NotesStore(
            repository: service.notesRepository,
            changeBus: service.changeBus
        )

        // Wait briefly for StoreChangeBus subscription to register.
        let subscribed = await waitUntil { service.changeBus.subscriberCount >= 1 }
        XCTAssertTrue(subscribed)

        // Inactive init: 0 SQLite queries across all domains.
        XCTAssertFalse(notesStore.isActive)
        XCTAssertFalse(notesStore.hasLoaded)
        XCTAssertTrue(notesStore.personalNotes.isEmpty)
        XCTAssertEqual(service.coordinator.readCountsSnapshot(), [:])

        // Unrelated domain events while inactive must NOT trigger reads.
        service.changeBus.publish([.inbox, .followUps, .people, .settings, .sync, .rules])
        try? await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertEqual(service.coordinator.readCountsSnapshot(), [:])

        // .notes event while inactive marks dirty but still executes 0 reads.
        service.changeBus.publish([.notes])
        try? await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertTrue(notesStore.isDirty)
        XCTAssertEqual(service.coordinator.readCountsSnapshot(), [:])

        // Opening Notes (setActive(true)) performs the first lazy .notes read.
        notesStore.setActive(true)
        let loaded = await waitUntil { notesStore.hasLoaded && notesStore.personalNotes.count == 1 }
        XCTAssertTrue(loaded)
        XCTAssertFalse(notesStore.isDirty)
        XCTAssertEqual(notesStore.personalNotes.first?.title, "Launch Checklist")
        XCTAssertEqual(service.coordinator.readCountsSnapshot()[.notes], 1)
        XCTAssertNil(service.coordinator.readCountsSnapshot()[.inbox])
        XCTAssertNil(service.coordinator.readCountsSnapshot()[.logs])

        // While active, unrelated domain events still do NOT invalidate or reload NotesStore.
        service.changeBus.publish([.inbox, .people, .followUps, .settings, .sync, .rules])
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(notesStore.isDirty)
        XCTAssertEqual(service.coordinator.readCountsSnapshot()[.notes], 1)

        // Search filtering works without additional DB reads.
        notesStore.searchText = "lazy"
        XCTAssertEqual(notesStore.filteredNotes.count, 1)
        notesStore.searchText = "nonexistent-term"
        XCTAssertEqual(notesStore.filteredNotes.count, 0)
        notesStore.searchText = ""

        // Saving and deleting via NotesStore persists cleanly.
        await notesStore.savePersonalNote(folderID: nil, title: "Follow-up", body: "Call Priya")
        XCTAssertEqual(notesStore.personalNotes.count, 2)
        if let created = notesStore.personalNotes.first(where: { $0.title == "Follow-up" }) {
            await notesStore.deletePersonalNote(created.id)
        }
        XCTAssertEqual(notesStore.personalNotes.count, 1)
    }

    // MARK: - SettingsSyncStore Lazy Loading (Settings, Execution Logs, Storage Stats)

    @MainActor
    func testSettingsSyncStoreExecutesZeroQueriesWhenInactiveAndLoadsLogsAndStorageStrictlyOnDemand() async throws {
        let service = try makeService()
        _ = try service.ingest(IncomingNotificationPayload(
            app: "Messages",
            title: "Priya Nair",
            subtitle: nil,
            body: "Coffee Thursday?",
            receivedAt: Date(timeIntervalSince1970: 1_765_900_000)
        ))
        // Record a skipped Shortcuts execution log so we can verify lazy log loading.
        _ = try service.ingest(IncomingNotificationPayload(
            app: "Slack",
            title: "Engineering",
            subtitle: nil,
            body: "Deploy ready",
            receivedAt: Date(timeIntervalSince1970: 1_765_900_060)
        ))
        service.coordinator.resetReadCounts()

        let store = SettingsSyncStore(
            repository: service.settingsSyncRepository,
            changeBus: service.changeBus
        )
        let subscribed = await waitUntil { service.changeBus.subscriberCount >= 1 }
        XCTAssertTrue(subscribed)

        // 1. Inactive startup: 0 queries across ALL domains (including .settings, .logs, .storage, .sync).
        XCTAssertFalse(store.isActive)
        XCTAssertFalse(store.hasLoadedCoreState)
        XCTAssertFalse(store.hasLoadedExecutionLogs)
        XCTAssertTrue(store.executionLogs.isEmpty)
        XCTAssertNil(store.storageReport)
        XCTAssertEqual(service.coordinator.readCountsSnapshot(), [:])

        // Unrelated domain events do not trigger queries.
        service.changeBus.publish([.inbox, .people, .followUps, .notes])
        try? await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertEqual(service.coordinator.readCountsSnapshot(), [:])

        // .settings / .sync / .rules while inactive mark dirty, but execute 0 queries.
        service.changeBus.publish([.settings, .sync, .rules])
        try? await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertTrue(store.isDirty)
        XCTAssertEqual(service.coordinator.readCountsSnapshot(), [:])

        // 2. Activating Settings loads core state ONLY — still 0 .logs and 0 .storage reads!
        store.setActive(true)
        let coreLoaded = await waitUntil { store.hasLoadedCoreState && store.stats.totalCount == 1 }
        XCTAssertTrue(coreLoaded)
        XCTAssertEqual(service.coordinator.readCountsSnapshot()[.settings], 1)
        XCTAssertNil(service.coordinator.readCountsSnapshot()[.logs], "Execution logs must NOT load before Diagnostics opens")
        XCTAssertNil(service.coordinator.readCountsSnapshot()[.storage], "Storage stats must NOT load before Storage Management opens")
        XCTAssertTrue(store.executionLogs.isEmpty)
        XCTAssertNil(store.storageReport)

        // 3. Opening Capture Setup / Diagnostics loads execution logs lazily.
        store.setDiagnosticsActive(true)
        let logsLoaded = await waitUntil { store.hasLoadedExecutionLogs && !store.executionLogs.isEmpty }
        XCTAssertTrue(logsLoaded)
        XCTAssertEqual(service.coordinator.readCountsSnapshot()[.logs], 1)
        XCTAssertNil(service.coordinator.readCountsSnapshot()[.storage])
        XCTAssertFalse(store.skippedAppSuggestions.isEmpty)

        // 4. Opening Storage Management loads storage usage, preview, and selective counts lazily.
        store.setStorageActive(true)
        let storageLoaded = await waitUntil { store.storageReport != nil && store.selectiveCounts != nil }
        XCTAssertTrue(storageLoaded)
        XCTAssertGreaterThanOrEqual(service.coordinator.readCountsSnapshot()[.storage] ?? 0, 3)
        XCTAssertEqual(store.storageReport?.observationCount, 1)
    }

    @MainActor
    func testSettingsSyncStoreMutationsAndPrivacyPolicyExport() async throws {
        let service = try makeService()
        let store = SettingsSyncStore(service: service)
        await store.reloadCoreState()

        // Pause / resume & custom app CRUD.
        await store.setPaused(true)
        XCTAssertTrue(store.settings.paused)
        await store.setPaused(false)
        XCTAssertFalse(store.settings.paused)

        await store.addCustomApp(name: "Telegram")
        let telegram = try XCTUnwrap(store.settings.apps.first(where: { $0.name == "Telegram" }))
        XCTAssertTrue(telegram.enabled)
        await store.removeCustomApp(telegram)
        XCTAssertNil(store.settings.apps.first(where: { $0.name == "Telegram" }))

        // Opt-in CloudKit pairing and revocation preserve local data.
        XCTAssertFalse(store.isSyncPaired)
        await store.enableCloudKitSync(displayName: "Test iPhone")
        XCTAssertTrue(store.isSyncPaired)
        await store.revokeSyncDevice(store.settings.deviceID)
        XCTAssertFalse(store.isSyncPaired)

        // Exported iOS privacy policy JSON is portable and strictly iOS-scoped.
        let json = try store.exportIOSPrivacyPolicyJSON()
        XCTAssertTrue(json.contains("\"platform\" : \"ios\""))
        XCTAssertFalse(json.contains("localPrunedBefore"))
        XCTAssertFalse(json.contains("localAgent"))
    }
}
