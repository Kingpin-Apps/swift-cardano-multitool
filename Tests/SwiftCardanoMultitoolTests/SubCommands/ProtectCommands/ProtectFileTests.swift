import ArgumentParser
import Foundation
import SystemPackage
import Testing
@testable import SwiftCardanoMultitool

/// These set the encryption password, so they share the serialized suite that does.
extension EncryptionPasswordTests {

    private typealias KeyFolder = DecryptionPasswordTests.KeyFolder
    private static let keyPassword = DecryptionPasswordTests.keyPassword

    @Test("encrypting through a link encrypts the real key file", .enabled(if: gpgIsAvailable()))
    func encryptThroughLink() async throws {
        let keys = try await KeyFolder.make()
        defer { keys.remove() }
        let link = FilePath(keys.url.appendingPathComponent("link.skey").path)
        try FileManager.default.createSymbolicLink(atPath: link.string, withDestinationPath: "plain.skey")

        try await withEnvPassword(Self.keyPassword) {
            var encrypt = try ProtectMainCommand.Encrypt.parse(["--yes", "--file-name", link.string])
            try await encrypt.run()
        }

        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.string) == "plain.skey")
        #expect(EncryptedKeyUtils.isEncrypted(keys.plain))
        #expect(try !String(contentsOfFile: keys.plain.string, encoding: .utf8).contains("cborHex"))

        try await DecryptPasswordEnvironment.with(Self.keyPassword) {
            var decrypt = try ProtectMainCommand.Decrypt.parse(["--yes", "--file-name", link.string])
            try await decrypt.run()
        }
        #expect(!EncryptedKeyUtils.isEncrypted(keys.plain))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.string) == "plain.skey")
    }

    @Test("a key with a second name is not encrypted, since that name would keep the plain key", .enabled(if: gpgIsAvailable()))
    func encryptRefusesHardLinks() async throws {
        let keys = try await KeyFolder.make()
        defer { keys.remove() }
        let other = keys.url.appendingPathComponent("other.skey").path
        try FileManager.default.linkItem(atPath: keys.plain.string, toPath: other)

        try await withEnvPassword(Self.keyPassword) {
            var encrypt = try ProtectMainCommand.Encrypt.parse(["--yes", "--file-name", keys.plain.string])
            await #expect(throws: ExitCode.validationFailure) { try await encrypt.run() }
        }
        #expect(!EncryptedKeyUtils.isEncrypted(keys.plain))
    }
}
