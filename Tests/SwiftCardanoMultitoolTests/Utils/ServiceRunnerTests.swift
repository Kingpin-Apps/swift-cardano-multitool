import Command
import Foundation
import Testing
@testable import SwiftCardanoMultitool

@Suite("ServiceRunner")
struct ServiceRunnerTests {
    static func shell(_ script: String, with runner: ServiceRunner) -> AsyncThrowingStream<CommandEvent, any Error> {
        runner.run(arguments: ["/bin/sh", "-c", script], environment: ["PATH": "/usr/bin:/bin"], workingDirectory: nil)
    }

    @Test("passes on what the process prints")
    func output() async throws {
        let runner = ServiceRunner()
        var output = "", errors = ""
        for try await event in Self.shell("echo one; echo two >&2", with: runner) {
            if event.isError { errors += event.string() ?? "" } else { output += event.string() ?? "" }
        }
        #expect(output == "one\n")
        #expect(errors == "two\n")
        await runner.waitUntilStopped()
    }

    @Test("fails with the exit code and the errors of the process")
    func failure() async {
        await #expect {
            for try await _ in Self.shell("echo broken >&2; exit 3", with: ServiceRunner()) {}
        } throws: { error in
            guard case CommandError.terminated(3, let text, _) = error else { return false }
            return text == "broken\n"
        }
    }

    @Test("fails when the program is not there, and does not wait for it")
    func missing() async {
        let runner = ServiceRunner()
        await #expect(throws: (any Error).self) {
            for try await _ in runner.run(arguments: ["/nowhere/node"], environment: [:], workingDirectory: nil) {}
        }
        await runner.waitUntilStopped()
    }

    @Test("sends one SIGINT when cancelled, and waits for the end of the shutdown", .timeLimit(.minutes(1)), arguments: [true, false])
    func stops(isPiped: Bool) async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("scm-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        // More than a pipe holds, while it shuts down. Piped output would end up in the test log.
        let flood = isPiped ? "" : "yes | head -n 100000;"
        let script = """
            trap '\(flood) sleep 1; echo stopped >> "\(file.path)"; exit 0' INT
            echo ready
            while true; do sleep 0.1; done
            """
        let task = Task {
            try await ServiceRunner.run(container: nil) { runner in
                let runner = try #require(runner)
                var stream = Self.shell(script, with: runner)
                // As `BinaryRunnable.start` does it, which loses the cancellation.
                if isPiped { stream = stream.pipedStream() }
                for try await _ in stream { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        _ = await task.result
        #expect(try String(contentsOf: file, encoding: .utf8) == "stopped\n")
    }

    #if os(Linux)
    @Test("starts the process with no signal blocked, whatever the thread blocks")
    func unblocked() async throws {
        let runner = ServiceRunner()
        let stream = await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                var all = sigset_t()
                sigfillset(&all)
                pthread_sigmask(SIG_BLOCK, &all, nil)
                continuation.resume(returning: Self.shell("grep SigBlk /proc/self/status", with: runner))
            }
        }
        var output = ""
        for try await event in stream { output += event.string() ?? "" }
        #expect(output.hasSuffix("\t0000000000000000\n"))
        await runner.waitUntilStopped()
    }
    #endif
}
