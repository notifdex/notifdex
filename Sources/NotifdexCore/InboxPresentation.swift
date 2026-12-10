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
    public enum Order: Hashable {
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
