import Foundation
import ArgumentParser
import Noora
import SystemPackage
import SwiftCardanoCore
import SwiftCardanoExplorers
import SwiftCardanoUtils
import SwiftCardanoChain
import Path

extension TransactionMainCommand {
    struct Submit: TransactionAsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Submit a transaction.",
            discussion: """
            Submit a signed transaction to the Cardano network.
            You need to provide the file path to the transaction file.
            The transaction should be signed and valid before submission.
            In offline mode the transaction is only saved to the offline transfer file.
            """
        )
        
        
        // MARK: - Required Arguments
        
        @Option(name: [.short, .long], help: "The file path to the transaction to submit.")
        var txFile: FilePath?
        
        @Option(name: .long, help: "Raw CBOR hex string of the transaction.")
        var cborHex: String?

        @Flag(name: [.customShort("y"), .long], help: "Submit without asking for confirmation. Required when there is no terminal to ask on.")
        var yes = false
        
        // MARK: - Wizard
        
        mutating func wizard() async throws {
            let enterTransactionBy = try await getTransactionBy()
            
            switch enterTransactionBy {
                case .cborHex:
                    cborHex = noora.textPrompt(
                        title: "Transaction CBOR Hex",
                        prompt: "Enter the raw CBOR hex string of the transaction:",
                        validationRules: [NonEmptyValidationRule(error: "CBOR hex cannot be empty.")]
                    ).trimmingCharacters(in: .whitespacesAndNewlines)
                case .path:
                    txFile = try await getTransactionFilePath(title: "Select a transaction file to inspect.")
            }
        }
        
        // MARK: - Run
        
        mutating func run() async throws {
            // If no arguments provided, run wizard
            if txFile == nil && cborHex == nil , isInteractiveSession() {
                try await wizard()
            }
            
            guard txFile != nil || cborHex != nil else {
                noora.error("A transaction is required: pass --tx-file or --cbor-hex.")
                throw ExitCode.validationFailure
            }
            let tx = try resolveTransaction()
            // The ID comes from the transaction itself, never from the provider's answer.
            let txId = try tx.transactionBody.id.payload.toHex
            
            let config = try await MultitoolConfig.load()
            let context = try await getContext(config: config)
            try await printContextInfo(config: config, context: context)
            
            try await requireSameNetwork(
                config: config,
                context: context,
                addresses: tx.transactionBody.outputs.map { ("output address", $0.address) }
            )

            let isOffline = context.type == .offline
            let confirm = try confirmSubmission(
                skip: yes,
                question: isOffline
                    ? "Save this transaction to the offline transfer file?"
                    : "Submit this transaction to the network?",
                description: "Transaction ID: \(txId)"
            )
            
            if !confirm {
                noora.info("Transaction submission cancelled by user.")
                throw ExitCode.success
            }
            
            spacedPrint(isOffline ? "\nSaving transaction..." : "\nSubmitting transaction...")
            
            let reportedId: String
            do {
                reportedId = try await context.submitTx(tx: .transaction(tx))
            } catch {
                noora.error(.alert(
                    "Transaction submission failed. Error: \(displaySafe(error))",
                    takeaways: [
                        "Check the transaction: \(txFile?.string ?? txId)",
                        "Ensure the transaction is valid and signed correctly.",
                        "Make sure your endpoint is synced and reachable.",
                        "You can try submitting it manually."
                    ]
                ))
                // Noora renders asynchronously; when this command is invoked
                // through `Submit.main(...)` (e.g. from `transaction sign --submit`,
                // `send`, mint/burn, certificate flows) the `ExitCode.failure`
                // below unwinds straight into `exit()`, which can pre-empt that
                // render and leave the node rejection invisible — the process
                // appears to hang silently at "Submitting transaction...". Emit
                // the reason synchronously to stderr (unbuffered) so it is always
                // shown, and flush buffered output for good measure.
                // `fflush(nil)` flushes every open stream — using it instead of
                // `fflush(stdout)` avoids referencing the global `stdout` var,
                // which is not concurrency-safe under strict concurrency on Linux.
                fflush(nil)
                FileHandle.standardError.write(
                    Data("Transaction submission failed: \(displaySafe(error))\n".utf8)
                )
                throw ExitCode.failure
            }

            if isOffline {
                noora.success(.alert(
                    "Transaction saved, not submitted. ID: \(txId)",
                    takeaways: [
                        "Saved to: \(config.offlineFile?.string ?? "the offline transfer file")",
                        "Run \(.command("scm work-offline execute")) on the online machine to submit it."
                    ]
                ))
                return
            }

            print(noora.format(
                "\n\(.success("━━━ Transaction Submitted Successfully ━━━"))\n"
            ))
            checkReportedTransactionId(reportedId, is: txId)

            // The transaction is already submitted by this point, so a
            // network with no explorer must never turn that into a failure.
            if let network = config.cardano?.network,
               let trackingURL = try? config.blockchainExplorer.explorer(network: network)
                   .viewTransaction(transactionId: tx.transactionBody.id) {
                spacedPrint("Tracking: \(.link(title:trackingURL.absoluteString, href: trackingURL.absoluteString))")
            }

            noora.success("Transaction submitted with ID: \(txId)")
        }
    }
}
