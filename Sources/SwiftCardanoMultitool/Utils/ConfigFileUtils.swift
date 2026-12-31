import Foundation
import ArgumentParser
import Noora
import SystemPackage
import SwiftCardanoUtils
import Yams

/// A configuration that `config show` / `config set` can operate on.
enum ConfigTarget: String, ExpressibleByArgument, CaseIterable, AlignedChoiceDescribable, Sendable {
    case config
    case node
    case genesis
    case topology

    var name: String {
        switch self {
            case .config: return "Configuration"
            case .node: return "Node Config"
            case .genesis: return "Genesis"
            case .topology: return "Topology"
        }
    }

    var details: String {
        switch self {
            case .config: return "The scm multitool configuration itself."
            case .node: return "The Cardano node configuration (config.json)."
            case .genesis: return "A genesis file (byron, shelley, alonzo, conway)."
            case .topology: return "The Cardano node topology file."
        }
    }

    /// Targets whose path can be set. Genesis is derived from the node config and
    /// therefore not independently settable.
    static var settableCases: [ConfigTarget] { [.config, .node, .topology] }
}

/// A Cardano genesis era, used to locate the matching genesis file in the node
/// configuration.
enum GenesisEra: String, ExpressibleByArgument, CaseIterable, CustomStringConvertible, Sendable {
    case byron
    case shelley
    case alonzo
    case conway

    var description: String { rawValue }

    /// The key used inside the node `config.json` that points at this era's
    /// genesis file (e.g. `ShelleyGenesisFile`).
    var nodeConfigKey: String {
        switch self {
            case .byron: return "ByronGenesisFile"
            case .shelley: return "ShelleyGenesisFile"
            case .alonzo: return "AlonzoGenesisFile"
            case .conway: return "ConwayGenesisFile"
        }
    }
}

/// Read a JSON file and pretty-print it, tolerating unknown or missing fields.
///
/// This intentionally avoids decoding into strict model types: the Cardano node
/// config and genesis formats change over time (fields are added and removed
/// between node releases), so a structural pretty-print keeps working where a
/// strict decode would throw.
func printJSONFile(at path: FilePath, label: TerminalText) throws {
    guard FileManager.default.fileExists(atPath: path.string) else {
        noora.error(
            .alert(
                "\(label) file not found.",
                takeaways: ["Expected a file at: \(.primary(path.string))"]
            )
        )
        throw ExitCode.failure
    }

    let data = try Data(contentsOf: URL(fileURLWithPath: path.string))

    spacedPrint("\n\(label) \(.muted("(\(path.string))"))")

    guard let object = try? JSONSerialization.jsonObject(
        with: data,
        options: [.fragmentsAllowed]
    ) else {
        // Not valid JSON — show the raw contents rather than failing outright.
        noora.warning(
            .alert(
                "Could not parse the file as JSON.",
                takeaway: "Showing the raw file contents instead."
            )
        )
        print(String(data: data, encoding: .utf8) ?? "<non-text data>")
        return
    }

    let pretty = try JSONSerialization.data(
        withJSONObject: object,
        options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    )
    print(String(data: pretty, encoding: .utf8) ?? "")
    print("\n")
}

/// Pretty-print the whole multitool configuration as JSON.
func printMultitoolConfig(_ config: MultitoolConfig) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try noora.json(config, encoder: encoder)
    print("\n\n")
}

/// Resolve the node `config.json` path from the active config's `[cardano]` section.
func resolveNodeConfigPath(config: MultitoolConfig) throws -> FilePath {
    if let path = config.cardano?.config { return path }

    noora.error(
        .alert(
            "No node config path is set.",
            takeaways: [
                "Store one with \(.command("scm config set node --path <path>")).",
            ]
        )
    )
    throw ExitCode.failure
}

/// Resolve the topology file path from the active config's `[cardano]` section.
func resolveTopologyPath(config: MultitoolConfig) throws -> FilePath {
    if let path = config.cardano?.topology { return path }

    noora.error(
        .alert(
            "No topology path is set.",
            takeaways: [
                "Store one with \(.command("scm config set topology --path <path>")).",
            ]
        )
    )
    throw ExitCode.failure
}

/// Resolve a genesis file path for `era` by reading the era's `*GenesisFile`
/// entry out of the node config and resolving it relative to the node config's
/// own directory.
func resolveGenesisPath(era: GenesisEra, config: MultitoolConfig) throws -> FilePath {
    let nodeConfigPath = try resolveNodeConfigPath(config: config)

    guard FileManager.default.fileExists(atPath: nodeConfigPath.string) else {
        noora.error(
            .alert(
                "Node config file not found, so the genesis path can't be resolved.",
                takeaways: [
                    "Expected the node config at: \(.primary(nodeConfigPath.string))",
                ]
            )
        )
        throw ExitCode.failure
    }

    let data = try Data(contentsOf: URL(fileURLWithPath: nodeConfigPath.string))
    guard
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let relative = genesisFileEntry(era: era, inNodeConfig: object)
    else {
        noora.error(
            .alert(
                "Could not find \(.primary(era.nodeConfigKey)) in the node config.",
                takeaways: [
                    "Make sure the node config references the \(.primary(era.rawValue)) genesis file.",
                ]
            )
        )
        throw ExitCode.failure
    }

    // Genesis files are usually referenced relative to the node config's folder.
    let baseDir = nodeConfigPath.removingLastComponent()
    return baseDir.pushing(FilePath(relative))
}

/// The era's `*GenesisFile` entry in a decoded node config.
func genesisFileEntry(era: GenesisEra, inNodeConfig object: [String: Any]) -> String? {
    nodeConfigEntry(era.nodeConfigKey, in: object)
}

/// A protocol entry, such as the name or the hash of a genesis file, in a decoded node config.
///
/// Reads the flat layout, and the enveloped one (`Version` 2 and later, shipped
/// since cardano-node 11.2) that keeps the entry under `Configuration.Protocol`.
func nodeConfigEntry(_ key: String, in object: [String: Any]) -> String? {
    guard let configuration = object["Configuration"] as? [String: Any] else {
        return object[key] as? String
    }
    // Early enveloped files spelled the section `ProtocolConfig`.
    let sections = ["Protocol", "ProtocolConfig"].compactMap { configuration[$0] as? [String: Any] }
    return (sections + [configuration, object]).lazy
        .compactMap { $0[key] as? String }
        .first
}

/// A path in the `[cardano]` section that `scm config set` can change. The raw value is its key.
enum CardanoConfigPath: String {
    case config
    case topology
}

/// Store `path` under `key` in the `[cardano]` section of the active config file.
///
/// Only that entry changes. The file is edited as it stands on disk, so values that come from
/// the environment (API keys among them) are never written to it, and entries scm does not know
/// are kept.
func setActiveCardanoPath(_ key: CardanoConfigPath, to path: FilePath) async throws {
    guard let configPath = Environment.getFilePath(.config) else {
        noora.error(
            .alert(
                "Unable to find the active config path to save to.",
                takeaways: [
                    "Set the \(.primary(Environment.config.rawValue)) environment variable.",
                ]
            )
        )
        throw ExitCode.failure
    }

    try FileUtils.checkFileExists(configPath)
    let text = try String(contentsOfFile: configPath.string, encoding: .utf8)
    let edited: String?
    switch configPath.extension?.lowercased() {
        case "toml": edited = settingCardanoValue(inTOML: text, key: key.rawValue, value: path.string)
        case "yaml", "yml": edited = try settingCardanoValue(inYAML: text, key: key.rawValue, value: path.string)
        default: edited = try settingCardanoValue(inJSON: text, key: key.rawValue, value: path.string)
    }

    guard let edited else {
        noora.error(
            .alert(
                "The active config has no [cardano] section to update.",
                takeaways: [
                    "Add a [cardano] section, or run \(.command("scm config init")).",
                ]
            )
        )
        throw ExitCode.failure
    }

    try FileUtils.writeConfigFile(configPath, data: Data(edited.utf8))
}

/// `text` with `value` under `key` in its `cardano` object, or `nil` when it has none.
func settingCardanoValue(inJSON text: String, key: String, value: String) throws -> String? {
    guard var root = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
          var cardano = root["cardano"] as? [String: Any] else { return nil }
    cardano[key] = value
    root["cardano"] = cardano
    let data = try JSONSerialization.data(
        withJSONObject: root,
        options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    )
    return String(decoding: data, as: UTF8.self) + "\n"
}

/// `text` with `value` under `key` in its `cardano` mapping, or `nil` when it has none.
func settingCardanoValue(inYAML text: String, key: String, value: String) throws -> String? {
    guard var root = try Yams.compose(yaml: text), root.mapping != nil,
          var cardano = root["cardano"], cardano.mapping != nil else { return nil }
    cardano[Node(key)] = Node(value, Tag(.str), .doubleQuoted)
    root["cardano"] = cardano
    return try Yams.serialize(node: root, allowUnicode: true)
}

/// `text` with `value` under `key` in its `[cardano]` table, or `nil` when it has none.
///
/// The line is changed in place, so comments and the order of the file stay as they are.
func settingCardanoValue(inTOML text: String, key: String, value: String) -> String? {
    var lines = text.components(separatedBy: "\n")
    func table(_ line: String) -> String? {
        let code = line.prefix { $0 != "#" }.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.hasPrefix("["), code.hasSuffix("]") else { return nil }
        return code.filter { !$0.isWhitespace }
    }
    guard let header = lines.firstIndex(where: { table($0) == "[cardano]" }) else { return nil }
    let end = lines[(header + 1)...].firstIndex { table($0) != nil } ?? lines.endIndex
    let escaped = value
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
    let entry = "\(key) = \"\(escaped)\""
    let existing = lines[(header + 1)..<end].firstIndex { line in
        guard let equals = line.firstIndex(of: "=") else { return false }
        let name = line[..<equals].trimmingCharacters(in: .whitespaces)
        return name == key || name == "\"\(key)\""
    }
    if let existing {
        lines[existing] = entry
    } else {
        lines.insert(entry, at: header + 1)
    }
    return lines.joined(separator: "\n")
}

/// Warn (without failing) when a path being stored does not yet exist on disk.
func warnIfPathMissing(_ path: FilePath, label: String) {
    guard !FileManager.default.fileExists(atPath: path.string) else { return }
    noora.warning(
        .alert(
            "\(label) does not exist yet at \(.primary(path.string)).",
            takeaway: "The path was still saved; create the file before using it."
        )
    )
}
