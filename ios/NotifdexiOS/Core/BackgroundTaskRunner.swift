import Foundation
import UIKit

/// Abstraction over `UIApplication.shared.beginBackgroundTask` so background DB write
/// and suspension-checkpoint guards can be verified deterministically in unit tests.
public protocol BackgroundTaskRunning: Sendable {
    @MainActor
    func beginTask(
        name: String,
        expirationHandler: @escaping @Sendable () -> Void
    ) -> UIBackgroundTaskIdentifier

    @MainActor
    func endTask(_ identifier: UIBackgroundTaskIdentifier)
}

private final class BackgroundTaskExecutionState<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var taskID: UIBackgroundTaskIdentifier = .invalid
    private var ended = false
    private var workTask: Task<T, Error>?

    func setWorkTask(_ task: Task<T, Error>) {
        lock.withLock { workTask = task }
    }

    func setTaskID(_ id: UIBackgroundTaskIdentifier) {
        lock.withLock { taskID = id }
    }

    func takeTaskIDForEnd() -> UIBackgroundTaskIdentifier? {
        lock.withLock {
            guard !ended, taskID != .invalid else { return nil }
            ended = true
            let id = taskID
            taskID = .invalid
            return id
        }
    }

    func cancelWork() {
        let task = lock.withLock { workTask }
        task?.cancel()
    }
}

public extension BackgroundTaskRunning {
    /// Runs an async operation guarded by an iOS background task assertion.
    /// If iOS invokes the expiration handler before the operation completes, the inner
    /// task is cancelled and the background task assertion is ended exactly once.
    func withBackgroundTask<T: Sendable>(
        name: String,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let state = BackgroundTaskExecutionState<T>()
        let endOnce: @Sendable () -> Void = { [self] in
            guard let id = state.takeTaskIDForEnd() else { return }
            Task { @MainActor in
                self.endTask(id)
            }
        }

        let taskID = await MainActor.run {
            self.beginTask(name: name) {
                state.cancelWork()
                endOnce()
            }
        }
        state.setTaskID(taskID)

        let work = Task<T, Error> {
            try await operation()
        }
        state.setWorkTask(work)

        defer {
            if let id = state.takeTaskIDForEnd() {
                Task { @MainActor in
                    self.endTask(id)
                }
            }
        }

        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }
}

/// Production `BackgroundTaskRunning` backed by `UIApplication.shared`.
public final class UIApplicationBackgroundTaskRunner: BackgroundTaskRunning, @unchecked Sendable {
    public static let shared = UIApplicationBackgroundTaskRunner()

    public init() {}

    @MainActor
    public func beginTask(
        name: String,
        expirationHandler: @escaping @Sendable () -> Void
    ) -> UIBackgroundTaskIdentifier {
        UIApplication.shared.beginBackgroundTask(withName: name, expirationHandler: expirationHandler)
    }

    @MainActor
    public func endTask(_ identifier: UIBackgroundTaskIdentifier) {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
    }
}
