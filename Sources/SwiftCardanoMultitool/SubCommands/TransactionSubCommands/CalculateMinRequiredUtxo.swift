import Foundation
import ArgumentParser
import Noora
import SystemPackage
import SwiftCardanoCore
import SwiftCardanoChain
import SwiftCardanoUtils
import SwiftCardanoTxBuilder


extension TransactionMainCommand {
    struct CalculateMinRequiredUtxo: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "calculate-min-required-utxo",
            abstract: "Calculate the minimum required UTxO for a transaction output.",
            usage: """
            scm transaction calculate-min-required-utxo --tx-out-address addr1... --tx-out-value "2000000 lovelace"
            """,
            discussion: """
            Calculate the minimum lovelace a transaction output must contain. Provide a recipient \
            address and a value string. Optionally attach a datum or reference script to model \
            a more complex output. Protocol parameters are fetched from the configured chain context.
            Use --tool cardano-cli for outputs with tokens, a datum or a reference script: \
            SwiftCardano calculates only outputs that hold lovelace.
            """,
            aliases: ["min-utxo"]
        )

        // MARK: - Arguments

        @Option(name: .long, help: "The recipient address (bech32).")
        var txOutAddress: String?

        @Option(name: .long, help: "The value for the output in multi-asset syntax, e.g. \"2000000 lovelace\".")
        var txOutValue: String?

        @Option(name: .long, help: "Datum hash (hex) for the transaction output.")
        var txOutDatumHash: String? = nil

        @Option(name: .long, help: "Path to a JSON datum file to hash for the transaction output.")
        var txOutDatumHashFile: FilePath? = nil

        @Option(name: .long, help: "Path to a JSON inline datum file for the transaction output.")
        var txOutInlineDatumFile: FilePath? = nil

        @Option(name: .long, help: "Inline datum JSON value for the transaction output.")
        var txOutInlineDatumValue: String? = nil

        @Option(name: .long, help: "Path to a reference script file for the transaction output.")
        var txOutReferenceScriptFile: FilePath? = nil

        @Option(name: .long, help: "Whether to use cardano-cli or SwiftCardano to calculate the minimum UTxO.")
        var tool: Tool = .swiftCardano

        @Flag(name: .shortAndLong, help: "Output as JSON instead of formatted text.")
        var json: Bool = false

        // MARK: - Wizard

        mutating func wizard() async throws {
            txOutAddress = noora.textPrompt(
                title: "Recipient Address",
                prompt: "Enter the recipient address (bech32):",
                validationRules: [NonEmptyValidationRule(error: "Address cannot be empty.")]
            ).trimmingCharacters(in: .whitespacesAndNewlines)

            txOutValue = noora.textPrompt(
                title: "Output Value",
                prompt: "Enter the output value (e.g. \"2000000 lovelace\"):",
                validationRules: [NonEmptyValidationRule(error: "Value cannot be empty.")]
            ).trimmingCharacters(in: .whitespacesAndNewlines)

            let hasDatum = noora.yesOrNoChoicePrompt(
                title: "Datum",
                question: "Does this output have a datum?",
                defaultAnswer: false
            )

            if hasDatum {
                enum DatumInputMethod: String, CaseIterable, AlignedChoiceDescribable {
                    case hash = "datum-hash"
                    case hashFile = "datum-hash-file"
                    case inlineFile = "inline-datum-file"
                    case inlineValue = "inline-datum-value"

                    var name: String {
                        switch self {
                            case .hash: return "Datum Hash"
                            case .hashFile: return "Datum Hash File"
                            case .inlineFile: return "Inline Datum File"
                            case .inlineValue: return "Inline Datum Value"
                        }
                    }

                    var details: String {
                        switch self {
                            case .hash: return "Provide a raw datum hash hex string."
                            case .hashFile: return "Hash the datum from a JSON file."
                            case .inlineFile: return "Embed datum from a JSON file."
                            case .inlineValue: return "Embed datum as a JSON value."
                        }
                    }
                }

                let datumMethod: DatumInputMethod = noora.singleChoicePrompt(
                    title: "Datum Input Method",
                    question: "How would you like to specify the datum?"
                )

                switch datumMethod {
                    case .hash:
                        txOutDatumHash = noora.textPrompt(
                            title: "Datum Hash",
                            prompt: "Enter the datum hash (hex):",
                            validationRules: [NonEmptyValidationRule(error: "Datum hash cannot be empty.")]
                        ).trimmingCharacters(in: .whitespacesAndNewlines)
                    case .hashFile:
                        txOutDatumHashFile = try filePathPrompt(
                            title: "Datum Hash File",
                            question: "Enter the path to the JSON datum file:",
                            fileMatches: { $0.hasSuffix(".json") }
                        )
                    case .inlineFile:
                        txOutInlineDatumFile = try filePathPrompt(
                            title: "Inline Datum File",
                            question: "Enter the path to the inline datum JSON file:",
                            fileMatches: { $0.hasSuffix(".json") }
                        )
                    case .inlineValue:
                        txOutInlineDatumValue = noora.textPrompt(
                            title: "Inline Datum Value",
                            prompt: "Enter the inline datum as a JSON value:",
                            validationRules: [NonEmptyValidationRule(error: "Datum value cannot be empty.")]
                        ).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }

            let hasRefScript = noora.yesOrNoChoicePrompt(
                title: "Reference Script",
                question: "Does this output have a reference script?",
                defaultAnswer: false
            )

            if hasRefScript {
                txOutReferenceScriptFile = try filePathPrompt(
                    title: "Reference Script File",
                    question: "Enter the path to the reference script file:",
                    fileMatches: { [".script", ".plutus", ".json"].contains(where: $0.hasSuffix) }
                )
            }

            tool = try await getToolToUse()
        }

        // MARK: - Run

        mutating func run() async throws {
            if txOutAddress == nil || txOutValue == nil , isInteractiveSession() {
                try await wizard()
            }

            guard let addressString = txOutAddress, let valueString = txOutValue else {
                noora.error("Address and value are required.")
                throw ExitCode.validationFailure
            }

            let config = try await MultitoolConfig.load(quiet: json)
            let context = try await getContext(config: config)

            if !json {
                try await printToolInfo(config: config, tool: tool)
            }

            let minUtxo: UInt64

            switch tool {
                case .swiftCardano:
                    let address = try SwiftCardanoCore.Address(from: .string(addressString))

                    let unsupported = [
                        ("--tx-out-datum-hash", txOutDatumHash != nil),
                        ("--tx-out-datum-hash-file", txOutDatumHashFile != nil),
                        ("--tx-out-inline-datum-file", txOutInlineDatumFile != nil),
                        ("--tx-out-inline-datum-value", txOutInlineDatumValue != nil),
                        ("--tx-out-reference-script-file", txOutReferenceScriptFile != nil)
                    ].filter(\.1).map(\.0)
                    guard unsupported.isEmpty else {
                        throw ValidationError("Only cardano-cli can calculate with \(unsupported.joined(separator: ", ")). Add --tool cardano-cli.")
                    }
                    guard let lovelace = AdaFormatter(defaultUnit: .lovelace).toLovelace(valueString),
                          let coin = Int64(exactly: lovelace) else {
                        throw ValidationError("Invalid --tx-out-value '\(valueString)': expected an amount such as \"2000000 lovelace\". Values with tokens need --tool cardano-cli.")
                    }
                    let output = TransactionOutput(
                        address: address,
                        amount: Value(coin: coin)
                    )

                    minUtxo = try await Utils.minLovelacePostAlonzo(output, context)

                case .cardanoCLI:
                    let tempDir = FileManager.default.temporaryDirectory.path
                    let protocolParamsFile = FilePath("\(tempDir)/protocol-params-\(UUID().uuidString).json")
                    defer { try? FileManager.default.removeItem(atPath: protocolParamsFile.string) }

                    _ = try await getProtocolParameters(
                        context: context,
                        protocolParamsFile: protocolParamsFile,
                        quiet: json
                    )

                    let cli = try await CardanoCLI(
                        configuration: config.toSwiftCardanoUtilsConfig()
                    )

                    var arguments: [String] = [
                        "--protocol-params-file", FileUtils.absolutePath(protocolParamsFile).string,
                        "--tx-out", "\(addressString) \(valueString)"
                    ]

                    if let hash = txOutDatumHash {
                        arguments += ["--tx-out-datum-hash", hash]
                    }
                    if let file = txOutDatumHashFile {
                        arguments += ["--tx-out-datum-hash-file", FileUtils.absolutePath(file).string]
                    }
                    if let file = txOutInlineDatumFile {
                        arguments += ["--tx-out-inline-datum-file", FileUtils.absolutePath(file).string]
                    }
                    if let value = txOutInlineDatumValue {
                        arguments += ["--tx-out-inline-datum-value", value]
                    }
                    if let file = txOutReferenceScriptFile {
                        arguments += ["--tx-out-reference-script-file", FileUtils.absolutePath(file).string]
                    }

                    minUtxo = UInt64(try await cli.transaction.calculateMinRequiredUtxo(arguments: arguments))
            }

            if !json {
                spacedPrint(
                    "Minimum required UTxO (\(.muted("using \(tool.description)"))): \(.primary("\(minUtxo)")) lovelace / \(.primary(lovelaceToAdaFormatString(minUtxo))) ADA"
                )
            } else {
                let outputJSON = try JSONSerialization.data(
                    withJSONObject: ["minRequiredUtxo": minUtxo],
                    options: [.prettyPrinted, .withoutEscapingSlashes]
                )
                print(String(data: outputJSON, encoding: .utf8) ?? "{}", terminator: "\n\n")
            }
        }
    }
}
