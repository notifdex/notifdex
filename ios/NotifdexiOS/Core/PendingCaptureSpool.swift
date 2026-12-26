import Foundation
import NotifdexCore
import SQLite3

/// Classifies SQLite busy/locked contention errors (`SQLITE_BUSY` = 5, `SQLITE_LOCKED` = 6)
/// across both `NotifdexCore.StoreError` and iOS `CaptureStoreError`.
public enum SQLiteBusyClassifier {
    public static func isBusy(_ error: Error) -> Bool {
        if let storeError = error as? StoreError {
            if let code = storeError.sqliteCode, isBusyCode(code) {
                return true
            }
            if let ext = storeError.sqliteExtendedCode, isBusyCode(ext & 0xFF) {
                return true
            }
            return false
        }
        if let captureError = error as? CaptureStoreError {
            if let code = captureError.sqliteCode, isBusyCode(code) || isBusyCode(code & 0xFF) {
                return true
            }
            return false
        }
        return false
    }

    private static func isBusyCode(_ code: Int32) -> Bool {
        code == SQLITE_BUSY || code == SQLITE_LOCKED
    }
}

/// Durable JSONL record stored in `PendingCaptureSpool` when `SQLITE_BUSY` exhausts retries.
public struct SpooledNotificationPayload: Codable, Equatable, Sendable {
    public let version: Int
    public let spoolID: String
    public let enqueuedAt: Double
    public let app: String
    public let title: String?
    public let subtitle: String?
    public let body: String?
    public let receivedAt: Double
    public let channel: CaptureChannel
    public let sourceMetadata: [String: String]

    public init(
        payload: IncomingNotificationPayload,
        spoolID: String = UUID().uuidString,
        enqueuedAt: Double = Date().timeIntervalSince1970
    ) {
        self.version = 1
        self.spoolID = spoolID
        self.enqueuedAt = enqueuedAt
        self.app = payload.app
        self.title = payload.title
        self.subtitle = payload.subtitle
        self.body = payload.body
        self.receivedAt = payload.receivedAt.timeIntervalSince1970
        self.channel = payload.channel
        self.sourceMetadata = payload.sourceMetadata
    }

    public func toIncomingPayload() -> IncomingNotificationPayload {
        IncomingNotificationPayload(
            app: app,
            title: title,
            subtitle: subtitle,
            body: body,
            receivedAt: Date(timeIntervalSince1970: receivedAt),
            channel: channel,
            sourceMetadata: sourceMetadata
        )
    }
}

extension SpooledNotificationPayload: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "SpooledNotificationPayload(version: \(version), enqueuedAt: \(Int64(enqueuedAt)), channel: \(channel.rawValue), content: <redacted>)"
    }
    public var debugDescription: String { description }
}

/// Defense-in-depth fallback JSONL spool queue for iOS Shortcuts captures when SQLite
/// write contention (`SQLITE_BUSY`) still exhausts bounded retries.
///
/// - Uses an in-process `NSLock` + cross-process advisory `flock` on a sibling `.lock` file.
/// - Applies `.completeUntilFirstUserAuthentication` protection on iOS so background Shortcuts
///   can append and drain safely while the device is locked after first unlock.
/// - Rewrites remaining entries atomically via temp file + `fsync` + replace on drain.
public final class PendingCaptureSpool: @unchecked Sendable {
    public struct DrainSummary: Equatable, Sendable {
        public static let empty = DrainSummary(
            processed: 0,
            captured: 0,
            duplicates: 0,
            skipped: 0,
            remaining: 0,
            stoppedOnBusy: false
        )

        public let processed: Int
        public let captured: Int
        public let duplicates: Int
        public let skipped: Int
        public let remaining: Int
        public let stoppedOnBusy: Bool

        public init(
            processed: Int,
            captured: Int,
            duplicates: Int,
            skipped: Int,
            remaining: Int,
            stoppedOnBusy: Bool
        ) {
            self.processed = processed
            self.captured = captured
            self.duplicates = duplicates
            self.skipped = skipped
            self.remaining = remaining
            self.stoppedOnBusy = stoppedOnBusy
        }
    }

    public static let defaultFilename = "pending-ingest.jsonl"
    public static let defaultMaxEntries = 500

    public static func defaultSpoolURL(alongside databaseURL: URL) -> URL {
        databaseURL
            .deletingLastPathComponent()
            .appendingPathComponent(defaultFilename)
    }

    public static func defaultShared() throws -> PendingCaptureSpool {
        let coreURL = try CaptureIngestService.defaultCoreDatabaseURL()
        return PendingCaptureSpool(fileURL: defaultSpoolURL(alongside: coreURL))
    }

    public let fileURL: URL
    public let maxEntries: Int

    private let lockURL: URL
    private let inProcessLock = NSLock()

    public init(fileURL: URL, maxEntries: Int = PendingCaptureSpool.defaultMaxEntries) {
        self.fileURL = fileURL
        self.lockURL = URL(fileURLWithPath: fileURL.path + ".lock")
        self.maxEntries = max(1, maxEntries)
    }

    /// Fast O(1) stat check with zero SQLite or file-body reads.
    public func hasPendingItems() -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let size = attrs[.size] as? NSNumber else {
            return false
        }
        return size.int64Value > 0
    }

    /// Returns the number of valid queued JSONL entries currently persisted in the spool file.
    public func pendingCount() -> Int {
        guard hasPendingItems() else { return 0 }
        return (try? withFileLock {
            loadEntriesLocked().count
        }) ?? 0
    }

    /// Appends a single notification payload durably to the JSONL spool file.
    public func append(
        _ payload: IncomingNotificationPayload,
        enqueuedAt: Date = Date()
    ) throws {
        try withFileLock {
            let directory = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            Self.applyBackgroundFriendlyProtection(to: directory)

            let record = SpooledNotificationPayload(
                payload: payload,
                enqueuedAt: enqueuedAt.timeIntervalSince1970
            )
            let encoder = JSONEncoder()
            var lineData = try encoder.encode(record)
            lineData.append(0x0A) // '\n'

            // Enforce bounded queue size if file already exists and is near/at cap.
            if FileManager.default.fileExists(atPath: fileURL.path) {
                var existing = loadEntriesLocked()
                if existing.count >= maxEntries {
                    existing.append(record)
                    let trimmed = Array(existing.suffix(maxEntries))
                    try writeEntriesAtomicallyLocked(trimmed)
                    return
                }
            }

            if !FileManager.default.fileExists(atPath: fileURL.path) {
                FileManager.default.createFile(
                    atPath: fileURL.path,
                    contents: nil,
                    attributes: Self.backgroundFileAttributes()
                )
            }
            Self.applyBackgroundFriendlyProtection(to: fileURL)

            let handle = try FileHandle(forWritingTo: fileURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: lineData)
            try handle.synchronize()
        }
    }

    /// Drains queued payloads in FIFO order using `handler`.
    /// Stops immediately and preserves remaining entries if `handler` throws a transient/busy error.
    @discardableResult
    public func drain(
        using handler: (IncomingNotificationPayload) throws -> CaptureOutcome
    ) -> DrainSummary {
        guard hasPendingItems() else { return .empty }
        let summary = try? withFileLock { () -> DrainSummary in
            let entries = loadEntriesLocked()
            guard !entries.isEmpty else {
                try? FileManager.default.removeItem(at: fileURL)
                return .empty
            }

            var processed = 0
            var captured = 0
            var duplicates = 0
            var skipped = 0
            var stoppedOnBusy = false
            var remaining: [SpooledNotificationPayload] = []

            for (index, entry) in entries.enumerated() {
                do {
                    let outcome = try handler(entry.toIncomingPayload())
                    switch outcome {
                    case .captured:
                        processed += 1
                        captured += 1
                    case .duplicate:
                        processed += 1
                        duplicates += 1
                    case .skipped:
                        processed += 1
                        skipped += 1
                    case .queued:
                        stoppedOnBusy = true
                        remaining = Array(entries[index...])
                    }
                    if stoppedOnBusy {
                        break
                    }
                } catch {
                    stoppedOnBusy = SQLiteBusyClassifier.isBusy(error)
                    remaining = Array(entries[index...])
                    break
                }
            }

            if remaining.isEmpty {
                try? FileManager.default.removeItem(at: fileURL)
            } else {
                try? writeEntriesAtomicallyLocked(remaining)
            }

            return DrainSummary(
                processed: processed,
                captured: captured,
                duplicates: duplicates,
                skipped: skipped,
                remaining: remaining.count,
                stoppedOnBusy: stoppedOnBusy
            )
        }
        return summary ?? .empty
    }

    // MARK: - Locking & Atomic File I/O

    private func withFileLock<T>(_ body: () throws -> T) throws -> T {
        inProcessLock.lock()
        defer { inProcessLock.unlock() }

        let directory = lockURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        Self.applyBackgroundFriendlyProtection(to: directory)

        let fd = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else {
            return try body()
        }
        Self.applyBackgroundFriendlyProtection(to: lockURL)
        defer {
            _ = flock(fd, LOCK_UN)
            close(fd)
        }
        _ = flock(fd, LOCK_EX)
        return try body()
    }

    private func loadEntriesLocked() -> [SpooledNotificationPayload] {
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else {
            return []
        }
        let decoder = JSONDecoder()
        var entries: [SpooledNotificationPayload] = []
        for rawLine in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            if let decoded = try? decoder.decode(SpooledNotificationPayload.self, from: Data(rawLine)) {
                entries.append(decoded)
            }
            // Corrupt or truncated JSONL lines are skipped so they never wedge subsequent valid entries.
        }
        return entries
    }

    private func writeEntriesAtomicallyLocked(_ entries: [SpooledNotificationPayload]) throws {
        if entries.isEmpty {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }
        let encoder = JSONEncoder()
        var output = Data()
        for entry in entries {
            let encoded = try encoder.encode(entry)
            output.append(encoded)
            output.append(0x0A)
        }

        let directory = fileURL.deletingLastPathComponent()
        let tempURL = directory.appendingPathComponent(".\(fileURL.lastPathComponent).tmp-\(UUID().uuidString)")
        FileManager.default.createFile(
            atPath: tempURL.path,
            contents: nil,
            attributes: Self.backgroundFileAttributes()
        )
        do {
            let handle = try FileHandle(forWritingTo: tempURL)
            do {
                try handle.write(contentsOf: output)
                try handle.synchronize()
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
            Self.applyBackgroundFriendlyProtection(to: tempURL)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: tempURL)
            } else {
                try FileManager.default.moveItem(at: tempURL, to: fileURL)
            }
            Self.applyBackgroundFriendlyProtection(to: fileURL)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }
    }

    private static func backgroundFileAttributes() -> [FileAttributeKey: Any]? {
        #if os(iOS)
        return [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        #else
        return nil
        #endif
    }

    private static func applyBackgroundFriendlyProtection(to url: URL) {
        #if os(iOS)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
        #endif
    }
}

extension PendingCaptureSpool: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "PendingCaptureSpool(maxEntries: \(maxEntries), path: <redacted>)"
    }
    public var debugDescription: String { description }
}
