import XCTest
@testable import NotifdexCore

final class MenuBarSummaryTests: XCTestCase {
    private func makeStore() throws -> (CaptureStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = try CaptureStore(path: dir.appendingPathComponent("menubar.db").path)
        return (store, dir)
    }

    func testPreferencesDefaultToCountUnreadAutoAndVisiblePreviews() {
        let prefs = MenuBarPreferences.restored(
            readoutRaw: nil,
            counterMetricRaw: nil,
            colorSchemeRaw: nil,
            hidePreviews: false
        )
        XCTAssertEqual(prefs.readoutMode, .count)
        XCTAssertEqual(prefs.counterMetric, .unread)
        XCTAssertEqual(prefs.colorScheme, .auto)
        XCTAssertFalse(prefs.hidePreviews)
    }

    func testReadoutSuppressesNumericCountWhenPrivacyMaskEnabled() {
        let counts = MenuBarCounts(unread: 7, today: 2, flagged: 1)
        let visible = MenuBarReadout.resolve(
            preferences: MenuBarPreferences(readoutMode: .count, counterMetric: .unread, colorScheme: .auto, hidePreviews: false),
            counts: counts,
            healthSeverity: .healthy
        )
        XCTAssertEqual(visible, .count(7, degraded: nil))

        let masked = MenuBarReadout.resolve(
            preferences: MenuBarPreferences(readoutMode: .count, counterMetric: .unread, colorScheme: .auto, hidePreviews: true),
            counts: counts,
            healthSeverity: .healthy
        )
        XCTAssertEqual(masked, .privateLock(degraded: nil))

        let dotDegraded = MenuBarReadout.resolve(
            preferences: MenuBarPreferences(readoutMode: .dot, counterMetric: .unread, colorScheme: .auto, hidePreviews: false),
            counts: MenuBarCounts(unread: 0, today: 0, flagged: 0),
            healthSeverity: .warning
        )
        XCTAssertEqual(dotDegraded, .dot(active: false, degraded: .warning))
    }

    func testProgressiveHealthVisibilityHidesUnusedIntegrations() {
        let localOnly = MenuBarHealthVisibility(
            syncPaired: false,
            hasSyncedBefore: false,
            hasSyncError: false,
            hasObservedIPhoneForwarding: false,
            agentAccessEnabled: false
        )
        XCTAssertFalse(localOnly.showICloudSync)
        XCTAssertFalse(localOnly.showIPhoneForwarding)
        XCTAssertFalse(localOnly.showMCPAgent)
        XCTAssertEqual(localOnly.visibleRowCount, 1) // Capture only

        let forwardingOnly = MenuBarHealthVisibility(
            syncPaired: false,
            hasSyncedBefore: false,
            hasSyncError: false,
            hasObservedIPhoneForwarding: true,
            agentAccessEnabled: false
        )
        XCTAssertFalse(forwardingOnly.showICloudSync)
        XCTAssertTrue(forwardingOnly.showIPhoneForwarding)
        XCTAssertFalse(forwardingOnly.showMCPAgent)
        XCTAssertEqual(forwardingOnly.visibleRowCount, 2)

        let syncedAndMCP = MenuBarHealthVisibility(
            syncPaired: true,
            hasSyncedBefore: true,
            hasSyncError: false,
            hasObservedIPhoneForwarding: false,
            agentAccessEnabled: true
        )
        XCTAssertTrue(syncedAndMCP.showICloudSync)
        XCTAssertTrue(syncedAndMCP.showIPhoneForwarding)
        XCTAssertTrue(syncedAndMCP.showMCPAgent)
        XCTAssertEqual(syncedAndMCP.visibleRowCount, 4)
    }

    func testHideRulesAndIndividuallyHiddenAlertsExcludedFromCountsBucketsAndTopApps() throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let nowTs = now.timeIntervalSince1970
        let run = try store.startRun(at: nowTs - 7200)

        // 1. Visible Messages alert (unread, flagged, due today)
        _ = try store.record(
            Observation(sourceID: "mac", sourceEventID: "m1", capturedAt: nowTs - 120,
                        description: "Messages, Alex Chen, Sync at 3:30?", title: "Alex Chen", body: "Sync at 3:30?"),
            runID: run
        )
        // 2. Visible Slack alert (unread)
        _ = try store.record(
            Observation(sourceID: "mac", sourceEventID: "s1", capturedAt: nowTs - 3700,
                        description: "Slack, #eng, Build green", title: "#eng", body: "Build green"),
            runID: run
        )
        // 3. Individually hidden alert (should NOT appear anywhere)
        _ = try store.record(
            Observation(sourceID: "mac", sourceEventID: "h1", capturedAt: nowTs - 180,
                        description: "Messages, Spam Bot, Buy now", title: "Spam Bot", body: "Buy now"),
            runID: run
        )
        // 4. Title-rule-hidden alert (should NOT appear anywhere)
        _ = try store.record(
            Observation(sourceID: "mac", sourceEventID: "r1", capturedAt: nowTs - 200,
                        description: "Slack, noisy-bot, Automated ping", title: "noisy-bot", body: "Automated ping"),
            runID: run
        )
        // 5. App-rule-hidden alert (should NOT appear anywhere)
        _ = try store.record(
            Observation(sourceID: "mac", sourceEventID: "a1", capturedAt: nowTs - 240,
                        description: "X, promo, Limited offer", title: "promo", body: "Limited offer"),
            runID: run
        )

        let all = try store.inbox(InboxQuery(limit: 20))
        let byTitle = Dictionary(uniqueKeysWithValues: all.map { ($0.title, $0) })
        let alex = try XCTUnwrap(byTitle["Alex Chen"])
        let spam = try XCTUnwrap(byTitle["Spam Bot"])
        let noisy = try XCTUnwrap(byTitle["noisy-bot"])

        try store.setFlag(alex.id, flagged: true)
        try store.schedule(alex.id, dueAt: nowTs + 600)

        // Flag and schedule hidden alerts too — they still MUST be excluded!
        try store.setFlag(spam.id, flagged: true)
        try store.schedule(spam.id, dueAt: nowTs + 300)
        try store.hideAlert(spam.id)

        try store.setFlag(noisy.id, flagged: true)
        try store.schedule(noisy.id, dueAt: nowTs + 300)
        _ = try store.addHideRule(InboxRuleMatch(app: "Slack", field: .title, text: "noisy-bot"))
        _ = try store.addHideRule(InboxRuleMatch(app: "X", field: .app, text: "X"))

        let snapshot = try store.menuBarSnapshot(now: now, recentLimit: 6)

        XCTAssertEqual(snapshot.counts.unread, 2)
        XCTAssertEqual(snapshot.counts.today, 1)
        XCTAssertEqual(snapshot.counts.flagged, 1)
        XCTAssertEqual(snapshot.recentAlerts.map(\.title), ["Alex Chen", "#eng"])
        XCTAssertEqual(snapshot.hourlyBuckets.count, 12)
        XCTAssertEqual(snapshot.hourlyBuckets.reduce(0, +), 2)
        XCTAssertEqual(snapshot.topAppsToday.map(\.app), ["Messages", "Slack"])
        XCTAssertEqual(snapshot.topAppsToday.map(\.count), [1, 1])

        // Privacy redaction check
        let firstAlert = try XCTUnwrap(snapshot.recentAlerts.first)
        XCTAssertEqual(firstAlert.displaySender(maskPreviews: false), "Alex Chen")
        XCTAssertEqual(firstAlert.displaySender(maskPreviews: true), "Messages")
        XCTAssertEqual(firstAlert.displayPreview(maskPreviews: true), "Message preview hidden")
    }

    func testReadAndFlagMutationsSyncCountsImmediately() throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let run = try store.startRun(at: now.timeIntervalSince1970 - 600)
        _ = try store.record(
            Observation(sourceID: "mac", sourceEventID: "e1", capturedAt: now.timeIntervalSince1970 - 60,
                        description: "Messages, Maya Lin, Hello", title: "Maya Lin", body: "Hello"),
            runID: run
        )

        let initial = try store.menuBarCounts(now: now)
        XCTAssertEqual(initial.unread, 1)
        XCTAssertEqual(initial.flagged, 0)

        let entry = try XCTUnwrap(store.inbox(InboxQuery(limit: 5)).first)
        try store.setRead(entry.id, read: true)
        try store.setFlag(entry.id, flagged: true)

        let updated = try store.menuBarCounts(now: now)
        XCTAssertEqual(updated.unread, 0)
        XCTAssertEqual(updated.flagged, 1)
    }

    func testFormattedCountCapsAtNinetyNinePlus() {
        XCTAssertEqual(MenuBarReadout.formattedCount(-5), "0")
        XCTAssertEqual(MenuBarReadout.formattedCount(0), "0")
        XCTAssertEqual(MenuBarReadout.formattedCount(1), "1")
        XCTAssertEqual(MenuBarReadout.formattedCount(99), "99")
        XCTAssertEqual(MenuBarReadout.formattedCount(100), "99+")
        XCTAssertEqual(MenuBarReadout.formattedCount(1000), "99+")
        XCTAssertEqual(MenuBarReadout.formattedCount(1250), "99+")

        XCTAssertEqual(MenuBarReadout.count(99, degraded: nil).formattedCount, "99")
        XCTAssertEqual(MenuBarReadout.count(100, degraded: .warning).formattedCount, "99+")
        XCTAssertNil(MenuBarReadout.privateLock(degraded: nil).formattedCount)
        XCTAssertNil(MenuBarReadout.dot(active: true, degraded: nil).formattedCount)
    }

    func testMenuBarCountsExceedingNinetyNineResolveToNinetyNinePlus() throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let nowTs = now.timeIntervalSince1970
        let run = try store.startRun(at: nowTs - 600)

        for i in 1...105 {
            _ = try store.record(
                Observation(
                    sourceID: "mac",
                    sourceEventID: "bulk-\(i)",
                    capturedAt: nowTs - Double(i),
                    description: "Messages, Sender \(i), Message \(i)",
                    title: "Sender \(i)",
                    body: "Message \(i)"
                ),
                runID: run
            )
        }

        let counts = try store.menuBarCounts(now: now)
        XCTAssertEqual(counts.unread, 105)

        let readout = MenuBarReadout.resolve(
            preferences: MenuBarPreferences(readoutMode: .count, counterMetric: .unread),
            counts: counts,
            healthSeverity: .healthy
        )
        XCTAssertEqual(readout, .count(105, degraded: nil))
        XCTAssertEqual(readout.formattedCount, "99+")
    }

    func testMenuBarCountsDoNotCapAtOneThousand() throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let nowTs = now.timeIntervalSince1970
        let run = try store.startRun(at: nowTs - 3600)

        var batch: [Observation] = []
        batch.reserveCapacity(1_050)
        for i in 1...1_050 {
            batch.append(Observation(
                sourceID: "mac",
                sourceEventID: "over-1k-\(i)",
                capturedAt: nowTs - Double(i),
                description: "Messages, Sender \(i), Message \(i)",
                title: "Sender \(i)",
                body: "Message \(i)"
            ))
        }
        _ = try store.recordBatch(batch, runID: run, at: nowTs)

        let counts = try store.menuBarCounts(now: now)
        XCTAssertEqual(counts.unread, 1_050)
    }

    func testMarkAllMenuBarUnreadReadMarksVisibleUnreadExcludesHiddenAndSyncsCounts() throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let nowTs = now.timeIntervalSince1970
        let run = try store.startRun(at: nowTs - 600)

        // 1. Visible unread alert
        _ = try store.record(
            Observation(
                sourceID: "mac",
                sourceEventID: "m1",
                capturedAt: nowTs - 120,
                description: "Messages, Alex Chen, Ping",
                title: "Alex Chen",
                body: "Ping"
            ),
            runID: run
        )
        // 2. Visible unread alert
        _ = try store.record(
            Observation(
                sourceID: "mac",
                sourceEventID: "s1",
                capturedAt: nowTs - 90,
                description: "Slack, #eng, Deploy ready",
                title: "#eng",
                body: "Deploy ready"
            ),
            runID: run
        )
        // 3. Visible already-read alert
        _ = try store.record(
            Observation(
                sourceID: "mac",
                sourceEventID: "m2",
                capturedAt: nowTs - 60,
                description: "Messages, Sam Lee, Already read",
                title: "Sam Lee",
                body: "Already read"
            ),
            runID: run
        )
        // 4. Individually hidden unread alert
        _ = try store.record(
            Observation(
                sourceID: "mac",
                sourceEventID: "h1",
                capturedAt: nowTs - 45,
                description: "Messages, Promo Bot, Discount",
                title: "Promo Bot",
                body: "Discount"
            ),
            runID: run
        )
        // 5. Rule-hidden unread alert
        _ = try store.record(
            Observation(
                sourceID: "mac",
                sourceEventID: "r1",
                capturedAt: nowTs - 30,
                description: "Slack, noisy-bot, Heartbeat",
                title: "noisy-bot",
                body: "Heartbeat"
            ),
            runID: run
        )

        let all = try store.inbox(InboxQuery(limit: 20))
        let byTitle = Dictionary(uniqueKeysWithValues: all.map { ($0.title, $0) })
        let sam = try XCTUnwrap(byTitle["Sam Lee"])
        let promo = try XCTUnwrap(byTitle["Promo Bot"])

        try store.setRead(sam.id, read: true)
        try store.hideAlert(promo.id)
        _ = try store.addHideRule(InboxRuleMatch(app: "Slack", field: .title, text: "noisy-bot"))

        let before = try store.menuBarCounts(now: now)
        XCTAssertEqual(before.unread, 2)

        let transitioned = try store.markAllMenuBarUnreadRead()
        XCTAssertEqual(transitioned.count, 2)

        let afterSnapshot = try store.menuBarSnapshot(now: now, recentLimit: 8)
        XCTAssertEqual(afterSnapshot.counts.unread, 0)
        XCTAssertEqual(afterSnapshot.recentAlerts.count, 3)
        XCTAssertTrue(afterSnapshot.recentAlerts.allSatisfy(\.isRead))

        // Hidden alerts should remain unread
        let hiddenEntries = try store.inbox(InboxQuery(scope: .hidden(app: nil), limit: 20))
        XCTAssertEqual(hiddenEntries.count, 2)
        XCTAssertTrue(hiddenEntries.allSatisfy { !$0.isRead })

        // Calling again when unread count is 0 is a clean no-op
        let secondPass = try store.markAllMenuBarUnreadRead()
        XCTAssertTrue(secondPass.isEmpty)
    }
}
