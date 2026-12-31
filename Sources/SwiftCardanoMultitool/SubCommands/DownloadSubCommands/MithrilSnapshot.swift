import Foundation
import SystemPackage

/// The part of `mithril-client cardano-db snapshot show --json` that tells how big a snapshot is.
struct MithrilSnapshot: Decodable, Equatable {
    struct Beacon: Decodable, Equatable {
        var immutableFileNumber: UInt64
    }
    struct Ancillary: Decodable, Equatable {
        var sizeUncompressed: UInt64?
    }

    var hash: String
    var beacon: Beacon
    var totalDbSizeUncompressed: UInt64
    var ancillary: Ancillary?
    /// The version of the node that wrote the ledger state.
    var cardanoNodeVersion: String?

    /// Reads the snapshot from the client's output, which can hold other lines.
    init(output: String) throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        for line in output.split(whereSeparator: \.isNewline) {
            if let snapshot = try? decoder.decode(MithrilSnapshot.self, from: Data(line.utf8)) {
                self = snapshot
                return
            }
        }
        throw SwiftCardanoMultitoolError.operationError(
            "Cannot read the latest snapshot from the answer of mithril-client: \(output.displaySafe())"
        )
    }

    /// Why a node cannot use the ledger state of the snapshot, or `nil` if it can.
    ///
    /// Minor releases of cardano-node change the format of the ledger state. A node that cannot
    /// read it deletes it, and computes it again from the first block.
    func problem(forNode node: ToolVersion) -> String? {
        guard let needed = cardanoNodeVersion.flatMap(ToolVersion.init(in:)),
            node.isOlderRelease(than: needed)
        else { return nil }
        return "The snapshot was made by cardano-node \(needed), and yours is \(node). An older node "
            + "cannot read its ledger state, and has to rebuild it from the first block, which can "
            + "take many hours"
    }

    /// The disk space the snapshot takes up on a disk with blocks of `blockSize` bytes.
    ///
    /// Each immutable file number has three files. Two of them are small and leave most of their
    /// last block unused, the third leaves half of it. On a disk that cannot store the attributes
    /// of a file, macOS adds a `._` file of one block to each, at least during the download. That
    /// is little on most disks, but on exFAT, with blocks of up to 1 MB and more, a download can
    /// need three times the size of the database.
    func requiredSpace(blockSize: UInt64) -> UInt64 {
        totalDbSizeUncompressed + (ancillary?.sizeUncompressed ?? 0)
            + beacon.immutableFileNumber * blockSize * 11 / 2
    }

    /// - Parameter freed: The space that deleting the existing database frees. Only called when
    ///   the available space is not enough.
    /// - Throws: If the snapshot does not fit.
    func checkSpace(
        in state: NodeDatabaseState, at path: FilePath, freed: () async throws -> UInt64
    ) async throws {
        let required = requiredSpace(blockSize: state.blockSize)
        guard state.available < required else { return }
        let freed = try await freed()
        guard state.available + freed < required else { return }

        func format(_ bytes: UInt64) -> String {
            ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
        }
        throw SwiftCardanoMultitoolError.operationError(
            "Not enough disk space at \(path): the snapshot needs about \(format(required)), and "
                + "\(format(state.available)) is available"
                + (freed > 0 ? ", or \(format(state.available + freed)) without the existing database" : "")
                + ". Nothing was deleted"
        )
    }
}
