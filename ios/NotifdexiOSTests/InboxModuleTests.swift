import Foundation
import NotifdexCore
import XCTest
@testable import NotifdexiOS

@MainActor
final class InboxModuleTests: XCTestCase {
    private var tempDir: URL!
    private var dbURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("InboxModuleTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        dbURL = tempDir.appendingPathComponent("ios-capture.db")
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    private func makeService() throws -> CaptureService {
        let store = try NotificationStore(databaseURL: dbURL)
        return CaptureService(store: store)
    }

    private func seedObservations(
        in service: CaptureService,
        count: Int,
        appForIndex: (Int) -> String = { _ in "Messages" },
        baseTimestamp: Double = 1_766_000_000.0
    ) throws {
        for index in 0..<count {
            let app = appForIndex(index)
            _ = try service.coreStore.recordDirectObservation(
                sourceID: "ios-test-source",
                originDeviceID: "ios-test-device",
                appLabel: app,
                title: "Sender \(index)",
                subtitle: "",
                body: "Body \(index)",
                capturedAt: baseTimestamp + Double(index * 5),
                origin: .iphone,
                channel: .iosShortcuts,
                dedupWindowSeconds: 0
            )
        }
    }

    private func waitUntil(
        timeoutNanoseconds: UInt64 = 3_000_000_000,
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = DispatchTime.now().uptimeNanoseconds + timeoutNanoseconds
        while DispatchTime.now().uptimeNanoseconds < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }

    // MARK: - 1. Anchor Pagination Past 1,000 Items

    func testAnchorPaginationPastOneThousandItemsWithoutDuplicatesOrGaps() async throws {
        let service = try makeService()
        let totalCount = 1_050
        try seedObservations(in: service, count: totalCount)

        let store = InboxStore(
            repository: service.inboxRepository,
            changeBus: service.changeBus,
            pageSize: 200,
            defaults: nil
        )
        store.setActive(true)
        await store.reloadAsync()

        XCTAssertEqual(store.items.count, 200)
        XCTAssertTrue(store.hasMore)
        XCTAssertFalse(store.isLoadingMore)
        let initialRevision = store.itemsRevision

        var loadMoreCalls = 0
        while store.hasMore {
            await store.loadMoreAsync()
            loadMoreCalls += 1
            XCTAssertLessThanOrEqual(loadMoreCalls, 10, "Pagination should terminate cleanly")
        }

        XCTAssertEqual(loadMoreCalls, 5, "1,050 items with pageSize 200 should load 1 initial page + 5 appended pages")
        XCTAssertEqual(store.items.count, totalCount)
        XCTAssertEqual(Set(store.items.map(\.id)).count, totalCount, "Appended pages must not duplicate or skip items")
        XCTAssertFalse(store.hasMore)
        XCTAssertFalse(store.isLoadingMore)
        XCTAssertEqual(store.itemsRevision, initialRevision + loadMoreCalls)

        // Verify strict newest-first ordering across all 1,050 items.
        let newestIDs = store.items.map(\.id)
        for idx in 1..<store.items.count {
            let prev = store.items[idx - 1].primary
            let curr = store.items[idx].primary
            XCTAssertTrue(
                prev.capturedAt > curr.capturedAt || (prev.capturedAt == curr.capturedAt && prev.id > curr.id),
                "Items must remain strictly ordered newest-first across page boundaries"
            )
        }

        // Switch to oldest-first and verify full anchor pagination yields exact reverse order.
        store.captureOrder = .oldestFirst
        await store.reloadAsync()
        while store.hasMore {
            await store.loadMoreAsync()
        }
        XCTAssertEqual(store.items.map(\.id), newestIDs.reversed())
    }

    // MARK: - 2. Dirty-Flag Lazy Reload When Inactive

    func testDirtyFlagLazyReloadDefersReadsWhileInactiveAndRefreshesOnActivation() async throws {
        let service = try makeService()
        try seedObservations(in: service, count: 3)

        let store = InboxStore(
            repository: service.inboxRepository,
            changeBus: service.changeBus,
            pageSize: 50,
            defaults: nil
        )

        // Wait for StoreChangeBus subscription to attach.
        let subscribed = await waitUntil { service.changeBus.subscriberCount >= 1 }
        XCTAssertTrue(subscribed)

        // Initial load while active.
        store.setActive(true)
        await store.reloadAsync()
        XCTAssertEqual(store.items.count, 3)
        XCTAssertFalse(store.needsReload)

        // Deactivate and reset read instrumentation.
        store.setActive(false)
        service.coordinator.resetReadCounts()

        // Unrelated domain (.notes) should not dirty InboxStore or trigger reads.
        service.changeBus.publish([.notes])
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(store.needsReload)
        XCTAssertNil(service.coordinator.readCountsSnapshot()[.inbox])

        // Insert a new observation and publish .inbox while inactive.
        try seedObservations(in: service, count: 1, baseTimestamp: 1_767_000_000.0)
        service.changeBus.publish([.inbox])

        let becameDirty = await waitUntil { store.needsReload }
        XCTAssertTrue(becameDirty, "Inactive InboxStore must set needsReload = true on .inbox change")
        XCTAssertNil(
            service.coordinator.readCountsSnapshot()[.inbox],
            "Inactive InboxStore must perform zero SQLite inbox reads until reactivated"
        )
        XCTAssertEqual(store.items.count, 3, "Items remain untouched until activation")

        // Reactivating triggers reload, clears needsReload, and loads the 4th item.
        store.setActive(true)
        let reloaded = await waitUntil { !store.needsReload && store.items.count == 4 }
        XCTAssertTrue(reloaded)
        XCTAssertGreaterThanOrEqual(service.coordinator.readCountsSnapshot()[.inbox] ?? 0, 1)

        // Rules change while inactive also sets needsReload = true without querying.
        store.setActive(false)
        service.coordinator.resetReadCounts()
        service.changeBus.publish([.rules])
        let dirtyFromRules = await waitUntil { store.needsReload }
        XCTAssertTrue(dirtyFromRules)
        XCTAssertNil(service.coordinator.readCountsSnapshot()[.inbox])
    }

    // MARK: - 3. Scope-Bar Scroll State

    func testScopeBarScrollDriverCollapsesRevealsAndGuardsShortLists() {
        let driver = InboxScopeBarScrollDriver()
        let viewport: CGFloat = 700
        let expandedViewport: CGFloat = 744
        let longContent: CGFloat = 1_600

        // Short list never collapses.
        XCTAssertFalse(driver.update(with: InboxScrollMetrics(offsetY: 0, contentHeight: 760, containerHeight: viewport)))
        XCTAssertFalse(driver.update(with: InboxScrollMetrics(offsetY: 50, contentHeight: 760, containerHeight: viewport)))

        // Empty list resets cleanly.
        XCTAssertFalse(driver.update(with: InboxScrollMetrics(offsetY: 0, contentHeight: 0, containerHeight: viewport)))

        // Long list collapses after downward travel past thresholds.
        XCTAssertFalse(driver.update(with: InboxScrollMetrics(offsetY: 0, contentHeight: longContent, containerHeight: viewport)))
        XCTAssertFalse(driver.update(with: InboxScrollMetrics(offsetY: 20, contentHeight: longContent, containerHeight: viewport)))
        XCTAssertTrue(driver.update(with: InboxScrollMetrics(offsetY: 52, contentHeight: longContent, containerHeight: viewport)))
        XCTAssertTrue(driver.isCollapsed)

        // Container resize re-anchors without falsely revealing.
        XCTAssertTrue(driver.update(with: InboxScrollMetrics(offsetY: 36, contentHeight: longContent, containerHeight: expandedViewport)))

        // Bottom overscroll bounce-back does not falsely reveal.
        let maxOffset = longContent - expandedViewport
        XCTAssertTrue(driver.update(with: InboxScrollMetrics(offsetY: maxOffset, contentHeight: longContent, containerHeight: expandedViewport)))
        XCTAssertTrue(driver.update(with: InboxScrollMetrics(offsetY: maxOffset + 40, contentHeight: longContent, containerHeight: expandedViewport)))
        XCTAssertTrue(driver.update(with: InboxScrollMetrics(offsetY: maxOffset, contentHeight: longContent, containerHeight: expandedViewport)))

        // Genuine upward scroll past revealTravelThreshold (20pt) reveals.
        XCTAssertFalse(driver.update(with: InboxScrollMetrics(offsetY: 200, contentHeight: longContent, containerHeight: expandedViewport)))
        XCTAssertFalse(driver.isCollapsed)

        // Collapse again via downward travel, then verify explicit reveal() resets collapsed state.
        XCTAssertFalse(driver.update(with: InboxScrollMetrics(offsetY: 210, contentHeight: longContent, containerHeight: expandedViewport)))
        XCTAssertTrue(driver.update(with: InboxScrollMetrics(offsetY: 250, contentHeight: longContent, containerHeight: expandedViewport)))
        driver.reveal()
        XCTAssertFalse(driver.isCollapsed)
    }

    func testScopeBarScrollDriverHandlesFixedFrameScrollWithoutContainerResize() {
        let driver = InboxScopeBarScrollDriver()
        let fixedViewport: CGFloat = 744
        let longContent: CGFloat = 1_600

        // Continuous downward scroll with constant containerHeight collapses smoothly.
        XCTAssertFalse(driver.update(with: InboxScrollMetrics(offsetY: 0, contentHeight: longContent, containerHeight: fixedViewport)))
        XCTAssertFalse(driver.update(with: InboxScrollMetrics(offsetY: 24, contentHeight: longContent, containerHeight: fixedViewport)))
        XCTAssertTrue(driver.update(with: InboxScrollMetrics(offsetY: 40, contentHeight: longContent, containerHeight: fixedViewport)))
        // Continuing downward with no viewport resize stays collapsed.
        XCTAssertTrue(driver.update(with: InboxScrollMetrics(offsetY: 120, contentHeight: longContent, containerHeight: fixedViewport)))
        // Small upward jitter (< revealTravelThreshold) stays collapsed.
        XCTAssertTrue(driver.update(with: InboxScrollMetrics(offsetY: 108, contentHeight: longContent, containerHeight: fixedViewport)))
        // Sustained upward scroll (>= 20pt) reveals without needing a viewport resize.
        XCTAssertFalse(driver.update(with: InboxScrollMetrics(offsetY: 96, contentHeight: longContent, containerHeight: fixedViewport)))
    }

    // MARK: - 4. Generation Cancellation Prevents Stale Overwrites

    func testGenerationCancellationPreventsStaleLoadMoreOrFilterOverwrites() async throws {
        let service = try makeService()
        try seedObservations(
            in: service,
            count: 60,
            appForIndex: { $0.isMultiple(of: 2) ? "Messages" : "Mail" }
        )

        let store = InboxStore(
            repository: service.inboxRepository,
            changeBus: service.changeBus,
            pageSize: 15,
            defaults: nil
        )
        store.setActive(true)
        await store.reloadAsync()
        XCTAssertEqual(store.items.count, 15)
        XCTAssertTrue(store.hasMore)

        // Trigger loadMore() for "All", then immediately switch filter to "Mail" before loadMore settles.
        store.loadMore()
        store.selectedApp = "Mail"
        store.searchText = "Sender"
        store.searchText = ""
        await store.reloadAsync()

        // Allow any cancelled prior task to drain if still in flight.
        try? await Task.sleep(nanoseconds: 80_000_000)

        XCTAssertFalse(store.items.isEmpty)
        XCTAssertTrue(
            store.items.allSatisfy { $0.primary.app == "Mail" },
            "Stale loadMore/reload from previous generation must not overwrite or append into Mail-filtered items"
        )
        XCTAssertFalse(store.isLoadingMore)
    }

    // MARK: - 5. Duplicate setActive(true) During In-Flight Initial Load

    func testDuplicateSetActiveDuringInFlightInitialLoadDoesNotCancelAndRestart() async throws {
        let service = try makeService()
        try seedObservations(in: service, count: 3)
        service.coordinator.resetReadCounts()

        let store = InboxStore(
            repository: service.inboxRepository,
            changeBus: service.changeBus,
            pageSize: 50,
            defaults: nil
        )

        // Simulate RootTabView.onAppear immediately followed by InboxScreen.task calling setActive(true).
        store.setActive(true)
        store.setActive(true)

        let loaded = await waitUntil { store.hasCompletedInitialLoad && store.items.count == 3 }
        XCTAssertTrue(loaded)
        // Give any cancelled duplicate task a moment to settle if it had been spawned.
        try? await Task.sleep(nanoseconds: 50_000_000)

        // A single first-page fetch runs exactly 4 reads (page, hideRules, customHideRules, coreAppCounts).
        // If duplicate setActive(true) cancelled generation 1 and restarted generation 2, > 4 reads execute.
        let inboxReads = service.coordinator.readCountsSnapshot()[.inbox] ?? 0
        XCTAssertEqual(
            inboxReads,
            4,
            "Duplicate setActive(true) during an in-flight initial load must not cancel and restart the fetch"
        )
    }

    // MARK: - 6. Initial Fetch Failure Preserves Error State & Recovers on Retry

    func testInitialFetchFailurePreservesErrorStateAndRecoversOnRetryWithoutEmptyOnboarding() async throws {
        let service = try makeService()
        try seedObservations(in: service, count: 2)

        let store = InboxStore(
            repository: service.inboxRepository,
            changeBus: service.changeBus,
            pageSize: 50,
            defaults: nil
        )

        // Before initial load finishes, empty-state classification must be .loading, never .empty.
        XCTAssertEqual(
            InitialLoadEmptyState.resolve(
                hasCompletedInitialLoad: store.hasCompletedInitialLoad,
                errorMessage: store.errorMessage
            ),
            .loading
        )

        // Simulate transient SQLITE_BUSY during initial load.
        service.coordinator.setReadErrorInjectorForTesting { domain in
            domain == .inbox
                ? NSError(domain: "SQLite", code: 5, userInfo: [NSLocalizedDescriptionKey: "database is locked"])
                : nil
        }

        store.setActive(true)
        await store.reloadAsync()

        XCTAssertTrue(store.items.isEmpty)
        XCTAssertFalse(store.hasCompletedInitialLoad)
        XCTAssertTrue(store.needsReload)
        XCTAssertEqual(store.errorMessage, "database is locked")
        XCTAssertEqual(
            InitialLoadEmptyState.resolve(
                hasCompletedInitialLoad: store.hasCompletedInitialLoad,
                errorMessage: store.errorMessage
            ),
            .error("database is locked"),
            "Initial load failure must surface an error state rather than the fresh-install empty state"
        )

        // Clear transient error and retry.
        service.coordinator.setReadErrorInjectorForTesting(nil)
        await store.reloadAsync()

        XCTAssertEqual(store.items.count, 2)
        XCTAssertTrue(store.hasCompletedInitialLoad)
        XCTAssertFalse(store.needsReload)
        XCTAssertNil(store.errorMessage)
    }

    func testInitialLoadEmptyStateClassifiesTrueEmptyOnlyAfterCleanInitialLoad() async throws {
        let service = try makeService()

        let inboxStore = InboxStore(
            repository: service.inboxRepository,
            changeBus: service.changeBus,
            pageSize: 50,
            defaults: nil
        )
        let peopleStore = PeopleStore(
            repository: service.peopleRepository,
            changeBus: service.changeBus,
            defaults: nil
        )
        let notesStore = NotesStore(
            repository: service.notesRepository,
            changeBus: service.changeBus
        )

        XCTAssertEqual(
            InitialLoadEmptyState.resolve(hasCompletedInitialLoad: peopleStore.hasCompletedInitialLoad, errorMessage: peopleStore.errorMessage),
            .loading
        )
        XCTAssertEqual(
            InitialLoadEmptyState.resolve(hasCompletedInitialLoad: notesStore.hasLoaded, errorMessage: notesStore.errorMessage),
            .loading
        )

        inboxStore.setActive(true)
        await inboxStore.reloadAsync()
        await peopleStore.loadDirectory()
        await notesStore.reload()

        XCTAssertEqual(
            InitialLoadEmptyState.resolve(hasCompletedInitialLoad: inboxStore.hasCompletedInitialLoad, errorMessage: inboxStore.errorMessage),
            .empty
        )
        XCTAssertEqual(
            InitialLoadEmptyState.resolve(hasCompletedInitialLoad: peopleStore.hasCompletedInitialLoad, errorMessage: peopleStore.errorMessage),
            .empty
        )
        XCTAssertEqual(
            InitialLoadEmptyState.resolve(hasCompletedInitialLoad: notesStore.hasLoaded, errorMessage: notesStore.errorMessage),
            .empty
        )
    }

    // MARK: - 7. Issue #440 Sender Contacts & Name List Hide Rules on iOS

    func testSenderContactsHideRuleFailOpenAndActiveMatchingThroughRepository() async throws {
        let service = try makeService()
        let baseTimestamp = 1_766_100_000.0
        for (offset, title) in ["Jane Doe", "+1 (415) 555-0199", "Maybe: Alex Chen"].enumerated() {
            _ = try service.coreStore.recordDirectObservation(
                sourceID: "ios-test-source",
                originDeviceID: "ios-test-device",
                appLabel: "Phone",
                title: title,
                subtitle: "",
                body: "Missed Call",
                capturedAt: baseTimestamp + Double(offset * 10),
                origin: .iphone,
                channel: .iosShortcuts,
                dedupWindowSeconds: 0
            )
        }

        let phoneNotInContacts = CustomHideRule(
            apps: ["Phone"],
            combinator: .all,
            conditions: [CustomHideRuleCondition(field: .sender, op: .notInContacts)]
        )
        try await service.inboxRepository.saveCustomHideRule(phoneNotInContacts)

        // Before Contacts access is granted, rule must fail open (all 3 remain visible).
        try await service.inboxRepository.setAppleContactsLookupAuthState(.denied)
        let deniedPage = try await service.inboxRepository.fetchPage()
        XCTAssertEqual(deniedPage.items.count, 3)

        // Once Contacts lookup index is populated with Jane Doe, unknown number & Siri suggestion hide.
        let jane = AppleContactRecord(
            id: "c-jane",
            displayName: "Jane Doe",
            phoneNumbers: ["+1 (415) 555-0100"]
        )
        try await service.inboxRepository.replaceAppleContactsLookupIndex(
            contacts: [jane],
            authState: .authorized
        )

        let activePage = try await service.inboxRepository.fetchPage()
        XCTAssertEqual(activePage.items.map(\.primary.title), ["Jane Doe"])

        let hiddenPage = try await service.inboxRepository.fetchPage(scope: .hidden(app: nil))
        XCTAssertEqual(Set(hiddenPage.items.map(\.primary.title)), Set(["+1 (415) 555-0199", "Maybe: Alex Chen"]))

        // Verify Sender isNotOneOf exception composes with AND (Phone Contacts + approved VIP).
        let phoneWithVIP = CustomHideRule(
            id: phoneNotInContacts.id,
            apps: ["Phone"],
            combinator: .all,
            conditions: [
                CustomHideRuleCondition(field: .sender, op: .notInContacts),
                CustomHideRuleCondition(field: .sender, op: .isNotOneOf, values: ["+1 (415) 555-0199"]),
            ]
        )
        try await service.inboxRepository.saveCustomHideRule(phoneWithVIP)

        let vipPage = try await service.inboxRepository.fetchPage()
        XCTAssertEqual(Set(vipPage.items.map(\.primary.title)), Set(["Jane Doe", "+1 (415) 555-0199"]))
    }

    func testCustomHideRulePrefillFromSingleAndMultipleEntries() async throws {
        let service = try makeService()
        let baseTimestamp = 1_766_200_000.0
        for (offset, pair) in [("+1 (415) 555-0199", "Missed Call"), ("Spam Risk", "Voicemail")].enumerated() {
            _ = try service.coreStore.recordDirectObservation(
                sourceID: "ios-test-source",
                originDeviceID: "ios-test-device",
                appLabel: "Phone",
                title: pair.0,
                subtitle: "",
                body: pair.1,
                capturedAt: baseTimestamp + Double(offset * 10),
                origin: .iphone,
                channel: .iosShortcuts,
                dedupWindowSeconds: 0
            )
        }

        let page = try await service.inboxRepository.fetchPage(order: .oldestFirst)
        XCTAssertEqual(page.items.count, 2)
        let first = page.items[0].primary
        let second = page.items[1].primary

        let singlePrefill = CustomHideRuleEditorSheet.prefillAppsAndConditions(from: [first])
        XCTAssertEqual(singlePrefill.apps, ["Phone"])
        XCTAssertEqual(singlePrefill.conditions.count, 1)
        XCTAssertEqual(singlePrefill.conditions[0].field, CustomHideRuleConditionField.title)
        XCTAssertEqual(singlePrefill.conditions[0].value, "+1 (415) 555-0199")

        let multiPrefill = CustomHideRuleEditorSheet.prefillAppsAndConditions(from: [first, second, first])
        XCTAssertEqual(multiPrefill.apps, ["Phone"])
        XCTAssertEqual(multiPrefill.conditions.count, 1)
        XCTAssertEqual(multiPrefill.conditions[0].field, CustomHideRuleConditionField.sender)
        XCTAssertEqual(multiPrefill.conditions[0].op, CustomHideRuleConditionOperator.isOneOf)
        XCTAssertEqual(multiPrefill.conditions[0].values, ["+1 (415) 555-0199", "Spam Risk"])
    }
}
