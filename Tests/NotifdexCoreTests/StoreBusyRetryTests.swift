import CSQLite
import Foundation
import XCTest
@testable import NotifdexCore

final class StoreBusyRetryTests: XCTestCase {
    private var directory: URL!
    private var dbPath: String { directory.appendingPathComponent("busy-retry.db").path }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-busy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testDefaultBusyTimeoutIsIncreasedAboveThreeSeconds() throws {
        XCTAssertGreaterThanOrEqual(CaptureStore.defaultBusyTimeoutMs, 5000)
        let store = try CaptureStore(path: dbPath)
        let configuredTimeout = try store.scalar("PRAGMA busy_timeout")
        XCTAssertEqual(configuredTimeout, Int(CaptureStore.defaultBusyTimeoutMs))
    }

    func testStoreErrorIsBusyClassifiesSQLiteBusyAndLockedCodes() {
        let busyPrimary = StoreError(description: "database is locked", operation: "begin_transaction", sqliteCode: SQLITE_BUSY)
        XCTAssertTrue(busyPrimary.isBusy)

        let busySnapshot = StoreError(
            description: "database is locked",
            operation: "begin_transaction",
            sqliteCode: SQLITE_BUSY,
            sqliteExtendedCode: SQLITE_BUSY | (2 << 8) // SQLITE_BUSY_SNAPSHOT
        )
        XCTAssertTrue(busySnapshot.isBusy)

        let busyExtendedOnly = StoreError(
            description: "database is locked",
            operation: "begin_transaction",
            sqliteCode: nil,
            sqliteExtendedCode: SQLITE_BUSY | (1 << 8) // SQLITE_BUSY_RECOVERY
        )
        XCTAssertTrue(busyExtendedOnly.isBusy)

        let locked = StoreError(description: "database table is locked", operation: "exec", sqliteCode: SQLITE_LOCKED)
        XCTAssertTrue(locked.isBusy)

        let readonly = StoreError(description: "attempt to write a readonly database", operation: "exec", sqliteCode: SQLITE_READONLY)
        XCTAssertFalse(readonly.isBusy)

        let constraint = StoreError(description: "constraint failed", operation: "step", sqliteCode: SQLITE_CONSTRAINT)
        XCTAssertFalse(constraint.isBusy)

        let noCode = StoreError(description: "unknown error", operation: nil, sqliteCode: nil)
        XCTAssertFalse(noCode.isBusy)

        XCTAssertTrue(StoreError.isBusyError(busyPrimary))
        XCTAssertFalse(StoreError.isBusyError(readonly))
    }

    func testRecordDirectObservationRetriesAndSucceedsWhenExternalWriteLockReleases() throws {
        let policy = BusyRetryPolicy(maxAttempts: 5, baseDelayMs: 40, maxDelayMs: 120, maxElapsedMs: 2000)
        let store = try CaptureStore(path: dbPath, busyTimeoutMs: 25, busyRetryPolicy: policy)

        // Hold an external BEGIN IMMEDIATE write lock on a separate SQLite connection.
        var externalDB: OpaquePointer?
        XCTAssertEqual(
            sqlite3_open_v2(dbPath, &externalDB, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil),
            SQLITE_OK
        )
        defer { sqlite3_close(externalDB) }
        XCTAssertEqual(sqlite3_exec(externalDB, "BEGIN IMMEDIATE;", nil, nil, nil), SQLITE_OK)

        // Release the external write lock after ~120ms so retry attempt 2+ succeeds.
        let releaseGroup = DispatchGroup()
        releaseGroup.enter()
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(120)) {
            _ = sqlite3_exec(externalDB, "ROLLBACK;", nil, nil, nil)
            releaseGroup.leave()
        }

        let result = try store.recordDirectObservation(
            sourceID: "ios:shortcuts:test-device",
            originDeviceID: "iphone-test-1",
            appLabel: "Messages",
            title: "Synthetic Contact",
            subtitle: "",
            body: "Synthetic retry verification message",
            capturedAt: 1_700_000_000
        )

        releaseGroup.wait()
        XCTAssertTrue(result.inserted)
        XCTAssertEqual(try store.observationCount(), 1)
    }

    func testRecordDirectObservationExhaustsBusyRetriesWithNoPIIInDiagnostics() throws {
        let policy = BusyRetryPolicy(maxAttempts: 3, baseDelayMs: 15, maxDelayMs: 40, maxElapsedMs: 400)
        let store = try CaptureStore(path: dbPath, busyTimeoutMs: 20, busyRetryPolicy: policy)

        // Hold an external BEGIN IMMEDIATE write lock for the entire duration of the write attempt.
        var externalDB: OpaquePointer?
        XCTAssertEqual(
            sqlite3_open_v2(dbPath, &externalDB, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil),
            SQLITE_OK
        )
        defer {
            _ = sqlite3_exec(externalDB, "ROLLBACK;", nil, nil, nil)
            sqlite3_close(externalDB)
        }
        XCTAssertEqual(sqlite3_exec(externalDB, "BEGIN IMMEDIATE;", nil, nil, nil), SQLITE_OK)

        let secretApp = "PrivateTestAppToken"
        let secretTitle = "ConfidentialSenderToken"
        let secretBody = "SensitiveBodyPayloadToken12345"

        XCTAssertThrowsError(
            try store.recordDirectObservation(
                sourceID: "ios:shortcuts:test-device",
                originDeviceID: "iphone-test-1",
                appLabel: secretApp,
                title: secretTitle,
                subtitle: "",
                body: secretBody,
                capturedAt: 1_700_000_001
            )
        ) { error in
            guard let storeError = error as? StoreError else {
                return XCTFail("Expected StoreError, got \(error)")
            }
            XCTAssertTrue(storeError.isBusy)
            XCTAssertEqual(storeError.sqliteCode, SQLITE_BUSY)
            XCTAssertEqual(storeError.operation, "record_direct_observation:begin_transaction:exec")
            let summary = storeError.diagnosticSummary
            XCTAssertFalse(summary.contains(secretApp))
            XCTAssertFalse(summary.contains(secretTitle))
            XCTAssertFalse(summary.contains(secretBody))
        }
    }

    func testCheckpointWALPassiveFlushesFramesAndIsSafeWhenReadOnlyOrClosed() throws {
        let store = try CaptureStore(path: dbPath)
        _ = try store.recordDirectObservation(
            sourceID: "ios:shortcuts:test-device",
            originDeviceID: "iphone-test-1",
            appLabel: "Mail",
            title: "Synthetic Digest",
            subtitle: "",
            body: "Synthetic checkpoint test body",
            capturedAt: 1_700_000_010
        )

        let passiveStatus = try XCTUnwrap(store.checkpointWALPassive())
        XCTAssertFalse(passiveStatus.busy)
        XCTAssertGreaterThanOrEqual(passiveStatus.logFrames, 0)
        XCTAssertGreaterThanOrEqual(passiveStatus.checkpointedFrames, 0)

        let viaMode = try XCTUnwrap(store.checkpointWAL(mode: "PASSIVE"))
        XCTAssertFalse(viaMode.busy)

        let readOnly = try CaptureStore(readOnlyPath: dbPath)
        XCTAssertNil(readOnly.checkpointWALPassive())

        store.close()
        XCTAssertNil(store.checkpointWALPassive())
    }

    func testExportSyncBatchDoesNotHoldWriteLockDuringNormalExport() throws {
        let store = try CaptureStore(path: dbPath, busyTimeoutMs: 50, busyRetryPolicy: .none)
        let deviceID = try store.localSyncDeviceID()
        try store.pairDevice(deviceID: deviceID, displayName: "Synthetic iPhone", platform: .iphone, at: 1_700_000_000)
        _ = try store.recordDirectObservation(
            sourceID: "ios:shortcuts:\(deviceID)",
            originDeviceID: deviceID,
            appLabel: "X",
            title: "Synthetic Author",
            subtitle: "",
            body: "Synthetic export snapshot message",
            capturedAt: 1_700_000_020
        )

        // Hold an external BEGIN IMMEDIATE write lock on a separate connection.
        // Because normal exportSyncBatch needs no legacy backfill, it must use a read-only
        // deferred snapshot and succeed without colliding with the external writer.
        var externalDB: OpaquePointer?
        XCTAssertEqual(
            sqlite3_open_v2(dbPath, &externalDB, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil),
            SQLITE_OK
        )
        defer {
            _ = sqlite3_exec(externalDB, "ROLLBACK;", nil, nil, nil)
            sqlite3_close(externalDB)
        }
        XCTAssertEqual(sqlite3_exec(externalDB, "BEGIN IMMEDIATE;", nil, nil, nil), SQLITE_OK)

        let batch = try store.exportSyncBatch(deviceID: deviceID, at: 1_700_000_030)
        XCTAssertEqual(batch.observations.count, 1)
        XCTAssertEqual(batch.observations.first?.title, "Synthetic Author")
    }
}
