import Foundation
import ArgumentParser
import Noora
import SystemPackage
import SwiftCardanoCore
import SwiftCardanoUtils
import SwiftCardanoChain
import SwiftCardanoTxBuilder
import Path


extension TransactionMainCommand {
    struct Sign: TransactionAsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Sign a transaction.",
            usage: """
            scm transaction sign \\
                --tx-file test.tx \\
                --signing-keys test.payment.skey \\
                --signing-keys test.stake.skey \\
                --out-file test.signed.tx \\
            """,
            discussion: """
            Sign a transaction using software signing keys (.skey files) or hardware wallet signing keys (.hwsfile files). You can provide multiple signing keys by repeating the --signing-keys option.
            The signed transaction can be saved to a specified output file and optionally submitted to the blockchain.
            """
        )
        
        
        // MARK: - Required Arguments
        
        @OptionGroup var decryptPasswordOptions: SharedDecryptPasswordOptions

        @Option(name: [.short, .long], help: "The file path to the transaction to submit.")
        var txFile: FilePath?
        
        @Option(name: .long, help: "Raw CBOR hex string of the transaction.")
        var cborHex: String?
        
        @Option(name: [.short, .long], help: "The file paths to the signing keys (repeat option to pass multiple).")
        var signingKeys: [FilePath] = []
        
        @Option(name: [.short, .long], help: "The file name to save the signed transaction to. If not specified, '.signed.tx' will be used with the name of the input transaction.")
        var outFile: FilePath? = nil
        
        @Flag(help: "Use cardano-cli to sign the transaction (default: use SwiftCardano)")
        var useCardanoCLI = false
        
        @Flag(inversion: .prefixedNo, help: "Save signed transaction to file")
        var save = true
        
        @Flag(help: "Submit the transaction to the blockchain")
        var submit = false

        @Flag(name: .long, help: "With --submit, submit without asking for confirmation.")
        var yes = false
        
        // MARK: - Wizard
        
        mutating func wizard() async throws {
            // Called with a transaction (e.g. after `transaction build`): the caller has already
            // decided on the build method, saving and submitting, so only ask for the keys.
            let standalone = txFile == nil && cborHex == nil

            if standalone {
                let enterTransactionBy = try await getTransactionBy()

                switch enterTransactionBy {
                    case .cborHex:
                        cborHex = noora.textPrompt(
                            title: "Transaction CBOR Hex",
                            prompt: "Enter the raw CBOR hex string of the transaction:",
                            validationRules: [NonEmptyValidationRule(error: "CBOR hex cannot be empty.")]
                        ).trimmingCharacters(in: .whitespacesAndNewlines)
                    case .path:
                        txFile = try await getTransactionFilePath(title: "Select a transaction file to sign.")
                }
            }
            
            var addMore = true
            while addMore {
                let skeyFile = try await getSigningKeyFilePath()
                signingKeys.append(skeyFile)
                
                addMore = noora.yesOrNoChoicePrompt(
                    title: "Add Another Signing Key",
                    question: "Add another signing key file?",
                    defaultAnswer: false
                )
            }
            
            let outputFile = try optionalFilePathPrompt(
                title: "Output File",
                question: "Enter the output file path for the signed transaction (leave blank for default):",
                mustExist: false
            )
            // Left empty, run() picks the default name (from the tx file, or the tx ID for CBOR hex).
            outFile = outputFile

            guard standalone else { return }

            useCardanoCLI = noora.yesOrNoChoicePrompt(
                title: "Sign Method",
                question: "Use cardano-cli to sign the transaction?",
                defaultAnswer: false,
                description: "Default: SwiftCardano. Alternative: cardano-cli"
            )
            
            save = noora.yesOrNoChoicePrompt(
                title: "Save Transaction",
                question: "Save signed transaction to file?",
                defaultAnswer: true,
                description: "You can submit it later if desired."
            )
            
            submit = noora.yesOrNoChoicePrompt(
                title: "Submit Transaction",
                question: "Submit the transaction to the blockchain?",
                defaultAnswer: false,
                description: "Requires network connectivity and sufficient funds."
            )
        }
        
        // MARK: - Run
            
        mutating func run() async throws {
            if (txFile == nil && cborHex == nil) || signingKeys.isEmpty , isInteractiveSession() {
                try await self.wizard()
            }
            
            guard !signingKeys.isEmpty else {
                noora.error(.alert(
                    "At least one signing key is required.",
                    takeaways: ["Provide at least one signing key."]
                ))
                throw ExitCode.validationFailure
            }
            
            for key in signingKeys {
                guard FileManager.default.fileExists(atPath: key.string) else {
                    noora.error(.alert(
                        "Signing key file does not exist at path: \(key.string)",
                        takeaways: ["Check the file path and try again."]
                    ))
                    throw ExitCode.validationFailure
                }
            }
            
            let config = try await MultitoolConfig.load()
            let context = try await getSigningContext(config: config)
            let logger = getLogger(config: config)
            
            spacedPrint("\nSigning transaction...")
            let tx = try resolveTransaction()
            
            guard let txId = tx.id?.description else {
                noora.error("Failed to compute transaction ID.")
                throw ExitCode.failure
            }
            
            let signingMethods: [SigningMethod] = try signingKeys.map { keyPath in
                if keyPath.extension == "hwsfile" {
                    return .hardwareWallet(keyPath)
                } else if keyPath.extension == "skey" {
                    return .softwareKey(keyPath)
                } else {
                    noora.error("Unsupported signing key file format: \(keyPath.string)")
                    throw ExitCode.validationFailure
                }
            }
            
            noora.info(.alert(
                "Sign (Witness+Assemble) the unsigned transaction \(.primary("\(txId)")) with:",
                takeaways: signingMethods.map {
                    switch $0 {
                        case .hardwareWallet(let hwsfile):
                            return "  - Hardware Wallet signing key: \(pathComponent(hwsfile.string))"
                        case .softwareKey(let skey):
                            return "  - Software signing key: \(pathComponent(skey.string))"
                    }
                }
            ))
            
            let cwd = FilePath(FileManager.default.currentDirectoryPath)
            // Hardware wallets sign through witness files, named like `transaction witness` does.
            let witnessFiles = TransactionMainCommand.Witness.witnessFiles(
                for: signingKeys,
                outFiles: [],
                transactionName: txFile.map(transactionBaseName) ?? txId,
                cwd: cwd
            )

            if outFile == nil && txFile != nil {
                guard let txFile = txFile else {
                    noora.error("Transaction file path is required to determine default output file name.")
                    throw ExitCode.validationFailure
                }
                outFile = cwd.appending("\(transactionBaseName(txFile)).signed.tx")
            } else if outFile == nil && cborHex != nil {
                let timestamp = DateUtils.getCurrentTimestamp()
                outFile = cwd.appending("\(txId)-\(timestamp).signed.tx")
            }
            
            guard let outFile = outFile else {
                noora.error("Output file path is required.")
                throw ExitCode.validationFailure
            }
            
            // Check if all signingMethods is hardware
            let isAllHardware = signingMethods.allSatisfy {
                if case .hardwareWallet = $0 {
                    return true
                }
                return false
            }
            
            // Check if all signingMethods is software
            let isAllSoftware = signingMethods.allSatisfy {
                if case .softwareKey = $0 {
                    return true
                }
                return false
            }
            
            if isAllHardware {
                noora.info("Autocorrect the TxBody for canonical order: ")
                let hwcli = try await CardanoHWCLI(
                    configuration: Config(cardano: config.cardano),
                    logger: logger
                )
                
                try await hwcli.autocorrectTxBodyFile(txBodyFile: effectiveTxFile.string)

                try await FileUtils.displayFile(effectiveTxFile)


                _ = try await hwcli.startHardwareWallet()

                _ = try await hwcli.transaction.witness(
                    txFile: effectiveTxFile,
                    hwSigningFiles: signingKeys,
                    outFiles: witnessFiles,
                    changeOutputKeyFiles: signingKeys
                )

                let cli = try await CardanoCLI(
                    configuration: Config(cardano: config.cardano),
                    logger: logger
                )

                let witnessArgs = witnessFiles.flatMap { ["--witness-file", FileUtils.absolutePath($0).string] }

                _ = try await cli.transaction.assemble(
                    arguments: [
                        "--tx-body-file", FileUtils.absolutePath(effectiveTxFile).string,
                        "--out-file", FileUtils.absolutePath(outFile).string
                    ] + witnessArgs
                )
                
                print(noora.format("\(.success("✓")) Transaction Assembled ..."))
                
            } else if isAllSoftware {
                if useCardanoCLI {
                    
                    let cli = try await CardanoCLI(
                        configuration: Config(cardano: config.cardano),
                        logger: logger
                    )
                    
                    // The paths come back absolute (cardano-cli does not resolve relative paths
                    // against the user's cwd), with encrypted keys decrypted to short-lived private files.
                    try await EncryptedKeyUtils.withCLIReadablePaths(signingKeys) { readableKeys in
                        let skeyArgs = readableKeys.flatMap {
                            ["--signing-key-file", $0.string]
                        }

                        _ = try await cli.transaction.sign(
                            arguments: [
                                "--tx-body-file", FileUtils.absolutePath(effectiveTxFile).string,
                                "--out-file", FileUtils.absolutePath(outFile).string
                            ] + skeyArgs
                        )
                    }
                } else {
                    var keys: [SigningKeyType] = []
                    for method in signingMethods {
                        switch method {
                            case .softwareKey(let skeyPath):
                                keys.append(try await EncryptedKeyUtils.signingKey(at: skeyPath))
                            case .hardwareWallet:
                                noora.error("Hardware wallet signing is not supported in software key signing method.")
                                throw ExitCode.validationFailure
                        }
                    }
                    
                    let signedTx = assembleTransaction(
                        tx,
                        vkeyWitnesses: try witnessTransaction(tx, keys: keys)
                    )
                    
                    try await FileUtils.dumpLockedFile(outFile, data: try signedTx.toTextEnvelope()!)
                }
            } else {
                noora.error(.alert(
                    "This combination is not allowed!",
                    takeaways: [
                        "Either use software keys (.skey files) for both stake and fee payment,",
                        "or use a hardware wallet for the stake key and a software key for the fee payment."
                    ]
                ))
                throw ExitCode.validationFailure
            }
            
            spacedPrint("\n\(.success("✓")) Transaction signed successfully.")
            
            // Load the signed transaction from the output file to display it
            let signedTx = try Transaction.load(from: outFile.string)
            
            if save {
                spacedPrint(
                    "Signed transaction saved to: \(pathComponent(outFile.string)) \n\n \(signedTx.debugDescription)"
                )
            } else {
                spacedPrint(
                    "Signed transaction: \n\n \(signedTx.debugDescription) \n\n \(String(describing: try signedTx.toTextEnvelope()))"
                )
            }
            
            try await checkSignedTransactionSize(signedTx, context: context)
            
            if submit {
                await TransactionMainCommand.Submit.main([
                    "--tx-file", outFile.string
                ] + (yes ? ["--yes"] : []))
            } else {
                noora.info(.alert(
                    "Transaction not submitted. You can submit it later using the saved transaction file or cbor-encoded data."
                ))
            }
            
            if !save {
                try FileManager.default.removeItem(atPath: outFile.string)
            }
        }
    }
}
