import Foundation
import ArgumentParser
import Noora
import SystemPackage
import SwiftCardanoCore
import SwiftCardanoChain


extension WorkOfflineMainCommand {
    struct Extract: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "extract",
            abstract: "Extract embedded files from the offline transfer file.",
            discussion: """
            Decodes all files stored inside the offline transfer JSON and writes
            them to the output directory (defaults to the current directory).

            Nothing is written when a file already exists there, unless --overwrite is
            given, or when an entry's name is not a plain file name.
            """
        )

        @Option(name: [.short, .long], help: "Path to the offline transfer file.")
        var inFile: FilePath?

        @Option(name: [.short, .long], help: "Directory to extract files into (defaults to current directory).", completion: .directory)
        var outDir: FilePath?

        @Flag(name: .long, help: "Replace files that already exist in the output directory. A replaced file keeps its permissions.")
        var overwrite = false

        mutating func run() async throws {
            let config = try await MultitoolConfig.load()

            if inFile == nil {
                if let offlineFile = config.offlineFile {
                    inFile = offlineFile
                } else {
                    let cwd = FilePath(FileManager.default.currentDirectoryPath)
                    inFile = cwd.appending("offline-transfer.json")
                }
            }

            guard let inFile else {
                noora.error(.alert(
                    "No offline transfer file path could be determined.",
                    takeaways: ["Set 'offlineFile' in config or pass --in-file."]
                ))
                throw ExitCode.validationFailure
            }

            try FileUtils.checkFileExists(inFile)

            let outputDir = outDir ?? FilePath(FileManager.default.currentDirectoryPath)

            var transfer = try OfflineTransfer.load(from: inFile)

            guard !transfer.files.isEmpty else {
                noora.warning(.alert(
                    "No attached files found in the offline transfer file.",
                    takeaway: "Use 'scm work-offline attach' to embed files first."
                ))
                return
            }

            spacedPrint("Extracting \(transfer.files.count) file(s) to: \(pathComponent(outputDir.string))")

            // Check every entry first, so a refused one leaves nothing half extracted.
            let files = try transfer.files.map(Self.decode)
            try Self.checkDestinations(files.map(\.name), in: outputDir, overwrite: overwrite)

            for (name, data) in files {
                try Self.write(data, to: outputDir.appending(name), overwrite: overwrite)
                transfer.history.append(OfflineTransferHistory(action: .extractedFile(fileName: name)))

                formatPrint("  \(.success("✓")) \(.primary(name))")
            }

            try transfer.save(to: inFile)

            spacedPrint("\(.success("\(files.count) file(s) extracted successfully."))")
        }

        // MARK: - Writing

        /// The name and content of an entry.
        /// - Throws: When the name is not one plain path component or the content is unreadable.
        private static func decode(_ entry: OfflineTransferFileEntry) throws -> (name: String, data: Data) {
            guard let name = entry.name, isPlainFileName(name) else {
                throw ValidationError("The transfer file holds an entry whose name is not a plain file name: \((entry.name ?? "").debugDescription). Nothing was extracted.")
            }
            guard let base64 = entry.base64, let data = Data(base64Encoded: base64) else {
                throw ValidationError("The content of '\(name)' in the transfer file cannot be decoded. Nothing was extracted.")
            }
            return (name, data)
        }

        /// Whether `name` is a single path component that stays in the directory it is put in.
        static func isPlainFileName(_ name: String) -> Bool {
            !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 255
                && !name.unicodeScalars.contains { $0 == "/" || $0 == "\\" || CharacterSet.controlCharacters.contains($0) }
        }

        private static func checkDestinations(_ names: [String], in directory: FilePath, overwrite: Bool) throws {
            var existing: [String] = []
            var seen: Set<String> = []
            for name in names {
                // Links are looked at, not followed.
                let attributes = try? FileManager.default.attributesOfItem(atPath: directory.appending(name).string)
                if let type = attributes?[.type] as? FileAttributeType {
                    guard type == .typeRegular else {
                        throw ValidationError("'\(name)' in the output directory is a link or not a regular file, and is never replaced. Nothing was extracted.")
                    }
                    existing.append(name)
                } else if !seen.insert(name.lowercased()).inserted {
                    existing.append(name)
                }
            }
            guard overwrite || existing.isEmpty else {
                throw ValidationError("Already in the output directory, or attached more than once: \(existing.joined(separator: ", ")). Nothing was extracted. Pass --overwrite to replace, or choose another --out-dir.")
            }
        }

        /// Writes `data` to a new file beside `path`, then puts it in place.
        ///
        /// Creating the new file never opens an existing one, and putting it in place replaces
        /// the name itself, so a link at either is not followed.
        private static func write(_ data: Data, to path: FilePath, overwrite: Bool) throws {
            let attributes = try? FileManager.default.attributesOfItem(atPath: path.string)
            let permissions = (attributes?[.posixPermissions] as? NSNumber)
                .map { FilePermissions(rawValue: CModeT($0.uint16Value)) }

            let temporary = path.removingLastComponent().appending(".\(UUID().uuidString).extract")
            let file = try FileDescriptor.open(
                temporary, .writeOnly,
                options: [.create, .exclusiveCreate, .noFollow],
                permissions: permissions?.intersection(.ownerReadWrite) ?? [.ownerReadWrite, .groupRead, .otherRead]
            )
            do {
                try file.closeAfter { _ = try file.writeAll(data) }
                if let permissions {
                    try FileManager.default.setAttributes(
                        [.posixPermissions: NSNumber(value: permissions.rawValue)], ofItemAtPath: temporary.string
                    )
                }
                if overwrite {
                    guard rename(temporary.string, path.string) == 0 else { throw Errno(rawValue: errno) }
                } else {
                    // Unlike a rename, a hard link fails when the name was taken in the meantime.
                    try FileManager.default.linkItem(atPath: temporary.string, toPath: path.string)
                    try FileManager.default.removeItem(atPath: temporary.string)
                }
            } catch {
                try? FileManager.default.removeItem(atPath: temporary.string)
                throw error
            }
        }
    }
}
