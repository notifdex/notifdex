import Foundation
import NotifdexCore

public struct InboxPageAnchor: Equatable, Hashable, Sendable {
    public let capturedAt: Double
    public let id: Int64

    public init(capturedAt: Double, id: Int64) {
        self.capturedAt = capturedAt
        self.id = id
    }

    public init(item: HybridInboxItem) {
        self.capturedAt = item.primary.capturedAt
        self.id = item.primary.id
    }
}

public struct InboxPage: @unchecked Sendable {
    public let items: [HybridInboxItem]
    public let hasMore: Bool
    public let nextAnchor: InboxPageAnchor?
    public let unreadCount: Int
    public let appCounts: [String: Int]

    public init(
        items: [HybridInboxItem],
        hasMore: Bool,
        nextAnchor: InboxPageAnchor?,
        unreadCount: Int,
        appCounts: [String: Int]
    ) {
        self.items = items
        self.hasMore = hasMore
        self.nextAnchor = nextAnchor
        self.unreadCount = unreadCount
        self.appCounts = appCounts
    }
}

/// Async domain repository for Inbox feed queries, keyset pagination, scoped counts, triage mutations, and hide rules.
public final class InboxRepository: @unchecked Sendable {
    public static let defaultPageSize = 200

    private let coordinator: DatabaseCoordinator
    private let changeBus: StoreChangeBus

    public init(coordinator: DatabaseCoordinator, changeBus: StoreChangeBus) {
        self.coordinator = coordinator
        self.changeBus = changeBus
    }

    // MARK: - Queries

    public func fetchPage(
        scope: InboxQuery.Scope = .inbox(app: nil, saved: false),
        readFilter: InboxQuery.ReadFilter = .all,
        search: String = "",
        order: InboxQuery.Order = .newestFirst,
        limit: Int = InboxRepository.defaultPageSize,
        after anchor: InboxPageAnchor? = nil,
        includeUnreadCount: Bool = true
    ) async throws -> InboxPage {
        try await coordinator.read(domain: .inbox) { store in
            try Self.loadPage(
                from: store,
                scope: scope,
                readFilter: readFilter,
                search: search,
                order: order,
                limit: limit,
                after: anchor,
                includeUnreadCount: includeUnreadCount
            )
        }
    }

    public func fetchSnapshot(
        scope: InboxQuery.Scope = .inbox(app: nil, saved: false),
        readFilter: InboxQuery.ReadFilter = .all,
        search: String = "",
        order: InboxQuery.Order = .newestFirst,
        limit: Int = InboxRepository.defaultPageSize,
        includeUnreadCount: Bool = true
    ) async throws -> InboxSnapshot {
        let page = try await fetchPage(
            scope: scope,
            readFilter: readFilter,
            search: search,
            order: order,
            limit: limit,
            after: nil,
            includeUnreadCount: includeUnreadCount
        )
        return InboxSnapshot(
            items: page.items,
            hasMore: page.hasMore,
            unreadCount: page.unreadCount,
            appCounts: page.appCounts
        )
    }

    public func fetchCoreAppCounts() async throws -> [String: Int] {
        try await coordinator.read(domain: .inbox) { store in
            try store.countCollapsedByApp(
                matching: InboxQuery(scope: .inbox(app: nil, saved: false), readFilter: .all)
            )
        }
    }

    public func fetchEntry(id: Int64) async throws -> InboxEntry? {
        try await coordinator.read(domain: .inbox) { store in
            if let visible = try store.selectedInboxEntry(id, in: InboxQuery(scope: .inbox(app: nil, saved: false), limit: 1)) {
                return visible
            }
            return try store.selectedInboxEntry(id, in: InboxQuery(scope: .hidden(app: nil), limit: 1))
        }
    }

    public func fetchHideRules() async throws -> [InboxFilter] {
        try await coordinator.read(domain: .inbox) { store in
            try store.inboxFilters()
        }
    }

    public func fetchCustomHideRules() async throws -> [CustomHideRule] {
        try await coordinator.read(domain: .inbox) { store in
            try store.customHideRules()
        }
    }

    public func previewCustomHideRule(_ rule: CustomHideRule) async throws -> Int {
        try await coordinator.read(domain: .inbox) { store in
            try store.previewCustomHideRule(rule)
        }
    }

    public func previewCustomHideRuleDetails(
        _ rule: CustomHideRule,
        sampleLimit: Int = 3
    ) async throws -> CustomHideRulePreview {
        try await coordinator.read(domain: .inbox) { store in
            try store.previewCustomHideRuleDetails(rule, sampleLimit: sampleLimit)
        }
    }

    // MARK: - Triage Mutations

    @discardableResult
    public func setRead(_ ids: [Int64], read: Bool) async throws -> [Int64] {
        guard !ids.isEmpty else { return [] }
        let transitioned = try await coordinator.write { store, _ in
            try store.setReadReturningTransitioned(ids, read: read)
        }
        if !transitioned.isEmpty {
            changeBus.publish([.inbox])
        }
        return transitioned
    }

    @discardableResult
    public func markAllRead(
        scope: InboxQuery.Scope,
        search: String = "",
        excludeHidden: Bool = false
    ) async throws -> [Int64] {
        let transitioned = try await coordinator.write { store, _ in
            let query = InboxQuery(scope: scope, search: search, limit: 1, readFilter: .unread)
            return try store.markAllRead(matching: query, excludeHidden: excludeHidden)
        }
        if !transitioned.isEmpty {
            changeBus.publish([.inbox])
        }
        return transitioned
    }

    public func setFlag(_ ids: [Int64], flagged: Bool) async throws {
        guard !ids.isEmpty else { return }
        try await coordinator.write { store, _ in
            try store.setFlag(ids, flagged: flagged)
        }
        changeBus.publish([.inbox])
    }

    public func setSaved(_ ids: [Int64], saved: Bool) async throws {
        guard !ids.isEmpty else { return }
        try await coordinator.write { store, _ in
            try store.setSaved(ids, saved: saved)
        }
        changeBus.publish([.inbox])
    }

    public func hideAlerts(_ ids: [Int64]) async throws {
        guard !ids.isEmpty else { return }
        try await coordinator.write { store, _ in
            try store.hideAlerts(ids)
        }
        changeBus.publish([.inbox, .followUps])
    }

    public func restoreAlerts(_ ids: [Int64]) async throws {
        guard !ids.isEmpty else { return }
        try await coordinator.write { store, _ in
            try store.restoreAlerts(ids)
        }
        changeBus.publish([.inbox, .followUps])
    }

    @discardableResult
    public func deleteObservations(_ ids: [Int64]) async throws -> Int {
        guard !ids.isEmpty else { return 0 }
        let removed = try await coordinator.write { store, _ in
            try store.deleteObservations(ids)
        }
        changeBus.publish([.inbox, .followUps, .people])
        return removed
    }

    // MARK: - Follow-up & Linking Quick Actions

    public func scheduleFollowUp(_ id: Int64, dueAt: Double) async throws {
        try await coordinator.write { store, _ in
            try store.schedule(id, dueAt: dueAt)
        }
        changeBus.publish([.inbox, .followUps])
    }

    public func scheduleFollowUps(_ ids: [Int64], dueAt: Double) async throws {
        guard !ids.isEmpty else { return }
        try await coordinator.write { store, _ in
            try store.schedule(ids, dueAt: dueAt)
        }
        changeBus.publish([.inbox, .followUps])
    }

    public func completeFollowUps(_ ids: [Int64]) async throws {
        guard !ids.isEmpty else { return }
        try await coordinator.write { store, _ in
            try store.complete(ids)
        }
        changeBus.publish([.inbox, .followUps])
    }

    public func link(_ observationID: Int64, to personID: String?, rememberMatch: Bool = false) async throws {
        try await coordinator.write { store, _ in
            try store.link(observationID, to: personID)
            if rememberMatch, personID != nil {
                let preview = try store.previewPersonMatch(for: observationID)
                try store.confirmPersonMatch(preview, includeExisting: true)
            }
        }
        changeBus.publish([.inbox, .people])
    }

    // MARK: - Hide Rules

    @discardableResult
    public func addHideRules(_ matches: [InboxRuleMatch]) async throws -> [InboxRuleMatch] {
        guard !matches.isEmpty else { return [] }
        let added = try await coordinator.write { store, _ in
            try store.addHideRules(matches)
        }
        if !added.isEmpty {
            changeBus.publish([.inbox, .rules])
        }
        return added
    }

    public func setHideRuleEnabled(_ match: InboxRuleMatch, enabled: Bool) async throws {
        try await coordinator.write { store, _ in
            try store.setHideRuleEnabled(match, enabled: enabled)
        }
        changeBus.publish([.inbox, .rules])
    }

    public func removeHideRule(_ match: InboxRuleMatch) async throws {
        try await coordinator.write { store, _ in
            try store.removeHideRule(match)
        }
        changeBus.publish([.inbox, .rules])
    }

    public func removeHideRules(_ matches: [InboxRuleMatch]) async throws {
        guard !matches.isEmpty else { return }
        try await coordinator.write { store, _ in
            try store.removeHideRules(matches)
        }
        changeBus.publish([.inbox, .rules])
    }

    public func saveCustomHideRule(_ rule: CustomHideRule) async throws {
        try await coordinator.write { store, _ in
            try store.saveCustomHideRule(rule)
        }
        changeBus.publish([.inbox, .rules])
    }

    public func setCustomHideRuleEnabled(id: String, enabled: Bool) async throws {
        try await coordinator.write { store, _ in
            try store.setCustomHideRuleEnabled(id: id, enabled: enabled)
        }
        changeBus.publish([.inbox, .rules])
    }

    public func removeCustomHideRule(id: String) async throws {
        try await coordinator.write { store, _ in
            try store.removeCustomHideRule(id: id)
        }
        changeBus.publish([.inbox, .rules])
    }

    // MARK: - Device-Local Contacts Lookup Index

    public func replaceAppleContactsLookupIndex(
        contacts: [AppleContactRecord],
        authState: ContactsLookupAuthorizationState
    ) async throws {
        try await coordinator.write { store, _ in
            try store.replaceAppleContactsLookupIndex(contacts: contacts, authState: authState)
        }
        changeBus.publish([.inbox, .rules])
    }

    public func setAppleContactsLookupAuthState(
        _ authState: ContactsLookupAuthorizationState
    ) async throws {
        try await coordinator.write { store, _ in
            try store.setAppleContactsLookupAuthState(authState)
        }
        changeBus.publish([.inbox, .rules])
    }

    public func fetchAppleContactsLookupStatus() async throws -> ContactsLookupStatus {
        try await coordinator.read(domain: .inbox) { store in
            try store.appleContactsLookupStatus()
        }
    }

    // MARK: - Internal Pagination Helper

    static func scopeWithoutAppFilter(_ scope: InboxQuery.Scope) -> InboxQuery.Scope {
        switch scope {
        case .inbox(_, let saved):
            return .inbox(app: nil, saved: saved)
        case .flagged(_):
            return .flagged(app: nil)
        case .hidden(_):
            return .hidden(app: nil)
        case .person(let id):
            return .person(id)
        case .followUps:
            return .followUps
        }
    }

    static func appFilter(in scope: InboxQuery.Scope) -> String? {
        switch scope {
        case .inbox(let app, _), .flagged(let app), .hidden(let app):
            return app
        case .person, .followUps:
            return nil
        }
    }

    static func isItem(_ item: HybridInboxItem, after anchor: InboxPageAnchor, order: InboxQuery.Order) -> Bool {
        let ts = item.primary.capturedAt
        let id = item.primary.id
        switch order {
        case .newestFirst:
            if ts < anchor.capturedAt { return true }
            if ts == anchor.capturedAt { return id < anchor.id }
            return false
        case .oldestFirst:
            if ts > anchor.capturedAt { return true }
            if ts == anchor.capturedAt { return id > anchor.id }
            return false
        }
    }

    static func loadPage(
        from store: CaptureStore,
        scope: InboxQuery.Scope,
        readFilter: InboxQuery.ReadFilter,
        search: String,
        order: InboxQuery.Order,
        limit: Int,
        after anchor: InboxPageAnchor?,
        includeUnreadCount: Bool
    ) throws -> InboxPage {
        let pageLimit = max(1, limit)
        let items: [HybridInboxItem]
        let hasMore: Bool

        if let anchor {
            // Fetch collapsed items in deterministic order and slice strictly past the keyset anchor.
            var fetchLimit = max(pageLimit * 4, 400)
            var matched: [HybridInboxItem] = []
            while true {
                let query = InboxQuery(scope: scope, search: search, limit: fetchLimit, readFilter: readFilter, order: order)
                let batch = try store.collapsedInbox(query)
                matched = batch.filter { isItem($0, after: anchor, order: order) }
                if matched.count > pageLimit || batch.count < fetchLimit {
                    break
                }
                fetchLimit *= 2
            }
            hasMore = matched.count > pageLimit
            items = hasMore ? Array(matched.prefix(pageLimit)) : matched
        } else {
            let query = InboxQuery(scope: scope, search: search, limit: pageLimit + 1, readFilter: readFilter, order: order)
            let fetched = try store.collapsedInbox(query)
            hasMore = fetched.count > pageLimit
            items = hasMore ? Array(fetched.prefix(pageLimit)) : fetched
        }

        let appCountScope = scopeWithoutAppFilter(scope)
        let appCounts = try store.countCollapsedByApp(
            matching: InboxQuery(scope: appCountScope, search: search, readFilter: readFilter)
        )

        let unreadCount: Int
        if includeUnreadCount {
            if readFilter == .unread {
                if let app = appFilter(in: scope) {
                    unreadCount = appCounts[app] ?? 0
                } else {
                    unreadCount = appCounts.values.reduce(0, +)
                }
            } else {
                let unreadQuery = InboxQuery(scope: scope, search: search, limit: 1, readFilter: .unread)
                unreadCount = try store.countUnread(matching: unreadQuery, excludeHidden: false)
            }
        } else {
            unreadCount = 0
        }

        let nextAnchor = hasMore ? items.last.map(InboxPageAnchor.init(item:)) : nil
        return InboxPage(
            items: items,
            hasMore: hasMore,
            nextAnchor: nextAnchor,
            unreadCount: unreadCount,
            appCounts: appCounts
        )
    }
}
