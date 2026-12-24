import Foundation
import NotifdexCore

public struct TodayFollowUpsSnapshot: @unchecked Sendable {
    public let allFollowUpsCount: Int
    public let countsByWorkspace: [String: Int]
    public let items: [HybridInboxItem]
    public let workspaces: [WorkspaceRecord]
    public let resolvedWorkspaceID: String?

    public init(
        allFollowUpsCount: Int,
        countsByWorkspace: [String: Int],
        items: [HybridInboxItem],
        workspaces: [WorkspaceRecord],
        resolvedWorkspaceID: String?
    ) {
        self.allFollowUpsCount = allFollowUpsCount
        self.countsByWorkspace = countsByWorkspace
        self.items = items
        self.workspaces = workspaces
        self.resolvedWorkspaceID = resolvedWorkspaceID
    }
}

/// Async domain repository for Today follow-ups, workspace filtering/counts, and Calendar event links.
public final class TodayCalendarRepository: @unchecked Sendable {
    private let coordinator: DatabaseCoordinator
    private let changeBus: StoreChangeBus

    public init(coordinator: DatabaseCoordinator, changeBus: StoreChangeBus) {
        self.coordinator = coordinator
        self.changeBus = changeBus
    }

    // MARK: - Follow-up Queries

    /// Fetches open follow-ups in a single SQLite query, computing workspace counts and optional workspace filter in memory.
    public func fetchFollowUpsSnapshot(
        workspaceID: String? = nil,
        order: InboxQuery.Order = .oldestFirst
    ) async throws -> TodayFollowUpsSnapshot {
        try await coordinator.read(domain: .followUps) { store in
            let workspaces = try store.workspaces()
            let resolvedWS: String?
            if let workspaceID, workspaces.contains(where: { $0.id == workspaceID }) {
                resolvedWS = workspaceID
            } else {
                resolvedWS = nil
            }

            let allFollowUps = try store.collapsedInbox(
                InboxQuery(scope: .followUps, limit: 400, order: order, workspaceID: nil)
            )
            let personIDs = Set(allFollowUps.compactMap(\.primary.personID))
            var wsByPerson: [String: Set<String>] = [:]
            for personID in personIDs {
                let ids = try store.workspaceIDs(for: personID)
                if !ids.isEmpty {
                    wsByPerson[personID] = ids
                }
            }

            var countsByWorkspace: [String: Int] = [:]
            for item in allFollowUps {
                guard let personID = item.primary.personID,
                      let memberWorkspaces = wsByPerson[personID] else { continue }
                for wsID in memberWorkspaces {
                    countsByWorkspace[wsID, default: 0] += 1
                }
            }

            let filteredItems: [HybridInboxItem]
            if let activeWS = resolvedWS {
                filteredItems = allFollowUps.filter { item in
                    guard let personID = item.primary.personID else { return false }
                    return wsByPerson[personID]?.contains(activeWS) == true
                }
            } else {
                filteredItems = allFollowUps
            }

            return TodayFollowUpsSnapshot(
                allFollowUpsCount: allFollowUps.count,
                countsByWorkspace: countsByWorkspace,
                items: filteredItems,
                workspaces: workspaces,
                resolvedWorkspaceID: resolvedWS
            )
        }
    }

    public func fetchFollowUps(
        workspaceID: String? = nil,
        order: InboxQuery.Order = .oldestFirst
    ) async throws -> [HybridInboxItem] {
        try await coordinator.read(domain: .followUps) { store in
            try store.collapsedInbox(
                InboxQuery(scope: .followUps, limit: 400, order: order, workspaceID: workspaceID)
            )
        }
    }

    // MARK: - Follow-up Mutations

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

    // MARK: - Calendar Links

    public func calendarLinks(forObservationID observationID: Int64) async throws -> [CalendarEventLink] {
        try await coordinator.read(domain: .calendar) { store in
            try store.calendarLinks(forObservationID: observationID)
        }
    }

    public func allCalendarLinks() async throws -> [CalendarEventLink] {
        try await coordinator.read(domain: .calendar) { store in
            try store.allCalendarLinks()
        }
    }

    public func linkedObservations(for eventKey: CalendarEventLinkKey) async throws -> [InboxEntry] {
        try await coordinator.read(domain: .calendar) { store in
            try store.linkedObservations(for: eventKey)
        }
    }

    public func linkCalendarEvent(
        _ event: CalendarEventRecord,
        to observationID: Int64,
        alsoScheduleFollowUp: Bool = false
    ) async throws {
        let link = CalendarEventLink(observationID: observationID, event: event)
        let startAt = event.startDate.timeIntervalSince1970
        try await coordinator.write { store, _ in
            try store.linkObservationToCalendarEvent(link)
            if alsoScheduleFollowUp {
                try store.schedule(observationID, dueAt: startAt)
            }
        }
        changeBus.publish(alsoScheduleFollowUp ? [.followUps, .inbox] : [.followUps])
    }

    public func unlinkCalendarEvent(_ key: CalendarEventLinkKey, from observationID: Int64) async throws {
        try await coordinator.write { store, _ in
            try store.unlinkObservationFromCalendarEvent(observationID: observationID, key: key)
        }
        changeBus.publish([.followUps])
    }
}
