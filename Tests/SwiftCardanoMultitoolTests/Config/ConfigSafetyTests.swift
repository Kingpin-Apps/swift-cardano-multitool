import Configuration
import Foundation
import SwiftCardanoUtils
import SystemPackage
import Testing
@testable import SwiftCardanoMultitool

@Suite("Config files")
struct ConfigSafetyTests {

    private func config(_ values: [AbsoluteConfigKey: ConfigValue]) throws -> MultitoolConfig {
        try MultitoolConfig(config: ConfigReader(provider: InMemoryProvider(name: "test", values: values)))
    }

    @Test("an unknown network is an error, not mainnet")
    func unknownNetwork() throws {
        #expect(throws: SwiftCardanoMultitoolError.self) { _ = try config(["cardano.network": "prepod"]) }
        #expect(try config(["cardano.network": "PreProd"]).cardano?.network == .preprod)
        #expect(try config(["cardano.network": "42"]).cardano?.network == .custom(42))
    }

    @Test("an unknown mode is an error, not auto")
    func unknownMode() throws {
        #expect(throws: SwiftCardanoMultitoolError.self) { _ = try config(["mode": "ofline"]) }
        #expect(try config(["mode": ""]).mode == .auto)
    }

    @Test("a broken container section is an error, not a missing section")
    func brokenContainer() {
        #expect(throws: (any Error).self) {
            _ = try config(["cardano.network": "preview", "cardano.container.image_name": "node"])
        }
    }

    @Test("the mithril section reaches the tools")
    func mithrilIsPassedOn() throws {
        let config = try config(["mithril.aggregator_endpoint": "https://aggregator.example.com"])
        #expect(config.toSwiftCardanoUtilsConfig().mithril?.aggregatorEndpoint == "https://aggregator.example.com")
    }

    @Test("a config without a cardano section is left alone")
    func setNeedsSection() throws {
        #expect(try settingCardanoValue(inJSON: "{}", key: "config", value: "x") == nil)
        #expect(try settingCardanoValue(inYAML: "mode: auto\n", key: "config", value: "x") == nil)
        #expect(settingCardanoValue(inTOML: "[ogmios]\nport = 1\n", key: "config", value: "x") == nil)
    }
}

/// These set variables, so they share the serialized suite that does.
extension EnvironmentTests {

    @Test("a new config does not hold the API key of the environment")
    func defaultHasNoKeys() throws {
        let name = Environment.blockfrostProjectId
        let previous = Environment.get(name)
        Environment.set(name, value: "key-from-environment")
        defer { Environment.set(name, value: previous) }
        let config = try MultitoolConfig.default(network: .preview)
        for data in [try config.encodeAsJson(), try config.encodeAsToml(), try config.encodeAsYaml()] {
            #expect(!String(decoding: data, as: UTF8.self).contains("key-from-environment"))
        }
    }

    @Test("setting a path changes nothing else in the file", arguments: ["json", "toml", "yaml"])
    func setKeepsTheRest(format: String) async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let text: String
        switch format {
            case "json":
                text = #"{"my_note": "keep", "mode": "offline", "cardano": {"network": "preview", "extra": 7}}"#
            case "toml":
                text = "# a comment\nmy_note = \"keep\"\nmode = \"offline\"\n\n[cardano] # node\nnetwork = \"preview\"\nextra = 7\nconfig = \"/old\"\n\n[ogmios]\nport = 1337\n"
            default:
                text = "my_note: keep\nmode: offline\ncardano:\n  network: preview\n  extra: 7\n"
        }
        let file = folder.path("scm.\(format)")
        try text.write(toFile: file.string, atomically: true, encoding: .utf8)

        let previous = (Environment.get(.config), Environment.get(.blockfrostProjectId))
        Environment.set(.config, value: file.string)
        Environment.set(.blockfrostProjectId, value: "key-from-environment")
        defer {
            Environment.set(.config, value: previous.0)
            Environment.set(.blockfrostProjectId, value: previous.1)
        }
        try await setActiveCardanoPath(.config, to: "/new folder/config.json")
        try await setActiveCardanoPath(.topology, to: "/new folder/\"t\".json")

        let edited = try folder.text("scm.\(format)")
        #expect(!edited.contains("key-from-environment"))
        #expect(edited.contains("my_note"))
        #expect(edited.contains("extra"))
        #expect(!edited.contains("token_meta_server"))
        if format == "toml" { #expect(edited.contains("# a comment")) }

        let loaded = try await MultitoolConfig.load(from: file, includingEnvironment: false)
        #expect(loaded.cardano?.config == "/new folder/config.json")
        #expect(loaded.cardano?.topology == "/new folder/\"t\".json")
        #expect(loaded.cardano?.network == .preview)
        #expect(loaded.mode == .offline)
        #expect(loaded.blockfrostProjectId == nil)
    }
}
