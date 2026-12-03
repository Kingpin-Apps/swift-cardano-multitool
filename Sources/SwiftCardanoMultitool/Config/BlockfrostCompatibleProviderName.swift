import Foundation

/// The values `blockfrost_provider` accepts.
enum BlockfrostCompatibleProviderName: String, CaseIterable {
    case blockfrost
    case demeter
    case iagonInsight = "iagon_insight"
    case nexus

    /// Parses a config value. `nil` means `blockfrost`; `iagon` is accepted for
    /// `iagon_insight`; case and `-` versus `_` do not matter.
    init(_ value: String?) throws {
        guard let value else { self = .blockfrost; return }
        let normalized = value.lowercased().replacingOccurrences(of: "-", with: "_")
        if normalized == "iagon" { self = .iagonInsight; return }
        guard let name = Self(rawValue: normalized) else {
            throw MultitoolConfigError.invalidBlockfrostProvider(value)
        }
        self = name
    }
}

enum MultitoolConfigError: Error, CustomStringConvertible {
    case invalidBlockfrostProvider(String)

    var description: String {
        switch self {
        case .invalidBlockfrostProvider(let value):
            let names = BlockfrostCompatibleProviderName.allCases.map(\.rawValue).joined(separator: ", ")
            return "Unknown blockfrost_provider \"\(value)\"; use one of: \(names)."
        }
    }
}
