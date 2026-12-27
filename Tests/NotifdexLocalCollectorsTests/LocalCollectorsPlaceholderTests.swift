import XCTest
import Foundation
import CSQLite
import NotifdexArchive
#if os(macOS)
@testable import NotifdexLocalCollectors
#endif

final class LocalCollectorsPlaceholderTests: XCTestCase {
    #if os(macOS)
    func testReadOnlySQLiteSnapshotReadsWALDatabaseAndCleansUpTempDir() throws {
        let baseDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-local-collector-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: baseDir) }

        let dbURL = baseDir.appendingPathComponent("fixture.sqlite")
        var writer: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(dbURL.path, &writer, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
        defer {
            if let writer {
                sqlite3_close(writer)
            }
        }
        guard let db = writer else {
            XCTFail("Expected writer handle")
            return
        }

        XCTAssertEqual(sqlite3_exec(db, "PRAGMA journal_mode = WAL;", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(
            sqlite3_exec(db, "CREATE TABLE messages (ROWID INTEGER PRIMARY KEY, body TEXT, payload BLOB);", nil, nil, nil),
            SQLITE_OK
        )
        XCTAssertEqual(
            sqlite3_exec(db, "INSERT INTO messages (ROWID, body, payload) VALUES (1, 'hello', X'CAFEBABE');", nil, nil, nil),
            SQLITE_OK
        )

        XCTAssertEqual(LocalDBAccessProbe.probe(databaseURL: dbURL), .available)

        let rows: [(Int64, String, Data?)] = try ReadOnlySQLiteSnapshot.withSnapshot(
            at: dbURL,
            strategy: .tempSnapshotCopy
        ) { snapshot in
            XCTAssertTrue(snapshot.usedTempSnapshot)
            XCTAssertTrue(try snapshot.tableExists("messages"))
            XCTAssertFalse(try snapshot.tableExists("nonexistent_table"))

            let cols = try snapshot.tableColumns(table: "messages")
            XCTAssertEqual(cols, Set(["ROWID", "body", "payload"]))
            XCTAssertTrue(try snapshot.hasRequiredColumns(["rowid", "BODY"], inTable: "messages", caseInsensitive: true))

            // Verify query_only = ON rejects writes strictly.
            XCTAssertThrowsError(
                try snapshot.query(
                    sql: "INSERT INTO messages (ROWID, body) VALUES (2, 'forbidden')",
                    context: "verify_readonly",
                    decode: { _ in 0 }
                )
            )

            return try snapshot.query(
                sql: "SELECT ROWID, body, payload FROM messages ORDER BY ROWID ASC",
                context: "read_messages"
            ) { stmt in
                (
                    ReadOnlySQLiteSnapshot.columnInt64(stmt, index: 0),
                    ReadOnlySQLiteSnapshot.columnText(stmt, index: 1),
                    ReadOnlySQLiteSnapshot.columnBlob(stmt, index: 2)
                )
            }
        }

        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].0, 1)
        XCTAssertEqual(rows[0].1, "hello")
        XCTAssertEqual(rows[0].2, Data([0xCA, 0xFE, 0xBA, 0xBE]))
    }

    func testProbeMissingDatabaseReturnsMissingStatusAndError() {
        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-missing-\(UUID().uuidString).sqlite")
        XCTAssertEqual(LocalDBAccessProbe.probe(databaseURL: missingURL), .missingDatabase)

        XCTAssertThrowsError(try ReadOnlySQLiteSnapshot(databaseURL: missingURL)) { error in
            guard let collectorError = error as? LocalCollectorError else {
                XCTFail("Expected LocalCollectorError")
                return
            }
            XCTAssertEqual(collectorError.code, .databaseNotFound)
            XCTAssertFalse(collectorError.description.contains(missingURL.lastPathComponent))
        }
    }
    #endif
}
