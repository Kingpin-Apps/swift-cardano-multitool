import Foundation
import SwiftCardanoCore
import SwiftCardanoUtils
import SystemPackage
import Testing
@testable import SwiftCardanoMultitool

@Suite("Flat node config for Ogmios")
struct FlatNodeConfigTests {
    private static let enveloped = """
        { "Version": 2, "MinNodeVersion": "11.2.0", "Configuration": {
            "Consensus": { "ConsensusMode": "GenesisMode" },
            "Protocol": {
                "ByronGenesisFile": "byron.json", "ByronGenesisHash": "b0", "ShelleyGenesisFile": "shelley.json",
                "AlonzoGenesisFile": "alonzo.json", "ConwayGenesisFile": "/abs/conway.json",
                "RequiresNetworkMagic": "RequiresMagic" } } }
        """
    private static let flat = #"{ "Protocol": "Cardano", "ByronGenesisFile": "byron.json" }"#

    private struct Stop: Error {}

    private func withNodeConfig(
        _ text: String,
        _ body: (URL, MultitoolConfig) async throws -> Void
    ) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config.json")
        try Data(text.utf8).write(to: file)
        var config = TestConfigs.make()
        config.cardano?.config = FilePath(file.path)
        try await body(file, config)
        // Whatever happened, the configured file is as it was.
        #expect(try String(contentsOf: file, encoding: .utf8) == text)
    }

    @Test("An enveloped config becomes a temporary flat copy")
    func converts() async throws {
        try await withNodeConfig(Self.enveloped) { file, config in
            var copy = ""
            try await withFlatNodeConfig(config, container: nil) { config in
                copy = try #require(config.cardano?.config).string
                #expect(copy != file.path)
                let data = try Data(contentsOf: URL(fileURLWithPath: copy))
                let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: String])
                let directory = file.deletingLastPathComponent().path
                #expect(object == [
                    "Protocol": "Cardano",
                    "ByronGenesisFile": "\(directory)/byron.json",
                    "ByronGenesisHash": "b0",
                    "ShelleyGenesisFile": "\(directory)/shelley.json",
                    "AlonzoGenesisFile": "\(directory)/alonzo.json",
                    "ConwayGenesisFile": "/abs/conway.json",
                    "RequiresNetworkMagic": "RequiresMagic",
                ])
            }
            #expect(!FileManager.default.fileExists(atPath: copy))
        }
    }

    @Test("The copy goes away when the service fails")
    func removesAfterFailure() async throws {
        try await withNodeConfig(Self.enveloped) { _, config in
            var copy = ""
            await #expect(throws: Stop.self) {
                try await withFlatNodeConfig(config, container: nil) { config in
                    copy = config.cardano?.config?.string ?? ""
                    #expect(FileManager.default.fileExists(atPath: copy))
                    throw Stop()
                }
            }
            #expect(!FileManager.default.fileExists(atPath: copy))
        }
    }

    @Test("A flat or unreadable config is passed on as it is", arguments: [flat, "Protocol: Cardano"])
    func passesOn(_ text: String) async throws {
        try await withNodeConfig(text) { file, config in
            try await withFlatNodeConfig(config, container: nil) { config in
                #expect(config.cardano?.config?.string == file.path)
            }
        }
    }

    @Test("A container keeps the configured path")
    func container() async throws {
        try await withNodeConfig(Self.enveloped) { file, config in
            let container = ContainerConfig(imageName: "ogmios")
            try await withFlatNodeConfig(config, container: container) { config in
                #expect(config.cardano?.config?.string == file.path)
            }
        }
    }
}
