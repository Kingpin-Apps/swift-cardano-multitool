import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SystemPackage
import SwiftCardanoCore
import SwiftCardanoUtils

/// What `mithril-client cardano-db download` needs to download and verify a snapshot.
///
/// Each value comes from the `mithril` config section, then from the variable the client itself
/// reads, then from the network's published Mithril settings:
/// https://mithril.network/doc/manual/getting-started/network-configurations
struct MithrilSnapshotDownload: Equatable {
    var aggregatorEndpoint: String
    var genesisVerificationKey: String
    var ancillaryVerificationKey: String
    /// The directory the client creates its `db` directory in. It is a path inside the container
    /// when the client runs in one.
    var downloadDir: FilePath

    /// The directory the snapshot ends up in: the database directory for the node.
    var databaseDir: FilePath { downloadDir.appending("db") }

    /// The arguments that download the snapshot with the given hash.
    func arguments(for hash: String) -> [String] {
        [
            "cardano-db", "download",
            "--aggregator-endpoint", aggregatorEndpoint,
            "--download-dir", downloadDir.string,
            "--include-ancillary",
            "--ancillary-verification-key", ancillaryVerificationKey,
            "--genesis-verification-key", genesisVerificationKey,
            hash,
        ]
    }

    /// The arguments that show the latest snapshot. Fails if there is none, or no connection.
    var showLatestArguments: [String] {
        ["cardano-db", "snapshot", "show", "--json", "--aggregator-endpoint", aggregatorEndpoint, "latest"]
    }

    /// Fills in the values for `network`.
    ///
    /// - Parameters:
    ///   - downloadDir: The directory given on the command line, which comes before the config.
    ///   - fetchKey: Downloads a published verification key.
    static func resolve(
        network: Network,
        config: MultitoolConfig,
        downloadDir: FilePath? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fetchKey: (URL) async throws -> String = fetchVerificationKey
    ) async throws -> MithrilSnapshotDownload {
        // The endpoint, keys and directories of the config belong to the network of the config.
        let isConfiguredNetwork = config.cardano.map { $0.network == network } ?? true
        let mithril = isConfiguredNetwork ? config.mithril : nil
        let published = PublishedSettings(network: network)

        func value(_ configured: String?, _ variable: String) -> String? {
            [configured, environment[variable]]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
        }

        func key(_ configured: String?, _ field: String, _ variable: String, _ url: URL?) async throws -> String {
            if let key = value(configured, variable) { return key }
            guard let url else { throw missing(field, variable, network) }
            return try await fetchKey(url)
        }

        // Settle the directory first: it is the only value that needs no network access.
        let directory = try downloadDir
            ?? configuredDownloadDir(config, isConfiguredNetwork: isConfiguredNetwork)

        guard let aggregator = value(mithril?.aggregatorEndpoint, "AGGREGATOR_ENDPOINT")
            ?? published?.aggregatorEndpoint
        else {
            throw missing("aggregator_endpoint", "AGGREGATOR_ENDPOINT", network)
        }

        return MithrilSnapshotDownload(
            aggregatorEndpoint: aggregator,
            genesisVerificationKey: try await key(
                mithril?.genesisVerificationKey, "genesis_verification_key",
                "GENESIS_VERIFICATION_KEY", published?.keyURL("genesis")
            ),
            ancillaryVerificationKey: try await key(
                mithril?.ancillaryVerificationKey, "ancillary_verification_key",
                "ANCILLARY_VERIFICATION_KEY", published?.keyURL("ancillary")
            ),
            downloadDir: directory
        )
    }

    /// `mithril.download_dir`, or else the directory that puts the snapshot at `cardano.database`.
    private static func configuredDownloadDir(
        _ config: MultitoolConfig, isConfiguredNetwork: Bool
    ) throws -> FilePath {
        guard isConfiguredNetwork else {
            throw SwiftCardanoMultitoolError.invalidConfiguration(
                "the configured directories are for another network. Pass --download-dir"
            )
        }
        if let directory = config.mithril?.downloadDir, !directory.isEmpty {
            return directory
        }
        // The client always unpacks into a directory named `db`.
        if let database = clientDatabasePath(config), database.lastComponent?.string == "db" {
            let parent = database.removingLastComponent()
            return parent.isEmpty ? "." : parent
        }
        throw SwiftCardanoMultitoolError.invalidConfiguration(
            "no directory to download to. Set download_dir in the mithril section, or pass "
                + "--download-dir. The snapshot is unpacked into a db directory inside it"
        )
    }

    /// `cardano.database` as the client sees it, or `nil` if the client cannot reach it. The node
    /// and the client can each run in a container of their own.
    private static func clientDatabasePath(_ config: MultitoolConfig) -> FilePath? {
        guard let database = config.cardano?.database else { return nil }
        let node = config.cardano?.container
        let client = config.mithril?.container
        if let name = client?.containerName, name == node?.containerName { return database }

        var path = database.string
        if let node {
            guard let mapped = map(path, node.volumes, toContainer: false) else { return nil }
            path = mapped
        }
        if let client {
            guard let mapped = map(path, client.volumes, toContainer: true) else { return nil }
            path = mapped
        } else if node != nil, !path.hasPrefix("/") {
            // A named volume, which has no path on this machine.
            return nil
        }
        return FilePath(path)
    }

    /// Translates a path between this machine and a container, using the container's
    /// `"source:destination[:options]"` volumes.
    static func map(_ path: String, _ volumes: [String]?, toContainer: Bool) -> String? {
        var match: (from: String, to: String)?
        for volume in volumes ?? [] {
            let parts = volume.split(separator: ":").map(String.init)
            guard parts.count >= 2 else { continue }
            let from = toContainer ? parts[0] : parts[1]
            let to = toContainer ? parts[1] : parts[0]
            let isInside = path == from || path.hasPrefix(from.hasSuffix("/") ? from : from + "/")
            // The deepest mount is the one that counts.
            if isInside, from.count > (match?.from.count ?? 0) { match = (from, to) }
        }
        guard let match else { return nil }
        let rest = path.dropFirst(match.from.count).drop { $0 == "/" }
        return FilePath(match.to).pushing(FilePath(String(rest))).string
    }

    private static func missing(_ field: String, _ variable: String, _ network: Network) -> SwiftCardanoMultitoolError {
        .invalidConfiguration(
            "Mithril publishes no settings for \(network.description). Set \(field) in the "
                + "mithril section, or \(variable)"
        )
    }

    /// Downloads a verification key from Mithril's repository.
    static func fetchVerificationKey(from url: URL) async throws -> String {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(from: url)
        } catch {
            throw SwiftCardanoMultitoolError.downloadFailed(url, error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            throw SwiftCardanoMultitoolError.downloadFailed(url, "HTTP status \(status)")
        }
        let key = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.utf8.count < 4096, key.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            throw SwiftCardanoMultitoolError.downloadFailed(url, "the answer is not a verification key")
        }
        return key
    }

    /// The settings Mithril publishes for the public Cardano networks.
    struct PublishedSettings {
        let name: String

        init?(network: Network) {
            switch network {
                case .mainnet: name = "release-mainnet"
                case .preprod: name = "release-preprod"
                case .preview: name = "pre-release-preview"
                default: return nil
            }
        }

        var aggregatorEndpoint: String {
            "https://aggregator.\(name).api.mithril.network/aggregator"
        }

        func keyURL(_ key: String) -> URL {
            URL(string: "https://raw.githubusercontent.com/IntersectMBO/mithril/main/mithril-infra/configuration/\(name)/\(key).vkey")!
        }
    }
}
