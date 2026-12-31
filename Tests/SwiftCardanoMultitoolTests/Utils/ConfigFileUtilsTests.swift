import Foundation
import Testing
import SwiftCardanoCore
import SwiftCardanoUtils
import SystemPackage
@testable import SwiftCardanoMultitool

@Suite("Genesis paths from a node config")
struct ConfigFileUtilsTests {
    private static let entries = """
        "ByronGenesisFile": "byron.json", "ShelleyGenesisFile": "shelley.json",
        "AlonzoGenesisFile": "alonzo.json", "ConwayGenesisFile": "/abs/conway.json"
        """

    private static let layouts = [
        // Flat: every key at the top level.
        #"{ "Protocol": "Cardano", \#(entries) }"#,
        // Enveloped: `Version` 2 and later, shipped since cardano-node 11.2.
        #"{ "Version": 2, "MinNodeVersion": "11.2.0", "Configuration": { "Protocol": { \#(entries) } } }"#,
        // Enveloped, with the older section name.
        #"{ "Version": 2, "Configuration": { "ProtocolConfig": { \#(entries) } } }"#,
        // The section wins over the same key beside it.
        #"{ "Version": 2, "ShelleyGenesisFile": "wrong.json", "Configuration": { "ShelleyGenesisFile": "wrong.json", "Protocol": { \#(entries) } } }"#,
    ]

    private func withNodeConfig(_ json: String, _ body: (FilePath, MultitoolConfig) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config.json")
        try Data(json.utf8).write(to: file)

        var config = TestConfigs.make()
        config.cardano?.config = FilePath(file.path)
        try body(FilePath(directory.path), config)
    }

    @Test("Every era's genesis file resolves in both layouts", arguments: layouts)
    func resolves(_ json: String) throws {
        try withNodeConfig(json) { directory, config in
            let byron = try resolveGenesisPath(era: .byron, config: config)
            #expect(byron == directory.appending("byron.json"))
            let shelley = try resolveGenesisPath(era: .shelley, config: config)
            #expect(shelley == directory.appending("shelley.json"))
            let alonzo = try resolveGenesisPath(era: .alonzo, config: config)
            #expect(alonzo == directory.appending("alonzo.json"))
            // An absolute entry is used as it is.
            let conway = try resolveGenesisPath(era: .conway, config: config)
            #expect(conway == "/abs/conway.json")
        }
    }

    @Test("A config without the entry fails", arguments: [
        #"{ "Protocol": "Cardano" }"#,
        #"{ "Version": 2, "Configuration": { "Protocol": {} } }"#,
    ])
    func missingEntry(_ json: String) throws {
        try withNodeConfig(json) { _, config in
            #expect(throws: (any Error).self) { try resolveGenesisPath(era: .shelley, config: config) }
        }
    }
}
