import Foundation
import SystemPackage
import SwiftCardanoUtils

/// What `scm install` needs to know about a tool.
struct InstallableTool: Sendable {
    /// The name of the binary and of the subcommand.
    let name: String
    /// The GitHub repository that publishes the releases, as `owner/name`.
    let repository: String
    /// The arguments that make the tool print its version.
    var versionArguments = ["--version"]
    /// Whether the tag of a release is the version of the tool. If not, only the downloaded
    /// binary tells which version it is.
    var isTagVersion = true
    /// The official container image, without a tag.
    var image: String?
    /// Whether ``image`` is that of cardano-node, which bundles the tool.
    var isBundledInNodeImage = false
    /// Whether the tool keeps running, so that an update needs a restart.
    var isService = false
    /// Something the user has to take care of.
    var requirement: String?
    /// The path to the tool in the config file.
    var configuredPath: @Sendable (MultitoolConfig) -> FilePath? = { _ in nil }

    static let cardanoNode = InstallableTool(
        name: "cardano-node", repository: "IntersectMBO/cardano-node",
        image: OfficialImage.cardanoNode.rawValue, isService: true,
        configuredPath: { $0.cardano?.node }
    )
    static let cardanoCLI = InstallableTool(
        name: "cardano-cli", repository: "IntersectMBO/cardano-cli",
        image: OfficialImage.cardanoNode.rawValue, isBundledInNodeImage: true,
        configuredPath: { $0.cardano?.cli }
    )
    static let cardanoSubmitAPI = InstallableTool(
        name: "cardano-submit-api", repository: "IntersectMBO/cardano-node", isTagVersion: false,
        image: OfficialImage.cardanoNode.rawValue, isBundledInNodeImage: true, isService: true
    )
    static let cardanoDbSync = InstallableTool(
        name: "cardano-db-sync", repository: "IntersectMBO/cardano-db-sync",
        image: "ghcr.io/intersectmbo/cardano-db-sync", isService: true,
        requirement: "cardano-db-sync requires a running PostgreSQL instance."
    )
    static let cardanoWallet = InstallableTool(
        name: "cardano-wallet", repository: "cardano-foundation/cardano-wallet",
        versionArguments: ["version"], image: "cardanofoundation/cardano-wallet", isService: true
    )
    static let cardanoHWCLI = InstallableTool(
        name: "cardano-hw-cli", repository: "vacuumlabs/cardano-hw-cli",
        versionArguments: ["version"], configuredPath: { $0.cardano?.hwCli }
    )
    static let cardanoSigner = InstallableTool(
        name: "cardano-signer", repository: "gitmachtl/cardano-signer",
        configuredPath: { $0.cardano?.signer }
    )
    static let kupo = InstallableTool(
        name: "kupo", repository: "CardanoSolutions/kupo",
        image: OfficialImage.kupo.rawValue, isService: true, configuredPath: { $0.kupo?.binary }
    )
    static let ogmios = InstallableTool(
        name: "ogmios", repository: "CardanoSolutions/ogmios",
        image: OfficialImage.ogmios.rawValue, isService: true, configuredPath: { $0.ogmios?.binary }
    )
    static let mithrilClient = InstallableTool(
        name: "mithril-client", repository: "IntersectMBO/mithril", isTagVersion: false,
        image: "ghcr.io/intersectmbo/mithril-client", configuredPath: { $0.mithril?.binary }
    )
}

/// The version of a tool, read from a release tag or from what the tool prints.
struct ToolVersion: Comparable, CustomStringConvertible, Sendable {
    let description: String
    private let numbers: [Int]

    /// Reads the first version in `text`: numbers separated by dots, or a date.
    init?(in text: String) {
        guard let match = text.firstMatch(of: /\d+(?:\.\d+)+|\d{4}-\d{2}-\d{2}/) else { return nil }
        description = String(match.output)
        numbers = description.split { $0 == "." || $0 == "-" }.compactMap { Int($0) }
    }

    /// Whether this is an older release, without regard to fixes: 11.1.2 is older than 11.2.0, but
    /// 11.2.0 is not older than 11.2.4.
    func isOlderRelease(than other: Self) -> Bool {
        numbers.prefix(2).lexicographicallyPrecedes(other.numbers.prefix(2))
    }

    private static func compare(_ lhs: Self, _ rhs: Self, _ areInOrder: (Int, Int) -> Bool) -> Bool? {
        for index in 0..<max(lhs.numbers.count, rhs.numbers.count) {
            // 2.12 and 2.12.0 are the same version.
            let left = index < lhs.numbers.count ? lhs.numbers[index] : 0
            let right = index < rhs.numbers.count ? rhs.numbers[index] : 0
            if left != right { return areInOrder(left, right) }
        }
        return nil
    }
    static func == (lhs: Self, rhs: Self) -> Bool { compare(lhs, rhs) { _, _ in false } ?? true }
    static func < (lhs: Self, rhs: Self) -> Bool { compare(lhs, rhs, <) ?? false }
}
