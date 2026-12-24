import Foundation

public extension InboxEntry {
    /// Trimmed display name for the linked person, or `nil` when unlinked or blank.
    ///
    /// Always returns the linked person's name even when `title` matches `personName`,
    /// so notification rows on macOS and iOS show a consistent linked-contact indicator.
    var linkedPersonDisplayName: String? {
        guard personID != nil else { return nil }
        let trimmed = personName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

public struct InboxPresentation {
    public enum Order: String, Hashable, Sendable {
        case recent
        case byApp
    }

    public struct Section {
        public let app: String?
        public let rows: [InboxEntry]
        public let expanded: Bool

        public var disclosureAccessibilityLabel: String {
            app ?? "Alerts"
        }

        public var disclosureAccessibilityValue: String {
            let state = expanded ? "Expanded" : "Collapsed"
            let countLabel = rows.count == 1 ? "1 alert" : "\(rows.count) alerts"
            return "\(state), \(countLabel)"
        }

        public var disclosureAccessibilityHint: String {
            let name = app ?? "alerts"
            return expanded ? "Collapses \(name) alerts" : "Expands \(name) alerts"
        }
    }

    public var order: Order
    private var collapsedApps: Set<String> = []

    public init(order: Order = .recent) { self.order = order }

    public mutating func toggle(_ app: String) {
        if collapsedApps.remove(app) == nil { collapsedApps.insert(app) }
    }

    public mutating func expandAll() {
        collapsedApps.removeAll()
    }

    public mutating func collapseAll(apps: [String]) {
        collapsedApps.formUnion(apps)
    }

    public var hasCollapsedApps: Bool {
        !collapsedApps.isEmpty
    }

    public func isExpanded(_ app: String) -> Bool {
        order == .recent || !collapsedApps.contains(app)
    }

    /// Keep the selected capture order within each app section.
    public func sections(for rows: [InboxEntry]) -> [Section] {
        guard !rows.isEmpty else { return [] }
        if order == .recent { return [Section(app: nil, rows: rows, expanded: true)] }
        let groups = Dictionary(grouping: rows, by: \.app)
        return groups.keys.sorted().compactMap { app in
            groups[app].map { Section(app: app, rows: $0, expanded: isExpanded(app)) }
        }
    }
}

/// Persisted group-by and sort-direction preferences for alert lists (Inbox and Today).
public struct AlertListSortPreferences: Equatable, Sendable {
    public static let inboxGroupKey = "notifdex.inbox.groupOrder"
    public static let inboxSortKey = "notifdex.inbox.sortOrder"
    public static let todayGroupKey = "notifdex.today.groupOrder"
    public static let todaySortKey = "notifdex.today.sortOrder"

    public static let inboxDefault = AlertListSortPreferences(groupOrder: .recent, sortOrder: .newestFirst)
    public static let todayDefault = AlertListSortPreferences(groupOrder: .recent, sortOrder: .oldestFirst)

    public var groupOrder: InboxPresentation.Order
    public var sortOrder: InboxQuery.Order

    public init(groupOrder: InboxPresentation.Order, sortOrder: InboxQuery.Order) {
        self.groupOrder = groupOrder
        self.sortOrder = sortOrder
    }

    public static func load(
        from defaults: UserDefaults,
        groupKey: String,
        sortKey: String,
        fallback: AlertListSortPreferences
    ) -> AlertListSortPreferences {
        let groupOrder = defaults.string(forKey: groupKey)
            .flatMap(InboxPresentation.Order.init(rawValue:)) ?? fallback.groupOrder
        let sortOrder = defaults.string(forKey: sortKey)
            .flatMap(InboxQuery.Order.init(rawValue:)) ?? fallback.sortOrder
        return AlertListSortPreferences(groupOrder: groupOrder, sortOrder: sortOrder)
    }

    public func save(to defaults: UserDefaults, groupKey: String, sortKey: String) {
        defaults.set(groupOrder.rawValue, forKey: groupKey)
        defaults.set(sortOrder.rawValue, forKey: sortKey)
    }

    public static func loadInbox(from defaults: UserDefaults) -> AlertListSortPreferences {
        load(from: defaults, groupKey: inboxGroupKey, sortKey: inboxSortKey, fallback: inboxDefault)
    }

    public func saveInbox(to defaults: UserDefaults) {
        save(to: defaults, groupKey: Self.inboxGroupKey, sortKey: Self.inboxSortKey)
    }

    public static func loadToday(from defaults: UserDefaults) -> AlertListSortPreferences {
        load(from: defaults, groupKey: todayGroupKey, sortKey: todaySortKey, fallback: todayDefault)
    }

    public func saveToday(to defaults: UserDefaults) {
        save(to: defaults, groupKey: Self.todayGroupKey, sortKey: Self.todaySortKey)
    }
}

/// Pure scroll-suppression and hover-intent gate for list rows and section headers.
///
/// Safety invariants:
/// - `isScrolling => !isHovered && pendingToken == nil` (fast scrolling never mounts row action menus).
/// - Stale or cancelled timer tokens never activate hover.
/// - Pointer exit clears `isHovered` and cancels any pending hover intent immediately.
public struct InboxHoverGate: Equatable {
    public static let hoverIntentDelaySeconds: Double = 0.10
    public static let scrollSettleDelaySeconds: Double = 0.15

    public private(set) var isScrolling: Bool
    public private(set) var isHovered: Bool = false
    public private(set) var pendingToken: UInt64? = nil
    private var nextToken: UInt64 = 1

    public init(isScrolling: Bool = false) {
        self.isScrolling = isScrolling
    }

    /// Records pointer entry. Returns a scheduling token when hover intent should be timed,
    /// or `nil` when scrolling suppresses hover or the row is already hovered.
    @discardableResult
    public mutating func pointerEntered() -> UInt64? {
        pendingToken = nil
        guard !isScrolling else {
            isHovered = false
            return nil
        }
        guard !isHovered else { return nil }
        let token = nextToken
        nextToken &+= 1
        pendingToken = token
        return token
    }

    /// Records pointer exit or row disappearance, clearing hover and any pending timer.
    public mutating func pointerExited() {
        pendingToken = nil
        isHovered = false
    }

    /// Records the start of live scrolling, immediately suppressing hover and cancelling timers.
    public mutating func scrollStarted() {
        isScrolling = true
        pendingToken = nil
        isHovered = false
    }

    /// Records that scrolling and momentum settle have completed.
    public mutating func scrollSettled() {
        isScrolling = false
    }

    /// Fires a previously scheduled hover-intent token. Returns `true` iff hover activated.
    @discardableResult
    public mutating func hoverIntentFired(token: UInt64) -> Bool {
        guard !isScrolling, pendingToken == token else { return false }
        pendingToken = nil
        isHovered = true
        return true
    }
}

/// Pure hysteresis state for the Inbox "Back to top" floating button so scroll
/// listeners only publish when visibility actually changes.
public struct InboxScrollToTopState: Equatable {
    public static let showThreshold: Double = 240
    public static let hideThreshold: Double = 80

    public private(set) var isVisible: Bool = false

    public init(isVisible: Bool = false) {
        self.isVisible = isVisible
    }

    /// Updates visibility from the current vertical scroll offset (in points).
    /// Returns `true` iff `isVisible` changed.
    @discardableResult
    public mutating func update(offsetY: Double) -> Bool {
        let clamped = max(0, offsetY)
        let next: Bool
        if isVisible {
            next = clamped > Self.hideThreshold
        } else {
            next = clamped >= Self.showThreshold
        }
        guard next != isVisible else { return false }
        isVisible = next
        return true
    }

    /// Immediately hides the button (e.g., after jumping to top or switching tabs).
    public mutating func reset() {
        isVisible = false
    }
}
