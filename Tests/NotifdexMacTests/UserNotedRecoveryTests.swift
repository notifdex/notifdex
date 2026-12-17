#if os(macOS)
import Foundation
import SQLite3
import XCTest
@testable import NotifdexCore
@testable import NotifdexMac

final class UserNotedRecoveryTests: XCTestCase {
    private func makeSyntheticUserNotedDB(
        rows: [(appID: Int64, bundleID: String, payload: [String: Any], deliveredDate: Double)]
    ) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-usernoted-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("db")

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }

        let schema = """
        CREATE TABLE app (app_id INTEGER PRIMARY KEY, identifier TEXT NOT NULL);
        CREATE TABLE record (
            rec_id INTEGER PRIMARY KEY AUTOINCREMENT,
            app_id INTEGER NOT NULL,
            uuid BLOB,
            data BLOB NOT NULL,
            delivered_date REAL
        );
        """
        XCTAssertEqual(sqlite3_exec(db, schema, nil, nil, nil), SQLITE_OK)

        var insertedApps: Set<Int64> = []
        for row in rows {
            if !insertedApps.contains(row.appID) {
                var appStmt: OpaquePointer?
                XCTAssertEqual(sqlite3_prepare_v2(db, "INSERT INTO app(app_id, identifier) VALUES (?, ?);", -1, &appStmt, nil), SQLITE_OK)
                sqlite3_bind_int64(appStmt, 1, row.appID)
                sqlite3_bind_text(appStmt, 2, (row.bundleID as NSString).utf8String, -1, nil)
                XCTAssertEqual(sqlite3_step(appStmt), SQLITE_DONE)
                sqlite3_finalize(appStmt)
                insertedApps.insert(row.appID)
            }

            let plistData = try PropertyListSerialization.data(fromPropertyList: row.payload, format: .binary, options: 0)
            var recStmt: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(db, "INSERT INTO record(app_id, uuid, data, delivered_date) VALUES (?, ?, ?, ?);", -1, &recStmt, nil), SQLITE_OK)
            sqlite3_bind_int64(recStmt, 1, row.appID)
            let uuidBytes = Data([0xAA, 0xBB, 0xCC, 0xDD])
            _ = uuidBytes.withUnsafeBytes { ptr in
                sqlite3_bind_blob(recStmt, 2, ptr.baseAddress, Int32(uuidBytes.count), nil)
            }
            _ = plistData.withUnsafeBytes { ptr in
                sqlite3_bind_blob(recStmt, 3, ptr.baseAddress, Int32(plistData.count), nil)
            }
            sqlite3_bind_double(recStmt, 4, row.deliveredDate)
            XCTAssertEqual(sqlite3_step(recStmt), SQLITE_DONE)
            sqlite3_finalize(recStmt)
        }

        return dbURL
    }

    func testReadSnapshotDecodesEnabledAppsFiltersDisabledAndConvertsAppleEpoch() throws {
        // 780_000_000 seconds since 2001-01-01 -> 2025-09-20 (CFAbsoluteTime).
        let cfTimestamp: Double = 780_000_000
        let dbURL = try makeSyntheticUserNotedDB(rows: [
            (
                appID: 1,
                bundleID: "com.apple.MobileSMS",
                payload: [
                    "app": "com.apple.MobileSMS",
                    "req": ["titl": "Alice", "subt": "", "body": "Lunch at noon?", "iden": "msg-1"]
                ],
                deliveredDate: cfTimestamp
            ),
            (
                appID: 2,
                bundleID: "com.atebits.Tweetie2",
                payload: [
                    "app": "com.atebits.Tweetie2",
                    "remote": true,
                    "req": ["titl": "Bob", "body": "Sent you a DM", "iden": "x-2"]
                ],
                deliveredDate: cfTimestamp + 10
            ),
            (
                appID: 3,
                bundleID: "com.hnc.Discord",
                payload: [
                    "app": "com.hnc.Discord",
                    "req": ["titl": "DisabledApp", "body": "Should be ignored", "iden": "disc-3"]
                ],
                deliveredDate: cfTimestamp + 20
            ),
            (
                appID: 4,
                bundleID: "com.example.Linear",
                payload: [
                    "app": "com.example.Linear",
                    "req": ["titl": "ENG-42", "body": "Assigned to you", "iden": "lin-4"]
                ],
                deliveredDate: cfTimestamp + 30
            )
        ])
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }

        XCTAssertTrue(UserNotedRecoveryReader.isReadable(databaseURL: dbURL))

        let snapshot = try UserNotedRecoveryReader.readSnapshot(
            databaseURL: dbURL,
            source: "mac-test:notificationcenter",
            allowedApps: ["Messages", "X", "Linear"]
        )

        XCTAssertTrue(snapshot.issues.isEmpty)
        XCTAssertEqual(snapshot.observations.count, 3)

        XCTAssertEqual(snapshot.observations[0].appLabel, "Messages")
        XCTAssertEqual(snapshot.observations[0].title, "Alice")
        XCTAssertEqual(snapshot.observations[0].body, "Lunch at noon?")
        XCTAssertEqual(snapshot.observations[0].sourceEventID, "msg-1")
        XCTAssertEqual(snapshot.observations[0].origin, .mac)
        XCTAssertEqual(snapshot.observations[0].capturedAt, cfTimestamp + UserNotedRecoveryReader.appleReferenceEpochOffset, accuracy: 0.01)

        XCTAssertEqual(snapshot.observations[1].appLabel, "X")
        XCTAssertEqual(snapshot.observations[1].origin, .iphone)
        XCTAssertEqual(snapshot.observations[1].sourceEventID, "x-2")

        XCTAssertEqual(snapshot.observations[2].appLabel, "Linear")
        XCTAssertEqual(snapshot.observations[2].title, "ENG-42")
    }

    func testUnsupportedSchemaAndMissingFileFailGracefully() throws {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("nonexistent-" + UUID().uuidString)
        XCTAssertFalse(UserNotedRecoveryReader.isReadable(databaseURL: missing))
        XCTAssertThrowsError(try UserNotedRecoveryReader.readSnapshot(databaseURL: missing, source: "s", allowedApps: ["X"]))

        // Create a SQLite DB without the expected `record` columns.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-badschema-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let badURL = dir.appendingPathComponent("db")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(badURL.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE other (id INTEGER PRIMARY KEY);", nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        XCTAssertFalse(UserNotedRecoveryReader.isReadable(databaseURL: badURL))
        XCTAssertThrowsError(try UserNotedRecoveryReader.readSnapshot(databaseURL: badURL, source: "s", allowedApps: ["X"]))
    }

    func testSilentRecoveryRunsWithoutOpeningVisualAutomationUI() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-worker-silent-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        var visualAutomationConstructed = false
        let silentObservation = Observation(
            sourceID: "mac:notificationcenter",
            sourceEventID: "silent-1",
            capturedAt: Date().timeIntervalSince1970,
            description: "Messages, Alice, Silent recovery test",
            title: "Alice",
            body: "Silent recovery test",
            explicitOrigin: .mac,
            explicitAppLabel: "Messages"
        )

        let worker = CaptureWorker(
            directory: dir,
            isTrusted: { true },
            isFullDiskAccessGranted: { true },
            readSnapshot: { _, _ in Snapshot() },
            readSilentRecovery: { _, _ in Snapshot(observations: [silentObservation], issues: []) },
            makeRecovery: {
                visualAutomationConstructed = true
                return StubRecoverySession()
            }
        )

        let done = expectation(description: "silent recovery saved observation without touching UI")
        var fulfilled = false
        worker.start { state in
            if !fulfilled,
               state.recoveryMode == .silentDatabase,
               state.recoveryStatus.contains("Silent background recovery completed"),
               state.total == 1 {
                fulfilled = true
                done.fulfill()
            }
        }
        wait(for: [done], timeout: 5)
        XCTAssertFalse(visualAutomationConstructed, "Silent recovery must never instantiate visual AX automation")

        let stopped = expectation(description: "worker stopped")
        worker.stop { stopped.fulfill() }
        wait(for: [stopped], timeout: 3)
    }

    func testVisualRecoveryDefersWhileUserActiveAndAbortsOnMidScanInput() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-worker-idle-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        var currentIdle: TimeInterval = 2.0 // User actively typing (< 15s threshold)
        let session = StubRecoverySession()
        let worker = CaptureWorker(
            directory: dir,
            isTrusted: { true },
            isFullDiskAccessGranted: { false },
            secondsSinceUserInput: { currentIdle },
            readSnapshot: { _, _ in Snapshot() },
            makeRecovery: { session },
            autoVisualIdleThreshold: 15.0
        )

        let liveTick = expectation(description: "live tick ran while user active without starting visual recovery")
        var sawLive = false
        let aborted = expectation(description: "visual recovery aborted when user resumed typing")
        var sawAbort = false

        worker.start { state in
            if !sawLive, state.ready, state.lastScan.contains("Observed 0") {
                sawLive = true
                XCTAssertEqual(session.beginCount, 0, "Auto visual recovery must defer while user is active")
                // Now let user go idle so auto visual recovery starts.
                currentIdle = 20.0
                liveTick.fulfill()
            } else if sawLive, !sawAbort, state.recovering {
                // User starts typing mid-scan -> must abort without calling finish().
                currentIdle = 0.2
            } else if sawLive, !sawAbort, state.recoveryStatus.contains("Recovery paused for user activity") {
                sawAbort = true
                aborted.fulfill()
            }
        }

        wait(for: [liveTick, aborted], timeout: 8)
        XCTAssertEqual(session.beginCount, 1)
        XCTAssertEqual(session.finishCount, 0, "Mid-scan abort on user input must not fight Notification Center by toggling finish()")

        let stopped = expectation(description: "worker stopped")
        worker.stop { stopped.fulfill() }
        wait(for: [stopped], timeout: 3)
    }

    func testFreshIOSSyncSkipsAutomaticVisualScanWhileManualScanStillRuns() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-worker-iosfresh-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let session = StubRecoverySession()
        let worker = CaptureWorker(
            directory: dir,
            isTrusted: { true },
            isFullDiskAccessGranted: { false },
            readSnapshot: { _, _ in Snapshot() },
            makeRecovery: { session }
        )

        worker.updateIOSSyncFreshness(
            IOSSyncFreshness(hasPairedIOSPeer: true, lastSyncedAt: Date().timeIntervalSince1970)
        )

        let skipped = expectation(description: "auto visual scan skipped when iOS sync is fresh")
        var sawSkip = false
        let manualStarted = expectation(description: "manual recoverNow still runs visual scan")
        var sawManual = false

        worker.start { state in
            if !sawSkip,
               state.iosSyncFresh,
               state.recoveryStatus.contains("iPhone alerts synced via iCloud") {
                sawSkip = true
                XCTAssertEqual(session.beginCount, 0)
                skipped.fulfill()
                worker.recoverNow()
            } else if sawSkip, !sawManual, state.recovering {
                sawManual = true
                manualStarted.fulfill()
            }
        }

        wait(for: [skipped, manualStarted], timeout: 6)
        XCTAssertEqual(session.beginCount, 1)

        let stopped = expectation(description: "worker stopped")
        worker.stop { stopped.fulfill() }
        wait(for: [stopped], timeout: 3)
    }

    func testSilentDatabaseRecoveryOptOutPreventsUserNotedReadsEvenWhenOSFDAGranted() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-worker-fda-optout-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var initialSettings = CaptureSettings(sourceID: "mac-fda-optout")
        initialSettings.silentDatabaseRecoveryEnabled = false
        initialSettings.automaticRecovery = true
        try AppSettingsStore(url: dir.appendingPathComponent("settings.json")).save(initialSettings)

        var silentReadCalls = 0
        let session = StubRecoverySession()
        let worker = CaptureWorker(
            directory: dir,
            isTrusted: { true },
            isFullDiskAccessGranted: { true },
            readSnapshot: { _, _ in Snapshot() },
            readSilentRecovery: { _, _ in
                silentReadCalls += 1
                return Snapshot()
            },
            makeRecovery: { session }
        )

        let observedVisualMode = expectation(description: "worker stays in visualAccessibility mode when opt-out is set")
        var fulfilled = false
        worker.start { state in
            if !fulfilled, state.ready, state.fullDiskAccessGranted {
                fulfilled = true
                XCTAssertEqual(state.recoveryMode, .visualAccessibility)
                XCTAssertEqual(silentReadCalls, 0, "Must never read usernoted when silentDatabaseRecoveryEnabled == false.")
                observedVisualMode.fulfill()
            }
        }

        wait(for: [observedVisualMode], timeout: 6)
        XCTAssertEqual(silentReadCalls, 0)

        let stopped = expectation(description: "worker stopped")
        worker.stop { stopped.fulfill() }
        wait(for: [stopped], timeout: 3)
    }
}

private final class StubRecoverySession: RecoverySession {
    var beginCount = 0
    var advanceCount = 0
    var finishCount = 0

    func begin() throws {
        beginCount += 1
    }

    func advance(allowedApps: Set<String>) throws -> String? {
        advanceCount += 1
        return nil
    }

    func finish(timeout: TimeInterval) throws {
        finishCount += 1
    }
}
#endif
