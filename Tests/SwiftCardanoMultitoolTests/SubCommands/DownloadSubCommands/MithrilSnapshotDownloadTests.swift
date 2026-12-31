import Foundation
import SwiftCardanoCore
import SwiftCardanoUtils
import SystemPackage
import Testing
@testable import SwiftCardanoMultitool

@Suite("MithrilSnapshotDownload")
struct MithrilSnapshotDownloadTests {

    static func config(
        network: Network = .preview,
        database: FilePath? = "/data/preview/db",
        mithril: MithrilConfig? = nil
    ) throws -> MultitoolConfig {
        var config = try MultitoolConfig.default(network: network)
        config.cardano?.database = database
        config.mithril = mithril
        return config
    }

    static func resolve(
        _ network: Network = .preview,
        _ config: MultitoolConfig,
        downloadDir: FilePath? = nil,
        environment: [String: String] = [:]
    ) async throws -> MithrilSnapshotDownload {
        try await MithrilSnapshotDownload.resolve(
            network: network, config: config, downloadDir: downloadDir,
            environment: environment, fetchKey: { "fetched:\($0.absoluteString)" }
        )
    }

    @Test("the mithril section reaches the client's configuration")
    func conversionKeepsMithril() throws {
        let config = try Self.config(mithril: MithrilConfig(binary: "/bin/mithril-client", downloadDir: "/data"))
        let converted = config.toSwiftCardanoUtilsConfig()
        #expect(converted.mithril?.binary == "/bin/mithril-client")
        #expect(converted.mithril?.downloadDir == "/data")
    }

    @Test("missing settings come from the network's published ones", arguments: [
        (Network.mainnet, "release-mainnet"),
        (.preprod, "release-preprod"),
        (.preview, "pre-release-preview"),
    ])
    func publishedSettings(network: Network, name: String) async throws {
        let keys = "fetched:https://raw.githubusercontent.com/IntersectMBO/mithril/main/mithril-infra/configuration/\(name)"
        let download = try await Self.resolve(network, Self.config(network: network))
        #expect(download == MithrilSnapshotDownload(
            aggregatorEndpoint: "https://aggregator.\(name).api.mithril.network/aggregator",
            genesisVerificationKey: "\(keys)/genesis.vkey",
            ancillaryVerificationKey: "\(keys)/ancillary.vkey",
            downloadDir: "/data/preview"
        ))
    }

    @Test("the config comes before the environment, and an empty value counts as unset")
    func precedence() async throws {
        let mithril = MithrilConfig(
            aggregatorEndpoint: "https://config", genesisVerificationKey: "aa", ancillaryVerificationKey: ""
        )
        let download = try await Self.resolve(.preview, Self.config(mithril: mithril), environment: [
            "AGGREGATOR_ENDPOINT": "https://env",
            "GENESIS_VERIFICATION_KEY": "bb",
            "ANCILLARY_VERIFICATION_KEY": "cc\n",
        ])
        #expect(download.arguments(for: "abc") == [
            "cardano-db", "download",
            "--aggregator-endpoint", "https://config",
            "--download-dir", "/data/preview",
            "--include-ancillary",
            "--ancillary-verification-key", "cc",
            "--genesis-verification-key", "aa",
            "abc",
        ])
    }

    @Test("the directory: option, then download_dir, then the parent of the node's db")
    func directory() async throws {
        let config = try Self.config(mithril: MithrilConfig(downloadDir: "/snapshots"))
        #expect(try await Self.resolve(.preview, config, downloadDir: "/given").downloadDir == "/given")
        #expect(try await Self.resolve(.preview, config).downloadDir == "/snapshots")
        #expect(try await Self.resolve(.preview, Self.config()).databaseDir == "/data/preview/db")
    }

    @Test("a database the client cannot unpack to needs an explicit directory", arguments: [
        nil, FilePath("/data/chain"),
    ])
    func directoryRequired(database: FilePath?) async throws {
        let config = try Self.config(database: database)
        await #expect(throws: SwiftCardanoMultitoolError.self) { try await Self.resolve(.preview, config) }
    }

    @Test("another network uses none of the configured network's settings or directories")
    func otherNetwork() async throws {
        let config = try Self.config(mithril: MithrilConfig(
            aggregatorEndpoint: "https://config", genesisVerificationKey: "aa",
            ancillaryVerificationKey: "bb", downloadDir: "/snapshots"
        ))
        await #expect(throws: SwiftCardanoMultitoolError.self) { try await Self.resolve(.preprod, config) }
        let download = try await Self.resolve(.preprod, config, downloadDir: "/given")
        #expect(download.aggregatorEndpoint.contains("release-preprod"))
        #expect(download.genesisVerificationKey.contains("release-preprod/genesis.vkey"))
        #expect(download.ancillaryVerificationKey.contains("release-preprod/ancillary.vkey"))
    }

    @Test("a network without published settings must configure them")
    func unpublishedNetwork() async throws {
        let config = try Self.config(network: .custom(42))
        await #expect(throws: SwiftCardanoMultitoolError.self) { try await Self.resolve(.custom(42), config) }
    }

    static func container(_ volumes: [String], name: String? = nil) -> ContainerConfig {
        ContainerConfig(runtime: .docker, imageName: "image", containerName: name, volumes: volumes)
    }

    @Test("the node's database is translated to the path the client sees")
    func containerPaths() async throws {
        let client = Self.container(["/ssd:/snapshots", "/ssd/preview:/data:rw"])
        var config = try Self.config(database: "/ssd/preview/db", mithril: MithrilConfig(container: client))
        #expect(try await Self.resolve(.preview, config).databaseDir == "/data/db")

        // The node in a container, the client in another one, then on this machine.
        config.cardano?.database = "/node/db"
        config.cardano?.container = Self.container(["/ssd/preview/db:/node/db"])
        #expect(try await Self.resolve(.preview, config).databaseDir == "/data/db")
        config.mithril = nil
        #expect(try await Self.resolve(.preview, config).databaseDir == "/ssd/preview/db")

        // A named volume has no path on this machine, but another container can mount it.
        config.cardano?.container = Self.container(["chain:/node"])
        await #expect(throws: SwiftCardanoMultitoolError.self) { try await Self.resolve(.preview, config) }
        config.mithril = MithrilConfig(container: Self.container(["chain:/data"]))
        #expect(try await Self.resolve(.preview, config).databaseDir == "/data/db")
    }

    @Test("a database the client's container does not mount needs an explicit directory")
    func unmountedDatabase() async throws {
        let config = try Self.config(mithril: MithrilConfig(container: Self.container(["/data/previewer:/data"])))
        await #expect(throws: SwiftCardanoMultitoolError.self) { try await Self.resolve(.preview, config) }
    }
}
