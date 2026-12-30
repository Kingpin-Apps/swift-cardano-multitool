import Foundation
import SwiftCardanoChain
import SwiftCardanoCore
@testable import SwiftCardanoMultitool

/// An online `ChainContext` with a fixed set of UTxOs that records what is submitted.
final class LedgerChainContext: ChainContext, @unchecked Sendable {
    let name = "Ledger"
    let type: ContextType
    let networkId: NetworkId
    private let parameters: ProtocolParameters

    var unspent: [UTxO] = []
    var spent: [UTxO] = []
    var pool: PoolParams?
    var reportedTxId: String?
    private(set) var submitted: [Data] = []

    init(utxos: [UTxO] = [], networkId: NetworkId = .mainnet, type: ContextType = .online) throws {
        self.unspent = utxos
        self.networkId = networkId
        self.type = type
        self.parameters = try TestFixtures.sampleProtocolParameters()
    }

    func protocolParameters() async throws -> ProtocolParameters { parameters }
    func genesisParameters() async throws -> GenesisParameters { throw CardanoChainError.notImplemented("genesis") }
    func epoch() async throws -> Int { 500 }
    func era() async throws -> Era? { .conway }
    func lastBlockSlot() async throws -> Int { 100_000_000 }
    func utxos(address: Address) async throws -> [UTxO] { unspent.filter { $0.output.address == address } }
    func utxo(input: TransactionInput) async throws -> (UTxO, isSpent: Bool)? {
        if let utxo = unspent.first(where: { $0.input == input }) { return (utxo, false) }
        return spent.first { $0.input == input }.map { ($0, true) }
    }
    func stakePoolInfo(poolId: String) async throws -> StakePoolInfo {
        guard let pool else { throw CardanoChainError.notImplemented("pool") }
        return StakePoolInfo(poolParams: pool)
    }
    func submitTxCBOR(cbor: Data) async throws -> String {
        submitted.append(cbor)
        if let reportedTxId { return reportedTxId }
        return try Transaction.fromCBOR(data: cbor).transactionBody.id.payload.toHex
    }
}

/// A folder that is removed when `body` ends.
func withTemporaryFolder<T>(_ body: (String) async throws -> T) async throws -> T {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("scm-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    return try await body(folder.path)
}

/// Runs `body` with `context` and a config for `network`, in the folder `directory`.
func withLedger<T>(
    _ context: any ChainContext,
    network: Network = .mainnet,
    mode: Mode = .online,
    in directory: String,
    _ body: () async throws -> T
) async throws -> T {
    try await Configs.$override.withValue(TestConfigs.make(network: network, mode: mode)) {
        try await Contexts.$override.withValue(context) {
            try await WorkingDirectory.withCurrent(directory) { try await body() }
        }
    }
}
