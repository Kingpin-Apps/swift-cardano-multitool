import Foundation

/// Serialises tests that set `CARDANO_MULTITOOL_DECRYPT_PASSWORD`.
///
/// The environment is process-wide and Swift Testing runs suites in parallel, which
/// `.serialized` does not cover. Without this lock one suite's `unsetenv` can land in the middle
/// of another suite's decryption, which then falls back to a password prompt and aborts.
enum DecryptPasswordEnvironment {
    private static let lock = SuspendingLock()
    static let key = "CARDANO_MULTITOOL_DECRYPT_PASSWORD"

    /// Run `body` with the variable set to `value` (or unset for `nil`), restoring it after.
    static func with<T>(_ value: String?, _ body: () async throws -> T) async rethrows -> T {
        try await lock.withLock {
            let previous = ProcessInfo.processInfo.environment[key]
            if let value { setenv(key, value, 1) } else { unsetenv(key) }
            defer {
                if let previous { setenv(key, previous, 1) } else { unsetenv(key) }
            }
            return try await body()
        }
    }
}
