import Foundation
import SystemPackage

/// The directory a snapshot is unpacked into, on this machine or inside a container.
protocol NodeDatabaseDirectory: Sendable {
    var path: FilePath { get }

    func state() async throws -> NodeDatabaseState

    /// The disk space that `delete()` frees.
    func allocatedSize() async throws -> UInt64

    /// Deletes what is in the directory. The directory stays, because it can be a link or a mount
    /// point.
    func delete() async throws
}

struct NodeDatabaseState: Equatable, Sendable {
    enum Lock: String, Sendable { case free, locked, unknown }

    /// The names of the files and directories in the directory. Empty if it does not exist.
    var entries: [String]
    /// The state of the lock that a node holds on its database for as long as it runs.
    var lock: Lock
    /// Bytes available on the disk.
    var available: UInt64
    /// A file takes up a multiple of this many bytes on the disk.
    var blockSize: UInt64

    /// Names that a node or a Mithril download creates in a database directory.
    private static let markers: Set<String> = ["immutable", "volatile", "ledger", "protocolMagicId"]

    /// Whether a node database is in the directory. Files that macOS leaves behind do not count.
    ///
    /// - Throws: If the directory holds something else, so that it is never offered for deletion.
    func containsDatabase(at path: FilePath) throws -> Bool {
        let content = entries.filter { $0 != ".DS_Store" && !$0.hasPrefix("._") }
        guard !content.isEmpty else { return false }
        guard !Self.markers.isDisjoint(with: content) else {
            throw SwiftCardanoMultitoolError.operationError(
                "\(path) is not empty and does not look like a node database, so it was left "
                    + "alone. Empty it, or pass another --download-dir"
            )
        }
        return true
    }

    /// - Throws: If a node has the database open, or if that cannot be told.
    func checkNotInUse(at path: FilePath) throws {
        switch lock {
            case .free: return
            case .locked:
                throw SwiftCardanoMultitoolError.operationError(
                    "A running node is using the database at \(path). Stop the node first"
                )
            case .unknown:
                throw SwiftCardanoMultitoolError.operationError(
                    "Cannot tell whether a node is using the database at \(path), so it was left "
                        + "alone. Make sure no node is running, and delete it yourself"
                )
        }
    }
}

// MARK: - This machine

struct HostDatabaseDirectory: NodeDatabaseDirectory {
    let path: FilePath

    func state() throws -> NodeDatabaseState {
        let exists = FileManager.default.fileExists(atPath: path.string)
        let disk = try Self.disk(of: path)
        return NodeDatabaseState(
            entries: exists ? try FileManager.default.contentsOfDirectory(atPath: path.string) : [],
            lock: Self.lock(path.appending("lock")),
            available: disk.available,
            blockSize: disk.blockSize
        )
    }

    func allocatedSize() throws -> UInt64 {
        // The enumerator does not follow links inside the directory, and neither does `delete`.
        let root = URL(fileURLWithPath: path.string).resolvingSymlinksInPath().path
        guard let files = FileManager.default.enumerator(atPath: root) else { return 0 }
        var size: UInt64 = 0
        for case let file as String in files {
            var info = stat()
            if lstat("\(root)/\(file)", &info) == 0 { size += UInt64(info.st_blocks) * 512 }
        }
        return size
    }

    func delete() throws {
        for entry in try FileManager.default.contentsOfDirectory(atPath: path.string) {
            do {
                try FileManager.default.removeItem(atPath: path.appending(entry).string)
            } catch CocoaError.fileNoSuchFile {
                // On exFAT, macOS deletes a file's `._` companion together with the file.
            }
        }
    }

    /// The disk of `path`, or of the closest directory above it that exists.
    private static func disk(of path: FilePath) throws -> (available: UInt64, blockSize: UInt64) {
        var existing = path
        while !FileManager.default.fileExists(atPath: existing.string), existing.removeLastComponent() {}
        var info = statvfs()
        guard statvfs(existing.isEmpty ? "." : existing.string, &info) == 0 else {
            throw SwiftCardanoMultitoolError.operationError(
                "Cannot read the free disk space at \(existing): \(String(cString: strerror(errno)))"
            )
        }
        let blockSize = UInt64(info.f_frsize)
        return (UInt64(info.f_bavail) * blockSize, blockSize)
    }

    /// Tries to take the lock a node takes, and gives it back at once.
    private static func lock(_ file: FilePath) -> NodeDatabaseState.Lock {
        let descriptor = open(file.string, O_RDONLY)
        guard descriptor >= 0 else { return errno == ENOENT ? .free : .unknown }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            return errno == EWOULDBLOCK ? .locked : .unknown
        }
        flock(descriptor, LOCK_UN)
        return .free
    }
}

// MARK: - A container

/// A directory inside the container that `mithril-client` runs in.
struct ContainerDatabaseDirectory: NodeDatabaseDirectory {
    let path: FilePath
    /// Runs `sh` with the given arguments inside the container, and returns its output.
    let shell: @Sendable ([String]) async throws -> String

    func state() async throws -> NodeDatabaseState {
        try Self.parse(try await run(Self.stateScript))
    }

    func allocatedSize() async throws -> UInt64 {
        let output = try await run(#"echo "used $(du -sk "$1/" | cut -f1)""#)
        guard let kilobytes = Self.values(output, "used").first.flatMap({ UInt64($0) }) else {
            throw Self.unreadable(output)
        }
        return kilobytes * 1024
    }

    func delete() async throws {
        _ = try await run(#"find "$1/" -mindepth 1 -maxdepth 1 -exec rm -rf {} +"#)
    }

    private func run(_ script: String) async throws -> String {
        try await shell(["-c", script, "sh", path.string])
    }

    static let stateScript = #"""
        p=$1
        while [ ! -e "$p" ]; do p=$(dirname "$p"); done
        echo "disk $(stat -f -c '%S %a' "$p")"
        if [ -d "$1" ]; then ls -A "$1/" | sed 's/^/entry /'; fi
        if [ ! -e "$1/lock" ]; then echo 'lock free'; exit 0; fi
        flock -n "$1/lock" true 2>/dev/null
        case $? in 0) echo 'lock free' ;; 1) echo 'lock locked' ;; *) echo 'lock unknown' ;; esac
        """#

    static func parse(_ output: String) throws -> NodeDatabaseState {
        let disk = values(output, "disk").first?.split(separator: " ").compactMap { UInt64($0) } ?? []
        guard disk.count == 2, let lock = values(output, "lock").first.flatMap(NodeDatabaseState.Lock.init) else {
            throw unreadable(output)
        }
        return NodeDatabaseState(
            entries: values(output, "entry"), lock: lock, available: disk[0] * disk[1], blockSize: disk[0]
        )
    }

    private static func values(_ output: String, _ key: String) -> [String] {
        output.split(whereSeparator: \.isNewline)
            .filter { $0.hasPrefix("\(key) ") }
            .map { String($0.dropFirst(key.count + 1)) }
    }

    private static func unreadable(_ output: String) -> SwiftCardanoMultitoolError {
        .operationError("Cannot read the download directory inside the container: \(output.displaySafe())")
    }
}
