import Foundation
import ArgumentParser
import Noora
import SystemPackage
import SwiftCardanoCore
import SwiftCardanoUtils

extension ProtectMainCommand {
    
    struct Encrypt: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Encrypt your SKEY-Files with a password."
        )
        
        @OptionGroup var encryptPasswordOptions: SharedEncryptPasswordOptions

        @Option(name: .shortAndLong, help: "The name of the file to encrypt.")
        var fileName: FilePath? = nil

        @Flag(
            name: [.customShort("y"), .long],
            help: """
                Answer yes to every confirmation. Combined with --encrypt-password (or \
                \(Environment.encryptPassword.rawValue)) and --file-name this lets \
                'protect encrypt' run without a terminal.
                """
        )
        var yes: Bool = false

        mutating func validate() throws {}
        
        mutating func wizard() async throws {
            fileName = try filePathPrompt(
                title: "Signing Key Files",
                question: "Select the .skey file to encrypt.",
                fileMatches: { $0.hasSuffix(".skey") || $0.hasSuffix(".json") }
            )
        }
        
        mutating func run() async throws {
            // Without a terminal every input must come from the command line: --yes for the
            // confirmations, the flag or environment for the password and --file-name for the file.
            if !isInteractiveSession() {
                var missing: [TerminalText] = []
                if !yes {
                    missing.append("Pass --yes to answer the confirmations, which otherwise need a terminal.")
                }
                if Environment.get(.encryptPassword) == nil {
                    missing.append(
                        "Pass --encrypt-password or set \(Environment.encryptPassword.rawValue) to supply the password."
                    )
                }
                if fileName == nil {
                    missing.append("Pass --file-name, since the file cannot be chosen interactively.")
                }

                if !missing.isEmpty {
                    missing.append(
                        "Or run it in an interactive shell and make sure CARDANO_MULTITOOL_SKIP_PROMPT is not set."
                    )
                    noora.error(.alert(
                        "'protect encrypt' requires an interactive terminal, or enough input to run without one.",
                        takeaways: missing
                    ))
                    throw ExitCode.validationFailure
                }
            }

            if fileName == nil {
                try await self.wizard()
            }

            guard let fileName = fileName else {
                noora.error(.alert("File name is required."))
                throw ExitCode.failure
            }
            
            print(noora.format(
                "SKEY-File that will be encrypted: \(.primary(fileName.string))\n"
            ))
            
            // Read the file as stored: TextEnvelope.load(from:) would transparently
            // decrypt it, and the guard below needs the on-disc state.
            var skey = try TextEnvelope.loadRaw(from: fileName)
            
            if skey.isEncrypted {
                noora.error(.alert("The provided SKEY-File is already encrypted."))
                throw ExitCode.validationFailure
            }
            
            // Encrypting replaces the file, so a second name would still hold the plain key.
            let names = try FileUtils.linkCount(fileName)
            guard names == 1 else {
                noora.error(.alert(
                    "The SKEY-File has \(names) names (hard links), and the others would keep the unencrypted key.",
                    takeaways: [
                        "Delete the other names of \(.primary(fileName.string)) and try again.",
                        "\(.command("find <folder> -samefile \(fileName.string)")) lists them."
                    ]
                ))
                throw ExitCode.validationFailure
            }

            let confirm = yes || noora.yesOrNoChoicePrompt(
                title: "Confirmation",
                question: "Is this correct, continue?",
                defaultAnswer: false,
                description: "Please confirm to proceed with encryption."
            )
            
            if !confirm {
                noora.info("Aborting as per user request.")
                throw ExitCode.success
            }
            
            let password = try await PasswordUtils.getEncryptionPassword(
                prompt: "\(.secondary("Please provide a strong password (min. 10 chars, uppercase, lowercase, specialchars) for the encryption ... (empty to abort)"))"
            )
            
            _ = try await noora.progressStep(
                message: "Encrypting the cborHex...",
                successMessage: "Key encrypted successfully.",
                errorMessage: "Failed to encrypt key.",
                showSpinner: true
            ) { updateMessage in
                try await skey.encrypt(with: password)
                return
            }
            
            print(noora.format(
                "Encrypted SKEY-File will look like:\n"
            ))
            try noora.json(skey)
            
            let saveFile = yes || noora.yesOrNoChoicePrompt(
                title: "Save File",
                question: "Write encrypted SKEY-File to disc?",
                defaultAnswer: false,
                description: "Please confirm to save the encrypted file."
            )
            
            if saveFile == false {
                noora.info("Aborting, not saving the encrypted file.")
                throw ExitCode.success
            }
            
            spacedPrint("Writing the file \(.primary(fileName.string)) to disc ... ")
            
            let data = try JSONEncoder().encode(skey)
            
            let savedSKey: String
            do {
                try await FileUtils.dumpLockedFile(fileName, data: data.toString)
                savedSKey = try await FileUtils.loadLockedFile(fileName)
                // Read it back through the name the user gave, link or not.
                let saved = try TextEnvelope.loadRaw(from: fileName)
                guard saved == skey else {
                    throw SwiftCardanoMultitoolError.operationError("the file does not hold the encrypted key")
                }
            } catch {
                noora.error(.alert(
                    "Failed to save the encrypted SKEY-File to disc: \(error.localizedDescription)",
                    takeaways: [
                        "Please ensure that you have the necessary permissions to write to the specified location.",
                        "Verify that the file path is correct and accessible.",
                        "Your original SKEY-File was not changed, unless another program replaced it."
                    ]
                ))
                throw ExitCode.failure
            }
            
            noora.success(.alert("Encrypted SKEY-File saved successfully to disc at \(.primary(fileName.string))."))
            try noora.json(savedSKey)
        }
    }
}
