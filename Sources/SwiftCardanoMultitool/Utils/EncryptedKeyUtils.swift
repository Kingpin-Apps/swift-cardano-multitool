import Foundation
import Synchronization
import SystemPackage
import SwiftCardanoCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Reading signing keys that may be encrypted (`scm protect encrypt`, or generated with an
/// `enc` key-generation method).
///
/// Every command that signs goes through here, so an encrypted key works wherever a plain one
/// does. The password comes from `--decrypt-password`, `CARDANO_MULTITOOL_DECRYPT_PASSWORD` or
/// a prompt (see ``PasswordUtils/getDecryptionPassword(prompt:)``).
///
/// The SwiftCardano paths build the key in memory and never write it out. cardano-cli needs a
/// file path: the bash SPO scripts pass `--signing-key-file <(echo "${skeyJSON}")`, an open
/// descriptor scm cannot hand to the process it starts, and cardano-cli 11.2 reopens a named
/// pipe endlessly instead of reading it. So for cardano-cli the decrypted key is written to a
/// private folder (0700, file 0600) for the length of the one cardano-cli call, then deleted.
/// The folder is also deleted when scm is interrupted; one left by a killed scm is deleted on
/// the next run.
enum EncryptedKeyUtils {

    /// Whether the file at `path` is an encrypted key envelope. Files that are missing or are
    /// not text envelopes (hardware-wallet files, raw hex) are reported as not encrypted, so
    /// callers fall through to their usual handling and error messages.
    static func isEncrypted(_ path: FilePath) -> Bool {
        guard FileManager.default.fileExists(atPath: path.string),
              let envelope = try? TextEnvelope.loadRaw(from: path) else {
            return false
        }
        return envelope.isEncrypted
    }

    /// The verification key file beside an encrypted signing key (`owner.stake.skey` →
    /// `owner.stake.vkey`), so an ID or key hash can be worked out without asking for the
    /// password. `nil` when the key is not encrypted or there is no such file.
    static func verificationKeyBesideEncrypted(_ skeyPath: FilePath) -> FilePath? {
        let skey = skeyPath.string
        guard skey.hasSuffix(".skey"), isEncrypted(skeyPath) else {
            return nil
        }
        let vkey = String(skey.dropLast(".skey".count)) + ".vkey"
        return FileManager.default.fileExists(atPath: vkey) ? FilePath(vkey) : nil
    }

    /// Whether any of `paths` is an encrypted key envelope.
    static func anyEncrypted(_ paths: [FilePath]) -> Bool {
        paths.contains { isEncrypted($0) }
    }

    /// The decrypted text-envelope JSON of the key at `path`, decrypting with the password
    /// from the flag, the environment or a prompt.
    static func decryptedEnvelopeJSON(at path: FilePath) async throws -> String {
        try envelopeJSON(try await TextEnvelope.load(from: path))
    }

    /// The text-envelope JSON (`type`, `description`, `cborHex`) of an envelope that has
    /// already been decrypted.
    static func envelopeJSON(_ envelope: TextEnvelope) throws -> String {
        guard let type = envelope.type, let cborHex = envelope.cborHex else {
            throw SwiftCardanoMultitoolError.missingField("cborHex")
        }
        let fields: [String: String] = [
            "type": type,
            "description": envelope.description ?? "",
            "cborHex": cborHex,
        ]
        let data = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    /// Load a signing key, decrypting it first when the file is encrypted.
    static func signingKey(at path: FilePath) async throws -> SigningKeyType {
        guard isEncrypted(path) else {
            return try SigningKeyType.load(from: path.string)
        }
        let envelope = try await TextEnvelope.load(from: path)
        guard let cborHex = envelope.cborHex else {
            throw SwiftCardanoMultitoolError.missingField("cborHex")
        }
        return try SigningKeyType.fromCBORHex(cborHex)
    }

    /// Load any text-envelope key type (a stake pool, VRF or KES signing key, say), decrypting
    /// it first when the file is encrypted.
    static func load<Key: PayloadCBORSerializable>(_ type: Key.Type, from path: FilePath) async throws -> Key {
        guard isEncrypted(path) else {
            return try Key.load(from: path.string)
        }
        return try Key.fromTextEnvelope(try await decryptedEnvelopeJSON(at: path))
    }

    /// Run `body` with paths cardano-cli can read in place of `paths`.
    ///
    /// Unencrypted files are passed through, made absolute. Each encrypted file is decrypted
    /// up front (so every password prompt happens before cardano-cli starts) into a private
    /// folder that is deleted as soon as `body` returns or throws.
    static func withCLIReadablePaths<R>(
        _ paths: [FilePath],
        _ body: ([FilePath]) async throws -> R
    ) async throws -> R {
        guard anyEncrypted(paths) else {
            return try await body(paths.map { FileUtils.absolutePath($0) })
        }

        // Decrypt everything first, so every password prompt happens before any file exists.
        var decrypted: [String?] = []
        for path in paths {
            decrypted.append(isEncrypted(path) ? try await decryptedEnvelopeJSON(at: path) : nil)
        }

        let folder = try DecryptedKeyFolder()
        defer { folder.remove() }

        var readable: [FilePath] = []
        for (index, path) in paths.enumerated() {
            if let json = decrypted[index] {
                readable.append(try folder.write(json, name: "\(index)-\(path.lastComponent?.string ?? "key.skey")"))
            } else {
                readable.append(FileUtils.absolutePath(path))
            }
        }

        return try await body(readable)
    }

    /// Run `body` with a path cardano-cli can read `json` (a decrypted key envelope) from, in a
    /// private folder that is deleted as soon as `body` returns or throws.
    static func withDecryptedKeyFile<R>(
        _ json: String,
        name: String = "key.skey",
        _ body: (FilePath) async throws -> R
    ) async throws -> R {
        let folder = try DecryptedKeyFolder()
        defer { folder.remove() }
        return try await body(try folder.write(json, name: name))
    }

    /// ``withCLIReadablePaths(_:_:)`` for a single file.
    static func withCLIReadablePath<R>(
        _ path: FilePath,
        _ body: (FilePath) async throws -> R
    ) async throws -> R {
        try await withCLIReadablePaths([path]) { try await body($0[0]) }
    }
}

/// A private temporary folder (0700) holding decrypted keys (0600) for one cardano-cli call.
///
/// Its name carries scm's process ID, so a folder left behind by a killed scm can be recognised
/// and deleted: every scm start, and every new folder, first sweeps away those whose process is
/// gone. When scm is interrupted, ``removeAllForExit()`` deletes the folders still in use.
final class DecryptedKeyFolder {
    static let prefix = "scm-keys-"
    let path: String

    /// The folders in use. Folders are created and deleted while this is locked, so that none
    /// can appear after ``removeAllForExit()`` has run.
    private static let live = Mutex<Set<String>>([])

    init() throws {
        Self.removeAbandoned()
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(Self.prefix)\(getpid())-\(UUID().uuidString)").path
        try Self.live.withLock { live in
            try FileManager.default.createDirectory(
                atPath: path,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
            live.insert(path)
        }
        self.path = path
    }

    /// Write `contents` to a new 0600 file called `name` in this folder.
    func write(_ contents: String, name: String) throws -> FilePath {
        let file = FilePath("\(path)/\(name)")
        try FileUtils.createSecretFile(file, data: Data(contents.utf8))
        return file
    }

    func remove() {
        Self.live.withLock { live in
            try? FileManager.default.removeItem(atPath: path)
            live.remove(path)
        }
    }

    /// Delete every folder in use and keep new ones from being made. Only for a process that
    /// is about to exit: `exit` runs while the folders are locked and must not return.
    static func removeAllForExit(_ exit: () -> Never) -> Never {
        live.withLock { live in
            for path in live {
                try? FileManager.default.removeItem(atPath: path)
            }
            exit()
        }
    }

    /// Delete folders whose scm process no longer runs (it was killed before cleaning up).
    static func removeAbandoned() {
        let tmp = FileManager.default.temporaryDirectory
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: tmp.path) else { return }
        for entry in entries where entry.hasPrefix(prefix) {
            let pidText = entry.dropFirst(prefix.count).prefix { $0 != "-" }
            guard let pid = pid_t(pidText), pid != getpid() else { continue }
            // kill(pid, 0) fails with ESRCH once the process is gone.
            if kill(pid, 0) != 0 && errno == ESRCH {
                try? FileManager.default.removeItem(at: tmp.appendingPathComponent(entry))
            }
        }
    }
}
