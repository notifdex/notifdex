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
}
