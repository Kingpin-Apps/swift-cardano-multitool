import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Dispatch
import SystemPackage
import ArgumentParser
import Noora
#if canImport(CryptoKit)
import CryptoKit
#elseif canImport(Crypto)
import Crypto
#endif

// MARK: - Install Method

enum InstallMethod: String, CaseIterable, AlignedChoiceDescribable, ExpressibleByArgument {
    case binary
    case docker
    case appleContainer = "apple-container"

    var name: String {
        switch self {
            case .binary: return "Binary"
            case .docker: return "Docker"
            case .appleContainer: return "Apple Container"
        }
    }

    var details: String {
        switch self {
            case .binary: return "Download and install the pre-built binary for your platform."
            case .docker: return "Pull the official Docker image."
            case .appleContainer: return "Pull using Apple's container CLI (macOS only)."
        }
    }

    /// Available methods for the current platform
    static var available: [InstallMethod] {
        #if os(macOS)
        return allCases
        #else
        return [.binary, .docker]
        #endif
    }

    /// Only the methods this platform can use appear in help and shell completion.
    static var allValueStrings: [String] {
        available.map(\.rawValue)
    }
}

// MARK: - GitHub API Types

struct GitHubRelease: Decodable, Sendable {
    let tagName: String
    let assets: [GitHubAsset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case assets
    }
}

struct GitHubAsset: Decodable, Sendable {
    let name: String
    let browserDownloadUrl: String
    /// The checksum of the file, as `sha256:<hex>`.
    var digest: String?

    enum CodingKeys: String, CodingKey {
        case name, digest
        case browserDownloadUrl = "browser_download_url"
    }
}

// MARK: - Platform Detection

enum CurrentPlatform {
    #if os(macOS)
    static let os = "macos"
    static let osAlternates = ["macos", "darwin", "apple", "mac-"]
    #elseif os(Linux)
    static let os = "linux"
    static let osAlternates = ["linux"]
    #else
    static let os = "unknown"
    static let osAlternates: [String] = []
    #endif

    #if arch(arm64)
    static let arch = "arm64"
    static let archAlternates = ["arm64", "aarch64", "silicon"]
    #elseif arch(x86_64)
    static let arch = "x86_64"
    static let archAlternates = ["x86_64", "amd64", "x64", "linux64"]
    #else
    static let arch = "unknown"
    static let archAlternates: [String] = []
    #endif
}

// MARK: - Install Utilities

/// Fetch the latest GitHub release for a given owner/repo.
func fetchLatestRelease(owner: String, repo: String) async throws -> GitHubRelease {
    let url = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/releases/latest")!
    var request = URLRequest(url: url)
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")

    let (data, response) = try await URLSession.shared.data(for: request)
    guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        throw SwiftCardanoMultitoolError.downloadFailed(url, "GitHub API returned HTTP \(code). Check rate limits or repo name.")
    }
    return try JSONDecoder().decode(GitHubRelease.self, from: data)
}

/// Find the best matching asset for the current platform and architecture.
/// Matches at least one OS keyword AND at least one arch keyword, and excludes unwanted keywords.
func findMatchingAsset(
    in release: GitHubRelease,
    osKeywords: [String] = CurrentPlatform.osAlternates,
    archKeywords: [String] = CurrentPlatform.archAlternates,
    excludeKeywords: [String] = ["sha256", "checksum", ".sig", ".asc", "source", "-src", "-debug", "windows", "-win",
                                ".exe", ".deb", ".rpm", ".pkg", ".js", "sbom", "docker"]
) -> GitHubAsset? {
    let lowerOs = osKeywords.map { $0.lowercased() }
    let lowerArch = archKeywords.map { $0.lowercased() }
    let lowerExclude = excludeKeywords.map { $0.lowercased() }

    func firstMatch(arch keywords: [String]) -> GitHubAsset? {
        release.assets.first { asset in
            let name = asset.name.lowercased()
            let matchesOs = lowerOs.isEmpty || lowerOs.contains(where: { name.contains($0) })
            let matchesArch = keywords.isEmpty || keywords.contains(where: { name.contains($0) })
            let noExcluded = lowerExclude.allSatisfy { !name.contains($0) }
            return matchesOs && matchesArch && noExcluded
        }
    }

    if let match = firstMatch(arch: lowerArch) { return match }
    #if os(macOS) && arch(arm64)
    // Some tools have only an Intel build for the Mac, which Rosetta runs.
    if archKeywords == CurrentPlatform.archAlternates {
        return firstMatch(arch: ["x86_64", "amd64", "x64"])
    }
    #endif
    return nil
}

/// Default install directory: ~/.local/bin
func defaultInstallDirectory() -> URL {
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin")
}

/// Download a release asset into a directory, and verify it against the checksum GitHub has for it.
func downloadAsset(_ asset: GitHubAsset, to directory: URL) async throws -> URL {
    guard let url = URL(string: asset.browserDownloadUrl) else {
        throw SwiftCardanoMultitoolError.operationError("Invalid download URL: \(asset.browserDownloadUrl)")
    }
    let (downloaded, response) = try await URLSession.shared.download(from: url)
    defer { try? FileManager.default.removeItem(at: downloaded) }
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard status == 200 else {
        throw SwiftCardanoMultitoolError.downloadFailed(url, "The server returned HTTP \(status).")
    }
    if let digest = asset.digest {
        try verifyDigest(digest, of: downloaded, name: asset.name)
    }
    let destination = directory.appendingPathComponent(url.lastPathComponent)
    try FileManager.default.moveItem(at: downloaded, to: destination)
    return destination
}

/// Throws if a file does not have the given `sha256:<hex>` checksum.
func verifyDigest(_ digest: String, of file: URL, name: String) throws {
    let prefix = "sha256:"
    guard digest.hasPrefix(prefix) else {
        throw SwiftCardanoMultitoolError.operationError("Unsupported checksum for \(name): \(digest)")
    }
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    var hasher = SHA256()
    while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
        hasher.update(data: chunk)
    }
    let actual = hasher.finalize().map { String(format: "%02x", $0) }.joined()
    guard actual == digest.dropFirst(prefix.count).lowercased() else {
        throw SwiftCardanoMultitoolError.operationError(
            "The checksum of \(name) does not match the one on GitHub, so it was not installed"
        )
    }
}

/// Extract a .tar.gz, .tgz, .tar.bz2, or .zip archive into a destination directory.
func extractArchive(at archivePath: URL, to destinationDir: URL) throws {
    try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    let name = archivePath.lastPathComponent.lowercased()

    if name.hasSuffix(".tar.gz") || name.hasSuffix(".tgz") {
        process.arguments = ["tar", "xzf", archivePath.path, "-C", destinationDir.path]
    } else if name.hasSuffix(".tar.bz2") {
        process.arguments = ["tar", "xjf", archivePath.path, "-C", destinationDir.path]
    } else if name.hasSuffix(".zip") {
        process.arguments = ["unzip", "-o", "-q", archivePath.path, "-d", destinationDir.path]
    } else {
        throw SwiftCardanoMultitoolError.operationError("Unsupported archive format: \(archivePath.lastPathComponent)")
    }

    try process.run()
    process.waitUntilExit()

    guard process.terminationStatus == 0 else {
        throw SwiftCardanoMultitoolError.operationError(
            "Archive extraction failed (exit \(process.terminationStatus)): \(archivePath.lastPathComponent)"
        )
    }
}

/// Recursively search a directory for a regular file with the given name.
/// An executable file goes first, because a shell completion can have the same name.
func findBinary(named binaryName: String, in directory: URL) -> URL? {
    guard let enumerator = FileManager.default.enumerator(
        at: directory,
        includingPropertiesForKeys: [.isRegularFileKey]
    ) else { return nil }

    var fallback: URL?
    for case let url as URL in enumerator {
        guard url.lastPathComponent == binaryName else { continue }
        let isRegular = (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile ?? false
        guard isRegular else { continue }
        if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        fallback = fallback ?? url
    }
    return fallback
}

/// Find a binary that has the platform in its name, such as `cardano-cli-aarch64-darwin`.
func findPlatformBinary(named binaryName: String, in directory: URL) -> URL? {
    let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)
    let names = (files?.compactMap { ($0 as? URL)?.lastPathComponent } ?? []).filter { name in
        name.hasPrefix(binaryName + "-")
            && CurrentPlatform.osAlternates.contains { name.lowercased().contains($0) }
            && CurrentPlatform.archAlternates.contains { name.lowercased().contains($0) }
    }
    return names.first.flatMap { findBinary(named: $0, in: directory) }
}

/// The libraries next to a binary that it names, or that one of those libraries names.
func librariesNeeded(by binary: URL) throws -> [URL] {
    var others = try FileManager.default.contentsOfDirectory(
        at: binary.deletingLastPathComponent(), includingPropertiesForKeys: nil
    ).filter {
        ["dylib", "so", "node"].contains($0.pathExtension) || $0.lastPathComponent.contains(".so.")
    }
    var needed: [URL] = []
    var toRead = [binary]
    while let file = toRead.popLast(), !others.isEmpty {
        let content = try Data(contentsOf: file, options: .mappedIfSafe)
        let found = others.filter { content.range(of: Data($0.lastPathComponent.utf8)) != nil }
        others.removeAll(where: found.contains)
        needed += found
        toRead += found
    }
    return needed
}

/// Unpack a downloaded archive, or take the file as the binary itself, and return the binary.
func unpackBinary(named binaryName: String, from file: URL, to directory: URL) throws -> URL {
    let fm = FileManager.default
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)

    let name = file.lastPathComponent.lowercased()
    if [".tar.gz", ".tgz", ".tar.bz2", ".zip"].contains(where: name.hasSuffix) {
        try extractArchive(at: file, to: directory)
    } else {
        try fm.copyItem(at: file, to: directory.appendingPathComponent(binaryName))
    }

    guard let binary = findBinary(named: binaryName, in: directory)
        ?? findPlatformBinary(named: binaryName, in: directory)
    else {
        throw SwiftCardanoMultitoolError.fileNotFound(FilePath(directory.appendingPathComponent(binaryName).path))
    }
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
    return binary
}

/// Install a binary, with the libraries it needs that are next to it, and return where it is.
///
/// Each file is copied next to its destination first and then renamed over it, so an update that
/// fails leaves the old binary, and one that is running keeps its file.
@discardableResult
func installBinary(_ binary: URL, named binaryName: String, to installDir: URL) throws -> URL {
    let fm = FileManager.default
    try fm.createDirectory(at: installDir, withIntermediateDirectories: true)

    let libraries = try librariesNeeded(by: binary)

    // Copy everything before the first rename. Most failures, such as a full disk, happen here.
    var staged: [(from: URL, to: URL)] = []
    defer { for file in staged { try? fm.removeItem(at: file.from) } }
    for (source, name) in libraries.map({ ($0, $0.lastPathComponent) }) + [(binary, binaryName)] {
        let temporary = installDir.appendingPathComponent(".\(name).\(UUID().uuidString)")
        staged.append((temporary, installDir.appendingPathComponent(name)))
        try fm.copyItem(at: source.resolvingSymlinksInPath(), to: temporary)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: temporary.path)
    }
    for file in staged {
        guard rename(file.from.path, file.to.path) == 0 else {
            throw SwiftCardanoMultitoolError.operationError(
                "Could not write \(file.to.path): \(String(cString: strerror(errno)))"
            )
        }
    }
    return installDir.appendingPathComponent(binaryName)
}

/// Pull a Docker or Apple Container image using the specified CLI command.
///
/// Routes through `Processes.current` so tests can stub the invocation via
/// `RecordedProcessRunner`.
func pullContainerImage(cli: String, image: String) async throws {
    let outcome = try await Processes.current.run(
        URL(fileURLWithPath: "/usr/bin/env"),
        arguments: [cli, "pull", image],
        environment: nil
    )
    guard outcome.exitCode == 0 else {
        throw SwiftCardanoMultitoolError.operationError(
            "\(cli) pull failed (exit \(outcome.exitCode)) for image: \(image)"
        )
    }
}

/// Run a foreground binary process, forwarding SIGINT/SIGTERM for graceful shutdown.
/// Resolves a bare binary name via `which`; absolute paths are used as-is.
func runForegroundProcess(
    binary: String,
    arguments: [String],
    environment: [String: String]? = nil
) async throws {
    // Resolve executable URL
    let execURL: URL
    if binary.hasPrefix("/") {
        execURL = URL(fileURLWithPath: binary)
    } else {
        let which = Process()
        which.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        which.arguments = [binary]
        let pipe = Pipe()
        which.standardOutput = pipe
        which.standardError = Pipe()
        try which.run()
        which.waitUntilExit()
        guard which.terminationStatus == 0 else {
            throw SwiftCardanoMultitoolError.operationError(
                "'\(binary)' not found in PATH. Install it first with: scm install \(binary)"
            )
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let path = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !path.isEmpty else {
            throw SwiftCardanoMultitoolError.operationError("Could not resolve path for '\(binary)'")
        }
        execURL = URL(fileURLWithPath: path)
    }

    let process = Process()
    process.executableURL = execURL
    process.arguments = arguments
    process.standardInput = FileHandle.standardInput
    process.standardOutput = FileHandle.standardOutput
    process.standardError = FileHandle.standardError
    if let env = environment {
        var merged = ProcessInfo.processInfo.environment
        for (k, v) in env { merged[k] = v }
        process.environment = merged
    }

    signal(SIGINT,  SIG_IGN)
    signal(SIGTERM, SIG_IGN)

    let sigintSource  = DispatchSource.makeSignalSource(signal: SIGINT,  queue: .global())
    let sigtermSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())

    var runError: Error?

    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        process.terminationHandler = { _ in continuation.resume() }

        do {
            try process.run()
            let pid = process.processIdentifier
            sigintSource.setEventHandler  { _ = kill(pid, SIGINT)  }
            sigtermSource.setEventHandler { _ = kill(pid, SIGTERM) }
            sigintSource.resume()
            sigtermSource.resume()
        } catch {
            runError = error
            continuation.resume()
        }
    }

    sigintSource.cancel()
    sigtermSource.cancel()
    signal(SIGINT,  SIG_DFL)
    signal(SIGTERM, SIG_DFL)

    if let error = runError {
        throw SwiftCardanoMultitoolError.operationError(
            "Failed to start '\(binary)': \(error.localizedDescription)"
        )
    }
    guard process.terminationStatus == 0 else {
        throw SwiftCardanoMultitoolError.operationError(
            "'\(binary)' exited with status \(process.terminationStatus)"
        )
    }
}

/// Warn if the install directory is not present in the user's PATH.
func warnIfNotInPath(_ installDir: URL) {
    let pathEnv = ProcessInfo.processInfo.environment["PATH"] ?? ""
    let homeExpanded = installDir.path.replacingOccurrences(
        of: FileManager.default.homeDirectoryForCurrentUser.path,
        with: "~"
    )
    if !pathEnv.split(separator: ":").map(String.init).contains(installDir.path) {
        noora.warning(.alert(
            "\(homeExpanded) is not in your PATH.",
            takeaway: "Add this to your shell profile: export PATH=\"\(installDir.path):$PATH\""
        ))
    }
}
