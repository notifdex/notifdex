import Foundation

/// Compact notification item serialized for the Apple Watch app and WidgetKit complications.
/// Strictly produced from visible (`excludeHidden: true`) alerts so hidden and Hide-Rule-matched
/// notifications never enter the Watch or App Group widget snapshot.
public struct WatchPulseAlert: Identifiable, Codable, Equatable, Sendable {
    public let id: Int64
    public let observationIDs: [Int64]
    public let app: String
    public let sender: String
    public let title: String
    public let preview: String
    public let capturedAt: Double
    public var isRead: Bool
    public var isFlagged: Bool
    public var isSaved: Bool
    public let isPerson: Bool
    public var dueAt: Double?
    public var isDone: Bool

    public var hasFollowUp: Bool {
        dueAt != nil && !isDone
    }

    public init(
        id: Int64,
        observationIDs: [Int64],
        app: String,
        sender: String,
        title: String,
        preview: String,
        capturedAt: Double,
        isRead: Bool = false,
        isFlagged: Bool = false,
        isSaved: Bool = false,
        isPerson: Bool = false,
        dueAt: Double? = nil,
        isDone: Bool = false
    ) {
        self.id = id
        self.observationIDs = observationIDs
        self.app = app
        self.sender = sender
        self.title = title
        self.preview = preview
        self.capturedAt = capturedAt
        self.isRead = isRead
        self.isFlagged = isFlagged
        self.isSaved = isSaved
        self.isPerson = isPerson
        self.dueAt = dueAt
        self.isDone = isDone
    }
}

/// Per-app unread volume for the watchOS Pulse breakdown (matches macOS Menu Bar typography).
public struct WatchAppUnreadBucket: Identifiable, Codable, Equatable, Sendable {
    public var id: String { app }
    public let app: String
    public let unreadCount: Int

    public init(app: String, unreadCount: Int) {
        self.app = app
        self.unreadCount = unreadCount
    }
}

/// Complete Watch Pulse snapshot shared between `NotifdexWatch` and `NotifdexWatchWidgets`
/// via the `group.com.notifdex.watch` App Group container.
public struct WatchPulseSnapshot: Codable, Equatable, Sendable {
    public static let appGroupIdentifier = "group.com.notifdex.watch"
    public static let userDefaultsKey = "notifdex_watch_pulse_snapshot_v1"

    public let unreadCount: Int
    public let todayCount: Int
    public let flaggedCount: Int
    public let savedCount: Int
    public let todayVisibleCount: Int
    public let hourlyBuckets: [Int]
    public let unreadByApp: [WatchAppUnreadBucket]
    public let unreadAlerts: [WatchPulseAlert]
    public let todayAlerts: [WatchPulseAlert]
    public let flaggedAlerts: [WatchPulseAlert]
    public let savedAlerts: [WatchPulseAlert]
    public let peopleAlerts: [WatchPulseAlert]
    public let generatedAt: Double

    public init(
        unreadCount: Int = 0,
        todayCount: Int = 0,
        flaggedCount: Int = 0,
        savedCount: Int = 0,
        todayVisibleCount: Int = 0,
        hourlyBuckets: [Int] = Array(repeating: 0, count: 12),
        unreadByApp: [WatchAppUnreadBucket] = [],
        unreadAlerts: [WatchPulseAlert] = [],
        todayAlerts: [WatchPulseAlert] = [],
        flaggedAlerts: [WatchPulseAlert] = [],
        savedAlerts: [WatchPulseAlert] = [],
        peopleAlerts: [WatchPulseAlert] = [],
        generatedAt: Double = Date().timeIntervalSince1970
    ) {
        self.unreadCount = unreadCount
        self.todayCount = todayCount
        self.flaggedCount = flaggedCount
        self.savedCount = savedCount
        self.todayVisibleCount = todayVisibleCount
        self.hourlyBuckets = hourlyBuckets
        self.unreadByApp = unreadByApp
        self.unreadAlerts = unreadAlerts
        self.todayAlerts = todayAlerts
        self.flaggedAlerts = flaggedAlerts
        self.savedAlerts = savedAlerts
        self.peopleAlerts = peopleAlerts
        self.generatedAt = generatedAt
    }

    /// Stable digest key used to coalesce `WidgetCenter.shared.reloadAllTimelines()` calls
    /// so complications stay within watchOS daily reload budgets.
    public var widgetChangeKey: String {
        let latestID = unreadAlerts.first?.id ?? 0
        let topSummary = unreadByApp.prefix(3).map { "\($0.app):\($0.unreadCount)" }.joined(separator: ",")
        let buckets = hourlyBuckets.map(String.init).joined(separator: ",")
        return "\(unreadCount)|\(todayCount)|\(flaggedCount)|\(savedCount)|\(latestID)|\(topSummary)|\(buckets)"
    }

    /// Plain-text summary line matching macOS Menu Bar typography (e.g. `"Messages 4 · Gmail 3 · WhatsApp 3"`).
    public func compactAppSummary(limit: Int = 3) -> String {
        let parts = unreadByApp.prefix(max(1, limit)).map { "\($0.app) \($0.unreadCount)" }
        return parts.isEmpty ? "All caught up" : parts.joined(separator: " · ")
    }

    /// Finds the latest copy of an alert across all watch queues.
    public func alert(withID id: Int64) -> WatchPulseAlert? {
        unreadAlerts.first(where: { $0.id == id })
            ?? todayAlerts.first(where: { $0.id == id })
            ?? flaggedAlerts.first(where: { $0.id == id })
            ?? savedAlerts.first(where: { $0.id == id })
            ?? peopleAlerts.first(where: { $0.id == id })
    }

    public static func saveToAppGroup(_ snapshot: WatchPulseSnapshot, suiteName: String = appGroupIdentifier) {
        guard let defaults = UserDefaults(suiteName: suiteName),
              let data = try? JSONEncoder().encode(snapshot) else {
            return
        }
        defaults.set(data, forKey: userDefaultsKey)
    }

    public static func loadFromAppGroup(suiteName: String = appGroupIdentifier) -> WatchPulseSnapshot? {
        guard let defaults = UserDefaults(suiteName: suiteName),
              let data = defaults.data(forKey: userDefaultsKey) else {
            return nil
        }
        return try? JSONDecoder().decode(WatchPulseSnapshot.self, from: data)
    }
}

public extension CaptureStore {
    /// Builds a Watch Pulse snapshot strictly excluding hidden and Hide-Rule-matched alerts.
    func watchPulseSnapshot(
        now: Date = Date(),
        unreadLimit: Int = 50,
        appLimit: Int = 6,
        calendar: Calendar = .current
    ) throws -> WatchPulseSnapshot {
        let menuSnapshot = try menuBarSnapshot(now: now, recentLimit: 8, topAppLimit: appLimit, calendar: calendar)
        let effectiveUnreadLimit = max(1, unreadLimit)
        let appUnreadCounts = try countCollapsedByApp(
            matching: InboxQuery(scope: .inbox(app: nil, saved: false), readFilter: .unread),
            excludeHidden: true
        )
        let totalUnreadCount = appUnreadCounts.values.reduce(0, +)
        let totalOpenFollowUpsCount = try countCollapsed(
            matching: InboxQuery(scope: .followUps),
            excludeHidden: true
        )
        let totalSavedCount = try countCollapsed(
            matching: InboxQuery(scope: .inbox(app: nil, saved: true)),
            excludeHidden: true
        )
        let unreadItems = try collapsedInbox(
            InboxQuery(scope: .inbox(app: nil, saved: false), limit: effectiveUnreadLimit, readFilter: .unread, order: .newestFirst),
            excludeHidden: true
        )
        let followUpItems = try collapsedInbox(
            InboxQuery(scope: .followUps, limit: 40),
            excludeHidden: true
        )
        let flaggedItems = try collapsedInbox(
            InboxQuery(scope: .flagged(app: nil), limit: 40),
            excludeHidden: true
        )
        let savedItems = try collapsedInbox(
            InboxQuery(scope: .inbox(app: nil, saved: true), limit: 40),
            excludeHidden: true
        )
        let recentVisibleItems = try collapsedInbox(
            InboxQuery(scope: .inbox(app: nil, saved: false), limit: 150, readFilter: .all, order: .newestFirst),
            excludeHidden: true
        )

        let unreadByApp = appUnreadCounts
            .map { WatchAppUnreadBucket(app: $0.key, unreadCount: $0.value) }
            .sorted { lhs, rhs in
                if lhs.unreadCount != rhs.unreadCount { return lhs.unreadCount > rhs.unreadCount }
                return lhs.app.localizedCaseInsensitiveCompare(rhs.app) == .orderedAscending
            }
            .prefix(max(1, appLimit))

        let mapItem: (HybridInboxItem) -> WatchPulseAlert = { item in
            let entry = item.primary
            let sender: String
            if !entry.personName.isEmpty {
                sender = entry.personName
            } else if !entry.title.isEmpty {
                sender = entry.title
            } else {
                sender = entry.app
            }

            let trimmedBody = entry.body.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedSubtitle = entry.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let preview = !trimmedBody.isEmpty ? trimmedBody : (!trimmedSubtitle.isEmpty ? trimmedSubtitle : entry.title)

            return WatchPulseAlert(
                id: entry.id,
                observationIDs: item.observationIDs,
                app: entry.app,
                sender: sender,
                title: entry.title,
                preview: preview,
                capturedAt: entry.capturedAt,
                isRead: entry.isRead,
                isFlagged: entry.isFlagged,
                isSaved: entry.saved,
                isPerson: entry.personID != nil,
                dueAt: entry.dueAt,
                isDone: entry.done
            )
        }

        let openFollowUps = followUpItems.filter { !$0.primary.done && $0.primary.dueAt != nil }
        let peopleItems = recentVisibleItems.filter { $0.primary.personID != nil }.prefix(40)

        return WatchPulseSnapshot(
            unreadCount: totalUnreadCount,
            todayCount: totalOpenFollowUpsCount,
            flaggedCount: menuSnapshot.counts.flagged,
            savedCount: totalSavedCount,
            todayVisibleCount: menuSnapshot.todayVisibleCount,
            hourlyBuckets: menuSnapshot.hourlyBuckets,
            unreadByApp: Array(unreadByApp),
            unreadAlerts: unreadItems.prefix(effectiveUnreadLimit).map(mapItem),
            todayAlerts: openFollowUps.prefix(40).map(mapItem),
            flaggedAlerts: flaggedItems.prefix(40).map(mapItem),
            savedAlerts: savedItems.prefix(40).map(mapItem),
            peopleAlerts: peopleItems.map(mapItem),
            generatedAt: now.timeIntervalSince1970
        )
    }
}

/// Visual iCloud status badge derived deterministically from `WatchSyncState`
/// so bypassed or failed syncs can never display a healthy green iCloud icon.
/// Mirrors `BadgeState` in `spec/MobileCloudKitSync.tla`.
public enum WatchSyncBadgeKind: Equatable, Sendable {
    case neutral
    case healthy
    case warning
    case bypassed
}

/// Mutually exclusive lifecycle phases for Apple Watch CloudKit sync.
/// Mirrors `SyncPhases` in `spec/MobileCloudKitSync.tla`.
public enum WatchSyncPhase: Equatable, Sendable {
    case idle
    case syncing
    case synced(Date)
    case localPreview(String)
    case failed(String)
}

/// Pure, single-flight Watch sync state machine shared between `NotifdexWatch` and tests.
/// Corresponds 1-to-1 with `spec/MobileCloudKitSync.tla`.
public struct WatchSyncState: Equatable, Sendable {
    public private(set) var phase: WatchSyncPhase
    public private(set) var lastSyncedAt: Date?

    public init(phase: WatchSyncPhase = .idle, lastSyncedAt: Date? = nil) {
        self.phase = phase
        if case .synced(let date) = phase {
            self.lastSyncedAt = date
        } else {
            self.lastSyncedAt = lastSyncedAt
        }
    }

    public var isSyncing: Bool {
        if case .syncing = phase { return true }
        return false
    }

    public var syncError: String? {
        if case .failed(let message) = phase {
            return message
        }
        return nil
    }

    public var syncStatusMessage: String {
        switch phase {
        case .idle:
            return "iCloud Sync"
        case .syncing:
            return "Syncing iCloud…"
        case .synced:
            return "Synced"
        case .localPreview(let reason):
            return reason.isEmpty ? "Local preview" : reason
        case .failed:
            return "Sync paused"
        }
    }

    public var badgeKind: WatchSyncBadgeKind {
        switch phase {
        case .synced:
            return .healthy
        case .failed:
            return .warning
        case .localPreview:
            return .bypassed
        case .syncing:
            return lastSyncedAt != nil ? .healthy : .neutral
        case .idle:
            return lastSyncedAt != nil ? .healthy : .neutral
        }
    }

    /// Always returns a non-empty status string for the Watch footer under `Refresh Now`.
    public func footerText(relativeTo now: Date = Date()) -> String {
        if let error = syncError, !error.isEmpty {
            return error
        }
        if case .localPreview(let reason) = phase {
            return reason.isEmpty ? "Local preview" : reason
        }
        if let syncedAt = lastSyncedAt {
            return "Synced \(RelativeTimeFormat.elapsed(since: syncedAt, now: now))"
        }
        return syncStatusMessage
    }

    /// Enforces single-flight sync execution (`BeginSync` in `spec/MobileCloudKitSync.tla`).
    @discardableResult
    public mutating func beginSync() -> Bool {
        guard !isSyncing else { return false }
        phase = .syncing
        return true
    }

    public mutating func finishSynced(at date: Date) {
        lastSyncedAt = date
        phase = .synced(date)
    }

    public mutating func finishLocalPreview(reason: String = "Local preview") {
        phase = .localPreview(reason.isEmpty ? "Local preview" : reason)
    }

    public mutating func finishFailed(error: String) {
        let trimmed = error.trimmingCharacters(in: .whitespacesAndNewlines)
        phase = .failed(trimmed.isEmpty ? "Sync paused" : trimmed)
    }
}
