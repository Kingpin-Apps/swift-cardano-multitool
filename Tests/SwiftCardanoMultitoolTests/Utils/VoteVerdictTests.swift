import Foundation
import SwiftCardanoChain
import SwiftCardanoCore
import Testing

@testable import SwiftCardanoMultitool

/// An action counts as approved only when that is known.
@Suite("Vote verdicts")
struct VoteVerdictTests {
    private let previous = GovActionID(transactionID: TransactionId(payload: Data(repeating: 1, count: 32)), govActionIndex: 0)
    private let treasury = GovAction.treasuryWithdrawalsAction(TreasuryWithdrawalsAction(withdrawals: [:], policyHash: nil))

    /// A proposal with a yes vote of each of these hot keys.
    private func votes(_ action: GovAction, committeeYes: [UInt8] = []) -> GovActionVotes {
        GovActionVotes(
            govActionId: previous, govAction: action,
            committeeVotes: committeeYes.map { .init(credential: hot($0), vote: .yes) }, dRepVotes: [], stakePoolVotes: [], deposit: 1,
            depositReturnAddr: Data([0xE0]) + Data(repeating: 1, count: 28), anchor: nil,
            proposedIn: nil, expiresAfter: nil, ratifiedEpoch: nil, enactedEpoch: nil, droppedEpoch: nil, expiredEpoch: nil
        )
    }

    private func acceptance(
        _ action: GovAction,
        yes: [UInt8] = [],
        committee: CommitteeStateInfo?,
        stakeKnown: Bool = true
    ) throws -> AcceptanceResult {
        let proposal = votes(action, committeeYes: yes)
        let (drep, spo, cc) = tallyVotes(proposal: proposal, drepDistribution: nil, spoDistribution: nil, committee: committee)
        return computeAcceptance(
            proposal: proposal, drepTally: drep, spoTally: spo, committeeTally: cc,
            pp: try TestFixtures.sampleProtocolParameters(), committee: committee,
            drepStakeKnown: stakeKnown, spoStakeKnown: stakeKnown
        )
    }

    private func hot(_ byte: UInt8) -> CommitteeHotCredential {
        CommitteeHotCredential(credential: .verificationKeyHash(VerificationKeyHash(payload: Data(repeating: byte, count: 28))))
    }

    /// `count` members; member n votes with the hot key `hotKey(n)`.
    private func committee(_ count: Int, status: CommitteeMemberStatus = .active, hotKey: (Int) -> UInt8?) -> CommitteeStateInfo {
        CommitteeStateInfo(
            members: (0..<count).map { index in
                .init(
                    coldCredential: CommitteeColdCredential(credential: .verificationKeyHash(
                        VerificationKeyHash(payload: Data(repeating: UInt8(index + 100), count: 28)))),
                    hotCredential: hotKey(index).map(hot),
                    expiration: 500,
                    status: status
                )
            },
            threshold: UnitInterval(numerator: 2, denominator: 3)
        )
    }

    @Test("without stake or committee state the verdict is unknown, not approval")
    func unknownState() throws {
        let result = try acceptance(treasury, committee: nil, stakeKnown: false)
        #expect(result.drepVerdict == .unknown)
        #expect(result.committeeVerdict == .unknown)
        #expect(result.fullApproval == .unknown)
        let keysHidden = try acceptance(treasury, committee: committee(7) { _ in nil })
        #expect(keysHidden.committeeVerdict == .unknown)
    }

    @Test("a failure decides, even when another part is unknown")
    func combination() {
        #expect(Verdict.all([.pass, .unknown, .fail]) == .fail)
        #expect(Verdict.all([.pass, .unknown]) == .unknown)
        #expect(Verdict.all([.pass, .pass]) == .pass)
        #expect(Verdict.unknown.label.plain() == "unknown")
    }

    @Test("the reference script fee needs the economic group and the pools")
    func referenceScriptFee() throws {
        let update = try JSONDecoder().decode(ProtocolParamUpdate.self, from: Data(#"{"minFeeRefScriptCoinsPerByte":[1,1]}"#.utf8))
        let action = GovAction.parameterChangeAction(ParameterChangeAction(id: previous, protocolParamUpdate: update, policyHash: nil))
        let result = try acceptance(action, committee: committee(7) { UInt8($0) })
        #expect(result.drepVerdict == .fail)
        #expect(result.spoRequired)
    }

    @Test("a change of no known parameter is unknown for the DReps")
    func unknownParameters() throws {
        let action = GovAction.parameterChangeAction(ParameterChangeAction(id: previous, protocolParamUpdate: ProtocolParamUpdate(), policyHash: nil))
        #expect(try acceptance(action, committee: committee(7) { UInt8($0) }).drepVerdict == .unknown)
    }

    @Test("committee votes count once for each active member, and only for active members")
    func committeeVotes() throws {
        let yes: [UInt8] = [0, 1, 2, 3, 4]
        #expect(try acceptance(treasury, yes: yes, committee: committee(7) { UInt8($0) }).committeeVerdict == .pass)
        #expect(try acceptance(treasury, yes: Array(yes.prefix(4)), committee: committee(7) { UInt8($0) }).committeeVerdict == .fail)
        // One hot key for all members carries all their votes.
        #expect(try acceptance(treasury, yes: [yes[0]], committee: committee(7) { _ in 0 }).committeeVerdict == .pass)
        // Votes of keys that belong to no active member do not count.
        #expect(try acceptance(treasury, yes: yes, committee: committee(7) { UInt8($0 + 50) }).committeeVerdict == .fail)
        #expect(try acceptance(treasury, yes: yes, committee: committee(7, status: .expired) { UInt8($0) }).committeeVerdict == .fail)
    }

    @Test("a chain without a committee cannot approve what needs one")
    func noCommittee() throws {
        let empty = CommitteeStateInfo(members: [], threshold: nil)
        #expect(try acceptance(treasury, committee: empty).committeeVerdict == .fail)
        #expect(try acceptance(.noConfidence(NoConfidence(id: previous)), committee: empty).committeeVerdict == .pass)
    }
}
