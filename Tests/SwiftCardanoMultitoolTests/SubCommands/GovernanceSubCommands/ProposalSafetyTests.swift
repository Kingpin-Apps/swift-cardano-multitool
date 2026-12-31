import ArgumentParser
import Foundation
import SwiftCardanoChain
import SwiftCardanoCore
import SystemPackage
import Testing

@testable import SwiftCardanoMultitool

/// What the governance commands check and show before they build a transaction.
@Suite("Proposal safety")
struct ProposalSafetyTests {
    private let document = Data(#"{"body":{"title":"x"}}"#.utf8)

    private func stake(_ byte: UInt8) throws -> Address {
        try Address(
            stakingPart: .verificationKeyHash(VerificationKeyHash(payload: Data(repeating: byte, count: 28))),
            network: .mainnet
        )
    }

    private func context(payer: Address) throws -> MockChainContext {
        let params = try TestFixtures.sampleProtocolParameters()
        let context = MockChainContext(name: "Mock", networkId: .mainnet)
        let utxo = try ChainFixtures.makeUTxO(address: payer, coin: 300_000_000_000)
        context.stubProtocolParameters = { params }
        context.stubEpoch = { 100 }
        context.stubEra = { .conway }
        context.stubLastBlockSlot = { 1000 }
        context.stubUtxos = { _ in [utxo] }
        return context
    }

    private func run(_ command: some AsyncParsableCommand, in folder: URL, payer: Address) async throws {
        try await WorkingDirectory.withCurrent(folder.path) {
            try await Configs.$override.withValue(TestConfigs.make(network: .mainnet)) {
                try await Contexts.$override.withValue(try context(payer: payer)) {
                    var command = command
                    try await command.run()
                }
            }
        }
    }

    private func createInfo(url: String, hash: String, extra: [String] = [], in folder: URL) async throws {
        let payer = try ChainFixtures.makeAddress()
        let command = try GovernanceMainCommand.InfoAction.parse([
            "--anchor-url", url, "--anchor-hash", hash,
            "--deposit-return-stake-address", try stake(0x11).toBech32(), "--deposit", "1000000",
            "--fee-payment-address", try payer.toBech32(),
            "--generate-only", "--action-out-file", folder.appendingPathComponent("x.action").path,
        ] + extra)
        try await run(command, in: folder, payer: payer)
    }

    @Test("an action whose anchor does not match is not written, unless the check is skipped")
    func createChecksAnchor() async throws {
        let server = try LoopbackServer(body: document)
        defer { server.stop() }
        let zero = String(repeating: "00", count: 32)
        try await withTemporaryFolder { folder in
            let file = folder.appendingPathComponent("x.action").path
            await #expect(throws: (any Error).self) {
                try await createInfo(url: server.url(), hash: zero, extra: ["--allow-private-hosts"], in: folder)
            }
            await #expect(throws: (any Error).self) {
                try await createInfo(url: server.url(), hash: try HashUtils.anchorDataHash(document), in: folder)
            }
            #expect(!FileManager.default.fileExists(atPath: file))

            try await createInfo(url: server.url(), hash: try HashUtils.anchorDataHash(document), extra: ["--allow-private-hosts"], in: folder)
            #expect(FileManager.default.fileExists(atPath: file))
            try await createInfo(url: server.url(), hash: zero, extra: ["--skip-anchor-verify"], in: folder)
            #expect(try ProposalProcedure.load(from: file).anchor.anchorDataHash.payload == Data(repeating: 0, count: 32))
        }
    }

    private func proposal(deposit: UInt64 = 100_000_000_000, action: GovAction? = nil, url: String = "https://example.com/a", hash: Data? = nil) throws -> ProposalProcedure {
        let treasury = GovAction.treasuryWithdrawalsAction(TreasuryWithdrawalsAction(
            withdrawals: [RewardAccount(try stake(0x66).toBytes()): 5_000_000_000_000],
            policyHash: nil
        ))
        return try ProposalProcedure(
            deposit: deposit,
            rewardAccount: RewardAccount(try stake(0x77).toBytes()),
            govAction: action ?? treasury,
            anchor: Anchor(anchorUrl: try Url(url), anchorDataHash: AnchorDataHash(payload: hash ?? Data(repeating: 1, count: 32)))
        )
    }

    private func submit(_ proposals: [ProposalProcedure], extra: [String], in folder: URL) async throws {
        let payer = try ChainFixtures.makeAddress()
        var arguments = ["--fee-payment-address", try payer.toBech32(), "--no-sign"] + extra
        for (index, proposal) in proposals.enumerated() {
            let file = folder.appendingPathComponent("\(index).action").path
            try proposal.save(to: file, overwrite: true)
            arguments += ["--action-file", file]
        }
        try await run(try GovernanceMainCommand.SubmitAction.parse(arguments), in: folder, payer: payer)
    }

    @Test("submit-action checks the anchors of its files, and of a new constitution")
    func submitChecksAnchors() async throws {
        let server = try LoopbackServer(body: document)
        defer { server.stop() }
        let hash = try HashUtils.anchorDataHash(document).hexStringToData
        let previous = GovActionID(transactionID: TransactionId(payload: Data(repeating: 1, count: 32)), govActionIndex: 0)
        let constitution = GovAction.newConstitution(NewConstitution(id: previous, constitution: Constitution(
            anchor: Anchor(anchorUrl: try Url(server.url("/constitution")), anchorDataHash: AnchorDataHash(payload: hash)),
            scriptHash: nil
        )))
        try await withTemporaryFolder { folder in
            func transactions() throws -> [String] {
                try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".tx") }
            }
            await #expect(throws: (any Error).self) {
                try await submit([try proposal(url: server.url())], extra: ["--allow-private-hosts"], in: folder)
            }
            await #expect(throws: (any Error).self) {
                try await submit([try proposal(action: constitution, url: server.url(), hash: hash)], extra: ["--allow-private-hosts"], in: folder)
            }
            #expect(server.hits.contains("/constitution"))
            #expect(try transactions().isEmpty)

            try await submit([try proposal(url: server.url(), hash: hash)], extra: ["--allow-private-hosts"], in: folder)
            #expect(try !transactions().isEmpty)
        }
    }

    @Test("deposits that add up to more than fits are an error, not a crash")
    func depositOverflow() async throws {
        try await withTemporaryFolder { folder in
            for deposits in [[UInt64.max, 1], [UInt64.max]] {
                await #expect(throws: (any Error).self) {
                    try await submit(try deposits.map { try proposal(deposit: $0) }, extra: ["--skip-anchor-verify"], in: folder)
                }
            }
        }
    }

    @Test("a proposal is shown with its type, recipients, amounts, return address and anchor")
    func shownInFull() throws {
        let text = try proposalText(try proposal(url: "https://example.com/a\u{1b}[2K"), title: "a.action", colored: false)
        #expect(text.contains("Treasury Withdrawals"))
        #expect(text.contains(try stake(0x66).toBech32()))
        #expect(text.contains(try stake(0x77).toBech32()))
        #expect(text.contains("5000000000000") || text.contains("5,000,000"))
        #expect(text.contains("https://example.com/a\\u{1b}[2K"))
        #expect(text.contains(String(repeating: "01", count: 32)))
    }

    @Test("a deposit returns to the payer only when it goes to the stake key of the paying address")
    func depositReturn() throws {
        let key = StakingPart.verificationKeyHash(VerificationKeyHash(payload: Data(repeating: 0x11, count: 28)))
        let payment = PaymentPart.verificationKeyHash(VerificationKeyHash(payload: Data(repeating: 0x22, count: 28)))
        let payer = try Address(paymentPart: payment, stakingPart: key, network: .mainnet)
        let own = RewardAccount(try stake(0x11).toBytes())
        #expect(depositReturnsToPayer(own, payer: payer))
        #expect(!depositReturnsToPayer(RewardAccount(try stake(0x12).toBytes()), payer: payer))
        #expect(!depositReturnsToPayer(own, payer: try Address(paymentPart: payment, network: .mainnet)))
        #expect(!depositReturnsToPayer(own, payer: nil))
    }

    @Test("an address or committee member that is named twice is an error")
    func duplicates() throws {
        let address = try stake(0x22)
        let entries = try [100, 200].map {
            TreasuryWithdrawalEntry(stakeAddressBech32: try address.toBech32(), stakeAddress: address, amount: $0)
        }
        #expect(throws: ValidationError.self) {
            try buildGovAction(payload: .treasuryWithdrawal(withdrawals: entries, guardrailsScriptHash: nil))
        }
        _ = try buildGovAction(payload: .treasuryWithdrawal(withdrawals: [entries[0]], guardrailsScriptHash: nil))

        let (member, hex) = try parseColdCredential(String(repeating: "ab", count: 28), isScript: false)
        let addition = CommitteeAddition(credential: member, termEpoch: 500, hashHex: hex, isScriptHash: false)
        let half = UnitInterval(numerator: 1, denominator: 2)
        for (additions, removals) in [([addition, addition], []), ([], [member, member]), ([addition], [member])] {
            #expect(throws: ValidationError.self) {
                try checkPayloadTargets(.updateCommittee(prevActionID: nil, threshold: half, additions: additions, removals: removals))
            }
        }
        try checkPayloadTargets(.updateCommittee(prevActionID: nil, threshold: half, additions: [addition], removals: []))
    }
}
