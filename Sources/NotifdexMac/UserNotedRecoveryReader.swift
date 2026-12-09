import Foundation
import NotifdexCore
#if os(macOS)
import SQLite3

/// Decoded payload extracted from a `usernoted` `record.data` binary plist blob.
public struct DecodedUserNotedPayload: Equatable, Sendable {
    public let title: String
    public let subtitle: String
    public let body: String
    public let identifier: String?
    public let bundleIdentifier: String?
    public let isRemoteIPhone: Bool

    public init(
        title: String,
        subtitle: String,
        body: String,
        identifier: String?,
        bundleIdentifier: String?,
        isRemoteIPhone: Bool = false
    ) {
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.identifier = identifier
        self.bundleIdentifier = bundleIdentifier
        self.isRemoteIPhone = isRemoteIPhone
    }
}

/// Strict read-only reader for macOS's `group.com.apple.usernoted/db2/db` SQLite store.
/// Enables silent, zero-UI recovery of retained notifications (including rolled-up stacks)
/// when the user opts into Full Disk Access. Never writes to or mutates the system database.
public enum UserNotedRecoveryReader {
    /// Core Data / CFAbsoluteTime epoch offset relative to Unix epoch (2001-01-01T00:00:00Z).
    public static let appleReferenceEpochOffset: Double = 978_307_200.0

    public static var defaultDatabaseURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Group Containers/group.com.apple.usernoted/db2/db")
    }

    /// Canonical mapping from known macOS & forwarded iPhone bundle IDs to Notifdex app labels.
    private static let knownBundleIDToLabels: [String: [String]] = [
        "com.apple.mobilesms": ["Messages"],
        "net.whatsapp.whatsapp": ["WhatsApp"],
        "net.whatsapp.whatsapp.mac": ["WhatsApp"],
        "desktop.whatsapp": ["WhatsApp"],
        "com.atebits.tweetie2": ["X", "Twitter"],
        "maccatalyst.com.atebits.tweetie2": ["X", "Twitter"],
        "com.twitter.twitter-mac": ["X", "Twitter"],
        "com.google.gmail": ["Gmail"],
        "com.tinyspeck.slackmacgap": ["Slack"],
        "com.tinyspeck.chatlyio": ["Slack"],
        "com.hnc.discord": ["Discord"],
        "com.hammerandchisel.discord": ["Discord"],
        "com.linkedin.linkedin": ["LinkedIn"],
        "com.tencent.xinwechat": ["WeChat"],
        "org.whispersystems.signal-desktop": ["Signal"],
        "org.whispersystems.signal": ["Signal"],
        "ru.keepcoder.telegram": ["Telegram"],
        "ph.telegra.telegraph": ["Telegram"],
        "com.apple.mail": ["Mail"]
    ]

    /// Lightweight read-only probe to determine whether the current process has Full Disk Access
    /// to read `usernoted`'s notification database.
    public static func isReadable(databaseURL: URL = defaultDatabaseURL) -> Bool {
        guard FileManager.default.isReadableFile(atPath: databaseURL.path) else { return false }
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(databaseURL.path, &db, flags, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return false
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 300)
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'record' LIMIT 1", -1, &stmt, nil) == SQLITE_OK,
              let stmt else {
            return false
        }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    /// Maps a bundle identifier (e.g. `com.apple.MobileSMS`) to a matching enabled Notifdex app label.
    public static func appLabel(forBundleIdentifier bundleID: String, allowedApps: Set<String>) -> String? {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !allowedApps.isEmpty else { return nil }
        let lower = trimmed.lowercased()

        if let candidates = knownBundleIDToLabels[lower] {
            for candidate in candidates where allowedApps.contains(candidate) {
                return candidate
            }
        }

        // Exact case-insensitive match against custom labels (e.g. if user added a bundle ID or app name).
        if let exact = allowedApps.first(where: { $0.lowercased() == lower }) {
            return exact
        }

        // Match last reverse-DNS component against custom configured labels (e.g. "com.example.Linear" -> "Linear").
        if let lastSegment = lower.split(separator: ".").last {
            let segment = String(lastSegment)
            if let matched = allowedApps.first(where: { $0.lowercased() == segment }) {
                return matched
            }
        }

        return nil
    }

    /// Decodes a `record.data` binary plist blob from `usernoted/db2/db`.
    public static func decodeNotificationPlist(_ data: Data) -> DecodedUserNotedPayload? {
        guard !data.isEmpty else { return nil }
        guard let raw = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let root = raw as? [String: Any] else {
            return nil
        }

        let req = root["req"] as? [String: Any]
        let aps = (root["aps"] as? [String: Any]) ?? (req?["aps"] as? [String: Any])
        let alertDict = aps?["alert"] as? [String: Any]

        let title = firstNonEmptyString([
            req?["titl"],
            alertDict?["title"],
            root["titl"],
            root["title"]
        ]) ?? ""
        let subtitle = firstNonEmptyString([
            req?["subt"],
            alertDict?["subtitle"],
            root["subt"],
            root["subtitle"]
        ]) ?? ""
        let body = firstNonEmptyString([
            req?["body"],
            alertDict?["body"],
            aps?["alert"] as? String,
            root["body"]
        ]) ?? ""

        let identifier = firstNonEmptyString([
            req?["iden"],
            root["iden"],
            root["identifier"]
        ])
        let bundleIdentifier = firstNonEmptyString([
            root["app"],
            req?["app"],
            root["bundle"]
        ])

        let remoteFlag = (root["remote"] as? Bool) ?? (req?["remote"] as? Bool) ?? false
        let sourceHint = firstNonEmptyString([root["src"], req?["src"], root["origin"]])?.lowercased() ?? ""
        let isRemoteIPhone = remoteFlag || sourceHint.contains("iphone") || sourceHint.contains("ios")

        if title.isEmpty && subtitle.isEmpty && body.isEmpty {
            return nil
        }

        return DecodedUserNotedPayload(
            title: title,
            subtitle: subtitle,
            body: body,
            identifier: identifier,
            bundleIdentifier: bundleIdentifier,
            isRemoteIPhone: isRemoteIPhone
        )
    }

    /// Reads all retained notifications from `usernoted/db2/db` in strict read-only mode,
    /// filtering strictly to `allowedApps`.
    public static func readSnapshot(
        databaseURL: URL = defaultDatabaseURL,
        source: String,
        allowedApps: Set<String>
    ) throws -> Snapshot {
        guard FileManager.default.isReadableFile(atPath: databaseURL.path) else {
            throw CaptureError(description: "Full Disk Access is required to read macOS notification history")
        }

        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        let openStatus = sqlite3_open_v2(databaseURL.path, &db, flags, nil)
        guard openStatus == SQLITE_OK, let db else {
            let errMsg = db.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "SQLite error \(openStatus)"
            if let db { sqlite3_close(db) }
            throw CaptureError(description: "Could not open macOS notification database: \(errMsg)")
        }
        defer { sqlite3_close(db) }

        sqlite3_busy_timeout(db, 1000)
        _ = sqlite3_exec(db, "PRAGMA query_only = ON;", nil, nil, nil)

        let recordColumns = tableColumns(db: db, table: "record")
        let appColumns = tableColumns(db: db, table: "app")
        guard recordColumns.contains("rec_id"), recordColumns.contains("data") else {
            throw CaptureError(description: "Unsupported macOS notification database schema (missing record columns)")
        }

        let hasAppJoin = recordColumns.contains("app_id")
            && appColumns.contains("app_id")
            && appColumns.contains("identifier")
        let hasUUID = recordColumns.contains("uuid")
        let hasDeliveredDate = recordColumns.contains("delivered_date")

        let sql = """
        SELECT
            r.rec_id,
            \(hasUUID ? "r.uuid" : "NULL"),
            r.data,
            \(hasDeliveredDate ? "r.delivered_date" : "NULL"),
            \(hasAppJoin ? "a.identifier" : "NULL")
        FROM record r
        \(hasAppJoin ? "LEFT JOIN app a ON r.app_id = a.app_id" : "")
        ORDER BY r.rec_id ASC
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            let errMsg = sqlite3_errmsg(db).map { String(cString: $0) } ?? "prepare failed"
            throw CaptureError(description: "Could not query macOS notification database: \(errMsg)")
        }
        defer { sqlite3_finalize(stmt) }

        var snapshot = Snapshot()
        let fallbackNow = Date().timeIntervalSince1970

        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else {
                let errMsg = sqlite3_errmsg(db).map { String(cString: $0) } ?? "step error \(step)"
                snapshot.issues.append("Notification database read interrupted: \(errMsg)")
                break
            }

            let recID = sqlite3_column_int64(stmt, 0)
            let uuidHex = columnBlobHex(stmt, index: 1)
            guard let dataBlob = columnBlob(stmt, index: 2) else { continue }
            let deliveredDateRaw: Double? = sqlite3_column_type(stmt, 3) == SQLITE_NULL
                ? nil : sqlite3_column_double(stmt, 3)
            let joinedBundleID = columnString(stmt, index: 4)

            guard let payload = decodeNotificationPlist(dataBlob) else { continue }
            let bundleID = joinedBundleID ?? payload.bundleIdentifier ?? ""
            guard let app = appLabel(forBundleIdentifier: bundleID, allowedApps: allowedApps) else {
                continue
            }

            let capturedAt = unixTimestamp(fromDeliveredDate: deliveredDateRaw, fallback: fallbackNow)
            let eventID = payload.identifier ?? uuidHex ?? "usernoted-\(recID)"
            let summaryParts = [app, payload.title, payload.subtitle, payload.body]
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            let description = summaryParts.joined(separator: ", ")
                + (payload.isRemoteIPhone ? ", from iPhone" : "")

            let observation = Observation(
                sourceID: source,
                sourceEventID: eventID,
                capturedAt: capturedAt,
                description: description,
                title: payload.title,
                subtitle: payload.subtitle,
                body: payload.body,
                explicitOrigin: payload.isRemoteIPhone ? .iphone : .mac,
                explicitAppLabel: app
            )
            snapshot.observations.append(observation)
        }

        return snapshot
    }

    private static func unixTimestamp(fromDeliveredDate raw: Double?, fallback: Double) -> Double {
        guard let raw, raw.isFinite, raw > 0 else { return fallback }
        // CFAbsoluteTime values (seconds since 2001) are around 7e8 in 2023-2030,
        // whereas Unix timestamps are > 1.5e9.
        if raw < 1_000_000_000 {
            return raw + appleReferenceEpochOffset
        }
        return raw
    }

    private static func tableColumns(db: OpaquePointer, table: String) -> Set<String> {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table));", -1, &stmt, nil) == SQLITE_OK,
              let stmt else {
            return []
        }
        defer { sqlite3_finalize(stmt) }
        var cols: Set<String> = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let name = columnString(stmt, index: 1) {
                cols.insert(name)
            }
        }
        return cols
    }

    private static func columnString(_ stmt: OpaquePointer, index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let ptr = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: ptr)
    }

    private static func columnBlob(_ stmt: OpaquePointer, index: Int32) -> Data? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let bytes = sqlite3_column_blob(stmt, index) else {
            return nil
        }
        let count = Int(sqlite3_column_bytes(stmt, index))
        guard count > 0 else { return nil }
        return Data(bytes: bytes, count: count)
    }

    private static func columnBlobHex(_ stmt: OpaquePointer, index: Int32) -> String? {
        guard let data = columnBlob(stmt, index: index), !data.isEmpty else { return nil }
        return data.map { String(format: "%02x", $0) }.joined()
    }

    private static func firstNonEmptyString(_ candidates: [Any?]) -> String? {
        for candidate in candidates {
            if let text = candidate as? String {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return text }
            }
        }
        return nil
    }
}
#endif
