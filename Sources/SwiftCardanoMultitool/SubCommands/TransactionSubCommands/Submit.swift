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
            """
        )
        
        
        // MARK: - Required Arguments
        
        @Option(name: [.short, .long], help: "The file path to the transaction to submit.")
        var txFile: FilePath?
        
        @Option(name: .long, help: "Raw CBOR hex string of the transaction.")
        var cborHex: String?

        @Flag(name: [.customShort("y"), .long], help: "Submit without asking for confirmation.")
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
            
            guard let txFile = txFile else {
                noora.error("Transaction file path is required.")
                throw ExitCode.validationFailure
            }
            
            let config = try await MultitoolConfig.load()
            let context = try await getContext(config: config)
            try await printContextInfo(config: config, context: context)
            
            // Non-interactive callers reach this point only by explicitly asking
            // to submit (e.g. a txFile + the submit flow), so proceed without a
            // prompt that would otherwise abort the process.
            let confirm = confirmSubmission(
                skip: yes,
                question: "Submit this transaction to the network?",
                description: "Please confirm if you would like to submit the transaction to the network."
            )
            
            if !confirm {
                noora.info("Transaction submission cancelled by user.")
                throw ExitCode.success
            }
            
            spacedPrint("\nSubmitting transaction...")
            
            do {
                let tx = try resolveTransaction()
                let txId = try await context.submitTx(tx: .transaction(tx))
                
                print(noora.format(
                    "\n\(.success("━━━ Transaction Submitted Successfully ━━━"))\n"
                ))
                
                let cardanoConfig = try getCardanoConfig(config: config)
                
                let explorer = config.blockchainExplorer.explorer(
                    network: cardanoConfig.network
                )
                // The transaction is already submitted by this point, so a
                // network with no explorer must never turn that into a failure.
                if let trackingURL = try? explorer.viewTransaction(
                    transactionId: tx.transactionBody.id
                ) {
                    spacedPrint("Tracking: \(.link(title:trackingURL.absoluteString, href: trackingURL.absoluteString))")
                }
                
                noora.success(
                    "Transaction submitted with ID: \(txId)"
                )
                
            } catch {
                noora.error(.alert(
                    "Transaction submission failed. Error: \(error)",
                    takeaways: [
                        "Check the transaction file is saved at: \(txFile.string)",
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
                    Data("Transaction submission failed: \(error)\n".utf8)
                )
                throw ExitCode.failure
            }
        }
    }
}
