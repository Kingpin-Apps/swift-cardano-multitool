import ArgumentParser
import Foundation
import Noora
import SwiftCardanoCore
import SwiftCardanoSigner
import SwiftMnemonic
import SystemPackage

/// The recovery phrases behind the `scm generate` commands.
enum MnemonicUtils {

    /// The value of `--mnemonics` that asks for the phrase on standard input.
    static let standardInput = "-"

    /// Help text shared by every `--mnemonics` option.
    static let optionHelp: ArgumentHelp = """
        The existing BIP-39 mnemonic phrase to derive the keys from. If omitted, a new phrase is \
        generated and saved. Other users of this computer can see command-line arguments, so prefer \
        '--mnemonics -', which asks for the phrase without showing it, or reads it from standard input.
        """

    /// A recovery phrase, and whether scm has just made it.
    struct Phrase: Equatable {
        let words: [String]
        let isNew: Bool
        var text: String { words.joined(separator: " ") }
    }

    /// Reject a `--mnemonics` value without any words.
    ///
    /// An empty value is usually an unset shell variable. Generating a new wallet in its place
    /// would send funds to keys the user does not expect.
    static func validate(_ supplied: String?) throws {
        guard let supplied else { return }
        if words(in: supplied).isEmpty {
            throw ValidationError(
                "--mnemonics is empty. Pass the mnemonic phrase, or leave the option out to generate a new one."
            )
        }
    }

    /// The phrase to derive keys from: the supplied one, or a new one when none was supplied.
    ///
    /// A new phrase is printed. The caller must also store it, with ``save(_:to:)``.
    static func phrase(
        supplied: String?,
        language: Language,
        wordCount: WordCount
    ) throws -> Phrase {
        try validate(supplied)
        if let supplied {
            let text = supplied == standardInput ? try readPhrase() : supplied
            let words = words(in: text)
            guard !words.isEmpty else {
                throw ValidationError("No mnemonic phrase was entered.")
            }
            print(noora.format("Using the supplied mnemonic phrase (\(.primary("\(words.count)")) words)."))
            return Phrase(words: words, isNew: false)
        }
        let words = try HDWallet.generateMnemonic(language: language, wordCount: wordCount)
        let phrase = Phrase(words: words, isNew: true)
        print(noora.format("Created Mnemonics: \(.primary(phrase.text))"))
        return phrase
    }

    /// Store `phrase` in a new file that only its owner can read.
    static func save(_ phrase: Phrase, to path: FilePath) throws {
        do {
            try FileUtils.createSecretFile(path, data: Data(phrase.text.utf8), mode: 0o400)
        } catch {
            noora.error(.alert(
                "Could not write the mnemonics: \(error.localizedDescription)",
                takeaways: ["Make sure you have write permissions to the file path"]
            ))
            throw ExitCode.failure
        }
        print(noora.format("Mnemonics written to file: \(pathComponent(path.string))"))
    }

    /// Store a derived key pair: the extended signing key (with its chain code) and the plain
    /// verification key.
    static func save<Key: VerificationKeyProtocol>(
        _ bundle: KeyPairBundle,
        verificationKey: Key.Type,
        skey: FilePath,
        vkey: FilePath
    ) throws -> Key {
        let key: Key = try bundle.verificationKey.toNonExtended()
        try bundle.signingKey.save(to: skey.string)
        try key.save(to: vkey.string)
        return key
    }

    private static func words(in text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static func readPhrase() throws -> String {
        if isInteractiveSession() {
            return noora.secureTextPrompt(
                title: "Mnemonic Phrase",
                prompt: "Enter your existing mnemonic phrase:",
                description: "Input is hidden for security."
            ) ?? ""
        }
        return readLine() ?? ""
    }
}
