import Foundation
import CSQLite

/// Structured, strictly non-PII errors thrown by `ArchiveDatabase` and `ArchiveStore`.
/// Never wraps raw `sqlite3_errmsg` strings to guarantee zero PII/data leakage in logs or diagnostics.
public enum ArchiveDatabaseError: Error, LocalizedError, Equatable, Sendable, CustomStringConvertible {
    case openFailed(sqliteCode: Int32, extendedCode: Int32)
    case readOnlyDatabase(operation: String)
    case migrationFailed(version: Int32, sqliteCode: Int32, extendedCode: Int32)
    case unsupportedSchemaVersion(found: Int32, maxSupported: Int32)
    case prepareFailed(operation: String, sqliteCode: Int32, extendedCode: Int32)
    case stepFailed(operation: String, sqliteCode: Int32, extendedCode: Int32)
    case executeFailed(operation: String, sqliteCode: Int32, extendedCode: Int32)
    case invalidArgument(field: String)
    case schemaResourceMissing
    case databaseClosed

    public var description: String {
        switch self {
        case let .openFailed(code, ext):
            return "archive_db_open_failed(sqlite=\(code)/\(ext))"
        case let .readOnlyDatabase(operation):
            return "archive_db_readonly(op=\(operation))"
        case let .migrationFailed(version, code, ext):
            return "archive_db_migration_failed(v=\(version),sqlite=\(code)/\(ext))"
        case let .unsupportedSchemaVersion(found, maxSupported):
            return "archive_db_unsupported_version(found=\(found),max=\(maxSupported))"
        case let .prepareFailed(operation, code, ext):
            return "archive_db_prepare_failed(op=\(operation),sqlite=\(code)/\(ext))"
        case let .stepFailed(operation, code, ext):
            return "archive_db_step_failed(op=\(operation),sqlite=\(code)/\(ext))"
        case let .executeFailed(operation, code, ext):
            return "archive_db_execute_failed(op=\(operation),sqlite=\(code)/\(ext))"
        case let .invalidArgument(field):
            return "archive_db_invalid_argument(field=\(field))"
        case .schemaResourceMissing:
            return "archive_db_schema_resource_missing"
        case .databaseClosed:
            return "archive_db_closed"
        }
    }

    public var errorDescription: String? { description }
}

/// Independent WAL-mode SQLite connection manager for `archive.sqlite`.
/// Provides a strictly serialized writer connection alongside a pool of concurrent read-only connections.
/// Completely decoupled from `capture.sqlite` and CloudKit.
public final class ArchiveDatabase: @unchecked Sendable {
    public let path: String
    public let isReadOnly: Bool
    public let isInMemory: Bool
    public let busyTimeoutMs: Int32

    private let writerQueue = DispatchQueue(label: "com.notifdex.archive.database.writer")
    private var writerConnection: OpaquePointer?

    private let poolLock = NSLock()
    private let poolSemaphore: DispatchSemaphore
    private var availableReaders: [OpaquePointer] = []
    private var allReaders: [OpaquePointer] = []
    private var isClosed: Bool = false

    public static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(
        path: String,
        readOnly: Bool = false,
        readPoolSize: Int = 4,
        busyTimeoutMs: Int32 = 5000
    ) throws {
        guard !path.isEmpty else {
            throw ArchiveDatabaseError.invalidArgument(field: "path")
        }
        let memoryDB = path == ":memory:" || path.hasPrefix("file::memory:")
        if memoryDB && readOnly {
            throw ArchiveDatabaseError.invalidArgument(field: "readOnly_in_memory")
        }

        self.path = path
        self.isReadOnly = readOnly
        self.isInMemory = memoryDB
        self.busyTimeoutMs = max(0, busyTimeoutMs)
        let effectivePoolSize = memoryDB ? 1 : max(1, min(readPoolSize, 16))
        self.poolSemaphore = DispatchSemaphore(value: effectivePoolSize)

        if !memoryDB && !readOnly {
            let dbURL = URL(fileURLWithPath: path)
            let parentDir = dbURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
            Self.applyFileProtectionAndBackupExclusion(atPath: path)
        }

        do {
            if !readOnly {
                let writer = try Self.openConnection(
                    path: path,
                    readOnly: false,
                    busyTimeoutMs: self.busyTimeoutMs
                )
                self.writerConnection = writer

                try Self.executeRaw(writer, sql: "PRAGMA busy_timeout = \(self.busyTimeoutMs)", operation: "pragma_busy_timeout")
                try Self.executeRaw(writer, sql: "PRAGMA foreign_keys = ON", operation: "pragma_foreign_keys")
                if !memoryDB {
                    try Self.executeRaw(writer, sql: "PRAGMA journal_mode = WAL", operation: "pragma_journal_mode")
                    try Self.executeRaw(writer, sql: "PRAGMA synchronous = NORMAL", operation: "pragma_synchronous")
                }

                try ArchiveMigrations.migrate(database: writer)

                if !memoryDB {
                    Self.applyFileProtectionAndBackupExclusion(atPath: path)
                }
            }

            if !memoryDB {
                var openedReaders: [OpaquePointer] = []
                openedReaders.reserveCapacity(effectivePoolSize)
                for _ in 0..<effectivePoolSize {
                    let reader = try Self.openConnection(
                        path: path,
                        readOnly: true,
                        busyTimeoutMs: self.busyTimeoutMs
                    )
                    do {
                        try Self.executeRaw(reader, sql: "PRAGMA busy_timeout = \(self.busyTimeoutMs)", operation: "reader_pragma_busy_timeout")
                        try Self.executeRaw(reader, sql: "PRAGMA query_only = ON", operation: "reader_pragma_query_only")
                        try Self.executeRaw(reader, sql: "PRAGMA foreign_keys = ON", operation: "reader_pragma_foreign_keys")
                        if readOnly {
                            let version = try Self.scalarInt32(reader, sql: "PRAGMA user_version", operation: "reader_user_version")
                            guard version >= 1 && version <= ArchiveMigrations.currentSchemaVersion else {
                                throw ArchiveDatabaseError.unsupportedSchemaVersion(
                                    found: version,
                                    maxSupported: ArchiveMigrations.currentSchemaVersion
                                )
                            }
                        }
                        openedReaders.append(reader)
                    } catch {
                        sqlite3_close(reader)
                        for existing in openedReaders {
                            sqlite3_close(existing)
                        }
                        throw error
                    }
                }
                self.allReaders = openedReaders
                self.availableReaders = openedReaders
            }
        } catch {
            close()
            throw error
        }
    }

    deinit {
        close()
    }

    /// Closes all SQLite connections cleanly.
    public func close() {
        writerQueue.sync {
            poolLock.lock()
            let alreadyClosed = isClosed
            isClosed = true
            let readersToClose = allReaders
            allReaders.removeAll()
            availableReaders.removeAll()
            poolLock.unlock()

            if alreadyClosed { return }

            for reader in readersToClose {
                sqlite3_close_v2(reader)
            }
            if let writer = writerConnection {
                sqlite3_close_v2(writer)
                writerConnection = nil
            }
        }
    }

    /// Executes a read operation using a pooled concurrent reader connection (or the in-memory connection for `:memory:`).
    public func read<T>(_ body: (OpaquePointer) throws -> T) throws -> T {
        if isInMemory {
            return try writerQueue.sync {
                guard let writer = writerConnection else {
                    throw ArchiveDatabaseError.databaseClosed
                }
                return try body(writer)
            }
        }

        poolSemaphore.wait()
        let reader: OpaquePointer? = poolLock.withLock {
            guard !isClosed, !availableReaders.isEmpty else { return nil }
            return availableReaders.removeLast()
        }
        guard let reader else {
            poolSemaphore.signal()
            throw ArchiveDatabaseError.databaseClosed
        }

        defer {
            poolLock.withLock {
                if !isClosed {
                    availableReaders.append(reader)
                }
            }
            poolSemaphore.signal()
        }

        return try body(reader)
    }

    /// Executes a serialized write inside a SQLite `BEGIN IMMEDIATE` transaction.
    public func write<T>(operation: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        if isReadOnly {
            throw ArchiveDatabaseError.readOnlyDatabase(operation: operation)
        }
        return try writerQueue.sync {
            guard let writer = writerConnection else {
                throw ArchiveDatabaseError.databaseClosed
            }
            try Self.executeRaw(writer, sql: "BEGIN IMMEDIATE", operation: "\(operation)_begin")
            do {
                let result = try body(writer)
                try Self.executeRaw(writer, sql: "COMMIT", operation: "\(operation)_commit")
                return result
            } catch {
                _ = sqlite3_exec(writer, "ROLLBACK", nil, nil, nil)
                throw error
            }
        }
    }

    /// Reads the current SQLite `PRAGMA user_version`.
    public func schemaVersion() throws -> Int32 {
        try read { db in
            try Self.scalarInt32(db, sql: "PRAGMA user_version", operation: "user_version")
        }
    }

    /// Reads the current SQLite `PRAGMA journal_mode` (lowercased).
    public func journalMode() throws -> String {
        try read { db in
            var statement: OpaquePointer?
            let rc = sqlite3_prepare_v2(db, "PRAGMA journal_mode", -1, &statement, nil)
            guard rc == SQLITE_OK, let statement else {
                throw ArchiveDatabaseError.prepareFailed(
                    operation: "journal_mode",
                    sqliteCode: sqlite3_errcode(db),
                    extendedCode: sqlite3_extended_errcode(db)
                )
            }
            defer { sqlite3_finalize(statement) }
            let step = sqlite3_step(statement)
            guard step == SQLITE_ROW, let cStr = sqlite3_column_text(statement, 0) else {
                throw ArchiveDatabaseError.stepFailed(
                    operation: "journal_mode",
                    sqliteCode: sqlite3_errcode(db),
                    extendedCode: sqlite3_extended_errcode(db)
                )
            }
            return String(cString: cStr).lowercased()
        }
    }

    // MARK: - Low-Level Safe Helpers

    internal static func openConnection(
        path: String,
        readOnly: Bool,
        busyTimeoutMs: Int32
    ) throws -> OpaquePointer {
        var handle: OpaquePointer?
        let flags: Int32 = readOnly
            ? (SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX)
            : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX)
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let code = handle.map { sqlite3_errcode($0) } ?? rc
            let ext = handle.map { sqlite3_extended_errcode($0) } ?? rc
            if let handle {
                sqlite3_close(handle)
            }
            throw ArchiveDatabaseError.openFailed(sqliteCode: code, extendedCode: ext)
        }
        sqlite3_busy_timeout(opened, busyTimeoutMs)
        return opened
    }

    internal static func executeRaw(_ db: OpaquePointer, sql: String, operation: String) throws {
        let rc = sqlite3_exec(db, sql, nil, nil, nil)
        guard rc == SQLITE_OK else {
            throw ArchiveDatabaseError.executeFailed(
                operation: operation,
                sqliteCode: sqlite3_errcode(db),
                extendedCode: sqlite3_extended_errcode(db)
            )
        }
    }

    internal static func scalarInt32(_ db: OpaquePointer, sql: String, operation: String) throws -> Int32 {
        var statement: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        guard rc == SQLITE_OK, let statement else {
            throw ArchiveDatabaseError.prepareFailed(
                operation: operation,
                sqliteCode: sqlite3_errcode(db),
                extendedCode: sqlite3_extended_errcode(db)
            )
        }
        defer { sqlite3_finalize(statement) }
        let step = sqlite3_step(statement)
        guard step == SQLITE_ROW else {
            throw ArchiveDatabaseError.stepFailed(
                operation: operation,
                sqliteCode: sqlite3_errcode(db),
                extendedCode: sqlite3_extended_errcode(db)
            )
        }
        return sqlite3_column_int(statement, 0)
    }

    internal static func prepare(_ db: OpaquePointer, sql: String, operation: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        guard rc == SQLITE_OK, let statement else {
            throw ArchiveDatabaseError.prepareFailed(
                operation: operation,
                sqliteCode: sqlite3_errcode(db),
                extendedCode: sqlite3_extended_errcode(db)
            )
        }
        return statement
    }

    internal static func stepDone(_ db: OpaquePointer, statement: OpaquePointer, operation: String) throws {
        let rc = sqlite3_step(statement)
        guard rc == SQLITE_DONE else {
            throw ArchiveDatabaseError.stepFailed(
                operation: operation,
                sqliteCode: sqlite3_errcode(db),
                extendedCode: sqlite3_extended_errcode(db)
            )
        }
    }

    internal static func bindText(_ statement: OpaquePointer, index: Int32, value: String?) {
        if let value {
            sqlite3_bind_text(statement, index, value, -1, sqliteTransient)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    internal static func bindDouble(_ statement: OpaquePointer, index: Int32, value: Double?) {
        if let value {
            sqlite3_bind_double(statement, index, value)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    internal static func columnText(_ statement: OpaquePointer, index: Int32) -> String {
        guard let cStr = sqlite3_column_text(statement, index) else { return "" }
        return String(cString: cStr)
    }

    internal static func columnOptionalText(_ statement: OpaquePointer, index: Int32) -> String? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL,
              let cStr = sqlite3_column_text(statement, index) else {
            return nil
        }
        return String(cString: cStr)
    }

    internal static func columnOptionalDouble(_ statement: OpaquePointer, index: Int32) -> Double? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL else {
            return nil
        }
        return sqlite3_column_double(statement, index)
    }

    // MARK: - Local-only Backup Exclusion & File Hardening

    private static func applyFileProtectionAndBackupExclusion(atPath path: String) {
        guard !path.isEmpty, path != ":memory:", !path.hasPrefix("file::memory:") else { return }
        let filePaths = [path, path + "-wal", path + "-shm"]
        for filePath in filePaths where FileManager.default.fileExists(atPath: filePath) {
            var url = URL(fileURLWithPath: filePath)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)

            #if os(iOS) || os(watchOS)
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: filePath
            )
            #elseif os(macOS)
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: filePath
            )
            #endif
        }
    }
}
