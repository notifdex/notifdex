import Foundation
import CSQLite

private final class ArchiveBundleAnchor {}

/// Idempotent schema migration runner for `archive.sqlite`.
/// Authoritative DDL lives in `Sources/NotifdexArchive/archive-schema.sql` (bundled as a SwiftPM resource)
/// with an identical embedded fallback so stripped app bundles never fail at runtime.
public enum ArchiveMigrations {
    public static let currentSchemaVersion: Int32 = 2

    /// Locates the bundled `archive-schema.sql` resource if present in the runtime bundle graph.
    public static func bundledSchemaURL() -> URL? {
        if let url = Bundle.main.url(forResource: "archive-schema", withExtension: "sql") {
            return url
        }

        let bundleName = "Notifdex_NotifdexArchive"
        let anchorBundle = Bundle(for: ArchiveBundleAnchor.self)
        let candidateRoots: [URL] = [
            Bundle.main.resourceURL,
            Bundle.main.bundleURL,
            anchorBundle.resourceURL,
            anchorBundle.bundleURL,
            anchorBundle.bundleURL.deletingLastPathComponent()
        ].compactMap { $0 }

        for root in candidateRoots {
            let resourceBundleURL = root.appendingPathComponent("\(bundleName).bundle")
            if let resourceBundle = Bundle(url: resourceBundleURL),
               let url = resourceBundle.url(forResource: "archive-schema", withExtension: "sql") {
                return url
            }
            let directURL = root.appendingPathComponent("archive-schema.sql")
            if FileManager.default.fileExists(atPath: directURL.path) {
                return directURL
            }
        }

        for bundle in Bundle.allBundles {
            if let url = bundle.url(forResource: "archive-schema", withExtension: "sql") {
                return url
            }
        }

        return nil
    }

    /// Loads the authoritative full schema SQL from the bundled `archive-schema.sql` resource,
    /// falling back to the embedded mirror when running inside a host bundle without SwiftPM resource bundles.
    public static func loadSchemaSQL() throws -> String {
        if let url = bundledSchemaURL(),
           let sql = try? String(contentsOf: url, encoding: .utf8),
           !sql.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return sql
        }
        return embeddedSchemaSQL
    }

    /// Runs all pending migrations idempotently inside a `BEGIN IMMEDIATE` transaction.
    /// - Version 0 (fresh DB): executes the full v2 schema and sets `PRAGMA user_version = 2`.
    /// - Version 1 (existing v1 DB): creates `writing_style_profiles`, `reply_outbox`, and indexes
    ///   in place without disturbing any v1 rows, then sets `PRAGMA user_version = 2`.
    /// - Version 2 (current): clean no-op.
    public static func migrate(database db: OpaquePointer) throws {
        let initialVersion = try ArchiveDatabase.scalarInt32(db, sql: "PRAGMA user_version", operation: "migrate_check_version")
        if initialVersion > currentSchemaVersion {
            throw ArchiveDatabaseError.unsupportedSchemaVersion(
                found: initialVersion,
                maxSupported: currentSchemaVersion
            )
        }
        if initialVersion == currentSchemaVersion {
            return
        }

        let schemaSQL = try loadSchemaSQL()
        try ArchiveDatabase.executeRaw(db, sql: "BEGIN IMMEDIATE", operation: "migrate_begin")
        do {
            let lockedVersion = try ArchiveDatabase.scalarInt32(db, sql: "PRAGMA user_version", operation: "migrate_locked_version")
            if lockedVersion > currentSchemaVersion {
                throw ArchiveDatabaseError.unsupportedSchemaVersion(
                    found: lockedVersion,
                    maxSupported: currentSchemaVersion
                )
            }
            if lockedVersion < 1 {
                let rc = sqlite3_exec(db, schemaSQL, nil, nil, nil)
                guard rc == SQLITE_OK else {
                    throw ArchiveDatabaseError.migrationFailed(
                        version: currentSchemaVersion,
                        sqliteCode: sqlite3_errcode(db),
                        extendedCode: sqlite3_extended_errcode(db)
                    )
                }
                let verRC = sqlite3_exec(db, "PRAGMA user_version = \(currentSchemaVersion)", nil, nil, nil)
                guard verRC == SQLITE_OK else {
                    throw ArchiveDatabaseError.migrationFailed(
                        version: currentSchemaVersion,
                        sqliteCode: sqlite3_errcode(db),
                        extendedCode: sqlite3_extended_errcode(db)
                    )
                }
            } else if lockedVersion == 1 {
                let rc = sqlite3_exec(db, embeddedSchemaV1ToV2MigrationSQL, nil, nil, nil)
                guard rc == SQLITE_OK else {
                    throw ArchiveDatabaseError.migrationFailed(
                        version: 2,
                        sqliteCode: sqlite3_errcode(db),
                        extendedCode: sqlite3_extended_errcode(db)
                    )
                }
                let verRC = sqlite3_exec(db, "PRAGMA user_version = 2", nil, nil, nil)
                guard verRC == SQLITE_OK else {
                    throw ArchiveDatabaseError.migrationFailed(
                        version: 2,
                        sqliteCode: sqlite3_errcode(db),
                        extendedCode: sqlite3_extended_errcode(db)
                    )
                }
            }
            try ArchiveDatabase.executeRaw(db, sql: "COMMIT", operation: "migrate_commit")
        } catch {
            _ = sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            throw error
        }
    }

    /// Incremental v1 -> v2 DDL executed when upgrading an existing v1 database in place.
    internal static let embeddedSchemaV1ToV2MigrationSQL: String = """
CREATE TABLE IF NOT EXISTS writing_style_profiles (
    scope_key TEXT PRIMARY KEY CHECK (length(scope_key) > 0),
    style_notes TEXT NOT NULL DEFAULT '',
    updated_at REAL NOT NULL
);

CREATE TABLE IF NOT EXISTS reply_outbox (
    client_idempotency_key TEXT PRIMARY KEY CHECK (length(client_idempotency_key) > 0),
    message_id TEXT NOT NULL UNIQUE REFERENCES archive_messages(message_id) ON DELETE CASCADE,
    conversation_id TEXT NOT NULL REFERENCES archive_conversations(conversation_id) ON DELETE CASCADE,
    account_id TEXT,
    provider_id TEXT NOT NULL CHECK (length(provider_id) > 0),
    retry_count INTEGER NOT NULL DEFAULT 0 CHECK (retry_count >= 0),
    last_error_code TEXT,
    created_at REAL NOT NULL,
    updated_at REAL NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_reply_outbox_conversation
    ON reply_outbox (conversation_id, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_reply_outbox_message
    ON reply_outbox (message_id);
"""

    /// Byte-for-byte mirror of `archive-schema.sql`, verified in `NotifdexArchiveTests`.
    internal static let embeddedSchemaSQL: String = """
-- Notifdex Archive Plane Schema (v2)
-- Local-only WAL SQLite database (archive.sqlite), completely independent of capture.sqlite and CloudKit.
-- Security invariant: NEVER store OAuth tokens, PATs, passwords, or credentials in this database.
-- connector_cursors.cursor_token stores opaque pagination/sync cursors ONLY.

CREATE TABLE IF NOT EXISTS connector_accounts (
    account_id TEXT PRIMARY KEY CHECK (length(account_id) > 0),
    provider_id TEXT NOT NULL CHECK (length(provider_id) > 0),
    account_handle TEXT NOT NULL CHECK (length(account_handle) > 0),
    enabled_capabilities TEXT NOT NULL DEFAULT '[]',
    last_sync_at REAL,
    last_error_code TEXT,
    UNIQUE (provider_id, account_handle)
);

CREATE INDEX IF NOT EXISTS idx_connector_accounts_provider
    ON connector_accounts (provider_id);

CREATE TABLE IF NOT EXISTS archive_conversations (
    conversation_id TEXT PRIMARY KEY CHECK (length(conversation_id) > 0),
    account_id TEXT NOT NULL REFERENCES connector_accounts(account_id) ON DELETE CASCADE,
    app_id TEXT NOT NULL CHECK (length(app_id) > 0),
    provider_thread_id TEXT NOT NULL CHECK (length(provider_thread_id) > 0),
    subject TEXT NOT NULL DEFAULT '',
    last_message_at REAL NOT NULL DEFAULT 0,
    is_group INTEGER NOT NULL DEFAULT 0 CHECK (is_group IN (0, 1)),
    UNIQUE (account_id, provider_thread_id)
);

CREATE INDEX IF NOT EXISTS idx_archive_conversations_account_last_msg
    ON archive_conversations (account_id, last_message_at DESC);

CREATE INDEX IF NOT EXISTS idx_archive_conversations_app_last_msg
    ON archive_conversations (app_id, last_message_at DESC);

CREATE TABLE IF NOT EXISTS archive_messages (
    message_id TEXT PRIMARY KEY CHECK (length(message_id) > 0),
    conversation_id TEXT NOT NULL REFERENCES archive_conversations(conversation_id) ON DELETE CASCADE,
    provider_message_id TEXT NOT NULL CHECK (length(provider_message_id) > 0),
    source_tier TEXT NOT NULL CHECK (source_tier IN ('official_api', 'local_bridge', 'notification_observed', 'user_export')),
    direction TEXT NOT NULL CHECK (direction IN ('inbound', 'outbound', 'outbound_handoff_unconfirmed')),
    sender_handle TEXT NOT NULL,
    body_plain TEXT NOT NULL,
    body_html_ref TEXT,
    sent_at REAL NOT NULL,
    send_state TEXT NOT NULL DEFAULT 'synced' CHECK (send_state IN ('synced', 'sending', 'failed')),
    UNIQUE (conversation_id, provider_message_id)
);

CREATE INDEX IF NOT EXISTS idx_archive_messages_conversation_sent
    ON archive_messages (conversation_id, sent_at DESC, message_id);

CREATE INDEX IF NOT EXISTS idx_archive_messages_sender_sent
    ON archive_messages (sender_handle, sent_at DESC);

CREATE TABLE IF NOT EXISTS archive_participants (
    conversation_id TEXT NOT NULL REFERENCES archive_conversations(conversation_id) ON DELETE CASCADE,
    normalized_handle TEXT NOT NULL CHECK (length(normalized_handle) > 0),
    display_name TEXT NOT NULL DEFAULT '',
    PRIMARY KEY (conversation_id, normalized_handle)
);

CREATE INDEX IF NOT EXISTS idx_archive_participants_handle
    ON archive_participants (normalized_handle, conversation_id);

CREATE TABLE IF NOT EXISTS connector_cursors (
    account_id TEXT NOT NULL REFERENCES connector_accounts(account_id) ON DELETE CASCADE,
    scope TEXT NOT NULL CHECK (length(scope) > 0),
    cursor_token TEXT NOT NULL,
    updated_at REAL NOT NULL,
    PRIMARY KEY (account_id, scope)
);

CREATE TABLE IF NOT EXISTS observation_archive_links (
    observation_id INTEGER NOT NULL,
    archive_message_id TEXT NOT NULL REFERENCES archive_messages(message_id) ON DELETE CASCADE,
    conversation_id TEXT NOT NULL REFERENCES archive_conversations(conversation_id) ON DELETE CASCADE,
    match_method TEXT NOT NULL CHECK (length(match_method) > 0),
    confidence REAL NOT NULL CHECK (confidence >= 0.0 AND confidence <= 1.0),
    PRIMARY KEY (observation_id, archive_message_id)
);

CREATE INDEX IF NOT EXISTS idx_observation_archive_links_obs
    ON observation_archive_links (observation_id, confidence DESC);

CREATE INDEX IF NOT EXISTS idx_observation_archive_links_conv
    ON observation_archive_links (conversation_id);

CREATE INDEX IF NOT EXISTS idx_observation_archive_links_msg
    ON observation_archive_links (archive_message_id);

CREATE TABLE IF NOT EXISTS writing_style_profiles (
    scope_key TEXT PRIMARY KEY CHECK (length(scope_key) > 0),
    style_notes TEXT NOT NULL DEFAULT '',
    updated_at REAL NOT NULL
);

CREATE TABLE IF NOT EXISTS reply_outbox (
    client_idempotency_key TEXT PRIMARY KEY CHECK (length(client_idempotency_key) > 0),
    message_id TEXT NOT NULL UNIQUE REFERENCES archive_messages(message_id) ON DELETE CASCADE,
    conversation_id TEXT NOT NULL REFERENCES archive_conversations(conversation_id) ON DELETE CASCADE,
    account_id TEXT,
    provider_id TEXT NOT NULL CHECK (length(provider_id) > 0),
    retry_count INTEGER NOT NULL DEFAULT 0 CHECK (retry_count >= 0),
    last_error_code TEXT,
    created_at REAL NOT NULL,
    updated_at REAL NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_reply_outbox_conversation
    ON reply_outbox (conversation_id, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_reply_outbox_message
    ON reply_outbox (message_id);
"""
}
