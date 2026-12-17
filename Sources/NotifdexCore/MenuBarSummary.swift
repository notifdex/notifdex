import Foundation

public enum MenuBarReadoutMode: String, CaseIterable, Identifiable, Sendable {
    case count
    case dot

    public var id: Self { self }

    public var title: String {
        switch self {
        case .count: "Count"
        case .dot: "Status Dot"
        }
    }
}

public enum MenuBarCounterMetric: String, CaseIterable, Identifiable, Sendable {
    case unread
    case today
    case flagged

    public var id: Self { self }

    public var title: String {
        switch self {
        case .unread: "Unread"
        case .today: "Today"
        case .flagged: "Flagged"
        }
    }
}

public enum AppColorSchemePreference: String, CaseIterable, Identifiable, Sendable {
    case auto
    case light
    case dark

    public var id: Self { self }

    public var title: String {
        switch self {
        case .auto: "Auto"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

public struct MenuBarPreferences: Equatable, Sendable {
    public var readoutMode: MenuBarReadoutMode
    public var counterMetric: MenuBarCounterMetric
    public var colorScheme: AppColorSchemePreference
    public var hidePreviews: Bool

    public init(
        readoutMode: MenuBarReadoutMode = .count,
        counterMetric: MenuBarCounterMetric = .unread,
        colorScheme: AppColorSchemePreference = .auto,
        hidePreviews: Bool = false
    ) {
        self.readoutMode = readoutMode
        self.counterMetric = counterMetric
        self.colorScheme = colorScheme
        self.hidePreviews = hidePreviews
    }

    public static func restored(
        readoutRaw: String?,
        counterMetricRaw: String?,
        colorSchemeRaw: String?,
        hidePreviews: Bool
    ) -> MenuBarPreferences {
        MenuBarPreferences(
            readoutMode: readoutRaw.flatMap(MenuBarReadoutMode.init(rawValue:)) ?? .count,
            counterMetric: counterMetricRaw.flatMap(MenuBarCounterMetric.init(rawValue:)) ?? .unread,
            colorScheme: colorSchemeRaw.flatMap(AppColorSchemePreference.init(rawValue:)) ?? .auto,
            hidePreviews: hidePreviews
        )
    }
}

public enum MenuBarHealthSeverity: Equatable, Sendable {
    case healthy
    case warning
    case error
}

public struct MenuBarCounts: Equatable, Sendable {
    public let unread: Int
    public let today: Int
    public let flagged: Int

    public init(unread: Int = 0, today: Int = 0, flagged: Int = 0) {
        self.unread = unread
        self.today = today
        self.flagged = flagged
    }

    public func value(for metric: MenuBarCounterMetric) -> Int {
        switch metric {
        case .unread: unread
        case .today: today
        case .flagged: flagged
        }
    }
}

public enum MenuBarReadout: Equatable, Sendable {
    public static let maxDisplayedCount = 99

    case count(Int, degraded: MenuBarHealthSeverity?)
    case privateLock(degraded: MenuBarHealthSeverity?)
    case dot(active: Bool, degraded: MenuBarHealthSeverity?)

    public static func formattedCount(_ value: Int) -> String {
        let clamped = max(0, value)
        return clamped > maxDisplayedCount ? "\(maxDisplayedCount)+" : "\(clamped)"
    }

    public var formattedCount: String? {
        switch self {
        case .count(let value, _):
            return Self.formattedCount(value)
        case .privateLock, .dot:
            return nil
        }
    }

    public static func resolve(
        preferences: MenuBarPreferences,
        counts: MenuBarCounts,
        healthSeverity: MenuBarHealthSeverity
    ) -> MenuBarReadout {
        let degraded: MenuBarHealthSeverity? = healthSeverity == .healthy ? nil : healthSeverity
        let value = counts.value(for: preferences.counterMetric)
        switch preferences.readoutMode {
        case .count:
            if preferences.hidePreviews {
                return .privateLock(degraded: degraded)
            }
            return .count(value, degraded: degraded)
        case .dot:
            return .dot(active: !preferences.hidePreviews && value > 0, degraded: degraded)
        }
    }
}

public struct MenuBarHealthVisibility: Equatable, Sendable {
    public let syncPaired: Bool
    public let hasSyncedBefore: Bool
    public let hasSyncError: Bool
    public let hasObservedIPhoneForwarding: Bool
    public let agentAccessEnabled: Bool

    public init(
        syncPaired: Bool,
        hasSyncedBefore: Bool,
        hasSyncError: Bool,
        hasObservedIPhoneForwarding: Bool,
        agentAccessEnabled: Bool
    ) {
        self.syncPaired = syncPaired
        self.hasSyncedBefore = hasSyncedBefore
        self.hasSyncError = hasSyncError
        self.hasObservedIPhoneForwarding = hasObservedIPhoneForwarding
        self.agentAccessEnabled = agentAccessEnabled
    }

    public var showICloudSync: Bool {
        syncPaired || hasSyncedBefore || hasSyncError
    }

    public var showIPhoneForwarding: Bool {
        hasObservedIPhoneForwarding || syncPaired
    }

    public var showMCPAgent: Bool {
        agentAccessEnabled
    }

    public var visibleRowCount: Int {
        1 + (showICloudSync ? 1 : 0) + (showIPhoneForwarding ? 1 : 0) + (showMCPAgent ? 1 : 0)
    }
}

public struct MenuBarAlertItem: Identifiable, Equatable, Sendable {
    public let id: Int64
    public let observationIDs: [Int64]
    public let app: String
    public let title: String
    public let subtitle: String
    public let body: String
    public let capturedAt: Double
    public let isRead: Bool
    public let isFlagged: Bool
    public let personID: String?
    public let personName: String

    public init(
        id: Int64,
        observationIDs: [Int64]? = nil,
        app: String,
        title: String,
        subtitle: String,
        body: String,
        capturedAt: Double,
        isRead: Bool,
        isFlagged: Bool,
        personID: String?,
        personName: String
    ) {
        self.id = id
        self.observationIDs = observationIDs ?? [id]
        self.app = app
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.capturedAt = capturedAt
        self.isRead = isRead
        self.isFlagged = isFlagged
        self.personID = personID
        self.personName = personName
    }

    public func displaySender(maskPreviews: Bool) -> String {
        if maskPreviews { return app }
        if !personName.isEmpty { return personName }
        if !title.isEmpty { return title }
        return app
    }

    public func displayPreview(maskPreviews: Bool) -> String {
        if maskPreviews { return "Message preview hidden" }
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBody.isEmpty { return trimmedBody }
        let trimmedSubtitle = subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSubtitle.isEmpty { return trimmedSubtitle }
        return title
    }
}

public struct MenuBarAppVolume: Identifiable, Equatable, Sendable {
    public var id: String { app }
    public let app: String
    public let count: Int

    public init(app: String, count: Int) {
        self.app = app
        self.count = count
    }
}

public struct MenuBarSnapshot: Equatable, Sendable {
    public let counts: MenuBarCounts
    public let recentAlerts: [MenuBarAlertItem]
    public let hourlyBuckets: [Int]
    public let topAppsToday: [MenuBarAppVolume]
    public let todayVisibleCount: Int

    public init(
        counts: MenuBarCounts = MenuBarCounts(),
        recentAlerts: [MenuBarAlertItem] = [],
        hourlyBuckets: [Int] = Array(repeating: 0, count: 12),
        topAppsToday: [MenuBarAppVolume] = [],
        todayVisibleCount: Int = 0
    ) {
        self.counts = counts
        self.recentAlerts = recentAlerts
        self.hourlyBuckets = hourlyBuckets
        self.topAppsToday = topAppsToday
        self.todayVisibleCount = todayVisibleCount
    }
}

public extension CaptureStore {
    func menuBarCounts(now: Date = Date(), calendar: Calendar = .current) throws -> MenuBarCounts {
        let unreadItems = try collapsedInbox(
            InboxQuery(scope: .inbox(app: nil, saved: false), limit: 1000, readFilter: .unread),
            excludeHidden: true
        )
        let flaggedItems = try collapsedInbox(
            InboxQuery(scope: .flagged(app: nil), limit: 1000),
            excludeHidden: true
        )
        let followUpItems = try collapsedInbox(
            InboxQuery(scope: .followUps, limit: 1000),
            excludeHidden: true
        )
        let endOfToday = Self.endOfDayTimestamp(for: now, calendar: calendar)
        let todayCount = followUpItems.reduce(into: 0) { count, item in
            let entry = item.primary
            if !entry.done, let dueAt = entry.dueAt, dueAt <= endOfToday {
                count += 1
            }
        }
        return MenuBarCounts(
            unread: unreadItems.count,
            today: todayCount,
            flagged: flaggedItems.count
        )
    }

    func menuBarSnapshot(
        now: Date = Date(),
        recentLimit: Int = 8,
        topAppLimit: Int = 4,
        calendar: Calendar = .current
    ) throws -> MenuBarSnapshot {
        let counts = try menuBarCounts(now: now, calendar: calendar)
        let visibleItems = try collapsedInbox(
            InboxQuery(scope: .inbox(app: nil, saved: false), limit: 500, readFilter: .all, order: .newestFirst),
            excludeHidden: true
        )

        let recentAlerts = visibleItems.prefix(max(1, recentLimit)).map { item -> MenuBarAlertItem in
            let entry = item.primary
            return MenuBarAlertItem(
                id: entry.id,
                observationIDs: item.observationIDs,
                app: entry.app,
                title: entry.title,
                subtitle: entry.subtitle,
                body: entry.body,
                capturedAt: entry.capturedAt,
                isRead: entry.isRead,
                isFlagged: entry.isFlagged,
                personID: entry.personID,
                personName: entry.personName
            )
        }

        let nowTs = now.timeIntervalSince1970
        let twelveHoursAgo = nowTs - 12 * 3600
        var hourlyBuckets = Array(repeating: 0, count: 12)
        let startOfToday = calendar.startOfDay(for: now).timeIntervalSince1970
        var appCounts: [String: Int] = [:]
        var todayVisibleCount = 0

        for item in visibleItems {
            let entry = item.primary
            let ts = entry.capturedAt
            if ts >= twelveHoursAgo && ts <= nowTs {
                let hoursAgo = Int((nowTs - ts) / 3600)
                let index = max(0, min(11, 11 - hoursAgo))
                hourlyBuckets[index] += 1
            }
            if ts >= startOfToday {
                todayVisibleCount += 1
                appCounts[entry.app, default: 0] += 1
            }
        }

        let topAppsToday = appCounts
            .map { MenuBarAppVolume(app: $0.key, count: $0.value) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.app.localizedCaseInsensitiveCompare(rhs.app) == .orderedAscending
            }
            .prefix(max(1, topAppLimit))

        return MenuBarSnapshot(
            counts: counts,
            recentAlerts: Array(recentAlerts),
            hourlyBuckets: hourlyBuckets,
            topAppsToday: Array(topAppsToday),
            todayVisibleCount: todayVisibleCount
        )
    }

    @discardableResult
    func markAllMenuBarUnreadRead() throws -> [Int64] {
        try markAllRead(
            matching: InboxQuery(scope: .inbox(app: nil, saved: false), readFilter: .unread),
            excludeHidden: true
        )
    }

    private static func endOfDayTimestamp(for date: Date, calendar: Calendar) -> Double {
        let start = calendar.startOfDay(for: date)
        let nextDay = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        return nextDay.timeIntervalSince1970 - 0.001
    }
}
