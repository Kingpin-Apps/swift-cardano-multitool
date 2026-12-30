import Foundation
import Noora

/// The unit a value is expressed in.
public enum AdaUnit: Sendable {
    case ada
    case lovelace
}

/// Reads a plain decimal number, and nothing else.
///
/// The whole text must be the number: digits, an optional decimal point, and optional thousands
/// separators (`,` or `_`) in correct groups of three. `Decimal(string:)` reads as far as it can
/// and ignores the rest, which turns a typing error into a different amount.
public enum StrictDecimal {
    /// What to tell somebody whose number was refused.
    public static let hint =
        "Use a point for decimals (1.5). A comma only separates thousands (1,500)."

    /// Digits a `Decimal` holds exactly.
    private static let maxDigits = 38

    /// - Returns: The number, or `nil` when `text` is not exactly one non-negative number.
    public static func parse(_ text: String) -> Decimal? {
        let pattern = "^([0-9]+|[1-9][0-9]{0,2}(,[0-9]{3})+|[1-9][0-9]{0,2}(_[0-9]{3})+)?(\\.[0-9]+)?$"
        guard !text.isEmpty,
              let match = text.range(of: pattern, options: .regularExpression),
              match == text.startIndex..<text.endIndex else { return nil }
        let number = text.filter { $0 != "," && $0 != "_" }
        guard number.count <= maxDigits else { return nil }
        return Decimal(string: number, locale: Locale(identifier: "en_US_POSIX"))
    }

    /// `value` as an integer, or `nil` when it has a fraction or does not fit.
    static func exactUInt64(_ value: Decimal) -> UInt64? {
        guard value >= 0, value <= Decimal(UInt64.max) else { return nil }
        var rounded = Decimal()
        var copy = value
        NSDecimalRound(&rounded, &copy, 0, .plain)
        guard rounded == value else { return nil }
        return UInt64("\(rounded)")
    }
}

/// Parses human-friendly Cardano value strings into a lovelace amount.
///
/// Accepted input forms:
/// - Plain numbers: `1000`, `1_000`, `1,000` (uses `defaultUnit`)
/// - K/M/B multipliers (1e3, 1e6, 1e9, case-insensitive): `1.5K`, `2M`, `1B`
/// - Explicit ADA: `100 ADA`, `100ada`, `100₳`, `₳100`
/// - Explicit lovelace: `1_000_000 lovelace`, `1000lovelaces`, `1000L`
/// - Combined: `100K ADA` (= 100,000 ADA), `₳1.5M` (= 1.5M ADA)
///
/// The decimal separator is a point. A comma is accepted only between groups of three
/// digits, so `1,5` is refused instead of being read as 15.
public struct AdaFormatter: Sendable {
    /// Lovelace per ADA.
    public static let lovelacePerAda: Decimal = 1_000_000

    /// The unit assumed when the input has no explicit unit marker.
    public let defaultUnit: AdaUnit

    public init(defaultUnit: AdaUnit = .ada) {
        self.defaultUnit = defaultUnit
    }

    /// Parse `input` into lovelace. Returns `nil` if the input is malformed,
    /// negative, above `UInt64.max`, or would resolve to a fractional lovelace.
    public func toLovelace(_ input: String) -> UInt64? {
        guard let parsed = parse(input) else { return nil }
        let lovelace: Decimal
        switch parsed.unit {
        case .ada: lovelace = parsed.value * Self.lovelacePerAda
        case .lovelace: lovelace = parsed.value
        }
        return StrictDecimal.exactUInt64(lovelace)
    }

    /// Parse `input` into ADA. Returns `nil` if the input is malformed or negative.
    public func toAda(_ input: String) -> Decimal? {
        guard let parsed = parse(input) else { return nil }
        let ada: Decimal
        switch parsed.unit {
        case .ada: ada = parsed.value
        case .lovelace: ada = parsed.value / Self.lovelacePerAda
        }
        return ada >= 0 ? ada : nil
    }

    // MARK: - Internal parsing

    private struct Parsed {
        let value: Decimal
        let unit: AdaUnit
    }

    private func parse(_ input: String) -> Parsed? {
        var working = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !working.isEmpty else { return nil }

        var detectedUnit: AdaUnit?

        // ₳ prefix
        if working.hasPrefix("₳") {
            detectedUnit = .ada
            working.removeFirst()
            working = working.trimmingCharacters(in: .whitespaces)
        }

        // Suffix detection (longest match first, case-insensitive).
        // ada/lovelace markers — must match before single-letter "l" multiplier.
        let suffixes: [(String, AdaUnit)] = [
            ("lovelaces", .lovelace),
            ("lovelace", .lovelace),
            ("ada", .ada),
            ("₳", .ada),
            ("l", .lovelace),
        ]
        for (suffix, candidate) in suffixes {
            if working.lowercased().hasSuffix(suffix) {
                if let detected = detectedUnit, detected != candidate { return nil }
                detectedUnit = candidate
                working.removeLast(suffix.count)
                working = working.trimmingCharacters(in: .whitespaces)
                break
            }
        }

        // Multiplier suffix (K / M / B).
        var multiplier: Decimal = 1
        if let last = working.last {
            switch String(last).lowercased() {
            case "k": multiplier = 1_000; working.removeLast()
            case "m": multiplier = 1_000_000; working.removeLast()
            case "b": multiplier = 1_000_000_000; working.removeLast()
            default: break
            }
            working = working.trimmingCharacters(in: .whitespaces)
        }

        guard let value = StrictDecimal.parse(working) else { return nil }

        return Parsed(value: value * multiplier, unit: detectedUnit ?? defaultUnit)
    }
}

/// A validation rule that accepts the margins `PoolParamsFormat.parseMargin` reads.
struct MarginValidationRule: ValidatableRule {
    let error: ValidatableError = "Enter a number from 0 to 1 (0.05), a percentage (5%) or a fraction (1/20). Use a point for decimals."

    func validate(input: String) -> Bool {
        PoolParamsFormat.parseMargin(input) != nil
    }
}

/// A validation rule that accepts the same input forms as `AdaFormatter` and
/// checks that the resolved lovelace amount falls within `[min, max]`.
public struct AdaValidationRule: ValidatableRule {
    public let error: ValidatableError
    private let formatter: AdaFormatter
    private let minLovelace: UInt64
    private let maxLovelace: UInt64
    private let allowsEmpty: Bool

    /// - Parameters:
    ///   - defaultUnit: Unit assumed when the input has no explicit marker.
    ///   - minLovelace: Lower bound in lovelace (default 0).
    ///   - maxLovelace: Upper bound in lovelace (default `UInt64.max`).
    ///   - allowsEmpty: Whether an empty answer is valid, for optional amounts.
    public init(
        defaultUnit: AdaUnit = .ada,
        minLovelace: UInt64 = 0,
        maxLovelace: UInt64 = .max,
        allowsEmpty: Bool = false,
        error: ValidatableError
    ) {
        self.formatter = AdaFormatter(defaultUnit: defaultUnit)
        self.minLovelace = minLovelace
        self.maxLovelace = maxLovelace
        self.allowsEmpty = allowsEmpty
        self.error = error
    }

    public func validate(input: String) -> Bool {
        if allowsEmpty, input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        guard let lovelace = formatter.toLovelace(input) else { return false }
        return lovelace >= minLovelace && lovelace <= maxLovelace
    }
}
