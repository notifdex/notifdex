import CSQLite
import Foundation
import NotifdexCore
import XCTest

final class ReadOnlyWALConcurrencyTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-ro-wal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testReadOnlyStoreRejectsWritesAndUninitializedOrFutureSchemas() throws {
        let missingPath = directory.appendingPathComponent("does-not-exist.db").path
        XCTAssertThrowsError(try CaptureStore(readOnlyPath: missingPath))

        // Uninitialized v0 database must be rejected by read-only open without mutating it.
        let emptyPath = directory.appendingPathComponent("empty-v0.db").path
        var rawDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(emptyPath, &rawDB), SQLITE_OK)
        sqlite3_close(rawDB)
        XCTAssertThrowsError(try CaptureStore(readOnlyPath: emptyPath))

        // Valid v14 database opens read-only, serves queries, and rejects any write.
        let dbURL = directory.appendingPathComponent("capture.db")
        let writer = try CaptureStore(path: dbURL.path)
        let runID = try writer.startRun(at: 100)
        _ = try writer.record(
            Observation(
                sourceID: "mac:notificationcenter",
                sourceEventID: "banner-1",
                capturedAt: 101,
                description: "Messages, Maya, See you at 10, from iPhone",
                title: "Maya",
                subtitle: "",
                body: "See you at 10"
            ),
            runID: runID
        )

        let reader = try CaptureStore(readOnlyPath: dbURL.path)
        XCTAssertTrue(reader.isReadOnly)
        XCTAssertFalse(writer.isReadOnly)
        XCTAssertEqual(try reader.observationCount(), 1)
        XCTAssertEqual(try reader.inbox(InboxQuery()).map(\.title), ["Maya"])

        // Any mutation attempt on the read-only handle must fail with SQLITE_READONLY (8).
        XCTAssertThrowsError(try reader.createWorkspace(name: "ShouldFail")) { error in
            let storeError = error as? StoreError
            XCTAssertEqual(storeError?.sqliteCode, SQLITE_READONLY)
        }
        XCTAssertThrowsError(try reader.setFlag(1, flagged: true)) { error in
            let storeError = error as? StoreError
            XCTAssertEqual(storeError?.sqliteCode, SQLITE_READONLY)
        }
        XCTAssertEqual(try writer.workspaces().count, 0)
    }

    func testReadOnlyStoreReadsConcurrentlyUnderActiveWALWritesAndCompaction() async throws {
        let dbURL = directory.appendingPathComponent("concurrent-wal.db")
        let writer = try CaptureStore(path: dbURL.path)
        let runID = try writer.startRun(at: 1000)

        let totalBatches = 40
        let writerTask = Task.detached(priority: .userInitiated) {
            for i in 1...totalBatches {
                let app = i % 2 == 0 ? "Messages" : "Mail"
                let obs = Observation(
                    sourceID: "mac:notificationcenter",
                    sourceEventID: "evt-\(i)",
                    capturedAt: 1000 + Double(i),
                    description: "\(app), Sender \(i), Message body \(i), from iPhone",
                    title: "Sender \(i)",
                    subtitle: "",
                    body: "Message body \(i)"
                )
                _ = try writer.recordBatch([obs], runID: runID, at: 1000 + Double(i))
                if i % 10 == 0 {
                    _ = try writer.compactDatabase(databaseURL: dbURL, at: 1000 + Double(i))
                }
            }
        }

        // Launch 3 concurrent short-lived read-only connections mirroring headless CLI/MCP tool calls.
        let readerTasks = (0..<3).map { _ in
            Task.detached(priority: .utility) { () throws -> Int in
                let reader = try CaptureStore(readOnlyPath: dbURL.path, busyTimeoutMs: 5000)
                var maxSeen = 0
                for _ in 0..<30 {
                    let count = try reader.observationCount()
                    let entries = try reader.inbox(InboxQuery(limit: 50))
                    XCTAssertGreaterThanOrEqual(count, maxSeen, "Read-only WAL snapshots must observe monotonic commits.")
                    XCTAssertGreaterThanOrEqual(entries.count, count, "Subsequent read snapshot must be at least as fresh as prior count.")
                    XCTAssertLessThanOrEqual(entries.count, totalBatches)
                    maxSeen = entries.count
                    try await Task.sleep(nanoseconds: 1_000_000)
                }
                return maxSeen
            }
        }

        try await writerTask.value
        for task in readerTasks {
            _ = try await task.value
        }

        let finalReader = try CaptureStore(readOnlyPath: dbURL.path)
        XCTAssertEqual(try finalReader.observationCount(), totalBatches)
    }

    func testWALCheckpointStatusReportsCleanAndBlockedCheckpoints() throws {
        let dbURL = directory.appendingPathComponent("checkpoint.db")
        let writer = try CaptureStore(path: dbURL.path)
        let runID = try writer.startRun(at: 500)
        _ = try writer.record(
            Observation(
                sourceID: "mac:notificationcenter",
                sourceEventID: "cp-1",
                capturedAt: 501,
                description: "Mail, Digest, Body",
                title: "Digest",
                subtitle: "",
                body: "Body",
                explicitOrigin: .mac,
                explicitAppLabel: "Mail"
            ),
            runID: runID
        )

        let cleanStatus = try XCTUnwrap(writer.checkpointWAL(mode: "TRUNCATE"))
        XCTAssertFalse(cleanStatus.busy)

        // Hold an open read transaction on a separate read-only connection, write new frames,
        // and verify checkpointWAL(mode: "TRUNCATE") accurately reports busy == true.
        var rawReader: OpaquePointer?
        XCTAssertEqual(
            sqlite3_open_v2(dbURL.path, &rawReader, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil),
            SQLITE_OK
        )
        defer { sqlite3_close(rawReader) }
        XCTAssertEqual(sqlite3_exec(rawReader, "BEGIN DEFERRED; SELECT count(*) FROM observations;", nil, nil, nil), SQLITE_OK)

        _ = try writer.record(
            Observation(
                sourceID: "mac:notificationcenter",
                sourceEventID: "cp-2",
                capturedAt: 502,
                description: "Mail, Digest 2, Body 2",
                title: "Digest 2",
                subtitle: "",
                body: "Body 2",
                explicitOrigin: .mac,
                explicitAppLabel: "Mail"
            ),
            runID: runID
        )

        let blockedStatus = try XCTUnwrap(writer.checkpointWAL(mode: "TRUNCATE"))
        XCTAssertTrue(blockedStatus.busy, "An active read snapshot must be reported as busy by checkpointWAL.")

        XCTAssertEqual(sqlite3_exec(rawReader, "COMMIT;", nil, nil, nil), SQLITE_OK)
        let afterRelease = try XCTUnwrap(writer.checkpointWAL(mode: "TRUNCATE"))
        XCTAssertFalse(afterRelease.busy)
    }
}
