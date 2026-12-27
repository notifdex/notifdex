import Foundation
import NotifdexArchive
import NotifdexConnectors
import NotifdexCore
import XCTest
@testable import NotifdexiOS

final class CoreSpineRepositoryTests: XCTestCase {
    private var tempDir: URL!
    private var dbURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CoreSpineRepositoryTests-\(UUID().uuidString)", isDirectory: true)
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

    // MARK: - 1. CaptureIngestService & Shortcuts Isolation

    func testCaptureNotificationIntentWorksWithStandaloneCaptureIngestService() throws {
        let store = try NotificationStore(databaseURL: dbURL)
        let coreURL = tempDir.appendingPathComponent("notifdex-core.db")
        let coreStore = try CaptureStore(path: coreURL.path)
        let ingestService = CaptureIngestService(
            store: store,
            coreStore: coreStore,
            coreDatabaseURL: coreURL
        )

        let message = try CaptureNotificationIntent.execute(
            app: "Messages",
            title: "Maya Lin",
            subtitle: nil,
            body: "Standalone ingest works without AppViewModel",
            receivedAt: Date(timeIntervalSince1970: 1_765_500_000),
            ingestService: ingestService
        )
        XCTAssertTrue(message.contains("Captured Messages"))
        XCTAssertEqual(try coreStore.observationCount(), 1)
    }

    // MARK: - 2. DatabaseCoordinator Concurrent WAL Reads & Instrumentation

    func testDatabaseCoordinatorExecutesConcurrentWALReadsInParallelAndTracksDomains() async throws {
        let service = try makeService()
        _ = try service.ingest(IncomingNotificationPayload(
            app: "Messages",
            title: "Concurrency Check",
            subtitle: nil,
            body: "WAL read pool test",
            receivedAt: Date(timeIntervalSince1970: 1_765_500_100)
        ))
        service.coordinator.resetReadCounts()

        // Use two semaphores to prove reader B enters its SQLite read while reader A is still inside its read.
        // If reads serialized behind a single queue, this would deadlock/timeout.
        let readerAEntered = DispatchSemaphore(value: 0)
        let readerBEntered = DispatchSemaphore(value: 0)

        let coord = service.coordinator
        async let countA: Int = coord.read(domain: .inbox) { store in
            XCTAssertTrue(store.isReadOnly, "Pooled reader must be strictly read-only (PRAGMA query_only = ON)")
            let count = try store.observationCount()
            readerAEntered.signal()
            let overlap = readerBEntered.wait(timeout: .now() + 3.0)
            XCTAssertEqual(overlap, .success, "Second WAL reader should execute concurrently while first reader is active")
            return count
        }

        async let countB: Int = coord.read(domain: .people) { store in
            XCTAssertTrue(store.isReadOnly, "Pooled reader must be strictly read-only (PRAGMA query_only = ON)")
            _ = readerAEntered.wait(timeout: .now() + 3.0)
            let count = try store.observationCount()
            readerBEntered.signal()
            return count
        }

        let (a, b) = try await (countA, countB)
        XCTAssertEqual(a, 1)
        XCTAssertEqual(b, 1)

        let metrics = coord.readCountsSnapshot()
        XCTAssertEqual(metrics[.inbox], 1)
        XCTAssertEqual(metrics[.people], 1)
        XCTAssertNil(metrics[.notes])
        XCTAssertNil(metrics[.followUps])
    }

    func testDatabaseCoordinatorFallbackSerializesCoreStoreReads() async throws {
        let legacyStore = try NotificationStore(databaseURL: dbURL)
        let coreURL = tempDir.appendingPathComponent("core-real.db")
        let coreStore = try CaptureStore(path: coreURL.path)
        // Point coreDatabaseURL to a missing path so CaptureStore(readOnlyPath:) fails and triggers fallback.
        let missingReadOnlyURL = tempDir.appendingPathComponent("missing-dir/unavailable.db")
        let coord = DatabaseCoordinator(
            coreStore: coreStore,
            legacyStore: legacyStore,
            coreDatabaseURL: missingReadOnlyURL,
            readPoolSize: 3
        )

        final class ConcurrencyTracker: @unchecked Sendable {
            private let lock = NSLock()
            private var active = 0
            private var maxActive = 0

            func enter() {
                lock.withLock {
                    active += 1
                    if active > maxActive {
                        maxActive = active
                    }
                }
            }

            func leave() {
                lock.withLock {
                    active -= 1
                }
            }

            var peak: Int {
                lock.withLock { maxActive }
            }
        }

        let tracker = ConcurrencyTracker()
        try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    try await coord.read(domain: .inbox) { store in
                        tracker.enter()
                        defer { tracker.leave() }
                        Thread.sleep(forTimeInterval: 0.04)
                        return try store.observationCount()
                    }
                }
            }
            group.addTask {
                try await coord.write { store, _ in
                    tracker.enter()
                    defer { tracker.leave() }
                    Thread.sleep(forTimeInterval: 0.04)
                    return try store.observationCount()
                }
            }
            for try await count in group {
                XCTAssertEqual(count, 0)
            }
        }

        XCTAssertEqual(
            tracker.peak,
            1,
            "Fallback reads onto coreStore must serialize on writeQueue and never access coreStore concurrently"
        )
    }

    // MARK: - 3. StoreChangeBus Multi-Subscriber Fan-Out

    func testStoreChangeBusFansOutToMultipleSubscribersAndFiltersByDomain() async {
        let bus = StoreChangeBus()
        let streamA = bus.events()
        let streamB = bus.events()
        let peopleOnly = bus.events(matching: [.people])

        let taskA = Task<[StoreChangeDomain], Never> {
            var received: [StoreChangeDomain] = []
            for await event in streamA {
                received.append(event)
                if received.count == 2 { break }
            }
            return received
        }

        let taskB = Task<[StoreChangeDomain], Never> {
            var received: [StoreChangeDomain] = []
            for await event in streamB {
                received.append(event)
                if received.count == 2 { break }
            }
            return received
        }

        let taskPeople = Task<[StoreChangeDomain], Never> {
            var received: [StoreChangeDomain] = []
            for await event in peopleOnly {
                received.append(event)
                if received.count == 1 { break }
            }
            return received
        }

        // Wait briefly for all 3 subscribers to register.
        for _ in 0..<50 where bus.subscriberCount < 3 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(bus.subscriberCount, 3)

        bus.publish([.inbox])
        bus.publish([.people, .inbox])

        let receivedA = await taskA.value
        let receivedB = await taskB.value
        let receivedPeople = await taskPeople.value

        XCTAssertEqual(receivedA, [[.inbox], [.people, .inbox]])
        XCTAssertEqual(receivedB, [[.inbox], [.people, .inbox]])
        XCTAssertEqual(receivedPeople, [[.people, .inbox]])
    }

    // MARK: - 4. InboxRepository Keyset Pagination & Domain Events

    func testInboxRepositoryKeysetPaginationCoversAllItemsWithoutDuplicatesOrGaps() async throws {
        let service = try makeService()
        let base = 1_765_600_000.0
        for index in 0..<7 {
            _ = try service.ingest(IncomingNotificationPayload(
                app: "Messages",
                title: "Sender \(index)",
                subtitle: nil,
                body: "Message body \(index)",
                receivedAt: Date(timeIntervalSince1970: base + Double(index * 60))
            ))
        }

        // Newest-first pagination in pages of 3 -> 3 + 3 + 1 = 7 distinct items.
        var collectedNewest: [Int64] = []
        var anchor: InboxPageAnchor? = nil
        var pages = 0
        repeat {
            let page = try await service.inboxRepository.fetchPage(
                order: .newestFirst,
                limit: 3,
                after: anchor
            )
            collectedNewest.append(contentsOf: page.items.map(\.id))
            anchor = page.nextAnchor
            pages += 1
            if !page.hasMore {
                XCTAssertNil(page.nextAnchor)
            }
        } while anchor != nil

        XCTAssertEqual(pages, 3)
        XCTAssertEqual(collectedNewest.count, 7)
        XCTAssertEqual(Set(collectedNewest).count, 7)

        // Oldest-first pagination returns the exact reverse order.
        var collectedOldest: [Int64] = []
        anchor = nil
        repeat {
            let page = try await service.inboxRepository.fetchPage(
                order: .oldestFirst,
                limit: 3,
                after: anchor
            )
            collectedOldest.append(contentsOf: page.items.map(\.id))
            anchor = page.nextAnchor
        } while anchor != nil

        XCTAssertEqual(collectedOldest, collectedNewest.reversed())
    }

    func testRepositoriesPublishExactAffectedDomains() async throws {
        let service = try makeService()
        _ = try service.ingest(IncomingNotificationPayload(
            app: "Mail",
            title: "Domain Event Test",
            subtitle: nil,
            body: "Check domain invalidation",
            receivedAt: Date(timeIntervalSince1970: 1_765_700_000)
        ))
        let firstPage = try await service.inboxRepository.fetchPage(limit: 10)
        let obsID = try XCTUnwrap(firstPage.items.first?.id)

        let stream = service.changeBus.events()
        let collector = Task<[StoreChangeDomain], Never> {
            var events: [StoreChangeDomain] = []
            for await event in stream {
                events.append(event)
                if events.count == 3 { break }
            }
            return events
        }
        for _ in 0..<50 where service.changeBus.subscriberCount < 1 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }

        _ = try await service.inboxRepository.setRead([obsID], read: true)
        try await service.todayCalendarRepository.scheduleFollowUp(obsID, dueAt: 1_765_703_600)
        try await service.notesRepository.savePersonalNote(folderID: nil, title: "Standup", body: "Notes body")

        let events = await collector.value
        XCTAssertEqual(events, [
            [.inbox],
            [.inbox, .followUps],
            [.notes]
        ])
    }

    // MARK: - 5. Domain Repositories End-to-End (People, Today, Notes, SettingsSync)

    func testDomainRepositoriesWorkIndependentlyAndPreserveZeroCrossDomainReads() async throws {
        let service = try makeService()
        _ = try service.ingest(IncomingNotificationPayload(
            app: "Mail",
            title: "Priya Nair",
            subtitle: nil,
            body: "Follow up on launch",
            receivedAt: Date(timeIntervalSince1970: 1_765_800_000)
        ))

        // Inbox-only fetch records only .inbox reads — zero People, Today, Notes, or Logs reads.
        service.coordinator.resetReadCounts()
        let inboxPage = try await service.inboxRepository.fetchPage(limit: 50)
        XCTAssertEqual(inboxPage.items.count, 1)
        let afterInbox = service.coordinator.readCountsSnapshot()
        XCTAssertEqual(afterInbox[.inbox], 1)
        XCTAssertNil(afterInbox[.people])
        XCTAssertNil(afterInbox[.followUps])
        XCTAssertNil(afterInbox[.notes])
        XCTAssertNil(afterInbox[.logs])

        // People + Workspace + Today follow-up snapshot.
        let wsID = try await service.peopleRepository.createWorkspace(name: "Work")
        let personID = try await service.peopleRepository.createPerson(
            name: "Priya Nair",
            linking: inboxPage.items[0].id,
            workspaces: [wsID]
        )
        try await service.todayCalendarRepository.scheduleFollowUp(inboxPage.items[0].id, dueAt: 1_765_803_600)

        let directory = try await service.peopleRepository.fetchDirectory()
        XCTAssertEqual(directory.people.map(\.id), [personID])
        XCTAssertEqual(directory.workspaceIDsByPerson[personID], [wsID])

        let todaySnapshot = try await service.todayCalendarRepository.fetchFollowUpsSnapshot(workspaceID: wsID)
        XCTAssertEqual(todaySnapshot.allFollowUpsCount, 1)
        XCTAssertEqual(todaySnapshot.countsByWorkspace[wsID], 1)
        XCTAssertEqual(todaySnapshot.items.count, 1)

        // Notes repository round-trip.
        try await service.notesRepository.savePersonalNote(folderID: nil, title: "Launch Plan", body: "Ship stack 2")
        let notesSnapshot = try await service.notesRepository.fetchNotesSnapshot()
        XCTAssertEqual(notesSnapshot.notes.count, 1)
        XCTAssertEqual(notesSnapshot.notes[0].title, "Launch Plan")

        // SettingsSync repository round-trip.
        let settingsSnapshot = try await service.settingsSyncRepository.fetchSnapshot()
        XCTAssertEqual(settingsSnapshot.stats.totalCount, 1)
        XCTAssertFalse(settingsSnapshot.isSyncPaired)
    }

    func testSettingsSyncRepositoryRunSyncSerializesCoreStoreAccessOnWriteQueue() async throws {
        let service = try makeService()
        try await service.settingsSyncRepository.enableAndPairLocalSync(displayName: "Test iPhone")

        final class SerializedCheckTransport: SyncTransport, @unchecked Sendable {
            let coordinator: DatabaseCoordinator
            let pullStarted = DispatchSemaphore(value: 0)
            private let lock = NSLock()
            private var _pullRanAfterWriteUnblocked = false
            private var _writeSucceededDuringPull = false
            private var _writeSucceededDuringPush = false

            init(coordinator: DatabaseCoordinator) {
                self.coordinator = coordinator
            }

            var writeSucceededDuringPull: Bool { lock.withLock { _writeSucceededDuringPull } }
            var writeSucceededDuringPush: Bool { lock.withLock { _writeSucceededDuringPush } }

            func pull(since token: Data?) async throws -> SyncPullResult {
                pullStarted.signal()
                // Prove writeQueue is NOT held while transport.pull awaits network I/O.
                let count = try await coordinator.write { store, _ in
                    try store.observationCount()
                }
                lock.withLock { _writeSucceededDuringPull = (count >= 0) }
                return SyncPullResult(batches: [], nextToken: Data("tok-1".utf8))
            }

            func push(_ batch: SyncBatch) async throws {
                // Prove writeQueue is NOT held while transport.push awaits network I/O.
                let count = try await coordinator.write { store, _ in
                    try store.observationCount()
                }
                lock.withLock { _writeSucceededDuringPush = (count >= 0) }
            }
        }

        let transport = SerializedCheckTransport(coordinator: service.coordinator)
        let writeQueueBlocked = DispatchSemaphore(value: 0)
        let releaseWriteQueue = DispatchSemaphore(value: 0)

        let blocker = Task.detached {
            service.coordinator.withBlockedWriteQueueForTesting {
                writeQueueBlocked.signal()
                _ = releaseWriteQueue.wait(timeout: .now() + 3.0)
            }
        }
        XCTAssertEqual(writeQueueBlocked.wait(timeout: .now() + 2.0), .success)

        let syncTask = Task {
            try await service.settingsSyncRepository.runSync(using: transport)
        }

        // While writeQueue is blocked, runSync MUST wait before entering transport.pull
        // (because pre-pull DB reads/writes must serialize on writeQueue).
        let enteredWhileBlocked = transport.pullStarted.wait(timeout: .now() + 0.15)
        releaseWriteQueue.signal()
        await blocker.value

        XCTAssertEqual(
            enteredWhileBlocked,
            .timedOut,
            "SettingsSyncRepository.runSync must serialize pre-pull coreStore access on writeQueue"
        )

        let result = try await syncTask.value
        XCTAssertGreaterThan(result.syncedAt, 0)
        XCTAssertTrue(transport.writeSucceededDuringPull, "writeQueue must be released during transport.pull")
        XCTAssertTrue(transport.writeSucceededDuringPush, "writeQueue must be released during transport.push")
    }

    func testSharedLazyArchiveStoreToggleNativeReplyHandoffAttributionAndPersonNotesSummary() async throws {
        let service = try makeService()
        let archiveURL = tempDir.appendingPathComponent("shared-archive.sqlite")
        let openCounterLock = NSLock()
        var openCount = 0
        let tokenStore = InMemoryTokenStore(initialTokens: ["github:77": "ghp_ios_shared_test"])
        let githubReplyConnector = GitHubReplyConnector(tokenStore: tokenStore)

        let archiveRepo = ArchiveRepository(
            storeFactory: {
                openCounterLock.withLock { openCount += 1 }
                return try ArchiveStore(databaseURL: archiveURL)
            },
            changeBus: service.changeBus,
            tokenStore: tokenStore
        )
        var handoffProviders = ClosedAppsHandoffProvider.allProviders()
        handoffProviders[githubReplyConnector.providerID] = githubReplyConnector
        let replyCoordinator = ArchiveReplyCoordinator(
            archiveRepository: archiveRepo,
            nativeProviders: [githubReplyConnector.providerID: githubReplyConnector],
            handoffProviders: handoffProviders
        )
        defer { archiveRepo.closeStore() }

        // Cold-launch invariant: zero ArchiveStore opens on init.
        XCTAssertFalse(archiveRepo.isStoreOpened)
        XCTAssertFalse(replyCoordinator.isStoreOpened)
        XCTAssertEqual(openCounterLock.withLock { openCount }, 0)

        // Seed a Phase 1 read-only GitHub account + conversation via the shared store.
        let conversation = ArchiveConversation(
            conversationID: "github:77::github:notifdex/notifdex#443",
            accountID: "github:77",
            appID: "GitHub",
            providerThreadID: "github:notifdex/notifdex#443",
            subject: "Phase 2 Shared Store",
            lastMessageAt: Date(timeIntervalSince1970: 1_766_900_000)
        )
        try await archiveRepo.performStoreWrite { store in
            try store.upsertAccount(ConnectorAccount(
                accountID: "github:77",
                providerID: "github",
                accountHandle: "github:octocat",
                enabledCapabilities: [.historyRead, .threadHydration]
            ))
            try store.upsertConversation(conversation)
        }

        // Both repository and coordinator share the single lazy ArchiveStore instance.
        XCTAssertTrue(archiveRepo.isStoreOpened)
        XCTAssertTrue(replyCoordinator.isStoreOpened)
        XCTAssertEqual(openCounterLock.withLock { openCount }, 1)

        let initialPlan = try await replyCoordinator.resolveReplyRoutePlan(
            appID: "GitHub",
            conversation: conversation
        )
        XCTAssertFalse(initialPlan.canReplyNatively)
        XCTAssertEqual(openCounterLock.withLock { openCount }, 1)

        // Toggle .nativeReply ON -> publishes .archive and switches ReplyRoutePlan to .nativeAPI.
        let archiveBusExpectation = expectation(description: "StoreChangeBus emits .archive on native reply toggle")
        let busTask = Task {
            for await _ in archiveRepo.changeBus.events(matching: .archive) {
                archiveBusExpectation.fulfill()
                break
            }
        }
        try await Task.sleep(nanoseconds: 30_000_000)
        let enabledAccount = try await archiveRepo.setNativeReplyEnabled(true, accountID: "github:77")
        XCTAssertTrue(enabledAccount.enabledCapabilities.contains(.nativeReply))
        await fulfillment(of: [archiveBusExpectation], timeout: 2.0)
        busTask.cancel()

        let nativePlan = try await replyCoordinator.resolveReplyRoutePlan(
            appID: "GitHub",
            conversation: conversation
        )
        XCTAssertTrue(nativePlan.canReplyNatively)
        XCTAssertEqual(openCounterLock.withLock { openCount }, 1)

        // Handoff reply with observationID + participants surfaces in both thread and handle timeline.
        let participants = ArchiveRepository.handoffParticipants(
            conversationID: "handoff::obs::501",
            appID: "WhatsApp",
            personHandles: [ContactChannelHandle(platform: "WhatsApp", identifier: "+14155550199")],
            displayName: "Alex Rivera"
        )
        _ = try await replyCoordinator.recordHandoffReply(
            conversationID: "handoff::obs::501",
            appID: "WhatsApp",
            subject: "Alex Rivera",
            senderHandle: "self",
            bodyPlain: "Sending handoff from iOS test",
            observationID: 501,
            participants: participants
        )
        let fetchedThread = try await archiveRepo.threadForObservation(501)
        XCTAssertEqual(fetchedThread?.messages.count, 1)
        let fetchedTimeline = try await archiveRepo.timelineForHandles(["whatsapp:+14155550199"])
        XCTAssertEqual(fetchedTimeline.count, 1)
        XCTAssertEqual(openCounterLock.withLock { openCount }, 1)

        // Read-only PersonNotes summary off-main-actor via PeopleRepository.
        let personID = try await service.peopleRepository.createPerson(name: "Alex Rivera")
        try await service.peopleRepository.addPersonNote(
            personID: personID,
            title: "Preferences",
            body: "Prefers concise updates before noon"
        )
        let summary = try await service.peopleRepository.fetchPersonNotesSummary(personID: personID)
        XCTAssertEqual(summary, "Preferences: Prefers concise updates before noon")
    }

    func testConnectedAccountsProviderFilterReturnsOnlyGitHubAccounts() async throws {
        let service = try makeService()
        let archiveURL = tempDir.appendingPathComponent("archive-filter-regression.sqlite")
        let archiveRepo = ArchiveRepository(
            databaseURL: archiveURL,
            changeBus: service.changeBus,
            tokenStore: InMemoryTokenStore()
        )
        defer { archiveRepo.closeStore() }

        try await archiveRepo.performStoreWrite { store in
            try store.upsertAccount(ConnectorAccount(
                accountID: "github:101",
                providerID: "github",
                accountHandle: "github:octocat",
                enabledCapabilities: [.historyRead, .threadHydration]
            ))
            try store.upsertAccount(ConnectorAccount(
                accountID: "linear:usr_42",
                providerID: "linear",
                accountHandle: "linear:octocat",
                enabledCapabilities: [.historyRead, .threadHydration]
            ))
            try store.upsertAccount(ConnectorAccount(
                accountID: "export::linkedin_export::alice",
                providerID: "linkedin_export",
                accountHandle: "linkedin:alice",
                enabledCapabilities: [.historyRead]
            ))
            try store.upsertAccount(ConnectorAccount(
                accountID: "local::handoff::whatsapp",
                providerID: "whatsapp",
                accountHandle: "local:self",
                enabledCapabilities: [.handoffReply]
            ))
        }

        let allAccounts = try await archiveRepo.connectedAccounts()
        XCTAssertEqual(allAccounts.count, 4)

        let githubOnly = try await archiveRepo.connectedAccounts(providerID: ArchiveRepository.githubProviderID)
        XCTAssertEqual(githubOnly.map(\.accountID), ["github:101"])
        XCTAssertEqual(githubOnly.map(\.providerID), ["github"])

        let linearOnly = try await archiveRepo.connectedLinearAccounts()
        XCTAssertEqual(linearOnly.map(\.accountID), ["linear:usr_42"])
    }

    @MainActor
    func testOfficialExportImportRunsReadOnlyReconciliationWithoutColdLaunchIO() async throws {
        let service = try makeService()
        try service.enableOrAddApp(named: "LinkedIn")
        let receivedAt = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-03-14T16:05:00Z"))

        _ = try service.ingest(IncomingNotificationPayload(
            app: "LinkedIn",
            title: "Bob Chen",
            subtitle: "Intro, Q2",
            body: "Sounds great, Alice! Let's review the Q2 roadmap.",
            receivedAt: receivedAt
        ))

        service.coordinator.resetReadCounts()
        let dependencies = AppDependencies(service: service, isScreenshotDemo: true)

        // Cold-launch invariant: zero eager SQLite reads and archive.sqlite stays unopened.
        XCTAssertTrue(service.coordinator.readCountsSnapshot().isEmpty)
        XCTAssertFalse(dependencies.archiveRepository.isStoreOpened)

        let beforePage = try await service.inboxRepository.fetchPage(
            scope: .inbox(app: nil, saved: false),
            readFilter: .all,
            search: "",
            order: .newestFirst,
            limit: 10,
            after: nil,
            includeUnreadCount: false
        )
        let primaryAlert = try XCTUnwrap(beforePage.items.first?.primary)

        let csv = """
        Conversation ID,From,To,Date,Subject,Content
        conv-li-reconcile-1,"Alice Rivera","Bob Chen",2026-03-14 15:30:45 UTC,"Intro, Q2","Hi Bob, let's sync on Q2."
        conv-li-reconcile-1,"Bob Chen","Alice Rivera",2026-03-14T16:05:00Z,"Intro, Q2","Sounds great, Alice! Let's review the Q2 roadmap."
        """
        let csvURL = tempDir.appendingPathComponent("messages.csv")
        try Data(csv.utf8).write(to: csvURL)

        let summary = try await dependencies.archiveRepository.importOfficialExport(
            from: csvURL,
            ownerHandleHint: "alice rivera",
            importer: { url, store, owner in
                try ArchiveExportImporter().importFile(at: url, into: store, ownerHandleHint: owner)
            }
        )
        XCTAssertEqual(summary.sourceKind, .linkedin)
        XCTAssertEqual(summary.conversationsImported, 1)
        XCTAssertEqual(summary.messagesImported, 2)

        // Post-import ArchiveReconciler pass should link the captured observation to the imported thread.
        let linkedThread = try await dependencies.archiveRepository.threadForObservation(primaryAlert.id)
        XCTAssertNotNil(linkedThread)
        XCTAssertEqual(linkedThread?.messages.count, 2)
        XCTAssertEqual(linkedThread?.conversation.appID, "LinkedIn")

        // Reconciliation is strictly read-only on CaptureStore: the captured alert is unchanged.
        let afterPage = try await service.inboxRepository.fetchPage(
            scope: .inbox(app: nil, saved: false),
            readFilter: .all,
            search: "",
            order: .newestFirst,
            limit: 10,
            after: nil,
            includeUnreadCount: false
        )
        XCTAssertEqual(afterPage.items.count, 1)
        XCTAssertEqual(afterPage.items.first?.primary.id, primaryAlert.id)
        XCTAssertEqual(afterPage.items.first?.primary.body, primaryAlert.body)
    }
}
