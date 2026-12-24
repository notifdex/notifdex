import XCTest
@testable import NotifdexCore

final class WatchPulseTests: XCTestCase {
    private func makeStore() throws -> (CaptureStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = try CaptureStore(path: dir.appendingPathComponent("watch-pulse.db").path)
        return (store, dir)
    }

    func testWatchPulseSnapshotExcludesHiddenAndHideRuleAlertsAndComputesUnreadByApp() throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let nowTs = now.timeIntervalSince1970
        let run = try store.startRun(at: nowTs - 7200)

        // Two unread Messages alerts
        _ = try store.record(
            Observation(sourceID: "mac", sourceEventID: "m1", capturedAt: nowTs - 120,
                        description: "Messages, Devon Brooks, Coffee at 4:30?", title: "Devon Brooks", body: "Coffee at 4:30?"),
            runID: run
        )
        _ = try store.record(
            Observation(sourceID: "mac", sourceEventID: "m2", capturedAt: nowTs - 240,
                        description: "Messages, Samira Patel, On my way", title: "Samira Patel", body: "On my way"),
            runID: run
        )
        // One unread Gmail alert
        _ = try store.record(
            Observation(sourceID: "mac", sourceEventID: "g1", capturedAt: nowTs - 600,
                        description: "Gmail, Maya Lin, Q1 design review deck", title: "Maya Lin", body: "Q1 design review deck"),
            runID: run
        )
        // One individually hidden alert (must never enter WatchPulseSnapshot)
        _ = try store.record(
            Observation(sourceID: "mac", sourceEventID: "h1", capturedAt: nowTs - 90,
                        description: "Messages, Spam Bot, Free prize", title: "Spam Bot", body: "Free prize"),
            runID: run
        )
        // One hide-rule-matched alert (must never enter WatchPulseSnapshot)
        _ = try store.record(
            Observation(sourceID: "mac", sourceEventID: "r1", capturedAt: nowTs - 100,
                        description: "Slack, noisy-bot, Automated build", title: "noisy-bot", body: "Automated build"),
            runID: run
        )

        let all = try store.inbox(InboxQuery(limit: 20))
        let byTitle = Dictionary(uniqueKeysWithValues: all.map { ($0.title, $0) })
        let spam = try XCTUnwrap(byTitle["Spam Bot"])
        try store.hideAlert(spam.id)
        _ = try store.addHideRule(InboxRuleMatch(app: "Slack", field: .title, text: "noisy-bot"))

        let snapshot = try store.watchPulseSnapshot(now: now)
        XCTAssertEqual(snapshot.unreadCount, 3)
        XCTAssertEqual(snapshot.unreadByApp.map(\.app), ["Messages", "Gmail"])
        XCTAssertEqual(snapshot.unreadByApp.map(\.unreadCount), [2, 1])
        XCTAssertEqual(snapshot.compactAppSummary(), "Messages 2 · Gmail 1")
        XCTAssertEqual(snapshot.unreadAlerts.map(\.title), ["Devon Brooks", "Samira Patel", "Maya Lin"])
        XCTAssertFalse(snapshot.unreadAlerts.contains { $0.title == "Spam Bot" || $0.title == "noisy-bot" })
        XCTAssertEqual(snapshot.hourlyBuckets.count, 12)
        XCTAssertEqual(snapshot.hourlyBuckets.reduce(0, +), 3)

        // Marking Devon Brooks read immediately updates unread count, app breakdown, and widgetChangeKey.
        let beforeKey = snapshot.widgetChangeKey
        let devon = try XCTUnwrap(byTitle["Devon Brooks"])
        try store.setRead(devon.id, read: true)

        let after = try store.watchPulseSnapshot(now: now)
        XCTAssertEqual(after.unreadCount, 2)
        XCTAssertEqual(after.unreadByApp.map(\.unreadCount), [1, 1])
        XCTAssertNotEqual(after.widgetChangeKey, beforeKey)

        // Codable round-trip (used for App Group widget sharing)
        let encoded = try JSONEncoder().encode(after)
        let decoded = try JSONDecoder().decode(WatchPulseSnapshot.self, from: encoded)
        XCTAssertEqual(decoded, after)
    }

    func testSyncDevicePlatformWatchRoundTrip() throws {
        let encoded = try JSONEncoder().encode(SyncDevicePlatform.watch)
        let decoded = try JSONDecoder().decode(SyncDevicePlatform.self, from: encoded)
        XCTAssertEqual(decoded, .watch)
        XCTAssertEqual(decoded.displayLabel, "Apple Watch")
    }

    func testPairDeviceSupportsAppleWatchPlatform() throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        try store.pairDevice(
            deviceID: "watch-test-001",
            displayName: "Apple Watch",
            platform: .watch
        )
        let devices = try store.syncDevices()
        let watch = try XCTUnwrap(devices.first(where: { $0.deviceID == "watch-test-001" }))
        XCTAssertEqual(watch.platform, .watch)
        XCTAssertEqual(watch.status, .paired)
        XCTAssertTrue(try store.canDeviceSync("watch-test-001"))
    }

    func testWatchPulseSnapshotCountsDoNotCapAtFiveHundred() throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let nowTs = now.timeIntervalSince1970
        let run = try store.startRun(at: nowTs - 7200)

        var batch: [Observation] = []
        batch.reserveCapacity(550)
        // 30 older Gmail alerts + 520 newer Messages alerts = 550 unread alerts.
        for i in 1...30 {
            batch.append(Observation(
                sourceID: "mac",
                sourceEventID: "old-gmail-\(i)",
                capturedAt: nowTs - Double(1000 + i),
                description: "Gmail, Old Sender \(i), Old Subject \(i)",
                title: "Old Sender \(i)",
                body: "Old Subject \(i)"
            ))
        }
        for i in 1...520 {
            batch.append(Observation(
                sourceID: "mac",
                sourceEventID: "new-msg-\(i)",
                capturedAt: nowTs - Double(i),
                description: "Messages, Sender \(i), Body \(i)",
                title: "Sender \(i)",
                body: "Body \(i)"
            ))
        }
        _ = try store.recordBatch(batch, runID: run, at: nowTs)

        let snapshot = try store.watchPulseSnapshot(now: now)
        XCTAssertEqual(snapshot.unreadCount, 550)
        XCTAssertEqual(snapshot.unreadAlerts.count, 50)
        let byApp = Dictionary(uniqueKeysWithValues: snapshot.unreadByApp.map { ($0.app, $0.unreadCount) })
        XCTAssertEqual(byApp["Messages"], 520)
        XCTAssertEqual(byApp["Gmail"], 30)
    }

    func testCaptureStoreCloseIsIdempotentAndPreservesWatchSnapshotAcrossReopen() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("NotifdexWatchClose-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbPath = dir.appendingPathComponent("capture.db").path
        let now = Date(timeIntervalSince1970: 1_776_300_000)

        do {
            let store = try CaptureStore(path: dbPath)
            _ = try store.recordDirectObservation(
                sourceID: "watch-test",
                originDeviceID: "watch-1",
                appLabel: "Messages",
                title: "Alex",
                subtitle: "",
                body: "See you at 5",
                capturedAt: now.timeIntervalSince1970 - 60,
                origin: .iphone,
                channel: .iosShortcuts
            )
            // Explicitly closing (e.g. before watchOS background suspension) must be idempotent.
            store.close()
            store.close()
        }

        let reopened = try CaptureStore(path: dbPath)
        defer { reopened.close() }
        let snapshot = try reopened.watchPulseSnapshot(now: now)
        XCTAssertEqual(snapshot.unreadCount, 1)
        XCTAssertEqual(snapshot.unreadAlerts.first?.app, "Messages")
        XCTAssertEqual(snapshot.unreadAlerts.first?.title, "Alex")
    }
}
