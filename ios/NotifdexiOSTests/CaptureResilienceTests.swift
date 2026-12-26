import Foundation
import NotifdexCore
import SQLite3
import UIKit
import XCTest
@testable import NotifdexiOS

private final class MockBackgroundTaskRunner: BackgroundTaskRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var nextID: Int = 100
    private(set) var startedNames: [String] = []
    private(set) var endedIDs: [UIBackgroundTaskIdentifier] = []
    private var expirationHandlers: [UIBackgroundTaskIdentifier: @Sendable () -> Void] = [:]

    @MainActor
    func beginTask(
        name: String,
        expirationHandler: @escaping @Sendable () -> Void
    ) -> UIBackgroundTaskIdentifier {
        lock.withLock {
            nextID += 1
            let id = UIBackgroundTaskIdentifier(rawValue: nextID)
            startedNames.append(name)
            expirationHandlers[id] = expirationHandler
            return id
        }
    }

    @MainActor
    func endTask(_ identifier: UIBackgroundTaskIdentifier) {
        lock.withLock {
            endedIDs.append(identifier)
        }
    }

    func triggerExpirationForLatest() {
        let handler: (@Sendable () -> Void)? = lock.withLock {
            guard let maxKey = expirationHandlers.keys.max(by: { $0.rawValue < $1.rawValue }) else {
                return nil
            }
            return expirationHandlers[maxKey]
        }
        handler?()
    }

    func snapshot() -> (startedNames: [String], endedCount: Int) {
        lock.withLock {
            (startedNames, endedIDs.count)
        }
    }
}

final class CaptureResilienceTests: XCTestCase {
    private var tempDir: URL!
    private var dbURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CaptureResilienceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        dbURL = tempDir.appendingPathComponent("ios-capture.db")
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    /// Reproduces issue #431: holding a write lock (`BEGIN EXCLUSIVE`) on `notifdex-core.db`
    /// causes `CaptureNotificationIntent.execute` to hit `SQLITE_BUSY` (sqlite 5).
    /// With the fallback spool queue, the intent must queue the payload durably instead of failing,
    /// and the next capture must persist it into `CaptureStore`.
    func testCaptureNotificationIntentSpoolsOnSQLiteBusyAndDrainsOnNextCapture() throws {
        let legacyStore = try NotificationStore(databaseURL: dbURL)
        let coreURL = tempDir.appendingPathComponent("notifdex-core.db")
        let fastCoreStore = try CaptureStore(
            path: coreURL.path,
            busyTimeoutMs: 100,
            busyRetryPolicy: BusyRetryPolicy(maxAttempts: 2, baseDelayMs: 20, maxDelayMs: 50, maxElapsedMs: 250)
        )
        let service = CaptureService(store: legacyStore, coreStore: fastCoreStore, coreDatabaseURL: coreURL)

        // Acquire an exclusive SQLite write lock on notifdex-core.db from an external connection.
        var blockerDB: OpaquePointer?
        let openRC = sqlite3_open_v2(
            service.coreDatabaseURL.path,
            &blockerDB,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX,
            nil
        )
        XCTAssertEqual(openRC, SQLITE_OK)
        defer {
            if let blockerDB {
                _ = sqlite3_exec(blockerDB, "ROLLBACK", nil, nil, nil)
                sqlite3_close(blockerDB)
            }
        }
        XCTAssertEqual(sqlite3_exec(blockerDB, "BEGIN EXCLUSIVE", nil, nil, nil), SQLITE_OK)

        // While the DB is exclusively locked, CaptureNotificationIntent must not lose the notification.
        var diagnostics: [String] = []
        let queuedMessage = try CaptureNotificationIntent.execute(
            app: "Messages",
            title: "Maya Lin",
            subtitle: nil,
            body: "Queued while DB was busy",
            receivedAt: Date(timeIntervalSince1970: 1_767_000_000),
            serviceProvider: { service },
            diagnosticSink: { diagnostics.append($0) }
        )
        XCTAssertTrue(queuedMessage.lowercased().contains("queued"), "Expected queued confirmation, got: \(queuedMessage)")
        XCTAssertTrue(diagnostics.contains(where: { $0.contains("outcome=queued") }), "Expected outcome=queued diagnostic, got: \(diagnostics)")
        XCTAssertTrue(service.pendingSpool.hasPendingItems())
        XCTAssertEqual(service.pendingSpool.pendingCount(), 1)

        // Release the external write lock.
        XCTAssertEqual(sqlite3_exec(blockerDB, "ROLLBACK", nil, nil, nil), SQLITE_OK)

        // Next capture succeeds and drains the spooled notification into CaptureStore.
        let secondMessage = try CaptureNotificationIntent.execute(
            app: "Messages",
            title: "David Chen",
            subtitle: nil,
            body: "Second alert triggers drain",
            receivedAt: Date(timeIntervalSince1970: 1_767_000_060),
            serviceProvider: { service }
        )
        XCTAssertTrue(secondMessage.contains("Captured"), "Unexpected second capture result: \(secondMessage)")
        XCTAssertFalse(service.pendingSpool.hasPendingItems(), "Spool file must be removed once fully drained")

        let saved = try service.notifications()
        XCTAssertEqual(saved.count, 2, "Both spooled and second notifications must be persisted after drain")
        XCTAssertTrue(saved.contains(where: { $0.title == "Maya Lin" && $0.body == "Queued while DB was busy" }))
        XCTAssertTrue(saved.contains(where: { $0.title == "David Chen" && $0.body == "Second alert triggers drain" }))
    }

    func testCaptureNotificationIntentSpoolsWhenInitFailsWithSQLiteBusy() throws {
        let legacyStore = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: legacyStore)

        var diagnostics: [String] = []
        let message = try CaptureNotificationIntent.execute(
            app: "Mail",
            title: "Priya Nair",
            subtitle: "Release",
            body: "Init busy fallback test",
            receivedAt: Date(timeIntervalSince1970: 1_767_000_120),
            ingestServiceProvider: {
                throw StoreError(
                    description: "database is locked",
                    operation: "open_database",
                    sqliteCode: SQLITE_BUSY,
                    sqliteExtendedCode: SQLITE_BUSY
                )
            },
            fallbackSpool: service.pendingSpool,
            diagnosticSink: { diagnostics.append($0) }
        )

        XCTAssertTrue(message.lowercased().contains("queued"))
        XCTAssertTrue(diagnostics.contains(where: { $0.contains("outcome=queued") && $0.contains("sqlite=5/5") }))
        XCTAssertEqual(service.pendingSpool.pendingCount(), 1)

        // Draining recovers the spooled alert into CaptureStore.
        let summary = service.ingestService.drainSpoolIfNeeded()
        XCTAssertEqual(summary.captured, 1)
        XCTAssertEqual(summary.remaining, 0)
        XCTAssertFalse(service.pendingSpool.hasPendingItems())

        let saved = try service.notifications()
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved.first?.title, "Priya Nair")
        XCTAssertEqual(saved.first?.body, "Init busy fallback test")
    }

    @MainActor
    func testAppForegroundDrainsPendingSpoolAndRefreshesActiveInbox() async throws {
        let legacyStore = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: legacyStore)

        // Inject SQLITE_BUSY during ingest so the payload lands in the fallback spool.
        service.ingestService.setBusyErrorInjectorForTesting {
            StoreError(
                description: "database is locked",
                operation: "record_direct_observation:begin_transaction:exec",
                sqliteCode: SQLITE_BUSY,
                sqliteExtendedCode: SQLITE_BUSY
            )
        }
        let outcome = try service.ingest(IncomingNotificationPayload(
            app: "Messages",
            title: "Hannah Park",
            subtitle: nil,
            body: "Pending until foreground",
            receivedAt: Date(timeIntervalSince1970: 1_767_000_200)
        ))
        XCTAssertEqual(outcome, .queued(appLabel: "Messages"))
        XCTAssertEqual(service.pendingSpool.pendingCount(), 1)

        // Clear busy injection and foreground the app.
        service.ingestService.setBusyErrorInjectorForTesting(nil)
        let runner = MockBackgroundTaskRunner()
        let dependencies = AppDependencies(
            service: service,
            isScreenshotDemo: true,
            backgroundTaskRunner: runner
        )
        dependencies.inboxStore.setActive(true)
        dependencies.handleScenePhase(.active)
        await dependencies.awaitSpoolDrain()

        // Allow InboxStore reload triggered by drain to settle.
        let deadline = DispatchTime.now().uptimeNanoseconds + 2_000_000_000
        while DispatchTime.now().uptimeNanoseconds < deadline, dependencies.inboxStore.items.isEmpty {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        XCTAssertFalse(service.pendingSpool.hasPendingItems())
        XCTAssertEqual(dependencies.inboxStore.items.count, 1)
        XCTAssertEqual(dependencies.inboxStore.items.first?.primary.title, "Hannah Park")
    }

    func testSpoolPartialDrainPreservesRemainingEntriesWhenSQLiteBusyRecurs() throws {
        let spoolURL = tempDir.appendingPathComponent("partial-drain.jsonl")
        let spool = PendingCaptureSpool(fileURL: spoolURL)

        for idx in 1...3 {
            try spool.append(IncomingNotificationPayload(
                app: "Messages",
                title: "Sender \(idx)",
                body: "Message \(idx)",
                receivedAt: Date(timeIntervalSince1970: 1_767_000_300 + Double(idx * 10))
            ))
        }
        XCTAssertEqual(spool.pendingCount(), 3)

        var seenTitles: [String] = []
        let firstDrain = spool.drain { payload in
            if payload.title == "Sender 2" {
                throw StoreError(
                    description: "database is locked",
                    operation: "record_direct_observation:begin_transaction:exec",
                    sqliteCode: SQLITE_BUSY,
                    sqliteExtendedCode: SQLITE_BUSY
                )
            }
            seenTitles.append(payload.title ?? "")
            let fake = CapturedNotification(
                id: 1,
                captureUUID: UUID().uuidString,
                sourceID: "src",
                sourceEventID: "evt",
                captureChannel: .iosShortcuts,
                origin: .iphone,
                appLabel: payload.app,
                title: payload.title ?? "",
                subtitle: "",
                body: payload.body ?? "",
                capturedAt: payload.receivedAt.timeIntervalSince1970,
                deviceID: "dev",
                metadataJSON: "{}"
            )
            return .captured(fake)
        }

        XCTAssertEqual(firstDrain.processed, 1)
        XCTAssertEqual(firstDrain.captured, 1)
        XCTAssertEqual(firstDrain.remaining, 2)
        XCTAssertTrue(firstDrain.stoppedOnBusy)
        XCTAssertEqual(seenTitles, ["Sender 1"])
        XCTAssertEqual(spool.pendingCount(), 2)

        // Second drain completes remaining entries in FIFO order.
        let secondDrain = spool.drain { payload in
            seenTitles.append(payload.title ?? "")
            let fake = CapturedNotification(
                id: 2,
                captureUUID: UUID().uuidString,
                sourceID: "src",
                sourceEventID: "evt",
                captureChannel: .iosShortcuts,
                origin: .iphone,
                appLabel: payload.app,
                title: payload.title ?? "",
                subtitle: "",
                body: payload.body ?? "",
                capturedAt: payload.receivedAt.timeIntervalSince1970,
                deviceID: "dev",
                metadataJSON: "{}"
            )
            return .captured(fake)
        }

        XCTAssertEqual(secondDrain.processed, 2)
        XCTAssertEqual(secondDrain.remaining, 0)
        XCTAssertFalse(secondDrain.stoppedOnBusy)
        XCTAssertEqual(seenTitles, ["Sender 1", "Sender 2", "Sender 3"])
        XCTAssertFalse(spool.hasPendingItems())
    }

    func testSpoolSkipsCorruptJSONLLinesWithoutWedgingValidEntries() throws {
        let spoolURL = tempDir.appendingPathComponent("corrupt-lines.jsonl")
        let spool = PendingCaptureSpool(fileURL: spoolURL)

        let valid1 = SpooledNotificationPayload(payload: IncomingNotificationPayload(
            app: "Mail", title: "Valid 1", body: "First valid", receivedAt: Date(timeIntervalSince1970: 1_767_000_400)
        ))
        let valid2 = SpooledNotificationPayload(payload: IncomingNotificationPayload(
            app: "Mail", title: "Valid 2", body: "Second valid", receivedAt: Date(timeIntervalSince1970: 1_767_000_410)
        ))
        let encoder = JSONEncoder()
        var content = Data()
        content.append(try encoder.encode(valid1))
        content.append(0x0A)
        content.append(Data("{truncated-corrupt-json-line\n".utf8))
        content.append(try encoder.encode(valid2))
        content.append(0x0A)
        try content.write(to: spoolURL)

        var drained: [String] = []
        let summary = spool.drain { payload in
            drained.append(payload.title ?? "")
            let fake = CapturedNotification(
                id: 1,
                captureUUID: UUID().uuidString,
                sourceID: "src",
                sourceEventID: "evt",
                captureChannel: .iosShortcuts,
                origin: .iphone,
                appLabel: payload.app,
                title: payload.title ?? "",
                subtitle: "",
                body: payload.body ?? "",
                capturedAt: payload.receivedAt.timeIntervalSince1970,
                deviceID: "dev",
                metadataJSON: "{}"
            )
            return .captured(fake)
        }

        XCTAssertEqual(summary.captured, 2)
        XCTAssertEqual(summary.remaining, 0)
        XCTAssertEqual(drained, ["Valid 1", "Valid 2"])
        XCTAssertFalse(spool.hasPendingItems())
    }

    @MainActor
    func testBackgroundSuspensionGuardsCheckpointWithBackgroundTaskAndHandlesExpiration() async throws {
        let legacyStore = try NotificationStore(databaseURL: dbURL)
        let service = CaptureService(store: legacyStore)
        _ = try service.ingest(IncomingNotificationPayload(
            app: "Messages",
            title: "Marco Rossi",
            body: "Write before background suspension",
            receivedAt: Date(timeIntervalSince1970: 1_767_000_500)
        ))

        let runner = MockBackgroundTaskRunner()
        let dependencies = AppDependencies(
            service: service,
            isScreenshotDemo: true,
            backgroundTaskRunner: runner
        )
        dependencies.handleScenePhase(.background)
        await dependencies.awaitBackgroundSuspension()

        let snap = runner.snapshot()
        XCTAssertTrue(
            snap.startedNames.contains("com.notifdex.ios.suspend-checkpoint"),
            "Background transition must begin a suspension-checkpoint background task; got: \(snap.startedNames)"
        )
        XCTAssertEqual(snap.endedCount, snap.startedNames.count, "Every started background task must be ended")

        // Verify expiration handler cancels in-flight work and ends the background task exactly once.
        let expiryRunner = MockBackgroundTaskRunner()
        let task = Task {
            try await expiryRunner.withBackgroundTask(name: "com.notifdex.ios.expiry-test") {
                try await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
        // Wait until task has registered with MockBackgroundTaskRunner.
        let deadline = DispatchTime.now().uptimeNanoseconds + 1_000_000_000
        while DispatchTime.now().uptimeNanoseconds < deadline, expiryRunner.snapshot().startedNames.isEmpty {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        expiryRunner.triggerExpirationForLatest()

        do {
            try await task.value
            XCTFail("Expected task cancellation on background task expiration")
        } catch is CancellationError {
            // Expected
        }
        // Allow MainActor endTask dispatch to settle.
        try? await Task.sleep(nanoseconds: 50_000_000)
        let expirySnap = expiryRunner.snapshot()
        XCTAssertEqual(expirySnap.startedNames, ["com.notifdex.ios.expiry-test"])
        XCTAssertEqual(expirySnap.endedCount, 1, "Background task must be ended exactly once even when expired")
    }

    func testSpoolAndQueuedDiagnosticsRedactAllSentinelPII() {
        let sentinels = [
            "SENTINEL_SPOOL_APP",
            "SENTINEL_SPOOL_TITLE",
            "SENTINEL_SPOOL_SUBTITLE",
            "SENTINEL_SPOOL_BODY_88421",
            "sentinel.spool@example.com",
            "secret-spool-dir-999"
        ]

        let payload = IncomingNotificationPayload(
            app: "SENTINEL_SPOOL_APP",
            title: "SENTINEL_SPOOL_TITLE",
            subtitle: "SENTINEL_SPOOL_SUBTITLE",
            body: "SENTINEL_SPOOL_BODY_88421",
            sourceMetadata: ["email": "sentinel.spool@example.com"]
        )
        let spooled = SpooledNotificationPayload(payload: payload)
        let spool = PendingCaptureSpool(
            fileURL: tempDir.appendingPathComponent("secret-spool-dir-999/pending-ingest.jsonl")
        )
        let queuedOutcome = CaptureOutcome.queued(appLabel: "SENTINEL_SPOOL_APP")
        let busyError = StoreError(
            description: "database is locked at /secret-spool-dir-999 for SENTINEL_SPOOL_BODY_88421",
            operation: "record_direct_observation:begin_transaction:exec",
            sqliteCode: SQLITE_BUSY,
            sqliteExtendedCode: SQLITE_BUSY
        )
        let diagnosticLine = CaptureIntentDiagnostics.formatLogLine(
            outcome: .queued,
            durationMs: 42,
            error: busyError
        )

        let values: [(String, String)] = [
            ("SpooledNotificationPayload.description", String(describing: spooled)),
            ("SpooledNotificationPayload.debugDescription", String(reflecting: spooled)),
            ("PendingCaptureSpool.description", String(describing: spool)),
            ("PendingCaptureSpool.debugDescription", String(reflecting: spool)),
            ("CaptureOutcome.queued.description", String(describing: queuedOutcome)),
            ("CaptureOutcome.queued.debugDescription", String(reflecting: queuedOutcome)),
            ("CaptureIntentDiagnostics.queued", diagnosticLine)
        ]

        for (label, text) in values {
            for sentinel in sentinels {
                XCTAssertFalse(text.contains(sentinel), "\(label) leaked '\(sentinel)': \(text)")
            }
        }
        XCTAssertTrue(diagnosticLine.contains("outcome=queued"))
        XCTAssertTrue(diagnosticLine.contains("sqlite=5/5"))
    }
}
