import ArgumentParser
import Foundation
import Noora
import SwiftCardanoCore
import SystemPackage

/// The issue counter of a pool's operational certificates (`<pool>.cold.counter`).
///
/// Each certificate must carry a higher number than the one before it, or the network ignores
/// the new certificate. So scm only ever raises the counter, and stops when the file is missing,
/// belongs to another pool or does not match what the chain expects.
enum OpCertCounter {

    /// The option that supplies a counter, named in every message that asks for one.
    static let option = "--use-op-cert-counter"

    /// The counter to issue the next certificate with. Nothing is written.
    /// - Parameters:
    ///   - file: The counter file.
    ///   - coldVerificationKey: The pool's cold key, which the counter must belong to.
    ///   - requested: The value of ``option``, if it was used. It may raise the counter of the
    ///     file, or stand in for a missing file.
    static func next(
        file: FilePath,
        coldVerificationKey: StakePoolVerificationKey,
        requested: Int?
    ) throws -> OperationalCertificateIssueCounter {
        if let requested, requested < 0 {
            throw ValidationError("\(option) must be a non-negative integer.")
        }

        guard FileManager.default.fileExists(atPath: file.string) else {
            guard let requested else {
                noora.error(.alert(
                    "The operational certificate counter file was not found: \(.primary(file.string))",
                    takeaways: [
                        "Restore the counter file from your backup.",
                        "Or pass \(.command("\(option) <number>")) to make a new one: 0 for a pool that has never made a block, else the last number on the chain plus 1.",
                        "\(.command("scm query kes-period-info")) shows the number on the chain."
                    ]
                ))
                throw ExitCode.validationFailure
            }
            return try OperationalCertificateIssueCounter(
                counterValue: UInt(requested),
                coldVerificationKey: coldVerificationKey
            )
        }

        let current: OperationalCertificateIssueCounter
        do {
            current = try OperationalCertificateIssueCounter.load(from: file.string)
        } catch {
            noora.error(.alert(
                "The operational certificate counter file can't be read: \(.primary(file.string))",
                takeaways: ["\(error.localizedDescription)", "Restore the counter file from your backup."]
            ))
            throw ExitCode.validationFailure
        }
        guard current.validateVerificationKey(coldVerificationKey) else {
            noora.error(.alert(
                "The counter file \(.primary(file.string)) belongs to another cold key.",
                takeaways: ["Use the counter file that was made with this pool's cold keys."]
            ))
            throw ExitCode.validationFailure
        }

        guard let requested, UInt(requested) != current.counterValue else {
            return current
        }
        guard UInt(requested) > current.counterValue else {
            noora.error(.alert(
                "The counter can't be lowered from \(current.counterValue) to \(requested).",
                takeaways: [
                    "\(file.string) says the next certificate has the number \(current.counterValue).",
                    "\(TerminalText(stringLiteral: loweringHint(file: file, number: requested)))"
                ]
            ))
            throw ExitCode.validationFailure
        }
        return try OperationalCertificateIssueCounter(
            counterValue: UInt(requested),
            coldVerificationKey: coldVerificationKey
        )
    }

    /// Stop when the certificate that was just made does not suit the chain.
    /// - Parameters:
    ///   - result: The outcome of checking the certificate for its next use.
    ///   - counter: The number the certificate was issued with.
    static func requireValid(
        _ result: OpCertCheckResult,
        counter: OperationalCertificateIssueCounter,
        file: FilePath,
        poolName: String
    ) throws {
        if result.isValid { return }

        let discarded: TerminalText = "The new certificate was discarded and the counter file was not changed."
        if result.counterValid {
            noora.error(.alert(
                "The KES period of the new certificate is out of range on the chain.",
                takeaways: [discarded, "Check the clock of this computer and the genesis files of the configured network."]
            ))
        } else if result.nextChainOpCertCount > Int(clamping: counter.counterValue) {
            noora.error(.alert(
                "The certificate has the number \(counter.counterValue), but the chain expects \(result.nextChainOpCertCount).",
                takeaways: [
                    discarded,
                    "Run \(.command("scm generate node-operational-certificate --pool-name \(poolName) \(option) \(result.nextChainOpCertCount)"))."
                ]
            ))
        } else {
            noora.error(.alert(
                "The certificate has the number \(counter.counterValue), but the chain expects \(result.nextChainOpCertCount).",
                takeaways: [
                    discarded,
                    "The pool has not made a block with its last certificate yet. It can keep using that certificate until its KES keys expire.",
                    "\(TerminalText(stringLiteral: loweringHint(file: file, number: result.nextChainOpCertCount)))"
                ]
            ))
        }
        throw ExitCode.validationFailure
    }

    /// Store the finished certificate and then the raised counter.
    ///
    /// Neither is kept without the other: a certificate whose number the file does not count
    /// would lead to a second one with the same number.
    static func store(
        certificate: Data,
        at certificateFile: FilePath,
        counter: OperationalCertificateIssueCounter,
        at counterFile: FilePath
    ) throws {
        guard let json = try counter.toTextEnvelope() else {
            throw SwiftCardanoMultitoolError.valueError("The operational certificate counter can't be encoded.")
        }
        try FileUtils.createSecretFile(certificateFile, data: certificate, mode: 0o400)
        do {
            try FileUtils.replaceSecretFile(counterFile, data: Data(json.utf8), mode: 0o400)
        } catch {
            unlink(FileUtils.absolutePath(certificateFile).string)
            throw error
        }
    }

    private static func loweringHint(file: FilePath, number: Int) -> String {
        "If you are sure that no certificate with a higher number is in use, move \(file.string) to another folder and run the command again with \(option) \(number)."
    }
}
