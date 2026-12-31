import Command
import Foundation
import Path
import Synchronization
import SwiftCardanoUtils

/// Starts the processes of a service such as cardano-node, and stops them with `scm`.
///
/// Without a runner, `BinaryRunnable.start` passes on every signal, so a second Ctrl-C could end
/// cardano-node before it has closed its database. This runner passes on only the first. As `start`
/// does not wait for the process of a custom runner, ``run(container:_:)`` does.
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

            let parts = DispatchGroup()
            let errors = Mutex(Data())

            let output = Pipe()
            let errorOutput = Pipe()
            process.standardOutput = output
            process.standardError = errorOutput

            // Reads in a thread of its own, because the reports of a `readabilityHandler` can be
            // lost on Linux. Also reads after the stream was cancelled, so that the process never
            // waits for a full pipe while it shuts down.
            func read(_ pipe: Pipe, _ event: @escaping @Sendable (Data) -> CommandEvent) {
                let handle = pipe.fileHandleForReading
                Thread.detachNewThread {
                    while case let data = handle.availableData, !data.isEmpty {
                        continuation.yield(event(data))
                    }
                    parts.leave()
                }
            }
            // The end of the process, and of both its outputs.
            for _ in 0..<3 { parts.enter() }
            process.terminationHandler = { [self] process in
                processes.withLock { _ = $0.remove(process.processIdentifier) }
                parts.leave()
            }
            running.enter()
            do {
                // The lock keeps the end of a short process from coming before its start.
                try processes.withLock {
                    try Self.launch(process)
                    $0.insert(process.processIdentifier)
                }
            } catch {
                // Nothing ends these parts now, and a group must not go away before they end.
                for _ in 0..<3 { parts.leave() }
                running.leave()
                return continuation.finish(throwing: error)
            }

            read(output) { .standardOutput([UInt8]($0)) }
            read(errorOutput) { data in
                errors.withLock { $0 = ($0 + data).suffix(10_000) }
                return .standardError([UInt8](data))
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

    /// Starts a process with no signal blocked.
    ///
    /// On Linux a process inherits the blocked signals of the thread that starts it, and the threads
    /// of Dispatch block nearly all. The process would then never hear that it should stop.
    private static func launch(_ process: Process) throws {
        #if os(Linux)
        var all = sigset_t()
        var blocked = sigset_t()
        sigfillset(&all)
        pthread_sigmask(SIG_UNBLOCK, &all, &blocked)
        defer { pthread_sigmask(SIG_SETMASK, &blocked, nil) }
        #endif
        try process.run()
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
        // `start` has put the default handlers back, so another Ctrl-C would end `scm` before the
        // service has shut down. Not `SIG_IGN`, which a process started meanwhile would inherit.
        let interrupt = signal(SIGINT) { _ in }
        let terminate = signal(SIGTERM) { _ in }
        runner.stop()
        await runner.waitUntilStopped()
        signal(SIGINT, interrupt)
        signal(SIGTERM, terminate)
        try result.get()
    }
}
