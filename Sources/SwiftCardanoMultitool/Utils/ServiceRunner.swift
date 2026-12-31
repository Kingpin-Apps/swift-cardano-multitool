import Command
import Foundation
import Path
import Synchronization
import SwiftCardanoUtils

/// Starts the processes of a service such as cardano-node, and stops them with `scm`.
///
/// When `scm` gets a signal, `BinaryRunnable.start` cancels its stream and returns at once. But
/// `pipedStream()`, which prints the output, does not cancel the stream it reads, so the process
/// never hears of it and stays behind. ``run(container:_:)`` therefore stops what is still running
/// after `start`, and waits for its end.
final class ServiceRunner: CommandRunning {
    private let running = DispatchGroup()
    /// The running processes that were not asked to stop.
    private let processes = Mutex(Set<pid_t>())

    func run(
        arguments: [String],
        environment: [String: String],
        workingDirectory: Path.AbsolutePath?
    ) -> AsyncThrowingStream<CommandEvent, any Error> {
        AsyncThrowingStream(CommandEvent.self, bufferingPolicy: .unbounded) { continuation in
            guard let name = arguments.first else {
                return continuation.finish(throwing: CommandError.missingExecutableName)
            }

            let process = Process()
            // `env` replaces itself with a command from `PATH`, and keeps the process identifier.
            let isPath = name.contains("/")
            process.executableURL = URL(fileURLWithPath: isPath ? name : "/usr/bin/env")
            process.arguments = isPath ? Array(arguments.dropFirst()) : arguments
            process.environment = environment
            process.standardInput = FileHandle.standardInput
            if let workingDirectory {
                process.currentDirectoryURL = URL(fileURLWithPath: workingDirectory.pathString)
            }

            // The end of the process, and of each of its outputs.
            let parts = DispatchGroup()
            let errors = Mutex(Data())

            func forward(_ event: @escaping @Sendable (Data) -> CommandEvent) -> Pipe {
                let pipe = Pipe()
                parts.enter()
                // Also reads after the stream was cancelled, so that the process never waits for
                // a full pipe while it shuts down.
                pipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    guard !data.isEmpty else {
                        handle.readabilityHandler = nil
                        parts.leave()
                        return
                    }
                    continuation.yield(event(data))
                }
                return pipe
            }
            let output = forward { .standardOutput([UInt8]($0)) }
            let errorOutput = forward { data in
                errors.withLock { $0 = ($0 + data).suffix(10_000) }
                return .standardError([UInt8](data))
            }
            process.standardOutput = output
            process.standardError = errorOutput

            parts.enter()
            process.terminationHandler = { [self] process in
                processes.withLock { _ = $0.remove(process.processIdentifier) }
                parts.leave()
            }
            running.enter()
            do {
                // The lock keeps the end of a short process from coming before its start.
                try processes.withLock {
                    try process.run()
                    $0.insert(process.processIdentifier)
                }
            } catch {
                // Nothing ends these parts now, and a group must not go away before they end.
                for pipe in [output, errorOutput] {
                    pipe.fileHandleForReading.readabilityHandler = nil
                    parts.leave()
                }
                parts.leave()
                running.leave()
                return continuation.finish(throwing: error)
            }

            let pid = process.processIdentifier
            continuation.onTermination = { [self] reason in
                if case .cancelled = reason { stop(pid) }
            }

            parts.notify(queue: .global()) { [running] in
                let status = process.terminationStatus
                if process.terminationReason == .uncaughtSignal {
                    continuation.finish(throwing: CommandError.signalled(status, command: arguments))
                } else if status != 0 {
                    let text = String(decoding: errors.withLock { $0 }, as: UTF8.self)
                    continuation.finish(
                        throwing: CommandError.terminated(status, stderr: text, command: arguments)
                    )
                } else {
                    continuation.finish()
                }
                running.leave()
            }
        }
    }

    /// Asks a process to shut down, but only once: a second SIGINT can end cardano-node before it
    /// has closed its database.
    private func stop(_ pid: pid_t) {
        processes.withLock {
            if $0.remove(pid) != nil { _ = kill(pid, SIGINT) }
        }
    }

    /// Asks all processes to shut down.
    func stop() {
        for pid in processes.withLock({ $0 }) { stop(pid) }
    }

    /// Returns when no process runs any more.
    func waitUntilStopped() async {
        await withCheckedContinuation { continuation in
            running.notify(queue: .global()) { continuation.resume() }
        }
    }

    /// Runs a service until it ends, or until `scm` is stopped and the service has shut down.
    ///
    /// - Parameter container: The container the service runs in. The library passes signals on to
    ///   it, so it needs no runner.
    static func run(
        container: ContainerConfig?,
        _ start: (ServiceRunner?) async throws -> Void
    ) async throws {
        guard container == nil else { return try await start(nil) }
        let runner = ServiceRunner()
        let result: Result<Void, any Error>
        do {
            result = .success(try await start(runner))
        } catch {
            result = .failure(error)
        }
        runner.stop()
        await runner.waitUntilStopped()
        try result.get()
    }
}
