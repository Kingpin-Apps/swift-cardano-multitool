import Foundation
import Noora
import SwiftCardanoChain
import SwiftCardanoCore

/// Print the three forms of a DRep identifier: Legacy (CIP-105) bech32, CIP-129 bech32, and the raw hex hash.
public func drepIdSummary(drep: DRep) throws {
    switch drep.credential {
        case .alwaysAbstain:
            noora.info(.alert(
                "DRep: \(.primary("ALWAYS ABSTAIN"))",
                takeaways: ["Protocol-level constant DRep — not registered on chain."]
            ))
        case .alwaysNoConfidence:
            noora.info(.alert(
                "DRep: \(.primary("ALWAYS NO CONFIDENCE"))",
                takeaways: ["Protocol-level constant DRep — not registered on chain."]
            ))
        case .verificationKeyHash, .scriptHash:
            let keyType: String = {
                switch drep.credential {
                    case .scriptHash: return "scriptHash"
                    default: return "keyHash"
                }
            }()
            noora.info(.alert(
                "DRep IDs:",
                takeaways: [
                    "Legacy CIP-105: \(.primary(try drep.id((.bech32, .cip105))))",
                    "CIP-129:        \(.primary(try drep.id((.bech32, .cip129))))",
                    "DRep HASH:      \(.primary(try drep.idHex(.cip105)))",
                    "Key Type:       \(.primary(keyType))",
                ]
            ))
    }
}

/// Print the on-chain status of a DRep using the data returned by `context.drepInfo(drep:)`.
///
/// Backend gaps surface as `N/A` plus a single `noora.warning` naming the active backend, per the
/// project's "show N/A + warn" policy:
/// - BlockFrost cannot report `deposit` or `expiry`.
/// - NodeSocket (Ogmios) cannot report `stake`.
public func drepInfoSummary(
    drep: DRep,
    info: DRepInfo,
    currentEpoch: Int,
    context: any ChainContext
) throws {
    // Status header
    switch info.status {
        case .notRegistered, .none:
            noora.error(.alert(
                "DRep Status: \(.danger("✗ Not registered on chain"))"
            ))
            return
        case .retired:
            spacedPrint("DRep Status: \(.danger("✗ Retired"))")
        case .registered:
            if let expiry = info.expiry, expiry < UInt64(clamping: currentEpoch) {
                spacedPrint(
                    "DRep Status: \(.success("✓ Registered")) — \(.danger("activity expired"))"
                )
            } else {
                spacedPrint("DRep Status: \(.success("✓ Registered"))")
            }
    }

    let depositDisplay: String
    if let deposit = info.deposit {
        depositDisplay = "\(lovelaceToAdaString(deposit)) (\(deposit) lovelaces)"
    } else {
        depositDisplay = "N/A"
    }
    spacedPrint("Deposit:        \(.primary(depositDisplay))")

    if let expiry = info.expiry {
        let expiryStyled: TerminalText = expiry < UInt64(clamping: currentEpoch)
            ? "\(.danger("\(expiry)"))"
            : "\(.success("\(expiry)"))"
        spacedPrint("Expire Epoch:   \(expiryStyled)")
    } else {
        spacedPrint("Expire Epoch:   \(.muted("N/A"))")
    }
    spacedPrint("Current Epoch:  \(.primary("\(currentEpoch)"))")

    // DRep queries go past a UTxO RPC server to the context behind it.
    let context = context.behindUTxORPC
    if context is NodeSocketChainContext {
        spacedPrint("Delegated Stake: \(.muted("N/A"))")
    } else {
        spacedPrint(
            "Delegated Stake: \(.primary("\(lovelaceToAdaString(info.stake)) (\(info.stake) lovelaces)"))"
        )
    }

    if let anchor = info.anchor {
        let anchorURL = anchor.anchorUrl.absoluteString.displaySafe()
        spacedPrint("Anchor URL:     \(.link(title: anchorURL, href: anchorURL))")
        spacedPrint("Anchor HASH:    \(.primary(anchor.anchorDataHash.payload.toHex))")
    } else {
        spacedPrint("Anchor:         \(.muted("none published"))")
    }

    // Backend-gap warning
    let backendName = String(describing: type(of: context))
    var missing: [String] = []
    if info.deposit == nil { missing.append("deposit") }
    if info.expiry == nil { missing.append("expiry") }
    if context is NodeSocketChainContext { missing.append("delegatedStake") }

    if !missing.isEmpty {
        print()
        noora.warning(.alert(
            "Backend \(.primary(backendName)) does not report: \(.danger(missing.joined(separator: ", ")))",
            takeaway: "Switch to Koios or cardano-cli mode for full coverage."
        ))
    }
}
