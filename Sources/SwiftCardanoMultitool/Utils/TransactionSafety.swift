import BigInt
import Foundation
import ArgumentParser
import Noora
import SwiftCardanoCore
import SwiftCardanoChain
import SwiftCardanoUtils

// MARK: - Tokens

/// The sum of the native assets held by `utxos`.
func totalAssets(of utxos: [UTxO]) -> MultiAsset {
    utxos.reduce(into: MultiAsset([:])) { $0 += $1.output.amount.multiAsset }
}

/// The sum of the native assets `transaction` sends to `address`.
func totalAssets(in transaction: Transaction, to address: Address) -> MultiAsset {
    transaction.transactionBody.outputs
        .filter { $0.address == address }
        .reduce(into: MultiAsset([:])) { $0 += $1.amount.multiAsset }
}

/// The UTxOs whose datum or reference script is lost when they are spent.
func utxosWithDatumOrScript(_ utxos: [UTxO]) -> [UTxO] {
    utxos.filter { $0.output.datumHash != nil || $0.output.datumOption != nil || $0.output.script != nil }
}

// MARK: - Submission

/// Stops a command that submits, before it builds anything, when nobody can confirm the
/// submission: the session is not interactive and `--yes` was not given.
func requireSubmissionCanBeConfirmed(yes: Bool, interactive: Bool = isInteractiveSession()) throws {
    guard yes || interactive else {
        throw ValidationError("Submitting needs a confirmation, and this session cannot ask: there is no terminal, or prompts are switched off. Pass --yes to submit without the question.")
    }
}

// MARK: - Network

/// Network magic of the Cardano mainnet.
private let mainnetMagic = 764_824_073

/// Checks that the configuration, the chain context and `addresses` are all on one network.
///
/// Addresses only tell mainnet from a test network. The network magic, when the context can
/// report it, also tells the test networks apart.
/// - Parameter addresses: Each address with the words that name it in an error.
/// - Throws: `ValidationError` naming the part that is on another network.
func requireSameNetwork(
    config: MultitoolConfig,
    context: any ChainContext,
    addresses: [(label: String, address: Address)]
) async throws {
    let network = try getCardanoConfig(config: config).network
    func name(_ id: NetworkId) -> String { id == .mainnet ? "mainnet" : "a test network" }

    guard context.networkId == network.networkId else {
        throw ValidationError("The configured network is \(network.description), but \(context.name) is on \(name(context.networkId)). Correct the network in the configuration.")
    }
    for (label, address) in addresses where address.network != network.networkId {
        let text = (try? address.toBech32()) ?? address.description
        throw ValidationError("The \(label) \(text) is on \(name(address.network)), but the configured network is \(network.description).")
    }
    // A devnet has its own magic, and [cardano] may name any test network for it.
    if config.mode != .devkit, let magic = try? await context.genesisParameters().networkMagic {
        let expected = network.testnetMagic ?? mainnetMagic
        guard magic == expected else {
            throw ValidationError("The configured network is \(network.description) (magic \(expected)), but \(context.name) reports network magic \(magic).")
        }
    }
}

// MARK: - Description

/// `text` without control characters, which could move the cursor and rewrite what the
/// terminal already shows, and without the characters that change the text direction.
func printable(_ text: String) -> String {
    String(String.UnicodeScalarView(text.unicodeScalars.filter {
        $0.properties.generalCategory != .control && $0.properties.generalCategory != .format
    }))
}

/// What `transaction` does, read from the transaction itself, one line per fact.
/// - Parameter inputs: The outputs its inputs spend, as found on chain.
func transactionFacts(_ transaction: Transaction, inputs: [UTxO]) throws -> [String] {
    let body = transaction.transactionBody

    func text(_ address: Address) -> String { (try? address.toBech32()) ?? address.description }
    func assets(_ multiAsset: MultiAsset) -> [String] {
        multiAsset.data.flatMap { policy, asset in
            asset.data.map { name, quantity in
                "\(quantity) \(policy.payload.toHex).\(name.payload.toHex)"
            }
        }.sorted()
    }
    func value(_ output: TransactionOutput) -> String {
        let lovelace = output.lovelace
        return (["\(lovelaceToAdaString(UInt64(clamping: lovelace))) (\(lovelace) lovelaces)"]
            + assets(output.amount.multiAsset)).joined(separator: " + ")
    }

    var lines = ["Transaction ID: \(try body.id.payload.toHex)"]
    lines += inputs.map { "Spends \($0.input.description): \(value($0.output)) from \(text($0.output.address))" }
    lines += body.outputs.map { "Pays \(value($0)) to \(text($0.address))" }
    lines.append("Fee: \(body.fee) lovelaces")
    for (account, amount) in body.withdrawals?.data ?? [:] {
        let stake = (try? Address(from: .bytes(account))).map(text) ?? account.toHex
        lines.append("Withdraws \(amount) lovelaces of rewards from \(stake)")
    }
    if let mint = body.mint { lines += assets(mint).map { "Mints or burns \($0)" } }
    lines += (body.certificates?.asList ?? []).map { "Certificate: \($0.description)" }
    if let votes = body.votingProcedures, !votes.voters.isEmpty { lines.append("Votes of \(votes.voters.count) voter(s)") }
    if let proposals = body.proposalProcedures { lines.append("Governance proposals: \(proposals.count)") }
    if let donation = body.treasuryDonation { lines.append("Donates to the treasury: \(donation.value) lovelaces") }
    if let ttl = body.ttl { lines.append("Valid until slot \(ttl)") }
    if !transaction.valid { lines.append("Marked as script-invalid: the collateral will be taken") }
    return lines
}

// MARK: - Provider answers

/// Warns when the provider names another transaction than the one that was submitted.
/// - Parameters:
///   - reported: The ID in the provider's answer.
///   - id: The ID computed from the transaction.
/// - Returns: Whether the two are the same.
@discardableResult
func checkReportedTransactionId(_ reported: String, is id: String) -> Bool {
    let trimmed = reported.trimmingCharacters(in: CharacterSet(charactersIn: "\" \n\r\t")).lowercased()
    guard trimmed != id.lowercased() else { return true }
    noora.warning(.alert(
        "The provider answered with another transaction ID: \(reported)",
        takeaway: "The ID of the submitted transaction is \(id). Check on an explorer that it arrives on chain."
    ))
    return false
}
