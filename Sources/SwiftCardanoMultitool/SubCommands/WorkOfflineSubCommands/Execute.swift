import Foundation
import ArgumentParser
import Noora
import SystemPackage
import SwiftCardanoCore
import SwiftCardanoChain


extension WorkOfflineMainCommand {
    struct Execute: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "execute",
            abstract: "Submit a queued transaction from the offline transfer file.",
            discussion: """
            Executes (submits) the transaction at the specified index in the offline
            transfer file. Run this command on the online machine after signing the
            transaction offline. It shows what the transaction does, read from the
            transaction itself, and checks that every input is still unspent.
            """
        )

        @Option(name: [.short, .long], help: "Index of the transaction to execute (0-based, default: 0).")
        var txIndex: Int = 0

        @Option(name: [.short, .long], help: "Path to the offline transfer file.")
        var inFile: FilePath?

        @Flag(name: [.customShort("y"), .long], help: "Submit without asking for confirmation. Required when there is no terminal to ask on.")
        var yes = false

        mutating func run() async throws {
            let config = try await MultitoolConfig.load()

            if inFile == nil {
                if let offlineFile = config.offlineFile {
                    inFile = offlineFile
                } else {
                    let cwd = FilePath(FileManager.default.currentDirectoryPath)
                    inFile = cwd.appending("offline-transfer.json")
                }
            }

            guard let inFile else {
                noora.error(.alert(
                    "No offline transfer file path could be determined.",
                    takeaways: ["Set 'offlineFile' in config or pass --in-file."]
                ))
                throw ExitCode.validationFailure
            }

            try FileUtils.checkFileExists(inFile)

            let context = try await getContext(config: config)
            try await printContextInfo(config: config, context: context)

            // An offline context only appends the transaction to the transfer file again.
            guard context.type != .offline else {
                noora.error(.alert(
                    "Submitting needs an online connection, but the tool is in offline mode.",
                    takeaways: ["Run this command on the online machine."]
                ))
                throw ExitCode.validationFailure
            }

            var transfer = try OfflineTransfer.load(from: inFile)

            let txCount = transfer.transactions.count
            guard txCount > 0 else {
                noora.error(.alert(
                    "No queued transactions found in the offline transfer file.",
                    takeaways: ["Build and sign a transaction offline first."]
                ))
                throw ExitCode.failure
            }

            guard txIndex >= 0 && txIndex < txCount else {
                noora.error(.alert(
                    "Transaction index \(txIndex) is out of range.",
                    takeaways: ["Valid indices: 0 to \(txCount - 1). There are \(txCount) queued transaction(s)."]
                ))
                throw ExitCode.validationFailure
            }

            let entry = transfer.transactions[txIndex]

            guard let txJson = entry.txJson, let cborHex = txJson.cborHex else {
                noora.error(.alert(
                    "Transaction at index \(txIndex) has no CBOR data.",
                    takeaways: ["The transaction may be corrupt or incomplete."]
                ))
                throw ExitCode.failure
            }

            // Everything shown and checked below comes from the transaction itself. The
            // names and addresses beside it in the file are labels anyone could have written.
            let transaction = try Transaction.fromCBORHex(cborHex)
            let body = transaction.transactionBody
            let txId = try body.id.payload.toHex

            try await requireSameNetwork(
                config: config,
                context: context,
                addresses: body.outputs.map { ("output address", $0.address) }
            )

            // Verify era match
            let liveEra = try await context.era()
            if let txEra = entry.era, let live = liveEra, txEra != live {
                noora.warning(.alert(
                    "Era mismatch: online=\(live), offline=\(txEra).",
                    takeaway: "Proceeding anyway — the node will reject the transaction if incompatible."
                ))
            }

            // Every input must still be unspent, or the transaction cannot be accepted.
            let inputs = try await unspentOutputs(body.inputs.asArray, context: context)
            _ = try await unspentOutputs(
                (body.collateral?.asList ?? []) + (body.referenceInputs?.asList ?? []),
                context: context
            )
            spacedPrint("Checked \(inputs.count) input(s): all unspent.")

            // Display what the transaction does
            let era = entry.era.map { "\($0)" } ?? "unknown"
            spacedPrint("\n[\(txIndex)] \(.primary("[\(era)]")) \(.muted("(\(printable(entry.date ?? "unknown")))"))")
            for fact in try transactionFacts(transaction, inputs: inputs) {
                print("  \(fact)")
            }
            let labels = [
                (entry.fromName ?? entry.fromAddress).map { "from \($0)" },
                (entry.toName ?? entry.toAddress).map { "to \($0)" }
            ].compactMap { $0 }
            if !labels.isEmpty {
                print("  Label in the transfer file (not verified): \(printable(labels.joined(separator: " ")))")
            }

            let confirm = try confirmSubmission(
                skip: yes,
                question: "Submit this transaction to the network?",
                description: "This action cannot be undone."
            )

            guard confirm else {
                noora.info("Transaction submission cancelled by user.")
                throw ExitCode.success
            }

            let reportedId = try await noora.progressStep(
                message: "Submitting transaction...",
                successMessage: "Transaction submitted.",
                errorMessage: "Failed to submit transaction.",
                showSpinner: true
            ) { _ in
                return try await context.submitTx(tx: .transaction(transaction))
            }

            checkReportedTransactionId(reportedId, is: txId)
            noora.success("Transaction submitted with ID: \(txId)")

            // Mark the addresses it spent from as used, remove the executed tx, add history
            let sources = inputs.map(\.output.address)
            for idx in transfer.addresses.indices {
                if let address = transfer.addresses[idx].address, sources.contains(address) {
                    transfer.addresses[idx].used = true
                }
            }

            transfer.transactions.remove(at: txIndex)

            let source = sources.first
            let destination = body.outputs.first { !sources.contains($0.address) }?.address ?? source
            func text(_ address: Address?) -> String { (try? address?.toBech32()) ?? "unknown" }
            transfer.history.append(OfflineTransferHistory(
                action: .submitTransaction(txId: txId, fromName: text(source), toName: text(destination))
            ))

            try transfer.save(to: inFile)
        }

        /// The outputs `inputs` refer to, all of them unspent.
        /// - Throws: When one was not found on chain or is already spent.
        private func unspentOutputs(_ inputs: [TransactionInput], context: any ChainContext) async throws -> [UTxO] {
            var found: [UTxO] = []
            for input in inputs {
                guard let (utxo, isSpent) = try await context.utxo(input: input), !isSpent else {
                    noora.error(.alert(
                        "Input \(input.description) is spent or does not exist.",
                        takeaways: [
                            "Nothing was submitted.",
                            "If it comes from a transaction submitted moments ago, wait until that one is on chain.",
                            "Otherwise re-sync the address and rebuild the transaction."
                        ]
                    ))
                    throw ExitCode.failure
                }
                found.append(utxo)
            }
            return found
        }
    }
}
