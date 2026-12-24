import XCTest
@testable import NotifdexCore

final class InboxPerformanceTests: XCTestCase {
    func testCountUnreadMatchesCollapsedProjectionAcrossSingleAndMultiSourceScopes() throws {
        let store = try CaptureStore(path: ":memory:")
        let run = try store.startRun(at: 1)

        // Single-source alerts (including identical same-device duplicates that must stay distinct)
        for i in 0..<25 {
            try store.record(Observation(
                sourceID: "mac-local",
                sourceEventID: "mac-\(i)",
                capturedAt: Double(1000 + i * 10),
                description: "Messages, Alice, Ping \(i % 5), from iPhone",
                title: "Alice",
                body: "Ping \(i % 5)"
            ), runID: run)
        }
        // Mark 5 read, 2 hidden, 3 flagged, 4 saved
        let singleEntries = try store.inbox(InboxQuery(limit: 100))
        try store.setRead(Array(singleEntries.prefix(5).map(\.id)), read: true)
        try store.hideAlerts(Array(singleEntries.dropFirst(5).prefix(2).map(\.id)))
        try store.setFlag(Array(singleEntries.dropFirst(7).prefix(3).map(\.id)), flagged: true)
        try store.setSaved(Array(singleEntries.dropFirst(10).prefix(4).map(\.id)), saved: true)

        // Single-source unread counts must match exact collapsed counts
        XCTAssertEqual(try store.countUnread(matching: InboxQuery()), 18)
        XCTAssertEqual(try store.countUnread(matching: InboxQuery(scope: .flagged(app: nil))), 3)
        XCTAssertEqual(try store.countUnread(matching: InboxQuery(scope: .inbox(app: nil, saved: true))), 4)
        XCTAssertEqual(try store.countUnread(matching: InboxQuery(scope: .inbox(app: "Messages", saved: false))), 18)
        XCTAssertEqual(try store.countUnread(matching: InboxQuery(scope: .inbox(app: "Slack", saved: false))), 0)

        // Add cross-device twins from iPhone within 300s (should collapse with mac-local)
        // and one outside 300s (should remain distinct).
        let baseUnread = singleEntries[12] // capturedAt in 1000..1240, unread
        try store.record(Observation(
            sourceID: "iphone-sync",
            sourceEventID: "ios-twin-near",
            capturedAt: baseUnread.capturedAt + 20,
            description: "Messages, \(baseUnread.title), \(baseUnread.body), from iPhone",
            title: baseUnread.title,
            body: baseUnread.body
        ), runID: run)
        try store.record(Observation(
            sourceID: "iphone-sync",
            sourceEventID: "ios-twin-far",
            capturedAt: baseUnread.capturedAt + 600,
            description: "Messages, \(baseUnread.title), \(baseUnread.body), from iPhone",
            title: baseUnread.title,
            body: baseUnread.body
        ), runID: run)

        // Near twin collapses (+0), far twin stays distinct (+1) -> 19
        let expectedMulti = try store.collapsedInbox(InboxQuery(limit: 1000, readFilter: .unread)).count
        XCTAssertEqual(expectedMulti, 19)
        XCTAssertEqual(try store.countUnread(matching: InboxQuery()), expectedMulti)
        XCTAssertEqual(
            try store.countUnread(matching: InboxQuery(search: baseUnread.body)),
            try store.collapsedInbox(InboxQuery(search: baseUnread.body, limit: 1000, readFilter: .unread)).count
        )
    }

    func testCollapseAndCountUnreadScaleLinearlyForLargeBacklog() throws {
        let count = 3_000
        let store = try CaptureStore(path: ":memory:")
        let run = try store.startRun(at: 1)

        var entries: [InboxEntry] = []
        entries.reserveCapacity(count)
        var provenance: [Int64: ObservationProvenance] = [:]
        provenance.reserveCapacity(count)

        for i in 0..<count {
            let obs = Observation(
                sourceID: i % 50 == 0 ? "iphone-sync" : "mac-local",
                sourceEventID: "evt-\(i)",
                capturedAt: Double(10_000 + i * 5),
                description: "Messages, Sender \(i), Message body \(i)",
                title: "Sender \(i)",
                body: "Message body \(i)"
            )
            try store.record(obs, runID: run)
            let id = Int64(i + 1)
            entries.append(InboxEntry(
                id: id,
                app: "Messages",
                title: "Sender \(i)",
                subtitle: "",
                body: "Message body \(i)",
                capturedAt: Double(10_000 + i * 5),
                saved: false,
                dueAt: nil,
                done: false,
                personID: nil,
                personName: "",
                subject: "",
                individuallyHidden: false,
                titleFiltered: false,
                bodyFiltered: false,
                appFiltered: false,
                isRead: false,
                isFlagged: false,
                personRuleID: nil
            ))
            provenance[id] = ObservationProvenance(
                observationID: id,
                syncUUID: "",
                sourceID: i % 50 == 0 ? "iphone-sync" : "mac-local",
                origin: .mac,
                channel: .macosAX,
                originDeviceID: i % 50 == 0 ? "iphone-sync" : "mac-local",
                logicalKey: "",
                workflowVersion: 0,
                updatedAt: Double(10_000 + i * 5)
            )
        }

        let smallCount = 600
        let smallEntries = Array(entries.prefix(smallCount))
        let smallStart = CFAbsoluteTimeGetCurrent()
        let smallCollapsed = HybridInboxProjection.collapse(smallEntries, provenanceByID: provenance)
        let smallElapsed = max(0.0001, CFAbsoluteTimeGetCurrent() - smallStart)
        XCTAssertEqual(smallCollapsed.count, smallCount)

        let collapseStart = CFAbsoluteTimeGetCurrent()
        let collapsed = HybridInboxProjection.collapse(entries, provenanceByID: provenance)
        let collapseElapsed = CFAbsoluteTimeGetCurrent() - collapseStart
        XCTAssertEqual(collapsed.count, count)
        // 5x input should scale roughly linearly (~5x), well below quadratic (~25x).
        XCTAssertLessThan(
            collapseElapsed,
            max(1.5, smallElapsed * 10.0),
            "HybridInboxProjection.collapse scaled super-linearly: \(String(format: "%.3f", smallElapsed))s for \(smallCount) vs \(String(format: "%.3f", collapseElapsed))s for \(count)"
        )

        let unreadStart = CFAbsoluteTimeGetCurrent()
        let unreadCount = try store.countUnread(matching: InboxQuery())
        let unreadElapsed = CFAbsoluteTimeGetCurrent() - unreadStart
        XCTAssertEqual(unreadCount, count)
        XCTAssertLessThan(
            unreadElapsed,
            max(1.5, collapseElapsed * 3.0),
            "CaptureStore.countUnread took \(String(format: "%.3f", unreadElapsed))s for \(count) entries"
        )
    }

    func testCollapsedInboxSupportsPaginationBeyondOneThousand() throws {
        let store = try CaptureStore(path: ":memory:")
        let run = try store.startRun(at: 1)

        var batch: [Observation] = []
        batch.reserveCapacity(1_050)
        for i in 1...1_050 {
            batch.append(Observation(
                sourceID: "mac-local",
                sourceEventID: "page-\(i)",
                capturedAt: Double(10_000 + i),
                description: "Messages, Sender \(i), Body \(i)",
                title: "Sender \(i)",
                body: "Body \(i)"
            ))
        }
        _ = try store.recordBatch(batch, runID: run, at: 20_000)

        let pageOver1k = try store.collapsedInbox(InboxQuery(limit: 1_050))
        XCTAssertEqual(pageOver1k.count, 1_050)
    }

    func testCountCollapsedByAppHandlesSingleAndMultiSourceAndScopes() throws {
        let store = try CaptureStore(path: ":memory:")
        let run = try store.startRun(at: 1)

        // 1,010 Messages (single-source) + 15 Gmail (multi-source with 5 near twins + 2 far twins) + 5 Slack
        var batch: [Observation] = []
        for i in 1...1_010 {
            batch.append(Observation(
                sourceID: "mac-local",
                sourceEventID: "msg-\(i)",
                capturedAt: Double(20_000 + i),
                description: "Messages, Sender \(i), Msg \(i)",
                title: "Sender \(i)",
                body: "Msg \(i)"
            ))
        }
        for i in 1...15 {
            batch.append(Observation(
                sourceID: "mac-local",
                sourceEventID: "gmail-mac-\(i)",
                capturedAt: Double(10_000 + i * 10),
                description: "Gmail, MailSender \(i), Subject \(i)",
                title: "MailSender \(i)",
                body: "Subject \(i)"
            ))
        }
        // 5 near twins from iPhone (within 300s -> collapse with mac-local)
        for i in 1...5 {
            batch.append(Observation(
                sourceID: "iphone-sync",
                sourceEventID: "gmail-near-\(i)",
                capturedAt: Double(10_000 + i * 10 + 30),
                description: "Gmail, MailSender \(i), Subject \(i)",
                title: "MailSender \(i)",
                body: "Subject \(i)"
            ))
        }
        // 2 far twins from iPhone (outside 300s -> remain distinct)
        for i in 6...7 {
            batch.append(Observation(
                sourceID: "iphone-sync",
                sourceEventID: "gmail-far-\(i)",
                capturedAt: Double(10_000 + i * 10 + 600),
                description: "Gmail, MailSender \(i), Subject \(i)",
                title: "MailSender \(i)",
                body: "Subject \(i)"
            ))
        }
        for i in 1...5 {
            batch.append(Observation(
                sourceID: "mac-local",
                sourceEventID: "slack-\(i)",
                capturedAt: Double(5_000 + i),
                description: "Slack, Bot \(i), Ping \(i)",
                title: "Bot \(i)",
                body: "Ping \(i)"
            ))
        }
        _ = try store.recordBatch(batch, runID: run, at: 30_000)

        // Mark 10 Messages read and hide 2 Slack alerts
        let msgRows = try store.inbox(InboxQuery(scope: .inbox(app: "Messages", saved: false), limit: 10))
        try store.setRead(msgRows.map(\.id), read: true)
        let slackRows = try store.inbox(InboxQuery(scope: .inbox(app: "Slack", saved: false), limit: 2))
        try store.hideAlerts(slackRows.map(\.id))

        let allCounts = try store.countCollapsedByApp(
            matching: InboxQuery(scope: .inbox(app: nil, saved: false), readFilter: .all)
        )
        XCTAssertEqual(allCounts["Messages"], 1_010)
        XCTAssertEqual(allCounts["Gmail"], 17) // 15 + 2 far twins (5 near twins collapsed)
        XCTAssertEqual(allCounts["Slack"], 3) // 5 - 2 hidden

        let unreadCounts = try store.countCollapsedByApp(
            matching: InboxQuery(scope: .inbox(app: nil, saved: false), readFilter: .unread)
        )
        XCTAssertEqual(unreadCounts["Messages"], 1_000)
        XCTAssertEqual(unreadCounts["Gmail"], 17)
        XCTAssertEqual(unreadCounts["Slack"], 3)
        XCTAssertEqual(
            unreadCounts.values.reduce(0, +),
            try store.countUnread(matching: InboxQuery(scope: .inbox(app: nil, saved: false)))
        )

        let hiddenCounts = try store.countCollapsedByApp(
            matching: InboxQuery(scope: .hidden(app: nil), readFilter: .all)
        )
        XCTAssertEqual(hiddenCounts, ["Slack": 2])
    }

    func testCountCollapsedMatchesCollapseAcrossEdgeCases() {
        let fixtures: [(id: Int64, source: String, at: Double, title: String, body: String)] = [
            // Same-device duplicates stay distinct
            (1, "mac", 1000, "Alice", "Hello"),
            (2, "mac", 1010, "Alice", "Hello"),
            // Cross-device twin at exact 300s boundary merges into #1
            (3, "iphone", 1300, "Alice", "Hello"),
            // Third distinct device merges into #1 as well
            (4, "ipad", 1200, "Alice", "Hello"),
            // Cross-device alert at 301s from #1 merges into #2 (1301 - 1010 = 291 <= 300)
            (5, "iphone", 1301, "Alice", "Hello"),
            // Cross-device alert outside 300s from both #1 and #2 stays distinct
            (6, "iphone", 1400, "Alice", "Hello")
        ]

        let entries = fixtures.map { f in
            InboxEntry(
                id: f.id, app: "Messages", title: f.title, subtitle: "", body: f.body,
                capturedAt: f.at, saved: false, dueAt: nil, done: false,
                personID: nil, personName: "", subject: "",
                individuallyHidden: false, titleFiltered: false, bodyFiltered: false,
                appFiltered: false, isRead: false, isFlagged: false, personRuleID: nil
            )
        }
        let provenance = Dictionary(uniqueKeysWithValues: fixtures.map { f in
            (f.id, ObservationProvenance(
                observationID: f.id, syncUUID: "", sourceID: f.source,
                origin: .mac, channel: .macosAX, originDeviceID: f.source,
                logicalKey: "", workflowVersion: 0, updatedAt: f.at
            ))
        })
        let candidates = fixtures.map { f in
            HybridInboxProjection.CollapseCandidate(
                app: "Messages", title: f.title, subtitle: "", body: f.body,
                capturedAt: f.at, sourceID: f.source
            )
        }

        let collapsed = HybridInboxProjection.collapse(entries, provenanceByID: provenance)
        let counted = HybridInboxProjection.countCollapsed(candidates)
        XCTAssertEqual(collapsed.count, 3)
        XCTAssertEqual(counted, collapsed.count)
    }

    func testInboxHoverGateSuppressesScrollAndEnforcesHoverIntentInvariants() {
        var gate = InboxHoverGate()
        XCTAssertFalse(gate.isHovered)
        XCTAssertFalse(gate.isScrolling)

        // Hover requires intent timer to fire; immediate entry does not activate.
        let token1 = gate.pointerEntered()
        XCTAssertNotNil(token1)
        XCTAssertFalse(gate.isHovered)

        // Fast scroll starts before intent fires: cancels timer, stays unhovered.
        gate.scrollStarted()
        XCTAssertTrue(gate.isScrolling)
        XCTAssertNil(gate.pendingToken)
        XCTAssertFalse(gate.isHovered)

        // Stale timer firing during scroll or after settle never activates hover.
        XCTAssertFalse(gate.hoverIntentFired(token: token1!))
        XCTAssertFalse(gate.isHovered)

        // Pointer crossing rows during active scroll does not schedule hover.
        XCTAssertNil(gate.pointerEntered())
        XCTAssertFalse(gate.isHovered)

        // After scroll settles, stale token still cannot activate.
        gate.scrollSettled()
        XCTAssertFalse(gate.isScrolling)
        XCTAssertFalse(gate.hoverIntentFired(token: token1!))
        XCTAssertFalse(gate.isHovered)

        // Resting pointer after scroll settles activates once intent fires.
        let token2 = gate.pointerEntered()
        XCTAssertNotNil(token2)
        XCTAssertTrue(gate.hoverIntentFired(token: token2!))
        XCTAssertTrue(gate.isHovered)

        // Starting a new scroll immediately clears active hover.
        gate.scrollStarted()
        XCTAssertFalse(gate.isHovered)
        XCTAssertNil(gate.pendingToken)

        // Exhaustive BFS over abstract reachable states verifying NeverHoveredWhileScrolling.
        struct AbstractState: Hashable {
            let isScrolling: Bool
            let isHovered: Bool
            let hasPending: Bool
        }
        var visited = Set<AbstractState>()
        var queue: [InboxHoverGate] = [InboxHoverGate(isScrolling: false), InboxHoverGate(isScrolling: true)]
        while let current = queue.first {
            queue.removeFirst()
            let key = AbstractState(
                isScrolling: current.isScrolling,
                isHovered: current.isHovered,
                hasPending: current.pendingToken != nil
            )
            guard visited.insert(key).inserted else { continue }
            // Invariant: NeverHoveredWhileScrolling
            if current.isScrolling {
                XCTAssertFalse(current.isHovered)
                XCTAssertNil(current.pendingToken)
            }
            let transitions: [(inout InboxHoverGate) -> Void] = [
                { _ = $0.pointerEntered() },
                { $0.pointerExited() },
                { $0.scrollStarted() },
                { $0.scrollSettled() },
                { if let t = $0.pendingToken { _ = $0.hoverIntentFired(token: t) } },
                { _ = $0.hoverIntentFired(token: 999_999) }
            ]
            for step in transitions {
                var next = current
                step(&next)
                queue.append(next)
            }
        }
        XCTAssertGreaterThanOrEqual(visited.count, 4)
    }

    func testInboxScrollToTopStateEnforcesHysteresisAndReset() {
        var state = InboxScrollToTopState()
        XCTAssertFalse(state.isVisible)

        // Small scrolls and negative overscroll stay hidden.
        XCTAssertFalse(state.update(offsetY: -20))
        XCTAssertFalse(state.isVisible)
        XCTAssertFalse(state.update(offsetY: 120))
        XCTAssertFalse(state.isVisible)

        // Crossing show threshold reveals the button once.
        XCTAssertTrue(state.update(offsetY: InboxScrollToTopState.showThreshold))
        XCTAssertTrue(state.isVisible)

        // Staying above hide threshold keeps it visible without extra transitions.
        XCTAssertFalse(state.update(offsetY: 140))
        XCTAssertTrue(state.isVisible)

        // Scrolling back near the top hides it.
        XCTAssertTrue(state.update(offsetY: InboxScrollToTopState.hideThreshold))
        XCTAssertFalse(state.isVisible)

        // Resetting clears visibility immediately.
        _ = state.update(offsetY: 500)
        XCTAssertTrue(state.isVisible)
        state.reset()
        XCTAssertFalse(state.isVisible)
    }
}
