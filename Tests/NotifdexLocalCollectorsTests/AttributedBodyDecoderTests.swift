import XCTest
import Foundation
import CSQLite
#if os(macOS)
@testable import NotifdexLocalCollectors
#endif

final class AttributedBodyDecoderTests: XCTestCase {
    #if os(macOS)

    // MARK: - Typedstream Decoding

    func testDecodesTypedStreamShortASCIIAndEmoji() {
        let shortText = "Coffee at 3pm? ☕️🚀"
        let blob = AttributedBodyDecoder.encodeTypedStreamForTesting(shortText)
        XCTAssertEqual(AttributedBodyDecoder.decode(blob), shortText)
    }

    func testDecodesTypedStreamLongTwoByteLELength() {
        // UTF-8 byte length > 127 triggers 0x81 2-byte little-endian length encoding.
        let longText = String(repeating: "Notifdex passive sync message — こんにちは 🌍 ", count: 12)
        XCTAssertGreaterThan(longText.utf8.count, 0x80)
        let blob = AttributedBodyDecoder.encodeTypedStreamForTesting(longText, lengthEncoding: .twoByteLE)
        XCTAssertEqual(AttributedBodyDecoder.decode(blob), longText)
    }

    func testDecodesTypedStreamFourByteAndEightByteLELengths() {
        let sample = "Multi-byte payload: café naïve 日本語 👨‍👩‍👧‍👦"

        let fourByteBlob = AttributedBodyDecoder.encodeTypedStreamForTesting(sample, lengthEncoding: .fourByteLE)
        XCTAssertEqual(AttributedBodyDecoder.decode(fourByteBlob), sample)

        let eightByteBlob = AttributedBodyDecoder.encodeTypedStreamForTesting(sample, lengthEncoding: .eightByteLE)
        XCTAssertEqual(AttributedBodyDecoder.decode(eightByteBlob), sample)
    }

    func testDecodesTypedStreamMutableAttributedStringClassChainVariant() {
        // Real macOS NSMutableAttributedString typedstream emits `0x01 0x95 0x84 0x01 0x2B` after `NSString`.
        let text = "Mutable attributed body 🎉"
        let utf8 = [UInt8](text.utf8)
        var bytes: [UInt8] = [
            0x04, 0x0B,
            0x73, 0x74, 0x72, 0x65, 0x61, 0x6D, 0x74, 0x79, 0x70, 0x65, 0x64,
            0x81, 0xE8, 0x03, 0x84, 0x01, 0x40, 0x84, 0x84, 0x84,
            0x19
        ]
        bytes.append(contentsOf: Array("NSMutableAttributedString".utf8))
        bytes.append(contentsOf: [0x00, 0x84, 0x84, 0x12])
        bytes.append(contentsOf: Array("NSAttributedString".utf8))
        bytes.append(contentsOf: [0x00, 0x84, 0x84, 0x08])
        bytes.append(contentsOf: Array("NSObject".utf8))
        bytes.append(contentsOf: [0x00, 0x85, 0x92, 0x84, 0x84, 0x84, 0x0F])
        bytes.append(contentsOf: Array("NSMutableString".utf8))
        bytes.append(contentsOf: [0x01, 0x84, 0x84, 0x08])
        bytes.append(contentsOf: Array("NSString".utf8))
        bytes.append(contentsOf: [0x01, 0x95, 0x84, 0x01, 0x2B, UInt8(utf8.count)])
        bytes.append(contentsOf: utf8)
        bytes.append(contentsOf: [0x86, 0x86])

        XCTAssertEqual(AttributedBodyDecoder.decode(Data(bytes)), text)
    }

    // MARK: - NSKeyedUnarchiver Fallback

    func testDecodesNSKeyedArchiverAttributedStringFallback() throws {
        let expected = "Keyed archiver fallback with emoji 🎯 and accents: résumé"
        let blob = try AttributedBodyDecoder.encodeKeyedArchiveForTesting(expected)
        XCTAssertTrue(blob.starts(with: Data("bplist00".utf8)))
        XCTAssertEqual(AttributedBodyDecoder.decode(blob), expected)
    }

    // MARK: - Malformed / Corrupted / Truncated Safety

    func testHandlesEmptyNilTruncatedOverflowAndMalformedBlobsWithoutCrashing() {
        XCTAssertNil(AttributedBodyDecoder.decode(nil))
        XCTAssertNil(AttributedBodyDecoder.decode(Data()))

        // Truncate a valid typedstream blob at every prefix before the full payload finishes.
        let sample = "Boundary test string"
        let validBlob = AttributedBodyDecoder.encodeTypedStreamForTesting(sample)
        // Find where the UTF-8 string ends in validBlob.
        guard let sampleRange = validBlob.range(of: Data(sample.utf8)) else {
            XCTFail("Expected sample UTF-8 bytes inside encoded fixture")
            return
        }
        for cutLength in 0..<sampleRange.upperBound {
            let truncated = validBlob.prefix(cutLength)
            XCTAssertNil(
                AttributedBodyDecoder.decode(Data(truncated)),
                "Expected nil for truncated length \(cutLength)"
            )
        }

        // Malicious 8-byte length overflow (`UInt64.max` and `Int64.max`).
        var overflowMaxUInt64 = Array("NSString".utf8) + [0x01, 0x94, 0x84, 0x01, 0x2B, 0x83]
        overflowMaxUInt64.append(contentsOf: [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x41])
        XCTAssertNil(AttributedBodyDecoder.decode(Data(overflowMaxUInt64)))

        var overflowMaxInt64 = Array("NSString".utf8) + [0x01, 0x94, 0x84, 0x01, 0x2B, 0x83]
        overflowMaxInt64.append(contentsOf: [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F, 0x41])
        XCTAssertNil(AttributedBodyDecoder.decode(Data(overflowMaxInt64)))

        // Unknown length tags (0x80, 0x84, 0xFF).
        for badTag: UInt8 in [0x80, 0x84, 0xFE, 0xFF] {
            let badBlob = Array("NSString".utf8) + [0x01, 0x94, 0x84, 0x01, 0x2B, badTag, 0x41, 0x42]
            XCTAssertNil(AttributedBodyDecoder.decode(Data(badBlob)))
        }

        // Invalid UTF-8 bytes inside declared length.
        let invalidUTF8 = Array("NSString".utf8) + [0x01, 0x94, 0x84, 0x01, 0x2B, 0x03, 0xFF, 0xFE, 0x80, 0x86]
        XCTAssertNil(AttributedBodyDecoder.decode(Data(invalidUTF8)))

        // Corrupted bplist00 header.
        let corruptBPList = Data("bplist00_not_a_real_archive".utf8)
        XCTAssertNil(AttributedBodyDecoder.decode(corruptBPList))

        // Deterministic pseudo-random byte fuzzing.
        var state: UInt64 = 0x1234_5678_9ABC_DEF0
        for size in [1, 4, 16, 64, 256] {
            var randomBytes = [UInt8](repeating: 0, count: size)
            for i in 0..<size {
                state = state &* 6_364_136_223_846_793_005 &+ 1
                randomBytes[i] = UInt8(truncatingIfNeeded: state >> 56)
            }
            XCTAssertNil(AttributedBodyDecoder.decode(Data(randomBytes)))
        }
    }

    // MARK: - ReadOnlySQLiteSnapshot & LocalDBAccessProbe Contracts

    func testReadOnlySQLiteSnapshotReadsWALDatabaseAndRejectsWrites() throws {
        let baseDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-local-collector-snap-\(UUID().uuidString)", isDirectory: true)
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

    func testProbeMissingDatabaseReturnsMissingStatusAndNonPIIError() {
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
