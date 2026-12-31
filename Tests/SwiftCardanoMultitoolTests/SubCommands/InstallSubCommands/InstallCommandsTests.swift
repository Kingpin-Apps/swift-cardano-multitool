import ArgumentParser
import Testing
@testable import SwiftCardanoMultitool

@Suite("InstallMainCommand option parsing")
struct InstallCommandsOptionTests {

    @Test("CardanoNode: parses --install-dir and --method")
    func cardanoNodeOptions() throws {
        let cmd = try InstallMainCommand.CardanoNode.parse([
            "--install-dir", "/opt/bin",
            "--method", "binary"
        ])
        #expect(cmd.options.installDir == "/opt/bin")
        #expect(cmd.options.method == .binary)
    }

    @Test("rejects an unknown --method at parse time")
    func rejectsUnknownMethod() {
        #expect(throws: (any Error).self) {
            _ = try InstallMainCommand.CardanoNode.parse(["--method", "brew"])
        }
    }

    @Test("CardanoCLI parses --image option")
    func cardanoCLIImage() throws {
        let cmd = try InstallMainCommand.CardanoCLI.parse([
            "--image", "ghcr.io/test/cli:latest"
        ])
        #expect(cmd.options.image == "ghcr.io/test/cli:latest")
    }

    @Test("--update is off by default, and has a short form")
    func update() throws {
        let without = try InstallMainCommand.Mithril.parse([])
        #expect(!without.options.update)
        for flag in ["--update", "-u"] {
            let command = try InstallMainCommand.Mithril.parse([flag])
            #expect(command.options.update)
        }
    }

    @Test("--allow-unverified is off by default")
    func allowUnverified() throws {
        #expect(try !InstallMainCommand.Kupo.parse([]).options.allowUnverified)
        #expect(try InstallMainCommand.Kupo.parse(["--allow-unverified"]).options.allowUnverified)
    }

    @Test("every tool has its own subcommand name")
    func commandNames() {
        let names = InstallCommands.subcommands.map { $0.configuration.commandName }
        #expect(names == [
            "cardano-node", "cardano-db-sync", "cardano-cli", "cardano-hw-cli", "cardano-signer",
            "cardano-submit-api", "cardano-wallet", "kupo", "mithril", "ogmios", "completions",
        ])
    }
}
