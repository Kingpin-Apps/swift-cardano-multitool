import ArgumentParser
import BigInt
import Foundation
import SystemPackage
import SwiftCardanoChain
import SwiftCardanoCore
import Testing
@testable import SwiftCardanoMultitool

private let policy = String(repeating: "aa", count: 28)

private func quantity(of name: String, in transaction: Transaction, at address: Address) throws -> BigInt {
    let assets = totalAssets(in: transaction, to: address)
    return BigInt(assets.data[ScriptHash(payload: policy.hexStringToData)]?.data[try AssetName(payload: name.hexStringToData)] ?? 0)
}

private func transactionFiles(in folder: String) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folder).filter { $0.hasSuffix(".tx") }
}

/// Runs `send all` without signing and returns the transaction it wrote.
private func sendAll(
    _ mode: String, utxos: [UTxO], from: Address, to: Address,
    network: Network = .mainnet, extra: [String] = []
) async throws -> Transaction {
    try await withTemporaryFolder { folder in
        try await withLedger(try LedgerChainContext(utxos: utxos), network: network, in: folder) {
            var command = try SendMainCommand.All.parse([
                "--send-mode", mode, "--fee-payment-address", try from.toBech32(),
                "--to-address", try to.toBech32(), "--no-sign"
            ] + extra)
            try await command.run()
            let file = try #require(try transactionFiles(in: folder).first { $0.hasSuffix(".unwitnessed.tx") })
            return try Transaction.load(from: folder + "/" + file)
        }
    }
}

private func simpleTransaction() async throws -> (transaction: Transaction, input: UTxO) {
    let from = try ChainFixtures.makeAddress(seed: 0x01)
    let utxo = ChainFixtures.makeUTxO(address: from)
    return (try await sendAll("all", utxos: [utxo], from: from, to: ChainFixtures.makeAddress(seed: 0x02)), utxo)
}

@Suite("send all moves the right tokens")
struct SendAllTokensTests {

    /// The same token in two UTxOs, and a second token of that policy in a third.
    private func utxos(at address: Address) throws -> [UTxO] {
        [
            try ChainFixtures.makeUTxOWithAsset(address: address, coin: 2_000_000, policyIdHex: policy, assetNameHex: "41", quantity: 1, txIdSeed: 0x10),
            try ChainFixtures.makeUTxOWithAsset(address: address, coin: 5_000_000, policyIdHex: policy, assetNameHex: "41", quantity: 1_000_000, txIdSeed: 0x20),
            try ChainFixtures.makeUTxOWithAsset(address: address, coin: 5_000_000, policyIdHex: policy, assetNameHex: "42", quantity: 777, txIdSeed: 0x30)
        ]
    }

    @Test("lovelaces-only keeps every token at the source")
    func lovelacesOnlyKeepsTokens() async throws {
        let from = try ChainFixtures.makeAddress(seed: 0x01), to = try ChainFixtures.makeAddress(seed: 0x02)
        let tx = try await sendAll("lovelaces-only", utxos: utxos(at: from), from: from, to: to)
        #expect(totalAssets(in: tx, to: to).isEmpty)
        #expect(try quantity(of: "41", in: tx, at: from) == 1_000_001)
        #expect(try quantity(of: "42", in: tx, at: from) == 777)
    }

    @Test("assets-only and all send every token to the recipient", arguments: ["assets-only", "all"])
    func sendsEveryToken(mode: String) async throws {
        let from = try ChainFixtures.makeAddress(seed: 0x01), to = try ChainFixtures.makeAddress(seed: 0x02)
        let tx = try await sendAll(mode, utxos: utxos(at: from), from: from, to: to)
        #expect(totalAssets(in: tx, to: from).isEmpty)
        #expect(try quantity(of: "41", in: tx, at: to) == 1_000_001)
        #expect(try quantity(of: "42", in: tx, at: to) == 777)
    }

    @Test("a transaction that moves tokens the wrong way is refused")
    func refusesWrongTokens() async throws {
        let from = try ChainFixtures.makeAddress(seed: 0x01), to = try ChainFixtures.makeAddress(seed: 0x02)
        let all = totalAssets(of: try utxos(at: from))
        let toRecipient = try await sendAll("assets-only", utxos: utxos(at: from), from: from, to: to)
        let toSource = try await sendAll("lovelaces-only", utxos: utxos(at: from), from: from, to: to)

        func check(_ tx: Transaction, _ mode: AllSendMode, _ assets: MultiAsset = all) throws {
            try SendMainCommand.All.checkTokens(of: tx, mode: mode, allAssets: assets, source: from, destination: to)
        }
        try check(toRecipient, .assetsOnly)
        try check(toSource, .lovelacesOnly)
        #expect(throws: (any Error).self) { try check(toRecipient, .lovelacesOnly) }
        #expect(throws: (any Error).self) { try check(toSource, .assetsOnly) }
        #expect(throws: (any Error).self) { try check(toRecipient, .assetsOnly, all + all) }
    }

    @Test("a token total that no output can hold is refused")
    func refusesTooManyTokens() async throws {
        let from = try ChainFixtures.makeAddress(seed: 0x01), to = try ChainFixtures.makeAddress(seed: 0x02)
        let utxos = try (0x10...0x13).map {
            try ChainFixtures.makeUTxOWithAsset(address: from, coin: 5_000_000, policyIdHex: policy, assetNameHex: "41", quantity: .max, txIdSeed: UInt8($0))
        }
        await #expect(throws: ValidationError.self) {
            _ = try await sendAll("assets-only", utxos: utxos, from: from, to: to)
        }
    }
}

@Suite("Building checks the network and the confirmation")
struct BuildSafetyTests {

    @Test("an address of another network is refused")
    func refusesOtherNetwork() async throws {
        let from = try ChainFixtures.makeAddress(seed: 0x01), to = try ChainFixtures.makeAddress(seed: 0x02)
        await #expect(throws: ValidationError.self) {
            _ = try await sendAll("all", utxos: [ChainFixtures.makeUTxO(address: from)], from: from, to: to, network: .preview)
        }
        let testnet = try Address(paymentPart: to.paymentPart, network: .testnet)
        let context = try LedgerChainContext()
        try await requireSameNetwork(config: TestConfigs.make(), context: context, addresses: [("output address", to)])
        await #expect(throws: ValidationError.self) {
            try await requireSameNetwork(config: TestConfigs.make(), context: context, addresses: [("output address", testnet)])
        }
        let testContext = try LedgerChainContext(networkId: .testnet)
        await #expect(throws: ValidationError.self) {
            try await requireSameNetwork(config: TestConfigs.make(), context: testContext, addresses: [])
        }
    }

    @Test("without a terminal only --yes confirms a submission")
    func submissionNeedsYes() throws {
        #expect(try confirmSubmission(skip: true, question: "?", description: "", interactive: false))
        let error = #expect(throws: ValidationError.self) {
            _ = try confirmSubmission(skip: false, question: "?", description: "", interactive: false)
        }
        #expect(error?.message.contains("--yes") == true)
    }

    @Test("send --submit without --yes stops before anything is written")
    func submitWithoutYesWritesNothing() async throws {
        let from = try ChainFixtures.makeAddress(seed: 0x01)
        try await withTemporaryFolder { (folder: String) async throws -> Void in
            await #expect(throws: ValidationError.self) {
                try await withLedger(try LedgerChainContext(utxos: [ChainFixtures.makeUTxO(address: from)]), in: folder) {
                    var command = try SendMainCommand.All.parse([
                        "--fee-payment-address", try from.toBech32(),
                        "--to-address", try ChainFixtures.makeAddress(seed: 0x02).toBech32(), "--submit"
                    ])
                    try await command.run()
                }
            }
            #expect(try transactionFiles(in: folder).isEmpty)
        }
    }
}

@Suite("Encrypted messages")
struct EncryptedMessagePassphraseTests {

    private func decrypt(_ base64: String, passphrase: String, in folder: String) throws -> String? {
        let file = folder + "/message.bin"
        try #require(Data(base64Encoded: base64)).write(to: URL(fileURLWithPath: file))
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        process.arguments = ["enc", "-d", "-aes-256-cbc", "-pbkdf2", "-iter", "10000", "-k", passphrase, "-in", file]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(data: data, encoding: .utf8) : nil
    }

    @Test("the given passphrase encrypts the message")
    func usesGivenPassphrase() async throws {
        let from = try ChainFixtures.makeAddress(seed: 0x01)
        let tx = try await sendAll(
            "all", utxos: [ChainFixtures.makeUTxO(address: from)], from: from, to: ChainFixtures.makeAddress(seed: 0x02),
            extra: ["--message", "invoice 42 for Alice", "--encryption", "basic", "--passphrase", "my-private-words"]
        )
        guard case .alonzoMetadata(let alonzo) = tx.auxiliaryData?.data,
              case .map(let map) = alonzo.metadata?.data[674],
              case .list(let parts) = map[.text("msg")] else {
            Issue.record("The transaction has no message")
            return
        }
        let base64 = parts.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined()
        try await withTemporaryFolder { (folder: String) async throws -> Void in
            #expect(try decrypt(base64, passphrase: "my-private-words", in: folder)?.contains("Alice") == true)
            #expect(try decrypt(base64, passphrase: "cardano", in: folder)?.contains("Alice") != true)
        }
    }

    @Test("encrypting without a passphrase is an error, never the public default")
    func requiresPassphrase() {
        for passphrase in [nil, ""] as [String?] {
            #expect(throws: TransactionMessageError.self) {
                _ = try TransactionMessage.buildAuxiliaryData(messages: ["a"], encryption: .basic, passphrase: passphrase)
            }
        }
    }

    @Test("a passphrase that would not be used is refused")
    func refusesUnusedPassphrase() throws {
        for extra in [["--passphrase", "secret"], ["--encryption", "basic", "--passphrase", ""]] {
            #expect(throws: (any Error).self) {
                _ = try SendMainCommand.All.parse(["--message", "a"] + extra)
            }
        }
    }
}

@Suite("work-offline extract")
struct ExtractFilesTests {

    private func extract(_ entries: [(String?, String?)], in folder: String, flags: [String] = []) async throws {
        var transfer = OfflineTransfer()
        transfer.files = entries.map { name, text in
            OfflineTransferFileEntry(name: name, base64: text.map { Data($0.utf8).base64EncodedData() })
        }
        let file = FilePath(folder + "/transfer.json")
        try transfer.save(to: file)
        try? FileManager.default.createDirectory(atPath: folder + "/out", withIntermediateDirectories: true)
        try await Configs.$override.withValue(TestConfigs.make()) {
            var command = try WorkOfflineMainCommand.Extract.parse(["--in-file", file.string, "--out-dir", folder + "/out"] + flags)
            try await command.run()
        }
    }

    private func text(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

    @Test("writes the attached files")
    func extracts() async throws {
        try await withTemporaryFolder { (folder: String) async throws -> Void in
            try await extract([("a.addr", "A"), ("b.json", "B")], in: folder)
            #expect(text(folder + "/out/a.addr") == "A")
            #expect(text(folder + "/out/b.json") == "B")
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder + "/out").count == 2)
        }
    }

    @Test("a name that is not one plain path component stops the extraction",
          arguments: ["../outside.txt", "/outside.txt", "sub/file", ".", "..", "", "a\u{0}b", "a\nb"])
    func refusesPaths(name: String) async throws {
        try await withTemporaryFolder { (folder: String) async throws -> Void in
            for flags in [[], ["--overwrite"]] {
                await #expect(throws: (any Error).self) {
                    try await extract([("good.addr", "A"), (name, "X")], in: folder, flags: flags)
                }
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder + "/out").isEmpty)
            #expect(text(folder + "/outside.txt") == nil)
        }
    }

    @Test("an existing file is kept unless --overwrite is given, which keeps its permissions")
    func overwrite() async throws {
        try await withTemporaryFolder { (folder: String) async throws -> Void in
            let path = folder + "/out/owner.addr"
            try FileManager.default.createDirectory(atPath: folder + "/out", withIntermediateDirectories: true)
            try "REAL".write(toFile: path, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: path)

            await #expect(throws: (any Error).self) {
                try await extract([("new.addr", "N"), ("owner.addr", "X")], in: folder)
            }
            #expect(text(path) == "REAL")
            #expect(text(folder + "/out/new.addr") == nil)

            try await extract([("owner.addr", "X")], in: folder, flags: ["--overwrite"])
            #expect(text(path) == "X")
            let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber
            #expect(mode?.intValue == 0o400)
        }
    }

    @Test("a link in the output directory is never followed or replaced")
    func refusesLinks() async throws {
        try await withTemporaryFolder { (folder: String) async throws -> Void in
            try FileManager.default.createDirectory(atPath: folder + "/out", withIntermediateDirectories: true)
            try "REAL".write(toFile: folder + "/target", atomically: true, encoding: .utf8)
            try FileManager.default.createSymbolicLink(atPath: folder + "/out/a.addr", withDestinationPath: folder + "/target")
            try FileManager.default.createSymbolicLink(atPath: folder + "/out/b.addr", withDestinationPath: folder + "/missing")
            for name in ["a.addr", "b.addr"] {
                for flags in [[], ["--overwrite"]] {
                    await #expect(throws: (any Error).self) { try await extract([(name, "X")], in: folder, flags: flags) }
                }
            }
            #expect(text(folder + "/target") == "REAL")
            #expect(text(folder + "/missing") == nil)
        }
    }

    @Test("an entry without a name or content, or given twice, is an error")
    func refusesBrokenEntries() async throws {
        try await withTemporaryFolder { (folder: String) async throws -> Void in
            for entries in [[(nil, "A")], [("a", nil)], [("a", "1"), ("A", "2")]] as [[(String?, String?)]] {
                await #expect(throws: (any Error).self) { try await extract(entries, in: folder) }
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder + "/out").isEmpty)
        }
    }
}

@Suite("Submitting")
struct SubmittingTests {

    @Test("offline submit saves the transaction and sends nothing")
    func offlineSubmit() async throws {
        let (transaction, _) = try await simpleTransaction()
        try await withTemporaryFolder { (folder: String) async throws -> Void in
            let path = FilePath(folder + "/transfer.json")
            try OfflineTransfer().save(to: path)
            try transaction.save(to: folder + "/a.tx")
            let context = try OfflineTransferChainContext(filePath: path, network: .mainnet)
            try await withLedger(context, mode: .offline, in: folder) {
                var command = try TransactionMainCommand.Submit.parse(["--tx-file", folder + "/a.tx", "--yes"])
                try await command.run()
            }
            #expect(try OfflineTransfer.load(from: path).transactions.count == 1)
        }
    }

    @Test("submit needs --yes without a terminal, and accepts --cbor-hex")
    func submit() async throws {
        let (transaction, input) = try await simpleTransaction()
        let hex = try transaction.toCBORData().toHex
        let context = try LedgerChainContext(utxos: [input])
        try await withTemporaryFolder { (folder: String) async throws -> Void in
            try await withLedger(context, in: folder) {
                var refused = try TransactionMainCommand.Submit.parse(["--cbor-hex", hex])
                await #expect(throws: ValidationError.self) { try await refused.run() }
                #expect(context.submitted.isEmpty)

                context.reportedTxId = String(repeating: "f", count: 64)
                var command = try TransactionMainCommand.Submit.parse(["--cbor-hex", hex, "--yes"])
                try await command.run()
                #expect(context.submitted.count == 1)
            }
        }
    }

    @Test("a provider's transaction ID is compared with the local one")
    func reportedId() {
        #expect(checkReportedTransactionId("\"ABCD\"\n", is: "abcd"))
        #expect(!checkReportedTransactionId("ffff", is: "abcd"))
    }
}

@Suite("work-offline execute")
struct ExecuteOfflineTransactionTests {

    private func execute(_ context: LedgerChainContext, _ transaction: Transaction, flags: [String] = ["--yes"]) async throws -> OfflineTransfer {
        try await withTemporaryFolder { folder in
            var entry = OfflineTransferTransaction(txJson: OfflineTransferTransactionJSON(cborHex: try transaction.toCBORData().toHex))
            entry.fromName = "owner"
            entry.toName = "my-savings"
            var transfer = OfflineTransfer()
            transfer.transactions = [entry]
            let file = FilePath(folder + "/transfer.json")
            try transfer.save(to: file)
            try await withLedger(context, in: folder) {
                var command = try WorkOfflineMainCommand.Execute.parse(["--in-file", file.string] + flags)
                try await command.run()
            }
            return try OfflineTransfer.load(from: file)
        }
    }

    @Test("submits when every input is unspent, and records the transaction's own ID and addresses")
    func submits() async throws {
        let (transaction, input) = try await simpleTransaction()
        let context = try LedgerChainContext(utxos: [input])
        context.reportedTxId = String(repeating: "f", count: 64)
        let after = try await execute(context, transaction)
        #expect(context.submitted.count == 1)
        #expect(after.transactions.isEmpty)
        let history = try #require(after.history.last?.action?.description)
        #expect(history.contains(try transaction.transactionBody.id.payload.toHex))
        #expect(!history.contains("my-savings"))
    }

    @Test("refuses a spent or unknown input, an offline context, and a missing --yes")
    func refuses() async throws {
        let (transaction, input) = try await simpleTransaction()
        let spent = try LedgerChainContext()
        spent.spent = [input]
        let unknown = try LedgerChainContext(utxos: [ChainFixtures.makeUTxO(address: input.output.address, txIdSeed: 0x77)])
        let offline = try LedgerChainContext(utxos: [input], type: .offline)
        for context in [spent, unknown, offline] {
            await #expect(throws: (any Error).self) { _ = try await execute(context, transaction) }
            #expect(context.submitted.isEmpty)
        }
        let unconfirmed = try LedgerChainContext(utxos: [input])
        await #expect(throws: ValidationError.self) { _ = try await execute(unconfirmed, transaction, flags: []) }
        #expect(unconfirmed.submitted.isEmpty)
    }

    @Test("labels from the file cannot control the terminal")
    func labelsAreHarmless() {
        #expect(printable("my-savings\u{1B}[2A\u{1B}[2K\r\n\u{202E}x") == "my-savings[2A[2Kx")
    }

    @Test("the description shows the real recipient, amount and tokens")
    func describes() async throws {
        let from = try ChainFixtures.makeAddress(seed: 0x01), to = try ChainFixtures.makeAddress(seed: 0x66)
        let utxo = try ChainFixtures.makeUTxOWithAsset(address: from, coin: 5_000_000, policyIdHex: policy, assetNameHex: "41", quantity: 9, txIdSeed: 0x20)
        let transaction = try await sendAll("all", utxos: [utxo], from: from, to: to)
        let facts = try transactionFacts(transaction, inputs: [utxo]).joined(separator: "\n")
        #expect(facts.contains(try to.toBech32()))
        #expect(facts.contains(try from.toBech32()))
        #expect(facts.contains("9 \(policy).41"))
        #expect(facts.contains("Fee: \(transaction.transactionBody.fee)"))
    }
}

@Suite("transaction build does what it is asked")
struct BuildOptionsTests {

    private func build(_ extra: [String], in folder: String) async throws -> Transaction {
        let from = try ChainFixtures.makeAddress(seed: 0x01)
        let utxo = ChainFixtures.makeUTxO(address: from, coin: 50_000_000, txIdSeed: 0x10)
        return try await withLedger(try LedgerChainContext(utxos: [utxo]), in: folder) {
            var command = try TransactionMainCommand.Build.parse([
                "--tx-in", utxo.input.description, "--change-address", try from.toBech32(), "--out-file", folder + "/b.tx"
            ] + extra)
            try await command.run()
            return try Transaction.load(from: folder + "/b.tx")
        }
    }

    @Test("options that only cardano-cli supports are refused without it", arguments: [
        ["--mint", "5 \(policy).42"], ["--tx-in-collateral", String(repeating: "10", count: 32) + "#0"],
        ["--read-only-tx-in-reference", String(repeating: "10", count: 32) + "#0"], ["--script-invalid"],
        ["--required-signer", "a.skey"], ["--vote-file", "a.vote"], ["--proposal-file", "a.action"],
        ["--auxiliary-script-file", "a.script"], ["--json-metadata-detailed-schema"], ["--out-canonical-cbor"],
        ["--tx-total-collateral", "5"], ["--extra-args", "x"]
    ])
    func refusesUnsupported(option: [String]) async throws {
        try await withTemporaryFolder { (folder: String) async throws -> Void in
            let error = await #expect(throws: ValidationError.self) { _ = try await build(option, in: folder) }
            #expect(error?.message.contains(option[0]) == true)
            #expect(error?.message.contains("--use-cardano-cli") == true)
            #expect(try transactionFiles(in: folder).isEmpty)
        }
    }

    @Test("outputs and withdrawals that cannot be read stop the build")
    func refusesUnreadableValues() async throws {
        let to = try ChainFixtures.makeAddress(seed: 0x02).toBech32()
        try await withTemporaryFolder { (folder: String) async throws -> Void in
            for option in [
                ["--tx-out", "\(to)+2000000+5 \(policy).41"], ["--tx-out", "\(to)+1,5"], ["--tx-out", "\(to)+0"],
                ["--tx-out", "\(to)+-5"], ["--withdrawal", "\(to)+5"], ["--withdrawal", "stake1xyz+5"],
                ["--required-signer-hash", "abcd"], ["--treasury-donation", "\(UInt64.max)"],
                ["--invalid-hereafter", "-1"], ["--ttl-extra", "\(UInt64.max)"]
            ] {
                await #expect(throws: (any Error).self, "\(option)") { _ = try await build(option, in: folder) }
            }
            #expect(try transactionFiles(in: folder).isEmpty)
        }
    }

    @Test("metadata files and required signer hashes are in the transaction")
    func includesMetadataAndSigners() async throws {
        let to = try ChainFixtures.makeAddress(seed: 0x02)
        let hash = String(repeating: "ab", count: 28)
        try await withTemporaryFolder { (folder: String) async throws -> Void in
            try #"{"1":"x"}"#.write(toFile: folder + "/m.json", atomically: true, encoding: .utf8)
            let tx = try await build([
                "--tx-out", "\(try to.toBech32())+2000000", "--metadata-json-file", folder + "/m.json", "--required-signer-hash", hash
            ], in: folder)
            #expect(tx.transactionBody.outputs.contains { $0.address == to && $0.lovelace == 2_000_000 })
            #expect(tx.auxiliaryData != nil)
            #expect(tx.transactionBody.auxiliaryDataHash != nil)
            #expect(tx.transactionBody.requiredSigners?.asList.map(\.payload.toHex) == [hash])
        }
    }

    @Test("minimum UTxO refuses values and options it would ignore")
    func minimumUtxo() async throws {
        let to = try ChainFixtures.makeAddress(seed: 0x02).toBech32()
        try await withTemporaryFolder { (folder: String) async throws -> Void in
            try await withLedger(try LedgerChainContext(), in: folder) {
                for extra in [
                    ["--tx-out-value", "junk"], ["--tx-out-value", "2000000 lovelace + 5 \(policy).41"],
                    ["--tx-out-value", "2000000", "--tx-out-datum-hash", String(repeating: "0", count: 64)]
                ] {
                    var command = try TransactionMainCommand.CalculateMinRequiredUtxo.parse(["--tx-out-address", to] + extra)
                    await #expect(throws: ValidationError.self) { try await command.run() }
                }
                var command = try TransactionMainCommand.CalculateMinRequiredUtxo.parse(["--tx-out-address", to, "--tx-out-value", "2000000 lovelace"])
                try await command.run()
            }
        }
    }
}

@Suite("Updating a registered pool from the provider's answer")
struct RegisteredPoolAnswerTests {
    private let mine = PoolKeyHash(payload: Data(repeating: 0x01, count: 28))
    private let owner = VerificationKeyHash(payload: Data(repeating: 0x04, count: 28))

    private func params(pool: PoolKeyHash, network: NetworkId = .mainnet) throws -> PoolParams {
        PoolParams(
            poolOperator: pool, vrfKeyHash: VrfKeyHash(payload: Data(repeating: 3, count: 32)),
            pledge: 1, cost: 340_000_000, margin: UnitInterval(numerator: 1, denominator: 100),
            rewardAccount: RewardAccountHash(payload: try Address(stakingPart: .verificationKeyHash(owner), network: network).toBytes()),
            poolOwners: .orderedSet(try OrderedSet([owner])), relays: nil, poolMetadata: nil
        )
    }

    /// Whether the command wrote a certificate.
    private func register(_ params: PoolParams, flags: [String]) async throws -> SwiftCardanoCore.PoolRegistration {
        let context = try LedgerChainContext()
        context.pool = params
        return try await withTemporaryFolder { folder in
            try await withLedger(context, in: folder) {
                var command = try CertificateMainCommand.StakePoolRegistrationCertificate.parse([
                    "--pool-operator", try PoolOperator(poolKeyHash: mine).toBech32(), "--pledge", "100K", "--out-file", folder + "/x.cert"
                ] + flags)
                try await command.run()
                return try SwiftCardanoCore.PoolRegistration.load(from: folder + "/x.cert")
            }
        }
    }

    @Test("another pool than the requested one is refused, whatever the options")
    func refusesOtherPool() async throws {
        let other = try params(pool: PoolKeyHash(payload: Data(repeating: 0x99, count: 28)))
        await #expect(throws: (any Error).self) { _ = try await register(other, flags: ["--accept-provider-values"]) }
    }

    @Test("values that nothing confirms need --accept-provider-values without a terminal")
    func refusesUnconfirmedValues() async throws {
        let answer = try params(pool: mine)
        await #expect(throws: (any Error).self) { _ = try await register(answer, flags: []) }
        await #expect(throws: (any Error).self) {
            _ = try await register(answer, flags: ["--reward-account", owner.payload.toHex, "--owner", owner.payload.toHex])
        }
        let certificate = try await register(answer, flags: ["--accept-provider-values"])
        #expect(certificate.poolParams.poolOperator == mine)
        #expect(certificate.poolParams.pledge == 100_000_000_000)
    }

    @Test("a reward account of another network is refused")
    func refusesOtherNetwork() async throws {
        let answer = try params(pool: mine, network: .testnet)
        await #expect(throws: (any Error).self) { _ = try await register(answer, flags: ["--accept-provider-values"]) }
    }

    @Test("a value the user entered is not reported as the provider's")
    func reportsOnlyProviderValues() async throws {
        let original = PoolParamsDraft(params: try params(pool: mine))
        try await withTemporaryFolder { (folder: String) async throws -> Void in
            let keys = PoolKeyFileMatcher(directory: FilePath(folder))
            #expect(unconfirmedProviderValues(in: original, original: original, keys: keys).map(\.field)
                == [.rewardAccount, .owner(owner.payload), .vrfKey])
            var edited = original
            edited.vrfKeyHash = VrfKeyHash(payload: Data(repeating: 9, count: 32))
            edited.owners = [VerificationKeyHash(payload: Data(repeating: 8, count: 28))]
            #expect(unconfirmedProviderValues(in: edited, original: original, keys: keys).map(\.field) == [.rewardAccount])
        }
    }
}

@Suite("UTxOs that lose something when spent")
struct SpecialUTxOTests {
    @Test("UTxOs with a datum or a reference script are found")
    func findsDatumsAndScripts() throws {
        let address = try ChainFixtures.makeAddress(seed: 0x01)
        let plain = ChainFixtures.makeUTxO(address: address, txIdSeed: 0x10)
        var withDatum = ChainFixtures.makeUTxO(address: address, txIdSeed: 0x20)
        withDatum.output.datumHash = DatumHash(payload: Data(repeating: 1, count: 32))
        #expect(utxosWithDatumOrScript([plain, withDatum]).map(\.input) == [withDatum.input])
    }
}

@Suite("asset mint records and sends only what happened")
struct MintSafetyTests {

    /// Mints without signing, and returns the files in the folder afterwards.
    private func mint(_ flags: [String]) async throws -> [String] {
        let from = try ChainFixtures.makeAddress(seed: 0x01)
        let context = try LedgerChainContext(utxos: [ChainFixtures.makeUTxO(address: from, coin: 50_000_000)])
        return try await withTemporaryFolder { folder in
            let key = Data(repeating: 7, count: 32)
            let keyHash = try PaymentVerificationKey(payload: key).hash()
            let script = NativeScript.scriptPubkey(ScriptPubkey(keyHash: keyHash))
            try script.saveJSON(to: folder + "/p.policy.script")
            try script.scriptHash().payload.toHex.write(toFile: folder + "/p.policy.id", atomically: true, encoding: .utf8)
            try #"{"type":"PaymentVerificationKeyShelley_ed25519","description":"","cborHex":"5820\#(key.toHex)"}"#
                .write(toFile: folder + "/p.policy.vkey", atomically: true, encoding: .utf8)
            return try await withLedger(context, in: folder) {
                var command = try AssetMainCommand.Mint.parse([
                    "p.TOK", "--amount", "5", "--fee-payment-address", try from.toBech32(), "--no-sign"
                ] + flags)
                try await command.run()
                return try FileManager.default.contentsOfDirectory(atPath: folder)
            }
        }
    }

    @Test("a mint that is only built is not recorded as minted")
    func builtIsNotMinted() async throws {
        let files = try await mint([])
        #expect(files.contains { $0.hasSuffix(".tx") })
        #expect(!files.contains { $0.hasSuffix(".asset") })
    }

    @Test("another recipient and the cardano-cli builder are refused")
    func refusesIgnoredOptions() async throws {
        let other = try ChainFixtures.makeAddress(seed: 0x02).toBech32()
        for flags in [["--to-address", other], ["--use-cardano-cli"]] {
            await #expect(throws: ValidationError.self) { _ = try await mint(flags) }
        }
    }
}
