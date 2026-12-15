import CSQLite
import Foundation

public enum MCPAuditDecision: String, Codable, Equatable, Sendable {
    case shared
    case redacted
    case blocked
}

public struct MCPAuditEventRecord: Identifiable, Codable, Equatable, Sendable {
    public let id: Int64
    public let observationID: Int64?
    public let appLabel: String
    public let decision: MCPAuditDecision
    public let ruleID: String?
    public let detail: String

    public init(
        id: Int64 = 0,
        observationID: Int64? = nil,
        appLabel: String,
        decision: MCPAuditDecision,
        ruleID: String? = nil,
        detail: String
    ) {
        self.id = id
        self.observationID = observationID
        self.appLabel = appLabel
        self.decision = decision
        self.ruleID = ruleID
        self.detail = detail
    }
}

public struct MCPAuditQueryRecord: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let occurredAt: Double
    public let clientName: String
    public let toolName: String
    public let argsSummary: String
    public let events: [MCPAuditEventRecord]

    public init(
        id: String,
        occurredAt: Double,
        clientName: String,
        toolName: String,
        argsSummary: String,
        events: [MCPAuditEventRecord]
    ) {
        self.id = id
        self.occurredAt = occurredAt
        self.clientName = clientName
        self.toolName = toolName
        self.argsSummary = argsSummary
        self.events = events
    }

    public var sharedCount: Int { events.filter { $0.decision == .shared }.count }
    public var redactedCount: Int { events.filter { $0.decision == .redacted }.count }
    public var blockedCount: Int { events.filter { $0.decision == .blocked }.count }
}

/// Separate local-only SQLite audit log (`mcp-audit.db`, mode `0600`, excluded from CloudKit sync).
/// Preserves `ReadOnlyAgentCannotMutateCore` by never touching `capture.db`.
public final class MCPAuditStore {
    private var db: OpaquePointer?
    public let path: String
    private let retentionDays: Int

    public init(path: String, retentionDays: Int = 7, busyTimeoutMs: Int32 = 3000) throws {
        self.path = path
        self.retentionDays = max(1, retentionDays)

        let dir = URL(fileURLWithPath: path).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK, let handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open_v2 failed"
            if let handle { sqlite3_close(handle) }
            throw StoreError(description: "MCPAuditStore open failed: \(msg)")
        }
        self.db = handle
        sqlite3_busy_timeout(handle, busyTimeoutMs)

        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        try exec("""
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            CREATE TABLE IF NOT EXISTS mcp_audit_queries (
                id TEXT PRIMARY KEY,
                occurred_at REAL NOT NULL,
                client_name TEXT NOT NULL,
                tool_name TEXT NOT NULL,
                args_summary TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_mcp_audit_queries_time
                ON mcp_audit_queries(occurred_at DESC);
            CREATE TABLE IF NOT EXISTS mcp_audit_events (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                query_id TEXT NOT NULL REFERENCES mcp_audit_queries(id) ON DELETE CASCADE,
                occurred_at REAL NOT NULL,
                observation_id INTEGER,
                app_label TEXT NOT NULL,
                decision TEXT NOT NULL CHECK (decision IN ('shared', 'redacted', 'blocked')),
                rule_id TEXT,
                detail TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_mcp_audit_events_query
                ON mcp_audit_events(query_id, id);
            """)
        try? pruneExpired(now: Date().timeIntervalSince1970)
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    public func recordQuery(
        id: String = UUID().uuidString,
        occurredAt: Double = Date().timeIntervalSince1970,
        clientName: String,
        toolName: String,
        argsSummary: String,
        events: [MCPAuditEventRecord]
    ) throws {
        guard let db else { return }
        try exec("BEGIN IMMEDIATE;")
        do {
            var qStmt: OpaquePointer?
            defer { if let qStmt { sqlite3_finalize(qStmt) } }
            let qSQL = """
                INSERT INTO mcp_audit_queries (id, occurred_at, client_name, tool_name, args_summary)
                VALUES (?1, ?2, ?3, ?4, ?5);
                """
            guard sqlite3_prepare_v2(db, qSQL, -1, &qStmt, nil) == SQLITE_OK, let qStmt else {
                throw StoreError(description: lastError())
            }
            bindText(qStmt, 1, id)
            sqlite3_bind_double(qStmt, 2, occurredAt)
            bindText(qStmt, 3, clientName.isEmpty ? "MCP Client" : clientName)
            bindText(qStmt, 4, toolName)
            bindText(qStmt, 5, argsSummary)
            guard sqlite3_step(qStmt) == SQLITE_DONE else {
                throw StoreError(description: lastError())
            }

            if !events.isEmpty {
                var eStmt: OpaquePointer?
                defer { if let eStmt { sqlite3_finalize(eStmt) } }
                let eSQL = """
                    INSERT INTO mcp_audit_events
                        (query_id, occurred_at, observation_id, app_label, decision, rule_id, detail)
                    VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7);
                    """
                guard sqlite3_prepare_v2(db, eSQL, -1, &eStmt, nil) == SQLITE_OK, let eStmt else {
                    throw StoreError(description: lastError())
                }
                for event in events {
                    sqlite3_reset(eStmt)
                    sqlite3_clear_bindings(eStmt)
                    bindText(eStmt, 1, id)
                    sqlite3_bind_double(eStmt, 2, occurredAt)
                    if let obsID = event.observationID {
                        sqlite3_bind_int64(eStmt, 3, obsID)
                    } else {
                        sqlite3_bind_null(eStmt, 3)
                    }
                    bindText(eStmt, 4, event.appLabel)
                    bindText(eStmt, 5, event.decision.rawValue)
                    if let ruleID = event.ruleID {
                        bindText(eStmt, 6, ruleID)
                    } else {
                        sqlite3_bind_null(eStmt, 6)
                    }
                    bindText(eStmt, 7, String(event.detail.prefix(160)))
                    guard sqlite3_step(eStmt) == SQLITE_DONE else {
                        throw StoreError(description: lastError())
                    }
                }
            }
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
        try? pruneExpired(now: occurredAt)
    }

    public func recentQueries(limit: Int = 50) throws -> [MCPAuditQueryRecord] {
        guard let db else { return [] }
        let clamped = max(1, min(limit, 200))

        var qStmt: OpaquePointer?
        defer { if let qStmt { sqlite3_finalize(qStmt) } }
        let qSQL = """
            SELECT id, occurred_at, client_name, tool_name, args_summary
            FROM mcp_audit_queries
            ORDER BY occurred_at DESC
            LIMIT ?1;
            """
        guard sqlite3_prepare_v2(db, qSQL, -1, &qStmt, nil) == SQLITE_OK, let qStmt else {
            throw StoreError(description: lastError())
        }
        sqlite3_bind_int(qStmt, 1, Int32(clamped))

        var queryRows: [(id: String, occurredAt: Double, clientName: String, toolName: String, argsSummary: String)] = []
        while sqlite3_step(qStmt) == SQLITE_ROW {
            queryRows.append((
                id: columnText(qStmt, 0),
                occurredAt: sqlite3_column_double(qStmt, 1),
                clientName: columnText(qStmt, 2),
                toolName: columnText(qStmt, 3),
                argsSummary: columnText(qStmt, 4)
            ))
        }

        var eStmt: OpaquePointer?
        defer { if let eStmt { sqlite3_finalize(eStmt) } }
        let eSQL = """
            SELECT id, observation_id, app_label, decision, rule_id, detail
            FROM mcp_audit_events
            WHERE query_id = ?1
            ORDER BY id ASC;
            """
        guard sqlite3_prepare_v2(db, eSQL, -1, &eStmt, nil) == SQLITE_OK, let eStmt else {
            throw StoreError(description: lastError())
        }

        var records: [MCPAuditQueryRecord] = []
        records.reserveCapacity(queryRows.count)
        for q in queryRows {
            sqlite3_reset(eStmt)
            sqlite3_clear_bindings(eStmt)
            bindText(eStmt, 1, q.id)
            var events: [MCPAuditEventRecord] = []
            while sqlite3_step(eStmt) == SQLITE_ROW {
                let obsID: Int64? = sqlite3_column_type(eStmt, 1) == SQLITE_NULL ? nil : sqlite3_column_int64(eStmt, 1)
                let decision = MCPAuditDecision(rawValue: columnText(eStmt, 3)) ?? .blocked
                let ruleID: String? = sqlite3_column_type(eStmt, 4) == SQLITE_NULL ? nil : columnText(eStmt, 4)
                events.append(MCPAuditEventRecord(
                    id: sqlite3_column_int64(eStmt, 0),
                    observationID: obsID,
                    appLabel: columnText(eStmt, 2),
                    decision: decision,
                    ruleID: ruleID,
                    detail: columnText(eStmt, 5)
                ))
            }
            records.append(MCPAuditQueryRecord(
                id: q.id,
                occurredAt: q.occurredAt,
                clientName: q.clientName,
                toolName: q.toolName,
                argsSummary: q.argsSummary,
                events: events
            ))
        }
        return records
    }

    public func pruneExpired(now: Double) throws {
        guard let db else { return }
        let cutoff = now - Double(retentionDays) * 86_400.0
        var stmt: OpaquePointer?
        defer { if let stmt { sqlite3_finalize(stmt) } }
        let sql = """
            DELETE FROM mcp_audit_events WHERE occurred_at < ?1;
            """
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
            sqlite3_bind_double(stmt, 1, cutoff)
            _ = sqlite3_step(stmt)
        }
        var qStmt: OpaquePointer?
        defer { if let qStmt { sqlite3_finalize(qStmt) } }
        if sqlite3_prepare_v2(db, "DELETE FROM mcp_audit_queries WHERE occurred_at < ?1;", -1, &qStmt, nil) == SQLITE_OK, let qStmt {
            sqlite3_bind_double(qStmt, 1, cutoff)
            _ = sqlite3_step(qStmt)
        }
    }

    public func clearAll() throws {
        try exec("DELETE FROM mcp_audit_events; DELETE FROM mcp_audit_queries;")
    }

    private func exec(_ sql: String) throws {
        guard let db else { return }
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &err)
        if rc != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? lastError()
            if let err { sqlite3_free(err) }
            throw StoreError(description: "MCPAuditStore error: \(msg)")
        }
    }

    private func lastError() -> String {
        db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown SQLite error"
    }

    private func bindText(_ stmt: OpaquePointer, _ index: Int32, _ value: String) {
        _ = value.withCString { cStr in
            sqlite3_bind_text(stmt, index, cStr, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
    }

    private func columnText(_ stmt: OpaquePointer, _ index: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: ptr)
    }
}
