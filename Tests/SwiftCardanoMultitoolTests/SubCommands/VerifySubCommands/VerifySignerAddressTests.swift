import ArgumentParser
import Foundation
import SwiftCardanoCore
import SwiftCardanoSigner
import SystemPackage
import Testing
@testable import SwiftCardanoMultitool

@Suite("The signer of a message")
struct VerifySignerAddressTests {

    @Test("a valid signature by another address than the expected one fails")
    func expectedAddress() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let key = try SigningKey(payload: Data(repeating: 7, count: 32))
        let signed = try Signer.CIP8.sign(
            payload: Data("hello".utf8), signingKey: .signingKey(key), attachCoseKey: false, network: .preview)
        let signer = try Signer.CIP8.verify(signed).signingAddress.description
        let other = "addr_test1vz2fxv2umyhttkxyxp8x0dlpdt3k6cwng5pxj3jhsydzerspjrlsz"

        func verify(_ output: String, _ extra: [String]) async throws {
            var command = try VerifyMainCommand.VerifyCIP8.parse(
                ["--cose-sign1", signed.signature, "--out-file", folder.path(output).string]
                    + (signed.key.map { ["--cose-key", $0] } ?? []) + extra)
            try await command.run()
        }

        try await verify("any", [])
        #expect(try folder.text("any") == "true")
        try await verify("same", ["--address", signer])
        #expect(try folder.text("same") == "true")
        await #expect(throws: ExitCode.failure) { try await verify("other", ["--address", other]) }
        #expect(try folder.text("other") == "false")
        try await verify("json", ["--json"])
        #expect(try folder.text("json").contains(signer))
    }
}
