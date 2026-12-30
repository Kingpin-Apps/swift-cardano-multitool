import ArgumentParser
import Foundation
import Noora
import SwiftCardanoCore
import SwiftNaCl
import SystemPackage

/// Distinguishes the call-site of `verifyAnchor` so temp-file labels and (in the future) any
/// kind-specific warnings can vary. The verification itself — blake2b hash check + CIP-100
/// signature verification via cardano-signer — is identical for every CIP-100 anchor.
public enum AnchorKind: String, Sendable {
    case drepRegistration = "DRepAnchor"
    case voteRationale    = "VoteAnchor"
    case committeeMetadata = "CommitteeAnchor"
    case governanceAction = "GovActionAnchor"
}

/// What `verifyAnchor` found out about the document behind an anchor.
public enum AnchorVerification: Equatable, Sendable {
    /// The document was downloaded and has the anchor's hash.
    case matches
    /// The document has another hash than the anchor.
    case mismatch(expected: String, computed: String)
    /// The document could not be downloaded, so nothing is known about it.
    case unavailable(String)
}

/// Options of the commands that put an anchor on chain.
struct AnchorCheckOptions: ParsableArguments {
    @Flag(name: .long, help: "Continue without checking that the anchor's document can be downloaded and has its hash.")
    var skipAnchorVerify: Bool = false

    @OptionGroup var fetchOptions: RemoteFetchOptions
}

/// Back-compat forwarder. Prefer `verifyAnchor(anchor:config:kind:)`.
@discardableResult
public func verifyDRepAnchor(
    anchor: Anchor,
    config: MultitoolConfig,
    allowPrivateHosts: Bool = false
) async throws -> AnchorVerification {
    try await verifyAnchor(
        anchor: anchor,
        config: config,
        kind: .drepRegistration,
        allowPrivateHosts: allowPrivateHosts
    )
}

/// Stop unless the document behind `anchor` can be downloaded and has the anchor's hash.
///
/// Every command that puts an anchor on chain calls this before it builds anything: an
/// anchor whose document is missing or different cannot be corrected afterwards.
/// `skip` is the command's `--skip-anchor-verify`.
func requireVerifiedAnchor(
    _ anchor: Anchor,
    config: MultitoolConfig,
    kind: AnchorKind,
    skip: Bool,
    allowPrivateHosts: Bool
) async throws {
    // No option allows this one: such a hash can never match a document.
    guard anchor.anchorDataHash.payload.count == 32 else {
        throw SwiftCardanoMultitoolError.valueError(
            "An anchor hash has 32 bytes (64 hex characters), but this one has \(anchor.anchorDataHash.payload.count)."
        )
    }
    if skip {
        noora.warning(.alert(
            "The anchor was not checked, because of --skip-anchor-verify.",
            takeaway: "\(anchor.anchorUrl.absoluteString.displaySafe())"
        ))
        return
    }

    let problem: String
    switch try await verifyAnchor(anchor: anchor, config: config, kind: kind, allowPrivateHosts: allowPrivateHosts) {
        case .matches:
            return
        case .mismatch(let expected, let computed):
            problem = "The document at the anchor URL has the hash \(computed), not \(expected)."
        case .unavailable(let reason):
            problem = "The document at the anchor URL could not be checked. \(reason)"
    }
    throw SwiftCardanoMultitoolError.operationError(
        "\(problem) Correct the anchor, or pass --skip-anchor-verify to continue without this check."
    )
}

/// Download the anchor URL, compare the blake2b-256 hash of the document with the anchor's, then
/// run `cardano-signer verify --cip100` for per-author CIP-100 JSON-LD signature verification.
///
/// Prints what it finds and returns whether the document matches; it does not throw when it does
/// not. The author signatures are only reported: they are optional, and they do not change the
/// result. They are skipped with a warning when `cardano-signer` is not configured / installed.
@discardableResult
public func verifyAnchor(
    anchor: Anchor,
    config: MultitoolConfig,
    kind: AnchorKind = .drepRegistration,
    allowPrivateHosts: Bool = false
) async throws -> AnchorVerification {
    let anchorText = anchor.anchorUrl.absoluteString
    let queryURL: URL
    do {
        queryURL = try HashUtils.anchorDownloadURL(anchorText)
    } catch {
        let reason = displaySafe(error)
        noora.warning(.alert("Anchor STATUS: \(.danger("cannot be downloaded"))", takeaway: "\(reason)"))
        return .unavailable(reason)
    }

    let shownURL = queryURL.absoluteString.displaySafe()
    spacedPrint("Query URL:      \(.link(title: shownURL, href: shownURL))")

    let document: Data
    do {
        document = try await noora.progressStep(
            message: "Downloading anchor content...",
            successMessage: "Anchor content downloaded.",
            errorMessage: "Failed to download anchor content.",
            showSpinner: true
        ) { _ in
            try await HashUtils.downloadAnchorData(anchorText, allowPrivateHosts: allowPrivateHosts)
        }
    } catch {
        let reason = displaySafe(error)
        noora.warning(.alert("Anchor STATUS: \(.danger("download failed"))", takeaway: "\(reason)"))
        return .unavailable(reason)
    }

    let expected = anchor.anchorDataHash.payload.toHex
    let computed = try HashUtils.anchorDataHash(document)
    guard computed == expected else {
        noora.warning(.alert(
            "Anchor Status: \(.danger("✗ HASH does not match!"))",
            takeaway: "On-chain: \(.muted(expected)) / Computed: \(.muted(computed))"
        ))
        return .mismatch(expected: expected, computed: computed)
    }
    spacedPrint("Anchor Status:  \(.success("✓ File-Content-HASH is OK"))")

    guard (try? JSONSerialization.jsonObject(with: document)) != nil else {
        noora.warning(.alert(
            "Anchor Data: \(.danger("not valid JSON"))",
            takeaway: "The document has no CIP-100 author signatures to check."
        ))
        return .matches
    }
    await reportAnchorAuthors(document: document, config: config, kind: kind)
    return .matches
}

/// Print the CIP-100 author signatures of a document, checked with cardano-signer.
private func reportAnchorAuthors(document: Data, config: MultitoolConfig, kind: AnchorKind) async {
    // Write to a temp file so cardano-signer can read it.
    let tmpFile = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(kind.rawValue)URLContent-\(UUID().uuidString).tmp")
    do {
        try document.write(to: tmpFile, options: .withoutOverwriting)
    } catch {
        noora.warning(.alert(
            "Could not write anchor content to temp file: \(.danger(displaySafe(error)))",
            takeaway: "Skipping CIP-100 signature verification."
        ))
        return
    }
    defer { try? FileManager.default.removeItem(at: tmpFile) }

    // CIP-100 verify via cardano-signer.
    //
    // We resolve the binary path from config directly and exec it via Process rather than going
    // through `CardanoSigner(configuration:)`. The high-level wrapper's `version()` call runs
    // `cardano-signer help`, which exits with code 1 in current builds (even when the help screen
    // prints fine) — that throws during init and we never reach `verify`. This bypass avoids the
    // upstream bug; consider PRing swift-cardano-utils to use `--version` instead of `help`.
    let signerPath = config.cardano?.signer
    guard let signerPath, FileManager.default.isExecutableFile(atPath: signerPath.string) else {
        noora.warning(.alert(
            "CIP-100 verify skipped: \(.danger("cardano-signer not configured or not executable"))",
            takeaway: "Set `cardano.signer` in your config to a working cardano-signer binary (e.g. `scm install cardano-signer`)."
        ))
        return
    }

    let output: Data
    do {
        // cardano-signer exits 0 when verification succeeds and 1 when it fails; both print the
        // per-author results as JSON, so the exit code is not an error here.
        output = try await noora.progressStep(
            message: "Running cardano-signer verify --cip100...",
            successMessage: "CIP-100 verification complete.",
            errorMessage: "CIP-100 verification failed.",
            showSpinner: true
        ) { _ in
            try await SystemProcessRunner(timeout: 120).run(
                URL(fileURLWithPath: signerPath.string),
                arguments: ["verify", "--cip100", "--data-file", tmpFile.path, "--json-extended"]
            ).stdout
        }
    } catch {
        noora.warning(.alert("Anchor Data: \(.danger("✗ \(displaySafe(error))"))"))
        return
    }
    print()

    // cardano-signer emits a JSON object with optional `errorMsg` and an `authors` array.
    guard let json = try? JSONSerialization.jsonObject(with: output) as? [String: Any] else {
        noora.warning(.alert("Anchor Data: \(.danger("could not parse cardano-signer JSON output"))"))
        return
    }

    let authors = (json["authors"] as? [[String: Any]]) ?? []
    let errorMsg = (json["errorMsg"] as? String) ?? ""
    let declared = declaredAuthorKeys(in: document)

    if authors.isEmpty {
        // CIP-100 author signatures are optional. cardano-signer reports `errorMsg: "missing
        // authors field"` (or similar) when none are declared — that's normal for unsigned
        // governance metadata, not a verification failure.
        spacedPrint("Author Sigs:    \(.muted("none declared (CIP-100 authors are optional)"))")
        return
    }

    var lines: [TerminalText] = []
    for (index, author) in authors.enumerated() {
        let name = ((author["name"] as? String) ?? "(unnamed)").displaySafe()
        let valid = (author["valid"] as? Bool) ?? false
        let icon: TerminalText = valid
            ? "\(.success("✓"))"
            : "\(.danger("✗"))"
        // The document itself says who its authors are; only the key is proven.
        let key = (author["publicKey"] as? String)
            ?? (declared.count == authors.count ? declared[index] : nil)
            ?? "(unknown)"
        lines.append("Signature: \(icon) \(.primary(name)) — key \(.muted(key.displaySafe()))")
    }
    lines.append("The names are the document's own claim. Compare the keys with keys you know.")
    noora.info(.alert("Author Signatures:", takeaways: lines))

    // Surface any errorMsg only when authors were actually declared — at that point a
    // non-empty errorMsg signals a real verification problem (bad signature, malformed
    // entry, etc.), not just "nothing was signed".
    if !errorMsg.isEmpty {
        noora.warning(.alert("Author verification: \(.danger(errorMsg.displaySafe()))"))
    }
}

/// The public key each author of a CIP-100 document lists, in the document's order.
private func declaredAuthorKeys(in document: Data) -> [String?] {
    let json = (try? JSONSerialization.jsonObject(with: document)) as? [String: Any]
    let authors = (json?["authors"] as? [[String: Any]]) ?? []
    return authors.map { ($0["witness"] as? [String: Any])?["publicKey"] as? String }
}
