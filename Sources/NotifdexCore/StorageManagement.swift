import Foundation
import CSQLite

// MARK: - Storage Usage & Retention Cleanup (Shared macOS + iOS, Issue #110)
// Mirrors spec/StorageCleanup.tla: atomic FK-safe deletion, user-data preservation,
// protected-alert preservation for age-based retention, WAL checkpoint + VACUUM,
// integrity verification, and device-local prune watermark for CloudKit sync safety.

public enum StorageCleanupPeriod: String, CaseIterable, Identifiable, Codable, Sendable {
    case olderThan7Days = "7d"
    case olderThan14Days = "14d"
    case olderThan30Days = "30d"
    case olderThan90Days = "90d"
    case olderThan180Days = "180d"
    case olderThan1Year = "365d"
    case allHistory = "all"

    public var id: String { rawValue }

    public var retentionDays: Int? {
        switch self {
        case .olderThan7Days: 7
        case .olderThan14Days: 14
        case .olderThan30Days: 30
        case .olderThan90Days: 90
        case .olderThan180Days: 180
        case .olderThan1Year: 365
        case .allHistory: nil
        }
    }

    public var isClearAll: Bool {
        self == .allHistory
    }

    public static var ageRetentionOptions: [StorageCleanupPeriod] {
        [
            .olderThan7Days,
            .olderThan14Days,
            .olderThan30Days,
            .olderThan90Days,
            .olderThan180Days,
            .olderThan1Year
        ]
    }

    public var title: String {
        switch self {
        case .olderThan7Days: "Older than 7 days"
        case .olderThan14Days: "Older than 14 days"
        case .olderThan30Days: "Older than 30 days"
        case .olderThan90Days: "Older than 90 days"
        case .olderThan180Days: "Older than 180 days"
        case .olderThan1Year: "Older than 1 year"
        case .allHistory: "All notification history"
        }
    }

    public var shortTitle: String {
        switch self {
        case .olderThan7Days: "7 days"
        case .olderThan14Days: "14 days"
        case .olderThan30Days: "30 days"
        case .olderThan90Days: "90 days"
        case .olderThan180Days: "180 days"
        case .olderThan1Year: "1 year"
        case .allHistory: "All history"
        }
    }

    public func cutoffTimestamp(now: Double) -> Double? {
        guard let days = retentionDays else { return nil }
        return now - Double(days) * 86_400.0
    }
}

public struct StorageProtectionOptions: Equatable, Codable, Sendable {
    public var keepFlagged: Bool
    public var keepSaved: Bool
    public var keepOpenFollowUps: Bool
    public var keepLinkedToPeople: Bool

    public init(
        keepFlagged: Bool = true,
        keepSaved: Bool = true,
        keepOpenFollowUps: Bool = true,
        keepLinkedToPeople: Bool = true
    ) {
        self.keepFlagged = keepFlagged
        self.keepSaved = keepSaved
        self.keepOpenFollowUps = keepOpenFollowUps
        self.keepLinkedToPeople = keepLinkedToPeople
    }

    public static let all = StorageProtectionOptions()
    public static let none = StorageProtectionOptions(
        keepFlagged: false,
        keepSaved: false,
        keepOpenFollowUps: false,
        keepLinkedToPeople: false
    )

    public var enabledCount: Int {
        [keepFlagged, keepSaved, keepOpenFollowUps, keepLinkedToPeople].filter { $0 }.count
    }

    public var isAllEnabled: Bool {
        enabledCount == 4
    }

    public var isNoneEnabled: Bool {
        enabledCount == 0
    }

    public var summaryLabel: String {
        switch enabledCount {
        case 4: return "All 4"
        case 0: return "None"
        default: return "\(enabledCount) of 4"
        }
    }

    public var shortDescription: String {
        if isAllEnabled {
            return "flagged, saved, open follow-up, and person-linked alerts"
        }
        if isNoneEnabled {
            return "no protected alerts"
        }
        var parts: [String] = []
        if keepFlagged { parts.append("flagged") }
        if keepSaved { parts.append("saved") }
        if keepOpenFollowUps { parts.append("open follow-up") }
        if keepLinkedToPeople { parts.append("person-linked") }
        if parts.count == 1 {
            return "\(parts[0]) alerts"
        }
        let head = parts.dropLast().joined(separator: ", ")
        return "\(head), and \(parts.last!) alerts"
    }
}

public struct AutoCleanupPolicy: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var period: StorageCleanupPeriod
    public var protection: StorageProtectionOptions
    public var updatedAt: Double
    public var originDeviceID: String

    public init(
        enabled: Bool = false,
        period: StorageCleanupPeriod = .olderThan30Days,
        protection: StorageProtectionOptions = .all,
        updatedAt: Double = 0,
        originDeviceID: String = ""
    ) {
        self.enabled = enabled
        self.period = period.isClearAll ? .olderThan30Days : period
        self.protection = protection
        self.updatedAt = updatedAt
        self.originDeviceID = originDeviceID
    }

    public static let disabled = AutoCleanupPolicy(
        enabled: false,
        period: .olderThan30Days,
        protection: .all,
        updatedAt: 0,
        originDeviceID: ""
    )

    /// Returns `true` when adopting `self` over `previous` would delete additional notifications
    /// (enabling auto-wipe, shortening the retention window, or relaxing a protection toggle).
    public func isMoreDestructive(than previous: AutoCleanupPolicy) -> Bool {
        guard enabled else { return false }
        if !previous.enabled { return true }
        let newDays = period.retentionDays ?? Int.max
        let oldDays = previous.period.retentionDays ?? Int.max
        if newDays < oldDays { return true }
        if previous.protection.keepFlagged && !protection.keepFlagged { return true }
        if previous.protection.keepSaved && !protection.keepSaved { return true }
        if previous.protection.keepOpenFollowUps && !protection.keepOpenFollowUps { return true }
        if previous.protection.keepLinkedToPeople && !protection.keepLinkedToPeople { return true }
        return false
    }

    /// Deterministic Last-Write-Wins comparison (mirrors `FilterSync.tla` / `StorageCleanup.tla`).
    public func shouldWinLWW(over existing: AutoCleanupPolicy?) -> Bool {
        guard updatedAt.isFinite, updatedAt > 0 else { return false }
        guard let existing, existing.updatedAt > 0 else { return true }
        if updatedAt > existing.updatedAt { return true }
        if updatedAt < existing.updatedAt { return false }
        if originDeviceID != existing.originDeviceID {
            return originDeviceID > existing.originDeviceID
        }
        return false
    }
}

public struct AutoCleanupRunStatus: Equatable, Sendable {
    public let lastRunAt: Double?
    public let lastRemovedCount: Int

    public init(lastRunAt: Double?, lastRemovedCount: Int) {
        self.lastRunAt = lastRunAt
        self.lastRemovedCount = lastRemovedCount
    }
}

public struct AutoCleanupExecutionOutcome: Equatable, Sendable {
    public let ran: Bool
    public let result: StorageCleanupResult?
    public let policy: AutoCleanupPolicy

    public init(ran: Bool, result: StorageCleanupResult?, policy: AutoCleanupPolicy) {
        self.ran = ran
        self.result = result
        self.policy = policy
    }
}

public struct StorageUsageReport: Equatable, Sendable {
    public let totalBytes: Int64
    public let databaseFileBytes: Int64
    public let walBytes: Int64
    public let shmBytes: Int64
    public let auxiliaryDatabaseBytes: Int64
    public let attachmentsAndMediaBytes: Int64
    public let recordsAndMetadataBytes: Int64
    public let contentAndPayloadsBytes: Int64
    public let indexesAndOverheadBytes: Int64
    public let freelistBytes: Int64
    public let observationCount: Int
    public let protectedObservationCount: Int
    public let oldestObservationAt: Double?
    public let newestObservationAt: Double?
    public let calculatedAt: Double

    public var formattedTotalSize: String {
        Self.formatBytes(totalBytes)
    }

    public var formattedRecordsAndMetadata: String {
        Self.formatBytes(recordsAndMetadataBytes)
    }

    public var formattedContentAndPayloads: String {
        Self.formatBytes(contentAndPayloadsBytes)
    }

    public var formattedAttachmentsAndMedia: String {
        Self.formatBytes(attachmentsAndMediaBytes)
    }

    public var formattedIndexesAndOverhead: String {
        Self.formatBytes(indexesAndOverheadBytes)
    }

    public var formattedFreelistSize: String {
        Self.formatBytes(freelistBytes)
    }

    public static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }
}

public struct StorageCleanupPreview: Equatable, Sendable {
    public let period: StorageCleanupPeriod
    public let protection: StorageProtectionOptions
    public let cutoffTimestamp: Double?
    public let removableObservationCount: Int
    public let preservedObservationCount: Int
    public let estimatedReclaimableBytes: Int64
    public let preservedPeopleCount: Int
    public let preservedNotesCount: Int
    public let preservedWorkspacesCount: Int
    public let preservedHideRulesCount: Int

    public init(
        period: StorageCleanupPeriod,
        protection: StorageProtectionOptions = .all,
        cutoffTimestamp: Double?,
        removableObservationCount: Int,
        preservedObservationCount: Int,
        estimatedReclaimableBytes: Int64,
        preservedPeopleCount: Int,
        preservedNotesCount: Int,
        preservedWorkspacesCount: Int,
        preservedHideRulesCount: Int
    ) {
        self.period = period
        self.protection = protection
        self.cutoffTimestamp = cutoffTimestamp
        self.removableObservationCount = removableObservationCount
        self.preservedObservationCount = preservedObservationCount
        self.estimatedReclaimableBytes = estimatedReclaimableBytes
        self.preservedPeopleCount = preservedPeopleCount
        self.preservedNotesCount = preservedNotesCount
        self.preservedWorkspacesCount = preservedWorkspacesCount
        self.preservedHideRulesCount = preservedHideRulesCount
    }

    public var formattedEstimatedReclaim: String {
        StorageUsageReport.formatBytes(estimatedReclaimableBytes)
    }
}

public struct StorageCleanupResult: Equatable, Sendable {
    public let period: StorageCleanupPeriod
    public let removedObservations: Int
    public let preservedObservations: Int
    public let bytesBefore: Int64
    public let bytesAfter: Int64
    public let reclaimedBytes: Int64
    public let vacuumPerformed: Bool
    public let integrityOK: Bool
    public let completedAt: Double

    public var formattedReclaimedBytes: String {
        StorageUsageReport.formatBytes(reclaimedBytes)
    }
}

public struct AppHistorySummary: Identifiable, Equatable, Sendable {
    public var id: String { appLabel.lowercased() }
    public let appLabel: String
    public let totalCount: Int
    public let protectedCount: Int

    public var removableCount: Int {
        max(0, totalCount - protectedCount)
    }

    public init(appLabel: String, totalCount: Int, protectedCount: Int) {
        self.appLabel = appLabel
        self.totalCount = totalCount
        self.protectedCount = protectedCount
    }
}

public struct AppStorageCleanupPreview: Equatable, Sendable {
    public let appLabel: String
    public let matchingLabels: [String]
    public let removableObservationCount: Int
    public let protectedObservationCount: Int
    public let totalObservationCount: Int
    public let includeProtected: Bool

    public init(
        appLabel: String,
        matchingLabels: [String],
        removableObservationCount: Int,
        protectedObservationCount: Int,
        totalObservationCount: Int,
        includeProtected: Bool
    ) {
        self.appLabel = appLabel
        self.matchingLabels = matchingLabels
        self.removableObservationCount = removableObservationCount
        self.protectedObservationCount = protectedObservationCount
        self.totalObservationCount = totalObservationCount
        self.includeProtected = includeProtected
    }
}

public enum UserDataCleanupCategory: String, CaseIterable, Identifiable, Sendable {
    case hideRules = "hide_rules"
    case people = "people"
    case notes = "notes"
    case followUps = "follow_ups"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .hideRules: "Hide Rules"
        case .people: "People & Handles"
        case .notes: "Notes"
        case .followUps: "Open Follow-ups"
        }
    }

    public var systemImage: String {
        switch self {
        case .hideRules: "line.3.horizontal.decrease.circle"
        case .people: "person.2"
        case .notes: "note.text"
        case .followUps: "calendar.badge.clock"
        }
    }
}

public struct SelectiveCleanupCounts: Equatable, Sendable {
    public let sampleAlertsCount: Int
    public let hideRulesCount: Int
    public let peopleCount: Int
    public let personalNotesCount: Int
    public let personNotesCount: Int
    public let openFollowUpsCount: Int
    public let appSummaries: [AppHistorySummary]

    public var totalNotesCount: Int {
        personalNotesCount + personNotesCount
    }

    public func count(for category: UserDataCleanupCategory) -> Int {
        switch category {
        case .hideRules: hideRulesCount
        case .people: peopleCount
        case .notes: totalNotesCount
        case .followUps: openFollowUpsCount
        }
    }

    public init(
        sampleAlertsCount: Int,
        hideRulesCount: Int,
        peopleCount: Int,
        personalNotesCount: Int,
        personNotesCount: Int,
        openFollowUpsCount: Int,
        appSummaries: [AppHistorySummary]
    ) {
        self.sampleAlertsCount = sampleAlertsCount
        self.hideRulesCount = hideRulesCount
        self.peopleCount = peopleCount
        self.personalNotesCount = personalNotesCount
        self.personNotesCount = personNotesCount
        self.openFollowUpsCount = openFollowUpsCount
        self.appSummaries = appSummaries
    }
}

public struct UserDataCleanupResult: Equatable, Sendable {
    public let category: UserDataCleanupCategory
    public let removedCount: Int
    public let integrityOK: Bool
    public let completedAt: Double

    public init(
        category: UserDataCleanupCategory,
        removedCount: Int,
        integrityOK: Bool,
        completedAt: Double
    ) {
        self.category = category
        self.removedCount = removedCount
        self.integrityOK = integrityOK
        self.completedAt = completedAt
    }
}

public struct WALCheckpointStatus: Equatable, Sendable {
    public let busy: Bool
    public let logFrames: Int
    public let checkpointedFrames: Int

    public init(busy: Bool, logFrames: Int, checkpointedFrames: Int) {
        self.busy = busy
        self.logFrames = logFrames
        self.checkpointedFrames = checkpointedFrames
    }
}

public extension CaptureStore {
    /// SQL predicate identifying user-curated or cross-referenced observations preserved by cleanup.
    /// When `keepLinkedToPeople` is enabled, protects both manually linked observations (`person_observations`)
    /// and observations auto-matched via active, non-conflicting, non-excluded `person_match_rules`.
    internal func protectedObservationClause(for options: StorageProtectionOptions = .all) -> String {
        var clauses: [String] = []
        if options.keepFlagged {
            clauses.append("EXISTS (SELECT 1 FROM flagged_observations f WHERE f.observation_id = o.id)")
        }
        if options.keepSaved && options.keepOpenFollowUps {
            clauses.append("EXISTS (SELECT 1 FROM observation_work w WHERE w.observation_id = o.id AND (w.saved = 1 OR (w.due_at IS NOT NULL AND w.done = 0)))")
        } else if options.keepSaved {
            clauses.append("EXISTS (SELECT 1 FROM observation_work w WHERE w.observation_id = o.id AND w.saved = 1)")
        } else if options.keepOpenFollowUps {
            clauses.append("EXISTS (SELECT 1 FROM observation_work w WHERE w.observation_id = o.id AND w.due_at IS NOT NULL AND w.done = 0)")
        }
        if options.keepLinkedToPeople {
            clauses.append("EXISTS (SELECT 1 FROM person_observations po WHERE po.observation_id = o.id)")
            if hasMatchModeColumn {
                let exactWhere = """
                    m1.match_mode = 'exact' AND \(Self.personRuleMatchSQL(obsAlias: "o", ruleAlias: "m1", hasMatchMode: true))
                    AND o.id > m1.after_observation_id AND NOT (\(Self.matchConflictSQL(ruleAlias: "m1", hasMatchMode: true)))
                    """
                let subWhere = """
                    m2.match_mode <> 'exact' AND \(Self.personRuleMatchSQL(obsAlias: "o", ruleAlias: "m2", hasMatchMode: true))
                    AND o.id > m2.after_observation_id AND NOT (\(Self.matchConflictSQL(ruleAlias: "m2", hasMatchMode: true)))
                    """
                clauses.append("""
                    (NOT EXISTS (SELECT 1 FROM person_match_exclusions e WHERE e.observation_id = o.id)
                     AND (
                         (SELECT count(DISTINCT m1.person_id) FROM person_match_rules m1 WHERE \(exactWhere)) = 1
                         OR (
                             (SELECT count(DISTINCT m1.person_id) FROM person_match_rules m1 WHERE \(exactWhere)) = 0
                             AND (SELECT count(DISTINCT m2.person_id) FROM person_match_rules m2 WHERE \(subWhere)) = 1
                         )
                     ))
                    """)
            } else {
                clauses.append("""
                    (NOT EXISTS (SELECT 1 FROM person_match_exclusions e WHERE e.observation_id = o.id)
                     AND EXISTS (
                         SELECT 1 FROM person_match_rules m
                         WHERE \(Self.personRuleMatchSQL(obsAlias: "o", ruleAlias: "m", hasMatchMode: false))
                           AND o.id > m.after_observation_id
                           AND NOT (\(Self.matchConflictSQL(ruleAlias: "m", hasMatchMode: false)))
                     ))
                    """)
            }
        }
        guard !clauses.isEmpty else { return "(0)" }
        return "(\(clauses.joined(separator: "\n OR ")))"
    }

    private static func fileSize(at url: URL) -> Int64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else {
            return 0
        }
        return max(0, size.int64Value)
    }

    private static func sqliteFileFootprint(for databaseURL: URL) -> (main: Int64, wal: Int64, shm: Int64) {
        let basePath = databaseURL.path
        let main = fileSize(at: databaseURL)
        let wal = fileSize(at: URL(fileURLWithPath: basePath + "-wal"))
        let shm = fileSize(at: URL(fileURLWithPath: basePath + "-shm"))
        return (main, wal, shm)
    }

    private func scalarInt64(_ sql: String, numbers: [Double] = []) throws -> Int64 {
        try withConnectionLock {
            let statement = try prepare(sql, numbers: numbers)
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW else { throw failure() }
            return sqlite3_column_int64(statement, 0)
        }
    }

    private func scalarOptionalDouble(_ sql: String) throws -> Double? {
        try withConnectionLock {
            let statement = try prepare(sql)
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW else { throw failure() }
            return sqlite3_column_type(statement, 0) == SQLITE_NULL ? nil : sqlite3_column_double(statement, 0)
        }
    }

    /// Calculates local storage footprint including SQLite main DB, WAL/SHM sidecars,
    /// auxiliary databases (e.g., iOS telemetry DB), and stored media/attachments (e.g., custom backdrop).
    func storageUsageReport(
        databaseURL: URL,
        auxiliaryDatabaseURLs: [URL] = [],
        mediaFileURLs: [URL] = [],
        at calculatedAt: Double = Date().timeIntervalSince1970
    ) throws -> StorageUsageReport {
        let primaryFootprint = Self.sqliteFileFootprint(for: databaseURL)
        let auxBytes: Int64 = auxiliaryDatabaseURLs.reduce(0) { sum, url in
            let f = Self.sqliteFileFootprint(for: url)
            return sum + f.main + f.wal + f.shm
        }
        let mediaBytes: Int64 = mediaFileURLs.reduce(0) { $0 + Self.fileSize(at: $1) }
        let sqliteDiskBytes = primaryFootprint.main + primaryFootprint.wal + primaryFootprint.shm + auxBytes
        let totalBytes = sqliteDiskBytes + mediaBytes

        let pageSize = try scalarInt64("PRAGMA page_size")
        let freelistCount = try scalarInt64("PRAGMA freelist_count")
        let freelistBytes = max(0, pageSize * freelistCount)

        let obsCount = try scalar("SELECT count(*) FROM observations")
        let protectedClause = protectedObservationClause(for: .all)
        let protectedCount = try scalar("SELECT count(*) FROM observations o WHERE \(protectedClause)")
        let oldest = try scalarOptionalDouble("SELECT min(captured_at) FROM observations")
        let newest = try scalarOptionalDouble("SELECT max(captured_at) FROM observations")

        // Measure logical payload bytes (captured notification content) vs. metadata/CRM records.
        let contentBytes = try scalarInt64("""
            SELECT coalesce(SUM(
                length(CAST(title AS BLOB))
                + length(CAST(subtitle AS BLOB))
                + length(CAST(body AS BLOB))
                + length(CAST(accessibility_description AS BLOB))
            ), 0) FROM observations
            """)

        let obsMetadataBytes = try scalarInt64("""
            SELECT coalesce(SUM(
                length(CAST(source_id AS BLOB))
                + length(CAST(source_event_id AS BLOB))
                + length(CAST(run_id AS BLOB))
                + length(CAST(origin AS BLOB))
                + length(CAST(coalesce(app_label, '') AS BLOB))
                + 32
            ), 0) FROM observations
            """)

        let notesAndCRMBytes = try scalarInt64("""
            SELECT
                coalesce((SELECT SUM(length(CAST(title AS BLOB)) + length(CAST(body AS BLOB)) + 48) FROM personal_notes), 0)
                + coalesce((SELECT SUM(length(CAST(title AS BLOB)) + length(CAST(body AS BLOB)) + 48) FROM person_notes), 0)
                + coalesce((SELECT SUM(length(CAST(display_name AS BLOB)) + 48) FROM people), 0)
                + coalesce((SELECT SUM(length(CAST(app AS BLOB)) + length(CAST(value AS BLOB)) + 32) FROM inbox_filters), 0)
                + coalesce((SELECT SUM(length(CAST(definition AS BLOB)) + 32) FROM relationship_templates), 0)
                + coalesce((SELECT count(*) * 64 FROM sync_observation_links), 0)
                + coalesce((SELECT count(*) * 48 FROM coverage_gaps), 0)
            """)

        let logicalRecordsBytes = max(0, obsMetadataBytes + notesAndCRMBytes)
        let logicalTotal = contentBytes + logicalRecordsBytes
        let indexesAndOverheadBytes: Int64
        if sqliteDiskBytes >= logicalTotal {
            indexesAndOverheadBytes = sqliteDiskBytes - logicalTotal
        } else {
            indexesAndOverheadBytes = freelistBytes + primaryFootprint.wal + primaryFootprint.shm
        }

        return StorageUsageReport(
            totalBytes: totalBytes,
            databaseFileBytes: primaryFootprint.main,
            walBytes: primaryFootprint.wal,
            shmBytes: primaryFootprint.shm,
            auxiliaryDatabaseBytes: auxBytes,
            attachmentsAndMediaBytes: mediaBytes,
            recordsAndMetadataBytes: logicalRecordsBytes,
            contentAndPayloadsBytes: contentBytes,
            indexesAndOverheadBytes: indexesAndOverheadBytes,
            freelistBytes: freelistBytes,
            observationCount: obsCount,
            protectedObservationCount: protectedCount,
            oldestObservationAt: oldest,
            newestObservationAt: newest,
            calculatedAt: calculatedAt
        )
    }

    /// Estimates how many observations will be removed vs. preserved and how much disk space can be reclaimed.
    func previewStorageCleanup(
        period: StorageCleanupPeriod,
        protection: StorageProtectionOptions = .all,
        databaseURL: URL,
        auxiliaryDatabaseURLs: [URL] = [],
        mediaFileURLs: [URL] = [],
        now: Double = Date().timeIntervalSince1970
    ) throws -> StorageCleanupPreview {
        let report = try storageUsageReport(
            databaseURL: databaseURL,
            auxiliaryDatabaseURLs: auxiliaryDatabaseURLs,
            mediaFileURLs: mediaFileURLs,
            at: now
        )
        let cutoff = period.cutoffTimestamp(now: now)
        let protectedClause = protectedObservationClause(for: protection)

        let removableCount: Int
        let preservedCount: Int
        let removableLogicalBytes: Int64

        if let cutoff {
            removableCount = Int(try scalarInt64("""
                SELECT count(*) FROM observations o
                WHERE o.captured_at < ? AND NOT \(protectedClause)
                """, numbers: [cutoff]))
            preservedCount = Int(try scalarInt64("""
                SELECT count(*) FROM observations o
                WHERE o.captured_at < ? AND \(protectedClause)
                """, numbers: [cutoff]))
            removableLogicalBytes = try scalarInt64("""
                SELECT coalesce(SUM(
                    length(CAST(source_id AS BLOB))
                    + length(CAST(source_event_id AS BLOB))
                    + length(CAST(run_id AS BLOB))
                    + length(CAST(origin AS BLOB))
                    + length(CAST(coalesce(app_label, '') AS BLOB))
                    + length(CAST(title AS BLOB))
                    + length(CAST(subtitle AS BLOB))
                    + length(CAST(body AS BLOB))
                    + length(CAST(accessibility_description AS BLOB))
                    + 96
                ), 0) FROM observations o
                WHERE o.captured_at < ? AND NOT \(protectedClause)
                """, numbers: [cutoff])
        } else {
            removableCount = report.observationCount
            preservedCount = 0
            removableLogicalBytes = try scalarInt64("""
                SELECT coalesce(SUM(
                    length(CAST(source_id AS BLOB))
                    + length(CAST(source_event_id AS BLOB))
                    + length(CAST(run_id AS BLOB))
                    + length(CAST(origin AS BLOB))
                    + length(CAST(coalesce(app_label, '') AS BLOB))
                    + length(CAST(title AS BLOB))
                    + length(CAST(subtitle AS BLOB))
                    + length(CAST(body AS BLOB))
                    + length(CAST(accessibility_description AS BLOB))
                    + 96
                ), 0) FROM observations
                """)
        }

        let peopleCount = try scalar("SELECT count(*) FROM people")
        let notesCount = try scalar("SELECT (SELECT count(*) FROM personal_notes) + (SELECT count(*) FROM person_notes)")
        let workspacesCount = try scalar("SELECT count(*) FROM workspaces")
        let rulesCount = try scalar("SELECT count(*) FROM inbox_filters")
            + (hasCustomHideRulesTable ? (try scalar("SELECT count(*) FROM custom_hide_rules")) : 0)

        // Estimate disk savings from removable logical bytes (scaled for SQLite B-tree/index overhead)
        // plus existing reclaimable freelist + WAL overhead, bounded by actual primary DB footprint.
        let primarySQLiteBytes = report.databaseFileBytes + report.walBytes
        let estimatedReclaim: Int64
        if removableCount == 0 && report.freelistBytes == 0 {
            estimatedReclaim = 0
        } else if report.observationCount > 0 {
            let scaledContent = Int64((Double(removableLogicalBytes) * 1.25).rounded())
            let proportionEstimate = Int64((Double(primarySQLiteBytes) * (Double(removableCount) / Double(report.observationCount))).rounded())
            let rawEstimate = max(scaledContent, proportionEstimate) + report.freelistBytes
            // Leave room for minimum empty SQLite schema pages (~64 KB) when DB still holds user data.
            let minSchemaFootprint: Int64 = min(primarySQLiteBytes, 65_536)
            let maxPossible = max(0, primarySQLiteBytes - minSchemaFootprint)
            estimatedReclaim = min(maxPossible, max(0, rawEstimate))
        } else {
            estimatedReclaim = min(primarySQLiteBytes, report.freelistBytes)
        }

        return StorageCleanupPreview(
            period: period,
            protection: period.isClearAll ? .none : protection,
            cutoffTimestamp: cutoff,
            removableObservationCount: removableCount,
            preservedObservationCount: preservedCount,
            estimatedReclaimableBytes: estimatedReclaim,
            preservedPeopleCount: peopleCount,
            preservedNotesCount: notesCount,
            preservedWorkspacesCount: workspacesCount,
            preservedHideRulesCount: rulesCount
        )
    }

    /// Safely removes eligible notification history in an atomic FK-safe transaction while preserving
    /// people, notes, workspaces, hide rules, and (for age-based retention) the selected protected alerts.
    /// Runs WAL checkpoint + VACUUM + PRAGMA quick_check afterwards to reclaim disk space safely.
    @discardableResult
    func performStorageCleanup(
        period: StorageCleanupPeriod,
        protection: StorageProtectionOptions = .all,
        databaseURL: URL,
        auxiliaryDatabaseURLs: [URL] = [],
        mediaFileURLs: [URL] = [],
        now: Double = Date().timeIntervalSince1970,
        skipVacuumIfNoRemovals: Bool = false
    ) throws -> StorageCleanupResult {
        let beforeReport = try storageUsageReport(
            databaseURL: databaseURL,
            auxiliaryDatabaseURLs: auxiliaryDatabaseURLs,
            mediaFileURLs: mediaFileURLs,
            at: now
        )
        let cutoff = period.cutoffTimestamp(now: now)
        let protectedClause = protectedObservationClause(for: protection)

        let (removedCount, preservedCount): (Int, Int) = try transaction {
            try execute("CREATE TEMP TABLE IF NOT EXISTS _notifdex_cleanup_targets (id INTEGER PRIMARY KEY)")
            try execute("DELETE FROM _notifdex_cleanup_targets")

            let preserved: Int
            if let cutoff {
                try execute("""
                    INSERT INTO _notifdex_cleanup_targets (id)
                    SELECT o.id FROM observations o
                    WHERE o.captured_at < ? AND NOT \(protectedClause)
                    """, numbers: [cutoff])
                preserved = Int(try scalarInt64("""
                    SELECT count(*) FROM observations o
                    WHERE o.captured_at < ? AND \(protectedClause)
                    """, numbers: [cutoff]))
            } else {
                try execute("INSERT INTO _notifdex_cleanup_targets (id) SELECT id FROM observations")
                preserved = 0
            }

            let removed = try deleteTargetObservationsInTransaction()

            if removed > 0 || period.isClearAll {
                try setLocalPrunedBeforeTimestamp(cutoff ?? now)
                if period.isClearAll {
                    try setLocalPrunedAllBeforeTimestamp(now)
                }
            }
            try execute("DROP TABLE IF EXISTS _notifdex_cleanup_targets")
            return (removed, preserved)
        }

        let vacuumed: Bool
        let integrityOK: Bool
        if skipVacuumIfNoRemovals && removedCount == 0 && !period.isClearAll {
            vacuumed = false
            integrityOK = true
        } else {
            (vacuumed, integrityOK) = runMaintenanceAndIntegrityCheck()
        }
        let afterReport = try storageUsageReport(
            databaseURL: databaseURL,
            auxiliaryDatabaseURLs: auxiliaryDatabaseURLs,
            mediaFileURLs: mediaFileURLs,
            at: now
        )
        let reclaimed = max(0, beforeReport.totalBytes - afterReport.totalBytes)

        return StorageCleanupResult(
            period: period,
            removedObservations: removedCount,
            preservedObservations: preservedCount,
            bytesBefore: beforeReport.totalBytes,
            bytesAfter: afterReport.totalBytes,
            reclaimedBytes: reclaimed,
            vacuumPerformed: vacuumed,
            integrityOK: integrityOK,
            completedAt: now
        )
    }

    // MARK: - Automatic Scheduled Cleanup (Issue #333)

    /// Default minimum interval between automatic cleanup passes (24 hours).
    static let defaultAutoCleanupIntervalSeconds: Double = 86_400

    /// Reads the persisted `AutoCleanupPolicy` (defaults to disabled so upgrades never wipe history).
    func autoCleanupPolicy() throws -> AutoCleanupPolicy {
        guard let raw = try syncStateValue(for: Self.autoCleanupPolicyKey),
              let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(AutoCleanupPolicy.self, from: data) else {
            return .disabled
        }
        return decoded
    }

    /// Saves a local user update to `AutoCleanupPolicy`, stamping `updatedAt` and `originDeviceID`.
    @discardableResult
    func saveAutoCleanupPolicy(
        enabled: Bool,
        period: StorageCleanupPeriod,
        protection: StorageProtectionOptions,
        at now: Double = Date().timeIntervalSince1970
    ) throws -> AutoCleanupPolicy {
        let deviceID = try localSyncDeviceID()
        let existing = try autoCleanupPolicy()
        let stampedAt = max(now, existing.updatedAt + 0.001)
        let policy = AutoCleanupPolicy(
            enabled: enabled,
            period: period.isClearAll ? .olderThan30Days : period,
            protection: protection,
            updatedAt: stampedAt,
            originDeviceID: deviceID
        )
        try persistAutoCleanupPolicyInTransaction(policy)
        return policy
    }

    /// Returns the last automatic cleanup timestamp and removed observation count on this device.
    func lastAutoCleanupStatus() throws -> AutoCleanupRunStatus {
        let lastAt = (try syncStateValue(for: Self.lastAutoCleanupAtKey)).flatMap(Double.init)
        let removed = (try syncStateValue(for: Self.lastAutoCleanupRemovedKey)).flatMap(Int.init) ?? 0
        return AutoCleanupRunStatus(
            lastRunAt: (lastAt?.isFinite == true && (lastAt ?? 0) > 0) ? lastAt : nil,
            lastRemovedCount: max(0, removed)
        )
    }

    /// Lightweight atomic row-pruning pass used during `HybridSyncCoordinator.syncNow` so
    /// paired devices (macOS, iOS, watchOS) immediately converge on a synced `AutoCleanupPolicy`
    /// and push pruned CloudKit snapshots without running a blocking `VACUUM`.
    @discardableResult
    func pruneExpiredObservationsForAutoCleanup(
        now: Double = Date().timeIntervalSince1970
    ) throws -> Int {
        let policy = try autoCleanupPolicy()
        guard policy.enabled, let cutoff = policy.period.cutoffTimestamp(now: now) else {
            return 0
        }
        let protectedClause = protectedObservationClause(for: policy.protection)
        return try transaction {
            try execute("CREATE TEMP TABLE IF NOT EXISTS _notifdex_cleanup_targets (id INTEGER PRIMARY KEY)")
            try execute("DELETE FROM _notifdex_cleanup_targets")
            try execute("""
                INSERT INTO _notifdex_cleanup_targets (id)
                SELECT o.id FROM observations o
                WHERE o.captured_at < ? AND NOT \(protectedClause)
                """, numbers: [cutoff])
            let removed = try deleteTargetObservationsInTransaction()
            if removed > 0 {
                try setLocalPrunedBeforeTimestamp(cutoff)
                try setSyncStateValue(String(now), for: Self.lastAutoCleanupAtKey)
                try setSyncStateValue(String(removed), for: Self.lastAutoCleanupRemovedKey)
            }
            try execute("DROP TABLE IF EXISTS _notifdex_cleanup_targets")
            return removed
        }
    }

    /// Runs automatic scheduled cleanup if `AutoCleanupPolicy.enabled` is true and either `force == true`
    /// or at least `minimumIntervalSeconds` (default 24h) has elapsed since the last run.
    /// Skips `VACUUM` when zero observations were removed to avoid unnecessary disk I/O.
    @discardableResult
    func runAutomaticCleanupIfNeeded(
        databaseURL: URL,
        auxiliaryDatabaseURLs: [URL] = [],
        mediaFileURLs: [URL] = [],
        now: Double = Date().timeIntervalSince1970,
        force: Bool = false,
        minimumIntervalSeconds: Double = CaptureStore.defaultAutoCleanupIntervalSeconds
    ) throws -> AutoCleanupExecutionOutcome {
        let policy = try autoCleanupPolicy()
        guard policy.enabled else {
            return AutoCleanupExecutionOutcome(ran: false, result: nil, policy: policy)
        }
        if !force {
            let status = try lastAutoCleanupStatus()
            if let lastAt = status.lastRunAt, (now - lastAt) < minimumIntervalSeconds {
                return AutoCleanupExecutionOutcome(ran: false, result: nil, policy: policy)
            }
        }
        let result = try performStorageCleanup(
            period: policy.period,
            protection: policy.protection,
            databaseURL: databaseURL,
            auxiliaryDatabaseURLs: auxiliaryDatabaseURLs,
            mediaFileURLs: mediaFileURLs,
            now: now,
            skipVacuumIfNoRemovals: true
        )
        try transaction {
            try setSyncStateValue(String(now), for: Self.lastAutoCleanupAtKey)
            try setSyncStateValue(String(result.removedObservations), for: Self.lastAutoCleanupRemovedKey)
        }
        return AutoCleanupExecutionOutcome(ran: true, result: result, policy: policy)
    }

    // MARK: - Granular & Selective Cleanup (Issue #185)

    /// Returns live item counts for selective cleanup UI (sample alerts, per-app counts,
    /// hide rules, people, notes, and open follow-ups).
    func selectiveCleanupCounts() throws -> SelectiveCleanupCounts {
        let sampleCount = try sampleObservationCount()
        let hideRulesCount = try scalar("SELECT count(*) FROM inbox_filters")
            + (hasCustomHideRulesTable ? (try scalar("SELECT count(*) FROM custom_hide_rules")) : 0)
        let peopleCount = try scalar("SELECT count(*) FROM people")
        let personalNotesCount = try scalar("SELECT count(*) FROM personal_notes")
        let personNotesCount = try scalar("SELECT count(*) FROM person_notes")
        let openFollowUpsCount = try scalar("""
            SELECT count(*) FROM observation_work
            WHERE due_at IS NOT NULL AND done = 0
            """)

        let protectedClause = protectedObservationClause(for: .all)
        let appRows = try readRows("""
            SELECT coalesce(nullif(trim(o.app_label), ''), 'Unknown app') AS label,
                   count(*) AS total_count,
                   SUM(CASE WHEN \(protectedClause) THEN 1 ELSE 0 END) AS protected_count
            FROM observations o
            GROUP BY lower(coalesce(nullif(trim(o.app_label), ''), 'Unknown app'))
            ORDER BY total_count DESC, label COLLATE NOCASE ASC
            """) { row in
                AppHistorySummary(
                    appLabel: columnString(row, 0),
                    totalCount: Int(sqlite3_column_int64(row, 1)),
                    protectedCount: Int(sqlite3_column_int64(row, 2))
                )
            }

        return SelectiveCleanupCounts(
            sampleAlertsCount: sampleCount,
            hideRulesCount: hideRulesCount,
            peopleCount: peopleCount,
            personalNotesCount: personalNotesCount,
            personNotesCount: personNotesCount,
            openFollowUpsCount: openFollowUpsCount,
            appSummaries: appRows
        )
    }

    /// Counts observations tagged as `manual_test` (onboarding samples and simulated test alerts).
    func sampleObservationCount() throws -> Int {
        try scalar("""
            SELECT count(*) FROM observations o
            WHERE EXISTS (
                SELECT 1 FROM sync_observation_links s
                WHERE s.observation_id = o.id AND s.capture_channel = 'manual_test'
            )
            """)
    }

    /// Previews removable vs. protected observation counts for a specific app (or set of label aliases).
    func previewAppStorageCleanup(
        appLabels: [String],
        includeProtected: Bool = false
    ) throws -> AppStorageCleanupPreview {
        let cleanedLabels = Self.normalizedAppLabels(appLabels)
        let displayLabel = appLabels.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !cleanedLabels.isEmpty else {
            return AppStorageCleanupPreview(
                appLabel: displayLabel,
                matchingLabels: [],
                removableObservationCount: 0,
                protectedObservationCount: 0,
                totalObservationCount: 0,
                includeProtected: includeProtected
            )
        }

        let placeholders = Array(repeating: "?", count: cleanedLabels.count).joined(separator: ", ")
        let total = try readRows("""
            SELECT count(*) FROM observations o
            WHERE lower(coalesce(trim(o.app_label), '')) IN (\(placeholders))
            """, strings: cleanedLabels) { Int(sqlite3_column_int64($0, 0)) }.first ?? 0
        let protectedClause = protectedObservationClause(for: .all)
        let protected = try readRows("""
            SELECT count(*) FROM observations o
            WHERE lower(coalesce(trim(o.app_label), '')) IN (\(placeholders))
              AND \(protectedClause)
            """, strings: cleanedLabels) { Int(sqlite3_column_int64($0, 0)) }.first ?? 0
        let removable = includeProtected ? total : max(0, total - protected)

        return AppStorageCleanupPreview(
            appLabel: displayLabel.isEmpty ? cleanedLabels[0] : displayLabel,
            matchingLabels: cleanedLabels,
            removableObservationCount: removable,
            protectedObservationCount: protected,
            totalObservationCount: total,
            includeProtected: includeProtected
        )
    }

    /// Atomically removes notifications for a specific app (or its label aliases) on this device.
    /// Preserves protected alerts (saved, flagged, open follow-up, or person-linked) unless
    /// `includeProtected` is explicitly true. Never touches user-created People, Notes, Workspaces, or Hide Rules.
    @discardableResult
    func clearAppHistory(
        appLabels: [String],
        includeProtected: Bool = false,
        databaseURL: URL,
        auxiliaryDatabaseURLs: [URL] = [],
        mediaFileURLs: [URL] = [],
        now: Double = Date().timeIntervalSince1970
    ) throws -> StorageCleanupResult {
        let cleanedLabels = Self.normalizedAppLabels(appLabels)
        let beforeReport = try storageUsageReport(
            databaseURL: databaseURL,
            auxiliaryDatabaseURLs: auxiliaryDatabaseURLs,
            mediaFileURLs: mediaFileURLs,
            at: now
        )

        guard !cleanedLabels.isEmpty else {
            return StorageCleanupResult(
                period: .allHistory,
                removedObservations: 0,
                preservedObservations: 0,
                bytesBefore: beforeReport.totalBytes,
                bytesAfter: beforeReport.totalBytes,
                reclaimedBytes: 0,
                vacuumPerformed: false,
                integrityOK: true,
                completedAt: now
            )
        }

        let placeholders = Array(repeating: "?", count: cleanedLabels.count).joined(separator: ", ")
        let (removedCount, preservedCount): (Int, Int) = try transaction {
            try execute("CREATE TEMP TABLE IF NOT EXISTS _notifdex_cleanup_targets (id INTEGER PRIMARY KEY)")
            try execute("DELETE FROM _notifdex_cleanup_targets")

            let preserved: Int
            if includeProtected {
                try execute("""
                    INSERT INTO _notifdex_cleanup_targets (id)
                    SELECT o.id FROM observations o
                    WHERE lower(coalesce(trim(o.app_label), '')) IN (\(placeholders))
                    """, strings: cleanedLabels)
                preserved = 0
            } else {
                let protectedClause = protectedObservationClause(for: .all)
                try execute("""
                    INSERT INTO _notifdex_cleanup_targets (id)
                    SELECT o.id FROM observations o
                    WHERE lower(coalesce(trim(o.app_label), '')) IN (\(placeholders))
                      AND NOT \(protectedClause)
                    """, strings: cleanedLabels)
                preserved = try readRows("""
                    SELECT count(*) FROM observations o
                    WHERE lower(coalesce(trim(o.app_label), '')) IN (\(placeholders))
                      AND \(protectedClause)
                    """, strings: cleanedLabels) { Int(sqlite3_column_int64($0, 0)) }.first ?? 0
            }

            let removed = try deleteTargetObservationsInTransaction()
            try execute("DROP TABLE IF EXISTS _notifdex_cleanup_targets")
            return (removed, preserved)
        }

        let (vacuumed, integrityOK) = runMaintenanceAndIntegrityCheck()
        let afterReport = try storageUsageReport(
            databaseURL: databaseURL,
            auxiliaryDatabaseURLs: auxiliaryDatabaseURLs,
            mediaFileURLs: mediaFileURLs,
            at: now
        )
        return StorageCleanupResult(
            period: .allHistory,
            removedObservations: removedCount,
            preservedObservations: preservedCount,
            bytesBefore: beforeReport.totalBytes,
            bytesAfter: afterReport.totalBytes,
            reclaimedBytes: max(0, beforeReport.totalBytes - afterReport.totalBytes),
            vacuumPerformed: vacuumed,
            integrityOK: integrityOK,
            completedAt: now
        )
    }

    /// Atomically removes all onboarding sample and simulated test notifications (`manual_test` channel)
    /// while leaving real captured notifications and all user-created data untouched.
    @discardableResult
    func clearSampleNotifications(
        databaseURL: URL,
        auxiliaryDatabaseURLs: [URL] = [],
        mediaFileURLs: [URL] = [],
        now: Double = Date().timeIntervalSince1970
    ) throws -> StorageCleanupResult {
        let beforeReport = try storageUsageReport(
            databaseURL: databaseURL,
            auxiliaryDatabaseURLs: auxiliaryDatabaseURLs,
            mediaFileURLs: mediaFileURLs,
            at: now
        )

        let removedCount: Int = try transaction {
            try execute("CREATE TEMP TABLE IF NOT EXISTS _notifdex_cleanup_targets (id INTEGER PRIMARY KEY)")
            try execute("DELETE FROM _notifdex_cleanup_targets")
            try execute("""
                INSERT INTO _notifdex_cleanup_targets (id)
                SELECT o.id FROM observations o
                WHERE EXISTS (
                    SELECT 1 FROM sync_observation_links s
                    WHERE s.observation_id = o.id AND s.capture_channel = 'manual_test'
                )
                """)
            let removed = try deleteTargetObservationsInTransaction()
            try execute("DROP TABLE IF EXISTS _notifdex_cleanup_targets")
            return removed
        }

        let (vacuumed, integrityOK) = runMaintenanceAndIntegrityCheck()
        let afterReport = try storageUsageReport(
            databaseURL: databaseURL,
            auxiliaryDatabaseURLs: auxiliaryDatabaseURLs,
            mediaFileURLs: mediaFileURLs,
            at: now
        )
        return StorageCleanupResult(
            period: .allHistory,
            removedObservations: removedCount,
            preservedObservations: afterReport.observationCount,
            bytesBefore: beforeReport.totalBytes,
            bytesAfter: afterReport.totalBytes,
            reclaimedBytes: max(0, beforeReport.totalBytes - afterReport.totalBytes),
            vacuumPerformed: vacuumed,
            integrityOK: integrityOK,
            completedAt: now
        )
    }

    /// Permanently deletes one or more specific observations on this device in an atomic FK-safe transaction.
    /// Does not modify People, Notes, Workspaces, or Hide Rules.
    @discardableResult
    func deleteObservations(_ ids: [Int64]) throws -> Int {
        let uniqueIDs = Array(Set(ids))
        guard !uniqueIDs.isEmpty else { return 0 }
        return try transaction {
            try execute("CREATE TEMP TABLE IF NOT EXISTS _notifdex_cleanup_targets (id INTEGER PRIMARY KEY)")
            try execute("DELETE FROM _notifdex_cleanup_targets")
            for id in uniqueIDs {
                try execute("INSERT OR IGNORE INTO _notifdex_cleanup_targets (id) VALUES (?)", numbers: [Double(id)])
            }
            let removed = try deleteTargetObservationsInTransaction()
            try execute("DROP TABLE IF EXISTS _notifdex_cleanup_targets")
            return removed
        }
    }

    /// Explicit, opt-in selective cleanup of a specific user-created data category.
    /// Never called by routine notification history cleanup. Records sync tombstones / bumps
    /// workflow versions so paired iCloud Sync devices stay consistent when sync is enabled.
    @discardableResult
    func clearUserData(
        category: UserDataCleanupCategory,
        originDeviceID: String? = nil,
        databaseURL: URL,
        auxiliaryDatabaseURLs: [URL] = [],
        mediaFileURLs: [URL] = [],
        now: Double = Date().timeIntervalSince1970
    ) throws -> UserDataCleanupResult {
        let removedCount: Int = try transaction {
            switch category {
            case .hideRules:
                let existing = try inboxFilters()
                for filter in existing {
                    try execute(
                        "DELETE FROM inbox_filters WHERE app = ? AND field = ? AND value = ?",
                        strings: [filter.match.app, filter.match.field.rawValue, filter.match.text]
                    )
                    try recordSyncTombstone(entityType: "inbox_filter", entityID: filter.match.canonicalSyncKey, at: now)
                }
                return existing.count

            case .people:
                let personIDs = try readRows("SELECT id FROM people") { columnString($0, 0) }
                let identityIDs = try readRows("SELECT id FROM identities") { columnString($0, 0) }
                let matchRuleIDs = try readRows("SELECT id FROM person_match_rules") { columnString($0, 0) }
                let personNoteIDs = try readRows("SELECT id FROM person_notes") { columnString($0, 0) }
                let personWorkspaceKeys = try readRows("SELECT person_id, workspace_id FROM person_workspaces") {
                    "\(columnString($0, 0))\u{001F}\(columnString($0, 1))"
                }
                let templatePersonIDs = try readRows("SELECT person_id FROM person_templates") { columnString($0, 0) }

                try execute("DELETE FROM person_observations")
                try execute("DELETE FROM person_match_rules")
                try execute("DELETE FROM identities")
                try execute("DELETE FROM person_workspaces")
                try execute("DELETE FROM person_notes")
                try execute("DELETE FROM person_templates")
                try execute("DELETE FROM person_relationship_profiles")
                try execute("DELETE FROM people")

                for id in identityIDs {
                    try recordSyncTombstone(entityType: "identity", entityID: id, at: now)
                }
                for id in matchRuleIDs {
                    try recordSyncTombstone(entityType: "person_match_rule", entityID: id, at: now)
                }
                for id in personNoteIDs {
                    try recordSyncTombstone(entityType: "person_note", entityID: id, at: now)
                }
                for key in personWorkspaceKeys {
                    try recordSyncTombstone(entityType: "person_workspace", entityID: key, at: now)
                }
                for id in templatePersonIDs {
                    try recordSyncTombstone(entityType: "person_template", entityID: id, at: now)
                }
                for id in personIDs {
                    try recordSyncTombstone(entityType: "person", entityID: id, at: now)
                }
                return personIDs.count

            case .notes:
                let personalIDs = try readRows("SELECT id FROM personal_notes") { columnString($0, 0) }
                let personNoteIDs = try readRows("SELECT id FROM person_notes") { columnString($0, 0) }
                try execute("DELETE FROM personal_notes")
                try execute("DELETE FROM person_notes")
                for id in personalIDs {
                    try recordSyncTombstone(entityType: "personal_note", entityID: id, at: now)
                }
                for id in personNoteIDs {
                    try recordSyncTombstone(entityType: "person_note", entityID: id, at: now)
                }
                return personalIDs.count + personNoteIDs.count

            case .followUps:
                let affectedIDs = try readRows("""
                    SELECT observation_id FROM observation_work
                    WHERE due_at IS NOT NULL AND done = 0
                    """) { sqlite3_column_int64($0, 0) }
                try execute("UPDATE observation_work SET due_at = NULL, done = 0 WHERE due_at IS NOT NULL")
                try execute("DELETE FROM observation_work WHERE saved = 0 AND due_at IS NULL")
                for observationID in affectedIDs {
                    if let originDeviceID, !originDeviceID.isEmpty {
                        try bumpWorkflowVersion(for: observationID, originDeviceID: originDeviceID, at: now)
                    } else {
                        try execute("""
                            UPDATE sync_observation_links
                            SET workflow_version = workflow_version + 1, updated_at = max(updated_at, ?)
                            WHERE observation_id = ?
                            """, numbersFirst: [now], strings: [String(observationID)])
                    }
                }
                return affectedIDs.count
            }
        }

        let (_, integrityOK) = runMaintenanceAndIntegrityCheck()
        _ = try? storageUsageReport(
            databaseURL: databaseURL,
            auxiliaryDatabaseURLs: auxiliaryDatabaseURLs,
            mediaFileURLs: mediaFileURLs,
            at: now
        )
        return UserDataCleanupResult(
            category: category,
            removedCount: removedCount,
            integrityOK: integrityOK,
            completedAt: now
        )
    }

    private static func normalizedAppLabels(_ labels: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for raw in labels {
            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !cleaned.isEmpty, seen.insert(cleaned).inserted else { continue }
            result.append(cleaned)
        }
        return result
    }

    /// Deletes all observations staged in `_notifdex_cleanup_targets` in FK-safe order.
    private func deleteTargetObservationsInTransaction() throws -> Int {
        let removed = try scalar("SELECT count(*) FROM _notifdex_cleanup_targets")
        if removed > 0 {
            let childTables = [
                "person_observations",
                "observation_work",
                "hidden_observations",
                "read_observations",
                "flagged_observations",
                "person_match_exclusions",
                "observation_workspaces",
                "observation_calendar_links",
                "sync_observation_links"
            ]
            for table in childTables {
                try execute("DELETE FROM \(table) WHERE observation_id IN (SELECT id FROM _notifdex_cleanup_targets)")
            }
            try execute("DELETE FROM observations WHERE id IN (SELECT id FROM _notifdex_cleanup_targets)")
            // Remove ended capture runs that no longer own any observations or coverage gaps.
            try execute("""
                DELETE FROM capture_runs
                WHERE ended_at IS NOT NULL
                  AND NOT EXISTS (SELECT 1 FROM observations o WHERE o.run_id = capture_runs.id)
                  AND NOT EXISTS (SELECT 1 FROM coverage_gaps g WHERE g.run_id = capture_runs.id)
                """)
        }
        return removed
    }

    /// Reclaims existing SQLite freelist and WAL space via checkpoint + VACUUM without deleting any alerts.
    @discardableResult
    func compactDatabase(
        databaseURL: URL,
        auxiliaryDatabaseURLs: [URL] = [],
        mediaFileURLs: [URL] = [],
        at now: Double = Date().timeIntervalSince1970
    ) throws -> StorageCleanupResult {
        let beforeReport = try storageUsageReport(
            databaseURL: databaseURL,
            auxiliaryDatabaseURLs: auxiliaryDatabaseURLs,
            mediaFileURLs: mediaFileURLs,
            at: now
        )
        let (vacuumed, integrityOK) = runMaintenanceAndIntegrityCheck()
        let afterReport = try storageUsageReport(
            databaseURL: databaseURL,
            auxiliaryDatabaseURLs: auxiliaryDatabaseURLs,
            mediaFileURLs: mediaFileURLs,
            at: now
        )
        return StorageCleanupResult(
            period: .olderThan30Days,
            removedObservations: 0,
            preservedObservations: afterReport.observationCount,
            bytesBefore: beforeReport.totalBytes,
            bytesAfter: afterReport.totalBytes,
            reclaimedBytes: max(0, beforeReport.totalBytes - afterReport.totalBytes),
            vacuumPerformed: vacuumed,
            integrityOK: integrityOK,
            completedAt: now
        )
    }

    /// Runs `PRAGMA wal_checkpoint(<mode>)` and returns SQLite's `(busy, log, checkpointed)` counters.
    /// `busy == true` indicates an active reader snapshot prevented full WAL truncation.
    @discardableResult
    func checkpointWAL(mode: String = "TRUNCATE") -> WALCheckpointStatus? {
        let allowedModes: Set<String> = ["PASSIVE", "FULL", "RESTART", "TRUNCATE"]
        let safeMode = allowedModes.contains(mode.uppercased()) ? mode.uppercased() : "TRUNCATE"
        return (try? readRows("PRAGMA wal_checkpoint(\(safeMode))") { row in
            WALCheckpointStatus(
                busy: sqlite3_column_int(row, 0) != 0,
                logFrames: Int(sqlite3_column_int64(row, 1)),
                checkpointedFrames: Int(sqlite3_column_int64(row, 2))
            )
        })?.first
    }

    private func runMaintenanceAndIntegrityCheck() -> (vacuumPerformed: Bool, integrityOK: Bool) {
        // 1. Flush WAL into main DB file before VACUUM.
        _ = checkpointWAL(mode: "TRUNCATE")

        // 2. Run VACUUM outside any transaction to rebuild compact pages.
        var vacuumed = false
        do {
            try execute("VACUUM")
            vacuumed = true
        } catch {
            // If another connection briefly holds a lock, committed deletes remain safe and intact.
            vacuumed = false
        }

        // 3. Truncate the WAL generated by VACUUM so disk space actually shrinks immediately.
        _ = checkpointWAL(mode: "TRUNCATE")

        // 4. Verify database structural integrity.
        let checkRows = (try? readRows("PRAGMA quick_check") { columnString($0, 0) }) ?? []
        let integrityOK = checkRows == ["ok"]
        return (vacuumed, integrityOK)
    }
}
