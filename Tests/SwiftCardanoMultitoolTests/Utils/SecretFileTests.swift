import Foundation
import SystemPackage
import Testing
@testable import SwiftCardanoMultitool

@Suite("FileUtils secret files")
struct SecretFileTests {

    @Test("a new secret file is private and never replaces an existing one")
    func createIsExclusive() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }

        try FileUtils.createSecretFile(folder.path("a"), data: Data("one".utf8))
        #expect(try folder.mode("a") == 0o600)
        try FileUtils.createSecretFile(folder.path("b"), data: Data("one".utf8), mode: 0o400)
        #expect(try folder.mode("b") == 0o400)

        #expect(throws: SwiftCardanoMultitoolError.self) {
            try FileUtils.createSecretFile(folder.path("a"), data: Data("two".utf8))
        }
        #expect(try folder.text("a") == "one")
    }

    @Test("a link planted at the path is not followed")
    func createRefusesLink() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try FileManager.default.createSymbolicLink(
            atPath: folder.path("link").string, withDestinationPath: folder.path("elsewhere").string)

        #expect(throws: SwiftCardanoMultitoolError.self) {
            try FileUtils.createSecretFile(folder.path("link"), data: Data("secret".utf8))
        }
        #expect(!FileManager.default.fileExists(atPath: folder.path("elsewhere").string))
    }

    @Test("writing through a link changes its target and keeps the link")
    func dumpFollowsLink() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try "old".write(toFile: folder.path("real").string, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: folder.path("link").string, withDestinationPath: "real")

        try await FileUtils.dumpLockedFile(folder.path("link"), data: "new")
        #expect(try folder.text("real") == "new")
        #expect(try folder.mode("real") == 0o400)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: folder.path("link").string) == "real")

        try FileUtils.dumpFile(folder.path("link"), data: "newer")
        #expect(try folder.text("real") == "newer")
        #expect(try folder.names() == ["real", "link"])
    }

    @Test("a failed write leaves the old file and no temporary file")
    func failedReplaceKeepsOldFile() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        // A folder cannot be replaced by a file.
        try FileManager.default.createDirectory(atPath: folder.path("taken/child").string, withIntermediateDirectories: true)

        await #expect(throws: SwiftCardanoMultitoolError.self) {
            try await FileUtils.dumpLockedFile(folder.path("taken"), data: "secret")
        }
        #expect(try folder.names() == ["taken"])
    }

    @Test("a new config file is private and an existing one keeps its permissions")
    func configFilePermissions() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }

        try TestConfigs.make().save(to: folder.path("new.json"))
        #expect(try folder.mode("new.json") == 0o600)

        try "{}".write(toFile: folder.path("shared.json").string, atomically: true, encoding: .utf8)
        try FileUtils.chmodFile(folder.path("shared.json"), perms: "640")
        try TestConfigs.make().save(to: folder.path("shared.json"), overwrite: true)
        #expect(try folder.mode("shared.json") == 0o640)
    }
}

@Suite("Interruption")
struct InterruptionTests {
    @Test("an interrupted run exits with 128 plus the signal number")
    func exitCodes() {
        #expect(Interruption.exitCode(for: SIGINT) == 130)
        #expect(Interruption.exitCode(for: SIGTERM) == 143)
    }
}
