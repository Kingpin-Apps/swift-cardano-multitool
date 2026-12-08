import Testing
import Foundation
import ArgumentParser
@testable import SwiftCardanoMultitool

@Suite("PasswordUtils.getDecryptionPassword", .serialized)
struct DecryptionPasswordTests {

    static let envKey = Environment.decryptPassword.rawValue

    /// Run `body` with CARDANO_MULTITOOL_DECRYPT_PASSWORD set, restoring it afterwards. Holds the
    /// lock other suites that set the variable share.
    func withEnvPassword(_ value: String?, _ body: () async throws -> Void) async rethrows {
        try await DecryptPasswordEnvironment.with(value, body)
    }

    @Test("uses the environment password when it is set and strong")
    func usesEnvironmentPassword() async throws {
        try await withEnvPassword("Str0ng!Passw0rd#2026") {
            let (password, fromEnvironment) = try await PasswordUtils.getDecryptionPassword(
                prompt: "unused"
            )
            #expect(password == "Str0ng!Passw0rd#2026")
            #expect(fromEnvironment == true)
        }
    }

    @Test("rejects a weak environment password instead of falling back to a prompt")
    func rejectsWeakEnvironmentPassword() async throws {
        await withEnvPassword("short") {
            // Assert the specific error: a fallthrough to the interactive prompt would also
            // throw in a non-TTY test process, which would pass a looser expectation.
            await #expect(throws: ExitCode.validationFailure) {
                _ = try await PasswordUtils.getDecryptionPassword(prompt: "unused")
            }
        }
    }

    @Test("an empty environment value is treated as set and rejected")
    func rejectsEmptyEnvironmentPassword() async throws {
        await withEnvPassword("") {
            // Assert the specific error: a fallthrough to the interactive prompt would also
            // throw in a non-TTY test process, which would pass a looser expectation.
            await #expect(throws: ExitCode.validationFailure) {
                _ = try await PasswordUtils.getDecryptionPassword(prompt: "unused")
            }
        }
    }

    // In this serialized suite because it shares CARDANO_MULTITOOL_DECRYPT_PASSWORD.
    @Test("--decrypt-password sets the variable for every command that decrypts")
    func flagSetsVariable() async throws {
        let commands: [(String, () throws -> Void)] = [
            ("protect decrypt", { _ = try ProtectMainCommand.Decrypt.parse(["--decrypt-password", "Str0ng!Passw0rd#2026"]) }),
            ("node-operational-certificate", { _ = try GenerateMainCommand.NodeOperationalCertificate.parse(["--decrypt-password", "Str0ng!Passw0rd#2026"]) }),
            ("asset-meta", { _ = try GenerateMainCommand.AssetMeta.parse(["--decrypt-password", "Str0ng!Passw0rd#2026"]) }),
            ("key-rotation", { _ = try GenerateMainCommand.KeyRotation.parse(["--decrypt-password", "Str0ng!Passw0rd#2026"]) }),
        ]
        for (name, parse) in commands {
            await withEnvPassword("Inherited!Passw0rd1") {
                try? parse()
                #expect(Environment.get(.decryptPassword) == "Str0ng!Passw0rd#2026", "\(name)")
            }
        }
    }
}
