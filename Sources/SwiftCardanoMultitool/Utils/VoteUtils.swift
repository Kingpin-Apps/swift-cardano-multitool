import BigInt
import Foundation
import Noora
import SwiftCardanoChain
import SwiftCardanoCore
import SwiftCardanoNetwork

// MARK: - Voter Filter

/// Voter selected by the user as a filter target. `.none` means "show all voters".
enum VoterFilter: Sendable {
    case none
    case drep(DRep)
    case spo(PoolOperator)
    case ccCold(CommitteeColdCredential)
    case ccHot(CommitteeHotCredential)
    /// Raw 28-byte hash — probes DRep / SPO / CC-hot until one matches.
    case unknownHex(Data)
    /// Stake credential extracted from `stake1…` / `stake_test1…`. Matches the proposal's
    /// deposit-return address first; the caller can also use the credential to look up
    /// the delegated DRep and re-run with `.drep(...)` as a second pass.
    case stakeAddress(StakeCredential)

    public var isNone: Bool {
        if case .none = self { return true } else { return false }
    }
}

// MARK: - Tallies

/// DRep-side counts and power, plus the special `alwaysAbstain` / `alwaysNoConfidence`
/// buckets needed for Conway acceptance formulas.
struct DRepTally: Sendable {
    var yesCount: Int = 0
    var noCount: Int = 0
    var abstainCount: Int = 0
    var yesPower: UInt64 = 0
    var noPower: UInt64 = 0
    var abstainPower: UInt64 = 0
    /// Total power excluding `alwaysAbstain` and `alwaysNoConfidence` delegations.
    var activeTotal: UInt64 = 0
    var alwaysNCPower: UInt64 = 0
    var alwaysAbstainPower: UInt64 = 0
}

/// SPO-side counts and power. `totalPoolStake` is the sum of all pool entries —
/// non-voting pools count as NO under Conway, so the ratio uses
/// `yesPower / (totalPoolStake − abstainPower)`.
struct SPOTally: Sendable {
    var yesCount: Int = 0
    var noCount: Int = 0
    var abstainCount: Int = 0
    var yesPower: UInt64 = 0
    var noPower: UInt64 = 0
    var abstainPower: UInt64 = 0
    var totalPoolStake: UInt64 = 0
}

/// Committee tally — one-member-one-vote; `activeMembers` is the count of
/// `MemberAuthorized + status == .active` entries. Only their votes count: a hot key of an
/// expired or removed member has none, and a hot key that several members share has one each.
/// Without a committee state that names hot keys, the counts are the votes as reported.
struct CommitteeTally: Sendable {
    var yesCount: Int = 0
    var noCount: Int = 0
    var abstainCount: Int = 0
    var activeMembers: Int = 0
}

// MARK: - Acceptance

/// Whether a voter class, or a proposal, reaches its threshold.
enum Verdict: Sendable, Equatable {
    case pass
    case fail
    /// The backend did not report what the decision needs.
    case unknown

    init(_ passed: Bool) { self = passed ? .pass : .fail }

    /// One failure decides against; approval needs every part to be known.
    static func all(_ verdicts: [Verdict]) -> Verdict {
        if verdicts.contains(.fail) { return .fail }
        return verdicts.contains(.unknown) ? .unknown : .pass
    }

    var label: TerminalText {
        switch self {
            case .pass: return "\(.success("✅"))"
            case .fail: return "\(.danger("❌"))"
            case .unknown: return "\(.danger("unknown"))"
        }
    }
}

/// Per-voter-class threshold and verdict for a single action. A class that does not
/// vote on the action (`required` is false) passes.
struct AcceptanceResult: Sendable {
    var drepVerdict: Verdict
    var drepThreshold: Double
    var drepRatio: Double
    var drepRequired: Bool
    var spoVerdict: Verdict
    var spoThreshold: Double
    var spoRatio: Double
    var spoRequired: Bool
    var committeeVerdict: Verdict
    var committeeThreshold: Double
    var committeeRatio: Double
    var committeeRequired: Bool
    /// Reads as N/A in the "Full approval" row (e.g. Info actions are advisory).
    var advisoryOnly: Bool
    /// True when the chain has no committee: the ledger's no-confidence state.
    var committeeNoConfidenceState: Bool
    /// True when fewer members can vote than the protocol requires, so the committee cannot approve.
    var committeeTooSmall: Bool

    var fullApproval: Verdict { .all([drepVerdict, spoVerdict, committeeVerdict]) }
}

// MARK: - Tally Computation

/// Build the three tallies. DRep and SPO power are sourced by looking up each voter's
/// stake in the corresponding distribution; voters whose stake is unknown
/// (distribution unavailable, or stake = 0) still contribute counts.
func tallyVotes(
    proposal: GovActionVotes,
    drepDistribution: [SwiftCardanoNetwork.DRepStakeEntry]?,
    spoDistribution: [SwiftCardanoNetwork.SPOStakeEntry]?,
    committee: CommitteeStateInfo?
) -> (drep: DRepTally, spo: SPOTally, committee: CommitteeTally) {
    var drep = DRepTally()
    var spo = SPOTally()
    var cc = CommitteeTally()

    // DRep — separate stake into active vs. alwaysAbstain vs. alwaysNoConfidence.
    var drepStakeMap: [String: UInt64] = [:]
    for entry in drepDistribution ?? [] {
        switch entry.drep.credential {
        case .alwaysAbstain:
            drep.alwaysAbstainPower = drep.alwaysAbstainPower.addingClamped(entry.stake)
        case .alwaysNoConfidence:
            drep.alwaysNCPower = drep.alwaysNCPower.addingClamped(entry.stake)
        case .verificationKeyHash, .scriptHash:
            drep.activeTotal = drep.activeTotal.addingClamped(entry.stake)
            drepStakeMap[drepStakeKey(entry.drep)] = entry.stake
        }
    }
    for v in proposal.dRepVotes {
        let key = drepStakeKey(DRep(credential: drepTypeFor(v.credential)))
        let power = drepStakeMap[key] ?? 0
        applyVote(v.vote, count: 1, yesCount: &drep.yesCount, noCount: &drep.noCount,
                  abstainCount: &drep.abstainCount, yesPower: &drep.yesPower,
                  noPower: &drep.noPower, abstainPower: &drep.abstainPower, power: power)
    }

    // SPO — flat distribution; total = sum of all entries.
    var spoStakeMap: [String: UInt64] = [:]
    for entry in spoDistribution ?? [] {
        spoStakeMap[poolStakeKey(entry.poolOperator)] = entry.stake
        spo.totalPoolStake = spo.totalPoolStake.addingClamped(entry.stake)
    }
    for v in proposal.stakePoolVotes {
        let key = poolStakeKey(v.poolOperator)
        let power = spoStakeMap[key] ?? 0
        applyVote(v.vote, count: 1, yesCount: &spo.yesCount, noCount: &spo.noCount,
                  abstainCount: &spo.abstainCount, yesPower: &spo.yesPower,
                  noPower: &spo.noPower, abstainPower: &spo.abstainPower, power: power)
    }

    // Committee — counts only (one-member-one-vote).
    let ccVotes: [Vote]
    if let committee, committeeHotKeysKnown(committee) {
        let active = committee.members.filter { $0.status == .active }.compactMap(\.hotCredential)
        let votes = Dictionary(
            proposal.committeeVotes.map { (committeeHotKey($0.credential), $0.vote) },
            uniquingKeysWith: { _, last in last }
        )
        cc.activeMembers = active.count
        ccVotes = active.compactMap { votes[committeeHotKey($0)] }
    } else {
        cc.activeMembers = (committee?.members ?? []).filter { $0.status == .active }.count
        ccVotes = proposal.committeeVotes.map(\.vote)
    }
    for vote in ccVotes {
        switch vote {
        case .yes:     cc.yesCount += 1
        case .no:      cc.noCount += 1
        case .abstain: cc.abstainCount += 1
        }
    }

    return (drep, spo, cc)
}

/// Whether the committee state says who is active, and with which hot keys. Some backends
/// leave one of them out; then the votes cannot be matched to members.
private func committeeHotKeysKnown(_ committee: CommitteeStateInfo) -> Bool {
    guard committee.members.allSatisfy({ $0.status != nil }) else { return false }
    let active = committee.members.filter { $0.status == .active }
    return active.isEmpty || active.contains { $0.hotCredential != nil }
}

private func applyVote(
    _ vote: Vote,
    count: Int,
    yesCount: inout Int, noCount: inout Int, abstainCount: inout Int,
    yesPower: inout UInt64, noPower: inout UInt64, abstainPower: inout UInt64,
    power: UInt64
) {
    switch vote {
    case .yes:
        yesCount += count
        yesPower = yesPower.addingClamped(power)
    case .no:
        noCount += count
        noPower = noPower.addingClamped(power)
    case .abstain:
        abstainCount += count
        abstainPower = abstainPower.addingClamped(power)
    }
}

private func drepStakeKey(_ drep: DRep) -> String {
    switch drep.credential {
    case .verificationKeyHash(let h): return "kh-\(h.payload.toHex)"
    case .scriptHash(let h):          return "sh-\(h.payload.toHex)"
    case .alwaysAbstain:              return "aa"
    case .alwaysNoConfidence:         return "anc"
    }
}

private func drepTypeFor(_ cred: DRepCredential) -> DRepType {
    switch cred.credential {
    case .verificationKeyHash(let h): return .verificationKeyHash(h)
    case .scriptHash(let h):          return .scriptHash(h)
    }
}

private func poolStakeKey(_ pool: PoolOperator) -> String {
    return "pool-\(pool.poolKeyHash.payload.toHex)"
}

private func committeeHotKey(_ hot: CommitteeHotCredential) -> String {
    switch hot.credential {
    case .verificationKeyHash(let h): return "kh-\(h.payload.toHex)"
    case .scriptHash(let h):          return "sh-\(h.payload.toHex)"
    }
}

private func committeeColdKey(_ cold: CommitteeColdCredential) -> String {
    switch cold.credential {
    case .verificationKeyHash(let h): return "kh-\(h.payload.toHex)"
    case .scriptHash(let h):          return "sh-\(h.payload.toHex)"
    }
}

private func credentialPayload(_ cred: CredentialType) -> Data {
    switch cred {
    case .verificationKeyHash(let h): return h.payload
    case .scriptHash(let h):          return h.payload
    }
}

// MARK: - Parameter-change group introspection

/// Which DRep voting-threshold group(s) a `ProtocolParamUpdate` touches. Bash takes
/// the MAX threshold across involved groups; if SECURITY is touched, SPOs vote on
/// `pvt.ppSecurityGroup`.
struct ParameterChangeGroups {
    var network: Bool = false
    var economic: Bool = false
    var technical: Bool = false
    var governance: Bool = false
    var security: Bool = false
}

private func groupsTouched(by update: ProtocolParamUpdate) -> ParameterChangeGroups {
    var g = ParameterChangeGroups()

    // NETWORK
    if update.maxBlockBodySize != nil { g.network = true; g.security = true }
    if update.maxTransactionSize != nil { g.network = true; g.security = true }
    if update.maxBlockHeaderSize != nil { g.network = true; g.security = true }
    if update.maxValueSize != nil { g.network = true; g.security = true }
    if update.maxBlockExUnits != nil { g.network = true; g.security = true }
    if update.maxTxExUnits != nil { g.network = true }
    if update.maxCollateralInputs != nil { g.network = true }

    // ECONOMIC
    if update.minFeeA != nil { g.economic = true; g.security = true }
    if update.minFeeB != nil { g.economic = true; g.security = true }
    if update.keyDeposit != nil { g.economic = true }
    if update.poolDeposit != nil { g.economic = true }
    if update.expansionRate != nil { g.economic = true }
    if update.treasuryGrowthRate != nil { g.economic = true }
    if update.minPoolCost != nil { g.economic = true }
    if update.adaPerUtxoByte != nil { g.economic = true; g.security = true }
    if update.executionCosts != nil { g.economic = true }
    if update.minFeeRefScriptCoinsPerByte != nil { g.economic = true; g.security = true }

    // TECHNICAL
    if update.poolPledgeInfluence != nil { g.technical = true }
    if update.maximumEpoch != nil { g.technical = true }
    if update.nOpt != nil { g.technical = true }
    if update.costModels != nil { g.technical = true }
    if update.collateralPercentage != nil { g.technical = true }

    // GOVERNANCE
    if update.governanceActionValidityPeriod != nil { g.governance = true }
    if update.governanceActionDeposit != nil { g.governance = true; g.security = true }
    if update.drepDeposit != nil { g.governance = true }
    if update.drepInactivityPeriod != nil { g.governance = true }
    if update.minCommitteeSize != nil { g.governance = true }
    if update.committeeTermLimit != nil { g.governance = true }
    if update.poolVotingThresholds != nil { g.governance = true }
    if update.drepVotingThresholds != nil { g.governance = true }


    return g
}

// MARK: - Acceptance Computation

/// Apply Conway acceptance rules. Mirrors `24c_queryVote.sh`. Two known approximations
/// vs. the reference are documented inline because the SDK doesn't surface the data:
///
///  * SPO formulas can't separate pools delegating to `drep-alwaysAbstain` /
///    `drep-alwaysNoConfidence` because `SPOStakeEntry` doesn't carry the delegated
///    DRep. Non-voting pools default to NO, which slightly overcounts the denominator.
///
/// Whether each body passes is decided as the ledger decides it, in exact rationals:
/// `yes / (total − abstain) ≥ threshold`. The ratios and thresholds in the result are
/// `Double`s for display only.
///
/// `drepStakeKnown` and `spoStakeKnown` say whether the backend reported the stake
/// distributions behind the tallies. What a missing distribution, a missing committee state
/// or an unknown parameter group leaves open is `unknown`, never a pass.
func computeAcceptance(
    proposal: GovActionVotes,
    drepTally: DRepTally,
    spoTally: SPOTally,
    committeeTally: CommitteeTally,
    pp: ProtocolParameters,
    committee: CommitteeStateInfo?,
    drepStakeKnown: Bool,
    spoStakeKnown: Bool
) -> AcceptanceResult {
    let dvt = pp.dRepVotingThresholds
    let pvt = pp.poolVotingThresholds
    let protocolMajor = pp.protocolVersion.major

    // The chain reports no threshold when there is no committee: the ledger's
    // no-confidence state.
    let committeeNoConfidenceState = committee != nil && committee?.threshold == nil
    let committeeThreshold = committee?.threshold ?? UnitInterval(numerator: 0, denominator: 1)

    let zero = UnitInterval(numerator: 0, denominator: 1)
    var drepThreshold = zero
    var spoThreshold = zero
    var drepRequired = true
    var spoRequired = true
    var committeeRequired = true
    var advisoryOnly = false
    var groupsKnown = true

    switch proposal.govAction {
    case .noConfidence:
        drepThreshold = dvt.motionNoConfidence
        spoThreshold = pvt.motionNoConfidence
        committeeRequired = false
    case .updateCommittee:
        if committeeNoConfidenceState {
            drepThreshold = dvt.committeeNoConfidence
            spoThreshold = pvt.committeeNoConfidence
        } else {
            drepThreshold = dvt.committeeNormal
            spoThreshold = pvt.committeeNormal
        }
        committeeRequired = false
    case .newConstitution:
        drepThreshold = dvt.updateToConstitution
        spoRequired = false
    case .hardForkInitiationAction:
        // Bash gates the DRep check on protocolVersion.major ≥ 10 (Chang-2).
        if protocolMajor >= 10 {
            drepThreshold = dvt.hardForkInitiation
        } else {
            drepRequired = false
        }
        spoThreshold = pvt.hardForkInitiation
    case .parameterChangeAction(let action):
        // The highest threshold of every group the update touches.
        let groups = groupsTouched(by: action.protocolParamUpdate)
        // Every parameter belongs to a DRep group. Without one there is no threshold to show.
        groupsKnown = groups.network || groups.economic || groups.technical || groups.governance
        var dt = zero
        if groups.network { dt = higher(dt, dvt.ppNetworkGroup) }
        if groups.economic { dt = higher(dt, dvt.ppEconomicGroup) }
        if groups.technical { dt = higher(dt, dvt.ppTechnicalGroup) }
        if groups.governance { dt = higher(dt, dvt.ppGovGroup) }
        drepThreshold = dt
        if groups.security {
            spoThreshold = pvt.ppSecurityGroup
        } else {
            spoRequired = false
        }
    case .treasuryWithdrawalsAction:
        drepThreshold = dvt.treasuryWithdrawal
        spoRequired = false
    case .infoAction:
        // Info actions are advisory under Conway — neither DRep nor SPO can ratify.
        drepRequired = false
        spoRequired = false
        advisoryOnly = true
    }

    // DRep ratio
    let drepDenom = BigInt(drepTally.activeTotal) + BigInt(drepTally.alwaysNCPower) - BigInt(drepTally.abstainPower)
    let drepNumerator: BigInt = {
        if case .noConfidence = proposal.govAction {
            return BigInt(drepTally.yesPower) + BigInt(drepTally.alwaysNCPower)
        }
        return BigInt(drepTally.yesPower)
    }()

    // SPO ratio — non-voting pools count as NO; alwaysAbstain-delegating non-voters
    // can't be removed (see note above), so this is a slight overcount.
    let spoDenom = BigInt(spoTally.totalPoolStake) - BigInt(spoTally.abstainPower)
    let spoNumerator = BigInt(spoTally.yesPower)

    // Committee ratio (one-member-one-vote)
    let ccDenom = BigInt(committeeTally.activeMembers) - BigInt(committeeTally.abstainCount)
    let ccNumerator = BigInt(committeeTally.yesCount)

    // From protocol version 10 a committee below its minimum size cannot approve anything.
    let committeeTooSmall = committee.map(committeeHotKeysKnown) == true
        && !committeeNoConfidenceState && protocolMajor >= 10
        && committeeTally.activeMembers < Int(pp.committeeMinSize)

    let drepVerdict: Verdict = !drepRequired ? .pass
        : !drepStakeKnown || !groupsKnown ? .unknown
        : Verdict(meets(drepNumerator, drepDenom, drepThreshold))
    let spoVerdict: Verdict = !spoRequired ? .pass
        : !spoStakeKnown ? .unknown
        : Verdict(meets(spoNumerator, spoDenom, spoThreshold))
    let committeeVerdict: Verdict
    if !committeeRequired {
        committeeVerdict = .pass
    } else if let committee {
        if !committeeHotKeysKnown(committee) {
            committeeVerdict = .unknown
        } else if committeeNoConfidenceState || committeeTooSmall {
            // An action that needs the committee waits until there is one again.
            committeeVerdict = .fail
        } else {
            committeeVerdict = Verdict(meets(ccNumerator, ccDenom, committeeThreshold))
        }
    } else {
        committeeVerdict = .unknown
    }

    let drepRatio = ratio(drepNumerator, drepDenom)
    let spoRatio = ratio(spoNumerator, spoDenom)
    let committeeRatio = ratio(ccNumerator, ccDenom)

    return AcceptanceResult(
        drepVerdict: drepVerdict,
        drepThreshold: display(drepThreshold),
        drepRatio: drepRatio,
        drepRequired: drepRequired,
        spoVerdict: spoVerdict,
        spoThreshold: display(spoThreshold),
        spoRatio: spoRatio,
        spoRequired: spoRequired,
        committeeVerdict: committeeVerdict,
        committeeThreshold: display(committeeThreshold),
        committeeRatio: committeeRatio,
        committeeRequired: committeeRequired,
        advisoryOnly: advisoryOnly,
        committeeNoConfidenceState: committeeNoConfidenceState,
        committeeTooSmall: committeeTooSmall
    )
}

/// Whether `numerator / denominator` reaches `threshold`, as the ledger decides it:
/// a ratio with no denominator is 0.
func meets(_ numerator: BigInt, _ denominator: BigInt, _ threshold: UnitInterval) -> Bool {
    guard denominator > 0 else { return threshold.numerator == 0 }
    return numerator * BigInt(threshold.denominator) >= BigInt(threshold.numerator) * denominator
}

/// The larger of two thresholds, compared exactly.
func higher(_ a: UnitInterval, _ b: UnitInterval) -> UnitInterval {
    BigInt(a.numerator) * BigInt(b.denominator) >= BigInt(b.numerator) * BigInt(a.denominator) ? a : b
}

/// `numerator / denominator` for display, 0 with no denominator.
private func ratio(_ numerator: BigInt, _ denominator: BigInt) -> Double {
    denominator > 0 ? Double(numerator) / Double(denominator) : 0
}

/// A threshold for display.
private func display(_ threshold: UnitInterval) -> Double {
    threshold.denominator == 0 ? 0 : Double(threshold.numerator) / Double(threshold.denominator)
}

// MARK: - Status Filter

/// True when a proposal is still alive: no terminal epoch and the current
/// epoch hasn't crossed its `expiresAfter`.
func isActive(_ proposal: GovActionVotes, currentEpoch: UInt64) -> Bool {
    if proposal.status != nil { return false }
    if let expires = proposal.expiresAfter, currentEpoch > expires { return false }
    return true
}

// MARK: - Action-Type Filter

/// Match the proposal's action variant against a user filter. `.any` and `nil` both match all.
func matchesActionType(_ action: GovAction, filter: VoteActionTypeFilter?) -> Bool {
    guard let filter, filter != .any else { return true }
    switch (action, filter) {
    case (.parameterChangeAction, .parameterChange):    return true
    case (.hardForkInitiationAction, .hardFork):        return true
    case (.treasuryWithdrawalsAction, .treasuryWithdrawal): return true
    case (.noConfidence, .noConfidence):                return true
    case (.updateCommittee, .updateCommittee):          return true
    case (.newConstitution, .newConstitution):          return true
    case (.infoAction, .infoAction):                    return true
    default: return false
    }
}

// MARK: - Voter Filter Match

/// True when the proposal has any vote from the targeted voter. For `.stakeAddress`
/// matches the deposit-return address; the run() caller should re-run with the
/// delegated DRep as a fallback when this returns no matches.
func voterParticipated(
    in proposal: GovActionVotes,
    voter: VoterFilter,
    committee: CommitteeStateInfo? = nil
) -> Bool {
    switch voter {
    case .none:
        return true
    case .drep(let drep):
        let target = drepStakeKey(drep)
        return proposal.dRepVotes.contains { v in
            drepStakeKey(DRep(credential: drepTypeFor(v.credential))) == target
        }
    case .spo(let pool):
        let target = poolStakeKey(pool)
        return proposal.stakePoolVotes.contains { poolStakeKey($0.poolOperator) == target }
    case .ccCold(let cold):
        guard let hot = lookupHotForCold(cold, in: committee) else { return false }
        return proposal.committeeVotes.contains { committeeHotKey($0.credential) == committeeHotKey(hot) }
    case .ccHot(let hot):
        return proposal.committeeVotes.contains { committeeHotKey($0.credential) == committeeHotKey(hot) }
    case .unknownHex(let hash):
        if proposal.dRepVotes.contains(where: { credentialPayload($0.credential.credential) == hash }) {
            return true
        }
        if proposal.stakePoolVotes.contains(where: { $0.poolOperator.poolKeyHash.payload == hash }) {
            return true
        }
        if proposal.committeeVotes.contains(where: { credentialPayload($0.credential.credential) == hash }) {
            return true
        }
        return false
    case .stakeAddress(let stake):
        return rewardAccountCredentialHash(proposal.depositReturnAddr) == credentialPayload(stake.credential)
    }
}

/// Resolve a cold committee credential to its current hot credential using the
/// already-fetched committee state.
func lookupHotForCold(
    _ cold: CommitteeColdCredential,
    in committee: CommitteeStateInfo?
) -> CommitteeHotCredential? {
    guard let committee else { return nil }
    let key = committeeColdKey(cold)
    return committee.members.first { committeeColdKey($0.coldCredential) == key }?.hotCredential
}

// MARK: - Reward-account helpers

/// Pull the 28-byte credential hash from a reward account. The high nibble of the
/// header byte encodes key (0xE) vs. script (0xF); the low nibble is the network.
func rewardAccountCredentialHash(_ acct: RewardAccount) -> Data {
    guard acct.count >= 29 else { return Data() }
    return acct.suffix(28)
}

/// Render a `RewardAccount` as bech32 (`stake1…` / `stake_test1…`).
func rewardAccountBech32(_ acct: RewardAccount) -> String? {
    do {
        let addr = try Address(from: .bytes(acct))
        return try addr.toBech32()
    } catch {
        return nil
    }
}

/// Build a bech32 stake address (`stake1…` / `stake_test1…`) from a stake credential
/// for the given network — used to look up the delegated DRep via stakeAddressInfo.
func buildStakeAddress(credential: StakeCredential, network: Network) throws -> String {
    let staking: StakingPart
    switch credential.credential {
    case .verificationKeyHash(let h): staking = .verificationKeyHash(h)
    case .scriptHash(let h):          staking = .scriptHash(h)
    }
    let addr = try Address(paymentPart: nil, stakingPart: staking, network: network.networkId)
    return try addr.toBech32()
}

// MARK: - Display: voter-answer banner

/// Render the bash-style "Voting-Answer of the selected XX-Voter is: YES/NO/ABSTAIN"
/// banner. Returns `nil` when the voter filter is `.none` or the proposal has no
/// matching vote.
func voterAnswerBanner(
    voter: VoterFilter,
    in votes: GovActionVotes,
    committee: CommitteeStateInfo?
) -> TerminalText? {
    let answer: Vote?
    let voterLabel: String

    switch voter {
    case .none:
        return nil
    case .drep(let drep):
        let target = drepStakeKey(drep)
        answer = votes.dRepVotes.first { v in
            drepStakeKey(DRep(credential: drepTypeFor(v.credential))) == target
        }?.vote
        voterLabel = "DRep"
    case .spo(let pool):
        let target = poolStakeKey(pool)
        answer = votes.stakePoolVotes.first { poolStakeKey($0.poolOperator) == target }?.vote
        voterLabel = "StakePool"
    case .ccHot(let hot):
        let key = committeeHotKey(hot)
        answer = votes.committeeVotes.first { committeeHotKey($0.credential) == key }?.vote
        voterLabel = "Committee-Hot"
    case .ccCold(let cold):
        guard let hot = lookupHotForCold(cold, in: committee) else {
            return "\(.muted("Cold→hot resolution unavailable for this voter."))"
        }
        let key = committeeHotKey(hot)
        answer = votes.committeeVotes.first { committeeHotKey($0.credential) == key }?.vote
        voterLabel = "Committee-Cold"
    case .unknownHex(let hash):
        if let v = votes.dRepVotes.first(where: { credentialPayload($0.credential.credential) == hash }) {
            answer = v.vote; voterLabel = "DRep"
        } else if let v = votes.stakePoolVotes.first(where: { $0.poolOperator.poolKeyHash.payload == hash }) {
            answer = v.vote; voterLabel = "StakePool"
        } else if let v = votes.committeeVotes.first(where: { credentialPayload($0.credential.credential) == hash }) {
            answer = v.vote; voterLabel = "Committee-Hot"
        } else {
            return nil
        }
    case .stakeAddress:
        // Stake addresses are matched against the deposit-return addr — no vote of
        // their own. The deposit-return-addr line in the per-action header carries
        // the equivalent info.
        return nil
    }

    guard let answer else { return nil }
    let badge: TerminalText
    switch answer {
    case .yes:     badge = "\(.success(" YES "))"
    case .no:      badge = "\(.danger(" NO "))"
    case .abstain: badge = "\(.muted(" ABSTAIN "))"
    }
    return "Voting-Answer of the selected \(.primary(voterLabel))-Voter is: \(badge)"
}

// MARK: - Display: per-class table

/// Print the bash-style vote tally table for a proposal, the voter-answer banner
/// (when relevant), the "Full approval" verdict, and a "No Confidence" notice.
func printVoteTally(
    votes: GovActionVotes,
    pp: ProtocolParameters,
    drepDistr: [SwiftCardanoNetwork.DRepStakeEntry]?,
    spoDistr: [SwiftCardanoNetwork.SPOStakeEntry]?,
    committee: CommitteeStateInfo?,
    voterHighlight: VoterFilter
) throws {
    let (drep, spo, cc) = tallyVotes(
        proposal: votes,
        drepDistribution: drepDistr,
        spoDistribution: spoDistr,
        committee: committee
    )
    let acceptance = computeAcceptance(
        proposal: votes,
        drepTally: drep,
        spoTally: spo,
        committeeTally: cc,
        pp: pp,
        committee: committee,
        drepStakeKnown: drepDistr != nil,
        spoStakeKnown: spoDistr != nil
    )

    if let banner = voterAnswerBanner(voter: voterHighlight, in: votes, committee: committee) {
        spacedPrint(banner)
    }

    printTallyTable(drep: drep, spo: spo, committee: cc, acceptance: acceptance)

    // Backend-gap warnings — surface when distributions weren't returned.
    var gaps: [TerminalText] = []
    if drepDistr == nil { gaps.append("DRep stake distribution unavailable — DRep power columns show 0.") }
    if spoDistr == nil { gaps.append("SPO stake distribution unavailable — SPO power columns show 0.") }
    if committee == nil { gaps.append("Committee state unavailable — whether the committee approves is unknown.") }
    if !gaps.isEmpty {
        noora.info(.alert("Backend coverage gaps:", takeaways: gaps))
    }

    if acceptance.committeeTooSmall {
        spacedPrint("\(.danger("The committee has fewer active members than the minimum of \(pp.committeeMinSize), so it cannot approve."))")
    }
    if acceptance.committeeNoConfidenceState {
        spacedPrint("\(.danger("We are currently in the 'No Confidence' state!"))")
    }
}

// MARK: - Table renderer

/// Render the per-class tally as a noora.table, then print the "Full approval" verdict
/// underneath. Each voter class gets two rows in the table: counts in the first row
/// (with threshold / live-pct / accept icon), and stake-weighted power values in the
/// second row.
private func printTallyTable(
    drep: DRepTally,
    spo: SPOTally,
    committee: CommitteeTally,
    acceptance: AcceptanceResult
) {
    let columns = [
        TableColumn(title: "Current Votes", width: .auto, alignment: .left),
        TableColumn(title: "Yes",           width: .auto, alignment: .right),
        TableColumn(title: "No",            width: .auto, alignment: .right),
        TableColumn(title: "Abstain",       width: .auto, alignment: .right),
        TableColumn(title: "AlwNoConfi",    width: .auto, alignment: .right),
        TableColumn(title: "Threshold",     width: .auto, alignment: .right),
        TableColumn(title: "Live-Pct",      width: .auto, alignment: .right),
        TableColumn(title: "Accept",        width: .auto, alignment: .center),
    ]

    var rows: [TableRow] = []
    rows.append(contentsOf: classRows(
        label: "DReps",
        counts: (drep.yesCount, drep.noCount, drep.abstainCount),
        powers: (drep.yesPower, drep.noPower, drep.abstainPower),
        alwPower: drep.alwaysNCPower,
        ratio: acceptance.drepRatio,
        threshold: acceptance.drepThreshold,
        verdict: acceptance.drepVerdict,
        required: acceptance.drepRequired
    ))
    rows.append(contentsOf: classRows(
        label: "StakePools",
        counts: (spo.yesCount, spo.noCount, spo.abstainCount),
        powers: (spo.yesPower, spo.noPower, spo.abstainPower),
        alwPower: nil,
        ratio: acceptance.spoRatio,
        threshold: acceptance.spoThreshold,
        verdict: acceptance.spoVerdict,
        required: acceptance.spoRequired
    ))
    rows.append(committeeRow(
        counts: (committee.yesCount, committee.noCount, committee.abstainCount),
        ratio: acceptance.committeeRatio,
        threshold: acceptance.committeeThreshold,
        verdict: acceptance.committeeVerdict,
        required: acceptance.committeeRequired
    ))

    print()
    noora.table(TableData(columns: columns, rows: rows))

    // Full-approval verdict line — kept outside the table because it spans the row.
    let acceptCell: TerminalText
    if acceptance.advisoryOnly {
        acceptCell = "\(.muted("N/A"))"
    } else {
        acceptCell = acceptance.fullApproval.label
    }
    spacedPrint("\(.primary("Full approval of the proposal:")) \(acceptCell)")
}

/// Two table rows for a stake-weighted voter class (DReps / StakePools):
/// the count row carries threshold / live-pct / accept; the power row carries
/// the lovelace-denominated values underneath each count cell.
private func classRows(
    label: String,
    counts: (Int, Int, Int),
    powers: (UInt64, UInt64, UInt64),
    alwPower: UInt64?,
    ratio: Double,
    threshold: Double,
    verdict: Verdict,
    required: Bool
) -> [TableRow] {
    if required {
        let countRow: TableRow = [
            "\(.primary(label))",
            "\(.primary("\(counts.0)"))",
            "\(.primary("\(counts.1)"))",
            "\(.primary("\(counts.2)"))",
            alwPower.map { "\(.primary(formatShortAda($0)))" } ?? "\(.muted("—"))",
            "\(.muted(formatPct(threshold)))",
            "\(.primary(formatPct(ratio)))",
            verdict.label,
        ]
        let powerRow: TableRow = [
            "",
            "\(.muted(formatShortAda(powers.0)))",
            "\(.muted(formatShortAda(powers.1)))",
            "\(.muted(formatShortAda(powers.2)))",
            alwPower.map { "\(.muted(formatShortAda($0)))" } ?? "",
            "", "", "",
        ]
        return [countRow, powerRow]
    } else {
        let row: TableRow = [
            "\(.muted(label))",
            "\(.muted("\(counts.0)"))",
            "\(.muted("\(counts.1)"))",
            "\(.muted("\(counts.2)"))",
            "\(.muted("—"))",
            "\(.muted("n/a"))",
            "\(.muted("n/a"))",
            "\(.muted("—"))",
        ]
        return [row]
    }
}

/// Single table row for the committee (one-member-one-vote — no power row).
private func committeeRow(
    counts: (Int, Int, Int),
    ratio: Double,
    threshold: Double,
    verdict: Verdict,
    required: Bool
) -> TableRow {
    if required {
        return [
            "\(.primary("Committee"))",
            "\(.primary("\(counts.0)"))",
            "\(.primary("\(counts.1)"))",
            "\(.primary("\(counts.2)"))",
            "\(.muted("—"))",
            "\(.muted(formatPct(threshold)))",
            "\(.primary(formatPct(ratio)))",
            verdict.label,
        ]
    } else {
        return [
            "\(.muted("Committee"))",
            "\(.muted("\(counts.0)"))",
            "\(.muted("\(counts.1)"))",
            "\(.muted("\(counts.2)"))",
            "\(.muted("—"))",
            "\(.muted("n/a"))",
            "\(.muted("n/a"))",
            "\(.muted("—"))",
        ]
    }
}

// MARK: - Formatting

private func formatPct(_ ratio: Double) -> String {
    return String(format: "%.2f %%", ratio * 100)
}

private func formatShortAda(_ lovelace: UInt64) -> String {
    let ada = Double(lovelace) / 1_000_000.0
    let abs = Swift.abs(ada)
    if abs >= 1_000_000_000 {
        return String(format: "%.2fB ₳", ada / 1_000_000_000)
    } else if abs >= 1_000_000 {
        return String(format: "%.2fM ₳", ada / 1_000_000)
    } else if abs >= 1_000 {
        return String(format: "%.2fK ₳", ada / 1_000)
    } else if abs > 0 {
        return String(format: "%.2f ₳", ada)
    } else {
        return "0 ₳"
    }
}
