import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Stops scm cleanly on Ctrl-C, `kill`, Ctrl-\\ or a closed terminal.
///
/// Decrypted keys that cardano-cli is reading are deleted, the terminal is put back as it was
/// (a prompt may have turned the echo and the cursor off) and scm exits with 128 + the signal
/// number, so a script can tell an interrupted run from a finished one.
enum Interruption {
    static let signals: [Int32] = [SIGINT, SIGTERM, SIGQUIT, SIGHUP]

    /// Start handling the signals. Call once, before the command runs.
    ///
    /// The signal handler may only do very little, so it passes the signal number through a pipe
    /// to a thread that does the work. A handler (unlike an ignored signal) is not inherited by
    /// the programs scm starts, so those still react to Ctrl-C.
    static func install() {
        var ends: [Int32] = [-1, -1]
        guard pipe(&ends) == 0 else { return }
        for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
        let readEnd = ends[0]
        signalPipe = ends[1]

        var terminal = termios()
        let hasTerminal = tcgetattr(STDIN_FILENO, &terminal) == 0
        let savedTerminal = terminal

        let thread = Thread {
            var number: UInt8 = 0
            while true {
                let count = read(readEnd, &number, 1)
                if count == 1 { break }
                if count < 0 && errno == EINTR { continue }
                return
            }
            DecryptedKeyFolder.removeAllForExit {
                if hasTerminal {
                    // A background process that changes the terminal would be stopped instead.
                    _ = signal(SIGTTOU, SIG_IGN)
                    var restored = savedTerminal
                    tcsetattr(STDIN_FILENO, TCSANOW, &restored)
                }
                if isatty(STDOUT_FILENO) != 0 {
                    let showCursor = Array("\u{1B}[?25h\n".utf8)
                    _ = write(STDOUT_FILENO, showCursor, showCursor.count)
                }
                _exit(exitCode(for: Int32(number)))
            }
        }
        thread.start()

        for number in signals {
            let previous = signal(number) { number in
                let savedErrno = errno
                var byte = UInt8(truncatingIfNeeded: number)
                _ = write(signalPipe, &byte, 1)
                errno = savedErrno
            }
            // `nohup` and background jobs start scm with a signal ignored; keep it that way.
            if unsafeBitCast(previous, to: Int.self) == unsafeBitCast(SIG_IGN, to: Int.self) {
                _ = signal(number, SIG_IGN)
            }
        }
    }

    /// The exit code of a run that `signal` stopped, as shells report it.
    static func exitCode(for signal: Int32) -> Int32 { 128 + signal }
}

/// The end of the pipe the signal handler writes to. A plain integer, set before the handler is
/// installed, because a handler must not run initialisers or take locks.
private nonisolated(unsafe) var signalPipe: Int32 = -1
