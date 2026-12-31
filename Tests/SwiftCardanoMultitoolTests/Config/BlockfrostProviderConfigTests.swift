import Testing
import Foundation
@testable import SwiftCardanoMultitool

@Suite("Blockfrost-compatible provider settings")
struct BlockfrostProviderConfigTests {
    private func config(_ extra: String) throws -> MultitoolConfig {
        let json = """
        {
          \(extra)
          "mode": "lite",
          "token_meta_server": { "mainnet": "https://tokens.cardano.org/metadata/" },
          "ada_handle_policy": { "mainnet": "f0ff48bbb7bbe9d59a40f1ce90e9e9d0ff5002ec48f232b49ca0fb9a" }
        }
        """
        return try JSONDecoder().decode(MultitoolConfig.self, from: Data(json.utf8))
    }

    @Test("decodes and re-encodes blockfrost_provider and blockfrost_base_url")
    func roundTrip() throws {
        let cfg = try config("""
          "blockfrost_project_id": "dmtr_abc",
          "blockfrost_provider": "demeter",
          "blockfrost_base_url": "http://localhost:3000",
        """)
        #expect(cfg.blockfrostProvider == "demeter")
        #expect(cfg.blockfrostBaseUrl == "http://localhost:3000")
        let again = try JSONDecoder().decode(MultitoolConfig.self, from: try JSONEncoder().encode(cfg))
        #expect(again.blockfrostProvider == "demeter")
        #expect(again.blockfrostBaseUrl == "http://localhost:3000")
    }

    @Test("empty strings count as unset")
    func emptyIsUnset() throws {
        let cfg = try config(#""blockfrost_provider": "", "blockfrost_base_url": "","#)
        #expect(cfg.blockfrostProvider == nil)
        #expect(cfg.blockfrostBaseUrl == nil)
    }

    @Test("provider names parse, with aliases")
    func providerNames() throws {
        #expect(try BlockfrostCompatibleProviderName(nil) == .blockfrost)
        #expect(try BlockfrostCompatibleProviderName("Demeter") == .demeter)
        #expect(try BlockfrostCompatibleProviderName("iagon") == .iagonInsight)
        #expect(try BlockfrostCompatibleProviderName("iagon-insight") == .iagonInsight)
        #expect(try BlockfrostCompatibleProviderName("NEXUS") == .nexus)
        #expect(throws: MultitoolConfigError.self) { try BlockfrostCompatibleProviderName("maestro") }
    }
}

import Configuration

@Suite("Blockfrost-compatible provider environment variables")
struct BlockfrostProviderEnvironmentTests {
    @Test("BLOCKFROST_PROVIDER and BLOCKFROST_BASE_URL are read from the environment")
    func environment() throws {
        let reader = ConfigReader(providers: [
            EnvironmentVariablesProvider(environmentVariables: [
                "BLOCKFROST_PROJECT_ID": "iagi_abc",
                "BLOCKFROST_PROVIDER": "iagon_insight",
                "BLOCKFROST_BASE_URL": "http://localhost:3000",
            ])
        ])
        let cfg = try MultitoolConfig(config: reader)
        #expect(cfg.blockfrostProjectId == "iagi_abc")
        #expect(cfg.blockfrostProvider == "iagon_insight")
        #expect(cfg.blockfrostBaseUrl == "http://localhost:3000")
    }
}
