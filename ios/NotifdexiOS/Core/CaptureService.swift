import Foundation
import NotifdexCore
import SQLite3

public extension Notification.Name {
    static let notifdexCaptureStoreDidChange = Notification.Name("com.notifdex.ios.captureStoreDidChange")
}

public struct AppReloadSnapshot: @unchecked Sendable {
    public let settings: CaptureSettingsState
    public let stats: CaptureStats
    public let coreAppCounts: [String: Int]
    public let scopedAppCounts: [String: Int]
    public let people: [PersonRecord]
    public let workspaces: [WorkspaceRecord]
    public let identitiesByPerson: [String: [PersonIdentity]]
    public let relationshipSnapshot: RelationshipNetworkSnapshot
    public let workspaceIDsByPerson: [String: Set<String>]
    public let allFollowUpsCount: Int
    public let todayFollowUpCountsByWorkspace: [String: Int]
    public let followUps: [HybridInboxItem]
    public let resolvedTodayWorkspaceID: String?
    public let personalNotes: [PersonalNote]
    public let noteFolders: [NoteFolder]
    public let hideRules: [InboxFilter]
    public let customHideRules: [CustomHideRule]
    public let executionLogs: [IntentExecutionLogEntry]
    public let isSyncPaired: Bool
    public let autoSyncEnabled: Bool
    public let syncDevices: [SyncDeviceRecord]
    public let localPrunedBefore: Double?
    public let hybridItems: [HybridInboxItem]
    public let hasMoreInboxItems: Bool
    public let scopedUnreadCount: Int
    public let frequentUnlinkedSenders: [FrequentUnlinkedSender]
    public let appleContactsSyncStatus: AppleContactsSyncStatus
}

public struct InboxSnapshot: @unchecked Sendable {
    public let items: [HybridInboxItem]
    public let hasMore: Bool
    public let unreadCount: Int
    public let appCounts: [String: Int]
}

/// Authoritative capture & workflow service shared by `CaptureNotificationIntent` and the SwiftUI app.
/// Mirrors `spec/IOSCapture.tla` and `spec/HybridSync.tla`, backed by shared `NotifdexCore.CaptureStore`.
public final class CaptureService: @unchecked Sendable {
    private static let sharedLock = NSLock()
    private static var cachedShared: CaptureService?

    /// Resolves and caches the process-wide `CaptureService` without crashing on transient
    /// initialization failures (e.g. device locked before first unlock or `SQLITE_BUSY`).
    /// Failed attempts are not cached so subsequent Shortcuts invocations can recover cleanly.
    public static func resolveShared() throws -> CaptureService {
        sharedLock.lock()
        defer { sharedLock.unlock() }
        if let existing = cachedShared {
            return existing
        }
        let legacyURL = try CaptureService.defaultDatabaseURL()
        let coreURL = try CaptureService.defaultCoreDatabaseURL()
        let legacyStore = try NotificationStore(databaseURL: legacyURL)
        let coreStore = try CaptureStore(path: coreURL.path)
        let created = CaptureService(store: legacyStore, coreStore: coreStore, coreDatabaseURL: coreURL)
        cachedShared = created
        return created
    }

    public static var shared: CaptureService {
        do {
            return try resolveShared()
        } catch {
            fatalError("NDX-IOS-STORE-001")
        }
    }

    public let store: NotificationStore
    public let coreStore: CaptureStore
    public let coreDatabaseURL: URL
    /// Dedicated high-priority serial queue for Shortcuts notification ingestion so live captures
    /// never wait behind heavy UI snapshot queries or database maintenance on `ingestQueue`.
    private let captureQueue = DispatchQueue(label: "com.notifdex.ios.capture", qos: .userInitiated)
    private let ingestQueue = DispatchQueue(label: "com.notifdex.ios.ingest", qos: .userInitiated)

    public init(store: NotificationStore, coreStore: CaptureStore? = nil, coreDatabaseURL: URL? = nil) {
        self.store = store
        let resolvedCoreURL = coreDatabaseURL ?? store.databaseURL
            .deletingLastPathComponent()
            .appendingPathComponent("notifdex-core.db")
        self.coreDatabaseURL = resolvedCoreURL
        if let coreStore {
            self.coreStore = coreStore
        } else {
            do {
                self.coreStore = try CaptureStore(path: resolvedCoreURL.path)
            } catch {
                fatalError("NDX-IOS-STORE-002")
            }
        }
        migratePhase1ObservationsIfNeeded()
    }

    public static func defaultDatabaseURL() throws -> URL {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = base.appendingPathComponent("Notifdex", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("ios-capture.db")
    }

    public static func defaultCoreDatabaseURL() throws -> URL {
        try defaultDatabaseURL()
            .deletingLastPathComponent()
            .appendingPathComponent("notifdex-core.db")
    }

    /// One-time non-destructive import of any Phase 1 records from `ios-capture.db` into shared `NotifdexCore.CaptureStore`.
    private func migratePhase1ObservationsIfNeeded() {
        ingestQueue.sync {
            guard (try? coreStore.observationCount()) == 0 else { return }
            guard let legacyRecords = try? store.fetchNotifications(limit: 500), !legacyRecords.isEmpty else { return }
            for item in legacyRecords.reversed() {
                let channel: SyncCaptureChannel = item.captureChannel == .manualTest ? .manualTest : .iosShortcuts
                _ = try? coreStore.recordDirectObservation(
                    sourceID: item.sourceID,
                    originDeviceID: item.deviceID,
                    appLabel: item.appLabel,
                    title: item.title,
                    subtitle: item.subtitle,
                    body: item.body,
                    capturedAt: item.capturedAt,
                    origin: .iphone,
                    channel: channel,
                    dedupWindowSeconds: 60.0
                )
            }
        }
    }

    public func ingest(_ payload: IncomingNotificationPayload) throws -> CaptureOutcome {
        try captureQueue.sync {
            let now = payload.receivedAt.timeIntervalSince1970
            guard let normalized = CaptureNormalizer.normalize(payload) else {
                let cleanedApp = CaptureNormalizer.normalizeAppLabel(payload.app)
                try? store.recordExecutionLog(
                    appLabel: cleanedApp.isEmpty ? "(empty)" : cleanedApp,
                    outcome: "skipped",
                    detail: CaptureSkipReason.emptyPayload.message,
                    at: now
                )
                notifyChanged()
                return .skipped(.emptyPayload)
            }

            // Only real Shortcuts invocations verify that an Apple Shortcuts automation is delivering for this app.
            var settings = try store.loadOrCreateSettings()
            if payload.channel == .iosShortcuts {
                settings = try store.markAppVerified(normalized.appLabel)
            }

            if settings.paused {
                try? store.recordExecutionLog(
                    appLabel: normalized.appLabel,
                    outcome: "skipped",
                    detail: CaptureSkipReason.capturePaused.message,
                    at: normalized.capturedAt
                )
                notifyChanged()
                return .skipped(.capturePaused)
            }

            if let matchedApp = settings.appConfig(for: normalized.appLabel) {
                if !matchedApp.enabled {
                    let reason = CaptureSkipReason.appDisabled(normalized.appLabel)
                    try? store.recordExecutionLog(
                        appLabel: normalized.appLabel,
                        outcome: "skipped",
                        detail: reason.message,
                        at: normalized.capturedAt
                    )
                    notifyChanged()
                    return .skipped(reason)
                }
            } else {
                let reason = CaptureSkipReason.appNotConfigured(normalized.appLabel)
                try? store.recordExecutionLog(
                    appLabel: normalized.appLabel,
                    outcome: "skipped",
                    detail: reason.message,
                    at: normalized.capturedAt
                )
                notifyChanged()
                return .skipped(reason)
            }

            do {
                let coreChannel: SyncCaptureChannel = payload.channel == .manualTest ? .manualTest : .iosShortcuts
                let (observationID, syncUUID, inserted) = try coreStore.recordDirectObservation(
                    sourceID: settings.sourceID,
                    originDeviceID: settings.deviceID,
                    appLabel: normalized.appLabel,
                    title: normalized.title,
                    subtitle: normalized.subtitle,
                    body: normalized.body,
                    capturedAt: normalized.capturedAt,
                    origin: .iphone,
                    channel: coreChannel,
                    dedupWindowSeconds: CaptureNormalizer.dedupBucketSeconds
                )
                let record = CapturedNotification(
                    id: observationID,
                    captureUUID: syncUUID,
                    sourceID: settings.sourceID,
                    sourceEventID: normalized.dedupKey,
                    captureChannel: normalized.channel,
                    origin: normalized.origin,
                    appLabel: normalized.appLabel,
                    title: normalized.title,
                    subtitle: normalized.subtitle,
                    body: normalized.body,
                    capturedAt: normalized.capturedAt,
                    deviceID: settings.deviceID,
                    metadataJSON: normalized.metadataJSON
                )

                let outcome: CaptureOutcome = inserted ? .captured(record) : .duplicate(record)
                try? store.recordExecutionLog(
                    appLabel: normalized.appLabel,
                    outcome: inserted ? "captured" : "duplicate",
                    detail: outcome.summaryMessage,
                    at: normalized.capturedAt
                )
                notifyChanged()
                return outcome
            } catch {
                let detail: String
                if let captureError = error as? CaptureStoreError {
                    detail = captureError.description
                } else {
                    detail = SafeErrorFormatter.format(error)
                }
                try? store.recordExecutionLog(
                    appLabel: normalized.appLabel,
                    outcome: "failed",
                    detail: detail,
                    at: normalized.capturedAt
                )
                notifyChanged()
                throw error
            }
        }
    }

    // MARK: - Core Store Workflows (Shared with macOS)

    public static let defaultInboxPageSize = 200

    private static func scopeWithoutAppFilter(_ scope: InboxQuery.Scope) -> InboxQuery.Scope {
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

    private static func appFilter(in scope: InboxQuery.Scope) -> String? {
        switch scope {
        case .inbox(let app, _), .flagged(let app), .hidden(let app):
            return app
        case .person, .followUps:
            return nil
        }
    }

    public func hybridInbox(
        scope: InboxQuery.Scope = .inbox(app: nil, saved: false),
        readFilter: InboxQuery.ReadFilter = .all,
        search: String = "",
        order: InboxQuery.Order = .newestFirst,
        limit: Int = CaptureService.defaultInboxPageSize
    ) throws -> [HybridInboxItem] {
        try ingestQueue.sync {
            let query = InboxQuery(scope: scope, search: search, limit: max(1, limit), readFilter: readFilter, order: order)
            return try coreStore.collapsedInbox(query)
        }
    }

    public func countUnread(
        scope: InboxQuery.Scope,
        search: String = "",
        excludeHidden: Bool = false
    ) throws -> Int {
        try ingestQueue.sync {
            let query = InboxQuery(scope: scope, search: search, limit: 1, readFilter: .unread)
            return try coreStore.countUnread(matching: query, excludeHidden: excludeHidden)
        }
    }

    /// Must be called on `ingestQueue`.
    private func loadInboxSnapshotLocked(
        scope: InboxQuery.Scope,
        readFilter: InboxQuery.ReadFilter,
        search: String,
        order: InboxQuery.Order,
        limit: Int,
        includeUnreadCount: Bool
    ) throws -> InboxSnapshot {
        let pageLimit = max(1, limit)
        let query = InboxQuery(scope: scope, search: search, limit: pageLimit + 1, readFilter: readFilter, order: order)
        let fetched = try coreStore.collapsedInbox(query)
        let hasMore = fetched.count > pageLimit
        let items = hasMore ? Array(fetched.prefix(pageLimit)) : fetched

        let appCountScope = Self.scopeWithoutAppFilter(scope)
        let appCounts = try coreStore.countCollapsedByApp(
            matching: InboxQuery(scope: appCountScope, search: search, readFilter: readFilter)
        )

        let unreadCount: Int
        if includeUnreadCount {
            if readFilter == .unread {
                if let app = Self.appFilter(in: scope) {
                    unreadCount = appCounts[app] ?? 0
                } else {
                    unreadCount = appCounts.values.reduce(0, +)
                }
            } else {
                let unreadQuery = InboxQuery(scope: scope, search: search, limit: 1, readFilter: .unread)
                unreadCount = try coreStore.countUnread(matching: unreadQuery, excludeHidden: false)
            }
        } else {
            unreadCount = 0
        }
        return InboxSnapshot(items: items, hasMore: hasMore, unreadCount: unreadCount, appCounts: appCounts)
    }

    /// Synchronous inbox page + scoped counts snapshot on `ingestQueue` (used by unit tests & screenshot demos).
    public func loadInboxSnapshot(
        scope: InboxQuery.Scope,
        readFilter: InboxQuery.ReadFilter,
        search: String,
        order: InboxQuery.Order,
        limit: Int = CaptureService.defaultInboxPageSize,
        includeUnreadCount: Bool
    ) throws -> InboxSnapshot {
        try ingestQueue.sync {
            try loadInboxSnapshotLocked(
                scope: scope,
                readFilter: readFilter,
                search: search,
                order: order,
                limit: limit,
                includeUnreadCount: includeUnreadCount
            )
        }
    }

    /// Executes the collapsed inbox page, scoped per-app counts, and optional unread count off the main thread,
    /// serialized on `ingestQueue` so reads never block `@MainActor` or race with background writes.
    public func fetchInboxSnapshot(
        scope: InboxQuery.Scope,
        readFilter: InboxQuery.ReadFilter,
        search: String,
        order: InboxQuery.Order,
        limit: Int = CaptureService.defaultInboxPageSize,
        includeUnreadCount: Bool
    ) async throws -> InboxSnapshot {
        try await withCheckedThrowingContinuation { continuation in
            ingestQueue.async { [self] in
                do {
                    let snapshot = try self.loadInboxSnapshotLocked(
                        scope: scope,
                        readFilter: readFilter,
                        search: search,
                        order: order,
                        limit: limit,
                        includeUnreadCount: includeUnreadCount
                    )
                    continuation.resume(returning: snapshot)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func fetchTodayFollowUps(
        workspaceID: String? = nil,
        order: InboxQuery.Order = .oldestFirst
    ) async throws -> [HybridInboxItem] {
        try await withCheckedThrowingContinuation { continuation in
            ingestQueue.async { [coreStore] in
                do {
                    let items = try coreStore.collapsedInbox(
                        InboxQuery(scope: .followUps, limit: 400, order: order, workspaceID: workspaceID)
                    )
                    continuation.resume(returning: items)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func fetchRelationshipSnapshot(
        window: RelationshipActivityWindow,
        includeExcluded: Bool = true
    ) async throws -> RelationshipNetworkSnapshot {
        try await withCheckedThrowingContinuation { continuation in
            ingestQueue.async { [coreStore] in
                do {
                    let snapshot = try coreStore.relationshipNetworkSnapshot(
                        window: window,
                        includeExcluded: includeExcluded
                    )
                    continuation.resume(returning: snapshot)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Loads a full, consistent app state snapshot synchronously on `ingestQueue` (used by unit tests & screenshot demos).
    public func loadFullSnapshot(
        mapActivityWindow: RelationshipActivityWindow,
        selectedTodayWorkspaceID: String?,
        todayOrder: InboxQuery.Order = .oldestFirst,
        inboxScope: InboxQuery.Scope,
        inboxReadFilter: InboxQuery.ReadFilter,
        inboxSearch: String,
        inboxOrder: InboxQuery.Order,
        inboxLimit: Int = CaptureService.defaultInboxPageSize,
        includeUnreadCount: Bool
    ) throws -> AppReloadSnapshot {
        try ingestQueue.sync {
            try loadFullSnapshotLocked(
                mapActivityWindow: mapActivityWindow,
                selectedTodayWorkspaceID: selectedTodayWorkspaceID,
                todayOrder: todayOrder,
                inboxScope: inboxScope,
                inboxReadFilter: inboxReadFilter,
                inboxSearch: inboxSearch,
                inboxOrder: inboxOrder,
                inboxLimit: inboxLimit,
                includeUnreadCount: includeUnreadCount
            )
        }
    }

    /// Loads a full, consistent app state snapshot off the main thread on `ingestQueue`
    /// so foregrounding, CloudKit sync completion, and mutations never block `@MainActor`.
    public func fetchFullSnapshot(
        mapActivityWindow: RelationshipActivityWindow,
        selectedTodayWorkspaceID: String?,
        todayOrder: InboxQuery.Order = .oldestFirst,
        inboxScope: InboxQuery.Scope,
        inboxReadFilter: InboxQuery.ReadFilter,
        inboxSearch: String,
        inboxOrder: InboxQuery.Order,
        inboxLimit: Int = CaptureService.defaultInboxPageSize,
        includeUnreadCount: Bool
    ) async throws -> AppReloadSnapshot {
        try await withCheckedThrowingContinuation { continuation in
            ingestQueue.async { [self] in
                do {
                    let snapshot = try self.loadFullSnapshotLocked(
                        mapActivityWindow: mapActivityWindow,
                        selectedTodayWorkspaceID: selectedTodayWorkspaceID,
                        todayOrder: todayOrder,
                        inboxScope: inboxScope,
                        inboxReadFilter: inboxReadFilter,
                        inboxSearch: inboxSearch,
                        inboxOrder: inboxOrder,
                        inboxLimit: inboxLimit,
                        includeUnreadCount: includeUnreadCount
                    )
                    continuation.resume(returning: snapshot)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Must be called on `ingestQueue`.
    private func loadFullSnapshotLocked(
        mapActivityWindow: RelationshipActivityWindow,
        selectedTodayWorkspaceID: String?,
        todayOrder: InboxQuery.Order,
        inboxScope: InboxQuery.Scope,
        inboxReadFilter: InboxQuery.ReadFilter,
        inboxSearch: String,
        inboxOrder: InboxQuery.Order,
        inboxLimit: Int,
        includeUnreadCount: Bool
    ) throws -> AppReloadSnapshot {
        let settings = try store.loadOrCreateSettings()
        let summaries = try coreStore.appSummaries()
        var total = 0
        var lastCapturedAt: Double?
        var countByApp: [String: Int] = [:]
        var lastCapturedByApp: [String: Double] = [:]
        for summary in summaries {
            total += summary.count
            countByApp[summary.appLabel] = summary.count
            lastCapturedByApp[summary.appLabel] = summary.lastCapturedAt
            if let existing = lastCapturedAt {
                lastCapturedAt = max(existing, summary.lastCapturedAt)
            } else {
                lastCapturedAt = summary.lastCapturedAt
            }
        }
        let stats = CaptureStats(
            totalCount: total,
            lastCapturedAt: lastCapturedAt,
            countByApp: countByApp,
            lastCapturedByApp: lastCapturedByApp
        )

        let coreAppCounts = try coreStore.countCollapsedByApp(
            matching: InboxQuery(scope: .inbox(app: nil, saved: false), readFilter: .all)
        )

        let people = try coreStore.people(in: nil)
        let workspaces = try coreStore.workspaces()
        let identitiesByPerson = try coreStore.allIdentitiesByPerson()
        let relationshipSnapshot = try coreStore.relationshipNetworkSnapshot(window: mapActivityWindow, includeExcluded: true)
        let frequentUnlinkedSenders = try coreStore.frequentUnlinkedSenders(limit: 8)
        let appleContactsSyncStatus = try coreStore.appleContactsSyncStatus()

        var wsMap: [String: Set<String>] = [:]
        for node in relationshipSnapshot.nodes {
            wsMap[node.personID] = Set(node.workspaceIDs)
        }

        let resolvedTodayWS: String?
        if let selectedTodayWorkspaceID, workspaces.contains(where: { $0.id == selectedTodayWorkspaceID }) {
            resolvedTodayWS = selectedTodayWorkspaceID
        } else {
            resolvedTodayWS = nil
        }

        let allFollowUps = try coreStore.collapsedInbox(
            InboxQuery(scope: .followUps, limit: 400, order: todayOrder, workspaceID: nil)
        )
        var followUpCounts: [String: Int] = [:]
        for item in allFollowUps {
            guard let personID = item.primary.personID,
                  let memberWorkspaces = wsMap[personID] else { continue }
            for wsID in memberWorkspaces {
                followUpCounts[wsID, default: 0] += 1
            }
        }
        let followUps: [HybridInboxItem]
        if let activeTodayWS = resolvedTodayWS {
            followUps = try coreStore.collapsedInbox(
                InboxQuery(scope: .followUps, limit: 400, order: todayOrder, workspaceID: activeTodayWS)
            )
        } else {
            followUps = allFollowUps
        }

        let personalNotes = try coreStore.personalNotes()
        let noteFolders = try coreStore.noteFolders()
        let hideRules = try coreStore.inboxFilters()
        let customHideRules = try coreStore.customHideRules()
        let executionLogs = try store.fetchExecutionLogs(limit: 50)
        let isSyncPaired = try coreStore.canDeviceSync(settings.deviceID)
        let autoSyncEnabled = try coreStore.isAutoSyncEnabled()
        let syncDevices = try coreStore.syncDevices()
        let localPrunedBefore = try coreStore.localPrunedBeforeTimestamp()

        let pageLimit = max(1, inboxLimit)
        let inboxQuery = InboxQuery(
            scope: inboxScope,
            search: inboxSearch,
            limit: pageLimit + 1,
            readFilter: inboxReadFilter,
            order: inboxOrder
        )
        let fetchedItems = try coreStore.collapsedInbox(inboxQuery)
        let hasMoreInboxItems = fetchedItems.count > pageLimit
        let hybridItems = hasMoreInboxItems ? Array(fetchedItems.prefix(pageLimit)) : fetchedItems

        let appCountScope = Self.scopeWithoutAppFilter(inboxScope)
        let scopedAppCounts: [String: Int]
        if appCountScope == .inbox(app: nil, saved: false), inboxReadFilter == .all, inboxSearch.isEmpty {
            scopedAppCounts = coreAppCounts
        } else {
            scopedAppCounts = try coreStore.countCollapsedByApp(
                matching: InboxQuery(scope: appCountScope, search: inboxSearch, readFilter: inboxReadFilter)
            )
        }

        let scopedUnreadCount: Int
        if includeUnreadCount {
            if inboxReadFilter == .unread {
                if let app = Self.appFilter(in: inboxScope) {
                    scopedUnreadCount = scopedAppCounts[app] ?? 0
                } else {
                    scopedUnreadCount = scopedAppCounts.values.reduce(0, +)
                }
            } else {
                let unreadQuery = InboxQuery(scope: inboxScope, search: inboxSearch, limit: 1, readFilter: .unread)
                scopedUnreadCount = try coreStore.countUnread(matching: unreadQuery, excludeHidden: false)
            }
        } else {
            scopedUnreadCount = 0
        }

        return AppReloadSnapshot(
            settings: settings,
            stats: stats,
            coreAppCounts: coreAppCounts,
            scopedAppCounts: scopedAppCounts,
            people: people,
            workspaces: workspaces,
            identitiesByPerson: identitiesByPerson,
            relationshipSnapshot: relationshipSnapshot,
            workspaceIDsByPerson: wsMap,
            allFollowUpsCount: allFollowUps.count,
            todayFollowUpCountsByWorkspace: followUpCounts,
            followUps: followUps,
            resolvedTodayWorkspaceID: resolvedTodayWS,
            personalNotes: personalNotes,
            noteFolders: noteFolders,
            hideRules: hideRules,
            customHideRules: customHideRules,
            executionLogs: executionLogs,
            isSyncPaired: isSyncPaired,
            autoSyncEnabled: autoSyncEnabled,
            syncDevices: syncDevices,
            localPrunedBefore: localPrunedBefore,
            hybridItems: hybridItems,
            hasMoreInboxItems: hasMoreInboxItems,
            scopedUnreadCount: scopedUnreadCount,
            frequentUnlinkedSenders: frequentUnlinkedSenders,
            appleContactsSyncStatus: appleContactsSyncStatus
        )
    }

    @discardableResult
    public func markAllRead(
        scope: InboxQuery.Scope,
        search: String = "",
        excludeHidden: Bool = false
    ) throws -> [Int64] {
        try ingestQueue.sync {
            let query = InboxQuery(scope: scope, search: search, limit: 1, readFilter: .unread)
            let transitioned = try coreStore.markAllRead(matching: query, excludeHidden: excludeHidden)
            if !transitioned.isEmpty {
                notifyChanged()
            }
            return transitioned
        }
    }

    public func hybridFollowUps(
        workspaceID: String? = nil,
        order: InboxQuery.Order = .oldestFirst
    ) throws -> [HybridInboxItem] {
        try ingestQueue.sync {
            try coreStore.collapsedInbox(
                InboxQuery(scope: .followUps, limit: 400, order: order, workspaceID: workspaceID)
            )
        }
    }

    public func followUps() throws -> [InboxEntry] {
        try hybridFollowUps().map(\.primary)
    }

    public func coreAppCounts() throws -> [String: Int] {
        try ingestQueue.sync {
            try coreStore.countCollapsedByApp(
                matching: InboxQuery(scope: .inbox(app: nil, saved: false), readFilter: .all)
            )
        }
    }

    public func entry(id: Int64) throws -> InboxEntry? {
        try ingestQueue.sync {
            if let visible = try coreStore.selectedInboxEntry(id, in: InboxQuery(scope: .inbox(app: nil, saved: false), limit: 1)) {
                return visible
            }
            return try coreStore.selectedInboxEntry(id, in: InboxQuery(scope: .hidden(app: nil), limit: 1))
        }
    }

    public func setRead(_ id: Int64, read: Bool) throws {
        try ingestQueue.sync {
            try coreStore.setRead(id, read: read)
            notifyChanged()
        }
    }

    @discardableResult
    public func setRead(_ ids: [Int64], read: Bool) throws -> [Int64] {
        guard !ids.isEmpty else { return [] }
        return try ingestQueue.sync {
            let transitioned = try coreStore.setReadReturningTransitioned(ids, read: read)
            if !transitioned.isEmpty {
                notifyChanged()
            }
            return transitioned
        }
    }

    public func setFlag(_ id: Int64, flagged: Bool) throws {
        try ingestQueue.sync {
            try coreStore.setFlag(id, flagged: flagged)
            notifyChanged()
        }
    }

    public func setFlag(_ ids: [Int64], flagged: Bool) throws {
        guard !ids.isEmpty else { return }
        try ingestQueue.sync {
            try coreStore.setFlag(ids, flagged: flagged)
            notifyChanged()
        }
    }

    public func setSaved(_ id: Int64, saved: Bool) throws {
        try ingestQueue.sync {
            try coreStore.setSaved(id, saved: saved)
            notifyChanged()
        }
    }

    public func setSaved(_ ids: [Int64], saved: Bool) throws {
        guard !ids.isEmpty else { return }
        try ingestQueue.sync {
            try coreStore.setSaved(ids, saved: saved)
            notifyChanged()
        }
    }

    public func scheduleFollowUp(_ id: Int64, dueAt: Double) throws {
        try ingestQueue.sync {
            try coreStore.schedule(id, dueAt: dueAt)
            notifyChanged()
        }
    }

    public func scheduleFollowUps(_ ids: [Int64], dueAt: Double) throws {
        guard !ids.isEmpty else { return }
        try ingestQueue.sync {
            try coreStore.schedule(ids, dueAt: dueAt)
            notifyChanged()
        }
    }

    public func completeFollowUp(_ id: Int64) throws {
        try ingestQueue.sync {
            try coreStore.complete(id)
            notifyChanged()
        }
    }

    public func completeFollowUps(_ ids: [Int64]) throws {
        guard !ids.isEmpty else { return }
        try ingestQueue.sync {
            try coreStore.complete(ids)
            notifyChanged()
        }
    }

    public func hideAlert(_ id: Int64) throws {
        try ingestQueue.sync {
            try coreStore.hideAlert(id)
            notifyChanged()
        }
    }

    public func hideAlerts(_ ids: [Int64]) throws {
        guard !ids.isEmpty else { return }
        try ingestQueue.sync {
            try coreStore.hideAlerts(ids)
            notifyChanged()
        }
    }

    public func restoreAlert(_ id: Int64) throws {
        try ingestQueue.sync {
            try coreStore.restoreAlert(id)
            notifyChanged()
        }
    }

    public func restoreAlerts(_ ids: [Int64]) throws {
        guard !ids.isEmpty else { return }
        try ingestQueue.sync {
            try coreStore.restoreAlerts(ids)
            notifyChanged()
        }
    }

    public func inboxFilters() throws -> [InboxFilter] {
        try coreStore.inboxFilters()
    }

    @discardableResult
    public func addHideRule(_ match: InboxRuleMatch) throws -> Bool {
        try ingestQueue.sync {
            let added = try coreStore.addHideRule(match)
            notifyChanged()
            return added
        }
    }

    @discardableResult
    public func addHideRules(_ matches: [InboxRuleMatch]) throws -> [InboxRuleMatch] {
        guard !matches.isEmpty else { return [] }
        return try ingestQueue.sync {
            let added = try coreStore.addHideRules(matches)
            if !added.isEmpty {
                notifyChanged()
            }
            return added
        }
    }

    public func setHideRuleEnabled(_ match: InboxRuleMatch, enabled: Bool) throws {
        try ingestQueue.sync {
            try coreStore.setHideRuleEnabled(match, enabled: enabled)
            notifyChanged()
        }
    }

    public func removeHideRule(_ match: InboxRuleMatch) throws {
        try ingestQueue.sync {
            try coreStore.removeHideRule(match)
            notifyChanged()
        }
    }

    public func removeHideRules(_ matches: [InboxRuleMatch]) throws {
        guard !matches.isEmpty else { return }
        try ingestQueue.sync {
            try coreStore.removeHideRules(matches)
            notifyChanged()
        }
    }

    public func customHideRules() throws -> [CustomHideRule] {
        try coreStore.customHideRules()
    }

    public func previewCustomHideRule(_ rule: CustomHideRule) throws -> Int {
        try coreStore.previewCustomHideRule(rule)
    }

    public func previewCustomHideRuleDetails(_ rule: CustomHideRule, sampleLimit: Int = 3) throws -> CustomHideRulePreview {
        try coreStore.previewCustomHideRuleDetails(rule, sampleLimit: sampleLimit)
    }

    public func saveCustomHideRule(_ rule: CustomHideRule) throws {
        try ingestQueue.sync {
            try coreStore.saveCustomHideRule(rule)
            notifyChanged()
        }
    }

    public func setCustomHideRuleEnabled(id: String, enabled: Bool) throws {
        try ingestQueue.sync {
            try coreStore.setCustomHideRuleEnabled(id: id, enabled: enabled)
            notifyChanged()
        }
    }

    public func removeCustomHideRule(id: String) throws {
        try ingestQueue.sync {
            try coreStore.removeCustomHideRule(id: id)
            notifyChanged()
        }
    }

    public func people(in workspaceID: String? = nil) throws -> [PersonRecord] {
        try coreStore.people(in: workspaceID)
    }

    @discardableResult
    public func createPerson(
        name: String,
        linking observationID: Int64? = nil,
        workspace: String? = nil,
        workspaces: Set<String> = [],
        identity: (platform: String, identifier: String)? = nil,
        rememberMatch: Bool = false,
        matchRule: (app: String, title: String, matchMode: PersonMatchMode)? = nil
    ) throws -> String {
        try ingestQueue.sync {
            let id = try coreStore.createPerson(
                name: name,
                linking: observationID,
                workspace: workspace,
                workspaces: workspaces,
                identity: identity,
                rememberMatch: rememberMatch,
                matchRule: matchRule
            )
            notifyChanged()
            return id
        }
    }

    public func renamePerson(_ id: String, to newName: String) throws {
        try ingestQueue.sync {
            try coreStore.renamePerson(id, to: newName)
            notifyChanged()
        }
    }

    public func deletePerson(_ id: String) throws {
        try ingestQueue.sync {
            try coreStore.deletePerson(id)
            notifyChanged()
        }
    }

    public func appleContactLinks() throws -> [String: AppleContactLinkRecord] {
        try ingestQueue.sync {
            try coreStore.appleContactLinks()
        }
    }

    public func appleContactAvatarsByPerson() throws -> [String: Data] {
        try ingestQueue.sync {
            try coreStore.appleContactAvatarsByPerson()
        }
    }

    public func appleContactsSyncStatus() throws -> AppleContactsSyncStatus {
        try ingestQueue.sync {
            try coreStore.appleContactsSyncStatus()
        }
    }

    @discardableResult
    public func applyAppleContactsSync(
        plan: AppleContactsSyncPlan,
        includedAutoLinkIDs: Set<String>,
        nameMatchDecisions: [String: AppleContactMergeDecision],
        includedNewContactIDs: Set<String>,
        originLabel: String = "iPhone"
    ) throws -> AppleContactsSyncResult {
        try ingestQueue.sync {
            let result = try coreStore.applyAppleContactsSync(
                plan: plan,
                includedAutoLinkIDs: includedAutoLinkIDs,
                nameMatchDecisions: nameMatchDecisions,
                includedNewContactIDs: includedNewContactIDs,
                originLabel: originLabel
            )
            notifyChanged()
            return result
        }
    }

    public func unlinkAppleContact(for personID: String) throws {
        try ingestQueue.sync {
            try coreStore.unlinkAppleContact(for: personID)
            notifyChanged()
        }
    }

    @discardableResult
    public func disconnectAppleContacts(removeUntouched: Bool) throws -> AppleContactsDisconnectResult {
        try ingestQueue.sync {
            let result = try coreStore.disconnectAppleContacts(removeUntouched: removeUntouched)
            notifyChanged()
            return result
        }
    }

    public func mergePerson(sourceID: String, intoTargetID targetID: String) throws {
        try ingestQueue.sync {
            try coreStore.mergePerson(sourceID: sourceID, intoTargetID: targetID)
            notifyChanged()
        }
    }

    public func fetchAppleContactLinks() async throws -> [String: AppleContactLinkRecord] {
        try await withCheckedThrowingContinuation { continuation in
            ingestQueue.async { [coreStore] in
                do {
                    continuation.resume(returning: try coreStore.appleContactLinks())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Fetches a single person's cached device-local Apple Contact avatar thumbnail off the main thread.
    public func fetchAppleContactAvatarData(for personID: String) async throws -> Data? {
        let dbPath = coreDatabaseURL.path
        return try await withCheckedThrowingContinuation { continuation in
            ingestQueue.async {
                var db: OpaquePointer?
                guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
                      let handle = db else {
                    if let db { sqlite3_close(db) }
                    continuation.resume(returning: nil)
                    return
                }
                defer { sqlite3_close(handle) }
                sqlite3_busy_timeout(handle, 2000)

                var statement: OpaquePointer?
                let sql = """
                    SELECT avatar_data
                    FROM apple_contact_links
                    WHERE person_id = ?1 AND avatar_data IS NOT NULL AND length(avatar_data) > 0
                    LIMIT 1
                    """
                guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK,
                      let stmt = statement else {
                    continuation.resume(returning: nil)
                    return
                }
                defer { sqlite3_finalize(stmt) }
                let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                sqlite3_bind_text(stmt, 1, personID, -1, transient)

                if sqlite3_step(stmt) == SQLITE_ROW, let blobPtr = sqlite3_column_blob(stmt, 0) {
                    let count = Int(sqlite3_column_bytes(stmt, 0))
                    if count > 0 {
                        continuation.resume(returning: Data(bytes: blobPtr, count: count))
                        return
                    }
                }
                continuation.resume(returning: nil)
            }
        }
    }

    @discardableResult
    public func applyAppleContactsSyncAsync(
        plan: AppleContactsSyncPlan,
        includedAutoLinkIDs: Set<String>,
        nameMatchDecisions: [String: AppleContactMergeDecision],
        includedNewContactIDs: Set<String>,
        originLabel: String = "iPhone"
    ) async throws -> AppleContactsSyncResult {
        try await withCheckedThrowingContinuation { continuation in
            ingestQueue.async { [self] in
                do {
                    let result = try self.coreStore.applyAppleContactsSync(
                        plan: plan,
                        includedAutoLinkIDs: includedAutoLinkIDs,
                        nameMatchDecisions: nameMatchDecisions,
                        includedNewContactIDs: includedNewContactIDs,
                        originLabel: originLabel
                    )
                    self.notifyChanged()
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func unlinkAppleContactAsync(for personID: String) async throws {
        try await withCheckedThrowingContinuation { continuation in
            ingestQueue.async { [self] in
                do {
                    try self.coreStore.unlinkAppleContact(for: personID)
                    self.notifyChanged()
                    continuation.resume(returning: ())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    @discardableResult
    public func disconnectAppleContactsAsync(removeUntouched: Bool) async throws -> AppleContactsDisconnectResult {
        try await withCheckedThrowingContinuation { continuation in
            ingestQueue.async { [self] in
                do {
                    let result = try self.coreStore.disconnectAppleContacts(removeUntouched: removeUntouched)
                    self.notifyChanged()
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func mergePersonAsync(sourceID: String, intoTargetID targetID: String) async throws {
        try await withCheckedThrowingContinuation { continuation in
            ingestQueue.async { [self] in
                do {
                    try self.coreStore.mergePerson(sourceID: sourceID, intoTargetID: targetID)
                    self.notifyChanged()
                    continuation.resume(returning: ())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    @discardableResult
    public func deleteObservations(_ ids: [Int64]) throws -> Int {
        try ingestQueue.sync {
            let removed = try coreStore.deleteObservations(ids)
            notifyChanged()
            return removed
        }
    }

    public func link(_ observationID: Int64, to personID: String?) throws {
        try ingestQueue.sync {
            try coreStore.link(observationID, to: personID)
            notifyChanged()
        }
    }

    public func previewPersonMatch(for observationID: Int64) throws -> PersonMatchPreview {
        try coreStore.previewPersonMatch(for: observationID)
    }

    public func confirmPersonMatch(for observationID: Int64, includeExisting: Bool = true) throws {
        try ingestQueue.sync {
            let preview = try coreStore.previewPersonMatch(for: observationID)
            try coreStore.confirmPersonMatch(preview, includeExisting: includeExisting)
            notifyChanged()
        }
    }

    public func hybridAlerts(for personID: String) throws -> [HybridInboxItem] {
        try coreStore.collapsedInbox(InboxQuery(scope: .person(personID), limit: 400))
    }

    public func alerts(for personID: String) throws -> [InboxEntry] {
        try hybridAlerts(for: personID).map(\.primary)
    }

    public func workspaces() throws -> [WorkspaceRecord] {
        try coreStore.workspaces()
    }

    @discardableResult
    public func createWorkspace(name: String) throws -> String {
        try ingestQueue.sync {
            let id = try coreStore.createWorkspace(name: name)
            notifyChanged()
            return id
        }
    }

    public func workspaceIDs(for personID: String) throws -> Set<String> {
        try coreStore.workspaceIDs(for: personID)
    }

    public func setWorkspaceMembership(person personID: String, workspace workspaceID: String, isMember: Bool) throws {
        try ingestQueue.sync {
            try coreStore.setWorkspaceMembership(person: personID, workspace: workspaceID, isMember: isMember)
            notifyChanged()
        }
    }

    public func identities(for personID: String) throws -> [PersonIdentity] {
        try coreStore.identities(for: personID)
    }

    public func allIdentitiesByPerson() throws -> [String: [PersonIdentity]] {
        try coreStore.allIdentitiesByPerson()
    }

    public func addIdentity(
        person personID: String,
        platform: String,
        identifier: String,
        createMatchRule: Bool = false
    ) throws {
        try ingestQueue.sync {
            try coreStore.addIdentity(
                person: personID,
                platform: platform,
                identifier: identifier,
                createMatchRule: createMatchRule
            )
            notifyChanged()
        }
    }

    public func removeIdentity(_ identityID: String, person personID: String) throws {
        try ingestQueue.sync {
            try coreStore.removeIdentity(identityID, person: personID)
            notifyChanged()
        }
    }

    public func personMatchRules(for personID: String) throws -> [PersonMatchRule] {
        try coreStore.personMatchRules(for: personID)
    }

    public func addPersonMatchRule(
        person personID: String,
        app: String,
        title: String,
        includeExisting: Bool = false
    ) throws {
        try ingestQueue.sync {
            try coreStore.addPersonMatchRule(
                person: personID,
                app: app,
                title: title,
                includeExisting: includeExisting
            )
            notifyChanged()
        }
    }

    public func removePersonMatchRule(_ ruleID: String) throws {
        try ingestQueue.sync {
            try coreStore.removePersonMatchRule(ruleID)
            notifyChanged()
        }
    }

    public func relationshipProfile(for personID: String) throws -> RelationshipProfile {
        try coreStore.relationshipProfile(for: personID)
    }

    public func setRelationshipProfile(
        for personID: String,
        pinned: Bool,
        manualRing: RelationshipRing?,
        category: String,
        excludedFromNetwork: Bool
    ) throws {
        try ingestQueue.sync {
            try coreStore.setRelationshipProfile(
                for: personID,
                pinned: pinned,
                manualRing: manualRing,
                category: category,
                excludedFromNetwork: excludedFromNetwork
            )
            notifyChanged()
        }
    }

    public func relationshipNetworkSnapshot(
        window: RelationshipActivityWindow = .thirtyDays,
        now: Double = Date().timeIntervalSince1970,
        includeExcluded: Bool = true
    ) throws -> RelationshipNetworkSnapshot {
        try coreStore.relationshipNetworkSnapshot(
            window: window,
            now: now,
            includeExcluded: includeExcluded
        )
    }

    public func personNotes(for personID: String) throws -> [PersonNote] {
        try coreStore.personNotes(for: personID)
    }

    public func addPersonNote(personID: String, title: String, body: String) throws {
        try ingestQueue.sync {
            _ = try coreStore.addPersonNote(person: personID, title: title, body: body, at: Date().timeIntervalSince1970)
            notifyChanged()
        }
    }

    public func deletePersonNote(_ id: String, personID: String) throws {
        try ingestQueue.sync {
            try coreStore.deletePersonNote(id, person: personID)
            notifyChanged()
        }
    }

    public func personalNotes() throws -> [PersonalNote] {
        try coreStore.personalNotes()
    }

    public func noteFolders() throws -> [NoteFolder] {
        try coreStore.noteFolders()
    }

    public func savePersonalNote(id: String? = nil, folderID: String?, title: String, body: String) throws {
        try ingestQueue.sync {
            _ = try coreStore.savePersonalNote(id, folderID: folderID, title: title, body: body, at: Date().timeIntervalSince1970)
            notifyChanged()
        }
    }

    public func deletePersonalNote(_ id: String) throws {
        try ingestQueue.sync {
            try coreStore.deletePersonalNote(id)
            notifyChanged()
        }
    }

    // MARK: - Opt-In CloudKit Sync

    public func isSyncPaired() throws -> Bool {
        let deviceID = try store.loadOrCreateSettings().deviceID
        return try coreStore.canDeviceSync(deviceID)
    }

    public func isAutoSyncEnabled() throws -> Bool {
        try coreStore.isAutoSyncEnabled()
    }

    public func setAutoSyncEnabled(_ enabled: Bool) throws {
        try ingestQueue.sync {
            try coreStore.setAutoSyncEnabled(enabled)
            notifyChanged()
        }
    }

    public func syncDevices() throws -> [SyncDeviceRecord] {
        try coreStore.syncDevices()
    }

    public func localPrunedBeforeTimestamp() throws -> Double? {
        try ingestQueue.sync {
            try coreStore.localPrunedBeforeTimestamp()
        }
    }

    public func fetchLocalPrunedBeforeTimestamp() async throws -> Double? {
        try await withCheckedThrowingContinuation { continuation in
            ingestQueue.async { [coreStore] in
                do {
                    continuation.resume(returning: try coreStore.localPrunedBeforeTimestamp())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func databaseFileSizeBytes() -> Int64 {
        let fm = FileManager.default
        let paths = [
            coreDatabaseURL.path,
            coreDatabaseURL.path + "-wal",
            coreDatabaseURL.path + "-shm",
            store.databaseURL.path,
            store.databaseURL.path + "-wal",
            store.databaseURL.path + "-shm"
        ]
        var total: Int64 = 0
        for path in paths {
            if let attrs = try? fm.attributesOfItem(atPath: path),
               let size = attrs[.size] as? Int64 {
                total += size
            }
        }
        return total
    }

    public func enableAndPairLocalSync(displayName: String) throws {
        try ingestQueue.sync {
            let deviceID = try store.loadOrCreateSettings().deviceID
            try coreStore.pairDevice(deviceID: deviceID, displayName: displayName, platform: .iphone)
            notifyChanged()
        }
    }

    public func revokeSyncDevice(_ deviceID: String) throws {
        try ingestQueue.sync {
            try coreStore.revokeDevice(deviceID)
            notifyChanged()
        }
    }

    public func runSync(using transport: any SyncTransport) async throws -> SyncRunResult {
        let deviceID = try settings().deviceID
        let coordinator = HybridSyncCoordinator(store: coreStore, transport: transport)
        let result = try await coordinator.syncNow(localDeviceID: deviceID)
        notifyChanged()
        return result
    }

    // MARK: - Settings & Telemetry

    public func settings() throws -> CaptureSettingsState {
        try store.loadOrCreateSettings()
    }

    public func updateSettings(_ mutate: (inout CaptureSettingsState) throws -> Void) throws -> CaptureSettingsState {
        try ingestQueue.sync {
            var state = try store.loadOrCreateSettings()
            try mutate(&state)
            try store.saveSettings(state)
            notifyChanged()
            return state
        }
    }

    public func addCustomApp(name: String) throws -> CaptureSettingsState {
        let cleaned = CaptureNormalizer.normalizeAppLabel(name)
        guard !cleaned.isEmpty else {
            throw CaptureStoreError("Enter an app name as shown in Notifications.")
        }
        return try updateSettings { state in
            if state.apps.contains(where: { $0.matches(appLabel: cleaned) }) {
                throw CaptureStoreError("\(cleaned) is already in your capture list.")
            }
            state.apps.append(
                CaptureAppConfig(
                    id: UUID().uuidString,
                    name: cleaned,
                    labels: [cleaned],
                    enabled: true,
                    isBuiltIn: false
                )
            )
            state.dismissedSkippedAppLabels.removeAll {
                CaptureNormalizer.normalizeAppLabel($0).caseInsensitiveCompare(cleaned) == .orderedSame
            }
        }
    }

    /// Enables a matching catalog/custom app in-place, or adds and enables a new custom app.
    @discardableResult
    public func enableOrAddApp(named appLabel: String) throws -> CaptureSettingsState {
        let cleaned = CaptureNormalizer.normalizeAppLabel(appLabel)
        guard !cleaned.isEmpty else {
            throw CaptureStoreError("Enter an app name as shown in Notifications.")
        }
        return try updateSettings { state in
            if let idx = state.apps.firstIndex(where: { $0.matches(appLabel: cleaned) }) {
                state.apps[idx].enabled = true
                let matched = state.apps[idx]
                state.dismissedSkippedAppLabels.removeAll { matched.matches(appLabel: $0) }
            } else {
                state.apps.append(
                    CaptureAppConfig(
                        id: UUID().uuidString,
                        name: cleaned,
                        labels: [cleaned],
                        enabled: true,
                        isBuiltIn: false
                    )
                )
                state.dismissedSkippedAppLabels.removeAll {
                    CaptureNormalizer.normalizeAppLabel($0).caseInsensitiveCompare(cleaned) == .orderedSame
                }
            }
        }
    }

    @discardableResult
    public func removeCustomApp(id: String) throws -> CaptureSettingsState {
        try updateSettings { state in
            guard let idx = state.apps.firstIndex(where: { $0.id == id }) else {
                throw CaptureStoreError("That app is no longer in your capture list.")
            }
            guard !state.apps[idx].isBuiltIn else {
                throw CaptureStoreError("Built-in apps cannot be removed; toggle them off instead.")
            }
            let removed = state.apps.remove(at: idx)
            state.dismissedSkippedAppLabels.removeAll { removed.matches(appLabel: $0) }
        }
    }

    /// Restores the Capture app list to fresh-install defaults (Mail & Messages enabled,
    /// other apps removed, dismissed skipped-app suggestions cleared)
    /// without deleting any captured notifications.
    @discardableResult
    public func resetCaptureAppsToDefaults() throws -> CaptureSettingsState {
        try updateSettings { state in
            state.apps = CaptureSettingsState.defaultApps
            state.dismissedSkippedAppLabels = []
        }
    }

    @discardableResult
    public func dismissSkippedAppSuggestion(appLabel: String) throws -> CaptureSettingsState {
        let cleaned = CaptureNormalizer.normalizeAppLabel(appLabel)
        guard !cleaned.isEmpty else {
            return try settings()
        }
        return try updateSettings { state in
            let canonical = state.appConfig(for: cleaned)?.name ?? cleaned
            if !state.isSkippedAppDismissed(canonical) {
                state.dismissedSkippedAppLabels.append(canonical)
            }
        }
    }

    public func notifications(appFilter: String? = nil, searchText: String = "") throws -> [CapturedNotification] {
        let settings = try store.loadOrCreateSettings()
        let entries = try coreStore.inbox(InboxQuery(
            scope: .inbox(app: appFilter, saved: false),
            search: searchText,
            limit: 200,
            order: .newestFirst
        ))
        let provenance = entries.isEmpty
            ? [:]
            : try coreStore.provenanceByObservationID(for: entries.map(\.id))
        return entries.map { entry in
            let meta = provenance[entry.id]
            let channel: CaptureChannel = meta?.channel == .manualTest ? .manualTest : .iosShortcuts
            let origin: NotificationOrigin = switch meta?.origin {
            case .iphone: .iphone
            case .mac: .mac
            default: .unknown
            }
            return CapturedNotification(
                id: entry.id,
                captureUUID: meta?.syncUUID ?? "obs-\(entry.id)",
                sourceID: meta?.sourceID ?? settings.sourceID,
                sourceEventID: "\(entry.id)",
                captureChannel: channel,
                origin: origin,
                appLabel: entry.app,
                title: entry.title,
                subtitle: entry.subtitle,
                body: entry.body,
                capturedAt: entry.capturedAt,
                deviceID: meta?.originDeviceID ?? settings.deviceID,
                metadataJSON: "{}"
            )
        }
    }

    public func stats() throws -> CaptureStats {
        let summaries = try coreStore.appSummaries()
        var total = 0
        var lastCapturedAt: Double?
        var countByApp: [String: Int] = [:]
        var lastCapturedByApp: [String: Double] = [:]
        for summary in summaries {
            total += summary.count
            countByApp[summary.appLabel] = summary.count
            lastCapturedByApp[summary.appLabel] = summary.lastCapturedAt
            if let existing = lastCapturedAt {
                lastCapturedAt = max(existing, summary.lastCapturedAt)
            } else {
                lastCapturedAt = summary.lastCapturedAt
            }
        }
        return CaptureStats(
            totalCount: total,
            lastCapturedAt: lastCapturedAt,
            countByApp: countByApp,
            lastCapturedByApp: lastCapturedByApp
        )
    }

    public func executionLogs(limit: Int = 50) throws -> [IntentExecutionLogEntry] {
        try store.fetchExecutionLogs(limit: limit)
    }

    /// Seeds synthetic sample alerts tagged `manual_test` so first-time testers
    /// and App Review can explore Inbox, Today, People, Notes, and Hide Rules
    /// without fabricating Apple Shortcuts automation verification.
    @discardableResult
    public func seedSampleAlerts(at baseDate: Date = Date()) throws -> Int {
        let samples: [IncomingNotificationPayload] = [
            IncomingNotificationPayload(
                app: "Mail",
                title: "Priya Nair",
                subtitle: "Coffee next week?",
                body: "Are you free Thursday morning to catch up on the launch timeline?",
                receivedAt: baseDate.addingTimeInterval(-900),
                channel: .manualTest,
                sourceMetadata: ["origin_ui": "onboarding_sample"]
            ),
            IncomingNotificationPayload(
                app: "Messages",
                title: "Hannah Park",
                subtitle: nil,
                body: "Just sent over the notes from our run club—let me know what you think.",
                receivedAt: baseDate.addingTimeInterval(-300),
                channel: .manualTest,
                sourceMetadata: ["origin_ui": "onboarding_sample"]
            ),
            IncomingNotificationPayload(
                app: "Messages",
                title: "Marco Rossi",
                subtitle: nil,
                body: "Tile samples arrived early, I can drop them by at 4 PM.",
                receivedAt: baseDate,
                channel: .manualTest,
                sourceMetadata: ["origin_ui": "onboarding_sample"]
            )
        ]

        var insertedCount = 0
        for sample in samples {
            if case .captured = try ingest(sample) {
                insertedCount += 1
            }
        }
        return insertedCount
    }

    public func clearExecutionLogs() throws {
        try ingestQueue.sync {
            try store.clearExecutionLogs()
            notifyChanged()
        }
    }

    // MARK: - Storage Usage & Cleanup (Shared NotifdexCore, Issues #110 & #185)

    public func selectiveCleanupCounts() throws -> SelectiveCleanupCounts {
        try ingestQueue.sync {
            try coreStore.selectiveCleanupCounts()
        }
    }

    public func previewAppStorageCleanup(
        appLabels: [String],
        includeProtected: Bool = false
    ) throws -> AppStorageCleanupPreview {
        try ingestQueue.sync {
            try coreStore.previewAppStorageCleanup(appLabels: appLabels, includeProtected: includeProtected)
        }
    }

    @discardableResult
    public func clearAppHistory(
        appLabels: [String],
        includeProtected: Bool = false,
        now: Double = Date().timeIntervalSince1970
    ) throws -> StorageCleanupResult {
        try ingestQueue.sync {
            let result = try coreStore.clearAppHistory(
                appLabels: appLabels,
                includeProtected: includeProtected,
                databaseURL: coreDatabaseURL,
                auxiliaryDatabaseURLs: [store.databaseURL],
                now: now
            )
            notifyChanged()
            return result
        }
    }

    @discardableResult
    public func clearSampleNotifications(
        now: Double = Date().timeIntervalSince1970
    ) throws -> StorageCleanupResult {
        try ingestQueue.sync {
            let result = try coreStore.clearSampleNotifications(
                databaseURL: coreDatabaseURL,
                auxiliaryDatabaseURLs: [store.databaseURL],
                now: now
            )
            notifyChanged()
            return result
        }
    }

    @discardableResult
    public func clearUserData(
        category: UserDataCleanupCategory,
        now: Double = Date().timeIntervalSince1970
    ) throws -> UserDataCleanupResult {
        try ingestQueue.sync {
            let deviceID = try store.loadOrCreateSettings().deviceID
            let result = try coreStore.clearUserData(
                category: category,
                originDeviceID: deviceID,
                databaseURL: coreDatabaseURL,
                auxiliaryDatabaseURLs: [store.databaseURL],
                now: now
            )
            notifyChanged()
            return result
        }
    }

    public func storageUsageReport(at now: Double = Date().timeIntervalSince1970) throws -> StorageUsageReport {
        try ingestQueue.sync {
            try coreStore.storageUsageReport(
                databaseURL: coreDatabaseURL,
                auxiliaryDatabaseURLs: [store.databaseURL],
                at: now
            )
        }
    }

    public func previewStorageCleanup(
        period: StorageCleanupPeriod,
        protection: StorageProtectionOptions = .all,
        now: Double = Date().timeIntervalSince1970
    ) throws -> StorageCleanupPreview {
        try ingestQueue.sync {
            try coreStore.previewStorageCleanup(
                period: period,
                protection: protection,
                databaseURL: coreDatabaseURL,
                auxiliaryDatabaseURLs: [store.databaseURL],
                now: now
            )
        }
    }

    @discardableResult
    public func performStorageCleanup(
        period: StorageCleanupPeriod,
        protection: StorageProtectionOptions = .all,
        now: Double = Date().timeIntervalSince1970
    ) throws -> StorageCleanupResult {
        try ingestQueue.sync {
            let result = try coreStore.performStorageCleanup(
                period: period,
                protection: protection,
                databaseURL: coreDatabaseURL,
                auxiliaryDatabaseURLs: [store.databaseURL],
                now: now
            )
            notifyChanged()
            return result
        }
    }

    @discardableResult
    public func compactDatabase(at now: Double = Date().timeIntervalSince1970) throws -> StorageCleanupResult {
        try ingestQueue.sync {
            let result = try coreStore.compactDatabase(
                databaseURL: coreDatabaseURL,
                auxiliaryDatabaseURLs: [store.databaseURL],
                at: now
            )
            notifyChanged()
            return result
        }
    }

    internal func performMaintenanceBarrierForTesting(_ work: () -> Void) {
        ingestQueue.sync(execute: work)
    }

    public static let darwinChangeNotificationName = "com.notifdex.ios.captureStoreDidChange"

    private func notifyChanged() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(Self.darwinChangeNotificationName as CFString),
            nil,
            nil,
            true
        )
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .notifdexCaptureStoreDidChange, object: nil)
        }
    }
}

#if DEBUG
public extension CaptureService {
    /// Creates an isolated, deterministic demo `CaptureService` in a temporary directory
    /// for App Store screenshot generation (`--screenshot-demo`). Never touches user data
    /// or CloudKit, and uses only generic app labels with zero third-party trademarks.
    static func makeScreenshotDemoService(
        at referenceDate: Date = Date(),
        directory: URL? = nil
    ) throws -> CaptureService {
        let baseDir = directory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-screenshot-demo", isDirectory: true)
        try? FileManager.default.removeItem(at: baseDir)
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)

        let legacyURL = baseDir.appendingPathComponent("ios-capture.db")
        let coreURL = baseDir.appendingPathComponent("notifdex-core.db")
        let legacyStore = try NotificationStore(databaseURL: legacyURL)
        let coreStore = try CaptureStore(path: coreURL.path)
        let service = CaptureService(store: legacyStore, coreStore: coreStore, coreDatabaseURL: coreURL)

        let demoDeviceID = "demo-iphone-17"
        let demoApps: [CaptureAppConfig] = [
            CaptureAppConfig(id: "messages", name: "Messages", labels: ["Messages"], enabled: true, isBuiltIn: true),
            CaptureAppConfig(id: "mail", name: "Mail", labels: ["Mail"], enabled: true, isBuiltIn: true),
            CaptureAppConfig(id: "team-chat", name: "Team Chat", labels: ["Team Chat"], enabled: true, isBuiltIn: false),
            CaptureAppConfig(id: "calendar", name: "Calendar", labels: ["Calendar"], enabled: true, isBuiltIn: false),
            CaptureAppConfig(id: "forum", name: "Forum", labels: ["Forum"], enabled: true, isBuiltIn: false)
        ]
        let demoSettings = CaptureSettingsState(
            deviceID: demoDeviceID,
            sourceID: "ios-demo-iphone",
            paused: false,
            apps: demoApps,
            verifiedAppLabels: ["Messages", "Mail", "Team Chat", "Calendar", "Forum"]
        )
        try legacyStore.saveSettings(demoSettings)

        // Pair synthetic local devices so Sync & Status shows active local-first + private iCloud sync state.
        try coreStore.pairDevice(deviceID: demoDeviceID, displayName: "My iPhone", platform: .iphone)
        try coreStore.pairDevice(deviceID: "demo-macbook-pro", displayName: "My MacBook Pro", platform: .mac)
        try coreStore.setAutoSyncEnabled(true)

        let now = referenceDate.timeIntervalSince1970

        struct DemoAlert {
            let app: String
            let title: String
            let subtitle: String?
            let body: String
            let minutesAgo: Double
            let read: Bool
            let flagged: Bool
            let saved: Bool
            let followUpHoursFromNow: Double?
            let personName: String?
        }

        let alerts: [DemoAlert] = [
            DemoAlert(
                app: "Messages",
                title: "Maya Lin",
                subtitle: nil,
                body: "Are we still on for coffee at 10:30 near the Ferry Building? I brought the studio sketches.",
                minutesAgo: 4,
                read: false,
                flagged: true,
                saved: false,
                followUpHoursFromNow: 1.5,
                personName: "Maya Lin"
            ),
            DemoAlert(
                app: "Mail",
                title: "David Chen",
                subtitle: "Q2 Design Review Agenda",
                body: "Shared the updated deck and timeline ahead of Thursday's walkthrough. Let me know if anything looks off.",
                minutesAgo: 18,
                read: false,
                flagged: true,
                saved: true,
                followUpHoursFromNow: 3.0,
                personName: "David Chen"
            ),
            DemoAlert(
                app: "Team Chat",
                title: "Priya Nair",
                subtitle: "#release-readiness",
                body: "Build 42 passed all regression checks. Ready to tag once we confirm the release notes.",
                minutesAgo: 35,
                read: false,
                flagged: false,
                saved: false,
                followUpHoursFromNow: 5.0,
                personName: "Priya Nair"
            ),
            DemoAlert(
                app: "Calendar",
                title: "Product Sync with Elena",
                subtitle: "Starts in 30 minutes · Studio B",
                body: "Review onboarding checklist, typography contrast, and weekend beta feedback.",
                minutesAgo: 52,
                read: true,
                flagged: false,
                saved: false,
                followUpHoursFromNow: nil,
                personName: "Elena Morales"
            ),
            DemoAlert(
                app: "Messages",
                title: "Marco Rossi",
                subtitle: nil,
                body: "Ceramic tile samples arrived early—happy to drop them by around 4 PM today.",
                minutesAgo: 88,
                read: true,
                flagged: false,
                saved: true,
                followUpHoursFromNow: 6.5,
                personName: "Marco Rossi"
            ),
            DemoAlert(
                app: "Forum",
                title: "Hannah Park",
                subtitle: "Neighborhood Run Club",
                body: "Saturday 8 AM coastal trail route is posted. Bringing extra water bottles to the trailhead.",
                minutesAgo: 140,
                read: true,
                flagged: false,
                saved: false,
                followUpHoursFromNow: nil,
                personName: "Hannah Park"
            ),
            DemoAlert(
                app: "Mail",
                title: "Claire Bennett",
                subtitle: "Invoice #2048 — Print Proofs",
                body: "Updated color proofs are ready for pickup. Reply anytime if you want a second set.",
                minutesAgo: 215,
                read: true,
                flagged: false,
                saved: true,
                followUpHoursFromNow: 24.0,
                personName: "Claire Bennett"
            )
        ]

        var personIDByName: [String: String] = [:]
        for item in alerts {
            let capturedAt = referenceDate.addingTimeInterval(-item.minutesAgo * 60)
            let payload = IncomingNotificationPayload(
                app: item.app,
                title: item.title,
                subtitle: item.subtitle,
                body: item.body,
                receivedAt: capturedAt,
                channel: .iosShortcuts,
                sourceMetadata: ["origin_ui": "screenshot_demo"]
            )
            let outcome = try service.ingest(payload)
            let recordID: Int64
            switch outcome {
            case .captured(let record), .duplicate(let record):
                recordID = record.id
            case .skipped:
                continue
            }

            if item.read {
                try service.setRead(recordID, read: true)
            }
            if item.flagged {
                try service.setFlag(recordID, flagged: true)
            }
            if item.saved {
                try service.setSaved(recordID, saved: true)
            }
            if let hours = item.followUpHoursFromNow {
                try service.scheduleFollowUp(recordID, dueAt: now + hours * 3600)
            }
            if let name = item.personName {
                if let existingID = personIDByName[name] {
                    try service.link(recordID, to: existingID)
                } else {
                    let personID = try service.createPerson(name: name, linking: recordID)
                    personIDByName[name] = personID
                }
            }
        }

        // Seed helpful person notes
        if let mayaID = personIDByName["Maya Lin"] {
            try service.addPersonNote(
                personID: mayaID,
                title: "Studio Collaboration",
                body: "Prefers morning coffee catch-ups near Embarcadero. Reviewing packaging typography next week."
            )
        }
        if let davidID = personIDByName["David Chen"] {
            try service.addPersonNote(
                personID: davidID,
                title: "Q2 Roadmap Context",
                body: "Leading design review on Thursday; send final copy updates by Wednesday evening."
            )
        }

        // Seed private personal notes
        let notes: [(title: String, body: String, hoursAgo: Double)] = [
            (
                "Q2 Launch Checklist",
                "Confirm release notes, verify offline capture behavior, and share beta invites with early testers.",
                1.2
            ),
            (
                "Coffee & Catch-up Notes",
                "Ask Maya about paper stock options for the print run and follow up with Marco on the tile delivery window.",
                4.5
            ),
            (
                "Weekend Trail Packing",
                "Light windbreaker, trail shoes, insulated bottle, and spare portable battery for Saturday morning.",
                14.0
            ),
            (
                "Reading & Reference List",
                "Local-first software architecture notes, calm notification design principles, and typography pairing ideas.",
                28.0
            ),
            (
                "Home Studio Lighting",
                "Warm 3000K desk lamp bulb replacement and cable tray mounts for the standing desk.",
                52.0
            )
        ]
        for note in notes {
            _ = try coreStore.savePersonalNote(
                nil,
                folderID: nil,
                title: note.title,
                body: note.body,
                at: now - note.hoursAgo * 3600
            )
        }

        // Seed hide rules to show noise-filtering capability
        try service.addHideRule(InboxRuleMatch(app: "Mail", field: .title, text: "Weekly Digest"))
        try service.addHideRule(InboxRuleMatch(app: "Forum", field: .body, text: "Promotional Offer"))
        try service.addHideRule(InboxRuleMatch(app: "Team Chat", field: .body, text: "Automated build passed"))

        return service
    }
}
#endif
