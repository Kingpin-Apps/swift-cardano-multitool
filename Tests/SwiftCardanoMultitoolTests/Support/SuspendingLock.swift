import Foundation
import Synchronization

/// A lock for tests that change something process-wide, such as the working directory.
///
/// Waiting suspends the test and never blocks its thread. The test that holds the lock needs a
/// thread to go on, and blocked waiters could take all of them.
final class SuspendingLock: Sendable {
    private let isTaken = Mutex(false)

    func withLock<T>(_ body: () async throws -> T) async rethrows -> T {
        while !take() { await pause() }
        defer { isTaken.withLock { $0 = false } }
        return try await body()
    }

    private func take() -> Bool {
        isTaken.withLock { taken in
            defer { taken = true }
            return !taken
        }
    }

    /// Also waits in a cancelled task, unlike `Task.sleep`.
    private func pause() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(5)) { continuation.resume() }
        }
    }
}
