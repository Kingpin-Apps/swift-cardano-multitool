import Foundation

/// Outcome of a single process invocation.
public struct ProcessOutcome: Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: Data

    public init(exitCode: Int32, stdout: Data = Data(), stderr: Data = Data()) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

/// Abstraction over `Foundation.Process` invocations.
///
/// Production code uses `SystemProcessRunner`, which spawns a real subprocess. Tests
/// override `Processes.$current` with a `RecordedProcessRunner` (defined in the test
/// target) that returns canned `ProcessOutcome` values and records each invocation
/// for assertions.
///
/// Functions whose `Process()` use does not yet route through this protocol (notably
/// `runForegroundProcess` with its signal-forwarding loop) remain hard-coded against
/// `Foundation.Process`. Migrate them on demand.
public protocol ProcessRunner: Sendable {
    /// Spawn `executable` with the given arguments, wait for it to complete, and
    /// return its outcome. Throws if the process cannot be launched.
    ///
    /// - Parameters:
    ///   - executable: Absolute URL of the binary to run.
    ///   - arguments: Argument list (excluding argv[0]).
    ///   - environment: Override environment, or `nil` to inherit the parent's.
    func run(
        _ executable: URL,
        arguments: [String],
        environment: [String: String]?
    ) async throws -> ProcessOutcome
}

extension ProcessRunner {
    /// Convenience overload that inherits the parent's environment.
    public func run(
        _ executable: URL,
        arguments: [String]
    ) async throws -> ProcessOutcome {
        try await run(executable, arguments: arguments, environment: nil)
    }
}

/// Production `ProcessRunner` that spawns a real `Foundation.Process`.
public struct SystemProcessRunner: ProcessRunner {
    /// Stop the process and throw when it runs longer than this many seconds; `nil` waits for ever.
    public let timeout: Int?

    public init(timeout: Int? = nil) {
        self.timeout = timeout
    }

    public func run(
        _ executable: URL,
        arguments: [String],
        environment: [String: String]?
    ) async throws -> ProcessOutcome {
        try await withCheckedThrowingContinuation { continuation in
            // Reading blocks, so it stays off the cooperative threads.
            DispatchQueue.global().async {
                continuation.resume(with: Result {
                    try runToEnd(executable, arguments: arguments, environment: environment)
                })
            }
        }
    }

    /// Both pipes are read to their end before the exit is awaited. A child that fills a
    /// pipe nobody reads (about 64 KB) would otherwise never exit.
    private func runToEnd(
        _ executable: URL,
        arguments: [String],
        environment: [String: String]?
    ) throws -> ProcessOutcome {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment {
            process.environment = environment
        }
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()

        let child = RunningChild(process)
        if let timeout {
            DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(timeout)) { child.expire() }
        }

        let errorOutput = PipeReader(stderrPipe)
        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = errorOutput.wait()
        process.waitUntilExit()

        if child.finish() {
            throw SwiftCardanoMultitoolError.operationError(
                "\(executable.lastPathComponent) did not finish within \(timeout ?? 0) seconds and was stopped."
            )
        }
        return ProcessOutcome(exitCode: process.terminationStatus, stdout: stdoutData, stderr: stderrData)
    }
}

/// Reads one pipe to its end on a thread of its own.
private final class PipeReader: @unchecked Sendable {
    private let group = DispatchGroup()
    private var data = Data()

    init(_ pipe: Pipe) {
        let handle = pipe.fileHandleForReading
        DispatchQueue.global().async(group: group) { [self] in
            data = handle.readDataToEndOfFile()
        }
    }

    func wait() -> Data {
        group.wait()
        return data
    }
}

/// A child process that a deadline may stop while it still runs.
private final class RunningChild: @unchecked Sendable {
    private let lock = NSLock()
    private let process: Process
    private var finished = false
    private var expired = false

    init(_ process: Process) { self.process = process }

    func expire() {
        lock.withLock {
            guard !finished, process.isRunning else { return }
            expired = true
            kill(process.processIdentifier, SIGKILL)
        }
    }

    /// Returns whether the deadline stopped the process.
    func finish() -> Bool {
        lock.withLock {
            finished = true
            return expired
        }
    }
}

/// Task-local override hook for the process runner.
public enum Processes {
    @TaskLocal public static var current: any ProcessRunner = SystemProcessRunner()
}
