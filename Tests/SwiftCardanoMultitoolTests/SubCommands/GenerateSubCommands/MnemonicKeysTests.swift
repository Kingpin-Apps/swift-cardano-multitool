import ArgumentParser
import Foundation
import SwiftCardanoCore
import SwiftCardanoUtils
import SystemPackage
import Testing
@testable import SwiftCardanoMultitool

@Suite("Keys from a mnemonic phrase")
struct MnemonicKeysTests {

    /// The phrase of the CIP-0105 test vectors.
    static let phrase = "test walk nut penalty hip pave soap entry language right filter choice"

    /// Run a generator with the built-in tool on preview.
    private func generate<Command: AsyncParsableCommand>(
        _ type: Command.Type,
        _ arguments: [String],
        config: MultitoolConfig = TestConfigs.make(network: .preview, mode: .offline)
    ) async throws {
        var command = try #require(try type.parse(arguments) as Command?)
        try await Configs.$override.withValue(config) { try await command.run() }
    }

    private func payload(_ file: FilePath) throws -> String {
        try VerificationKeyType.load(from: file.string).payloadHex
    }

    @Test("payment and stake addresses match the published ones, and every secret file is private")
    func paymentAndStake() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try await generate(GenerateMainCommand.PaymentAndStakeAddress.self, [
            "--address-name", folder.path("w").string, "--key-gen-method", "mnemonics",
            "--mnemonics", Self.phrase, "--tool", "swift-cardano",
        ])
        #expect(try folder.text("w.payment.addr") == "addr_test1qz2fxv2umyhttkxyxp8x0dlpdt3k6cwng5pxj3jhsydzer3jcu5d8ps7zex2k2xt3uqxgjqnnj83ws8lhrn648jjxtwq2ytjqp")
        #expect(try folder.text("w.stake.addr") == "stake_test1uqevw2xnsc0pvn9t9r9c7qryfqfeerchgrlm3ea2nefr9hqp8n5xl")
        #expect(try folder.text("w.payment.mnemonics") == Self.phrase)
        for name in ["w.payment.skey", "w.stake.skey", "w.payment.mnemonics", "w.payment.vkey", "w.stake.vkey"] {
            #expect(try folder.mode(name) == 0o400, "\(name)")
        }
    }

    @Test("with cardano-cli the same keys are made and no other program sees the phrase")
    func cardanoCLITool() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let cli = try folder.script("cardano-cli", """
        echo "$@" >> "\(folder.path("calls").string)"
        case "$*" in *version*) echo "cardano-cli 99.0.0.0 - test"; exit 0;; esac
        while [ $# -gt 0 ]; do
          if [ "$1" = "--out-file" ]; then echo made-by-cli > "$2"; fi
          shift
        done
        """)
        let signer = try folder.script("cardano-signer", "echo called > \"\(folder.path("signer-called").string)\"")
        let config = MultitoolConfig(
            cardano: CardanoConfig(
                cli: cli, signer: signer, network: .preview, era: .conway, ttlBuffer: 1000,
                workingDir: FilePath(folder.url.path)
            ),
            mode: .offline,
            tokenMetaServer: TokenMetaServerURLs(),
            adaHandlePolicy: AdaHandlePolicyIds()
        )

        try await generate(GenerateMainCommand.PaymentAndStakeAddress.self, [
            "--address-name", folder.path("cli").string, "--key-gen-method", "mnemonics",
            "--mnemonics", Self.phrase, "--tool", "cardano-cli",
        ], config: config)
        try await generate(GenerateMainCommand.PaymentAndStakeAddress.self, [
            "--address-name", folder.path("native").string, "--key-gen-method", "mnemonics",
            "--mnemonics", Self.phrase, "--tool", "swift-cardano",
        ])

        for part in ["payment.vkey", "payment.skey", "stake.vkey", "stake.skey"] {
            #expect(try folder.text("cli.\(part)") == folder.text("native.\(part)"), "\(part)")
        }
        for name in ["cli.payment.skey", "cli.stake.skey", "cli.payment.mnemonics"] {
            #expect(try folder.mode(name) == 0o400, "\(name)")
        }
        #expect(!FileManager.default.fileExists(atPath: folder.path("signer-called").string))
        #expect(try !folder.text("calls").contains("penalty"))
    }

    @Test("DRep keys match the CIP-0105 test vector")
    func drep() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try await generate(GenerateMainCommand.DRepKeys.self, [
            "--drep-name", folder.path("d").string, "--key-gen-method", "mnemonics",
            "--mnemonics", Self.phrase, "--tool", "swift-cardano",
        ])
        #expect(try payload(folder.path("d.drep.vkey")) == "f74d7ac30513ac1825715fd0196769761fca6e7f69de33d04ef09a0c417a752b")
        #expect(try folder.text("d.drep.skey").contains("a8e57a8e0a68b7ab50c6cd13e8e0811718f506d34fca674e12740fdf73e1a45e612fa30b7e4bbe9883958dcf365de1e6c1607c33172c5d3d7754f3294e450925"))
        #expect(try folder.mode("d.drep.mnemonics") == 0o400)
    }

    // The expected key comes from an independent implementation of the BIP32-Ed25519
    // derivation, which gives the CIP-0105 vectors for the DRep path.
    @Test("policy keys follow CIP-1855", arguments: [
        ("0", "aee73e82b9fb6c25a10aa2829b0ee7d4b7cb7ee16f11d5f14e81d37a9a936608"),
        ("7", "5031c35e0c1d61704cb6a6a4ffca3aa4d3560b0d5630393e8ec8b6562ccf5744"),
    ])
    func policy(index: String, expected: String) async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try await generate(GenerateMainCommand.Policy.self, [
            "--policy-name", folder.path("p").string, "--key-gen-method", "mnemonics",
            "--mnemonics", Self.phrase, "--tool", "swift-cardano", "--sub-account", index,
        ])
        #expect(try payload(folder.path("p.policy.vkey")) == expected)
        #expect(try folder.mode("p.policy.mnemonics") == 0o400)
    }

    @Test("an empty phrase is an error in every generator", arguments: ["", "  \n"])
    func emptyPhrase(value: String) {
        let commands: [any AsyncParsableCommand.Type] = [
            GenerateMainCommand.PaymentAndStakeAddress.self, GenerateMainCommand.PaymentAddressOnly.self,
            GenerateMainCommand.DRepKeys.self, GenerateMainCommand.Policy.self,
            GenerateMainCommand.DerivedKey.self, GenerateMainCommand.VoteKey.self,
            GenerateMainCommand.CalidusKey.self, GenerateMainCommand.ByronKey.self,
        ]
        for command in commands {
            #expect(throws: (any Error).self, "\(command)") { _ = try command.parse(["--mnemonics", value]) }
        }
        #expect(throws: ValidationError.self) {
            _ = try MnemonicUtils.phrase(supplied: value, language: .english, wordCount: .twelve)
        }
    }

    @Test("a new phrase is saved in a private file, and extra spaces in a supplied one don't matter")
    func newPhraseIsSaved() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try await generate(GenerateMainCommand.VoteKey.self, ["--name", folder.path("a").string])
        let phrase = try folder.text("a.vote.mnemonics")
        #expect(phrase.split(separator: " ").count == 24)
        #expect(try folder.mode("a.vote.mnemonics") == 0o400)

        try await generate(GenerateMainCommand.VoteKey.self, [
            "--name", folder.path("b").string,
            "--mnemonics", " " + phrase.replacingOccurrences(of: " ", with: "  ") + "\n",
        ])
        #expect(try folder.text("a.vote.vkey") == folder.text("b.vote.vkey"))
        #expect(!FileManager.default.fileExists(atPath: folder.path("b.vote.mnemonics").string))
    }

    @Test("an existing mnemonics file stops the command before any key is written")
    func existingMnemonicsFile() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try "old".write(toFile: folder.path("a.calidus.mnemonics").string, atomically: true, encoding: .utf8)
        await #expect(throws: (any Error).self) {
            try await generate(GenerateMainCommand.CalidusKey.self, ["--name", folder.path("a").string])
        }
        #expect(try folder.names() == ["a.calidus.mnemonics"])
    }
}

private extension VerificationKeyType {
    var payloadHex: String {
        switch self {
            case .verificationKey(let key): return key.payload.toHex
            case .extendedVerificationKey(let key): return key.payload.toHex
        }
    }
}
