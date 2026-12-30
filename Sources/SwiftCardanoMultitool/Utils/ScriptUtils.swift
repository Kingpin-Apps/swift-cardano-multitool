import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SwiftCardanoChain
import SwiftCardanoCIPs
import SwiftCardanoUtils
import SwiftCardanoCore
import SwiftCardanoExplorers
import Logging
import Noora
import ArgumentParser
import SystemPackage

/// Print a divider line in the terminal, with optional character customization- defaults to "-"
/// - Parameter char: The character to use for the divider line (default is "-")
func printDivider(_ char: Character = "-") {
    
    func terminalWidth() -> Int {
        var size = winsize()
        // glibc types ioctl's request as UInt; Darwin accepts TIOCGWINSZ directly.
#if canImport(Glibc)
        let request = UInt(TIOCGWINSZ)
#else
        let request = TIOCGWINSZ
#endif
        if ioctl(STDOUT_FILENO, request, &size) == 0 {
            return Int(size.ws_col)
        }
        return 80  // fallback
    }
    let divider = String(repeating: char, count: terminalWidth())
    spacedPrint("\n\(divider)")
}

/// Task-local override for the chain context factory.
///
/// When set (typically by tests), `getContext(config:)` short-circuits and returns
/// the override instead of constructing a real chain context from the config.
/// Production code never sets this; production callers always receive the real
/// context derived from `config.mode`.
public enum Contexts {
    @TaskLocal public static var override: (any ChainContext)?
}

/// Wraps a failure that occurred *after* Lite mode was already attempted, so the
/// auto-mode fallback chain doesn't redundantly retry Lite mode a second time.
private struct LiteModeFallbackError: Error {
    let underlying: Error
}

/// Get the appropriate chain context based on the multitool configuration
/// - Parameter config: The multitool configuration
/// - Returns: An instance of `ChainContext`
public func getContext(config: MultitoolConfig) async throws -> any ChainContext {
    
    if let override = Contexts.override {
        return override
    }
    
    func fallbackToLiteMode(config: MultitoolConfig, syncProgress: Double? = nil) async throws -> any ChainContext {
        noora.warning(
            .alert(
                "\(.danger("The node is not synced. Sync progress: \(syncProgress ?? 0)%."))",
                takeaway: "Falling back to \(.primary("Lite")) mode."
            )
        )
        
        print()
        
        do {
            return try await getLiteContext(config: config)
        } catch {
            // Signal that Lite mode has already been attempted so the auto-mode
            // handler doesn't retry it a second time.
            throw LiteModeFallbackError(underlying: error)
        }
    }
    
    func getOnlineContext(config: MultitoolConfig) async throws -> any ChainContext {
        let logger = getLogger(config: config)
        
        if let cardanoConfig = config.cardano {
            do {
                let cli = try await CardanoCLI(
                    configuration: Config(cardano: cardanoConfig),
                    logger: logger
                )
                
                try await cli.checkOnline()
                
                return try await CardanoCliChainContext(cli: cli)
            } catch SwiftCardanoUtilsError.binaryNotFound {
                guard let socketPath = cardanoConfig.socket else {
                    throw SwiftCardanoMultitoolError.invalidConfiguration(
                        "Cardano node socket path is required for online mode when cardano-cli is not available."
                    )
                }
                
                let nodeSocketContext = NodeSocketChainContext(
                    socketPath: socketPath,
                    network: cardanoConfig.network
                )
                
                let chainTip = try await nodeSocketContext.chainTip()
                guard let syncProgress = chainTip.syncProgress,
                      let syncProgressDouble = Double(syncProgress) else {
                    throw SwiftCardanoUtilsError
                        .invalidOutput(
                            "Could not parse syncProgress as Double: \(String(describing: chainTip.syncProgress))"
                        )
                }
                
                if syncProgressDouble < 100.0 {
                    return try await fallbackToLiteMode(config: config)
                } else {
                    return nodeSocketContext
                }
            } catch SwiftCardanoUtilsError.nodeNotSynced(let syncProgress) {
                return try await fallbackToLiteMode(config: config, syncProgress: syncProgress)
            }
        } else if let ogmiosConfig = config.ogmios {
            let ogmiosContext = try await OgmiosChainContext(
                host: ogmiosConfig.host,
                port: ogmiosConfig.port
            )

            // Kupo answers address and output lookups; everything else still goes to Ogmios.
            if let kupoURL = await healthyKupoURL(config: config.kupo, logger: logger) {
                return try KupoChainContext(url: kupoURL, wrapping: ogmiosContext)
            }
            return ogmiosContext
        } else {
            return try await fallbackToLiteMode(config: config)
        }
    }
    
    func getLiteContext(config: MultitoolConfig) async throws -> any ChainContext {
        let cardanoConfig = try getCardanoConfig(config: config)
        
        if let blockfrostContext = try await getBlockfrostCompatibleContext(
            config: config, network: cardanoConfig.network
        ) {
            return blockfrostContext
        } else if let koiosApiKey = config.koiosApiKey {
            return try await KoiosChainContext(
                apiKey: koiosApiKey,
                network: cardanoConfig.network
            )
        } else {
            return try await KoiosChainContext(
                network: cardanoConfig.network
            )
        }
    }
    
    /// The Blockfrost-compatible context the config asks for, or `nil` when it sets
    /// neither a key nor a base URL.
    ///
    /// `blockfrost_base_url` wins over `blockfrost_provider`, so any compatible server
    /// (a self-hosted Dolos or Yaci Store) works, with or without a key.
    func getBlockfrostCompatibleContext(
        config: MultitoolConfig, network: Network
    ) async throws -> (any ChainContext)? {
        if let baseUrl = config.blockfrostBaseUrl {
            return try await BlockFrostChainContext(
                projectId: config.blockfrostProjectId,
                network: network,
                basePath: baseUrl
            )
        }
        guard let key = config.blockfrostProjectId else { return nil }
        switch try BlockfrostCompatibleProviderName(config.blockfrostProvider) {
        case .blockfrost:
            return try await BlockFrostChainContext(projectId: key, network: network)
        case .demeter:
            return try await DemeterChainContext(apiKey: key, network: network, environmentVariable: nil)
        case .iagonInsight:
            return try await IagonInsightChainContext(apiKey: key, network: network, environmentVariable: nil)
        case .nexus:
            return try await NexusChainContext(apiKey: key, network: network, environmentVariable: nil)
        }
    }

    func getDevkitContext(config: MultitoolConfig) throws -> any ChainContext {
        let yaciConfig = config.yaci ?? .default()
        let network = yaciConfig.network

        // Everything else in scm — address building, explorer links, the token
        // registry — takes its network from [cardano]. A devnet is a testnet,
        // so a mainnet [cardano] block paired with devkit mode would have those
        // build mainnet addresses for a chain that cannot hold them.
        if config.cardano?.network == .mainnet {
            noora.warning(
                .alert(
                    "\(.danger("Mode is \(Mode.devkit.rawValue) but [cardano] network is mainnet."))",
                    takeaway: "Set \(.primary("network")) under \(.primary("[cardano]")) to the devnet's magic (\(.primary("\(yaciConfig.networkMagic ?? YaciConfig.defaultNetworkMagic)"))) so addresses are built for the devnet."
                )
            )
            print()
        }

        return try YaciDevkitChainContext(
            apiURL: yaciConfig.apiUrl,
            adminURL: yaciConfig.adminUrl,
            network: network
        )
    }
    
    func getOfflineContext(config: MultitoolConfig) async throws -> any ChainContext {
        guard let offlineFile = config.offlineFile else {
            throw SwiftCardanoMultitoolError.invalidConfiguration(
                "Offline file path is required for offline mode."
            )
        }
        
        let cardanoConfig = try getCardanoConfig(config: config)
        
        return try OfflineTransferChainContext(
            filePath: offlineFile,
            network: cardanoConfig.network
        )
    }
    
    let logger = getLogger(config: config)

    switch config.mode {
        case .auto:
            do {
                return await withUTxORPC(try await getOnlineContext(config: config), config: config, logger: logger)
            }
            catch {
                // Resolve the Lite-mode failure, attempting Lite mode only if
                // the online path didn't already do so (avoids a redundant,
                // duplicate-logging second attempt).
                let liteError: Error
                if let alreadyTried = error as? LiteModeFallbackError {
                    liteError = alreadyTried.underlying
                } else {
                    do {
                        return await withUTxORPC(try await getLiteContext(config: config), config: config, logger: logger)
                    } catch {
                        liteError = error
                    }
                }
                
                // Only cascade to offline mode if an offline transfer file
                // actually exists. Otherwise surface the real Lite-mode failure
                // rather than a confusing missing/undecodable
                // offline-transfer.json error — the offline file should only be
                // required when we genuinely fall back to offline mode.
                if let offlineFile = config.offlineFile,
                   FileManager.default.fileExists(atPath: offlineFile.string) {
                    return try await getOfflineContext(config: config)
                }
                throw liteError
            }
        case .online:
            do {
                return await withUTxORPC(try await getOnlineContext(config: config), config: config, logger: logger)
            } catch let error as LiteModeFallbackError {
                // Surface the underlying Lite-mode error, not the internal wrapper.
                throw error.underlying
            }
        case .lite:
            return await withUTxORPC(try await getLiteContext(config: config), config: config, logger: logger)
        case .devkit:
            return try getDevkitContext(config: config)
        case .offline:
            return try await getOfflineContext(config: config)
            
    }
}

public func stakeAddressInfoSummary(
    stakeAddressInfo: [SwiftCardanoCore.StakeAddressInfo],
    config: MultitoolConfig,
    protocolParams: ProtocolParameters
) async throws {
    let entries = stakeAddressInfo.count
    let entryStr = entries == 1 ? "entry" : "entries"
    spacedPrint(
        "\(.success("\(entries) \(entryStr)")) found for the Stake Address!"
    )
    
    // Build StakeAddressInfo table data
    let headers: [TableCellStyle] = [
        .plain("Index"),
        .primary("Rewards"),
        .primary("Delegated to Pool")
    ]
    
    var rows: [StyledTableRow] = []
    
    for (idx, info) in stakeAddressInfo.enumerated() {
        let stakeDelegation: TableCellStyle
        
        if info.stakeDelegation == nil {
            stakeDelegation = .danger("✗ Not Delegated")
        } else {
            stakeDelegation = .primary(try info.stakeDelegation!.id())
        }
        
        rows.append([
            .plain("\(idx + 1)"),
            .primary("\(lovelaceToAdaString(UInt64(info.rewardAccountBalance))) (\(info.rewardAccountBalance) lovelaces)"),
            stakeDelegation
        ])
    }
    
    noora.table(headers: headers, rows: rows)
    
    guard !stakeAddressInfo.isEmpty,
          let stakeAddressInfo = stakeAddressInfo.first else {
        noora.error(.alert(
            "Stake Registration: \(.danger("✗ Not Registered"))",
            takeaways: [
                "Register the stake address before withdrawing rewards.",
                "Use 'generate stake-address-registration' command to register."
            ]
        ))
        throw ExitCode.failure
    }
    
    spacedPrint(
        "\nStaking Address is \(.success("✓ Registered")) on the chain with a deposit of \(.primary("\(stakeAddressInfo.stakeRegistrationDeposit ?? 0)")) lovelaces"
    )
    
    if stakeAddressInfo.rewardAccountBalance == 0 {
        noora.warning(.alert(
            "Rewards Balance: \(.danger("0 lovelaces"))",
            takeaway: "No rewards available to withdraw. Wait for rewards to accumulate before claiming."
            
        ))
    } else {
        spacedPrint(
            "Rewards Balance: \(.primary(lovelaceToAdaString(UInt64(stakeAddressInfo.rewardAccountBalance)))) \(.muted("(\(stakeAddressInfo.rewardAccountBalance) lovelaces)"))"
        )
    }
    
    
    // If delegated to a pool, show the current pool ID
    if let poolOperator = stakeAddressInfo.stakeDelegation {
        spacedPrint(
            "\nAccount is delegated to a Pool with ID: \(.primary(try poolOperator.id()))"
        )
        
        let cardanoConfig = try getCardanoConfig(config: config)
        
        let blockchainExplorer = config.blockchainExplorer.explorer(
            network: cardanoConfig.network
        )
        // Networks without a public explorer (devnets, guildnet, sanchonet)
        // have no pool page; the pool data itself is still worth printing.
        if let poolURL = try? blockchainExplorer.viewPool(pool: poolOperator) {
            spacedPrint("\(.link(title:poolURL.absoluteString, href: poolURL.absoluteString))")
        }
        
        let koiosContext = try await KoiosChainContext(
            apiKey: config.koiosApiKey,
            network: cardanoConfig.network
        )
        
        let poolInfo = try await noora.progressStep(
            message: "Fetching stake pool info...",
            successMessage: "Successfully retrieved stake pool info.",
            errorMessage: "Failed to retrieve stake pool info.",
            showSpinner: true
        ) { updateMessage in
            return try await withRetry() {
                try await koiosContext.poolInfo(poolIds: [poolOperator.id()])
            }
        }
        
        if let poolDetails = poolInfo.first {
            noora.info(.alert(
                "Delegated Stake Pool Details:",
                takeaways: [
                    "Name: \((poolDetails.metaJson?.name ?? "N/A").displaySafe())",
                    "Ticker: \((poolDetails.metaJson?.ticker ?? "N/A").displaySafe())",
                    "Status: \(poolDetails.poolStatus.map { "\($0)" } ?? "N/A")",
                    "Pledge: \((poolDetails.pledge ?? "N/A").displaySafe())",
                    "Live Pledge: \((poolDetails.livePledge ?? "N/A").displaySafe())",
                    "Live Stake: \((poolDetails.liveStake ?? "N/A").displaySafe())",
                    "Block Count: \(poolDetails.blockCount ?? 0)"
                ]
            ))
        } else {
            noora.warning(.alert(
                "Failed to retrieve details for stake pool ID: \(try poolOperator.id())"
            ))
        }
    } else {
        spacedPrint(
            "\n\(.danger("Account is not delegated to a Pool."))"
        )
    }
    
    
    // Show the current status of the voteDelegation
    if let voteDelegation = stakeAddressInfo.voteDelegation {
        
        spacedPrint(
            "\nDRep Delegation: \(.success("✓ Delegated"))"
        )
        
        switch voteDelegation.credential {
            case .alwaysNoConfidence:
                noora.info(.alert(
                    "Voting-Power of Staking Address is currently set to: \(.primary("ALWAYS NO CONFIDENCE"))"
                ))
            case .alwaysAbstain:
                noora.info(.alert(
                    "Voting-Power of Staking Address is currently set to: \(.primary("ALWAYS ABSTAIN"))"
                ))
            case .scriptHash(_):
                noora.info(.alert(
                    "Voting-Power of Staking Address is delegated to the following DRep-Script:",
                    takeaways: [
                        "CIP129 DRep-ID: \(.primary(try voteDelegation.id((.bech32, .cip129))))",
                        "Legacy DRep-ID: \(.primary(try voteDelegation.id((.bech32, .cip105))))",
                        "DRep-HASH: \(.primary(try voteDelegation.id((.hex, .cip105))))",
                    ]
                ))
            case .verificationKeyHash(_):
                let drepId = try voteDelegation.id((.bech32, .cip129))
                noora.info(.alert(
                    "Voting-Power of Staking Address is delegated to the following DRep: \(.primary(drepId))",
                    takeaways: [
                        "CIP129 DRep-ID: \(.primary(try voteDelegation.id((.bech32, .cip129))))",
                        "Legacy DRep-ID: \(.primary(try voteDelegation.id((.bech32, .cip105))))",
                        "DRep-HASH: \(.primary(try voteDelegation.id((.hex, .cip105))))",
                    ]
                ))
        }
    } else {
        
        spacedPrint(
            "\(.danger("Voting-Power of Staking Address is not delegated to a DRep."))"
        )
        
        if protocolParams.protocolVersion.major >= 10 {
            noora.warning(.alert(
                "\(.danger("⚠️  You need to delegate your stake account to a DRep in order to claim your rewards!"))",
                takeaway: "Run the appropriate generate and register command to delegate your stake account to a DRep."
            ))
        }
    }
    
    if let govActionDeposits = stakeAddressInfo.govActionDeposits,
       govActionDeposits.isEmpty == false {
        noora.info(.alert(
            "👀 Staking Address is used in the following \(govActionDeposits.count) governance action(s):",
            takeaways: try govActionDeposits
                .map({ (key: String, value: UInt64) in
                    // `key` is "<64-hex-txHash>#<index>" (cardano-cli natural form, the
                    // shape Koios returns); `value` is the deposit in lovelace.
                    // GovActionID(argument:) is the only constructor that already accepts
                    // the txHash#index form (init(from:) is bech32-only and init(from:Primitive)
                    // wants a typed pair, not the combined key). Reused as a general-purpose
                    // parser here despite the ArgumentParser-flavored name.
                    guard let govActionID = GovActionID(argument: key) else {
                        return "\(.danger(key.displaySafe())) -> \(.primary("\(lovelaceToAdaString(value)) deposit (unparseable governance action ID)"))"
                    }
                    return "\(.primary(try govActionID.id())) -> \(.primary("\(lovelaceToAdaString(value)) deposit"))"
                })
        ))
    }
    print()
    
}

/// Display a summary of UTXOs
/// - Parameters:
///   - utxos: Array of UTXOs to summarize
///   - config: The multitool configuration
///   - queryTokenRegistry: Whether to query the token registry for asset metadata (not yet implemented)
public func utxoSummary(
    utxos: [UTxO],
    config: MultitoolConfig,
    queryTokenRegistry: Bool = false
) async throws {
    let utxoStr = utxos.count == 1 ? "UTxO" : "UTxOs"
    spacedPrint(
        "\(.success("\(utxos.count) \(utxoStr)")) found on the Source Address!"
    )
    
    // Calculate total lovelaces
    let totalLovelaces = utxos.reduce(UInt64(0)) { $0.addingClamped(UInt64($1.output.amount.coin)) }
    
    // Collect all assets
    struct AssetInfo {
        let policyId: String
        let assetName: String
        let amount: String
        let assetType: AssetType
        
        enum AssetType {
            case adaHandleCIP68(String)      // $adahandle cip-68 (Own)
            case adaHandleVirtual(String)    // $adahandle virtual
            case adaHandleReference(String)  // $adahandle reference
            case adaHandleCIP25(String)      // $adahandle cip-25
            case standard                     // regular asset
            
            var displayName: String {
                switch self {
                    case .adaHandleCIP68(let handle):
                        return "ADA Handle(Own): $\(handle)"
                    case .adaHandleVirtual(let handle):
                        return "ADA Handle(Vir): $\(handle)"
                    case .adaHandleReference(let handle):
                        return "ADA Handle(Ref): $\(handle)"
                    case .adaHandleCIP25(let handle):
                        return "ADA Handle: $\(handle)"
                    case .standard:
                        return ""
                }
            }
        }
        
        var fingerprint: String {
            let encoded = try? CIP14.encodeAsset(
                policyId: .hexString(policyId),
                assetName: .hexString(assetName)
            )
            return encoded.flatMap { $0 } ?? ""
        }
    }
    
    var allAssets: [AssetInfo] = []
    var allPolicyIds: Set<String> = []
    
    // Track assets per UTxO for detailed listing
    var assetsPerUtxo: [(index: UInt16, txHash: String, ada: String, datumHash: String?, assets: [AssetInfo])] = []
    
    // Build UTxO table data
    let utxoHeaders: [TableCellStyle] = [
        .primary("Idx"),
        .primary("Hash"),
        .primary("Amount"),
        .primary("URL"),
    ]
    
    var utxoRows: [StyledTableRow] = []
    
    let cardanoConfig = try getCardanoConfig(config: config)
    
    for utxo in utxos {
        let output = utxo.output
        let txHash = utxo.input.transactionId.description
        let index = utxo.input.index
        
        var amountDisplay = lovelaceToAdaFormatString(UInt64(output.amount.coin))
        
        // Add datum hash info if present
        if output.datumHash != nil {
            amountDisplay += " [Datum]"
        }
        
        let amount = output.amount
        
        // Process multi-assets and collect asset info
        var utxoAssetCount = 0
        var utxoAssets: [AssetInfo] = []
        if !amount.multiAsset.isEmpty {
            for (policyId, assets) in amount.multiAsset.data {
                let policyIdHex = policyId.description
                allPolicyIds.insert(policyIdHex)
                
                for (assetName, assetAmount) in assets.data.elements {
                    let assetNameHex = assetName.payload.toHex
                    
                    // Detect asset type and handle ADA Handle variants
                    let assetType: AssetInfo.AssetType
                    
                    if let adaHandlePolicyId = config.adaHandlePolicy.forNetwork(
                        cardanoConfig.network
                    ),
                       policyIdHex == adaHandlePolicyId {
                        
                        // Check for ADA Handle variants based on prefix (first 8 hex chars)
                        let prefix = assetNameHex.prefix(8)
                        
                        switch prefix {
                            case "000de140":  // CIP-68 (Own)
                                let handleName = String(assetNameHex.dropFirst(8))
                                let handleBytes = Data(hex: handleName)
                                if let handleStr = String(data: handleBytes, encoding: .utf8) {
                                    assetType = .adaHandleCIP68(handleStr)
                                } else {
                                    assetType = .standard
                                }
                                
                            case "00000000":  // Virtual
                                let handleName = String(assetNameHex.dropFirst(8))
                                let handleBytes = Data(hex: handleName)
                                if let handleStr = String(data: handleBytes, encoding: .utf8) {
                                    assetType = .adaHandleVirtual(handleStr)
                                } else {
                                    assetType = .standard
                                }
                                
                            case "000643b0":  // Reference
                                let handleName = String(assetNameHex.dropFirst(8))
                                let handleBytes = Data(hex: handleName)
                                if let handleStr = String(data: handleBytes, encoding: .utf8) {
                                    assetType = .adaHandleReference(handleStr)
                                } else {
                                    assetType = .standard
                                }
                                
                            default:  // CIP-25 (standard ADA Handle)
                                let handleBytes = Data(hex: assetNameHex)
                                if let handleStr = String(data: handleBytes, encoding: .utf8) {
                                    assetType = .adaHandleCIP25(handleStr)
                                } else {
                                    assetType = .standard
                                }
                        }
                    } else {
                        // Regular asset
                        assetType = .standard
                    }
                    
                    let assetInfo = AssetInfo(
                        policyId: policyIdHex,
                        assetName: assetNameHex,
                        amount: "\(assetAmount)",
                        assetType: assetType
                    )
                    allAssets.append(assetInfo)
                    utxoAssets.append(assetInfo)
                    
                    utxoAssetCount += 1
                }
            }
            
            // Append compact asset count to the amount display
            let assetLabel = utxoAssetCount == 1 ? "asset" : "assets"
            amountDisplay += " + \(utxoAssetCount) \(assetLabel)"
        }
        
        // Track per-UTxO assets for detailed listing
        if !utxoAssets.isEmpty {
            assetsPerUtxo.append((
                index: index,
                txHash: txHash,
                ada: lovelaceToAdaFormatString(UInt64(output.amount.coin)),
                datumHash: output.datumHash?.description,
                assets: utxoAssets
            ))
        }
        
        // Build transaction explorer URL
        let explorerUrl: String
        let explorer = config.blockchainExplorer.explorer(
            network: cardanoConfig.network
        )
        do {
            let url = try explorer.viewTransaction(
                transactionId: utxo.input.transactionId
            )
            explorerUrl = url.absoluteString
        } catch {
            explorerUrl = txHash
        }
        
        utxoRows.append([
            .plain("\(index)"),
            .primary(txHash),
            .success(amountDisplay),
            .muted(explorerUrl)
        ])
    }
    
    // Display UTxO table
    noora.table(headers: utxoHeaders, rows: utxoRows)
    
    spacedPrint(
        "Total ADA on the Address: \(.success("\(lovelaceToAdaString(totalLovelaces)) / \(totalLovelaces) lovelaces"))"
    )
    
    // Display a detailed asset table for each UTxO that has assets,
    // titled with the UTxO summary.
    if !allAssets.isEmpty {
        spacedPrint(
            "\(.success("\(allAssets.count) Asset-Type(s) / \(allPolicyIds.count) different PolicyIDs")) found on the Address!"
        )
        
        let assetHeaders: [TableCellStyle] = [
            .primary("PolicyID"),
            .primary("Asset-Name"),
            .primary("Amount"),
            .primary("Fingerprint")
        ]
        
        for utxoEntry in assetsPerUtxo {
            let assetLabel = utxoEntry.assets.count == 1 ? "asset" : "assets"
            
            var heading: TerminalText = "\(utxoEntry.txHash)#\(utxoEntry.index) — \(.success(utxoEntry.ada)) — \(utxoEntry.assets.count) \(assetLabel)"
            if let datumHash = utxoEntry.datumHash {
                heading = "\(heading)  [DatumHash: \(.muted(datumHash))]"
            }
            print("\n\(heading)")
            
            var assetRows: [StyledTableRow] = []
            
            for asset in utxoEntry.assets {
                let assetNameDisplay: String
                let cellStyle: TableCellStyle
                
                // Display asset name based on type
                switch asset.assetType {
                    case .adaHandleCIP68(_),
                            .adaHandleVirtual(_),
                            .adaHandleReference(_),
                            .adaHandleCIP25(_):
                        cellStyle = .accent(asset.assetType.displayName.displaySafe())
                        
                    case .standard:
                        let assetNameBytes = asset.assetName.hexStringToData
                        if let decoded = String(data: assetNameBytes, encoding: .utf8) {
                            assetNameDisplay = decoded.displaySafe()
                        } else {
                            assetNameDisplay = asset.assetName
                        }
                        cellStyle = .plain(assetNameDisplay)
                }
                
                assetRows.append([
                    .muted(asset.policyId),
                    cellStyle,
                    .success("\(asset.amount)"),
                    .muted(asset.fingerprint)
                ])
            }
            
            noora.table(headers: assetHeaders, rows: assetRows)
        }
        print()
    }
}

/// Get the multitool version and formatted network info text for display
/// - Parameter config: The multitool configuration - used to determine network info
/// - Returns: A tuple containing the version and formatted network info text
/// - Throws: An error if the version cannot be retrieved or if the configuration is invalid
public func getVersionAndInfoText(config: MultitoolConfig) async throws -> (String, TerminalText) {
    let infoString: TerminalText
    
    let cardanoConfig = try getCardanoConfig(config: config)
    if cardanoConfig.network == .mainnet {
        infoString = "\(.success("\(cardanoConfig.network.description.capitalized)"))"
    } else {
        guard let testnetMagic = cardanoConfig.network.testnetMagic else {
            throw SwiftCardanoMultitoolError.invalidConfiguration(
                "Testnet magic number is required for testnet networks."
            )
        }
        infoString = "\(.danger("Testnet: \(cardanoConfig.network.description.capitalized)")) \(.danger("(magic \(testnetMagic))"))"
    }
    
    return (Version.number, infoString)
}

/// Display version and network info for the active tool.
/// - Parameters:
///   - config: The multitool configuration
///   - tool: The backend tool whose version information to display
public func printToolInfo(
    config: MultitoolConfig,
    tool: Tool
) async throws -> Void {
    let (version, infoString) = try await getVersionAndInfoText(config: config)
    
    var takeaways: [TerminalText]  = [
        "Scripts-Mode: \(.accent("\(config.mode.rawValue.capitalized)"))",
        "Platform: \(.info(ProcessInfo.processInfo.operatingSystemVersionString))",
        infoString
    ]
    
    switch tool {
        case .cardanoCLI:
            let cli = try await CardanoCLI(
                configuration: config.toSwiftCardanoUtilsConfig()
            )
            
            let cliVersion = try await cli.version()
            
            takeaways.insert("Cardano-CLI: \(.primary(cliVersion))", at: 0)
            
        case .swiftCardano:
            let swiftCardanoVersion = SwiftCardanoCore.version!
            
            takeaways
                .insert(
                    "SwiftCardanoCore: \(.primary(String(describing: swiftCardanoVersion)))",
                    at: 0
                )
    }
    
    noora.info(
        .alert(
            "SwiftCardanoMultitool v\(version)",
            takeaways: takeaways
        )
    )
    spacedPrint("")
}

/// Display context and environment info to the user
/// - Parameters:
///  - config: The multitool configuration
///  - context: The chain context to query for info
/// - Throws: An error if the version cannot be retrieved or if the configuration is invalid
public func printContextInfo(
    config: MultitoolConfig,
    context: (any ChainContext)? = nil
) async throws -> Void {
    let (version, infoString) = try await getVersionAndInfoText(config: config)
    
    var takeaways: [TerminalText] = [
        context?.name != nil ? "Chain Context: \(.primary("\(context!.name)"))" : "No Chain Context",
        "Scripts-Mode: \(.accent("\(config.mode.rawValue.capitalized)"))",
        "Platform: \(.info(ProcessInfo.processInfo.operatingSystemVersionString))",
        infoString
    ]
    
    if context?.behindUTxORPC is CardanoCliChainContext {
        
        let cli = try await CardanoCLI(
            configuration: config.toSwiftCardanoUtilsConfig()
        )
        
        let node = try await CardanoNode(
            configuration: config.toSwiftCardanoUtilsConfig()
        )
        
        let cliVersion = try await cli.version()
        let nodeVersion = try await node.version()
        
        takeaways.append("Cardano-CLI: \(.primary(cliVersion))")
        takeaways.append("Cardano-Node: \(.primary(nodeVersion))")
    }
    
    noora.info(
        .alert(
            "SwiftCardanoMultitool v\(version)",
            takeaways: takeaways
        )
    )
    spacedPrint("")
}

// MARK: - Get Current Protocol Parameters

/// Retrieves the current protocol parameters from the chain context and saves them to a file
/// - Parameters:
///   - context: The chain context to use for querying protocol parameters
///   - protocolParamsFile: The file path to save protocol parameters
///   - quiet: Whether to suppress progress messages and spinner (default is false)
/// - Returns: The retrieved protocol parameters
public func getProtocolParameters(
    context: any ChainContext,
    protocolParamsFile: FilePath? = nil,
    quiet: Bool = false
) async throws -> ProtocolParameters {
    
    let protocolParams: ProtocolParameters
    if !quiet {
        protocolParams = try await noora.progressStep(
            message: "Querying protocol parameters...",
            successMessage: "Successfully retrieved protocol parameters.",
            errorMessage: "Failed to retrieve protocol parameters.",
            showSpinner: true
        ) { updateMessage in
            return try await context.protocolParameters()
        }
    } else {
        protocolParams = try await context.protocolParameters()
    }
    
    if let protocolParamsFile = protocolParamsFile {
        try protocolParams.save(to: protocolParamsFile.string, overwrite: true)
    }
    
    return protocolParams
}

// MARK: - Chain State Querying

/// Queries the current chain state (tip and TTL).
/// - Parameters:
///   - context: The chain context to use for querying
///   - config: The multitool configuration
/// - Returns: A tuple containing the current tip and calculated TTL
public func queryChainState(
    context: any ChainContext,
    config: MultitoolConfig,
) async throws -> (tip: Int, ttl: Int) {
    // Query chain state
    print(noora.format(
        "\n\(.primary("━━━ Querying Chain State ━━━"))\n"
    ))
    
    let tip = try await noora.progressStep(
        message: "Querying blockchain tip...",
        successMessage: "Successfully retrieved the blockchain tip.",
        errorMessage: "Failed to retrieve the blockchain tip.",
        showSpinner: true
    ) { updateMessage in
        return try await context.lastBlockSlot()
    }
    
    let cardanoConfig = try getCardanoConfig(config: config)
    
    let ttl = tip + cardanoConfig.ttlBuffer
    
    return (tip, ttl)
}

/// Displays chain info to the user
/// - Parameters:
///   - context: The chain context to use for querying
///   - tip: The current tip of the blockchain
///   - ttl: The calculated TTL value
public func displayChainInfo(
    context: any ChainContext,
    tip: Int,
    ttl: Int?
) async throws {
    // Display chain info
    print(noora.format(
        "\n\(.primary("━━━ Chain Status ━━━"))\n"
    ))
    
    let ttlNote = ttl.map { "(setting TTL[invalid_hereafter] to \($0))" }
        ?? "(no TTL — the transaction never expires)"
    spacedPrint(
        "Current Slot-Height: \(.primary("\(tip)")) \(.muted(ttlNote))"
    )
    
    spacedPrint(
        "Current Epoch: ~\(try await context.epoch())"
    )
}

/// Checks the size of the transaction against protocol limits
/// - Parameters:
///  - transaction: The transaction to check
///  - protocolParameters: The protocol parameters containing size limits
/// - Throws: ExitCode.failure if the transaction exceeds size limits
public func checkTransactionSize(
    transaction: Transaction,
    protocolParameters: ProtocolParameters
) throws -> Void {
    let cborHex = try transaction.toCBORHex()
    let txSize = cborHex.count / 2 // Each byte is represented by 2 hex characters
    let maxTxSize = protocolParameters.maxTxSize
    
    if txSize > maxTxSize {
        noora.error(.alert(
            "Transaction size exceeds the maximum allowed size.",
            takeaways: [
                "Transaction size: \(txSize) bytes",
                "Maximum allowed size: \(maxTxSize) bytes",
                "Consider reducing the number of inputs or outputs."
            ]
        ))
        throw ExitCode.failure
    } else {
        spacedPrint(
            "\nTransaction size: \(.primary("\(txSize) bytes")) (within the limit of \(maxTxSize) bytes)"
        )
    }
}

// MARK: - Signing Without Chain Data

/// The chain context for commands that only sign, witness or assemble, or
/// `nil` in offline mode. Those steps read no chain data, so offline they
/// must not depend on the offline transfer file, which may be missing,
/// stale or written by another scm version.
public func getSigningContext(config: MultitoolConfig) async throws -> (any ChainContext)? {
    if Contexts.override == nil, config.mode == .offline {
        return nil
    }
    return try await getContext(config: config)
}

/// Checks the signed transaction's size when there is a chain context to
/// read `maxTxSize` from; offline, the node checks it on submission.
public func checkSignedTransactionSize(
    _ transaction: Transaction,
    context: (any ChainContext)?
) async throws {
    guard let context else {
        noora.info("Offline mode: the transaction size is checked when it is submitted.")
        return
    }
    try checkTransactionSize(
        transaction: transaction,
        protocolParameters: try await getProtocolParameters(context: context)
    )
}

/// Witnesses `transaction` with each key, as `TxBuilder.transactions.witness`
/// does, without the chain context a `TxBuilder` needs.
public func witnessTransaction(
    _ transaction: Transaction,
    keys: [SigningKeyType]
) throws -> [VerificationKeyWitness] {
    let txBodyHash = try transaction.transactionBody.hash()
    return try keys.map { key in
        VerificationKeyWitness(
            vkey: try key.toVerificationKeyType(),
            signature: try key.sign(data: txBodyHash)
        )
    }
}

/// Adds `vkeyWitnesses` to the transaction's witness set, as
/// `TxBuilder.transactions.assemble` does, without a chain context.
public func assembleTransaction(
    _ transaction: Transaction,
    vkeyWitnesses: [VerificationKeyWitness]
) -> Transaction {
    var witnessSet = transaction.transactionWitnessSet
    if let existing = witnessSet.vkeyWitnesses {
        witnessSet.vkeyWitnesses = .list(existing.asList + vkeyWitnesses)
    } else {
        witnessSet.vkeyWitnesses = .nonEmptyOrderedSet(NonEmptyOrderedSet(vkeyWitnesses))
    }
    return Transaction(
        transactionBody: transaction.transactionBody,
        transactionWitnessSet: witnessSet,
        valid: transaction.valid,
        auxiliaryData: transaction.auxiliaryData
    )
}

/// The URL of the Kupo server in `[kupo]`, if it answers its health check.
///
/// Generated configs always carry a `[kupo]` block, so a configured host is no sign
/// that Kupo is running. Anything short of a 200 from `/health` (unreachable, or
/// still syncing) returns `nil` and the caller keeps its context without Kupo.
func healthyKupoURL(config: KupoConfig?, logger: Logger) async -> URL? {
    guard let config, let port = config.port else { return nil }

    // `0.0.0.0` is where Kupo listens, not an address to connect to.
    let host = (config.host == nil || config.host == "0.0.0.0") ? "localhost" : config.host!
    guard let url = URL(string: "http://\(host):\(port)") else { return nil }

    var request = URLRequest(url: url.appendingPathComponent("health"))
    request.timeoutInterval = 2
    request.setValue("application/json", forHTTPHeaderField: "Accept")

    do {
        let (_, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode
        guard status == 200 else {
            logger.info("Kupo at \(url) answered /health with \(status.map(String.init) ?? "no status"); not using it.")
            return nil
        }
        return url
    } catch {
        logger.info("Kupo at \(url) is unreachable (\(error.localizedDescription)); not using it.")
        return nil
    }
}

public func getCardanoConfig(config: MultitoolConfig) throws -> CardanoConfig {
    guard let cardanoConfig = config.cardano else {
        noora.error(
            .alert(
                "Cardano configuration not found in multitool config.",
                takeaways: [
                    "Make sure your config file includes a [cardano] section with the necessary network information."
                ]
            )
        )
        throw ExitCode.failure
    }
    
    return cardanoConfig
}
