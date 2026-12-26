import Foundation
import NotifdexCore

/// Minimal, isolated notification ingestion service for Apple Shortcuts (`CaptureNotificationIntent`)
/// and manual test captures.
///
/// Hard isolation boundary (#380 / #392):
/// - Owns its own dedicated `.userInitiated` serial `captureQueue`.
/// - Zero dependency on UI snapshots, People Map, Calendar, or database maintenance queues.
/// - Failable `resolveShared()` never caches transient initialization failures.
public final class CaptureIngestService: @unchecked Sendable {
    public static let darwinChangeNotificationName = "com.notifdex.ios.captureStoreDidChange"

    private static let sharedLock = NSLock()
    private static var cachedShared: CaptureIngestService?

    /// Resolves and caches the process-wide `CaptureIngestService` without crashing on transient
    /// initialization failures (e.g. device locked before first unlock or `SQLITE_BUSY`).
    /// Failed attempts are not cached so subsequent Shortcuts invocations can recover cleanly.
    public static func resolveShared() throws -> CaptureIngestService {
        sharedLock.lock()
        defer { sharedLock.unlock() }
        if let existing = cachedShared {
            return existing
        }
        let legacyURL = try defaultDatabaseURL()
        let coreURL = try defaultCoreDatabaseURL()
        let legacyStore = try NotificationStore(databaseURL: legacyURL)
        let coreStore = try CaptureStore(path: coreURL.path)
        let created = CaptureIngestService(store: legacyStore, coreStore: coreStore, coreDatabaseURL: coreURL)
        cachedShared = created
        return created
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

    public let store: NotificationStore
    public let coreStore: CaptureStore
    public let coreDatabaseURL: URL
    public let spool: PendingCaptureSpool

    /// Dedicated high-priority serial queue for Shortcuts notification ingestion so live captures
    /// never wait behind heavy UI snapshot queries or database maintenance.
    private let captureQueue = DispatchQueue(label: "com.notifdex.ios.capture", qos: .userInitiated)
    private let onIngestChange: @Sendable (StoreChangeDomain) -> Void
    private var busyErrorInjector: (@Sendable () -> Error?)?

    public init(
        store: NotificationStore,
        coreStore: CaptureStore,
        coreDatabaseURL: URL,
        spool: PendingCaptureSpool? = nil,
        onIngestChange: (@Sendable (StoreChangeDomain) -> Void)? = nil
    ) {
        self.store = store
        self.coreStore = coreStore
        self.coreDatabaseURL = coreDatabaseURL
        self.spool = spool ?? PendingCaptureSpool(
            fileURL: PendingCaptureSpool.defaultSpoolURL(alongside: coreDatabaseURL)
        )
        self.onIngestChange = onIngestChange ?? { _ in
            CaptureIngestService.postSystemChangeNotifications()
        }
    }

    /// Test hook to deterministically inject transient `SQLITE_BUSY` errors during ingest.
    internal func setBusyErrorInjectorForTesting(_ injector: (@Sendable () -> Error?)?) {
        captureQueue.sync {
            busyErrorInjector = injector
        }
    }

    public static func postSystemChangeNotifications() {
        NotificationCenter.default.post(name: .notifdexCaptureStoreDidChange, object: nil)
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(darwinChangeNotificationName as CFString),
            nil,
            nil,
            true
        )
    }

    public func ingest(_ payload: IncomingNotificationPayload) throws -> CaptureOutcome {
        try captureQueue.sync {
            try ingestLocked(payload)
        }
    }

    public func ingestAsync(_ payload: IncomingNotificationPayload) async throws -> CaptureOutcome {
        try await withCheckedThrowingContinuation { continuation in
            captureQueue.async { [self] in
                do {
                    continuation.resume(returning: try self.ingestLocked(payload))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Drains any payloads previously queued in `PendingCaptureSpool` when SQLite was busy.
    /// Strictly a zero-SQLite no-op when no spool file exists or the file is empty.
    @discardableResult
    public func drainSpoolIfNeeded() -> PendingCaptureSpool.DrainSummary {
        guard spool.hasPendingItems() else { return .empty }
        return captureQueue.sync {
            drainSpoolLocked()
        }
    }

    /// Async off-main-thread variant of `drainSpoolIfNeeded()`.
    /// Strictly a zero-SQLite no-op when no spool file exists or the file is empty.
    @discardableResult
    public func drainSpoolIfNeededAsync() async -> PendingCaptureSpool.DrainSummary {
        guard spool.hasPendingItems() else { return .empty }
        return await withCheckedContinuation { continuation in
            captureQueue.async { [self] in
                continuation.resume(returning: self.drainSpoolLocked())
            }
        }
    }

    /// Must be called on `captureQueue`.
    private func drainSpoolLocked() -> PendingCaptureSpool.DrainSummary {
        guard spool.hasPendingItems() else { return .empty }
        let summary = spool.drain { queuedPayload in
            try self.ingestDirectLocked(queuedPayload)
        }
        return summary
    }

    /// Must be called on `captureQueue`.
    private func ingestLocked(_ payload: IncomingNotificationPayload) throws -> CaptureOutcome {
        do {
            let outcome = try ingestDirectLocked(payload)
            if spool.hasPendingItems() {
                _ = drainSpoolLocked()
            }
            return outcome
        } catch {
            if SQLiteBusyClassifier.isBusy(error),
               let normalized = CaptureNormalizer.normalize(payload) {
                do {
                    try spool.append(payload)
                    return .queued(appLabel: normalized.appLabel)
                } catch {
                    // Fall through and surface the original SQLite busy error if spooling also fails.
                }
            }
            throw error
        }
    }

    /// Performs a direct SQLite ingest without spool fallback. Must be called on `captureQueue`.
    private func ingestDirectLocked(_ payload: IncomingNotificationPayload) throws -> CaptureOutcome {
        if let injected = busyErrorInjector?() {
            throw injected
        }
        let now = payload.receivedAt.timeIntervalSince1970
        guard let normalized = CaptureNormalizer.normalize(payload) else {
            let cleanedApp = CaptureNormalizer.normalizeAppLabel(payload.app)
            try? store.recordExecutionLog(
                appLabel: cleanedApp.isEmpty ? "(empty)" : cleanedApp,
                outcome: "skipped",
                detail: CaptureSkipReason.emptyPayload.message,
                at: now
            )
            onIngestChange([.settings])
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
            onIngestChange([.settings])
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
                onIngestChange([.settings])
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
            onIngestChange([.settings])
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
            onIngestChange(inserted ? [.inbox, .people, .settings] : [.settings])
            return outcome
        } catch {
            if !SQLiteBusyClassifier.isBusy(error) {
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
                onIngestChange([.settings])
            }
            throw error
        }
    }
}
