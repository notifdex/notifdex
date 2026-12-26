import Foundation
import NotifdexCore

/// Coordinates concurrent read-only WAL SQLite connections alongside a dedicated serial writer queue.
///
/// - Writes execute serially on `writeQueue` using the primary read-write `CaptureStore` and `NotificationStore`.
/// - Reads execute concurrently on `readQueue` using a bounded pool of read-only `CaptureStore` connections
///   (`SQLITE_OPEN_READONLY` + `PRAGMA query_only = ON` in WAL mode) so Inbox, People, Today, and Notes
///   queries never serialize behind each other or stall behind maintenance/writes.
public final class DatabaseCoordinator: @unchecked Sendable {
    public enum QueryDomain: String, CaseIterable, Sendable, Hashable {
        case inbox
        case followUps
        case calendar
        case people
        case notes
        case settings
        case sync
        case storage
        case logs
    }

    public let coreStore: CaptureStore
    public let legacyStore: NotificationStore
    public let coreDatabaseURL: URL
    public let readPoolSize: Int

    private static let writeQueueKey = DispatchSpecificKey<Bool>()

    private let writeQueue = DispatchQueue(label: "com.notifdex.ios.db.write", qos: .userInitiated)
    private let readQueue = DispatchQueue(label: "com.notifdex.ios.db.read", qos: .userInitiated, attributes: .concurrent)
    private let poolLock = NSLock()
    private let poolSemaphore: DispatchSemaphore
    private var idleReaders: [CaptureStore] = []
    private var readerGeneration: UInt64 = 0

    private let metricsLock = NSLock()
    private var readCounts: [QueryDomain: Int] = [:]
    private var readErrorInjector: (@Sendable (QueryDomain?) -> Error?)?

    public init(
        coreStore: CaptureStore,
        legacyStore: NotificationStore,
        coreDatabaseURL: URL,
        readPoolSize: Int = 3
    ) {
        self.coreStore = coreStore
        self.legacyStore = legacyStore
        self.coreDatabaseURL = coreDatabaseURL
        let clampedPool = max(1, readPoolSize)
        self.readPoolSize = clampedPool
        self.poolSemaphore = DispatchSemaphore(value: clampedPool)
        self.writeQueue.setSpecific(key: Self.writeQueueKey, value: true)
    }

    // MARK: - Instrumentation (Zero-PII Structural Counters)

    public func recordRead(domain: QueryDomain) {
        metricsLock.withLock {
            readCounts[domain, default: 0] += 1
        }
    }

    public func readCountsSnapshot() -> [QueryDomain: Int] {
        metricsLock.withLock { readCounts }
    }

    public func resetReadCounts() {
        metricsLock.withLock {
            readCounts.removeAll()
        }
    }

    // MARK: - Concurrent WAL Reads

    /// Executes a read-only query concurrently on `readQueue` using a pooled read-only `CaptureStore`.
    public func read<T: Sendable>(
        domain: QueryDomain? = nil,
        _ work: @escaping @Sendable (CaptureStore) throws -> T
    ) async throws -> T {
        if let domain {
            recordRead(domain: domain)
        }
        return try await withCheckedThrowingContinuation { continuation in
            readQueue.async { [self] in
                do {
                    if let injected = self.injectedReadError(for: domain) {
                        throw injected
                    }
                    let result = try self.withPooledReader(work)
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Executes a read-only query against both `CaptureStore` and `NotificationStore` off the main thread.
    public func readWithLegacy<T: Sendable>(
        domain: QueryDomain? = nil,
        _ work: @escaping @Sendable (CaptureStore, NotificationStore) throws -> T
    ) async throws -> T {
        if let domain {
            recordRead(domain: domain)
        }
        return try await withCheckedThrowingContinuation { continuation in
            readQueue.async { [self] in
                do {
                    if let injected = self.injectedReadError(for: domain) {
                        throw injected
                    }
                    let result = try self.withPooledReader { reader in
                        try work(reader, self.legacyStore)
                    }
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Synchronous read helper (used by deterministic unit tests and compatibility facades).
    public func readSync<T>(
        domain: QueryDomain? = nil,
        _ work: (CaptureStore) throws -> T
    ) throws -> T {
        if let domain {
            recordRead(domain: domain)
        }
        return try withPooledReader(work)
    }

    // MARK: - Serialized Writes

    /// Executes a mutation serially on `writeQueue` off the main thread.
    public func write<T: Sendable>(
        _ work: @escaping @Sendable (CaptureStore, NotificationStore) throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            writeQueue.async { [self] in
                do {
                    let result = try work(self.coreStore, self.legacyStore)
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Synchronous serialized write helper (used by unit tests and compatibility facades).
    public func writeSync<T>(
        _ work: (CaptureStore, NotificationStore) throws -> T
    ) throws -> T {
        try writeQueue.sync {
            try work(coreStore, legacyStore)
        }
    }

    /// Drops idle pooled read-only connections (e.g., after `VACUUM` / database compaction).
    public func invalidateReaders() {
        poolLock.withLock {
            readerGeneration &+= 1
            idleReaders.removeAll()
        }
    }

    /// Releases idle pooled read-only WAL connections and passively checkpoints both
    /// `CaptureStore` and `NotificationStore` before iOS suspends the app.
    public func prepareForBackgroundSuspension() async {
        invalidateReaders()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writeQueue.async { [self] in
                _ = self.coreStore.checkpointWAL(mode: "PASSIVE")
                self.legacyStore.checkpointWALPassive()
                continuation.resume()
            }
        }
    }

    /// Synchronous variant of `prepareForBackgroundSuspension()` for deterministic tests.
    public func prepareForBackgroundSuspensionSync() {
        invalidateReaders()
        writeQueue.sync {
            _ = coreStore.checkpointWAL(mode: "PASSIVE")
            legacyStore.checkpointWALPassive()
        }
    }

    /// Test helper: blocks the writer/maintenance queue to prove `CaptureIngestService` never waits on it.
    public func withBlockedWriteQueueForTesting(_ work: () -> Void) {
        writeQueue.sync(execute: work)
    }

    /// Test helper: injects transient read errors for deterministic error/retry coverage.
    public func setReadErrorInjectorForTesting(_ injector: (@Sendable (QueryDomain?) -> Error?)?) {
        metricsLock.withLock {
            readErrorInjector = injector
        }
    }

    private func injectedReadError(for domain: QueryDomain?) -> Error? {
        let injector = metricsLock.withLock { readErrorInjector }
        return injector?(domain)
    }

    // MARK: - Reader Pool Management

    private func withPooledReader<T>(_ work: (CaptureStore) throws -> T) throws -> T {
        poolSemaphore.wait()
        let (dedicatedReader, generation) = checkoutDedicatedReader()
        if let reader = dedicatedReader {
            defer {
                checkinReader(reader, generation: generation)
                poolSemaphore.signal()
            }
            return try work(reader)
        }
        // Read-only WAL connection checkout failed transiently; release the pool slot and
        // serialize the fallback read onto `writeQueue` so `coreStore` is never accessed concurrently.
        poolSemaphore.signal()
        if DispatchQueue.getSpecific(key: Self.writeQueueKey) == true {
            return try work(coreStore)
        }
        return try writeQueue.sync {
            try work(coreStore)
        }
    }

    private func checkoutDedicatedReader() -> (CaptureStore?, UInt64) {
        let (cached, generation): (CaptureStore?, UInt64) = poolLock.withLock {
            let gen = readerGeneration
            let store = idleReaders.popLast()
            return (store, gen)
        }
        if let cached {
            return (cached, generation)
        }
        if let opened = try? CaptureStore(readOnlyPath: coreDatabaseURL.path, busyTimeoutMs: 5000) {
            return (opened, generation)
        }
        return (nil, generation)
    }

    private func checkinReader(_ reader: CaptureStore, generation: UInt64) {
        poolLock.withLock {
            if readerGeneration == generation, idleReaders.count < readPoolSize {
                idleReaders.append(reader)
            }
        }
    }
}
