import ArgumentParser
import Foundation
import SwiftCardanoCore
import SwiftCardanoUtils
import SystemPackage
import Testing
@testable import SwiftCardanoMultitool

@Suite("Operational certificate counter")
struct OperationalCertificateTests {

    /// A pool with cold keys and a counter file, in a folder of its own.
    private struct PoolFolder {
        let folder: TemporaryFolder
        let name: String
        let coldKey: StakePoolVerificationKey
        let config: MultitoolConfig

        init(counter: UInt? = 5) throws {
            folder = try TemporaryFolder()
            name = folder.path("pool").string
            let pair = try StakePoolKeyPair.generate()
            coldKey = pair.verificationKey
            try pair.signingKey.save(to: folder.path("pool.cold.skey").string)
            try pair.verificationKey.save(to: folder.path("pool.cold.vkey").string)
            if let counter {
                try OperationalCertificateIssueCounter(counterValue: counter, coldVerificationKey: coldKey)
                    .save(to: folder.path("pool.cold.counter").string)
            }
            let nodeConfig = try #require(Bundle.module.url(forResource: "Fixtures/preview/config", withExtension: "json"))
            config = MultitoolConfig(
                cardano: CardanoConfig(
                    config: FilePath(nodeConfig.path), network: .preview, era: .conway, ttlBuffer: 1000
                ),
                mode: .offline,
                tokenMetaServer: TokenMetaServerURLs(),
                adaHandlePolicy: AdaHandlePolicyIds()
            )
        }

        func counter() throws -> UInt {
            try OperationalCertificateIssueCounter.load(from: folder.path("pool.cold.counter").string).counterValue
        }

        func makeKESKeys() async throws {
            var command = try GenerateMainCommand.NodeKESKeys.parse([
                "--pool-name", name, "--key-gen-method", "cli", "--tool", "swift-cardano",
            ])
            try await Configs.$override.withValue(config) { try await command.run() }
        }

        func issue(_ extra: String...) async throws {
            var command = try GenerateMainCommand.NodeOperationalCertificate.parse(
                ["--pool-name", name, "--tool", "swift-cardano"] + extra)
            try await Configs.$override.withValue(config) { try await command.run() }
        }

        func number(_ file: String) throws -> UInt64 {
            try OperationalCertificate.load(from: folder.path(file).string).sequenceNumber
        }
    }

    @Test("each certificate gets the next number, and the counter file moves on")
    func counterAdvances() async throws {
        let pool = try PoolFolder(counter: 5)
        defer { pool.folder.remove() }

        try await pool.makeKESKeys()
        try await pool.issue()
        #expect(try pool.number("pool.node-000.opcert") == 5)
        #expect(try pool.counter() == 6)

        try await pool.makeKESKeys()
        try await pool.issue()
        #expect(try pool.number("pool.node-001.opcert") == 6)
        #expect(try pool.counter() == 7)
        #expect(try pool.folder.mode("pool.cold.counter") == 0o400)
    }

    @Test("the option raises the counter without a prompt")
    func optionRaisesCounter() async throws {
        let pool = try PoolFolder(counter: 5)
        defer { pool.folder.remove() }
        try await pool.makeKESKeys()
        try await pool.issue("--use-op-cert-counter", "9")
        #expect(try pool.number("pool.node-000.opcert") == 9)
        #expect(try pool.counter() == 10)
    }

    @Test("a missing counter file stops the command, and the option replaces it")
    func missingCounter() async throws {
        let pool = try PoolFolder(counter: nil)
        defer { pool.folder.remove() }
        try await pool.makeKESKeys()
        await #expect(throws: ExitCode.validationFailure) { try await pool.issue() }
        #expect(try !pool.folder.names().contains("pool.cold.counter"))
        #expect(try !pool.folder.names().contains("pool.node-000.opcert"))

        try await pool.issue("--use-op-cert-counter", "0")
        #expect(try pool.number("pool.node-000.opcert") == 0)
        #expect(try pool.counter() == 1)
    }

    @Test("a counter is never lowered and never negative")
    func counterIsNeverLowered() async throws {
        let pool = try PoolFolder(counter: 5)
        defer { pool.folder.remove() }
        try await pool.makeKESKeys()
        await #expect(throws: ExitCode.validationFailure) { try await pool.issue("--use-op-cert-counter", "4") }
        #expect(try pool.counter() == 5)
        #expect(throws: (any Error).self) {
            _ = try GenerateMainCommand.NodeOperationalCertificate.parse(["--use-op-cert-counter=-1"])
        }
        #expect(throws: ValidationError.self) {
            _ = try OpCertCounter.next(
                file: pool.folder.path("pool.cold.counter"), coldVerificationKey: pool.coldKey, requested: -1)
        }
    }

    @Test("the counter of another pool stops the command")
    func counterOfAnotherPool() throws {
        let pool = try PoolFolder(counter: 5)
        let other = try PoolFolder(counter: 5)
        defer { pool.folder.remove(); other.folder.remove() }
        #expect(throws: ExitCode.validationFailure) {
            _ = try OpCertCounter.next(
                file: other.folder.path("pool.cold.counter"), coldVerificationKey: pool.coldKey, requested: nil)
        }
    }

    @Test("a number the chain does not expect stops the command", arguments: [
        (true, true, 5, true), (true, false, 7, false), (true, false, 4, false), (false, true, 5, false),
    ])
    func chainDecides(interval: Bool, counter: Bool, next: Int, accepted: Bool) throws {
        let pool = try PoolFolder(counter: 5)
        defer { pool.folder.remove() }
        let result = OpCertCheckResult(kesIntervalValid: interval, counterValid: counter, nextChainOpCertCount: next)
        func check() throws {
            try OpCertCounter.requireValid(
                result,
                counter: try OperationalCertificateIssueCounter(counterValue: 5, coldVerificationKey: pool.coldKey),
                file: pool.folder.path("pool.cold.counter"),
                poolName: "pool"
            )
        }
        if accepted {
            try check()
        } else {
            #expect(throws: ExitCode.validationFailure) { try check() }
        }
    }

    @Test("a certificate is not kept when the counter can't be saved")
    func certificateNeedsCounter() throws {
        let pool = try PoolFolder(counter: nil)
        defer { pool.folder.remove() }
        try FileManager.default.createDirectory(
            atPath: pool.folder.path("pool.cold.counter/child").string, withIntermediateDirectories: true)
        #expect(throws: (any Error).self) {
            try OpCertCounter.store(
                certificate: Data("{}".utf8),
                at: pool.folder.path("new.opcert"),
                counter: try OperationalCertificateIssueCounter(counterValue: 6, coldVerificationKey: pool.coldKey),
                at: pool.folder.path("pool.cold.counter")
            )
        }
        #expect(try !pool.folder.names().contains("new.opcert"))
    }

    @Test("keys can be rotated twice in a row")
    func rotateTwice() async throws {
        let pool = try PoolFolder(counter: 0)
        defer { pool.folder.remove() }
        for round in 0..<2 {
            var command = try GenerateMainCommand.KeyRotation.parse([
                "--pool-name", pool.name, "--key-gen-method", "cli", "--tool", "swift-cardano",
            ])
            try await Configs.$override.withValue(pool.config) { try await command.run() }
            #expect(try pool.number("upload_pool/pool.node.opcert") == UInt64(round))
        }
        #expect(try pool.counter() == 2)
        let uploads = try FileManager.default.contentsOfDirectory(atPath: pool.folder.path("upload_pool").string)
        #expect(Set(uploads) == ["pool.kes.skey", "pool.node.opcert"])
    }

    @Test("a rotation without a counter file stops before it makes KES keys")
    func rotationChecksCounterFirst() async throws {
        let pool = try PoolFolder(counter: nil)
        defer { pool.folder.remove() }
        var command = try GenerateMainCommand.KeyRotation.parse([
            "--pool-name", pool.name, "--key-gen-method", "cli", "--tool", "swift-cardano",
        ])
        await #expect(throws: ExitCode.validationFailure) {
            try await Configs.$override.withValue(pool.config) { try await command.run() }
        }
        #expect(try !pool.folder.names().contains("pool.kes.counter"))
    }

    @Test("the uploads of the last rotation stay when a new file is missing")
    func uploadsStayOnFailure() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        for (name, text) in [("old.skey", "old key"), ("old.opcert", "old cert"), ("new.skey", "new key")] {
            try text.write(toFile: folder.path(name).string, atomically: true, encoding: .utf8)
        }
        #expect(throws: (any Error).self) {
            try GenerateMainCommand.KeyRotation.replaceUploads([
                (folder.path("new.skey"), folder.path("old.skey")),
                (folder.path("missing.opcert"), folder.path("old.opcert")),
            ])
        }
        #expect(try folder.text("old.skey") == "old key")
        #expect(try folder.text("old.opcert") == "old cert")
        #expect(try folder.text("new.skey") == "new key")
        #expect(try folder.names().count == 3)
    }
}
