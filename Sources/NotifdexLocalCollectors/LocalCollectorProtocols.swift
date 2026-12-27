#if os(macOS)
import Foundation
import Darwin
import CSQLite
import NotifdexArchive

/// Strictly non-PII error codes emitted by passive macOS local database collectors.
public enum LocalCollectorErrorCode: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case databaseNotFound = "database_not_found"
    case fullDiskAccessDenied = "full_disk_access_denied"
    case databaseLocked = "database_locked"
    case openFailed = "open_failed"
    case queryFailed = "query_failed"
    case schemaDrift = "schema_drift"
    case unsupportedPlatform = "unsupported_platform"
}

/// Structured, strictly non-PII error thrown by `LocalDBCollector` implementations and `ReadOnlySQLiteSnapshot`.
/// Never embeds raw `sqlite3_errmsg`, file paths, message text, or contact handles.
public struct LocalCollectorError: Error, LocalizedError, Equatable, Hashable, Sendable, CustomStringConvertible {
    public let code: LocalCollectorErrorCode
    public let sqliteCode: Int32?
    public let context: String

    public init(
        code: LocalCollectorErrorCode,
        sqliteCode: Int32? = nil,
        context: String
    ) {
        self.code = code
        self.sqliteCode = sqliteCode
        self.context = context
    }

    /// Maps an arbitrary thrown error to a strictly non-PII collector error code string,
    /// never leaking raw error descriptions, file paths, contact handles, or message content.
    public static func nonPIIErrorCode(from error: Error) -> String {
        if let localError = error as? LocalCollectorError {
            return localError.code.rawValue
        }
        return "sync_failed"
    }

    public var description: String {
        if let sqliteCode {
            return "local_collector_error(code=\(code.rawValue),sqlite=\(sqliteCode),ctx=\(context))"
        }
        return "local_collector_error(code=\(code.rawValue),ctx=\(context))"
    }

    public var errorDescription: String? { description }
}

/// Read accessibility status for a third-party macOS local SQLite database.
public enum LocalDBAccessStatus: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case available = "available"
    case missingDatabase = "missing_database"
    case fullDiskAccessDenied = "full_disk_access_denied"
    case unreadable = "unreadable"
}

/// Summary returned after an incremental passive local DB collection pass.
public struct LocalDBCollectionSummary: Codable, Equatable, Hashable, Sendable {
    public let providerID: String
    public let conversationsSynced: Int
    public let messagesIngested: Int
    public let handoffsUpgraded: Int
    public let cursorValue: String?
    public let collectedAt: Date

    public init(
        providerID: String,
        conversationsSynced: Int = 0,
        messagesIngested: Int = 0,
        handoffsUpgraded: Int = 0,
        cursorValue: String? = nil,
        collectedAt: Date = Date()
    ) {
        self.providerID = providerID
        self.conversationsSynced = max(0, conversationsSynced)
        self.messagesIngested = max(0, messagesIngested)
        self.handoffsUpgraded = max(0, handoffsUpgraded)
        self.cursorValue = cursorValue
        self.collectedAt = collectedAt
    }
}

/// Protocol implemented by passive read-only macOS local database collectors (e.g. Messages, WhatsApp, Mail).
/// All implementations MUST be strictly macOS-only and NEVER write to third-party databases.
public protocol LocalDBCollector: Sendable {
    var providerID: String { get }
    var displayName: String { get }
    var databaseURL: URL { get }

    func accessStatus() -> LocalDBAccessStatus
    func collectIncremental(into store: ArchiveStore, limit: Int) throws -> LocalDBCollectionSummary
}

/// Lightweight POSIX probe for Full Disk Access (FDA) and third-party SQLite database readability.
public enum LocalDBAccessProbe {
    /// Checks whether a local SQLite database file exists and is readable without mutating it.
    public static func probe(databaseURL: URL) -> LocalDBAccessStatus {
        let path = databaseURL.path
        guard !path.isEmpty else { return .missingDatabase }

        let fd = Darwin.open(path, O_RDONLY)
        if fd < 0 {
            let err = errno
            switch err {
            case EPERM, EACCES:
                return .fullDiskAccessDenied
            case ENOENT, ENOTDIR:
                return .missingDatabase
            default:
                return .unreadable
            }
        }
        defer { _ = Darwin.close(fd) }

        var st = stat()
        guard Darwin.fstat(fd, &st) == 0 else {
            let err = errno
            if err == EPERM || err == EACCES {
                return .fullDiskAccessDenied
            }
            return .unreadable
        }

        // Reject directories or non-regular files.
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            return .unreadable
        }

        // Verify at least 16 bytes can be read (or file is empty).
        var header = [UInt8](repeating: 0, count: 16)
        let bytesRead = Darwin.read(fd, &header, header.count)
        if bytesRead < 0 {
            let err = errno
            if err == EPERM || err == EACCES {
                return .fullDiskAccessDenied
            }
            return .unreadable
        }

        return .available
    }

    /// Best-effort Full Disk Access heuristic across one or more TCC-protected database URLs.
    /// Returns `false` if any probed URL explicitly reports `.fullDiskAccessDenied`.
    public static func hasFullDiskAccess(probeURLs: [URL]? = nil) -> Bool {
        let targets: [URL]
        if let probeURLs, !probeURLs.isEmpty {
            targets = probeURLs
        } else {
            let home = FileManager.default.homeDirectoryForCurrentUser
            targets = [
                home.appendingPathComponent("Library/Messages/chat.db"),
                home.appendingPathComponent("Library/Mail/V10/MailData/Envelope Index")
            ]
        }

        var sawAvailable = false
        for url in targets {
            switch probe(databaseURL: url) {
            case .fullDiskAccessDenied:
                return false
            case .available:
                sawAvailable = true
            case .missingDatabase, .unreadable:
                continue
            }
        }
        return sawAvailable
    }
}

/// Passive, strictly `SQLITE_OPEN_READONLY` SQLite snapshot reader for third-party macOS databases.
///
/// Guarantees:
/// - Always opens with `SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX` and executes
///   `PRAGMA busy_timeout = <ms>; PRAGMA query_only = ON;`.
/// - Supports direct read-only open with automatic fallback to an ephemeral temp-directory
///   snapshot copy (`.db` + `-wal` + `-shm`) when a third-party app holds a WAL lock.
/// - Always deletes any ephemeral snapshot directory immediately via `close()` / `defer`.
/// - Never logs or embeds raw `sqlite3_errmsg` strings or file paths in thrown errors.
public final class ReadOnlySQLiteSnapshot {
    public enum OpenStrategy: Sendable, Equatable {
        /// Open the target database directly with `SQLITE_OPEN_READONLY`.
        case directReadOnly
        /// Copy `.db` (plus `-wal`/`-shm` if present) into an ephemeral `0700` temp directory and open read-only.
        case tempSnapshotCopy
        /// Try direct read-only first; fall back to `tempSnapshotCopy` if locked or WAL-protected.
        case directWithSnapshotFallback
    }

    public static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public let usedTempSnapshot: Bool

    private var connection: OpaquePointer?
    private let tempDirectoryURL: URL?

    /// Opens a passive read-only snapshot, invokes `body`, and guarantees immediate handle & temp-dir cleanup.
    public static func withSnapshot<T>(
        at databaseURL: URL,
        strategy: OpenStrategy = .directWithSnapshotFallback,
        busyTimeoutMs: Int32 = 3000,
        _ body: (ReadOnlySQLiteSnapshot) throws -> T
    ) throws -> T {
        let snapshot = try ReadOnlySQLiteSnapshot(
            databaseURL: databaseURL,
            strategy: strategy,
            busyTimeoutMs: busyTimeoutMs
        )
        defer { snapshot.close() }
        return try body(snapshot)
    }

    public init(
        databaseURL: URL,
        strategy: OpenStrategy = .directWithSnapshotFallback,
        busyTimeoutMs: Int32 = 3000
    ) throws {
        let clampedTimeout = max(0, busyTimeoutMs)

        switch LocalDBAccessProbe.probe(databaseURL: databaseURL) {
        case .available:
            break
        case .missingDatabase:
            throw LocalCollectorError(code: .databaseNotFound, context: "probe_database")
        case .fullDiskAccessDenied:
            throw LocalCollectorError(code: .fullDiskAccessDenied, context: "probe_database")
        case .unreadable:
            throw LocalCollectorError(code: .openFailed, context: "probe_database")
        }

        switch strategy {
        case .directReadOnly:
            let handle = try Self.openAndConfigureReadOnly(
                path: databaseURL.path,
                busyTimeoutMs: clampedTimeout,
                context: "open_direct_readonly"
            )
            self.connection = handle
            self.tempDirectoryURL = nil
            self.usedTempSnapshot = false

        case .tempSnapshotCopy:
            let (handle, tempDir) = try Self.openTempSnapshot(
                sourceURL: databaseURL,
                busyTimeoutMs: clampedTimeout
            )
            self.connection = handle
            self.tempDirectoryURL = tempDir
            self.usedTempSnapshot = true

        case .directWithSnapshotFallback:
            do {
                let handle = try Self.openAndConfigureReadOnly(
                    path: databaseURL.path,
                    busyTimeoutMs: clampedTimeout,
                    context: "open_direct_readonly"
                )
                self.connection = handle
                self.tempDirectoryURL = nil
                self.usedTempSnapshot = false
            } catch let error as LocalCollectorError where Self.shouldFallbackToTempSnapshot(error) {
                let (handle, tempDir) = try Self.openTempSnapshot(
                    sourceURL: databaseURL,
                    busyTimeoutMs: clampedTimeout
                )
                self.connection = handle
                self.tempDirectoryURL = tempDir
                self.usedTempSnapshot = true
            }
        }
    }

    deinit {
        close()
    }

    /// Closes the SQLite handle and immediately deletes any ephemeral snapshot directory.
    public func close() {
        if let db = connection {
            sqlite3_close_v2(db)
            connection = nil
        }
        if let tempDirectoryURL {
            try? FileManager.default.removeItem(at: tempDirectoryURL)
        }
    }

    /// Provides scoped access to the underlying `SQLITE_OPEN_READONLY` connection handle.
    public func withConnection<T>(_ body: (OpaquePointer) throws -> T) throws -> T {
        guard let db = connection else {
            throw LocalCollectorError(code: .openFailed, context: "snapshot_closed")
        }
        return try body(db)
    }

    /// Returns `true` if `tableName` exists in `sqlite_master` (`type IN ('table', 'view')`).
    public func tableExists(_ tableName: String) throws -> Bool {
        guard Self.isSafeSQLIdentifier(tableName) else {
            throw LocalCollectorError(code: .schemaDrift, context: "invalid_table_identifier")
        }
        let rows = try query(
            sql: "SELECT 1 FROM sqlite_master WHERE type IN ('table', 'view') AND name = ? LIMIT 1",
            context: "table_exists",
            bind: { stmt in
                Self.bindText(stmt, index: 1, value: tableName)
            },
            decode: { _ in true }
        )
        return !rows.isEmpty
    }

    /// Returns the set of exact column names declared on `table` via `PRAGMA table_info`,
    /// enabling graceful schema-drift detection across macOS and third-party app versions.
    public func tableColumns(table: String) throws -> Set<String> {
        guard Self.isSafeSQLIdentifier(table) else {
            throw LocalCollectorError(code: .schemaDrift, context: "invalid_table_identifier")
        }
        let names = try query(
            sql: "PRAGMA table_info(\"\(table)\")",
            context: "table_columns",
            decode: { stmt in
                Self.columnText(stmt, index: 1)
            }
        )
        return Set(names.filter { !$0.isEmpty })
    }

    /// Convenience helper checking whether `table` contains all `required` columns.
    public func hasRequiredColumns(
        _ required: Set<String>,
        inTable table: String,
        caseInsensitive: Bool = false
    ) throws -> Bool {
        let actual = try tableColumns(table: table)
        if caseInsensitive {
            let loweredActual = Set(actual.map { $0.lowercased() })
            let loweredRequired = Set(required.map { $0.lowercased() })
            return loweredRequired.isSubset(of: loweredActual)
        }
        return required.isSubset(of: actual)
    }

    /// Prepares, binds, steps, and decodes a read-only SQL query with guaranteed statement finalization.
    public func query<T>(
        sql: String,
        context: String,
        bind: ((OpaquePointer) -> Void)? = nil,
        decode: (OpaquePointer) throws -> T
    ) throws -> [T] {
        try withConnection { db in
            var statement: OpaquePointer?
            let prepareRC = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
            guard prepareRC == SQLITE_OK, let stmt = statement else {
                let errCode = sqlite3_errcode(db)
                throw LocalCollectorError(
                    code: Self.mapSQLiteErrorCode(errCode, fallback: .queryFailed),
                    sqliteCode: errCode,
                    context: context
                )
            }
            defer { sqlite3_finalize(stmt) }

            bind?(stmt)

            var results: [T] = []
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    results.append(try decode(stmt))
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    let errCode = sqlite3_errcode(db)
                    throw LocalCollectorError(
                        code: Self.mapSQLiteErrorCode(errCode, fallback: .queryFailed),
                        sqliteCode: errCode,
                        context: context
                    )
                }
            }
            return results
        }
    }

    // MARK: - Bind & Column Decode Helpers

    public static func bindText(_ statement: OpaquePointer, index: Int32, value: String?) {
        if let value {
            sqlite3_bind_text(statement, index, value, -1, sqliteTransient)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    public static func bindInt64(_ statement: OpaquePointer, index: Int32, value: Int64?) {
        if let value {
            sqlite3_bind_int64(statement, index, value)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    public static func bindInt32(_ statement: OpaquePointer, index: Int32, value: Int32?) {
        if let value {
            sqlite3_bind_int(statement, index, value)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    public static func bindDouble(_ statement: OpaquePointer, index: Int32, value: Double?) {
        if let value {
            sqlite3_bind_double(statement, index, value)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    public static func columnText(_ statement: OpaquePointer, index: Int32) -> String {
        guard let cStr = sqlite3_column_text(statement, index) else { return "" }
        return String(cString: cStr)
    }

    public static func columnOptionalText(_ statement: OpaquePointer, index: Int32) -> String? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL,
              let cStr = sqlite3_column_text(statement, index) else {
            return nil
        }
        return String(cString: cStr)
    }

    public static func columnInt64(_ statement: OpaquePointer, index: Int32) -> Int64 {
        sqlite3_column_int64(statement, index)
    }

    public static func columnOptionalInt64(_ statement: OpaquePointer, index: Int32) -> Int64? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL else {
            return nil
        }
        return sqlite3_column_int64(statement, index)
    }

    public static func columnInt32(_ statement: OpaquePointer, index: Int32) -> Int32 {
        sqlite3_column_int(statement, index)
    }

    public static func columnDouble(_ statement: OpaquePointer, index: Int32) -> Double {
        sqlite3_column_double(statement, index)
    }

    public static func columnOptionalDouble(_ statement: OpaquePointer, index: Int32) -> Double? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL else {
            return nil
        }
        return sqlite3_column_double(statement, index)
    }

    public static func columnBlob(_ statement: OpaquePointer, index: Int32) -> Data? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL else {
            return nil
        }
        let byteCount = Int(sqlite3_column_bytes(statement, index))
        guard byteCount > 0, let bytes = sqlite3_column_blob(statement, index) else {
            return byteCount == 0 ? Data() : nil
        }
        return Data(bytes: bytes, count: byteCount)
    }

    // MARK: - Private Open & Snapshot Implementation

    private static func openAndConfigureReadOnly(
        path: String,
        busyTimeoutMs: Int32,
        context: String
    ) throws -> OpaquePointer {
        var handle: OpaquePointer?
        let flags: Int32 = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK, let db = handle else {
            let errCode = handle.map { sqlite3_errcode($0) } ?? rc
            if let handle {
                sqlite3_close(handle)
            }
            throw LocalCollectorError(
                code: mapSQLiteErrorCode(errCode, fallback: .openFailed),
                sqliteCode: errCode,
                context: context
            )
        }

        do {
            sqlite3_busy_timeout(db, busyTimeoutMs)
            try executePragma(db, sql: "PRAGMA busy_timeout = \(busyTimeoutMs);", context: "pragma_busy_timeout")
            try executePragma(db, sql: "PRAGMA query_only = ON;", context: "pragma_query_only")
            try verifyReadableSchema(db)
            return db
        } catch {
            sqlite3_close(db)
            throw error
        }
    }

    private static func openTempSnapshot(
        sourceURL: URL,
        busyTimeoutMs: Int32
    ) throws -> (OpaquePointer, URL) {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory
            .appendingPathComponent("notifdex-local-snap-\(UUID().uuidString.lowercased())", isDirectory: true)

        do {
            try fm.createDirectory(
                at: tempDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw LocalCollectorError(code: .openFailed, context: "snapshot_create_dir")
        }

        do {
            let destDB = tempDir.appendingPathComponent("snapshot.sqlite")
            try copyReadOnlyFile(from: sourceURL, to: destDB, required: true)

            let walSource = URL(fileURLWithPath: sourceURL.path + "-wal")
            let walDest = URL(fileURLWithPath: destDB.path + "-wal")
            try copyReadOnlyFile(from: walSource, to: walDest, required: false)

            let shmSource = URL(fileURLWithPath: sourceURL.path + "-shm")
            let shmDest = URL(fileURLWithPath: destDB.path + "-shm")
            try copyReadOnlyFile(from: shmSource, to: shmDest, required: false)

            let handle = try openAndConfigureReadOnly(
                path: destDB.path,
                busyTimeoutMs: busyTimeoutMs,
                context: "open_temp_snapshot_readonly"
            )
            return (handle, tempDir)
        } catch {
            try? fm.removeItem(at: tempDir)
            throw error
        }
    }

    private static func copyReadOnlyFile(from sourceURL: URL, to destinationURL: URL, required: Bool) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: sourceURL.path) else {
            if required {
                throw LocalCollectorError(code: .databaseNotFound, context: "snapshot_copy_missing")
            }
            return
        }

        do {
            try fm.copyItem(at: sourceURL, to: destinationURL)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destinationURL.path)
        } catch let error as NSError {
            let isPermissionDenied = error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoPermissionError
                || (error.domain == NSPOSIXErrorDomain && (error.code == Int(EPERM) || error.code == Int(EACCES)))
            if isPermissionDenied {
                throw LocalCollectorError(code: .fullDiskAccessDenied, context: "snapshot_copy_permission")
            }
            if !required {
                let isMissing = (error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError)
                    || (error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT))
                if isMissing {
                    return
                }
            }
            throw LocalCollectorError(code: .openFailed, context: "snapshot_copy_failed")
        }
    }

    private static func executePragma(_ db: OpaquePointer, sql: String, context: String) throws {
        let rc = sqlite3_exec(db, sql, nil, nil, nil)
        guard rc == SQLITE_OK else {
            let errCode = sqlite3_errcode(db)
            throw LocalCollectorError(
                code: mapSQLiteErrorCode(errCode, fallback: .openFailed),
                sqliteCode: errCode,
                context: context
            )
        }
    }

    private static func verifyReadableSchema(_ db: OpaquePointer) throws {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, "SELECT 1 FROM sqlite_master LIMIT 1", -1, &stmt, nil)
        guard rc == SQLITE_OK, let statement = stmt else {
            let errCode = sqlite3_errcode(db)
            throw LocalCollectorError(
                code: mapSQLiteErrorCode(errCode, fallback: .openFailed),
                sqliteCode: errCode,
                context: "verify_readable_schema"
            )
        }
        defer { sqlite3_finalize(statement) }
        let stepRC = sqlite3_step(statement)
        guard stepRC == SQLITE_ROW || stepRC == SQLITE_DONE else {
            let errCode = sqlite3_errcode(db)
            throw LocalCollectorError(
                code: mapSQLiteErrorCode(errCode, fallback: .openFailed),
                sqliteCode: errCode,
                context: "verify_readable_schema"
            )
        }
    }

    private static func shouldFallbackToTempSnapshot(_ error: LocalCollectorError) -> Bool {
        if error.code == .databaseLocked {
            return true
        }
        guard let code = error.sqliteCode else { return false }
        return code == SQLITE_BUSY
            || code == SQLITE_LOCKED
            || code == SQLITE_CANTOPEN
            || code == SQLITE_READONLY
            || code == SQLITE_IOERR
            || code == SQLITE_PROTOCOL
    }

    private static func mapSQLiteErrorCode(
        _ sqliteCode: Int32,
        fallback: LocalCollectorErrorCode
    ) -> LocalCollectorErrorCode {
        switch sqliteCode {
        case SQLITE_BUSY, SQLITE_LOCKED:
            return .databaseLocked
        case SQLITE_PERM:
            return .fullDiskAccessDenied
        default:
            return fallback
        }
    }

    private static func isSafeSQLIdentifier(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 128 else { return false }
        for scalar in name.unicodeScalars {
            let valid = (scalar.value >= 48 && scalar.value <= 57) // 0-9
                || (scalar.value >= 65 && scalar.value <= 90) // A-Z
                || (scalar.value >= 97 && scalar.value <= 122) // a-z
                || scalar.value == 95 // _
            if !valid {
                return false
            }
        }
        return true
    }
}
#endif
