import Testing
import Foundation
import ArgumentParser
import SystemPackage
import SwiftCardanoCore
@testable import SwiftCardanoMultitool

/// Signing with encrypted keys. These live in the serialized decryption-password suite because
/// they set `CARDANO_MULTITOOL_DECRYPT_PASSWORD`.
extension DecryptionPasswordTests {

    static let keyPassword = "Str0ng!Passw0rd#2026"

    /// A folder holding a fresh payment key pair: `plain.skey`, `enc.skey` (the same key,
    /// encrypted) and `enc.vkey`.
    struct KeyFolder {
        let url: URL
        let plain: FilePath
        let encrypted: FilePath
        let vkey: FilePath
        let signingKeyJSON: String

        static func make() async throws -> KeyFolder {
            let url = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("scm-enc-keys-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)

            let pair = try PaymentKeyPair.generate()
            let json = try pair.signingKey.toTextEnvelope()!
            let plain = FilePath(url.appendingPathComponent("plain.skey").path)
            try json.write(toFile: plain.string, atomically: true, encoding: .utf8)

            var envelope = try JSONDecoder().decode(TextEnvelope.self, from: Data(json.utf8))
            try await envelope.encrypt(with: DecryptionPasswordTests.keyPassword)
            let encrypted = FilePath(url.appendingPathComponent("enc.skey").path)
            try envelope.save(to: encrypted.string)

            let vkey = FilePath(url.appendingPathComponent("enc.vkey").path)
            try pair.verificationKey.save(to: vkey.string)

            return KeyFolder(url: url, plain: plain, encrypted: encrypted, vkey: vkey, signingKeyJSON: json)
        }

        func remove() { try? FileManager.default.removeItem(at: url) }
    }

    @Test("an encrypted signing key loads as the same key as its plaintext", .enabled(if: gpgIsAvailable()))
    func signingKeyDecrypts() async throws {
        let keys = try await KeyFolder.make()
        defer { keys.remove() }

        try await withEnvPassword(Self.keyPassword) {
            let fromEncrypted = try await EncryptedKeyUtils.signingKey(at: keys.encrypted)
            let fromPlain = try SigningKeyType.load(from: keys.plain.string)
            #expect(fromEncrypted == fromPlain)

            let typed = try await EncryptedKeyUtils.load(PaymentSigningKey.self, from: keys.encrypted)
            #expect(typed.payload == (try PaymentSigningKey.load(from: keys.plain.string)).payload)

            let resolved = try await SignerUtils.resolveSecretKey(keys.encrypted.string)
            #expect(resolved == fromPlain)
        }
    }

    @Test("a wrong password from the environment fails instead of prompting", .enabled(if: gpgIsAvailable()))
    func wrongPasswordFails() async throws {
        let keys = try await KeyFolder.make()
        defer { keys.remove() }

        await withEnvPassword("Wr0ng!Passw0rd#2026") {
            await #expect(throws: ExitCode.failure) {
                _ = try await EncryptedKeyUtils.signingKey(at: keys.encrypted)
            }
        }
    }

    @Test("cardano-cli gets plain keys as absolute paths and encrypted keys as a short-lived private file", .enabled(if: gpgIsAvailable()))
    func cliPathsUsePrivateFiles() async throws {
        let keys = try await KeyFolder.make()
        defer { keys.remove() }

        try await withEnvPassword(Self.keyPassword) {
            var keyFolder = ""
            try await EncryptedKeyUtils.withCLIReadablePaths([keys.plain, keys.encrypted]) { paths in
                #expect(paths[0] == keys.plain)

                let decrypted = paths[1]
                keyFolder = decrypted.removingLastComponent().string
                let folderMode = try FileManager.default.attributesOfItem(atPath: keyFolder)[.posixPermissions] as? Int
                let fileMode = try FileManager.default.attributesOfItem(atPath: decrypted.string)[.posixPermissions] as? Int
                #expect(folderMode == 0o700)
                #expect(fileMode == 0o600)

                // cardano-cli can load it as the same signing key as the plaintext.
                let key = try SigningKeyType.load(from: decrypted.string)
                #expect(key == (try SigningKeyType.load(from: keys.plain.string)))
            }
            #expect(!FileManager.default.fileExists(atPath: keyFolder), "the decrypted key is deleted afterwards")
        }
    }

    @Test("the decrypted key is deleted even when the cardano-cli call fails", .enabled(if: gpgIsAvailable()))
    func decryptedKeyDeletedOnError() async throws {
        struct CLIFailed: Error {}
        let keys = try await KeyFolder.make()
        defer { keys.remove() }

        try await withEnvPassword(Self.keyPassword) {
            var keyFolder = ""
            await #expect(throws: CLIFailed.self) {
                try await EncryptedKeyUtils.withCLIReadablePath(keys.encrypted) { path in
                    keyFolder = path.removingLastComponent().string
                    throw CLIFailed()
                }
            }
            #expect(!keyFolder.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: keyFolder))
        }
    }

    @Test("folders left by a killed scm are swept on the next run")
    func abandonedFoldersAreSwept() throws {
        let tmp = FileManager.default.temporaryDirectory
        // PID 1 always exists, so pick one that does not: 2^22 is above macOS and Linux limits.
        let deadPid = 4_194_304
        let abandoned = tmp.appendingPathComponent("\(DecryptedKeyFolder.prefix)\(deadPid)-\(UUID().uuidString)")
        let live = tmp.appendingPathComponent("\(DecryptedKeyFolder.prefix)1-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: abandoned, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: live, withIntermediateDirectories: false)
        defer {
            try? FileManager.default.removeItem(at: abandoned)
            try? FileManager.default.removeItem(at: live)
        }

        DecryptedKeyFolder.removeAbandoned()

        #expect(!FileManager.default.fileExists(atPath: abandoned.path))
        #expect(FileManager.default.fileExists(atPath: live.path), "a running process keeps its folder")
    }

    @Test("a decrypted key file is private and is gone after use")
    func decryptedFolderIsPrivate() throws {
        let folder = try DecryptedKeyFolder()
        let file = try folder.write("secret", name: "key.skey")
        let mode = try FileManager.default.attributesOfItem(atPath: file.string)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
        #expect(throws: SwiftCardanoMultitoolError.self) { _ = try folder.write("again", name: "key.skey") }
        folder.remove()
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test("plain keys never need a password or a copy")
    func plainKeysPassThrough() async throws {
        let keys = try await KeyFolder.make()
        defer { keys.remove() }

        try await withEnvPassword(nil) {
            _ = try await EncryptedKeyUtils.signingKey(at: keys.plain)
            try await EncryptedKeyUtils.withCLIReadablePath(keys.plain) { path in
                #expect(path == keys.plain)
            }
        }
    }

    @Test("an ID can come from the .vkey beside an encrypted .skey", .enabled(if: gpgIsAvailable()))
    func verificationKeyBesideEncrypted() async throws {
        let keys = try await KeyFolder.make()
        defer { keys.remove() }

        #expect(EncryptedKeyUtils.verificationKeyBesideEncrypted(keys.encrypted) == keys.vkey)
        #expect(EncryptedKeyUtils.verificationKeyBesideEncrypted(keys.plain) == nil, "plain keys are read directly")

        try FileManager.default.removeItem(atPath: keys.vkey.string)
        #expect(EncryptedKeyUtils.verificationKeyBesideEncrypted(keys.encrypted) == nil)
    }

    @Test("--decrypt-password reaches every transaction-sending command through the shared options")
    func flagOnTransactionCommands() async throws {
        let parses: [(String, () throws -> Void)] = [
            ("send ada", { _ = try SendMainCommand.Ada.parse(["--decrypt-password", Self.keyPassword]) }),
            ("transaction sign", { _ = try TransactionMainCommand.Sign.parse(["--decrypt-password", Self.keyPassword]) }),
            ("transaction witness", { _ = try TransactionMainCommand.Witness.parse(["--decrypt-password", Self.keyPassword]) }),
            ("sign cip8", { _ = try SignMainCommand.SignCIP8.parse(["--decrypt-password", Self.keyPassword]) }),
        ]
        for (name, parse) in parses {
            await withEnvPassword(nil) {
                try? parse()
                #expect(Environment.get(.decryptPassword) == Self.keyPassword, "\(name)")
            }
        }
    }
}
