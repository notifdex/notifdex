import Foundation
import UIKit

/// Memory-bounded, lazy thumbnail cache for device-local Apple Contact avatars.
/// Loads single-person BLOBs from SQLite off the main thread, decodes `UIImage` off the main thread,
/// deduplicates concurrent requests per person, and evicts automatically under memory pressure.
public final class ContactAvatarCache: @unchecked Sendable {
    public typealias AvatarDataLoader = @Sendable (String) async throws -> Data?

    private let cache = NSCache<NSString, UIImage>()
    private let loader: AvatarDataLoader
    private let lock = NSLock()
    private var missingPersonIDs: Set<String> = []
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private var memoryWarningObserver: NSObjectProtocol?

    public init(
        countLimit: Int = 200,
        totalCostLimit: Int = 8 * 1024 * 1024,
        loader: @escaping AvatarDataLoader
    ) {
        self.loader = loader
        cache.countLimit = countLimit
        cache.totalCostLimit = totalCostLimit

        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.handleMemoryWarning()
        }
    }

    public convenience init(
        service: CaptureService,
        countLimit: Int = 200,
        totalCostLimit: Int = 8 * 1024 * 1024
    ) {
        self.init(countLimit: countLimit, totalCostLimit: totalCostLimit) { personID in
            try await service.fetchAppleContactAvatarData(for: personID)
        }
    }

    deinit {
        if let memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
    }

    /// Synchronous in-memory cache lookup. Performs zero disk or SQLite I/O.
    public func cachedImage(for personID: String) -> UIImage? {
        guard !personID.isEmpty else { return nil }
        return cache.object(forKey: personID as NSString)
    }

    /// Lazily loads and decodes a single person's avatar thumbnail off the main thread.
    public func image(for personID: String) async -> UIImage? {
        guard !personID.isEmpty else { return nil }
        if let cached = cache.object(forKey: personID as NSString) {
            return cached
        }

        let existingTask: Task<UIImage?, Never>? = lock.withLock {
            if missingPersonIDs.contains(personID) {
                return Task { nil }
            }
            return inFlight[personID]
        }
        if let existingTask {
            return await existingTask.value
        }

        let loader = self.loader
        let task = Task.detached(priority: .utility) { () -> UIImage? in
            guard let data = try? await loader(personID), !data.isEmpty else {
                return nil
            }
            return UIImage(data: data)
        }

        let activeTask: Task<UIImage?, Never> = lock.withLock {
            if let raced = inFlight[personID] {
                task.cancel()
                return raced
            }
            inFlight[personID] = task
            return task
        }

        let decoded = await activeTask.value

        lock.withLock {
            if inFlight[personID] == activeTask {
                inFlight.removeValue(forKey: personID)
            }
            if let decoded {
                missingPersonIDs.remove(personID)
                let cost = Self.estimatedByteCost(for: decoded)
                cache.setObject(decoded, forKey: personID as NSString, cost: cost)
            } else {
                missingPersonIDs.insert(personID)
            }
        }

        return decoded
    }

    /// Removes any cached image or negative entry for a single person.
    public func invalidate(personID: String) {
        guard !personID.isEmpty else { return }
        cache.removeObject(forKey: personID as NSString)
        lock.withLock {
            missingPersonIDs.remove(personID)
            inFlight.removeValue(forKey: personID)?.cancel()
        }
    }

    /// Clears all cached avatars and negative entries (e.g., after Contacts sync, merge, or disconnect).
    public func invalidateAll() {
        cache.removeAllObjects()
        lock.withLock {
            missingPersonIDs.removeAll()
            for task in inFlight.values {
                task.cancel()
            }
            inFlight.removeAll()
        }
    }

    /// Evicts cached images on system memory warning. Exposed internally for unit testing.
    func handleMemoryWarning() {
        cache.removeAllObjects()
        lock.withLock {
            missingPersonIDs.removeAll()
        }
    }

    private static func estimatedByteCost(for image: UIImage) -> Int {
        if let cgImage = image.cgImage {
            return max(1, cgImage.bytesPerRow * cgImage.height)
        }
        let width = Int(image.size.width * image.scale)
        let height = Int(image.size.height * image.scale)
        return max(1, width * height * 4)
    }
}
