import Foundation
import SwiftCardanoCore
import SystemPackage
import Testing
@testable import SwiftCardanoMultitool

/// The `scm` program that was built along with the tests, if there is one.
private let scmProgram: URL? = {
    var folder = Bundle.module.bundleURL
    for _ in 0..<5 {
        folder.deleteLastPathComponent()
        let program = folder.appendingPathComponent("scm")
        if FileManager.default.isExecutableFile(atPath: program.path) { return program }
    }
    return nil
}()

@Suite("An interrupted run")
struct InterruptedRunTests {

    @Test("leaves no key files behind and exits with 128 plus the signal", .enabled(if: scmProgram != nil),
          arguments: [SIGINT, SIGTERM])
    func interrupted(signal: Int32) async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }

        let pair = try StakePoolKeyPair.generate()
        try pair.signingKey.save(to: folder.path("pool.cold.skey").string)
        try pair.verificationKey.save(to: folder.path("pool.cold.vkey").string)
        try OperationalCertificateIssueCounter(counterValue: 5, coldVerificationKey: pair.verificationKey)
            .save(to: folder.path("pool.cold.counter").string)

        // Stands in for cardano-cli and never finishes the certificate.
        let started = folder.path("started")
        let cli = try folder.script("cardano-cli", """
        case "$*" in *version*) echo "cardano-cli 99.0.0.0 - test"; exit 0;; esac
        touch "\(started.string)"
        sleep 20
        """)
        let nodeConfig = try #require(Bundle.module.url(forResource: "Fixtures/preview/config", withExtension: "json"))
        try """
        mode = "offline"
        [cardano]
        network = "preview"
        era = "conway"
        cli = "\(cli.string)"
        config = "\(nodeConfig.path)"
        ttl_buffer = 1000
        working_dir = "\(folder.url.path)"
        """.write(toFile: folder.path("scm.toml").string, atomically: true, encoding: .utf8)

        func run(_ arguments: [String]) throws -> Process {
            let process = Process()
            process.executableURL = scmProgram
            process.arguments = arguments
            process.environment = [
                "HOME": folder.url.path, "CFFIXED_USER_HOME": folder.url.path, "PATH": "/usr/bin:/bin",
                "CARDANO_MULTITOOL_CONFIG": folder.path("scm.toml").string,
                // Where this test looks for the key folders.
                "TMPDIR": FileManager.default.temporaryDirectory.path,
            ]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            return process
        }

        // Wait without holding a thread that other tests need.
        func finish(_ process: Process) async throws {
            for _ in 0..<600 where process.isRunning { try await Task.sleep(for: .milliseconds(100)) }
            try #require(!process.isRunning)
        }

        let kes = try run(["generate", "node-kes-keys", "-p", folder.path("pool").string, "-k", "cli", "--tool", "swift-cardano"])
        try await finish(kes)
        #expect(kes.terminationStatus == 0)

        let certificate = try run(["generate", "node-operational-certificate", "-p", folder.path("pool").string, "--tool", "cardano-cli"])
        for _ in 0..<300 where certificate.isRunning && !FileManager.default.fileExists(atPath: started.string) {
            try await Task.sleep(for: .milliseconds(100))
        }
        func keyFolders() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
                .filter { $0.hasPrefix("scm-keys-\(certificate.processIdentifier)-") }
        }
        #expect(try !keyFolders().isEmpty)

        kill(certificate.processIdentifier, signal)
        try await finish(certificate)
        #expect(certificate.terminationReason == .exit)
        #expect(certificate.terminationStatus == 128 + signal)
        #expect(try keyFolders().isEmpty)
        #expect(try !folder.names().contains("pool.node-000.opcert"))
    }
}
