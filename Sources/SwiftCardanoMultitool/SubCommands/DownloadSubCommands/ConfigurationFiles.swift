import Foundation
import ArgumentParser
import Noora
import SystemPackage
import SwiftCardanoCore
import SwiftCardanoUtils


extension DownloadMainCommand {
    struct ConfigurationFiles: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Download node configuration files from https://book.world.dev.cardano.org",
            discussion: """
            Files are written to ./config only when every download succeeded and the
            genesis files have the hashes that the node configuration names. Otherwise
            the folder stays as it was and the command fails. A file that the network
            does not publish and that no other file refers to is skipped.
            """
        )
        
        @Option(name: .shortAndLong, help: "The network to download configs for.")
        var network: Network? = nil
        
        @Flag(help: "Whether to download for a block producer node or relay node.")
        var blockProducer: Bool = false
        
        @Flag(help: "Whether to download configs for cardano-db-sync.")
        var dbSync = false
        
        @Flag(help: "Whether to download configs for cardano-submit-api.")
        var submitApi = false
        
        /// Wizard to interactively gather missing parameters
        mutating func wizard() async throws {
            network = noora.singleChoicePrompt(
                title: "Cardano Network",
                question: "Select the Cardano network to download configs for:",
                options: Network.allCases.filter({ network in
                    network != .guildnet && network != .sanchonet && network !=
                        .custom(0)
                }),
                description: "Available networks: mainnet, preview, preprod.",
            )
            
            blockProducer = noora.yesOrNoChoicePrompt(
                title: "Node Type",
                question: "Is this for a block producer node?",
                defaultAnswer: false,
                description: "Choose 'no' for a relay node."
            )
            
            dbSync = noora.yesOrNoChoicePrompt(
                title: "Cardano-DB-Sync",
                question: "Do you want to download configs for cardano-db-sync?",
                defaultAnswer: false,
                description: "Choose 'yes' to download the db-sync configs."
            )
            
            submitApi = noora.yesOrNoChoicePrompt(
                title: "Cardano-Submit-API",
                question: "Do you want to download configs for cardano-submit-api?",
                defaultAnswer: false,
                description: "Choose 'yes' to download the submit-api configs."
            )
        }
        
        /// Main execution function
        mutating func run() async throws {
            if network == nil {
                try await self.wizard()
            }
            
            let cwd = FilePath(FileManager.default.currentDirectoryPath)
            
            let downloadDir = cwd.appending("config")
            try FileManager.default.createDirectory(
                atPath: downloadDir.string,
                withIntermediateDirectories: true
            )
            
            print(
                noora.format("Downloading configs to: \(pathComponent(downloadDir.string))"),
                terminator: "\n\n"
            )
            let baseUrl = "https://book.world.dev.cardano.org/environments/\(network!.description)/"
            
            var configFiles: [String] = []
            
            if blockProducer {
                configFiles.append("config-bp.json")
                
                if network == .mainnet {
                    configFiles.append("topology-non-bootstrap-peers.json")
                }
                else {
                    configFiles.append("topology.json")
                }
            } else {
                configFiles.append("config.json")
                configFiles.append("topology.json")
            }
            configFiles.append(contentsOf: [
                "tracer-config.json",
                "byron-genesis.json",
                "shelley-genesis.json",
                "alonzo-genesis.json",
                "conway-genesis.json",
                "peer-snapshot.json",
                "checkpoints.json",
            ])

            if dbSync {
                configFiles.append("db-sync-config.json")
            }

            if submitApi {
                configFiles.append("submit-api-config.json")
            }
            
            print(
                noora.format(
                    "Downloading configurations for network: \(.primary(network!.description)) from \(.link(title: baseUrl, href: baseUrl))"),
                terminator: "\n\n"
            )
            
            let files: [ConfigurationDownload.File]
            do {
                files = try await ConfigurationDownload.fetch(configFiles, from: URL(string: baseUrl)!)
            } catch {
                noora.error(.alert(
                    "The configuration files were not downloaded, and nothing was changed.",
                    takeaways: [
                        "\(displaySafe(error))",
                        "Check your internet connection, and that the files still exist at \(baseUrl)."
                    ]
                ))
                throw ExitCode.failure
            }

            for file in files {
                let destination = downloadDir.appending(file.name)
                try file.data.write(to: URL(fileURLWithPath: destination.string), options: .atomic)
                noora.success(.alert("Downloaded \(.primary(file.name)) to \(pathComponent(destination.string))"))
            }
            for name in configFiles where !files.contains(where: { $0.name == name }) {
                noora.info(.alert("This network does not publish \(.primary(name)). It was skipped."))
            }
        }
    }
}

/// Downloads a set of node configuration files that belong together.
enum ConfigurationDownload {
    struct File: Equatable {
        let name: String
        let data: Data
    }

    /// Files that some networks do not have. Missing is fine unless another file refers to them.
    private static let optional: Set<String> = ["tracer-config.json", "peer-snapshot.json", "checkpoints.json"]

    /// Keys of the node configuration that hold the blake2b-256 hash of a genesis file.
    /// The Byron hash is computed from the content in another way, so it is not checked here.
    private static let genesisHashes = [
        "ShelleyGenesisHash": "shelley-genesis.json",
        "AlonzoGenesisHash": "alonzo-genesis.json",
        "ConwayGenesisHash": "conway-genesis.json",
    ]

    /// Download all of `names`, or throw. Leaves out an optional file that is not there.
    static func fetch(_ names: [String], from base: URL, allowPrivateHosts: Bool = false) async throws -> [File] {
        var files: [File] = []
        var missing: [String] = []
        for name in names {
            let url = base.appendingPathComponent(name)
            do {
                let data = try await RemoteFetch.data(
                    from: url,
                    maxBytes: 50_000_000,
                    timeout: 120,
                    allowPrivateHosts: allowPrivateHosts
                )
                guard (try? JSONSerialization.jsonObject(with: data)) != nil else {
                    throw RemoteFetchError.failed("The answer is not JSON.")
                }
                files.append(File(name: name, data: data))
            } catch RemoteFetchError.status(404) where optional.contains(name) {
                missing.append(name)
            } catch {
                throw SwiftCardanoMultitoolError.downloadFailed(url, displaySafe(error))
            }
        }
        for name in missing {
            // As a whole path or at the end of one, such as "./checkpoints.json".
            let quoted = Data("\(name)\"".utf8)
            if let user = files.first(where: { $0.data.range(of: quoted) != nil }) {
                throw SwiftCardanoMultitoolError.operationError("\(user.name) refers to \(name), which could not be found.")
            }
        }
        try checkGenesisHashes(files)
        return files
    }

    private static func checkGenesisHashes(_ files: [File]) throws {
        for file in files where file.name.hasPrefix("config") {
            guard let config = try? JSONSerialization.jsonObject(with: file.data) as? [String: Any] else {
                throw SwiftCardanoMultitoolError.operationError("\(file.name) is not a JSON object.")
            }
            for (key, name) in genesisHashes {
                guard let expected = nodeConfigEntry(key, in: config),
                      let genesis = files.first(where: { $0.name == name }) else { continue }
                let computed = try HashUtils.anchorDataHash(genesis.data)
                guard computed == expected.lowercased() else {
                    throw SwiftCardanoMultitoolError.operationError(
                        "\(name) has the hash \(computed), but \(file.name) names \(expected.displaySafe())."
                    )
                }
            }
        }
    }
}
