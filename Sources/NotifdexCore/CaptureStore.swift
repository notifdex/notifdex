import Foundation
import CSQLite

public struct StoreError: Error, LocalizedError, CustomStringConvertible, Equatable, Sendable {
    public let description: String
    public let operation: String?
    public let sqliteCode: Int32?
    public let sqliteExtendedCode: Int32?

    public init(
        description: String,
        operation: String? = nil,
        sqliteCode: Int32? = nil,
        sqliteExtendedCode: Int32? = nil
    ) {
        self.description = description
        self.operation = operation
        self.sqliteCode = sqliteCode
        self.sqliteExtendedCode = sqliteExtendedCode
    }

    public var errorDescription: String? {
        diagnosticSummary
    }

    /// Non-sensitive summary preserving operation context and SQLite error codes when present.
    public var diagnosticSummary: String {
        var context: [String] = []
        if let operation, !operation.isEmpty {
            context.append(operation)
        }
        if let sqliteCode {
            if let sqliteExtendedCode, sqliteExtendedCode != sqliteCode {
                context.append("sqlite \(sqliteCode)/\(sqliteExtendedCode)")
            } else {
                context.append("sqlite \(sqliteCode)")
            }
        }
        guard !context.isEmpty else { return description }
        return "\(description) [\(context.joined(separator: ", "))]"
    }

    /// Returns `true` when this error represents transient SQLite lock contention
    /// (`SQLITE_BUSY` / `SQLITE_LOCKED`, including extended busy/locked codes).
    public var isBusy: Bool {
        if let code = sqliteCode, code == SQLITE_BUSY || code == SQLITE_LOCKED {
            return true
        }
        if let extended = sqliteExtendedCode {
            let primary = extended & 0xFF
            if primary == SQLITE_BUSY || primary == SQLITE_LOCKED {
                return true
            }
        }
        return false
    }

    public static func isBusyError(_ error: Error) -> Bool {
        (error as? StoreError)?.isBusy ?? false
    }

    public func withOperation(_ parent: String) -> StoreError {
        guard !parent.isEmpty else { return self }
        let combined: String
        if let existing = operation, !existing.isEmpty {
            combined = existing == parent || existing.hasPrefix("\(parent):") ? existing : "\(parent):\(existing)"
        } else {
            combined = parent
        }
        return StoreError(
            description: description,
            operation: combined,
            sqliteCode: sqliteCode,
            sqliteExtendedCode: sqliteExtendedCode
        )
    }
}

public struct CaptureBatchResult {
    public let observed: Int
    public let inserted: Int
    public var duplicates: Int { observed - inserted }
}

public struct StoredObservation: Identifiable {
    public let id: Int64
    public let appLabel: String
    public let title: String
    public let body: String
    public let capturedAt: Double
}

public struct AppCaptureSummary {
    public let appLabel: String
    public let count: Int
    public let lastCapturedAt: Double
}

/// Bounded retry policy for transient `SQLITE_BUSY` / `SQLITE_LOCKED` contention
/// on top-level write transaction acquisition (`BEGIN IMMEDIATE`).
public struct BusyRetryPolicy: Equatable, Sendable {
    public let maxAttempts: Int
    public let baseDelayMs: Int
    public let maxDelayMs: Int
    public let maxElapsedMs: Int
    public let jitterFraction: Double

    public static let `default` = BusyRetryPolicy(
        maxAttempts: 4,
        baseDelayMs: 50,
        maxDelayMs: 400,
        maxElapsedMs: 8000,
        jitterFraction: 0.25
    )

    public static let none = BusyRetryPolicy(
        maxAttempts: 1,
        baseDelayMs: 0,
        maxDelayMs: 0,
        maxElapsedMs: 0,
        jitterFraction: 0
    )

    public init(
        maxAttempts: Int = 4,
        baseDelayMs: Int = 50,
        maxDelayMs: Int = 400,
        maxElapsedMs: Int = 8000,
        jitterFraction: Double = 0.25
    ) {
        self.maxAttempts = max(1, maxAttempts)
        self.baseDelayMs = max(0, baseDelayMs)
        self.maxDelayMs = max(self.baseDelayMs, maxDelayMs)
        self.maxElapsedMs = max(0, maxElapsedMs)
        self.jitterFraction = min(max(0, jitterFraction), 1.0)
    }

    internal func retryDelaySeconds(attempt: Int) -> TimeInterval {
        guard baseDelayMs > 0, attempt > 0 else { return 0 }
        let shift = min(attempt - 1, 10)
        let exponentialMs = Double(min(baseDelayMs * (1 << shift), maxDelayMs))
        let jitteredMs: Double
        if jitterFraction > 0 {
            let low = 1.0 - jitterFraction
            let high = 1.0 + jitterFraction
            jitteredMs = exponentialMs * Double.random(in: low...high)
        } else {
            jitteredMs = exponentialMs
        }
        return max(0, jitteredMs / 1000.0)
    }
}

/// Use one collector owner per database. SQLite transactions protect all durable writes.
public final class CaptureStore {
    public static let defaultBusyTimeoutMs: Int32 = 5000

    internal var database: OpaquePointer?
    private let connectionLock = NSRecursiveLock()
    private var transactionDepth: Int = 0
    private let busyRetryPolicy: BusyRetryPolicy
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    public let isReadOnly: Bool
    internal var hasMatchModeColumn: Bool = false
    internal var hasCustomHideRulesTable: Bool = false
    internal var hasCustomHideRuleConditionsColumns: Bool = false
    internal var hasAppleContactsLookupTable: Bool = false
    internal var hasPeopleSourceColumns: Bool = false
    private let customHideRuleCache = CustomHideRuleCache()
    private var lastCustomRulesDataVersion: Int = -1
    private let personMatchRuleCache = PersonMatchRuleCache()
    private var lastPersonRulesDataVersion: Int = -1
    private var lastPersonRulesTotalChanges: Int = -1

    /// Opens an existing Notifdex database strictly read-only for external headless readers
    /// (e.g., CLI or MCP servers). Never creates files, modifies journal mode, or runs migrations.
    public init(readOnlyPath path: String, busyTimeoutMs: Int32 = CaptureStore.defaultBusyTimeoutMs) throws {
        self.isReadOnly = true
        self.busyRetryPolicy = .none
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
        let openStatus = sqlite3_open_v2(path, &database, flags, nil)
        guard openStatus == SQLITE_OK else {
            let message = database.map { String(cString: sqlite3_errmsg($0)) } ?? "Read-only open failed"
            let code = database.map { sqlite3_errcode($0) } ?? openStatus
            let extendedCode = database.map { sqlite3_extended_errcode($0) } ?? openStatus
            sqlite3_close(database)
            database = nil
            throw StoreError(
                description: message,
                operation: "open_readonly_database",
                sqliteCode: code,
                sqliteExtendedCode: extendedCode
            )
        }
        do {
            sqlite3_busy_timeout(database, max(0, busyTimeoutMs))
            try execute("PRAGMA query_only = ON")
            try execute("PRAGMA foreign_keys = ON")
            let version = try scalar("PRAGMA user_version")
            guard (12...20).contains(version) else {
                throw StoreError(
                    description: "Unsupported or uninitialized read-only database version \(version)",
                    operation: "open_readonly_database"
                )
            }
            self.hasMatchModeColumn = try tableHasColumn("person_match_rules", column: "match_mode")
            self.hasCustomHideRulesTable = try tableExists("custom_hide_rules")
            self.hasCustomHideRuleConditionsColumns = try self.hasCustomHideRulesTable
                && tableHasColumn("custom_hide_rules", column: "conditions_json")
            self.hasAppleContactsLookupTable = try tableExists("apple_contacts_lookup_keys")
            self.hasPeopleSourceColumns = try tableHasColumn("people", column: "source")
            registerCustomHideRuleFunction()
            registerPersonRuleMatchFunction()
            try reloadCustomHideRulesCache()
        } catch {
            sqlite3_close(database)
            database = nil
            throw error
        }
    }

    public init(
        path: String,
        busyTimeoutMs: Int32 = CaptureStore.defaultBusyTimeoutMs,
        busyRetryPolicy: BusyRetryPolicy = .default
    ) throws {
        self.isReadOnly = false
        self.busyRetryPolicy = busyRetryPolicy
        #if os(iOS) || os(watchOS)
        Self.applyBackgroundFriendlyProtection(toDatabaseAtPath: path)
        #endif
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let openStatus = sqlite3_open_v2(path, &database, flags, nil)
        guard openStatus == SQLITE_OK else {
            let message = database.map { String(cString: sqlite3_errmsg($0)) } ?? "Open failed"
            let code = database.map { sqlite3_errcode($0) } ?? openStatus
            let extendedCode = database.map { sqlite3_extended_errcode($0) } ?? openStatus
            sqlite3_close(database)
            database = nil
            throw StoreError(
                description: message,
                operation: "open_database",
                sqliteCode: code,
                sqliteExtendedCode: extendedCode
            )
        }
        do {
            #if os(iOS) || os(watchOS)
            Self.applyBackgroundFriendlyProtection(toDatabaseAtPath: path)
            #elseif os(macOS)
            Self.hardenDatabasePermissions(atPath: path)
            #endif
            sqlite3_busy_timeout(database, max(0, busyTimeoutMs))
            try execute("PRAGMA foreign_keys = ON")
            try execute("PRAGMA journal_mode = WAL")
            #if os(iOS) || os(watchOS)
            Self.applyBackgroundFriendlyProtection(toDatabaseAtPath: path)
            // In WAL mode, NORMAL avoids per-write flash fsync stalls on iOS Shortcuts and Apple Watch.
            try execute("PRAGMA synchronous = NORMAL")
            #else
            #if os(macOS)
            Self.hardenDatabasePermissions(atPath: path)
            #endif
            try execute("PRAGMA synchronous = FULL")
            #endif
            let version = try scalar("PRAGMA user_version")
            guard (0...20).contains(version) else {
                throw StoreError(description: "Unsupported database version \(version)")
            }
            if version < 20 {
                try transaction {
                    // Recheck under the write lock if another process opened concurrently.
                    let current = try scalar("PRAGMA user_version")
                    guard (0...20).contains(current) else {
                        throw StoreError(description: "Unsupported database version \(current)")
                    }
                    if current == 0 {
                        guard try scalar("SELECT count(*) FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'") == 0 else {
                            throw StoreError(description: "Expected a new empty Notifdex database")
                        }
                        try execute(Self.schema(named: "schema"))
                    }
                    if current == 0 || current == 1 {
                        try execute(Self.schema(named: "inbox-work"))
                    }
                    if current < 3 {
                        try execute(Self.schema(named: "filters"))
                    }
                    if current < 4 {
                        try execute(Self.schema(named: "person-matches"))
                    }
                    if current < 5 {
                        try execute(Self.schema(named: "person-notes"))
                    }
                    if current < 6 {
                        try execute(Self.schema(named: "flags"))
                    }
                    if current < 7 {
                        try execute(Self.schema(named: "hide-rules"))
                    }
                    if current < 8 {
                        try execute(Self.schema(named: "relationship-templates"))
                    }
                    if current < 9 {
                        try execute(Self.schema(named: "workspaces"))
                    }
                    if current < 10 {
                        try execute(Self.schema(named: "notebook"))
                    }
                    if current < 12 {
                        try execute(Self.schema(named: "sync"))
                    }
                    if current < 13 {
                        try migrateToV13InTransaction()
                    }
                    if current < 14 {
                        try execute(Self.schema(named: "relationship-network"))
                    }
                    if current < 15 {
                        try migrateToV15InTransaction()
                    }
                    if current < 16 {
                        try migrateToV16InTransaction()
                    }
                    if current < 17 {
                        try execute(Self.schema(named: "calendar-links"))
                    }
                    if current < 18 {
                        try migrateToV18InTransaction()
                    }
                    if current < 19 {
                        try migrateToV19InTransaction()
                    }
                    if current < 20 {
                        try migrateToV20InTransaction()
                        try execute("PRAGMA user_version = 20")
                    }
                }
            }
            try ensureWatchPlatformAllowedInSyncDevices()
            try ensureAppleContactsSchema()
            try ensureCustomHideRuleConditionsSchema()
            try ensureAppleContactsLookupSchema()
            self.hasMatchModeColumn = true
            self.hasCustomHideRulesTable = true
            self.hasCustomHideRuleConditionsColumns = true
            self.hasAppleContactsLookupTable = true
            self.hasPeopleSourceColumns = true
            registerCustomHideRuleFunction()
            registerPersonRuleMatchFunction()
            try reloadCustomHideRulesCache()
        } catch {
            sqlite3_close(database)
            database = nil
            throw error
        }
    }

    static func schema(named name: String) throws -> String {
        guard let url = Bundle.main.url(forResource: name, withExtension: "sql")
                ?? Bundle.module.url(forResource: name, withExtension: "sql") else {
            throw StoreError(description: "Missing database schema: \(name)")
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func tableHasColumn(_ table: String, column: String) throws -> Bool {
        let rows = try readRows("PRAGMA table_info(\(table))") { columnString($0, 1) }
        return rows.contains(column)
    }

    internal func tableExists(_ table: String) throws -> Bool {
        (try scalar(
            "SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name = ?",
            strings: [table]
        )) > 0
    }

    private func registerCustomHideRuleFunction() {
        guard let database else { return }
        let userData = Unmanaged.passRetained(customHideRuleCache).toOpaque()
        sqlite3_create_function_v2(
            database,
            "notifdex_custom_hide_match",
            4,
            SQLITE_UTF8,
            userData,
            sqliteCustomHideRuleMatch,
            nil,
            nil,
            sqliteCustomHideRuleCacheDestroy
        )
    }

    private func registerPersonRuleMatchFunction() {
        guard let database else { return }
        sqlite3_create_function_v2(
            database,
            "notifdex_person_rule_match",
            5,
            SQLITE_UTF8 | SQLITE_DETERMINISTIC,
            nil,
            sqlitePersonRuleMatch,
            nil,
            nil,
            nil
        )
        let userData = Unmanaged.passRetained(personMatchRuleCache).toOpaque()
        sqlite3_create_function_v2(
            database,
            "notifdex_resolve_person_rule",
            3,
            SQLITE_UTF8,
            userData,
            sqliteResolvePersonRule,
            nil,
            nil,
            sqlitePersonMatchRuleCacheDestroy
        )
    }

    internal func reloadPersonMatchRulesCache() throws {
        struct RawRule {
            let id: String
            let app: String
            let title: String
            let matchMode: PersonMatchMode
            let personID: String
            let afterObservationID: Int64
        }

        let rawRules: [RawRule]
        if hasMatchModeColumn {
            rawRules = try readRows("""
                SELECT id, app, title, match_mode, person_id, after_observation_id
                FROM person_match_rules
                ORDER BY id
                """) { row in
                RawRule(
                    id: columnString(row, 0),
                    app: columnString(row, 1),
                    title: columnString(row, 2),
                    matchMode: PersonMatchMode(rawValue: columnString(row, 3)) ?? .exact,
                    personID: columnString(row, 4),
                    afterObservationID: sqlite3_column_int64(row, 5)
                )
            }
        } else {
            rawRules = try readRows("""
                SELECT id, app, title, person_id, after_observation_id
                FROM person_match_rules
                ORDER BY id
                """) { row in
                RawRule(
                    id: columnString(row, 0),
                    app: columnString(row, 1),
                    title: columnString(row, 2),
                    matchMode: .exact,
                    personID: columnString(row, 3),
                    afterObservationID: sqlite3_column_int64(row, 4)
                )
            }
        }

        var buckets: [String: PersonMatchRuleCache.AppBucket] = [:]
        if !rawRules.isEmpty {
            struct ManualLink {
                let cleanTitleLower: String
                let canonicalExactKey: String
                let personID: String
            }
            var manualLinksByApp: [String: [ManualLink]] = [:]
            let linkedRows = try readRows("""
                SELECT DISTINCT \(Self.appCategory), o.title, l.person_id
                FROM person_observations l
                JOIN observations o ON o.id = l.observation_id
                """) { row in
                (app: columnString(row, 0), title: columnString(row, 1), personID: columnString(row, 2))
            }
            for row in linkedRows {
                let cApp = SyncLogicalKey.canonicalAppName(row.app)
                guard !cApp.isEmpty else { continue }
                let clean = SyncLogicalKey.cleanMatchTitle(row.title)
                guard !clean.isEmpty else { continue }
                manualLinksByApp[cApp, default: []].append(ManualLink(
                    cleanTitleLower: clean.lowercased(),
                    canonicalExactKey: SyncLogicalKey.canonicalTitle(clean).lowercased(),
                    personID: row.personID
                ))
            }

            for rule in rawRules {
                let cApp = SyncLogicalKey.canonicalAppName(rule.app)
                guard !cApp.isEmpty else { continue }
                let cleanRule = SyncLogicalKey.cleanMatchTitle(rule.title)
                guard !cleanRule.isEmpty else { continue }
                let cleanRuleLower = cleanRule.lowercased()
                let canonicalExactKey = SyncLogicalKey.canonicalTitle(cleanRule).lowercased()

                let hasConflict: Bool = {
                    guard let links = manualLinksByApp[cApp] else { return false }
                    return links.contains { link in
                        guard link.personID != rule.personID else { return false }
                        switch rule.matchMode {
                        case .exact:
                            return link.canonicalExactKey == canonicalExactKey
                        case .startsWith:
                            return link.cleanTitleLower.hasPrefix(cleanRuleLower)
                        case .endsWith:
                            return link.cleanTitleLower.hasSuffix(cleanRuleLower)
                        case .contains:
                            return link.cleanTitleLower.contains(cleanRuleLower)
                        }
                    }
                }()
                guard !hasConflict else { continue }

                let compiled = PersonMatchRuleCache.CompiledRule(
                    id: rule.id,
                    personID: rule.personID,
                    afterObservationID: rule.afterObservationID,
                    matchMode: rule.matchMode,
                    cleanTitleLower: cleanRuleLower,
                    canonicalExactKey: canonicalExactKey
                )
                if rule.matchMode == .exact {
                    buckets[cApp, default: PersonMatchRuleCache.AppBucket()]
                        .exactByKey[canonicalExactKey, default: []]
                        .append(compiled)
                } else {
                    buckets[cApp, default: PersonMatchRuleCache.AppBucket()]
                        .substringRules
                        .append(compiled)
                }
            }
        }

        personMatchRuleCache.update(buckets)
        if let dv = try? scalar("PRAGMA data_version") {
            lastPersonRulesDataVersion = dv
        }
        if let database {
            lastPersonRulesTotalChanges = Int(sqlite3_total_changes(database))
        }
    }

    internal func refreshPersonMatchRulesCacheIfNeeded() {
        let currentChanges = database.map { Int(sqlite3_total_changes($0)) } ?? -1
        let currentVersion = (try? scalar("PRAGMA data_version")) ?? -1
        if currentChanges != lastPersonRulesTotalChanges || currentVersion != lastPersonRulesDataVersion {
            try? reloadPersonMatchRulesCache()
        }
    }

    internal func reloadCustomHideRulesCache() throws {
        let contactsIndex = (try? contactsLookupIndex()) ?? .unavailable
        guard hasCustomHideRulesTable else {
            customHideRuleCache.update([], contactsIndex: contactsIndex)
            return
        }
        let rules = try readCustomHideRulesRows(enabledOnly: true)
        customHideRuleCache.update(rules.map(CompiledCustomHideRule.init), contactsIndex: contactsIndex)
        if let dv = try? scalar("PRAGMA data_version") {
            lastCustomRulesDataVersion = dv
        }
    }

    internal func refreshCustomHideRulesCacheIfNeeded() {
        guard hasCustomHideRulesTable else { return }
        if let dv = try? scalar("PRAGMA data_version"), dv != lastCustomRulesDataVersion {
            try? reloadCustomHideRulesCache()
        }
    }

    /// Upgrades pre-watchOS `sync_devices` tables whose CHECK constraint omitted `'watch'`.
    private func ensureWatchPlatformAllowedInSyncDevices() throws {
        let ddl = try readRows(
            "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'sync_devices'"
        ) { row in
            sqlite3_column_text(row, 0).map { String(cString: $0) } ?? ""
        }.first ?? ""
        guard !ddl.isEmpty, !ddl.contains("'watch'") else { return }
        try transaction {
            try execute("""
                CREATE TABLE sync_devices_new (
                    device_id TEXT PRIMARY KEY NOT NULL CHECK (length(device_id) > 0),
                    display_name TEXT NOT NULL,
                    platform TEXT NOT NULL CHECK (platform IN ('mac', 'iphone', 'ipad', 'watch', 'unknown')),
                    status TEXT NOT NULL CHECK (status IN ('local_only', 'paired', 'revoked')),
                    paired_at REAL,
                    revoked_at REAL,
                    last_synced_at REAL
                );
                INSERT INTO sync_devices_new (device_id, display_name, platform, status, paired_at, revoked_at, last_synced_at)
                SELECT device_id, display_name, platform, status, paired_at, revoked_at, last_synced_at FROM sync_devices;
                DROP TABLE sync_devices;
                ALTER TABLE sync_devices_new RENAME TO sync_devices;
            """)
        }
    }

    private func migrateToV13InTransaction() throws {
        if !(try tableHasColumn("inbox_filters", column: "enabled")) {
            try execute(Self.schema(named: "sync-v13"))
        }
        let additions: [(table: String, column: String, sql: String)] = [
            ("sync_observation_links", "hidden_version", "ALTER TABLE sync_observation_links ADD COLUMN hidden_version INTEGER NOT NULL DEFAULT 0"),
            ("sync_observation_links", "hidden_updated_at", "ALTER TABLE sync_observation_links ADD COLUMN hidden_updated_at REAL NOT NULL DEFAULT 0"),
            ("people", "updated_at", "ALTER TABLE people ADD COLUMN updated_at REAL NOT NULL DEFAULT 0"),
            ("identities", "updated_at", "ALTER TABLE identities ADD COLUMN updated_at REAL NOT NULL DEFAULT 0"),
            ("person_match_rules", "updated_at", "ALTER TABLE person_match_rules ADD COLUMN updated_at REAL NOT NULL DEFAULT 0"),
            ("note_folders", "updated_at", "ALTER TABLE note_folders ADD COLUMN updated_at REAL NOT NULL DEFAULT 0"),
            ("workspaces", "updated_at", "ALTER TABLE workspaces ADD COLUMN updated_at REAL NOT NULL DEFAULT 0"),
            ("person_workspaces", "updated_at", "ALTER TABLE person_workspaces ADD COLUMN updated_at REAL NOT NULL DEFAULT 0"),
            ("person_templates", "updated_at", "ALTER TABLE person_templates ADD COLUMN updated_at REAL NOT NULL DEFAULT 0")
        ]
        for addition in additions where !(try tableHasColumn(addition.table, column: addition.column)) {
            try execute(addition.sql)
        }
        // Reset stale v1 sync cursors/digests on upgrade to v13 so upgraded devices perform a full v2 sync
        // (pulling hide rules, workspaces, identities, and templates pushed while they were on v1).
        try execute("DELETE FROM sync_state WHERE key IN ('sync_change_token', 'sync_last_pushed_digest')")
    }

    private func migrateToV15InTransaction() throws {
        guard !(try tableHasColumn("person_match_rules", column: "match_mode")) else { return }
        try execute("""
            CREATE TABLE person_match_rules_v15 (
                id TEXT PRIMARY KEY NOT NULL,
                app TEXT NOT NULL CHECK (length(app) > 0),
                title TEXT NOT NULL CHECK (length(title) > 0),
                match_mode TEXT NOT NULL DEFAULT 'exact'
                    CHECK (match_mode IN ('exact', 'starts_with', 'ends_with', 'contains')),
                person_id TEXT NOT NULL REFERENCES people(id),
                after_observation_id INTEGER NOT NULL CHECK (after_observation_id >= 0),
                updated_at REAL NOT NULL DEFAULT 0,
                UNIQUE (app, match_mode, title)
            );
            INSERT INTO person_match_rules_v15 (id, app, title, match_mode, person_id, after_observation_id, updated_at)
            SELECT id, app, title, 'exact', person_id, after_observation_id, updated_at FROM person_match_rules;
            DROP TABLE person_match_rules;
            ALTER TABLE person_match_rules_v15 RENAME TO person_match_rules;
            CREATE INDEX person_match_rules_by_person ON person_match_rules(person_id);
            """)
    }

    private func migrateToV16InTransaction() throws {
        try execute("""
            CREATE TABLE IF NOT EXISTS custom_hide_rules (
                id TEXT PRIMARY KEY NOT NULL CHECK (length(id) > 0),
                apps_json TEXT NOT NULL DEFAULT '[]',
                field TEXT NOT NULL CHECK (field IN ('any', 'title_and_body', 'title', 'body', 'subtitle', 'app')),
                match_mode TEXT NOT NULL CHECK (match_mode IN ('all_words', 'any_word', 'exact_phrase', 'regex')),
                pattern TEXT NOT NULL DEFAULT '',
                enabled INTEGER NOT NULL DEFAULT 1 CHECK (enabled IN (0, 1)),
                updated_at REAL NOT NULL DEFAULT 0
            );
            """)
    }

    private func ensureCustomHideRuleConditionsSchema() throws {
        let hasCombinator = try tableHasColumn("custom_hide_rules", column: "combinator")
        let hasConditions = try tableHasColumn("custom_hide_rules", column: "conditions_json")
        guard !(hasCombinator && hasConditions) else { return }
        try transaction {
            try migrateToV19InTransaction()
        }
    }

    private func migrateToV19InTransaction() throws {
        if !(try tableHasColumn("custom_hide_rules", column: "combinator")) {
            try execute("""
                ALTER TABLE custom_hide_rules ADD COLUMN combinator TEXT NOT NULL DEFAULT 'all'
                    CHECK (combinator IN ('all', 'any'));
                """)
        }
        if !(try tableHasColumn("custom_hide_rules", column: "conditions_json")) {
            try execute("ALTER TABLE custom_hide_rules ADD COLUMN conditions_json TEXT NOT NULL DEFAULT '[]';")
        }
    }

    private func ensureAppleContactsLookupSchema() throws {
        guard !(try tableExists("apple_contacts_lookup_keys")) else { return }
        try transaction {
            try migrateToV20InTransaction()
        }
    }

    private func migrateToV20InTransaction() throws {
        try execute("""
            CREATE TABLE IF NOT EXISTS apple_contacts_lookup_keys (
                kind TEXT NOT NULL CHECK (kind IN ('phone', 'email', 'name', 'handle')),
                normalized_key TEXT NOT NULL CHECK (length(normalized_key) > 0),
                PRIMARY KEY (kind, normalized_key)
            );
            """)
    }

    private func ensureAppleContactsSchema() throws {
        let hasPeopleSource = try tableHasColumn("people", column: "source")
        let hasPeopleOrigin = try tableHasColumn("people", column: "source_origin")
        let hasIdentitiesSource = try tableHasColumn("identities", column: "source")
        let hasLinksTable = try tableExists("apple_contact_links")
        guard !(hasPeopleSource && hasPeopleOrigin && hasIdentitiesSource && hasLinksTable) else {
            return
        }
        try transaction {
            try migrateToV18InTransaction()
        }
    }

    private func migrateToV18InTransaction() throws {
        if !(try tableHasColumn("people", column: "source")) {
            try execute("""
                ALTER TABLE people ADD COLUMN source TEXT NOT NULL DEFAULT 'manual'
                    CHECK (source IN ('manual', 'apple_contacts'));
                """)
        }
        if !(try tableHasColumn("people", column: "source_origin")) {
            try execute("ALTER TABLE people ADD COLUMN source_origin TEXT NOT NULL DEFAULT '';")
        }
        if !(try tableHasColumn("identities", column: "source")) {
            try execute("""
                ALTER TABLE identities ADD COLUMN source TEXT NOT NULL DEFAULT 'manual'
                    CHECK (source IN ('manual', 'apple_contacts'));
                """)
        }
        // Device-local Apple Contacts mapping & cached thumbnail avatar. Never synced to CloudKit.
        try execute("""
            CREATE TABLE IF NOT EXISTS apple_contact_links (
                device_contact_id TEXT PRIMARY KEY NOT NULL CHECK (length(device_contact_id) > 0),
                person_id TEXT NOT NULL REFERENCES people(id) ON DELETE CASCADE,
                content_hash TEXT NOT NULL DEFAULT '',
                last_synced_at REAL NOT NULL DEFAULT 0,
                avatar_data BLOB
            );
            CREATE INDEX IF NOT EXISTS apple_contact_links_by_person ON apple_contact_links(person_id);
            """)
    }

    deinit {
        close()
    }

    /// Non-blocking passive WAL checkpoint (`SQLITE_CHECKPOINT_PASSIVE`) safe to invoke
    /// before iOS/watchOS background suspension so uncommitted WAL frames are flushed
    /// without blocking active readers or closing the connection.
    /// Returns `nil` when the store is read-only or already closed.
    @discardableResult
    public func checkpointWALPassive() -> WALCheckpointStatus? {
        withConnectionLock {
            guard !isReadOnly, let db = database else { return nil }
            var logFrames: Int32 = 0
            var checkpointedFrames: Int32 = 0
            let status = sqlite3_wal_checkpoint_v2(
                db,
                nil,
                SQLITE_CHECKPOINT_PASSIVE,
                &logFrames,
                &checkpointedFrames
            )
            guard status == SQLITE_OK || status == SQLITE_BUSY else { return nil }
            return WALCheckpointStatus(
                busy: status == SQLITE_BUSY,
                logFrames: Int(logFrames),
                checkpointedFrames: Int(checkpointedFrames)
            )
        }
    }

    /// Passively checkpoints WAL and closes the SQLite connection so no file locks remain
    /// held across background suspension (prevents `RUNNINGBOARD 0xdead10cc` on watchOS/iOS).
    public func close() {
        withConnectionLock {
            guard let db = database else { return }
            if !isReadOnly {
                _ = sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_PASSIVE, nil, nil)
            }
            sqlite3_close_v2(db)
            database = nil
        }
    }

    public func startRun(at time: Double) throws -> String {
        guard time.isFinite else { throw StoreError(description: "Invalid capture timestamp") }
        let runID = UUID().uuidString
        try transaction {
            let prior = try scalar("SELECT count(*) FROM capture_runs")
            // The exact crash time is unknown. Use the last durable heartbeat as a bound.
            try execute("""
                INSERT INTO coverage_gaps(run_id, reason, started_at, ended_at)
                SELECT id, 'unclean_exit', heartbeat_at, max(heartbeat_at, ?)
                FROM capture_runs WHERE ended_at IS NULL
                """, numbers: [time])
            let unclean = sqlite3_changes(database) > 0
            if prior > 0 && !unclean {
                try execute("""
                    INSERT INTO coverage_gaps(run_id, reason, started_at, ended_at)
                    SELECT id, 'collector_stopped', ended_at, max(ended_at, ?)
                    FROM capture_runs ORDER BY rowid DESC LIMIT 1
                    """, numbers: [time])
            }
            // End the prior process's active intervals. The new startup-scan
            // interval carries uncertainty forward until a scan succeeds.
            try execute("UPDATE coverage_gaps SET ended_at = max(started_at, ?) WHERE ended_at IS NULL",
                        numbers: [time])
            try execute("UPDATE capture_runs SET ended_at = max(started_at, ?) WHERE ended_at IS NULL", numbers: [time])
            try execute("INSERT INTO capture_runs(id, started_at, heartbeat_at) VALUES (?, ?, ?)",
                        strings: [runID], numbers: [time, time])
            try openGap(runID: runID, reason: "startup_scan", at: time)
        }
        return runID
    }

    @discardableResult
    public func record(_ value: Observation, runID: String) throws -> Bool {
        try recordBatch([value], runID: runID, at: value.capturedAt).inserted == 1
    }

    /// Atomically persist a snapshot. Counters describe this committed attempt.
    public func recordBatch(_ values: [Observation], runID: String, at time: Double) throws -> CaptureBatchResult {
        guard time.isFinite else { throw StoreError(description: "Invalid capture timestamp") }
        for value in values {
            guard value.capturedAt.isFinite else { throw StoreError(description: "Invalid observation timestamp") }
        }
        var inserted = 0
        try transaction {
            try heartbeat(runID: runID, at: time)
            for value in values {
                try execute("""
                INSERT INTO observations
                (source_id, source_event_id, run_id, origin, app_label, title, subtitle,
                 body, accessibility_description, captured_at, parser_version)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(source_id, source_event_id, origin, title, subtitle, body,
                            accessibility_description, parser_version) DO NOTHING
                """, strings: [value.sourceID, value.sourceEventID, runID, value.origin.rawValue,
                               value.appLabel, value.title, value.subtitle, value.body,
                               value.accessibilityDescription],
                        numbers: [value.capturedAt, Double(value.parserVersion)])
                inserted += Int(sqlite3_changes(database))
            }
        }
        return CaptureBatchResult(observed: values.count, inserted: inserted)
    }

    public func heartbeat(runID: String, at time: Double) throws {
        guard time.isFinite else { throw StoreError(description: "Invalid heartbeat timestamp") }
        try withConnectionLock {
            try execute("UPDATE capture_runs SET heartbeat_at = max(heartbeat_at, ?) WHERE id = ? AND ended_at IS NULL",
                        numbersFirst: [time], strings: [runID])
            guard sqlite3_changes(database) == 1 else { throw StoreError(description: "Unknown or ended capture run") }
        }
    }

    public func openGap(runID: String, reason: String, at time: Double) throws {
        guard time.isFinite else { throw StoreError(description: "Invalid gap timestamp") }
        try execute("""
            INSERT INTO coverage_gaps(run_id, reason, started_at) VALUES (?, ?, ?)
            ON CONFLICT(run_id, reason) WHERE ended_at IS NULL DO NOTHING
            """, strings: [runID, reason], numbers: [time])
    }

    public func recover(runID: String, at time: Double, excluding excludedReasons: Set<String> = []) throws {
        guard time.isFinite else { throw StoreError(description: "Invalid recovery timestamp") }
        let excluded = excludedReasons.sorted()
        if excluded.isEmpty {
            try execute("""
                UPDATE coverage_gaps SET ended_at = max(started_at, ?), recovery_scanned_at = ?
                WHERE run_id = ? AND ended_at IS NULL
                """, numbersFirst: [time, time], strings: [runID])
        } else {
            let placeholders = Array(repeating: "?", count: excluded.count).joined(separator: ", ")
            try execute("""
                UPDATE coverage_gaps SET ended_at = max(started_at, ?), recovery_scanned_at = ?
                WHERE run_id = ? AND ended_at IS NULL AND reason NOT IN (\(placeholders))
                """, numbersFirst: [time, time], strings: [runID] + excluded)
        }
    }

    public func finishRun(runID: String, at time: Double) throws {
        guard time.isFinite else { throw StoreError(description: "Invalid finish timestamp") }
        try withConnectionLock {
            try execute("UPDATE capture_runs SET ended_at = max(started_at, ?) WHERE id = ? AND ended_at IS NULL",
                        numbersFirst: [time], strings: [runID])
            guard sqlite3_changes(database) == 1 else { throw StoreError(description: "Unknown or already finished capture run") }
        }
    }

    public func observationCount() throws -> Int { try scalar("SELECT count(*) FROM observations") }
    public func openGapCount() throws -> Int { try scalar("SELECT count(*) FROM coverage_gaps WHERE ended_at IS NULL") }
    public func gapCount(reason: String) throws -> Int {
        try scalar("SELECT count(*) FROM coverage_gaps WHERE reason = ?", strings: [reason])
    }

    public func sourceIDs() throws -> [String] {
        try withConnectionLock {
            let statement = try prepare("SELECT DISTINCT source_id FROM observations ORDER BY source_id")
            defer { sqlite3_finalize(statement) }
            var result: [String] = []
            var status = sqlite3_step(statement)
            while status == SQLITE_ROW {
                result.append(columnString(statement, 0))
                status = sqlite3_step(statement)
            }
            guard status == SQLITE_DONE else { throw failure() }
            return result
        }
    }

    public func recentObservations(limit: Int = 50) throws -> [StoredObservation] {
        try withConnectionLock {
            let statement = try prepare("SELECT id, app_label, title, body, captured_at FROM observations ORDER BY id DESC LIMIT ?",
                                        numbers: [Double(max(1, min(limit, 200)))])
            defer { sqlite3_finalize(statement) }
            var result: [StoredObservation] = []
            var status = sqlite3_step(statement)
            while status == SQLITE_ROW {
                result.append(StoredObservation(id: sqlite3_column_int64(statement, 0),
                              appLabel: columnString(statement, 1), title: columnString(statement, 2),
                              body: columnString(statement, 3), capturedAt: sqlite3_column_double(statement, 4)))
                status = sqlite3_step(statement)
            }
            guard status == SQLITE_DONE else { throw failure() }
            return result
        }
    }

    public func appSummaries() throws -> [AppCaptureSummary] {
        try withConnectionLock {
            let statement = try prepare("SELECT app_label, count(*), max(captured_at) FROM observations GROUP BY app_label ORDER BY app_label")
            defer { sqlite3_finalize(statement) }
            var result: [AppCaptureSummary] = []
            var status = sqlite3_step(statement)
            while status == SQLITE_ROW {
                result.append(AppCaptureSummary(appLabel: columnString(statement, 0),
                              count: Int(sqlite3_column_int64(statement, 1)),
                              lastCapturedAt: sqlite3_column_double(statement, 2)))
                status = sqlite3_step(statement)
            }
            guard status == SQLITE_DONE else { throw failure() }
            return result
        }
    }

    internal func columnString(_ statement: OpaquePointer, _ column: Int32) -> String {
        guard let pointer = sqlite3_column_text(statement, column) else { return "" }
        let bytes = UnsafeBufferPointer(start: pointer, count: Int(sqlite3_column_bytes(statement, column)))
        return String(decoding: bytes, as: UTF8.self)
    }

    internal func optionalColumnString(_ statement: OpaquePointer, _ column: Int32) -> String? {
        guard sqlite3_column_type(statement, column) != SQLITE_NULL,
              let pointer = sqlite3_column_text(statement, column) else { return nil }
        let bytes = UnsafeBufferPointer(start: pointer, count: Int(sqlite3_column_bytes(statement, column)))
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Serializes multi-statement transactions and direct SQLite handle operations on this
    /// connection across threads. `SQLITE_OPEN_FULLMUTEX` protects individual C API calls,
    /// not multi-statement `BEGIN IMMEDIATE ... COMMIT` sequences.
    internal func withConnectionLock<T>(_ operation: () throws -> T) rethrows -> T {
        connectionLock.lock()
        defer { connectionLock.unlock() }
        return try operation()
    }

    #if os(iOS) || os(watchOS)
    private static func applyBackgroundFriendlyProtection(toDatabaseAtPath path: String) {
        let dbURL = URL(fileURLWithPath: path)
        let targets = [
            dbURL.deletingLastPathComponent().path,
            path,
            path + "-wal",
            path + "-shm"
        ]
        for target in targets where FileManager.default.fileExists(atPath: target) {
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: target
            )
        }
    }
    #elseif os(macOS)
    private static func hardenDatabasePermissions(atPath path: String) {
        guard !path.isEmpty, path != ":memory:", !path.hasPrefix("file::memory:") else { return }
        let targets = [path, path + "-wal", path + "-shm"]
        for target in targets where FileManager.default.fileExists(atPath: target) {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target)
        }
    }
    #endif

    internal func transaction<T>(operation: String? = nil, _ body: () throws -> T) throws -> T {
        let startedAt = CFAbsoluteTimeGetCurrent()
        let maxAttempts = max(1, busyRetryPolicy.maxAttempts)
        var attempt = 0

        while true {
            attempt += 1
            connectionLock.lock()
            let isNested = transactionDepth > 0
            let savepointName = "notifdex_sp_\(transactionDepth)"
            do {
                if isNested {
                    try execute("SAVEPOINT \(savepointName)")
                } else {
                    try execute("BEGIN IMMEDIATE")
                }
            } catch let error as StoreError {
                connectionLock.unlock()
                let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - startedAt) * 1000)
                if !isNested && error.isBusy && attempt < maxAttempts && elapsedMs < busyRetryPolicy.maxElapsedMs {
                    let delaySeconds = busyRetryPolicy.retryDelaySeconds(attempt: attempt)
                    if delaySeconds > 0 {
                        Thread.sleep(forTimeInterval: delaySeconds)
                    }
                    continue
                }
                throw error.withOperation(operation.map { "\($0):begin_transaction" } ?? "begin_transaction")
            } catch {
                connectionLock.unlock()
                throw error
            }

            defer { connectionLock.unlock() }
            transactionDepth += 1
            defer { transactionDepth -= 1 }
            do {
                let result = try body()
                do {
                    if isNested {
                        try execute("RELEASE SAVEPOINT \(savepointName)")
                    } else {
                        try execute("COMMIT")
                    }
                } catch let error as StoreError {
                    throw error.withOperation(operation.map { "\($0):commit_transaction" } ?? "commit_transaction")
                }
                return result
            } catch {
                if isNested {
                    try? execute("ROLLBACK TO SAVEPOINT \(savepointName)")
                    try? execute("RELEASE SAVEPOINT \(savepointName)")
                } else {
                    try? execute("ROLLBACK")
                }
                if let storeError = error as? StoreError, let operation {
                    throw storeError.withOperation(operation)
                }
                throw error
            }
        }
    }

    /// Executes a consistent point-in-time read snapshot (`BEGIN DEFERRED`) without acquiring
    /// a SQLite write lock, allowing concurrent writers (e.g. iOS Shortcuts capture) to commit
    /// in WAL mode without `SQLITE_BUSY` contention.
    internal func readTransaction<T>(operation: String? = nil, _ body: () throws -> T) throws -> T {
        try withConnectionLock {
            if transactionDepth > 0 {
                return try body()
            }
            do {
                try execute("BEGIN DEFERRED")
            } catch let error as StoreError {
                throw error.withOperation(operation.map { "\($0):begin_read_transaction" } ?? "begin_read_transaction")
            }
            transactionDepth += 1
            defer { transactionDepth -= 1 }
            do {
                let result = try body()
                do {
                    try execute("COMMIT")
                } catch let error as StoreError {
                    throw error.withOperation(operation.map { "\($0):commit_read_transaction" } ?? "commit_read_transaction")
                }
                return result
            } catch {
                try? execute("ROLLBACK")
                if let storeError = error as? StoreError, let operation {
                    throw storeError.withOperation(operation)
                }
                throw error
            }
        }
    }

    internal func failure(operation: String? = nil) -> StoreError {
        let message = database.map { String(cString: sqlite3_errmsg($0)) } ?? "Unknown SQLite error"
        let code = database.map { sqlite3_errcode($0) }
        let extendedCode = database.map { sqlite3_extended_errcode($0) }
        return StoreError(
            description: message,
            operation: operation,
            sqliteCode: code,
            sqliteExtendedCode: extendedCode
        )
    }

    // These bind parameters in SQL order. Text and numbers remain bound values.
    internal func prepare(_ sql: String, numbersFirst: [Double] = [],
                         strings: [String?] = [], numbers: [Double] = []) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement = statement else { throw failure(operation: "prepare") }
        func checkBinding(_ result: Int32) throws {
            guard result == SQLITE_OK else {
                let error = failure(operation: "bind")
                sqlite3_finalize(statement)
                throw error
            }
        }
        var index: Int32 = 1
        for number in numbersFirst {
            try checkBinding(sqlite3_bind_double(statement, index, number))
            index += 1
        }
        for string in strings {
            if let string = string {
                guard let byteCount = Int32(exactly: string.utf8.count) else {
                    sqlite3_finalize(statement)
                    throw StoreError(description: "Text exceeds SQLite binding size", operation: "bind")
                }
                let result = string.withCString { pointer in
                    sqlite3_bind_text(statement, index, pointer, byteCount, transient)
                }
                try checkBinding(result)
            } else {
                try checkBinding(sqlite3_bind_null(statement, index))
            }
            index += 1
        }
        for number in numbers {
            try checkBinding(sqlite3_bind_double(statement, index, number))
            index += 1
        }
        return statement
    }

    internal func execute(_ sql: String, numbersFirst: [Double] = [],
                         strings: [String?] = [], numbers: [Double] = []) throws {
        try withConnectionLock {
            // sqlite3_exec handles the multi-statement initial schema only.
            if strings.isEmpty && numbersFirst.isEmpty && numbers.isEmpty {
                guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else { throw failure(operation: "exec") }
                return
            }
            let statement = try prepare(sql, numbersFirst: numbersFirst, strings: strings, numbers: numbers)
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_DONE else { throw failure(operation: "step") }
        }
    }

    internal func scalar(_ sql: String, strings: [String?] = []) throws -> Int {
        try withConnectionLock {
            let statement = try prepare(sql, strings: strings)
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW else { throw failure(operation: "scalar") }
            return Int(sqlite3_column_int64(statement, 0))
        }
    }
}

public extension CaptureStore {
    internal static let appCategory = appCategoryFor("o")

    internal static func appCategoryFor(_ alias: String) -> String {
        "CASE WHEN \(alias).app_label IN ('X', 'Twitter') THEN 'X' ELSE coalesce(nullif(\(alias).app_label, ''), 'Unknown app') END"
    }

    internal static func personRuleMatchSQL(
        obsAlias: String,
        ruleAlias: String,
        hasMatchMode: Bool = true
    ) -> String {
        let modeExpr = hasMatchMode ? "\(ruleAlias).match_mode" : "'exact'"
        return "notifdex_person_rule_match(\(appCategoryFor(obsAlias)), \(obsAlias).title, \(ruleAlias).app, \(ruleAlias).title, \(modeExpr)) = 1"
    }

    internal static func matchConflictSQL(ruleAlias: String = "m", hasMatchMode: Bool = true) -> String {
        let matchCondition = personRuleMatchSQL(obsAlias: "oc", ruleAlias: ruleAlias, hasMatchMode: hasMatchMode)
        return """
            EXISTS (
                SELECT 1 FROM observations oc
                JOIN person_observations conflicting ON conflicting.observation_id = oc.id
                WHERE \(matchCondition)
                  AND conflicting.person_id <> \(ruleAlias).person_id
            )
            """
    }

    /// Shared SQL `LEFT JOIN` clause resolving active, non-excluded, non-conflicting
    /// `person_match_rules` for observations without a manual `person_observations` link,
    /// enforcing exact-over-substring precedence and rejecting ambiguous cross-person matches
    /// via the cached $O(1)$ `notifdex_resolve_person_rule` SQLite scalar function.
    internal func personMatchRuleJoinSQL(
        obsAlias: String = "o",
        manualLinkAlias: String = "l",
        ruleAlias: String = "m"
    ) -> String {
        refreshPersonMatchRulesCacheIfNeeded()
        let app = Self.appCategoryFor(obsAlias)
        return """
            LEFT JOIN person_match_rules \(ruleAlias) ON \(ruleAlias).id = (
                CASE
                    WHEN \(manualLinkAlias).person_id IS NOT NULL
                      OR EXISTS (SELECT 1 FROM person_match_exclusions e WHERE e.observation_id = \(obsAlias).id)
                    THEN NULL
                    ELSE notifdex_resolve_person_rule(\(obsAlias).id, \(app), \(obsAlias).title)
                END
            )
            """
    }

    func personNotes(for person: String) throws -> [PersonNote] {
        try readRows("""
            SELECT id, title, body, created_at, updated_at FROM person_notes
            WHERE person_id = ? ORDER BY created_at DESC, id
            """, strings: [person]) { row in
                PersonNote(id: columnString(row, 0), title: columnString(row, 1), body: columnString(row, 2),
                           createdAt: sqlite3_column_double(row, 3), updatedAt: sqlite3_column_double(row, 4))
            }
    }

    @discardableResult
    func addPersonNote(person: String, title: String = "", body: String, at time: Double) throws -> String {
        try Self.validateNote(body, at: time)
        let id = UUID().uuidString
        try execute("""
            INSERT INTO person_notes (id, person_id, title, body, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?)
            """, strings: [id, person, title.trimmingCharacters(in: .whitespacesAndNewlines), body], numbers: [time, time])
        return id
    }

    func updatePersonNote(_ id: String, person: String, title: String? = nil, body: String, at time: Double) throws {
        try Self.validateNote(body, at: time)
        try execute("""
            UPDATE person_notes SET updated_at = max(updated_at, ?), title = coalesce(?, title), body = ?
            WHERE id = ? AND person_id = ?
            """, numbersFirst: [time], strings: [title?.trimmingCharacters(in: .whitespacesAndNewlines), body, id, person])
        guard sqlite3_changes(database) == 1 else { throw StoreError(description: "This note no longer exists for this person.") }
    }

    func deletePersonNote(_ id: String, person: String) throws {
        try transaction {
            try execute("DELETE FROM person_notes WHERE id = ? AND person_id = ?", strings: [id, person])
            guard sqlite3_changes(database) == 1 else { throw StoreError(description: "This note no longer exists for this person.") }
            try recordSyncTombstone(entityType: "person_note", entityID: id)
        }
    }

    func noteFolders() throws -> [NoteFolder] {
        try readRows("SELECT id, name FROM note_folders ORDER BY name COLLATE NOCASE, id") { row in
            NoteFolder(id: columnString(row, 0), name: columnString(row, 1))
        }
    }

    @discardableResult
    func saveNoteFolder(_ id: String? = nil, name: String) throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw StoreError(description: "Enter a folder name.") }
        let now = Date().timeIntervalSince1970
        if let id {
            try execute("UPDATE note_folders SET updated_at = max(updated_at, ?), name = ? WHERE id = ?",
                        numbersFirst: [now], strings: [name, id])
            guard sqlite3_changes(database) == 1 else { throw StoreError(description: "This folder no longer exists.") }
            return id
        }
        let newID = UUID().uuidString
        try execute("INSERT INTO note_folders (id, name, updated_at) VALUES (?, ?, ?)",
                    strings: [newID, name], numbers: [now])
        return newID
    }

    func deleteNoteFolder(_ id: String) throws {
        // SQLite clears the folder reference on each note in the same write.
        try transaction {
            try execute("DELETE FROM note_folders WHERE id = ?", strings: [id])
            guard sqlite3_changes(database) == 1 else { throw StoreError(description: "This folder no longer exists.") }
            try recordSyncTombstone(entityType: "note_folder", entityID: id)
        }
    }

    func personalNotes() throws -> [PersonalNote] {
        try readRows("""
            SELECT id, folder_id, title, body, created_at, updated_at FROM personal_notes
            ORDER BY updated_at DESC, id
            """) { row in
                PersonalNote(id: columnString(row, 0),
                             folderID: sqlite3_column_type(row, 1) == SQLITE_NULL ? nil : columnString(row, 1),
                             title: columnString(row, 2), body: columnString(row, 3),
                             createdAt: sqlite3_column_double(row, 4), updatedAt: sqlite3_column_double(row, 5))
            }
    }

    @discardableResult
    func savePersonalNote(_ id: String? = nil, folderID: String?, title: String, body: String, at time: Double) throws -> String {
        try Self.validateNote(body, at: time)
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id {
            try execute("""
                UPDATE personal_notes SET updated_at = max(updated_at, ?), folder_id = ?, title = ?, body = ?
                WHERE id = ?
                """, numbersFirst: [time], strings: [folderID, title, body, id])
            guard sqlite3_changes(database) == 1 else { throw StoreError(description: "This note no longer exists.") }
            return id
        }
        let newID = UUID().uuidString
        try execute("""
            INSERT INTO personal_notes (id, folder_id, title, body, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?)
            """, strings: [newID, folderID, title, body], numbers: [time, time])
        return newID
    }

    func deletePersonalNote(_ id: String) throws {
        try transaction {
            try execute("DELETE FROM personal_notes WHERE id = ?", strings: [id])
            guard sqlite3_changes(database) == 1 else { throw StoreError(description: "This note no longer exists.") }
            try recordSyncTombstone(entityType: "personal_note", entityID: id)
        }
    }

    private static func validateNote(_ body: String, at time: Double) throws {
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw StoreError(description: "Enter a note before saving.")
        }
        guard time.isFinite else { throw StoreError(description: "Invalid note timestamp.") }
    }

    func inbox(_ query: InboxQuery, pinnedUnreadIDs: Set<Int64> = []) throws -> [InboxEntry] {
        try inboxRows(query, selectedID: nil, forceExcludeHidden: false, pinnedUnreadIDs: pinnedUnreadIDs)
    }

    /// Bounded, cross-device-collapsed inbox query using scoped provenance lookup.
    /// When `excludeHidden` is `true`, individually hidden and rule-hidden alerts are excluded
    /// across ALL scopes (including `.inbox(_, saved: true)`, `.followUps`, and `.person`).
    func collapsedInbox(
        _ query: InboxQuery,
        pinnedUnreadIDs: Set<Int64> = [],
        excludeHidden: Bool = false
    ) throws -> [HybridInboxItem] {
        let targetLimit = max(1, query.limit)
        var fetchLimit = targetLimit <= Int.max / 2 ? targetLimit * 2 : Int.max
        while true {
            var fetchQuery = query
            fetchQuery.limit = fetchLimit
            let rawEntries = try inboxRows(
                fetchQuery,
                selectedID: nil,
                forceExcludeHidden: excludeHidden,
                pinnedUnreadIDs: pinnedUnreadIDs
            )
            guard !rawEntries.isEmpty else { return [] }
            let provenance = try provenanceByObservationID(
                for: rawEntries.map(\.id),
                computeMissingLogicalKeys: false
            )
            let collapsed = HybridInboxProjection.collapse(rawEntries, provenanceByID: provenance)
            if collapsed.count >= targetLimit || rawEntries.count < fetchLimit || fetchLimit > Int.max / 2 {
                return Array(collapsed.prefix(targetLimit))
            }
            fetchLimit *= 2
        }
    }

    /// Keep an open alert available when reading or unflagging removes it from the filtered list.
    func selectedInboxEntry(_ id: Int64, in query: InboxQuery) throws -> InboxEntry? {
        var lookup = query
        lookup.readFilter = .all
        if case .flagged(let app) = lookup.scope {
            lookup.scope = .inbox(app: app, saved: false)
        }
        lookup.limit = 1
        return try inboxRows(lookup, selectedID: id, forceExcludeHidden: false).first
    }

    /// Counts distinct (cross-device-collapsed) alerts matching `query`'s scope, readFilter,
    /// workspace, and search, ignoring `query.limit`.
    func countCollapsed(matching query: InboxQuery, excludeHidden: Bool = false) throws -> Int {
        let parts = inboxQueryParts(query, selectedID: nil, forceExcludeHidden: excludeHidden)
        let summary = try readRows("""
            SELECT COUNT(*), COUNT(DISTINCT o.source_id)
            \(parts.fromClause)
            \(parts.whereClause)
            """, strings: parts.arguments) { row in
                (Int(sqlite3_column_int64(row, 0)), Int(sqlite3_column_int64(row, 1)))
            }.first ?? (0, 0)
        guard summary.0 > 0 else { return 0 }
        // Cross-device collapsing only merges rows from different capture sources;
        // same-source alerts are always distinct.
        if summary.1 <= 1 {
            return summary.0
        }

        let candidates = try readRows("""
            SELECT \(parts.app), o.title, o.subtitle, o.body, o.captured_at, o.source_id
            \(parts.fromClause)
            \(parts.whereClause) ORDER BY \(parts.order)
            """, strings: parts.arguments) { row in
                HybridInboxProjection.CollapseCandidate(
                    app: columnString(row, 0),
                    title: columnString(row, 1),
                    subtitle: columnString(row, 2),
                    body: columnString(row, 3),
                    capturedAt: sqlite3_column_double(row, 4),
                    sourceID: columnString(row, 5)
                )
            }
        return HybridInboxProjection.countCollapsed(candidates)
    }

    /// Counts distinct (cross-device-collapsed) alerts grouped by normalized app category,
    /// matching `query`'s scope, readFilter, workspace, and search, ignoring `query.limit`.
    func countCollapsedByApp(matching query: InboxQuery, excludeHidden: Bool = false) throws -> [String: Int] {
        let parts = inboxQueryParts(query, selectedID: nil, forceExcludeHidden: excludeHidden)
        let groups = try readRows("""
            SELECT \(parts.app), COUNT(*), COUNT(DISTINCT o.source_id)
            \(parts.fromClause)
            \(parts.whereClause)
            GROUP BY \(parts.app)
            """, strings: parts.arguments) { row in
                (
                    columnString(row, 0),
                    Int(sqlite3_column_int64(row, 1)),
                    Int(sqlite3_column_int64(row, 2))
                )
            }
        guard !groups.isEmpty else { return [:] }

        var counts: [String: Int] = [:]
        counts.reserveCapacity(groups.count)
        var multiSourceApps: [String] = []

        for (app, rowCount, distinctSources) in groups {
            if distinctSources <= 1 {
                counts[app] = rowCount
            } else {
                multiSourceApps.append(app)
            }
        }

        guard !multiSourceApps.isEmpty else { return counts }

        let placeholders = Array(repeating: "?", count: multiSourceApps.count).joined(separator: ", ")
        let appFilter = "\(parts.app) IN (\(placeholders))"
        let combinedWhere = parts.whereClause.isEmpty
            ? "WHERE \(appFilter)"
            : "\(parts.whereClause) AND \(appFilter)"
        let combinedArguments = parts.arguments + multiSourceApps.map { Optional($0) }

        let candidates = try readRows("""
            SELECT \(parts.app), o.title, o.subtitle, o.body, o.captured_at, o.source_id
            \(parts.fromClause)
            \(combinedWhere) ORDER BY \(parts.order)
            """, strings: combinedArguments) { row in
                HybridInboxProjection.CollapseCandidate(
                    app: columnString(row, 0),
                    title: columnString(row, 1),
                    subtitle: columnString(row, 2),
                    body: columnString(row, 3),
                    capturedAt: sqlite3_column_double(row, 4),
                    sourceID: columnString(row, 5)
                )
            }

        for (app, count) in HybridInboxProjection.countCollapsedByApp(candidates) {
            counts[app] = count
        }
        return counts
    }

    /// Counts distinct (cross-device-collapsed) unread alerts matching `query`'s scope and search,
    /// ignoring `query.limit` and `query.readFilter`.
    func countUnread(matching query: InboxQuery, excludeHidden: Bool = false) throws -> Int {
        var unreadQuery = query
        unreadQuery.readFilter = .unread
        return try countCollapsed(matching: unreadQuery, excludeHidden: excludeHidden)
    }

    /// Atomically marks all unread alerts matching `query`'s scope and search as read (ignoring
    /// `query.limit` and `query.readFilter`), propagating across cross-device twins and bumping
    /// `workflow_version` once per distinct transitioned alert. Returns the exact observation IDs
    /// that transitioned from unread to read so Undo only restores those rows.
    @discardableResult
    func markAllRead(matching query: InboxQuery, excludeHidden: Bool = false) throws -> [Int64] {
        try transaction(operation: "mark_all_read") {
            var unreadQuery = query
            unreadQuery.readFilter = .unread
            let unreadIDs = try inboxRows(
                unreadQuery,
                selectedID: nil,
                forceExcludeHidden: excludeHidden,
                unbounded: true
            ).map(\.id)
            return try applySetReadReturningTransitioned(unreadIDs, read: true)
        }
    }

    private struct InboxQuerySQLParts {
        let app: String
        let subject: String
        let individuallyHidden: String
        let titleHidden: String
        let bodyHidden: String
        let appHidden: String
        let customRuleHidden: String
        let read: String
        let flagged: String
        let fromClause: String
        let whereClause: String
        let order: String
        let arguments: [String?]
    }

    private func inboxQueryParts(
        _ query: InboxQuery,
        selectedID: Int64?,
        forceExcludeHidden: Bool,
        pinnedUnreadIDs: Set<Int64> = []
    ) -> InboxQuerySQLParts {
        refreshCustomHideRulesCacheIfNeeded()
        var filters: [String] = []
        var arguments: [String?] = []
        let app = Self.appCategory
        // The probe exposed Gmail's subject as preview text. Other apps need
        // an observed subject mapping before they can offer a subject rule.
        let subject = "CASE WHEN o.app_label = 'Gmail' THEN o.body END"
        let individuallyHidden = "EXISTS (SELECT 1 FROM hidden_observations h WHERE h.observation_id = o.id)"
        func hasHideRule(for field: InboxRuleMatch.Field) -> String {
            switch field {
            case .title, .body:
                let column = field.rawValue
                return """
                    EXISTS (SELECT 1 FROM inbox_filters f
                            WHERE f.enabled = 1 AND f.app = \(app) AND f.field = '\(column)' AND f.value = o.\(column))
                    """
            case .app:
                return """
                    EXISTS (SELECT 1 FROM inbox_filters f
                            WHERE f.enabled = 1 AND f.app = \(app) AND f.field = 'app')
                    """
            }
        }
        let titleHidden = hasHideRule(for: .title)
        let bodyHidden = hasHideRule(for: .body)
        let appHidden = hasHideRule(for: .app)
        let customRuleHidden = "notifdex_custom_hide_match(\(app), o.title, o.subtitle, o.body) = 1"
        let hidden = "(\(individuallyHidden) OR \(titleHidden) OR \(bodyHidden) OR \(appHidden) OR \(customRuleHidden))"
        let read = "EXISTS (SELECT 1 FROM read_observations r WHERE r.observation_id = o.id)"
        let flagged = "EXISTS (SELECT 1 FROM flagged_observations f WHERE f.observation_id = o.id)"
        switch query.scope {
        case .inbox(let appLabel, let saved):
            if let appLabel {
                filters.append("\(app) = ?")
                arguments.append(appLabel)
            }
            if saved { filters.append("w.saved = 1") }
            else { filters.append("NOT \(hidden)") }
        case .flagged(let appLabel):
            filters.append("\(flagged) AND NOT \(hidden)")
            if let appLabel {
                filters.append("\(app) = ?")
                arguments.append(appLabel)
            }
        case .hidden(let appLabel):
            filters.append(hidden)
            if let appLabel {
                filters.append("\(app) = ?")
                arguments.append(appLabel)
            }
        case .person(let id):
            filters.append("p.id = ?")
            arguments.append(id)
        case .followUps:
            filters.append("w.due_at IS NOT NULL AND w.done = 0")
        }
        if forceExcludeHidden {
            filters.append("NOT \(hidden)")
        }
        if let workspace = query.workspaceID {
            filters.append("""
                EXISTS (SELECT 1 FROM person_workspaces pw
                        WHERE pw.person_id = p.id AND pw.workspace_id = ?)
                """)
            arguments.append(workspace)
        }
        switch query.readFilter {
        case .all: break
        case .unread:
            if pinnedUnreadIDs.isEmpty {
                filters.append("NOT (\(read))")
            } else {
                let boundedPinned = Array(pinnedUnreadIDs.sorted().prefix(500))
                let placeholders = Array(repeating: "?", count: boundedPinned.count).joined(separator: ", ")
                filters.append("(NOT (\(read)) OR o.id IN (\(placeholders)))")
                arguments.append(contentsOf: boundedPinned.map(String.init))
            }
        case .read: filters.append(read)
        }
        if let selectedID {
            filters.append("o.id = ?")
            arguments.append(String(selectedID))
        }
        if !query.search.isEmpty {
            let term = query.search.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_")
            let fields = [app, "o.title", "o.subtitle", "o.body", "p.display_name"]
            filters.append("(" + fields.map { "\($0) LIKE ? ESCAPE '\\'" }.joined(separator: " OR ") + ")")
            arguments.append(contentsOf: fields.map { _ in "%\(term)%" })
        }
        let whereClause = filters.isEmpty ? "" : "WHERE " + filters.joined(separator: " AND ")
        let order: String
        switch query.scope {
        case .inbox(_, false), .flagged:
            let direction = query.order == .newestFirst ? "DESC" : "ASC"
            order = "o.captured_at \(direction), o.id \(direction)"
        case .followUps:
            order = query.order == .newestFirst ? "w.due_at DESC, o.id ASC" : "w.due_at ASC, o.id DESC"
        case .person:
            order = "o.captured_at DESC, o.id DESC"
        default: order = "o.id DESC"
        }
        let ruleJoin = personMatchRuleJoinSQL(obsAlias: "o", manualLinkAlias: "l", ruleAlias: "m")
        let fromClause = """
            FROM observations o
            LEFT JOIN observation_work w ON w.observation_id = o.id
            LEFT JOIN person_observations l ON l.observation_id = o.id
            \(ruleJoin)
            LEFT JOIN people p ON p.id = coalesce(l.person_id, m.person_id)
            """
        return InboxQuerySQLParts(
            app: app,
            subject: subject,
            individuallyHidden: individuallyHidden,
            titleHidden: titleHidden,
            bodyHidden: bodyHidden,
            appHidden: appHidden,
            customRuleHidden: customRuleHidden,
            read: read,
            flagged: flagged,
            fromClause: fromClause,
            whereClause: whereClause,
            order: order,
            arguments: arguments
        )
    }

    private func inboxRows(
        _ query: InboxQuery,
        selectedID: Int64?,
        forceExcludeHidden: Bool,
        unbounded: Bool = false,
        pinnedUnreadIDs: Set<Int64> = []
    ) throws -> [InboxEntry] {
        let parts = inboxQueryParts(
            query,
            selectedID: selectedID,
            forceExcludeHidden: forceExcludeHidden,
            pinnedUnreadIDs: pinnedUnreadIDs
        )
        let limitClause = unbounded ? "" : " LIMIT ?"
        let numbers: [Double] = unbounded ? [] : [Double(max(1, query.limit))]
        return try readRows("""
            SELECT o.id, \(parts.app), o.title, o.subtitle, o.body, o.captured_at,
                   w.saved, w.due_at, w.done, p.id, p.display_name,
                   \(parts.subject), \(parts.individuallyHidden), \(parts.titleHidden), \(parts.bodyHidden),
                   \(parts.read), m.id, \(parts.flagged), \(parts.appHidden), \(parts.customRuleHidden)
            \(parts.fromClause)
            \(parts.whereClause) ORDER BY \(parts.order)\(limitClause)
            """, strings: parts.arguments, numbers: numbers) { row in
                InboxEntry(id: sqlite3_column_int64(row, 0), app: columnString(row, 1),
                           title: columnString(row, 2), subtitle: columnString(row, 3),
                           body: columnString(row, 4), capturedAt: sqlite3_column_double(row, 5),
                           saved: sqlite3_column_int(row, 6) != 0,
                           dueAt: sqlite3_column_type(row, 7) == SQLITE_NULL ? nil : sqlite3_column_double(row, 7),
                           done: sqlite3_column_int(row, 8) != 0,
                           personID: sqlite3_column_type(row, 9) == SQLITE_NULL ? nil : columnString(row, 9),
                           personName: columnString(row, 10), subject: columnString(row, 11),
                           individuallyHidden: sqlite3_column_int(row, 12) != 0,
                           titleFiltered: sqlite3_column_int(row, 13) != 0,
                           bodyFiltered: sqlite3_column_int(row, 14) != 0,
                           appFiltered: sqlite3_column_int(row, 18) != 0,
                           customRuleFiltered: sqlite3_column_int(row, 19) != 0,
                           isRead: sqlite3_column_int(row, 15) != 0,
                           isFlagged: sqlite3_column_int(row, 17) != 0,
                           personRuleID: sqlite3_column_type(row, 16) == SQLITE_NULL ? nil : columnString(row, 16))
            }
    }

    func setRead(_ observation: Int64, read: Bool) throws {
        try transaction(operation: "set_read") {
            let sql = read
                ? "INSERT INTO read_observations VALUES (?) ON CONFLICT DO NOTHING"
                : "DELETE FROM read_observations WHERE observation_id = ?"
            try execute(sql, strings: [String(observation)])
            try? bumpExistingSyncWorkflowVersion(for: observation)
            for twinID in (try? crossDeviceTwinIDs(for: observation)) ?? [] {
                try? execute(sql, strings: [String(twinID)])
                try? bumpExistingSyncWorkflowVersion(for: twinID)
            }
        }
    }

    func setRead(_ observations: [Int64], read: Bool) throws {
        _ = try setReadReturningTransitioned(observations, read: read)
    }

    /// Atomically updates read state for `observations` and their deduplicated cross-device twins,
    /// touching and bumping `workflow_version` only once per observation whose read state actually
    /// changed. Returns the exact observation IDs that transitioned.
    @discardableResult
    func setReadReturningTransitioned(_ observations: [Int64], read: Bool) throws -> [Int64] {
        guard !observations.isEmpty else { return [] }
        return try transaction(operation: "bulk_set_read") {
            try applySetReadReturningTransitioned(observations, read: read)
        }
    }

    private func applySetReadReturningTransitioned(_ observations: [Int64], read: Bool) throws -> [Int64] {
        guard !observations.isEmpty else { return [] }
        var seen = Set<Int64>()
        var expanded: [Int64] = []
        expanded.reserveCapacity(observations.count)
        for observation in observations {
            if seen.insert(observation).inserted {
                expanded.append(observation)
            }
            for twinID in (try? crossDeviceTwinIDs(for: observation)) ?? [] {
                if seen.insert(twinID).inserted {
                    expanded.append(twinID)
                }
            }
        }
        guard !expanded.isEmpty else { return [] }

        var currentlyRead = Set<Int64>()
        let batchSize = 500
        var start = 0
        while start < expanded.count {
            let end = min(start + batchSize, expanded.count)
            let batch = expanded[start..<end]
            let placeholders = Array(repeating: "?", count: batch.count).joined(separator: ", ")
            let ids = try readRows(
                "SELECT observation_id FROM read_observations WHERE observation_id IN (\(placeholders))",
                strings: batch.map(String.init)
            ) { sqlite3_column_int64($0, 0) }
            currentlyRead.formUnion(ids)
            start = end
        }

        let transitioned = expanded.filter { id in
            read ? !currentlyRead.contains(id) : currentlyRead.contains(id)
        }
        guard !transitioned.isEmpty else { return [] }

        let sql = read
            ? "INSERT INTO read_observations VALUES (?) ON CONFLICT DO NOTHING"
            : "DELETE FROM read_observations WHERE observation_id = ?"
        for id in transitioned {
            try execute(sql, strings: [String(id)])
            try? bumpExistingSyncWorkflowVersion(for: id)
        }
        return transitioned
    }

    func setFlag(_ observation: Int64, flagged: Bool) throws {
        try transaction(operation: "set_flag") {
            let sql = flagged
                ? "INSERT INTO flagged_observations VALUES (?) ON CONFLICT DO NOTHING"
                : "DELETE FROM flagged_observations WHERE observation_id = ?"
            try execute(sql, strings: [String(observation)])
            try? bumpExistingSyncWorkflowVersion(for: observation)
            for twinID in (try? crossDeviceTwinIDs(for: observation)) ?? [] {
                try? execute(sql, strings: [String(twinID)])
                try? bumpExistingSyncWorkflowVersion(for: twinID)
            }
        }
    }

    func setFlag(_ observations: [Int64], flagged: Bool) throws {
        guard !observations.isEmpty else { return }
        try transaction(operation: "bulk_set_flag") {
            for observation in observations {
                try setFlag(observation, flagged: flagged)
            }
        }
    }

    func hideAlert(_ observation: Int64, at time: Double = Date().timeIntervalSince1970) throws {
        try transaction(operation: "hide_alert") {
            try hideAlertInTransaction(observation, at: time)
        }
    }

    func hideAlerts(_ observations: [Int64], at time: Double = Date().timeIntervalSince1970) throws {
        guard !observations.isEmpty else { return }
        try transaction(operation: "bulk_hide_alerts") {
            for observation in observations {
                try hideAlertInTransaction(observation, at: time)
            }
        }
    }

    private func hideAlertInTransaction(_ observation: Int64, at time: Double) throws {
        try execute("INSERT INTO hidden_observations VALUES (?) ON CONFLICT DO NOTHING",
                    strings: [String(observation)])
        try? ensureAndBumpHiddenVersion(for: observation, at: time)
        for twinID in (try? crossDeviceTwinIDs(for: observation)) ?? [] {
            try? execute("INSERT INTO hidden_observations VALUES (?) ON CONFLICT DO NOTHING",
                         strings: [String(twinID)])
            try? ensureAndBumpHiddenVersion(for: twinID, at: time)
        }
    }

    func restoreAlert(_ observation: Int64, at time: Double = Date().timeIntervalSince1970) throws {
        try transaction(operation: "restore_alert") {
            try restoreAlertInTransaction(observation, at: time)
        }
    }

    func restoreAlerts(_ observations: [Int64], at time: Double = Date().timeIntervalSince1970) throws {
        guard !observations.isEmpty else { return }
        try transaction(operation: "bulk_restore_alerts") {
            for observation in observations {
                try restoreAlertInTransaction(observation, at: time)
            }
        }
    }

    private func restoreAlertInTransaction(_ observation: Int64, at time: Double) throws {
        try execute("DELETE FROM hidden_observations WHERE observation_id = ?", strings: [String(observation)])
        try? ensureAndBumpHiddenVersion(for: observation, at: time)
        for twinID in (try? crossDeviceTwinIDs(for: observation)) ?? [] {
            try? execute("DELETE FROM hidden_observations WHERE observation_id = ?", strings: [String(twinID)])
            try? ensureAndBumpHiddenVersion(for: twinID, at: time)
        }
    }

    func hideSubject(app: String, subject: String) throws {
        guard app == "Gmail", !subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw StoreError(description: "This alert has no supported subject.")
        }
        try addHideRule(InboxRuleMatch(app: app, field: .body, text: subject))
    }

    func restoreSubject(app: String, subject: String) throws {
        guard app == "Gmail" else { return }
        try removeHideRule(InboxRuleMatch(app: app, field: .body, text: subject))
    }

    func previewHideRule(_ match: InboxRuleMatch) throws -> Int {
        try validateHideRule(match)
        switch match.field {
        case .title, .body:
            return try scalar("""
                SELECT count(*) FROM observations o WHERE \(Self.appCategory) = ? AND o.\(match.field.rawValue) = ?
                """, strings: [match.app, match.text])
        case .app:
            return try scalar("""
                SELECT count(*) FROM observations o WHERE \(Self.appCategory) = ?
                """, strings: [match.app])
        }
    }

    func previewHideRules(_ matches: [InboxRuleMatch]) throws -> Int {
        guard !matches.isEmpty else { return 0 }
        var matchedIDs = Set<Int64>()
        for match in matches {
            try validateHideRule(match)
            let ids: [Int64]
            switch match.field {
            case .title, .body:
                ids = try readRows("""
                    SELECT o.id FROM observations o WHERE \(Self.appCategory) = ? AND o.\(match.field.rawValue) = ?
                    """, strings: [match.app, match.text]) { sqlite3_column_int64($0, 0) }
            case .app:
                ids = try readRows("""
                    SELECT o.id FROM observations o WHERE \(Self.appCategory) = ?
                    """, strings: [match.app]) { sqlite3_column_int64($0, 0) }
            }
            matchedIDs.formUnion(ids)
        }
        return matchedIDs.count
    }

    @discardableResult
    func addHideRule(_ match: InboxRuleMatch, at time: Double = Date().timeIntervalSince1970) throws -> Bool {
        try validateHideRule(match)
        return try transaction(operation: "add_hide_rule") {
            try addHideRuleInTransaction(match, at: time)
        }
    }

    @discardableResult
    func addHideRules(_ matches: [InboxRuleMatch], at time: Double = Date().timeIntervalSince1970) throws -> [InboxRuleMatch] {
        guard !matches.isEmpty else { return [] }
        for match in matches { try validateHideRule(match) }
        return try transaction(operation: "bulk_add_hide_rules") {
            var added: [InboxRuleMatch] = []
            for match in matches {
                if try addHideRuleInTransaction(match, at: time) {
                    added.append(match)
                }
            }
            guard !added.isEmpty else {
                throw StoreError(description: matches.count == 1
                    ? "That hide rule already exists."
                    : "Those hide rules already exist.")
            }
            return added
        }
    }

    private func addHideRuleInTransaction(_ match: InboxRuleMatch, at time: Double) throws -> Bool {
        // Clamp updated_at strictly above any local tombstone for this rule so re-creating
        // a deleted rule under minor cross-device clock skew is never suppressed on sync.
        let tombstoneAt = (try? readRows(
            "SELECT deleted_at FROM sync_tombstones WHERE entity_type = 'inbox_filter' AND entity_id = ? LIMIT 1",
            strings: [match.canonicalSyncKey]
        ) { sqlite3_column_double($0, 0) })?.first
        let effectiveTime = tombstoneAt.map { max(time, $0 + 0.001) } ?? time

        let existing = try readRows("""
            SELECT enabled FROM inbox_filters WHERE app = ? AND field = ? AND value = ? LIMIT 1
            """, strings: [match.app, match.field.rawValue, match.text]) { sqlite3_column_int($0, 0) != 0 }.first
        if let existing {
            if existing { return false }
            try execute("""
                UPDATE inbox_filters SET enabled = 1, updated_at = max(updated_at, ?)
                WHERE app = ? AND field = ? AND value = ?
                """, numbersFirst: [effectiveTime], strings: [match.app, match.field.rawValue, match.text])
            return true
        }
        try execute("""
            INSERT INTO inbox_filters (app, field, value, enabled, updated_at) VALUES (?, ?, ?, 1, ?)
            """, strings: [match.app, match.field.rawValue, match.text], numbers: [effectiveTime])
        return sqlite3_changes(database) == 1
    }

    func setHideRuleEnabled(_ match: InboxRuleMatch, enabled: Bool, at time: Double = Date().timeIntervalSince1970) throws {
        try validateHideRule(match)
        try execute("""
            UPDATE inbox_filters SET enabled = ?, updated_at = max(updated_at, ?)
            WHERE app = ? AND field = ? AND value = ?
            """, numbersFirst: [enabled ? 1 : 0, time], strings: [match.app, match.field.rawValue, match.text])
    }

    func removeHideRule(_ match: InboxRuleMatch, at time: Double = Date().timeIntervalSince1970) throws {
        try transaction(operation: "remove_hide_rule") {
            try removeHideRuleInTransaction(match, at: time)
        }
    }

    func removeHideRules(_ matches: [InboxRuleMatch], at time: Double = Date().timeIntervalSince1970) throws {
        guard !matches.isEmpty else { return }
        try transaction(operation: "bulk_remove_hide_rules") {
            for match in matches {
                try removeHideRuleInTransaction(match, at: time)
            }
        }
    }

    private func removeHideRuleInTransaction(_ match: InboxRuleMatch, at time: Double) throws {
        try execute("DELETE FROM inbox_filters WHERE app = ? AND field = ? AND value = ?",
                    strings: [match.app, match.field.rawValue, match.text])
        try recordSyncTombstone(entityType: "inbox_filter", entityID: match.canonicalSyncKey, at: time)
    }

    func inboxFilters() throws -> [InboxFilter] {
        try readRows("SELECT id, app, field, value, enabled, updated_at FROM inbox_filters ORDER BY app, field, value") { row in
            let field = InboxRuleMatch.Field(rawValue: columnString(row, 2)) ?? .body
            let match = InboxRuleMatch(app: columnString(row, 1), field: field, text: columnString(row, 3))
            return InboxFilter(
                id: sqlite3_column_int64(row, 0),
                match: match,
                enabled: sqlite3_column_int(row, 4) != 0,
                updatedAt: sqlite3_column_double(row, 5)
            )
        }
    }

    private func validateHideRule(_ match: InboxRuleMatch) throws {
        guard !match.app.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, match.app != "Unknown app",
              !match.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw StoreError(description: "Choose an alert with a known app and nonempty text.")
        }
    }

    // MARK: - Custom Hide Rules (Issue #355)

    func customHideRules() throws -> [CustomHideRule] {
        guard hasCustomHideRulesTable else { return [] }
        return try readCustomHideRulesRows(enabledOnly: false)
    }

    internal func readCustomHideRulesRows(enabledOnly: Bool) throws -> [CustomHideRule] {
        guard hasCustomHideRulesTable else { return [] }
        let whereClause = enabledOnly ? "WHERE enabled = 1" : ""
        if hasCustomHideRuleConditionsColumns {
            return try readRows("""
                SELECT id, apps_json, field, match_mode, pattern, enabled, updated_at, combinator, conditions_json
                FROM custom_hide_rules
                \(whereClause)
                ORDER BY updated_at DESC, id ASC
                """) { row -> CustomHideRule? in
                let id = columnString(row, 0)
                let apps = Self.decodeCustomRuleApps(columnString(row, 1))
                guard let field = CustomHideRuleField(rawValue: columnString(row, 2)),
                      let matchMode = CustomHideRuleMatchMode(rawValue: columnString(row, 3)) else {
                    return nil
                }
                let combinator = CustomHideRuleCombinator(rawValue: columnString(row, 7)) ?? .all
                let conditions = Self.decodeCustomRuleConditions(columnString(row, 8))
                return CustomHideRule(
                    id: id,
                    apps: apps,
                    field: field,
                    matchMode: matchMode,
                    pattern: columnString(row, 4),
                    combinator: combinator,
                    conditions: conditions,
                    enabled: sqlite3_column_int(row, 5) != 0,
                    updatedAt: sqlite3_column_double(row, 6)
                )
            }.compactMap { $0 }
        }
        return try readRows("""
            SELECT id, apps_json, field, match_mode, pattern, enabled, updated_at
            FROM custom_hide_rules
            \(whereClause)
            ORDER BY updated_at DESC, id ASC
            """) { row -> CustomHideRule? in
            let id = columnString(row, 0)
            let appsJSON = columnString(row, 1)
            let apps = Self.decodeCustomRuleApps(appsJSON)
            guard let field = CustomHideRuleField(rawValue: columnString(row, 2)),
                  let matchMode = CustomHideRuleMatchMode(rawValue: columnString(row, 3)) else {
                return nil
            }
            return CustomHideRule(
                id: id,
                apps: apps,
                field: field,
                matchMode: matchMode,
                pattern: columnString(row, 4),
                enabled: sqlite3_column_int(row, 5) != 0,
                updatedAt: sqlite3_column_double(row, 6)
            )
        }.compactMap { $0 }
    }

    func previewCustomHideRule(_ rule: CustomHideRule) throws -> Int {
        try previewCustomHideRuleDetails(rule, sampleLimit: 0).count
    }

    func previewCustomHideRuleDetails(
        _ rule: CustomHideRule,
        sampleLimit: Int = 5,
        contactsIndexOverride: ContactsLookupIndex? = nil
    ) throws -> CustomHideRulePreview {
        try NotificationRuleMatcher.validate(rule)
        let compiled = CompiledCustomHideRule(rule)
        let contactsIndex = contactsIndexOverride ?? ((try? contactsLookupIndex()) ?? .unavailable)
        let rows = try readRows("""
            SELECT \(Self.appCategory), o.title, o.subtitle, o.body
            FROM observations o
            ORDER BY o.captured_at DESC, o.id DESC
            """) { row in
            (
                app: columnString(row, 0),
                title: columnString(row, 1),
                subtitle: columnString(row, 2),
                body: columnString(row, 3)
            )
        }
        var count = 0
        var samples: [CustomHideRulePreviewSample] = []
        for row in rows {
            if compiled.matches(
                app: row.app,
                title: row.title,
                subtitle: row.subtitle,
                body: row.body,
                contactsIndex: contactsIndex
            ) {
                count += 1
                if samples.count < sampleLimit {
                    samples.append(CustomHideRulePreviewSample(
                        app: row.app,
                        title: row.title,
                        subtitle: row.subtitle,
                        body: row.body
                    ))
                }
            }
        }
        return CustomHideRulePreview(count: count, sampleAlerts: samples)
    }

    func saveCustomHideRule(_ rule: CustomHideRule, at time: Double = Date().timeIntervalSince1970) throws {
        try NotificationRuleMatcher.validate(rule)
        let normalizedConditions = rule.conditions.map { condition -> CustomHideRuleCondition in
            CustomHideRuleCondition(
                id: condition.id,
                field: condition.field,
                op: condition.op,
                value: condition.op.requiresValue ? condition.trimmedValue : "",
                values: condition.op.requiresValueList ? condition.normalizedValues : []
            )
        }
        let normalized = CustomHideRule(
            id: rule.id,
            apps: rule.apps,
            field: normalizedConditions.isEmpty ? rule.field : .any,
            matchMode: normalizedConditions.isEmpty ? rule.matchMode : .exactPhrase,
            pattern: (normalizedConditions.isEmpty && rule.field != .app)
                ? rule.pattern.trimmingCharacters(in: .whitespacesAndNewlines)
                : "",
            combinator: rule.combinator,
            conditions: normalizedConditions,
            enabled: rule.enabled,
            updatedAt: time
        )
        let appsJSON = Self.encodeCustomRuleApps(normalized.apps)
        let conditionsJSON = Self.encodeCustomRuleConditions(normalized.conditions)
        try transaction(operation: "save_custom_hide_rule") {
            let tombstoneAt = (try? readRows(
                "SELECT deleted_at FROM sync_tombstones WHERE entity_type = 'custom_hide_rule' AND entity_id = ? LIMIT 1",
                strings: [normalized.id]
            ) { sqlite3_column_double($0, 0) })?.first
            let effectiveTime = tombstoneAt.map { max(time, $0 + 0.001) } ?? time

            try execute("""
                INSERT INTO custom_hide_rules (id, apps_json, field, match_mode, pattern, combinator, conditions_json, enabled, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    apps_json = excluded.apps_json,
                    field = excluded.field,
                    match_mode = excluded.match_mode,
                    pattern = excluded.pattern,
                    combinator = excluded.combinator,
                    conditions_json = excluded.conditions_json,
                    enabled = excluded.enabled,
                    updated_at = max(custom_hide_rules.updated_at, excluded.updated_at)
                """,
                strings: [
                    normalized.id,
                    appsJSON,
                    normalized.field.rawValue,
                    normalized.matchMode.rawValue,
                    normalized.pattern,
                    normalized.combinator.rawValue,
                    conditionsJSON
                ],
                numbers: [normalized.enabled ? 1 : 0, effectiveTime]
            )
        }
        try reloadCustomHideRulesCache()
    }

    func setCustomHideRuleEnabled(id: String, enabled: Bool, at time: Double = Date().timeIntervalSince1970) throws {
        try transaction(operation: "toggle_custom_hide_rule") {
            try execute("""
                UPDATE custom_hide_rules SET enabled = ?, updated_at = max(updated_at, ?)
                WHERE id = ?
                """, numbersFirst: [enabled ? 1 : 0, time], strings: [id])
        }
        try reloadCustomHideRulesCache()
    }

    func removeCustomHideRule(id: String, at time: Double = Date().timeIntervalSince1970) throws {
        try transaction(operation: "remove_custom_hide_rule") {
            try execute("DELETE FROM custom_hide_rules WHERE id = ?", strings: [id])
            try recordSyncTombstone(entityType: "custom_hide_rule", entityID: id, at: time)
        }
        try reloadCustomHideRulesCache()
    }

    func matchingCustomHideRules(for entry: InboxEntry) throws -> [CustomHideRule] {
        guard hasCustomHideRulesTable else { return [] }
        let active = try readCustomHideRulesRows(enabledOnly: true)
        let contactsIndex = (try? contactsLookupIndex()) ?? .unavailable
        return active.filter { rule in
            NotificationRuleMatcher.matchesRule(
                rule,
                app: entry.app,
                title: entry.title,
                subtitle: entry.subtitle,
                body: entry.body,
                contactsIndex: contactsIndex
            )
        }
    }

    // MARK: - Device-Local Apple Contacts Lookup Index (Issue #440)

    /// Atomically replaces the device-local Apple Contacts lookup index used by `Sender is in Contacts`
    /// and `Sender is not in Contacts` hide rules. Never synced to CloudKit.
    /// When `authState.isAccessible == false`, clears all cached keys so contact rules fail open.
    func replaceAppleContactsLookupIndex(
        contacts: [AppleContactRecord],
        authState: ContactsLookupAuthorizationState,
        at time: Double = Date().timeIntervalSince1970
    ) throws {
        guard hasAppleContactsLookupTable else { return }
        let index = ContactsLookupIndex(authState: authState, contacts: contacts)
        try transaction(operation: "replace_apple_contacts_lookup_index") {
            try execute("DELETE FROM apple_contacts_lookup_keys")
            if index.isAvailable {
                for key in index.phones {
                    try execute(
                        "INSERT OR IGNORE INTO apple_contacts_lookup_keys (kind, normalized_key) VALUES ('phone', ?)",
                        strings: [key]
                    )
                }
                for key in index.emails {
                    try execute(
                        "INSERT OR IGNORE INTO apple_contacts_lookup_keys (kind, normalized_key) VALUES ('email', ?)",
                        strings: [key]
                    )
                }
                for key in index.names {
                    try execute(
                        "INSERT OR IGNORE INTO apple_contacts_lookup_keys (kind, normalized_key) VALUES ('name', ?)",
                        strings: [key]
                    )
                }
                for key in index.handles {
                    try execute(
                        "INSERT OR IGNORE INTO apple_contacts_lookup_keys (kind, normalized_key) VALUES ('handle', ?)",
                        strings: [key]
                    )
                }
            }
            try setSyncStateValue(authState.rawValue, for: "apple_contacts_index_auth_state")
            try setSyncStateValue(String(time), for: "apple_contacts_index_updated_at")
        }
        try reloadCustomHideRulesCache()
    }

    /// Updates the device-local Contacts authorization state without fetching contacts.
    /// When `authState.isAccessible == false`, clears cached lookup keys so contact rules fail open immediately.
    func setAppleContactsLookupAuthState(
        _ authState: ContactsLookupAuthorizationState,
        at time: Double = Date().timeIntervalSince1970
    ) throws {
        guard hasAppleContactsLookupTable else { return }
        try transaction(operation: "set_apple_contacts_lookup_auth_state") {
            if !authState.isAccessible {
                try execute("DELETE FROM apple_contacts_lookup_keys")
            }
            try setSyncStateValue(authState.rawValue, for: "apple_contacts_index_auth_state")
            try setSyncStateValue(String(time), for: "apple_contacts_index_updated_at")
        }
        try reloadCustomHideRulesCache()
    }

    /// Returns the current status of the device-local Apple Contacts lookup index.
    func appleContactsLookupStatus() throws -> ContactsLookupStatus {
        guard hasAppleContactsLookupTable else { return ContactsLookupStatus() }
        let rawAuth = (try? syncStateValue(for: "apple_contacts_index_auth_state")) ?? nil
        let authState = rawAuth.flatMap(ContactsLookupAuthorizationState.init(rawValue:)) ?? .notDetermined
        let updatedAt = (try? syncStateValue(for: "apple_contacts_index_updated_at"))?.flatMap(Double.init)
        let keyCount = Int(try scalar("SELECT count(*) FROM apple_contacts_lookup_keys"))
        return ContactsLookupStatus(authState: authState, keyCount: keyCount, updatedAt: updatedAt)
    }

    /// Loads the current device-local `ContactsLookupIndex` from SQLite.
    func contactsLookupIndex() throws -> ContactsLookupIndex {
        guard hasAppleContactsLookupTable else { return .unavailable }
        let rawAuth = (try? syncStateValue(for: "apple_contacts_index_auth_state")) ?? nil
        let authState = rawAuth.flatMap(ContactsLookupAuthorizationState.init(rawValue:)) ?? .notDetermined
        guard authState.isAccessible else {
            return ContactsLookupIndex(authState: authState)
        }
        var phones = Set<String>()
        var emails = Set<String>()
        var names = Set<String>()
        var handles = Set<String>()
        let rows = try readRows("SELECT kind, normalized_key FROM apple_contacts_lookup_keys") { row in
            (kind: columnString(row, 0), key: columnString(row, 1))
        }
        for row in rows {
            switch row.kind {
            case "phone": phones.insert(row.key)
            case "email": emails.insert(row.key)
            case "name": names.insert(row.key)
            case "handle": handles.insert(row.key)
            default: break
            }
        }
        return ContactsLookupIndex(
            authState: authState,
            phones: phones,
            emails: emails,
            names: names,
            handles: handles
        )
    }

    internal static func encodeCustomRuleApps(_ apps: [String]) -> String {
        let normalized = CustomHideRule.normalizeApps(apps)
        guard let data = try? JSONEncoder().encode(normalized),
              let json = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return json
    }

    internal static func decodeCustomRuleApps(_ json: String) -> [String] {
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return CustomHideRule.normalizeApps(decoded)
    }

    internal static func encodeCustomRuleConditions(_ conditions: [CustomHideRuleCondition]) -> String {
        guard !conditions.isEmpty,
              let data = try? JSONEncoder().encode(conditions),
              let text = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return text
    }

    internal static func decodeCustomRuleConditions(_ json: String) -> [CustomHideRuleCondition] {
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([CustomHideRuleCondition].self, from: data) else {
            return []
        }
        return decoded
    }

    func people(in workspace: String? = nil) throws -> [PersonRecord] {
        let membership = workspace == nil ? "" : """
            WHERE EXISTS (SELECT 1 FROM person_workspaces pw WHERE pw.person_id = people.id AND pw.workspace_id = ?)
            """
        if hasPeopleSourceColumns {
            return try readRows("""
                SELECT id, display_name, source, source_origin
                FROM people \(membership)
                ORDER BY display_name COLLATE NOCASE, id
                """, strings: workspace.map { [$0] } ?? []) { row in
                    PersonRecord(
                        id: columnString(row, 0),
                        name: columnString(row, 1),
                        source: PersonSource(rawValue: columnString(row, 2)) ?? .manual,
                        sourceOrigin: columnString(row, 3)
                    )
                }
        }
        return try readRows("""
            SELECT id, display_name
            FROM people \(membership)
            ORDER BY display_name COLLATE NOCASE, id
            """, strings: workspace.map { [$0] } ?? []) { row in
                PersonRecord(id: columnString(row, 0), name: columnString(row, 1))
            }
    }

    func workspaces() throws -> [WorkspaceRecord] {
        try readRows("SELECT id, name FROM workspaces ORDER BY name COLLATE NOCASE, id") { row in
            WorkspaceRecord(id: columnString(row, 0), name: columnString(row, 1))
        }
    }

    @discardableResult
    func createWorkspace(name: String) throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.utf8.contains(0), name.caseInsensitiveCompare("All People") != .orderedSame,
              name.caseInsensitiveCompare("Unassigned") != .orderedSame else {
            throw StoreError(description: "Choose a workspace name other than All People or Unassigned.")
        }
        let id = UUID().uuidString
        let now = Date().timeIntervalSince1970
        try execute("""
            INSERT INTO workspaces (id, name, updated_at) VALUES (?, ?, ?) ON CONFLICT(name) DO NOTHING
            """, strings: [id, name], numbers: [now])
        guard sqlite3_changes(database) == 1 else { throw StoreError(description: "A workspace already uses that name.") }
        return id
    }

    func workspaceIDs(for person: String) throws -> Set<String> {
        Set(try readRows("SELECT workspace_id FROM person_workspaces WHERE person_id = ?",
                         strings: [person]) { columnString($0, 0) })
    }

    func setWorkspaceMembership(person: String, workspace: String, isMember: Bool) throws {
        let now = Date().timeIntervalSince1970
        if isMember {
            try execute("""
                INSERT INTO person_workspaces (person_id, workspace_id, updated_at) VALUES (?, ?, ?)
                ON CONFLICT(person_id, workspace_id) DO UPDATE SET updated_at = max(updated_at, excluded.updated_at)
                """, strings: [person, workspace], numbers: [now])
        } else {
            try execute("DELETE FROM person_workspaces WHERE person_id = ? AND workspace_id = ?",
                        strings: [person, workspace])
            try recordSyncTombstone(entityType: "person_workspace", entityID: "\(person)\u{001F}\(workspace)", at: now)
        }
    }

    func identities(for person: String) throws -> [PersonIdentity] {
        try readRows("SELECT id, platform, identifier FROM identities WHERE person_id = ? ORDER BY platform, identifier",
                     strings: [person]) { row in
            PersonIdentity(id: columnString(row, 0), platform: columnString(row, 1), identifier: columnString(row, 2))
        }
    }

    func allIdentitiesByPerson() throws -> [String: [PersonIdentity]] {
        let rows = try readRows("""
            SELECT person_id, id, platform, identifier
            FROM identities
            WHERE person_id IS NOT NULL
            ORDER BY platform, identifier
            """) { row in
            (
                personID: columnString(row, 0),
                identity: PersonIdentity(
                    id: columnString(row, 1),
                    platform: columnString(row, 2),
                    identifier: columnString(row, 3)
                )
            )
        }
        var grouped: [String: [PersonIdentity]] = [:]
        for item in rows {
            grouped[item.personID, default: []].append(item.identity)
        }
        return grouped
    }

    /// Returns frequent unlinked notification senders for People onboarding/empty states.
    /// Strictly read-only: deduplicates banner revisions and excludes titles matching existing people or handles.
    func frequentUnlinkedSenders(limit: Int = 8) throws -> [FrequentUnlinkedSender] {
        guard limit > 0 else { return [] }
        return try readRows("""
            WITH unlinked AS (
                SELECT
                    o.id,
                    o.source_id,
                    o.source_event_id,
                    o.captured_at,
                    trim(o.title) AS clean_title,
                    CASE
                        WHEN trim(coalesce(o.app_label, '')) = 'Twitter' THEN 'X'
                        WHEN trim(coalesce(o.app_label, '')) = '' THEN 'Unknown app'
                        ELSE trim(o.app_label)
                    END AS normalized_app
                FROM observations o
                WHERE trim(o.title) != ''
                  AND NOT EXISTS (
                      SELECT 1 FROM person_observations po WHERE po.observation_id = o.id
                  )
                  AND NOT EXISTS (
                      SELECT 1 FROM people p WHERE lower(trim(p.display_name)) = lower(trim(o.title))
                  )
                  AND NOT EXISTS (
                      SELECT 1 FROM identities i WHERE lower(trim(i.identifier)) = lower(trim(o.title))
                  )
            )
            SELECT
                min(clean_title) AS display_title,
                normalized_app,
                count(DISTINCT source_id || char(31) || source_event_id) AS alert_count,
                max(captured_at) AS last_captured_at,
                max(id) AS sample_observation_id
            FROM unlinked
            GROUP BY normalized_app, lower(clean_title)
            ORDER BY alert_count DESC, last_captured_at DESC, display_title COLLATE NOCASE ASC
            LIMIT \(limit)
            """) { row in
            FrequentUnlinkedSender(
                title: columnString(row, 0),
                app: columnString(row, 1),
                alertCount: Int(sqlite3_column_int64(row, 2)),
                lastCapturedAt: sqlite3_column_double(row, 3),
                sampleObservationID: sqlite3_column_int64(row, 4)
            )
        }
    }

    func createPerson(
        name: String,
        linking observation: Int64? = nil,
        workspace: String? = nil,
        workspaces: Set<String> = [],
        identity: (platform: String, identifier: String)? = nil,
        rememberMatch: Bool = false,
        matchRule: (app: String, title: String, matchMode: PersonMatchMode)? = nil
    ) throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.utf8.contains(0) else {
            throw StoreError(description: "Enter a name for this person.")
        }
        let id = UUID().uuidString
        let now = Date().timeIntervalSince1970
        var membershipIDs = workspaces
        if let workspace { membershipIDs.insert(workspace) }
        try transaction {
            try execute("INSERT INTO people (id, display_name, updated_at) VALUES (?, ?, ?)",
                        strings: [id, name], numbers: [now])
            if let observation { try linkInTransaction(observation, to: id) }
            for workspaceID in membershipIDs.sorted() {
                try setWorkspaceMembership(person: id, workspace: workspaceID, isMember: true)
            }
            if let identity {
                let trimmedIdentifier = identity.identifier.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedIdentifier.isEmpty {
                    try addIdentityInTransaction(person: id, platform: identity.platform, identifier: trimmedIdentifier)
                }
            }
            if let matchRule {
                try addPersonMatchRuleInTransaction(
                    person: id,
                    app: matchRule.app,
                    title: matchRule.title,
                    matchMode: matchRule.matchMode,
                    includeExisting: true
                )
            } else if rememberMatch, let observation {
                let preview = try previewPersonMatch(for: observation)
                try confirmPersonMatchInTransaction(preview, includeExisting: true)
            }
        }
        return id
    }

    func renamePerson(_ person: String, to newName: String) throws {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.utf8.contains(0) else {
            throw StoreError(description: "Enter a name for this person.")
        }
        let now = Date().timeIntervalSince1970
        try execute("UPDATE people SET updated_at = max(updated_at, ?), display_name = ? WHERE id = ?",
                    numbersFirst: [now], strings: [trimmed, person])
        guard sqlite3_changes(database) == 1 else {
            throw StoreError(description: "That person no longer exists.")
        }
    }

    func deletePerson(_ person: String) throws {
        try transaction {
            let now = Date().timeIntervalSince1970
            try execute("DELETE FROM person_observations WHERE person_id = ?", strings: [person])
            try execute("DELETE FROM person_match_rules WHERE person_id = ?", strings: [person])
            try execute("DELETE FROM identities WHERE person_id = ?", strings: [person])
            try execute("DELETE FROM person_workspaces WHERE person_id = ?", strings: [person])
            try execute("DELETE FROM person_notes WHERE person_id = ?", strings: [person])
            try execute("DELETE FROM person_templates WHERE person_id = ?", strings: [person])
            try execute("DELETE FROM apple_contact_links WHERE person_id = ?", strings: [person])
            try execute("DELETE FROM people WHERE id = ?", strings: [person])
            guard sqlite3_changes(database) == 1 else {
                throw StoreError(description: "That person no longer exists.")
            }
            try recordSyncTombstone(entityType: "person", entityID: person, at: now)
        }
    }

    private func linkInTransaction(_ observation: Int64, to person: String?) throws {
        if let person {
            try execute("""
                INSERT INTO person_observations (observation_id, person_id, method) VALUES (?, ?, 'manual')
                ON CONFLICT(observation_id) DO UPDATE SET person_id = excluded.person_id, method = 'manual'
                """, strings: [String(observation), person])
        } else {
            try execute("DELETE FROM person_observations WHERE observation_id = ?", strings: [String(observation)])
            try execute("INSERT INTO person_match_exclusions VALUES (?) ON CONFLICT DO NOTHING",
                        strings: [String(observation)])
        }
        try? bumpExistingSyncWorkflowVersion(for: observation)
        for twinID in (try? crossDeviceTwinIDs(for: observation)) ?? [] {
            if let person {
                try? execute("""
                    INSERT INTO person_observations (observation_id, person_id, method) VALUES (?, ?, 'manual')
                    ON CONFLICT(observation_id) DO UPDATE SET person_id = excluded.person_id, method = 'manual'
                    """, strings: [String(twinID), person])
            } else {
                try? execute("DELETE FROM person_observations WHERE observation_id = ?", strings: [String(twinID)])
                try? execute("INSERT INTO person_match_exclusions VALUES (?) ON CONFLICT DO NOTHING",
                             strings: [String(twinID)])
            }
            try? bumpExistingSyncWorkflowVersion(for: twinID)
        }
    }

    func link(_ observation: Int64, to person: String?) throws {
        try transaction(operation: "link_person") {
            try linkInTransaction(observation, to: person)
        }
    }

    func previewPersonMatch(for observation: Int64) throws -> PersonMatchPreview {
        let source = try readRows("""
            SELECT \(Self.appCategory), o.title, p.id, p.display_name
            FROM observations o JOIN person_observations l ON l.observation_id = o.id
            JOIN people p ON p.id = l.person_id WHERE o.id = ?
            """, strings: [String(observation)]) { row in
                (columnString(row, 0), columnString(row, 1), columnString(row, 2), columnString(row, 3))
            }
        guard let (app, title, person, name) = source.first, app != "Unknown app",
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw StoreError(description: "Link the alert to a person first. A rule needs an app and a title.")
        }
        if try scalar("SELECT count(*) FROM person_match_rules WHERE app = ? AND match_mode = 'exact' AND title = ?", strings: [app, title]) > 0 {
            throw StoreError(description: "A rule already uses this app and title. Remove the existing rule before creating another.")
        }
        let conflicts = try scalar("""
            SELECT count(*) FROM observations o
            JOIN person_observations l ON l.observation_id = o.id
            WHERE \(Self.appCategory) = ? AND o.title = ? AND l.person_id <> ?
            """, strings: [app, title, person])
        guard conflicts == 0 else {
            throw StoreError(description: "This app and title are linked to more than one person. Keep linking these alerts individually.")
        }
        let count = try scalar("""
            SELECT count(*) FROM observations o
            WHERE notifdex_person_rule_match(\(Self.appCategory), o.title, ?, ?, 'exact') = 1
              AND NOT EXISTS (SELECT 1 FROM person_observations l WHERE l.observation_id = o.id)
              AND NOT EXISTS (SELECT 1 FROM person_match_exclusions e WHERE e.observation_id = o.id)
            """, strings: [app, title])
        return PersonMatchPreview(observationID: observation, app: app, title: title, personID: person,
                                  personName: name, existingCount: count)
    }

    private func confirmPersonMatchInTransaction(_ preview: PersonMatchPreview, includeExisting: Bool) throws {
        let current = try previewPersonMatch(for: preview.observationID)
        guard current.app == preview.app, current.title == preview.title,
              current.personID == preview.personID else {
            throw StoreError(description: "The alert link changed. Review the match again.")
        }
        let cutoff = includeExisting ? 0 : try scalar("SELECT coalesce(max(id), 0) FROM observations")
        let now = Date().timeIntervalSince1970
        try execute("""
            INSERT INTO person_match_rules (id, app, title, match_mode, person_id, after_observation_id, updated_at)
            VALUES (?, ?, ?, 'exact', ?, ?, ?)
            """, strings: [UUID().uuidString, current.app, current.title, current.personID, String(cutoff)],
                 numbers: [now])
    }

    func confirmPersonMatch(
        _ preview: PersonMatchPreview,
        includeExisting: Bool,
        alsoSaveHandle: Bool = false
    ) throws {
        try transaction {
            try confirmPersonMatchInTransaction(preview, includeExisting: includeExisting)
            if alsoSaveHandle {
                let platform = ContactSuggestions.defaultPlatform(for: preview.app)
                try addIdentityInTransaction(
                    person: preview.personID,
                    platform: platform,
                    identifier: preview.title
                )
            }
        }
    }

    private static func normalizedRuleApp(_ raw: String) -> String {
        let trimSet = CharacterSet.whitespacesAndNewlines.union(Observation.appLabelDirectionMarks)
        let trimmed = raw.trimmingCharacters(in: trimSet)
        if trimmed.caseInsensitiveCompare("Twitter") == .orderedSame { return "X" }
        return trimmed
    }

    func countUnlinkedAlertsMatchingRule(
        app: String,
        title: String,
        matchMode: PersonMatchMode = .exact
    ) throws -> Int {
        let normalizedApp = Self.normalizedRuleApp(app)
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedApp.isEmpty, normalizedApp != "Unknown app",
              !trimmedTitle.isEmpty,
              trimmedTitle.count >= matchMode.minimumLength else {
            return 0
        }
        return try scalar("""
            SELECT count(*) FROM observations o
            WHERE notifdex_person_rule_match(\(Self.appCategory), o.title, ?, ?, ?) = 1
              AND NOT EXISTS (SELECT 1 FROM person_observations l WHERE l.observation_id = o.id)
              AND NOT EXISTS (SELECT 1 FROM person_match_exclusions e WHERE e.observation_id = o.id)
            """, strings: [normalizedApp, trimmedTitle, matchMode.rawValue])
    }

    private func addPersonMatchRuleInTransaction(
        person: String,
        app: String,
        title: String,
        matchMode: PersonMatchMode = .exact,
        includeExisting: Bool
    ) throws {
        let normalizedApp = Self.normalizedRuleApp(app)
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedApp.isEmpty, normalizedApp != "Unknown app",
              !normalizedApp.utf8.contains(0),
              !trimmedTitle.isEmpty, !trimmedTitle.utf8.contains(0) else {
            throw StoreError(description: "A matching rule needs an app and a title.")
        }
        if trimmedTitle.count < matchMode.minimumLength {
            throw StoreError(
                description: "\(matchMode.displayName) rules need at least \(matchMode.minimumLength) characters."
            )
        }
        guard try scalar("SELECT count(*) FROM people WHERE id = ?", strings: [person]) == 1 else {
            throw StoreError(description: "That person no longer exists.")
        }
        let existingOwners = try readRows(
            "SELECT person_id FROM person_match_rules WHERE app = ? AND match_mode = ? AND title = ?",
            strings: [normalizedApp, matchMode.rawValue, trimmedTitle]
        ) { columnString($0, 0) }
        if let owner = existingOwners.first {
            if owner == person {
                throw StoreError(description: "A matching rule for this app and title already exists.")
            }
            throw StoreError(description: "A rule already uses this app and title. Remove the existing rule before creating another.")
        }
        let conflicts = try scalar("""
            SELECT count(*) FROM observations o
            JOIN person_observations l ON l.observation_id = o.id
            WHERE notifdex_person_rule_match(\(Self.appCategory), o.title, ?, ?, ?) = 1
              AND l.person_id <> ?
            """, strings: [normalizedApp, trimmedTitle, matchMode.rawValue, person])
        guard conflicts == 0 else {
            throw StoreError(description: "This app and title are linked to more than one person. Keep linking these alerts individually.")
        }
        let cutoff = includeExisting ? 0 : try scalar("SELECT coalesce(max(id), 0) FROM observations")
        let now = Date().timeIntervalSince1970
        try execute("""
            INSERT INTO person_match_rules (id, app, title, match_mode, person_id, after_observation_id, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """, strings: [UUID().uuidString, normalizedApp, trimmedTitle, matchMode.rawValue, person, String(cutoff)],
                 numbers: [now])
    }

    func addPersonMatchRule(
        person: String,
        app: String,
        title: String,
        matchMode: PersonMatchMode = .exact,
        includeExisting: Bool = false
    ) throws {
        try transaction {
            try addPersonMatchRuleInTransaction(
                person: person,
                app: app,
                title: title,
                matchMode: matchMode,
                includeExisting: includeExisting
            )
        }
    }

    func personMatchRules(for person: String) throws -> [PersonMatchRule] {
        if hasMatchModeColumn {
            return try readRows("""
                SELECT m.id, m.app, m.title, m.match_mode, \(Self.matchConflictSQL(ruleAlias: "m", hasMatchMode: true))
                FROM person_match_rules m WHERE m.person_id = ? ORDER BY m.app, m.match_mode, m.title
                """, strings: [person]) { row in
                let mode = PersonMatchMode(rawValue: columnString(row, 3)) ?? .exact
                return PersonMatchRule(
                    id: columnString(row, 0),
                    app: columnString(row, 1),
                    title: columnString(row, 2),
                    matchMode: mode,
                    hasConflict: sqlite3_column_int(row, 4) != 0
                )
            }
        }
        return try readRows("""
            SELECT m.id, m.app, m.title, \(Self.matchConflictSQL(ruleAlias: "m", hasMatchMode: false))
            FROM person_match_rules m WHERE m.person_id = ? ORDER BY m.app, m.title
            """, strings: [person]) { row in
            PersonMatchRule(
                id: columnString(row, 0),
                app: columnString(row, 1),
                title: columnString(row, 2),
                matchMode: .exact,
                hasConflict: sqlite3_column_int(row, 3) != 0
            )
        }
    }

    func removePersonMatchRule(_ id: String) throws {
        try transaction {
            try execute("DELETE FROM person_match_rules WHERE id = ?", strings: [id])
            try recordSyncTombstone(entityType: "person_match_rule", entityID: id)
        }
    }

    private static func normalizedIdentityKey(platform: String, identifier: String) -> String {
        var key = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        if platform == "X", key.hasPrefix("@") {
            key.removeFirst()
            key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return key.lowercased()
    }

    private func addIdentityInTransaction(person: String, platform: String, identifier: String) throws {
        let platform = platform.trimmingCharacters(in: .whitespacesAndNewlines)
        let identifier = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedKey = Self.normalizedIdentityKey(platform: platform, identifier: identifier)
        guard !platform.isEmpty, !identifier.isEmpty, !normalizedKey.isEmpty else {
            throw StoreError(description: "Enter an app and a handle or address.")
        }
        let existing = try readRows(
            "SELECT person_id, identifier FROM identities WHERE platform = ?",
            strings: [platform]
        ) { (personID: columnString($0, 0), identifier: columnString($0, 1)) }
        if let match = existing.first(where: {
            Self.normalizedIdentityKey(platform: platform, identifier: $0.identifier) == normalizedKey
        }) {
            guard match.personID == person else {
                throw StoreError(description: "This identity is already linked to another person.")
            }
            return
        }
        let now = Date().timeIntervalSince1970
        try execute("INSERT INTO identities (id, person_id, platform, identifier, updated_at) VALUES (?, ?, ?, ?, ?)",
                    strings: [UUID().uuidString, person, platform, identifier], numbers: [now])
    }

    func addIdentity(
        person: String,
        platform: String,
        identifier: String,
        createMatchRule: Bool = false,
        matchMode: PersonMatchMode = .exact,
        includeExisting: Bool = false
    ) throws {
        try transaction {
            try addIdentityInTransaction(person: person, platform: platform, identifier: identifier)
            if createMatchRule {
                try addPersonMatchRuleInTransaction(
                    person: person,
                    app: platform,
                    title: identifier,
                    matchMode: matchMode,
                    includeExisting: includeExisting
                )
            }
        }
    }

    func removeIdentity(_ identity: String, person: String) throws {
        try transaction {
            try execute("DELETE FROM identities WHERE id = ? AND person_id = ?", strings: [identity, person])
            if sqlite3_changes(database) > 0 {
                try recordSyncTombstone(entityType: "identity", entityID: identity)
            }
        }
    }

    func setSaved(_ observation: Int64, saved: Bool) throws {
        try transaction(operation: "set_saved") {
            let sql = """
                INSERT INTO observation_work (observation_id, saved) VALUES (?, ?)
                ON CONFLICT(observation_id) DO UPDATE SET saved = excluded.saved
                """
            try execute(sql, strings: [String(observation)], numbers: [saved ? 1 : 0])
            try? bumpExistingSyncWorkflowVersion(for: observation)
            for twinID in (try? crossDeviceTwinIDs(for: observation)) ?? [] {
                try? execute(sql, strings: [String(twinID)], numbers: [saved ? 1 : 0])
                try? bumpExistingSyncWorkflowVersion(for: twinID)
            }
        }
    }

    func setSaved(_ observations: [Int64], saved: Bool) throws {
        guard !observations.isEmpty else { return }
        try transaction(operation: "bulk_set_saved") {
            for observation in observations {
                try setSaved(observation, saved: saved)
            }
        }
    }

    func schedule(_ observation: Int64, dueAt: Double) throws {
        guard dueAt.isFinite else { throw StoreError(description: "Choose a valid due date.") }
        try transaction(operation: "schedule_followup") {
            let sql = """
                INSERT INTO observation_work (observation_id, due_at) VALUES (?, ?)
                ON CONFLICT(observation_id) DO UPDATE SET due_at = excluded.due_at, done = 0
                """
            try execute(sql, strings: [String(observation)], numbers: [dueAt])
            try? bumpExistingSyncWorkflowVersion(for: observation)
            for twinID in (try? crossDeviceTwinIDs(for: observation)) ?? [] {
                try? execute(sql, strings: [String(twinID)], numbers: [dueAt])
                try? bumpExistingSyncWorkflowVersion(for: twinID)
            }
        }
    }

    func schedule(_ observations: [Int64], dueAt: Double) throws {
        guard !observations.isEmpty else { return }
        guard dueAt.isFinite else { throw StoreError(description: "Choose a valid due date.") }
        try transaction(operation: "bulk_schedule_followup") {
            for observation in observations {
                try schedule(observation, dueAt: dueAt)
            }
        }
    }

    func complete(_ observation: Int64) throws {
        try transaction(operation: "complete_followup") {
            try execute("UPDATE observation_work SET done = 1 WHERE observation_id = ? AND due_at IS NOT NULL",
                        strings: [String(observation)])
            guard sqlite3_changes(database) == 1 else { throw StoreError(description: "This alert has no scheduled follow-up.") }
            try? bumpExistingSyncWorkflowVersion(for: observation)
            for twinID in (try? crossDeviceTwinIDs(for: observation)) ?? [] {
                try? execute("UPDATE observation_work SET done = 1 WHERE observation_id = ? AND due_at IS NOT NULL",
                             strings: [String(twinID)])
                try? bumpExistingSyncWorkflowVersion(for: twinID)
            }
        }
    }

    func complete(_ observations: [Int64]) throws {
        guard !observations.isEmpty else { return }
        try transaction(operation: "bulk_complete_followup") {
            for observation in observations {
                try complete(observation)
            }
        }
    }

    internal func readRows<T>(_ sql: String, strings: [String?] = [], numbers: [Double] = [],
                             map: (OpaquePointer) -> T) throws -> [T] {
        try withConnectionLock {
            let statement = try prepare(sql, strings: strings, numbers: numbers)
            defer { sqlite3_finalize(statement) }
            var rows: [T] = []
            var status = sqlite3_step(statement)
            while status == SQLITE_ROW {
                rows.append(map(statement))
                status = sqlite3_step(statement)
            }
            guard status == SQLITE_DONE else { throw failure() }
            return rows
        }
    }
}

public extension CaptureStore {
    @discardableResult
    func installTemplate(_ definition: RelationshipTemplate) throws -> RelationshipTemplate {
        try transaction {
            if let existing = try installedTemplate(matching: definition) { return existing }
            try execute("""
                INSERT INTO relationship_templates (template_id, version, definition) VALUES (?, ?, ?)
                """, strings: [definition.id, String(definition.version), try definition.encodedDefinition()])
            return definition
        }
    }

    func templateAssignment(for person: String) throws -> RelationshipTemplateAssignment? {
        let rows = try readRows("""
            SELECT t.definition, p.stage_id, m.milestone_id, m.completed
            FROM person_templates p
            JOIN relationship_templates t USING (template_id, version)
            LEFT JOIN person_template_milestones m USING (person_id)
            WHERE p.person_id = ?
            """, strings: [person]) { row in
                (definition: columnString(row, 0), stage: columnString(row, 1),
                 milestone: columnString(row, 2), completed: sqlite3_column_int(row, 3) == 1)
            }
        guard let first = rows.first else { return nil }
        return RelationshipTemplateAssignment(
            definition: try RelationshipTemplate.decode(Data(first.definition.utf8)),
            stageID: first.stage,
            completedMilestones: Set(rows.filter { $0.completed }.map { $0.milestone })
        )
    }

    @discardableResult
    func applyTemplate(_ definition: RelationshipTemplate, to person: String) throws -> RelationshipTemplateAssignment {
        try transaction {
            if let existing = try templateAssignment(for: person) {
                guard existing.definition.id == definition.id, existing.definition.version == definition.version else {
                    throw RelationshipTemplateError.assignmentConflict
                }
                guard existing.definition == definition else { throw RelationshipTemplateError.versionConflict }
                return existing
            }
            guard let installed = try installedTemplate(matching: definition) else {
                throw RelationshipTemplateError.versionNotInstalled
            }
            let initialStage = installed.stages[0].id
            let now = Date().timeIntervalSince1970
            try execute("""
                INSERT INTO person_templates (person_id, template_id, version, stage_id, updated_at) VALUES (?, ?, ?, ?, ?)
                """, strings: [person, installed.id, String(installed.version), initialStage], numbers: [now])
            for milestone in installed.milestones {
                try execute("""
                    INSERT INTO person_template_milestones (person_id, milestone_id, completed) VALUES (?, ?, 0)
                    """, strings: [person, milestone.id])
            }
            return RelationshipTemplateAssignment(definition: installed, stageID: initialStage, completedMilestones: [])
        }
    }

    func removeTemplate(_ definition: RelationshipTemplate, from person: String) throws {
        // The existing foreign key cascades the delete to this assignment's milestones.
        try transaction {
            try execute("""
                DELETE FROM person_templates WHERE person_id = ? AND template_id = ? AND version = ?
                """, strings: [person, definition.id, String(definition.version)])
            if sqlite3_changes(database) > 0 {
                try recordSyncTombstone(entityType: "person_template", entityID: person)
            }
        }
    }

    func setTemplateStage(_ stageID: String, for person: String) throws {
        try transaction {
            guard let assignment = try templateAssignment(for: person) else {
                throw RelationshipTemplateError.noAssignment
            }
            guard assignment.definition.stages.contains(where: { $0.id == stageID }) else {
                throw RelationshipTemplateError.unknownStage
            }
            let now = Date().timeIntervalSince1970
            try execute("UPDATE person_templates SET updated_at = max(updated_at, ?), stage_id = ? WHERE person_id = ?",
                        numbersFirst: [now], strings: [stageID, person])
        }
    }

    func setTemplateMilestone(_ milestoneID: String, completed: Bool, for person: String) throws {
        try transaction {
            guard let assignment = try templateAssignment(for: person) else {
                throw RelationshipTemplateError.noAssignment
            }
            guard assignment.definition.milestones.contains(where: { $0.id == milestoneID }) else {
                throw RelationshipTemplateError.unknownMilestone
            }
            let now = Date().timeIntervalSince1970
            try execute("""
                UPDATE person_template_milestones SET completed = ? WHERE person_id = ? AND milestone_id = ?
                """, numbersFirst: [completed ? 1 : 0], strings: [person, milestoneID])
            try execute("UPDATE person_templates SET updated_at = max(updated_at, ?) WHERE person_id = ?",
                        numbersFirst: [now], strings: [person])
        }
    }

    private func installedTemplate(matching definition: RelationshipTemplate) throws -> RelationshipTemplate? {
        let stored = try readRows("""
            SELECT definition FROM relationship_templates WHERE template_id = ? AND version = ?
            """, strings: [definition.id, String(definition.version)]) { columnString($0, 0) }
        guard let json = stored.first else { return nil }
        let existing = try RelationshipTemplate.decode(Data(json.utf8))
        guard existing == definition else { throw RelationshipTemplateError.versionConflict }
        return existing
    }
}

private final class CustomHideRuleCache: @unchecked Sendable {
    private let lock = NSLock()
    private var compiledRules: [CompiledCustomHideRule] = []
    private var contactsIndex: ContactsLookupIndex = .unavailable

    func update(_ rules: [CompiledCustomHideRule], contactsIndex: ContactsLookupIndex = .unavailable) {
        lock.lock()
        compiledRules = rules
        self.contactsIndex = contactsIndex
        lock.unlock()
    }

    func matches(app: String, title: String, subtitle: String, body: String) -> Bool {
        lock.lock()
        let snapshot = compiledRules
        let index = contactsIndex
        lock.unlock()
        guard !snapshot.isEmpty else { return false }
        for rule in snapshot {
            if rule.matches(app: app, title: title, subtitle: subtitle, body: body, contactsIndex: index) {
                return true
            }
        }
        return false
    }
}

private func sqliteCustomHideRuleMatch(
    _ context: OpaquePointer?,
    _ argc: Int32,
    _ argv: UnsafeMutablePointer<OpaquePointer?>?
) {
    guard let context, argc == 4, let argv,
          let userData = sqlite3_user_data(context) else {
        if let context { sqlite3_result_int(context, 0) }
        return
    }
    let cache = Unmanaged<CustomHideRuleCache>.fromOpaque(userData).takeUnretainedValue()
    let app = argv[0].flatMap { sqlite3_value_text($0) }.map { String(cString: $0) } ?? ""
    let title = argv[1].flatMap { sqlite3_value_text($0) }.map { String(cString: $0) } ?? ""
    let subtitle = argv[2].flatMap { sqlite3_value_text($0) }.map { String(cString: $0) } ?? ""
    let body = argv[3].flatMap { sqlite3_value_text($0) }.map { String(cString: $0) } ?? ""
    let matched = cache.matches(app: app, title: title, subtitle: subtitle, body: body)
    sqlite3_result_int(context, matched ? 1 : 0)
}

private func sqliteCustomHideRuleCacheDestroy(_ userData: UnsafeMutableRawPointer?) {
    guard let userData else { return }
    Unmanaged<CustomHideRuleCache>.fromOpaque(userData).release()
}

private func sqlitePersonRuleMatch(
    _ context: OpaquePointer?,
    _ argc: Int32,
    _ argv: UnsafeMutablePointer<OpaquePointer?>?
) {
    guard let context, argc == 5, let argv else {
        if let context { sqlite3_result_int(context, 0) }
        return
    }
    let obsApp = argv[0].flatMap { sqlite3_value_text($0) }.map { String(cString: $0) } ?? ""
    let obsTitle = argv[1].flatMap { sqlite3_value_text($0) }.map { String(cString: $0) } ?? ""
    let ruleApp = argv[2].flatMap { sqlite3_value_text($0) }.map { String(cString: $0) } ?? ""
    let ruleTitle = argv[3].flatMap { sqlite3_value_text($0) }.map { String(cString: $0) } ?? ""
    let modeRaw = argv[4].flatMap { sqlite3_value_text($0) }.map { String(cString: $0) } ?? "exact"
    let mode = PersonMatchMode(rawValue: modeRaw) ?? .exact
    let matched = SyncLogicalKey.matchesPersonMatchRule(
        obsApp: obsApp,
        obsTitle: obsTitle,
        ruleApp: ruleApp,
        ruleTitle: ruleTitle,
        matchMode: mode
    )
    sqlite3_result_int(context, matched ? 1 : 0)
}

internal final class PersonMatchRuleCache {
    struct CompiledRule {
        let id: String
        let personID: String
        let afterObservationID: Int64
        let matchMode: PersonMatchMode
        let cleanTitleLower: String
        let canonicalExactKey: String
    }

    struct AppBucket {
        var exactByKey: [String: [CompiledRule]] = [:]
        var substringRules: [CompiledRule] = []
    }

    private let lock = NSLock()
    private var bucketsByApp: [String: AppBucket] = [:]

    func update(_ buckets: [String: AppBucket]) {
        lock.withLock {
            bucketsByApp = buckets
        }
    }

    func resolveRuleID(observationID: Int64, obsApp: String, obsTitle: String) -> String? {
        let canonicalApp = SyncLogicalKey.canonicalAppName(obsApp)
        guard !canonicalApp.isEmpty else { return nil }
        let bucket: AppBucket? = lock.withLock { bucketsByApp[canonicalApp] }
        guard let bucket else { return nil }

        let cleanObs = SyncLogicalKey.cleanMatchTitle(obsTitle)
        guard !cleanObs.isEmpty else { return nil }

        if !bucket.exactByKey.isEmpty {
            let exactKey = SyncLogicalKey.canonicalTitle(cleanObs).lowercased()
            if let candidates = bucket.exactByKey[exactKey] {
                var winnerID: String?
                var winnerPerson: String?
                for rule in candidates where observationID > rule.afterObservationID {
                    if let existingPerson = winnerPerson {
                        if existingPerson != rule.personID {
                            return nil
                        }
                    } else {
                        winnerPerson = rule.personID
                        winnerID = rule.id
                    }
                }
                if let winnerID {
                    return winnerID
                }
            }
        }

        guard !bucket.substringRules.isEmpty else { return nil }
        let obsLower = cleanObs.lowercased()
        var winnerID: String?
        var winnerPerson: String?
        for rule in bucket.substringRules where observationID > rule.afterObservationID {
            let matched: Bool
            switch rule.matchMode {
            case .exact:
                matched = false
            case .startsWith:
                matched = obsLower.hasPrefix(rule.cleanTitleLower)
            case .endsWith:
                matched = obsLower.hasSuffix(rule.cleanTitleLower)
            case .contains:
                matched = obsLower.contains(rule.cleanTitleLower)
            }
            guard matched else { continue }
            if let existingPerson = winnerPerson {
                if existingPerson != rule.personID {
                    return nil
                }
            } else {
                winnerPerson = rule.personID
                winnerID = rule.id
            }
        }
        return winnerID
    }
}

private func sqliteResolvePersonRule(
    _ context: OpaquePointer?,
    _ argc: Int32,
    _ argv: UnsafeMutablePointer<OpaquePointer?>?
) {
    guard let context, argc == 3, let argv,
          let userData = sqlite3_user_data(context) else {
        if let context { sqlite3_result_null(context) }
        return
    }
    let cache = Unmanaged<PersonMatchRuleCache>.fromOpaque(userData).takeUnretainedValue()
    let obsID = argv[0].map { sqlite3_value_int64($0) } ?? 0
    let obsApp = argv[1].flatMap { sqlite3_value_text($0) }.map { String(cString: $0) } ?? ""
    let obsTitle = argv[2].flatMap { sqlite3_value_text($0) }.map { String(cString: $0) } ?? ""
    if let ruleID = cache.resolveRuleID(observationID: obsID, obsApp: obsApp, obsTitle: obsTitle) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_result_text(context, ruleID, -1, transient)
    } else {
        sqlite3_result_null(context)
    }
}

private func sqlitePersonMatchRuleCacheDestroy(_ userData: UnsafeMutableRawPointer?) {
    guard let userData else { return }
    Unmanaged<PersonMatchRuleCache>.fromOpaque(userData).release()
}
