import Testing
import Foundation
import ArgumentParser
import SystemPackage
@testable import SwiftCardanoMultitool

@Suite("PasswordUtils.getEncryptionPassword and --encrypt-password", .serialized)
struct EncryptionPasswordTests {

    static let envKey = Environment.encryptPassword.rawValue
    static let strong = "Str0ng!Passw0rd#2026"

    /// Run `body` with CARDANO_MULTITOOL_ENCRYPT_PASSWORD set (or unset), restoring it afterwards.
    func withEnvPassword(_ value: String?, _ body: () async throws -> Void) async rethrows {
        let previous = ProcessInfo.processInfo.environment[Self.envKey]
        if let value {
            setenv(Self.envKey, value, 1)
        } else {
            unsetenv(Self.envKey)
        }
        defer {
            if let previous { setenv(Self.envKey, previous, 1) } else { unsetenv(Self.envKey) }
        }
        try await body()
    }

    @Test("uses the environment password when it is set and strong")
    func usesEnvironmentPassword() async throws {
        try await withEnvPassword(Self.strong) {
            let password = try await PasswordUtils.getEncryptionPassword(prompt: "unused")
            #expect(password == Self.strong)
        }
    }

    @Test("rejects a weak environment password instead of falling back to a prompt")
    func rejectsWeakEnvironmentPassword() async throws {
        await withEnvPassword("short") {
            // A fallthrough to the interactive prompt would also throw in a non-TTY test
            // process, so assert the specific error.
            await #expect(throws: ExitCode.validationFailure) {
                _ = try await PasswordUtils.getEncryptionPassword(prompt: "unused")
            }
        }
    }

    @Test("an empty environment value is treated as set and rejected")
    func rejectsEmptyEnvironmentPassword() async throws {
        await withEnvPassword("") {
            await #expect(throws: ExitCode.validationFailure) {
                _ = try await PasswordUtils.getEncryptionPassword(prompt: "unused")
            }
        }
    }

    @Test("a rejected environment password deletes the cleanup files")
    func rejectedPasswordCleansUp() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("scm-enc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let vkey = dir.appendingPathComponent("test.payment.vkey")
        try Data("{}".utf8).write(to: vkey)

        await withEnvPassword("weak") {
            await #expect(throws: ExitCode.validationFailure) {
                _ = try await PasswordUtils.getEncryptionPassword(
                    prompt: "unused",
                    cleanup: [FilePath(vkey.path)]
                )
            }
        }
        #expect(!FileManager.default.fileExists(atPath: vkey.path))
    }

    @Test("--encrypt-password sets the variable while the command is parsed")
    func flagSetsVariable() async throws {
        await withEnvPassword(nil) {
            _ = try? GenerateMainCommand.PaymentAndStakeAddress.parse(
                ["--encrypt-password", Self.strong]
            )
            #expect(Environment.get(.encryptPassword) == Self.strong)
        }
    }

    @Test("--encrypt-password overrides an inherited variable")
    func flagOverridesVariable() async throws {
        await withEnvPassword("Inherited!Passw0rd1") {
            _ = try? ProtectMainCommand.Encrypt.parse(["--encrypt-password", Self.strong])
            #expect(Environment.get(.encryptPassword) == Self.strong)
        }
    }

    @Test("without the flag an inherited variable is left alone")
    func noFlagKeepsVariable() async throws {
        await withEnvPassword("Inherited!Passw0rd1") {
            _ = try? GenerateMainCommand.NodeKESKeys.parse([])
            #expect(Environment.get(.encryptPassword) == "Inherited!Passw0rd1")
        }
    }
}
