import Foundation
import NotifdexCore
import SwiftUI
import WatchKit
import WidgetKit

/// Runs all SQLite (`CaptureStore`) and CloudKit (`HybridSyncCoordinator`) work strictly off `@MainActor`
/// so the watchOS UI renders immediately on launch and never stalls during large initial CloudKit pulls.
private actor WatchSyncWorker {
    private var coreStore: CaptureStore?
    private var hasPairedThisSession = false
    private let transport: CloudKitSyncTransport
    private let deviceID: String
    private let watchName: String

    init(transport: CloudKitSyncTransport, deviceID: String, watchName: String) {
        self.transport = transport
        self.deviceID = deviceID
        self.watchName = watchName
    }

    func openAndLoadSnapshot() throws -> WatchPulseSnapshot {
        let store = try ensureStore()
        return try store.watchPulseSnapshot(now: Date(), unreadLimit: 50, appLimit: 6)
    }

    enum SyncOutcome: Sendable {
        case synced(snapshot: WatchPulseSnapshot, at: Date)
        case localPreview(snapshot: WatchPulseSnapshot, reason: String)
    }

    func syncAndReload() async throws -> SyncOutcome {
        let store = try ensureStore()
        if transport.hasCloudKitEntitlement() {
            try? await transport.ensureDatabaseSubscription()
            let coordinator = HybridSyncCoordinator(store: store, transport: transport)
            _ = try await coordinator.syncNow(localDeviceID: deviceID)
            let snapshot = try store.watchPulseSnapshot(now: Date(), unreadLimit: 50, appLimit: 6)
            return .synced(snapshot: snapshot, at: Date())
        } else {
            let snapshot = try store.watchPulseSnapshot(now: Date(), unreadLimit: 50, appLimit: 6)
            return .localPreview(snapshot: snapshot, reason: "Local preview")
        }
    }

    func setRead(observationIDs: [Int64], read: Bool) throws -> WatchPulseSnapshot {
        let store = try ensureStore()
        try store.setRead(observationIDs, read: read)
        return try store.watchPulseSnapshot(now: Date(), unreadLimit: 50, appLimit: 6)
    }

    func setFlag(observationIDs: [Int64], flagged: Bool) throws -> WatchPulseSnapshot {
        let store = try ensureStore()
        try store.setFlag(observationIDs, flagged: flagged)
        return try store.watchPulseSnapshot(now: Date(), unreadLimit: 50, appLimit: 6)
    }

    func setSaved(observationIDs: [Int64], saved: Bool) throws -> WatchPulseSnapshot {
        let store = try ensureStore()
        try store.setSaved(observationIDs, saved: saved)
        return try store.watchPulseSnapshot(now: Date(), unreadLimit: 50, appLimit: 6)
    }

    func scheduleFollowUp(observationIDs: [Int64], dueAt: Double) throws -> WatchPulseSnapshot {
        let store = try ensureStore()
        try store.schedule(observationIDs, dueAt: dueAt)
        return try store.watchPulseSnapshot(now: Date(), unreadLimit: 50, appLimit: 6)
    }

    func completeFollowUp(observationIDs: [Int64]) throws -> WatchPulseSnapshot {
        let store = try ensureStore()
        try store.complete(observationIDs)
        return try store.watchPulseSnapshot(now: Date(), unreadLimit: 50, appLimit: 6)
    }

    func hideAlerts(observationIDs: [Int64]) throws -> WatchPulseSnapshot {
        let store = try ensureStore()
        try store.hideAlerts(observationIDs)
        return try store.watchPulseSnapshot(now: Date(), unreadLimit: 50, appLimit: 6)
    }

    func addHideRule(app: String, field: InboxRuleMatch.Field, text: String) throws -> WatchPulseSnapshot {
        let store = try ensureStore()
        _ = try store.addHideRule(InboxRuleMatch(app: app, field: field, text: text))
        return try store.watchPulseSnapshot(now: Date(), unreadLimit: 50, appLimit: 6)
    }

    func closeStore() {
        coreStore?.close()
        coreStore = nil
    }

    private func ensureStore() throws -> CaptureStore {
        if let existing = coreStore {
            return existing
        }
        let dbURL = try Self.databaseURL()
        let store = try CaptureStore(path: dbURL.path)
        if !hasPairedThisSession {
            try store.pairDevice(
                deviceID: deviceID,
                displayName: watchName.isEmpty ? "Apple Watch" : watchName,
                platform: .watch
            )
            hasPairedThisSession = true
        }
        coreStore = store
        return store
    }

    /// Stores Watch SQLite strictly inside the Watch app's private Application Support directory
    /// rather than the shared App Group container (`NotifdexWatchWidgets` only reads JSON from
    /// App Group `UserDefaults`), preventing `RUNNINGBOARD 0xdead10cc` kills on suspension.
    private static func databaseURL() throws -> URL {
        let fm = FileManager.default
        let appSupport = try fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let baseDir = appSupport.appendingPathComponent("NotifdexWatch", isDirectory: true)
        try fm.createDirectory(at: baseDir, withIntermediateDirectories: true)
        let targetURL = baseDir.appendingPathComponent("capture.db")
        migrateLegacyAppGroupDatabaseIfNeeded(to: targetURL, fileManager: fm)
        return targetURL
    }

    private static func migrateLegacyAppGroupDatabaseIfNeeded(
        to targetURL: URL,
        fileManager fm: FileManager = .default
    ) {
        guard let groupURL = fm.containerURL(forSecurityApplicationGroupIdentifier: WatchPulseSnapshot.appGroupIdentifier) else {
            return
        }
        let legacyDir = groupURL.appendingPathComponent("NotifdexWatch", isDirectory: true)
        let legacyURL = legacyDir.appendingPathComponent("capture.db")
        let suffixes = ["", "-wal", "-shm"]

        if !fm.fileExists(atPath: targetURL.path), fm.fileExists(atPath: legacyURL.path) {
            for suffix in suffixes {
                let src = URL(fileURLWithPath: legacyURL.path + suffix)
                let dst = URL(fileURLWithPath: targetURL.path + suffix)
                if fm.fileExists(atPath: src.path), !fm.fileExists(atPath: dst.path) {
                    try? fm.moveItem(at: src, to: dst)
                }
            }
        }

        // Remove any leftover SQLite files from the shared App Group container so nothing can
        // hold a shared-container file lock on future suspensions.
        for suffix in suffixes {
            let leftover = legacyURL.path + suffix
            if fm.fileExists(atPath: leftover) {
                try? fm.removeItem(atPath: leftover)
            }
        }
    }
}

@MainActor
final class WatchAppModel: ObservableObject {
    static let shared = WatchAppModel()

    @Published private(set) var snapshot: WatchPulseSnapshot = WatchPulseSnapshot()
    @Published private(set) var syncState: WatchSyncState = WatchSyncState()
    @Published private(set) var toastMessage: String?

    var isSyncing: Bool { syncState.isSyncing }
    var lastSyncedAt: Date? { syncState.lastSyncedAt }
    var syncStatusMessage: String { syncState.syncStatusMessage }
    var syncError: String? { syncState.syncError }

    /// Optimistic per-alert overrides so buttons flip instantaneously before SQLite/CloudKit finishes.
    @Published private var optimisticOverrides: [Int64: WatchPulseAlert] = [:]

    private let worker: WatchSyncWorker
    private let isScreenshotDemo: Bool
    private var lastWidgetChangeKey: String = ""
    private var hasBootstrapped = false
    private var toastTask: Task<Void, Never>?

    private static let deviceIDDefaultsKey = "notifdex_watch_device_id_v1"

    init(transport: CloudKitSyncTransport = CloudKitSyncTransport()) {
        self.isScreenshotDemo = false
        let resolvedDeviceID: String
        if let existing = UserDefaults.standard.string(forKey: Self.deviceIDDefaultsKey), !existing.isEmpty {
            resolvedDeviceID = existing
        } else {
            let fresh = "watch-\(UUID().uuidString.lowercased())"
            UserDefaults.standard.set(fresh, forKey: Self.deviceIDDefaultsKey)
            resolvedDeviceID = fresh
        }
        let watchName = WKInterfaceDevice.current().name
        self.worker = WatchSyncWorker(transport: transport, deviceID: resolvedDeviceID, watchName: watchName)

        if let cached = WatchPulseSnapshot.loadFromAppGroup() {
            self.snapshot = cached
            self.lastWidgetChangeKey = cached.widgetChangeKey
        }
    }

    #if DEBUG
    /// Isolated, deterministic demo model for App Store watchOS screenshot capture (`--screenshot-demo`).
    /// Never touches user SQLite, App Group defaults, or CloudKit, and uses only generic app labels.
    init(demoSnapshot: WatchPulseSnapshot, referenceDate: Date = Date()) {
        self.isScreenshotDemo = true
        self.worker = WatchSyncWorker(
            transport: CloudKitSyncTransport(),
            deviceID: "demo-apple-watch",
            watchName: "Apple Watch"
        )
        self.snapshot = demoSnapshot
        self.lastWidgetChangeKey = demoSnapshot.widgetChangeKey
        self.syncState = WatchSyncState(phase: .synced(referenceDate.addingTimeInterval(-120)))
        self.hasBootstrapped = true
    }

    static func makeScreenshotDemo(at referenceDate: Date = Date()) -> WatchAppModel {
        let now = referenceDate.timeIntervalSince1970
        let maya = WatchPulseAlert(
            id: 101,
            observationIDs: [101],
            app: "Messages",
            sender: "Maya Lin",
            title: "Maya Lin",
            preview: "Are we still on for coffee at 10:30 near the Ferry Building? I brought the studio sketches.",
            capturedAt: now - 4 * 60,
            isRead: false,
            isFlagged: true,
            isSaved: false,
            isPerson: true,
            dueAt: now + 90 * 60,
            isDone: false
        )
        let david = WatchPulseAlert(
            id: 102,
            observationIDs: [102],
            app: "Mail",
            sender: "David Chen",
            title: "Q2 Design Review Agenda",
            preview: "Shared the updated deck and timeline ahead of Thursday's walkthrough. Let me know if anything looks off.",
            capturedAt: now - 18 * 60,
            isRead: false,
            isFlagged: true,
            isSaved: true,
            isPerson: true,
            dueAt: now + 3 * 3600,
            isDone: false
        )
        let priya = WatchPulseAlert(
            id: 103,
            observationIDs: [103],
            app: "Team Chat",
            sender: "Priya Nair",
            title: "#release-readiness",
            preview: "Build 42 passed all regression checks. Ready to tag once we confirm the release notes.",
            capturedAt: now - 35 * 60,
            isRead: false,
            isFlagged: false,
            isSaved: false,
            isPerson: true,
            dueAt: now + 5 * 3600,
            isDone: false
        )
        let elena = WatchPulseAlert(
            id: 104,
            observationIDs: [104],
            app: "Calendar",
            sender: "Elena Morales",
            title: "Product Sync with Elena",
            preview: "Review onboarding checklist, typography contrast, and weekend beta feedback.",
            capturedAt: now - 52 * 60,
            isRead: false,
            isFlagged: false,
            isSaved: true,
            isPerson: true,
            dueAt: nil,
            isDone: false
        )
        let marcus = WatchPulseAlert(
            id: 105,
            observationIDs: [105],
            app: "Forum",
            sender: "Marcus Cole",
            title: "Typography feedback",
            preview: "Really liking the updated contrast in Light mode — much easier to scan on the go.",
            capturedAt: now - 78 * 60,
            isRead: false,
            isFlagged: false,
            isSaved: false,
            isPerson: false,
            dueAt: nil,
            isDone: false
        )

        let demoSnapshot = WatchPulseSnapshot(
            unreadCount: 11,
            todayCount: 3,
            flaggedCount: 2,
            savedCount: 2,
            todayVisibleCount: 24,
            hourlyBuckets: [1, 2, 0, 3, 2, 1, 4, 2, 3, 1, 2, 3],
            unreadByApp: [
                WatchAppUnreadBucket(app: "Messages", unreadCount: 4),
                WatchAppUnreadBucket(app: "Mail", unreadCount: 3),
                WatchAppUnreadBucket(app: "Team Chat", unreadCount: 2),
                WatchAppUnreadBucket(app: "Calendar", unreadCount: 1),
                WatchAppUnreadBucket(app: "Forum", unreadCount: 1)
            ],
            unreadAlerts: [maya, david, priya, elena, marcus],
            todayAlerts: [maya, david, priya],
            flaggedAlerts: [maya, david],
            savedAlerts: [david, elena],
            peopleAlerts: [maya, david, priya, elena],
            generatedAt: now
        )
        return WatchAppModel(demoSnapshot: demoSnapshot, referenceDate: referenceDate)
    }
    #endif

    func liveAlert(for fallback: WatchPulseAlert) -> WatchPulseAlert {
        optimisticOverrides[fallback.id] ?? snapshot.alert(withID: fallback.id) ?? fallback
    }

    func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .active:
            Task {
                _ = await syncNow(reason: "foreground")
            }
        case .background:
            Task {
                await prepareForBackgroundSuspension()
            }
        case .inactive:
            break
        @unknown default:
            break
        }
    }

    func prepareForBackgroundSuspension() async {
        guard !isScreenshotDemo else { return }
        await worker.closeStore()
    }

    func bootstrapAndSync() async {
        guard !isScreenshotDemo, !hasBootstrapped else { return }
        hasBootstrapped = true

        do {
            let localSnapshot = try await worker.openAndLoadSnapshot()
            applySnapshot(localSnapshot)
        } catch {
            syncState.finishFailed(error: SafeErrorFormatter.format(error))
            return
        }

        _ = await syncNow(reason: "launch")
    }

    @discardableResult
    func syncNow(reason: String) async -> Bool {
        guard !isScreenshotDemo, syncState.beginSync() else { return false }

        let beforeKey = snapshot.widgetChangeKey
        do {
            let outcome = try await worker.syncAndReload()
            switch outcome {
            case .synced(let nextSnapshot, let syncedAt):
                applySnapshot(nextSnapshot)
                syncState.finishSynced(at: syncedAt)
            case .localPreview(let nextSnapshot, let reason):
                applySnapshot(nextSnapshot)
                syncState.finishLocalPreview(reason: reason)
            }
            return snapshot.widgetChangeKey != beforeKey
        } catch {
            syncState.finishFailed(error: SafeErrorFormatter.format(error))
            return false
        }
    }

    // MARK: - Full iOS Triage Actions (Instant Optimistic UI + Off-MainActor SQLite + CloudKit Push)

    func toggleRead(_ alert: WatchPulseAlert) {
        var next = liveAlert(for: alert)
        next.isRead.toggle()
        let readState = next.isRead
        optimisticOverrides[alert.id] = next
        WKInterfaceDevice.current().play(.click)
        showToast(readState ? "Marked read" : "Marked unread")
        runMutation(clearingOverrideID: alert.id) { worker in
            try await worker.setRead(observationIDs: alert.observationIDs, read: readState)
        }
    }

    func markRead(_ alert: WatchPulseAlert) {
        var next = liveAlert(for: alert)
        next.isRead = true
        optimisticOverrides[alert.id] = next
        WKInterfaceDevice.current().play(.click)
        showToast("Marked read")
        runMutation(clearingOverrideID: alert.id) { worker in
            try await worker.setRead(observationIDs: alert.observationIDs, read: true)
        }
    }

    func toggleFlag(_ alert: WatchPulseAlert) {
        var next = liveAlert(for: alert)
        next.isFlagged.toggle()
        let flagged = next.isFlagged
        optimisticOverrides[alert.id] = next
        WKInterfaceDevice.current().play(.click)
        showToast(flagged ? "Flagged" : "Unflagged")
        runMutation(clearingOverrideID: alert.id) { worker in
            try await worker.setFlag(observationIDs: alert.observationIDs, flagged: flagged)
        }
    }

    func toggleSaved(_ alert: WatchPulseAlert) {
        var next = liveAlert(for: alert)
        next.isSaved.toggle()
        let saved = next.isSaved
        optimisticOverrides[alert.id] = next
        WKInterfaceDevice.current().play(.click)
        showToast(saved ? "Saved" : "Removed from Saved")
        runMutation(clearingOverrideID: alert.id) { worker in
            try await worker.setSaved(observationIDs: alert.observationIDs, saved: saved)
        }
    }

    func scheduleFollowUp(_ alert: WatchPulseAlert, dueDate: Date, label: String) {
        var next = liveAlert(for: alert)
        next.dueAt = dueDate.timeIntervalSince1970
        next.isDone = false
        optimisticOverrides[alert.id] = next
        WKInterfaceDevice.current().play(.success)
        showToast("Follow-up: \(label)")
        let ts = dueDate.timeIntervalSince1970
        runMutation(clearingOverrideID: alert.id) { worker in
            try await worker.scheduleFollowUp(observationIDs: alert.observationIDs, dueAt: ts)
        }
    }

    func completeFollowUp(_ alert: WatchPulseAlert) {
        var next = liveAlert(for: alert)
        next.isDone = true
        optimisticOverrides[alert.id] = next
        WKInterfaceDevice.current().play(.success)
        showToast("Follow-up done")
        runMutation(clearingOverrideID: alert.id) { worker in
            try await worker.completeFollowUp(observationIDs: alert.observationIDs)
        }
    }

    func hideSingleAlert(_ alert: WatchPulseAlert) {
        WKInterfaceDevice.current().play(.click)
        showToast("Alert hidden")
        runMutation(clearingOverrideID: alert.id) { worker in
            try await worker.hideAlerts(observationIDs: alert.observationIDs)
        }
    }

    func hideSenderRule(_ alert: WatchPulseAlert) {
        let matchText = alert.title.isEmpty ? alert.sender : alert.title
        WKInterfaceDevice.current().play(.click)
        showToast("Hiding \(matchText)")
        runMutation(clearingOverrideID: alert.id) { worker in
            try await worker.addHideRule(app: alert.app, field: .title, text: matchText)
        }
    }

    func hideAppRule(_ alert: WatchPulseAlert) {
        WKInterfaceDevice.current().play(.click)
        showToast("Hiding \(alert.app)")
        runMutation(clearingOverrideID: alert.id) { worker in
            try await worker.addHideRule(app: alert.app, field: .app, text: alert.app)
        }
    }

    func alerts(forApp app: String) -> [WatchPulseAlert] {
        snapshot.unreadAlerts.filter { $0.app.caseInsensitiveCompare(app) == .orderedSame }
    }

    private func showToast(_ message: String) {
        toastTask?.cancel()
        toastMessage = message
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if !Task.isCancelled {
                toastMessage = nil
            }
        }
    }

    private func runMutation(
        clearingOverrideID: Int64,
        _ operation: @escaping @Sendable (WatchSyncWorker) async throws -> WatchPulseSnapshot
    ) {
        let worker = self.worker
        Task {
            do {
                let updated = try await operation(worker)
                optimisticOverrides.removeValue(forKey: clearingOverrideID)
                applySnapshot(updated)
                _ = await syncNow(reason: "mutation")
            } catch {
                optimisticOverrides.removeValue(forKey: clearingOverrideID)
                syncState.finishFailed(error: SafeErrorFormatter.format(error))
            }
        }
    }

    private func applySnapshot(_ next: WatchPulseSnapshot) {
        snapshot = next
        WatchPulseSnapshot.saveToAppGroup(next)
        if next.widgetChangeKey != lastWidgetChangeKey {
            lastWidgetChangeKey = next.widgetChangeKey
            WidgetCenter.shared.reloadAllTimelines()
        }
    }
}
