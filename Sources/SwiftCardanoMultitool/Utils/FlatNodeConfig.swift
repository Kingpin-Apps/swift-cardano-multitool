import Foundation
import SwiftCardanoUtils
import SystemPackage

/// Runs `body` with a config whose node config Ogmios can read.
///
/// Ogmios reads only the flat layout of a node config. When the configured file has the enveloped one
/// (`Version` 2 and later, shipped since cardano-node 11.2), `body` gets the path of a temporary flat
/// copy, which goes away when `body` returns. The configured file is never changed. Kupo needs none
/// of this: `scm` connects it through Ogmios.
///
/// - Parameter container: The container the service runs in. It has files of its own, so a copy on
///   the host is of no use to it, and the config stays as it is.
func withFlatNodeConfig(
    _ config: MultitoolConfig,
    container: ContainerConfig?,
    _ body: (MultitoolConfig) async throws -> Void
) async throws {
    guard
        container == nil,
        let path = config.cardano?.config,
        let data = FileManager.default.contents(atPath: path.string),
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let flat = flatNodeConfig(object, directory: path.removingLastComponent())
    else { return try await body(config) }

    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("scm-node-config-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let copy = directory.appendingPathComponent("config.json")
    try JSONSerialization.data(withJSONObject: flat, options: [.prettyPrinted, .sortedKeys]).write(to: copy)

    var flatConfig = config
    flatConfig.cardano?.config = FilePath(copy.path)
    try await body(flatConfig)
}

/// The protocol settings of an enveloped node config in the flat layout, or `nil` when `object` is
/// not enveloped.
///
/// - Parameter directory: The folder of the node config. The files it names are relative to it, and
///   become absolute, so that the result can be stored anywhere.
func flatNodeConfig(_ object: [String: Any], directory: FilePath) -> [String: Any]? {
    guard let configuration = object["Configuration"] as? [String: Any] else { return nil }

    var flat = (configuration["Protocol"] ?? configuration["ProtocolConfig"]) as? [String: Any] ?? [:]
    for era in GenesisEra.allCases {
        flat[era.nodeConfigKey] = genesisFileEntry(era: era, inNodeConfig: object)
    }
    for (key, value) in flat where key.hasSuffix("File") {
        guard let file = value as? String else { continue }
        flat[key] = directory.pushing(FilePath(file)).string
    }
    flat["Protocol"] = "Cardano"
    return flat
}
