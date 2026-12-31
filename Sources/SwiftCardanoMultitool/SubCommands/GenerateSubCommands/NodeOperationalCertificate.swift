import Foundation
import ArgumentParser
import Noora
import SystemPackage
import SwiftCardanoCore
import SwiftCardanoUtils
import SwiftKES

extension GenerateMainCommand {
    
    struct NodeOperationalCertificate: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Generate the node operational certificate."
        )
        
        @OptionGroup var decryptPasswordOptions: SharedDecryptPasswordOptions

        @Option(name: .shortAndLong, help: "The name of the pool. The node opcert will be saved as <poolName>.node-XXX.opcert.", completion: .fileStems)
        var poolName: String? = nil
        
        @Option(name: .shortAndLong, help: "The issue number of the new certificate. It can raise the number in <poolName>.cold.counter, or stand in for a missing file, but never lower it.")
        var useOpCertCounter: Int? = nil
        
        @Option(name: .shortAndLong, help: "Whether to use the cardano-cli or SwiftCardano to generate the node cold keys.")
        var tool: Tool? = nil
        
        mutating func validate() throws {
            if let useOpCertCounter, useOpCertCounter < 0 {
                throw ValidationError("\(OpCertCounter.option) must be a non-negative integer.")
            }
        }

        /// Wizard to interactively gather missing parameters
        mutating func wizard() async throws {
            poolName = noora.textPrompt(
                title: "Pool Name",
                prompt: "Enter the name of the pool:",
                description: "The corresponding opcert files will be generated in the current working directory, or at the path the name points to (e.g. /keys/mypool).",
                collapseOnAnswer: true,
                validationRules: [NonEmptyValidationRule(error: "Pool name cannot be empty.")]
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            
            let inputCounter = noora.yesOrNoChoicePrompt(
                title: "Input OpCert Counter",
                question: "Do you want to specify the node operational certificate counter? If not, the node.counter file will be used.",
                defaultAnswer: false,
            )
            
            if inputCounter {
                useOpCertCounter = Int(noora.textPrompt(
                    title: "Node Operational Certificate Counter",
                    prompt: "Enter the node operational certificate counter:",
                    description: "The node operational certificate counter is used to generate a different node operational certificate for the same pool. If not specified, the node.counter file will be used.",
                    collapseOnAnswer: true,
                    validationRules: [
                        NonEmptyValidationRule(error: "Counter value cannot be empty."),
                        IntegerValidationRule(error: "Counter must be a non-negative integer.")
                    ]
                ))
            }
            
            if tool == nil { tool = try await getToolToUse() }
            
            try self.validate()
        }
        
        mutating func run() async throws {
            if poolName == nil {
                try await self.wizard()
            }
            
            let config = try await MultitoolConfig.load()
            
            if tool == nil {
                tool = try await getToolToUse()
            }

            try await printToolInfo(config: config, tool: tool!)
            
            
            let poolVKey = FileUtils.absolutePath("\(poolName!).cold.vkey")
            do {
                try FileUtils.checkFileExists(poolVKey)
            } catch SwiftCardanoMultitoolError.fileNotFound {
                noora.error(.alert(
                    "Pool verification key file not found at expected location: \(poolVKey.string)",
                    takeaways: [
                        "Generate the pool verification key file using the \(.command("scm generate node-cold-keys")) command.",
                        "Make sure the pool verification key file exists and is named correctly.",
                        "The pool verification key file should be named <poolName>.cold.vkey and located where the pool name points (the current working directory for a bare name)."
                    ]
                ))
                throw ExitCode.validationFailure
            }
            
            var poolSKey: FilePath
            
            do {
                poolSKey = FileUtils.absolutePath("\(poolName!).cold.skey")
                try FileUtils.checkFileExists(poolSKey)
            } catch SwiftCardanoMultitoolError.fileNotFound {
                poolSKey = FileUtils.absolutePath("\(poolName!).cold.hwsfile")
                try FileUtils.checkFileExists(poolSKey)
            } catch {
                noora.error(.alert(
                    "Pool signing key file not found at expected locations: \(FileUtils.absolutePath("\(poolName!).cold.skey").string) or \(FileUtils.absolutePath("\(poolName!).cold.hwsfile").string)",
                    takeaways: [
                        "Generate the pool signing key file using the `scm generate node-cold-keys` command.",
                        "Make sure the pool signing key file exists and is named correctly.",
                        "The pool signing key file should be named <poolName>.cold.skey or <poolName>.cold.hwsfile and located where the pool name points (the current working directory for a bare name)."
                    ]
                ))
                throw ExitCode.validationFailure
            }
            
            let kesCounterFile = FileUtils.absolutePath("\(poolName!).kes.counter")
            let kesCounterNextFile = FileUtils.absolutePath("\(poolName!).kes.counter-next")
            
            let latestKESNumber: String
            var nextKESNumber: String
            
            do {
                try FileUtils.checkFileExists(kesCounterFile)
                try FileUtils.checkFileExists(kesCounterNextFile)
            } catch SwiftCardanoMultitoolError.fileNotFound {
                noora.error(.alert(
                    "KES Counter file not found at expected locations: \(FileUtils.absolutePath("\(poolName!).kes.counter").string) or \(FileUtils.absolutePath("\(poolName!).kes.counter-next").string)",
                    takeaways: [
                        "Generate the KES counter file using the `scm generate node-kes-keys` command.",
                        "Make sure the KES counter file exists and is named correctly.",
                        "The KES counter file should be named <poolName>.kes.counter or <poolName>.kes.counter-next and located where the pool name points (the current working directory for a bare name)."
                    ]
                ))
                throw ExitCode.validationFailure
            }
            
            let latestCounterValue = try FileUtils.loadFile(FilePath(kesCounterFile.string))
            let nextCounterValue = try FileUtils.loadFile(FilePath(kesCounterNextFile.string))
            
            if let latestNumber = Int(latestCounterValue.trimmingCharacters(in: .whitespacesAndNewlines)),
               let nextNumber = Int(nextCounterValue.trimmingCharacters(in: .whitespacesAndNewlines)) {
                latestKESNumber = String(format: "%03d", latestNumber)
                nextKESNumber = String(format: "%03d", nextNumber)
            } else {
                noora.error(
                    .alert(
                        "Invalid counter value in \(kesCounterFile.string) or \(kesCounterFile.string). Expected an integer.",
                        takeaways: [
                            "Check the file manually or regenerate the keys.",
                            "Use the 'scm generate node-kes-keys' command to regenerate them."
                        ]
                    )
                )
                throw ExitCode.validationFailure
            }
            
            guard nextKESNumber == latestKESNumber else {
                noora.error(
                    .alert(
                        "\(.primary("\(kesCounterFile.string)")) and \(.primary("\(kesCounterNextFile.string)")) are not identical.",
                        takeaways: [
                            "Please generate new KES Keys first using \(.command("scm generate node-kes-keys"))."
                        ]
                    )
                )
                throw ExitCode.validationFailure
            }
            
            let kesVkeyFile = FileUtils.absolutePath("\(poolName!).kes-\(latestKESNumber).vkey")
            
            do {
                try FileUtils.checkFileExists(kesVkeyFile)
            } catch SwiftCardanoMultitoolError.fileNotFound {
                noora.error(.alert(
                    "KES Verification Key file not found at expected locations: \(FileUtils.absolutePath("\(poolName!).kes-\(latestKESNumber).vkey").string)",
                    takeaways: [
                        "Generate the KES counter file using the `scm generate node-kes-keys` command.",
                        "Make sure the KES counter file exists and is named correctly.",
                        "The KES vkey file should be named <poolName>.kes-\(latestKESNumber).vkey and located where the pool name points (the current working directory for a bare name)."
                    ]
                ))
                throw ExitCode.validationFailure
            }
            
            let nodeCounter = FileUtils.absolutePath("\(poolName!).cold.counter")
            let kesExpireJson = FileUtils.absolutePath("\(poolName!).kes-expire.json")
            let opcert = FileUtils.absolutePath("\(poolName!).node-\(latestKESNumber).opcert")
            try await FileUtils.checkFile(opcert)

            let issueCounter = try OpCertCounter.next(
                file: nodeCounter,
                coldVerificationKey: StakePoolVerificationKey.load(from: poolVKey.string),
                requested: useOpCertCounter
            )

            // On the command line the option itself is the answer.
            if useOpCertCounter != nil && isInteractiveSession() {
                let confirm = noora.yesOrNoChoicePrompt(
                    title: "Confirm OpCert Counter",
                    question: "Do you want to use the given OpCertCounter `\(String(issueCounter.counterValue))` as the next one?",
                    defaultAnswer: true
                )
                guard confirm else {
                    noora.warning(.alert("Opcert Generation aborted."))
                    throw ExitCode.validationFailure
                }
            }

            let cardanoConfig = try getCardanoConfig(config: config)

            guard let cardanoConfig = cardanoConfig.config else {
                noora.error(.alert(
                    "Cardano configuration file path not found in multitool config.",
                    takeaways: [
                        "Make sure the cardano configuration file path is set in the multitool config.",
                        "You can set it using the `config select` command."
                    ]
                ))
                throw ExitCode.validationFailure
            }

            let kesExpire = try KESUtils.getKESExpireInfo(
                genesisParameters: GenesisParameters(
                    nodeConfigFilePath: cardanoConfig.string
                ),
                kesCounterFile: kesCounterFile,
                byronToShelleyEpochTransition: Int(config.byronToShelleyEpoch)
            )

            spacedPrint("Issue a new node operational certificate with the number \(.primary("\(issueCounter.counterValue)")), using KES-vKey \(pathComponent(kesVkeyFile.string)) and Cold-sKey \(pathComponent(poolSKey.string))")

            // The certificate and the raised counter are made in a private folder and only take
            // their place once both are complete and the chain accepts the number.
            let folder = try DecryptedKeyFolder()
            defer { folder.remove() }
            let newOpcert = FilePath(folder.path).appending(opcert.lastComponent!)
            let newCounter = try folder.write(
                issueCounter.toTextEnvelope() ?? "",
                name: "cold.counter"
            )

            let skey = try await TextEnvelope.load(from: poolSKey)

            if skey.keyGenType == .cli || skey.keyGenType == .enc {

                spacedPrint("Generating a new opcert from a cli signing key \(pathComponent(poolSKey.string))")

                // The key is already decrypted in memory; it never goes back to disk, except for
                // cardano-cli.
                let skeyJSON = try EncryptedKeyUtils.envelopeJSON(skey)

                switch tool {
                    case .cardanoCLI:
                        let cli = try await CardanoCLI(
                            configuration: config.toSwiftCardanoUtilsConfig()
                        )

                        try await EncryptedKeyUtils.withDecryptedKeyFile(skeyJSON, name: "cold.skey") { coldSKeyFile in
                            let _ = try await cli.node.issueOpCert(
                                kesVerificationKeyFile: kesVkeyFile.string,
                                coldSigningKeyFile: coldSKeyFile.string,
                                operationalCertificateIssueCounterFile: newCounter.string,
                                kesPeriod: kesExpire.currentKESPeriod,
                                outFile: newOpcert.string
                            )
                        }

                    default:
                        var raisedCounter = issueCounter
                        let operationalCertificate = try OperationalCertificate.issue(
                            kesVerificationKey: KESVerificationKey.load(from: kesVkeyFile.string),
                            coldSigningKey: StakePoolSigningKey.fromTextEnvelope(skeyJSON),
                            operationalCertificateIssueCounter: &raisedCounter,
                            kesPeriod: UInt64(kesExpire.currentKESPeriod)
                        )

                        try operationalCertificate.save(to: newOpcert.string)
                        try raisedCounter.save(to: newCounter.string, overwrite: true)
                }

            }
            else if skey.keyGenType == .hw {
                let confirm = noora.yesOrNoChoicePrompt(
                    title: "Confirm Hardware Wallet Key",
                    question: "Generating the new opcert from a local Hardware-Wallet keyfile \(pathComponent(poolSKey.string)), continue?",
                    defaultAnswer: true,
                )

                if confirm {

                    let hwcli = try await CardanoHWCLI(
                        configuration: config.toSwiftCardanoUtilsConfig()
                    )

                    _ = try await hwcli.startHardwareWallet()

                    let _ = try await hwcli.node.issueOpCert(
                        kesVerificationKeyFile: kesVkeyFile,
                        kesPeriod: UInt64(kesExpire.currentKESPeriod),
                        operationalCertificateIssueCounterFile: newCounter,
                        hwSigningFile: poolSKey,
                        outFile: newOpcert
                    )
                    spacedPrint("\(.primary("DONE"))")
                } else {
                    noora.warning(
                        .alert(
                            "ABORT - Opcert Generation aborted..."
                        )
                    )
                    throw ExitCode.failure

                }
            }
            else {
                noora.error(
                    .alert(
                        "Unsupported key generation method."
                    )
                )
                throw ExitCode.failure
            }

            // Whatever tool made them, the certificate must carry the number and the counter
            // file must have moved on by one.
            let issued = try OperationalCertificate.load(from: newOpcert.string)
            let raisedCounter = try OperationalCertificateIssueCounter.load(from: newCounter.string)
            guard issued.sequenceNumber == UInt64(issueCounter.counterValue),
                  raisedCounter.counterValue == issueCounter.counterValue + 1,
                  raisedCounter.coldVerificationKey == issueCounter.coldVerificationKey else {
                noora.error(.alert(
                    "The new certificate has the number \(issued.sequenceNumber) and its counter file says \(raisedCounter.counterValue); expected \(issueCounter.counterValue) and \(issueCounter.counterValue + 1).",
                    takeaways: ["The certificate was discarded and the counter file was not changed."]
                ))
                throw ExitCode.failure
            }

            spacedPrint("\(.primary("Ok"))")

            if config.mode != .offline {
                // check the opcert file against the current chain status to use the right OpCertCounter value
                spacedPrint(
                    "Checking operational certificate \(.primary("\(opcert.string)")) for the right OpCertCounter ... "
                )

                try OpCertCounter.requireValid(
                    try await OpCertUtils.checkLocalOpCert(
                        config: config,
                        opCertFile: newOpcert,
                        which: .next
                    ),
                    counter: issueCounter,
                    file: nodeCounter,
                    poolName: poolName!
                )
            }

            try OpCertCounter.store(
                certificate: Data(contentsOf: URL(fileURLWithPath: newOpcert.string)),
                at: opcert,
                counter: raisedCounter,
                at: nodeCounter
            )
            try await FileUtils.dumpLockedJSONFile(kesExpireJson, data: kesExpire.toDictionary())

            formatPrint("Node operational certificate: \(.primary("\(opcert.string)"))")
            try await FileUtils.displayJSONFile(opcert)
            
            formatPrint("Updated Operational Certificate Issue Counter: \(.primary("\(nodeCounter.string)"))")
            try await FileUtils.displayFile(nodeCounter)
            
            formatPrint("Updated Expire date json: \(.primary("\(kesExpireJson.string)"))")
            try await FileUtils.displayFile(kesExpireJson)
            
            nextKESNumber = String(format: "%03d", Int(nextKESNumber)! + 1)
            try await FileUtils.dumpLockedFile(kesCounterNextFile, data: nextKESNumber)
            
            formatPrint("Updated KES-Next-Counter: \(.primary("\(kesCounterNextFile.string)"))")
            try await FileUtils.displayFile(kesCounterNextFile)
            
            let kesSKey = FileUtils.absolutePath(
                "\(poolName!).kes-\(latestKESNumber).skey"
            )
            spacedPrint("New \(.primary("\(opcert.string)")) and \(.primary("\(kesSKey.string)")) files ready for upload to the server.")
            
            if config.mode == .offline {
                noora.warning(
                    .alert(
                        "This was generated in Offline-Mode, please verify the new OpCertCounter on an Online-Machine.",
                        takeaway: "Verify using \(.command("scm query kes-period-info \(opcert.string) -w next"))."
                    )
                )
            }
        }
    }
}
