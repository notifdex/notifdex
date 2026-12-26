import Foundation

/// Domain-scoped invalidation bitmask published whenever local storage or CloudKit sync mutates state.
public struct StoreChangeDomain: OptionSet, Sendable, Hashable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let inbox     = StoreChangeDomain(rawValue: 1 << 0)
    public static let followUps = StoreChangeDomain(rawValue: 1 << 1)
    public static let people    = StoreChangeDomain(rawValue: 1 << 2)
    public static let notes     = StoreChangeDomain(rawValue: 1 << 3)
    public static let rules     = StoreChangeDomain(rawValue: 1 << 4)
    public static let settings  = StoreChangeDomain(rawValue: 1 << 5)
    public static let sync      = StoreChangeDomain(rawValue: 1 << 6)
    public static let archive   = StoreChangeDomain(rawValue: 1 << 7)

    public static let all: StoreChangeDomain = [
        .inbox,
        .followUps,
        .people,
        .notes,
        .rules,
        .settings,
        .sync,
        .archive
    ]
}

/// Multi-subscriber fan-out bus for `StoreChangeDomain` invalidation events.
/// Every subscriber receives every matching event independently without stealing events from other subscribers.
public final class StoreChangeBus: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<StoreChangeDomain>.Continuation] = [:]
    private let onPublish: (@Sendable (StoreChangeDomain) -> Void)?

    public init(onPublish: (@Sendable (StoreChangeDomain) -> Void)? = nil) {
        self.onPublish = onPublish
    }

    /// Number of active subscribers (primarily for lifecycle and teardown tests).
    public var subscriberCount: Int {
        lock.withLock { continuations.count }
    }

    /// Creates an independent `AsyncStream` receiving all published `StoreChangeDomain` events.
    public func events() -> AsyncStream<StoreChangeDomain> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .unbounded) { continuation in
            lock.withLock {
                continuations[id] = continuation
            }
            continuation.onTermination = { [weak self] _ in
                self?.removeSubscriber(id: id)
            }
        }
    }

    /// Creates an independent `AsyncStream` receiving only events overlapping `filter`.
    public func events(matching filter: StoreChangeDomain) -> AsyncStream<StoreChangeDomain> {
        let upstream = events()
        return AsyncStream { continuation in
            let forwardTask = Task {
                for await domains in upstream {
                    if !domains.isDisjoint(with: filter) {
                        continuation.yield(domains)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                forwardTask.cancel()
            }
        }
    }

    /// Broadcasts `domains` to all current subscribers and optionally runs the system notification hook.
    /// Pass `broadcastExternally: false` when forwarding an inbound cross-process Darwin notification
    /// to avoid re-posting the Darwin notification in an infinite feedback loop.
    public func publish(_ domains: StoreChangeDomain, broadcastExternally: Bool = true) {
        guard !domains.isEmpty else { return }
        let snapshot = lock.withLock { Array(continuations.values) }
        for continuation in snapshot {
            continuation.yield(domains)
        }
        if broadcastExternally {
            onPublish?(domains)
        }
    }

    private func removeSubscriber(id: UUID) {
        lock.withLock {
            _ = continuations.removeValue(forKey: id)
        }
    }
}
