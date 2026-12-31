import Foundation
import SwiftCardanoUtils
import SystemPackage
import Testing
@testable import SwiftCardanoMultitool

@Suite("NodeDatabaseDirectory")
struct NodeDatabaseDirectoryTests {

    /// Runs `body` with a new directory that holds the given files.
    static func withDirectory(
        _ files: [String], _ body: (HostDatabaseDirectory, URL) throws -> Void
    ) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("scm-db-\(UUID().uuidString)")
        let db = root.appendingPathComponent("db")
        try FileManager.default.createDirectory(at: db, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for file in files {
            let url = db.appendingPathComponent(file)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try Data("x".utf8).write(to: url)
        }
        try body(HostDatabaseDirectory(path: FilePath(db.path)), db)
    }

    static func state(
        entries: [String] = [], lock: NodeDatabaseState.Lock = .free,
        available: UInt64 = 0, blockSize: UInt64 = 4096
    ) -> NodeDatabaseState {
        NodeDatabaseState(entries: entries, lock: lock, available: available, blockSize: blockSize)
    }

    // MARK: This machine

    @Test("a missing directory reads as empty, with the disk of the directory above it")
    func missing() throws {
        try Self.withDirectory([]) { empty, _ in
            let missing = try HostDatabaseDirectory(path: empty.path.appending("a").appending("db")).state()
            #expect(missing.entries.isEmpty)
            #expect(missing.lock == .free)
            #expect(missing.available > 0)
            let blockSize = try empty.state().blockSize
            #expect(missing.blockSize == blockSize)
        }
    }

    @Test("delete empties a database, also through a link, and keeps the directory")
    func deletes() throws {
        try Self.withDirectory(["immutable/00000.chunk", "ledger/1", "protocolMagicId"]) { directory, db in
            let link = db.deletingLastPathComponent().appendingPathComponent("link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: db)
            let linked = HostDatabaseDirectory(path: FilePath(link.path))
            let hasDatabase = try linked.state().containsDatabase(at: linked.path)
            #expect(hasDatabase)
            let size = try linked.allocatedSize()
            #expect(size >= 3)

            try linked.delete()
            let after = try directory.state()
            #expect(after.entries.isEmpty)
            #expect(FileManager.default.fileExists(atPath: link.path))
        }
    }

    @Test("a lock that is held means the database is in use, until it is released")
    func lock() throws {
        try Self.withDirectory(["immutable/00000.chunk", "lock"]) { directory, db in
            let before = try directory.state()
            #expect(before.lock == .free)
            let descriptor = open(db.appendingPathComponent("lock").path, O_RDWR)
            #expect(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
            let held = try directory.state()
            #expect(held.lock == .locked)
            close(descriptor)
            let released = try directory.state()
            #expect(released.lock == .free)
        }
    }

    // MARK: State

    @Test("only a node database counts, and other files are refused")
    func contents() throws {
        #expect(try !Self.state().containsDatabase(at: "/db"))
        #expect(try !Self.state(entries: [".DS_Store", "._immutable"]).containsDatabase(at: "/db"))
        #expect(try Self.state(entries: ["immutable", "clean"]).containsDatabase(at: "/db"))
        #expect(throws: SwiftCardanoMultitoolError.self) {
            try Self.state(entries: ["photo.jpg"]).containsDatabase(at: "/db")
        }
    }

    @Test("a lock that is held or cannot be read stops the deletion")
    func inUse() throws {
        try Self.state(lock: .free).checkNotInUse(at: "/db")
        for lock in [NodeDatabaseState.Lock.locked, .unknown] {
            #expect(throws: SwiftCardanoMultitoolError.self) { try Self.state(lock: lock).checkNotInUse(at: "/db") }
        }
    }

    // MARK: Disk space

    static let output = """
        {"mithril_client_cli_version":"0.12.38"}
        {"hash":"abc","beacon":{"epoch":334,"immutable_file_number":100},"total_db_size_uncompressed":1000,"ancillary":{"size_uncompressed":50,"locations":[]}}
        """

    @Test("reads the snapshot and adds the unused part of the blocks")
    func requiredSpace() throws {
        let snapshot = try MithrilSnapshot(output: Self.output)
        #expect(snapshot.hash == "abc")
        #expect(snapshot.requiredSpace(blockSize: 1) == 1600)
        #expect(snapshot.requiredSpace(blockSize: 1 << 20) == 1050 + 550 * 1_048_576)
        #expect(throws: SwiftCardanoMultitoolError.self) { try MithrilSnapshot(output: "[]") }
    }

    @Test("the space of the existing database counts, and is only measured when needed")
    func space() async throws {
        let snapshot = try MithrilSnapshot(output: Self.output)
        let enough = Self.state(available: 1600, blockSize: 1)
        try await snapshot.checkSpace(in: enough, at: "/db") {
            Issue.record("measured without need")
            return 0
        }
        let short = Self.state(available: 1000, blockSize: 1)
        try await snapshot.checkSpace(in: short, at: "/db") { 600 }
        for freed: UInt64 in [0, 599] {
            await #expect(throws: SwiftCardanoMultitoolError.self) {
                try await snapshot.checkSpace(in: short, at: "/db") { freed }
            }
        }
    }

    // MARK: Node version

    @Test("a node of an older release cannot use the ledger state", arguments: [
        ("11.1.2", "11.2.4", true), ("10.9.0", "11.2.4", true), ("11.2.0", "11.2.4", false),
        ("11.2.4", "11.2.4", false), ("11.10.0", "11.2.4", false), ("12.0.0", "11.2.4", false),
    ])
    func nodeVersion(node: String, snapshot: String, isProblem: Bool) throws {
        let output = Self.output.replacingOccurrences(
            of: "\"hash\"", with: "\"cardano_node_version\":\"\(snapshot)\",\"hash\""
        )
        let version = try #require(ToolVersion(in: node))
        #expect(try (MithrilSnapshot(output: output).problem(forNode: version) != nil) == isProblem)
        // An aggregator that does not tell the version.
        #expect(try MithrilSnapshot(output: Self.output).problem(forNode: version) == nil)
    }

    @Test("reads the version of a node container from its image", arguments: [
        ("ghcr.io/intersectmbo/cardano-node:11.2.4", "11.2.4"),
        ("localhost:5000/cardano-node:11.1.2-arm64", "11.1.2"),
        ("ghcr.io/intersectmbo/cardano-node:latest", nil), ("cardano-node", nil),
    ])
    func containerVersion(image: String, version: String?) async throws {
        var config = try MithrilSnapshotDownloadTests.config()
        config.cardano?.container = ContainerConfig(runtime: .docker, imageName: image)
        let found = await DownloadMainCommand.DatabaseSnapshot.nodeVersion(config: config)
        #expect(found?.description == version)
    }

    // MARK: Containers

    @Test("reads what the script prints inside the container")
    func containerState() throws {
        let state = try ContainerDatabaseDirectory.parse("""
            disk 4096 1000
            entry immutable
            entry a name
            lock locked
            """)
        #expect(state == Self.state(
            entries: ["immutable", "a name"], lock: .locked, available: 4_096_000, blockSize: 4096
        ))
        #expect(throws: SwiftCardanoMultitoolError.self) { try ContainerDatabaseDirectory.parse("sh: not found") }
    }

    @Test("reads whether a container runs from docker and from Apple's container", arguments: [
        (#"[{"State":{"Status":"running","Running":true}}]"#, true),
        (#"[{"State":{"Status":"exited","Running":false}}]"#, false),
        (#"[{"status":"running"}]"#, true),
        (#"[{"status":{"state":"stopped"}}]"#, false),
        ("[]", false), ("", false),
    ])
    func running(answer: String, expected: Bool) {
        #expect(DownloadMainCommand.DatabaseSnapshot.reportsRunning(Data(answer.utf8)) == expected)
    }
}
