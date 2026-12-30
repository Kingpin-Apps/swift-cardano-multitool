import Foundation
import ArgumentParser
import Noora
import SystemPackage
import SwiftCardanoCore
import SwiftCardanoSigner

extension GovernanceMainCommand {

    struct Canonize: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "canonize",
            abstract: "Compute the URDNA2015 canonical form and blake2b-256 hash of a CIP-100 JSON-LD document.",
            usage: """
            scm governance canonize --data-file proposal.jsonld
            scm governance canonize --data-file proposal.jsonld --json-extended
            """
        )

        @Option(name: .long, help: "UTF-8 JSON-LD document.")
        var data: String? = nil

        @Option(name: .customLong("data-file"), help: "Path to the JSON-LD document.")
        var dataFile: FilePath? = nil

        @Option(name: .customLong("out-canonized"), help: "Write the canonical N-Quads to this file. Not supported yet: the command stops with an error.")
        var outCanonized: FilePath? = nil

        @OptionGroup var output: SignerOutputOptions

        mutating func wizard() async throws {
            dataFile = try filePathPrompt(
                title: "JSON-LD Document",
                question: "Enter the path to the JSON-LD document:",
                fileMatches: { $0.hasSuffix(".jsonld") || $0.hasSuffix(".json") }
            )
        }

        mutating func run() async throws {
            if data == nil && dataFile == nil && isInteractiveSession() {
                try await wizard()
            }
            if let outCanonized {
                throw ValidationError("The canonical N-Quads cannot be written to \(outCanonized.string): this version can compute only their hash. Run the command without --out-canonized.")
            }
            let document = try SignerUtils.resolveData(text: data, hex: nil, file: dataFile)
            let hash = try await Signer.CIP100.canonicalBodyHash(of: document)

            let rendered: String
            switch output.format {
            case .plain:
                rendered = hash.toHex
            case .json:
                rendered = try SignerUtils.jsonString(["canonicalBodyHash": hash.toHex])
            case .jsonExtended:
                rendered = try SignerUtils.jsonString([
                    "workMode": "canonize-cip100",
                    "canonicalBodyHash": hash.toHex,
                ])
            }
            try await SignerUtils.emit(rendered, to: output.outFile)
        }
    }
}
