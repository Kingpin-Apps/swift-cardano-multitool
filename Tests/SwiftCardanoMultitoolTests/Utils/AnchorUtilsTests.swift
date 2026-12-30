import ArgumentParser
import Foundation
import SwiftCardanoCore
import SystemPackage
import Testing

@testable import SwiftCardanoMultitool

@Suite("Anchor verification")
struct AnchorUtilsTests {
    private let document = Data(#"{"body":{"title":"x"}}"#.utf8)

    private func anchor(_ url: String, hash: Data) throws -> Anchor {
        Anchor(anchorUrl: try Url(url), anchorDataHash: AnchorDataHash(payload: hash))
    }

    private func hash(_ data: Data) throws -> Data { try HashUtils.anchorDataHash(data).hexStringToData }

    private func require(_ anchor: Anchor, skip: Bool = false, allowPrivateHosts: Bool = true) async throws {
        try await requireVerifiedAnchor(
            anchor,
            config: TestConfigs.make(network: .preview),
            kind: .governanceAction,
            skip: skip,
            allowPrivateHosts: allowPrivateHosts
        )
    }

    /// Expect an error that names the option to continue.
    private func expectStop(_ anchor: Anchor, allowPrivateHosts: Bool = true) async {
        await #expect {
            try await self.require(anchor, allowPrivateHosts: allowPrivateHosts)
        } throws: { "\($0.localizedDescription)".contains("--skip-anchor-verify") }
    }

    @Test("a document with the anchor's hash passes")
    func matches() async throws {
        let server = try LoopbackServer(body: document)
        defer { server.stop() }
        try await require(anchor(server.url(), hash: hash(document)))
        #expect(server.hits.count == 1)
    }

    @Test("another document, an error status, a missing server and a refused address all stop")
    func stops() async throws {
        let server = try LoopbackServer(["/": .init(body: document), "/error": .init(status: "500 Oops", body: document)])
        defer { server.stop() }
        await expectStop(try anchor(server.url(), hash: Data(repeating: 0, count: 32)))
        await expectStop(try anchor(server.url("/error"), hash: hash(document)))
        await expectStop(try anchor(server.url("/missing"), hash: hash(document)))
        await expectStop(try anchor("http://127.0.0.1:1/", hash: hash(document)))
        await expectStop(try anchor("file:///etc/hosts", hash: hash(document)))
        await expectStop(try anchor(server.url(), hash: hash(document)), allowPrivateHosts: false)
    }

    @Test("--skip-anchor-verify continues without a request, but not with an impossible hash")
    func skip() async throws {
        let server = try LoopbackServer(body: document)
        defer { server.stop() }
        try await require(anchor(server.url(), hash: Data(repeating: 0, count: 32)), skip: true)
        #expect(server.hits.isEmpty)
        await #expect(throws: SwiftCardanoMultitoolError.self) {
            try await require(anchor(server.url(), hash: Data(repeating: 0, count: 31)), skip: true)
        }
    }

    @Test("a query reports the result instead of throwing")
    func queryResult() async throws {
        let server = try LoopbackServer(body: document)
        defer { server.stop() }
        let config = TestConfigs.make(network: .preview)
        let zero = Data(repeating: 0, count: 32)
        let mismatch = try await verifyAnchor(anchor: anchor(server.url(), hash: zero), config: config, allowPrivateHosts: true)
        #expect(mismatch == .mismatch(expected: zero.toHex, computed: try hash(document).toHex))
        let refused = try await verifyAnchor(anchor: anchor(server.url(), hash: zero), config: config)
        guard case .unavailable(let reason) = refused else { Issue.record("not refused"); return }
        #expect(reason.contains("--allow-private-hosts"))
    }

    @Test("a signer that prints more than a pipe holds does not block", .timeLimit(.minutes(1)))
    func largeSignerOutput() async throws {
        try await withTemporaryFolder { folder in
            let signer = folder.appendingPathComponent("cardano-signer")
            try "#!/bin/sh\nhead -c 300000 /dev/zero | tr '\\0' ' '\necho '{}'\n".write(to: signer, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: signer.path)
            var config = TestConfigs.make(network: .preview)
            config.cardano?.signer = SystemPackage.FilePath(signer.path)
            let server = try LoopbackServer(body: document)
            defer { server.stop() }
            let result = try await verifyAnchor(anchor: anchor(server.url(), hash: hash(document)), config: config, allowPrivateHosts: true)
            #expect(result == .matches)
        }
    }

    @Test("every command that puts an anchor on chain has the options")
    func options() throws {
        let flags = ["--skip-anchor-verify", "--allow-private-hosts"]
        #expect(try CertificateMainCommand.RegisterDRepCertificate.parse(flags).anchorOptions.skipAnchorVerify)
        #expect(try CertificateMainCommand.UpdateDRepCertificate.parse(flags).anchorOptions.skipAnchorVerify)
        #expect(try CertificateMainCommand.ResignCommitteeColdCertificate.parse(flags).anchorOptions.skipAnchorVerify)
        #expect(try GovernanceMainCommand.SubmitAction.parse(flags).anchorOptions.fetchOptions.allowPrivateHosts)
        #expect(try GovernanceMainCommand.Vote.parse(flags).anchorOptions.fetchOptions.allowPrivateHosts)
        #expect(try GovernanceMainCommand.InfoAction.parse(flags).actionOptions.fetchOptions.allowPrivateHosts)
    }
}
