import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Dispatch
import SystemPackage
import ArgumentParser
import Noora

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
    /// The digest GitHub computed when the asset was uploaded, as `sha256:<hex>`.
    var digest: String? = nil

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadUrl = "browser_download_url"
        case digest
    }

    /// The SHA-256 digest in lowercase hex, when GitHub gives one.
    var sha256: String? {
        guard let digest = digest?.lowercased(), digest.hasPrefix("sha256:") else { return nil }
        let hex = digest.dropFirst("sha256:".count)
        guard hex.count == 64, hex.allSatisfy(\.isHexDigit) else { return nil }
        return String(hex)
    }
}

/// The option of every command that installs a release from GitHub.
struct ReleaseInstallOptions: ParsableArguments {
    @Flag(name: .long, help: "Install a release file even when GitHub gives no SHA-256 digest to check it with.")
    var allowUnverified: Bool = false
}

// MARK: - Platform Detection

enum CurrentPlatform {
    #if os(macOS)
    static let os = "macos"
    static let osAlternates = ["macos", "darwin", "apple"]
    #elseif os(Linux)
    static let os = "linux"
    static let osAlternates = ["linux"]
    #else
    static let os = "unknown"
    static let osAlternates: [String] = []
    #endif

    #if arch(arm64)
    static let arch = "arm64"
    static let archAlternates = ["arm64", "aarch64"]
    #elseif arch(x86_64)
    static let arch = "x86_64"
    static let archAlternates = ["x86_64", "amd64"]
    #else
    static let arch = "unknown"
    static let archAlternates: [String] = []
    #endif
}

// MARK: - Install Utilities

/// Fetch the latest GitHub release for a given owner/repo.
func fetchLatestRelease(owner: String, repo: String) async throws -> GitHubRelease {
    let url = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/releases/latest")!
    let data: Data
    do {
        data = try await RemoteFetch.data(
            from: url,
            headers: ["Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28"],
            maxBytes: 20_000_000
        )
    } catch RemoteFetchError.status(let code) {
        throw SwiftCardanoMultitoolError.downloadFailed(url, "GitHub API returned HTTP \(code). Check rate limits or repo name.")
    }
    let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
    // The names are only shown and matched, so make them safe once, here.
    return GitHubRelease(
        tagName: release.tagName.displaySafe(),
        assets: release.assets.map {
            GitHubAsset(name: $0.name.displaySafe(), browserDownloadUrl: $0.browserDownloadUrl, digest: $0.digest)
        }
    )
}

/// Find the best matching asset for the current platform and architecture.
/// Matches at least one OS keyword AND at least one arch keyword, and excludes unwanted keywords.
func findMatchingAsset(
    in release: GitHubRelease,
    osKeywords: [String] = CurrentPlatform.osAlternates,
    archKeywords: [String] = CurrentPlatform.archAlternates,
    excludeKeywords: [String] = ["sha256", "checksum", ".sig", ".asc", "source", "-src", "-debug", "windows", "-win"]
) -> GitHubAsset? {
    let lowerOs = osKeywords.map { $0.lowercased() }
    let lowerArch = archKeywords.map { $0.lowercased() }
    let lowerExclude = excludeKeywords.map { $0.lowercased() }

    return release.assets.first { asset in
        let name = asset.name.lowercased()
        let matchesOs = lowerOs.isEmpty || lowerOs.contains(where: { name.contains($0) })
        let matchesArch = lowerArch.isEmpty || lowerArch.contains(where: { name.contains($0) })
        let noExcluded = lowerExclude.allSatisfy { !name.contains($0) }
        return matchesOs && matchesArch && noExcluded
    }
}

/// Default install directory: ~/.local/bin
func defaultInstallDirectory() -> URL {
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin")
}

/// Download a release asset, check it against its SHA-256 digest and install the binary in it.
///
/// Nothing in `installDir` changes unless the download is complete and has the digest.
/// Returns the digest of the file that was installed.
@discardableResult
func installReleaseAsset(
    _ asset: GitHubAsset,
    binaryName: String,
    installDir: URL,
    allowUnverified: Bool,
    allowPrivateHosts: Bool = false
) async throws -> String {
    guard let url = URL(string: asset.browserDownloadUrl) else {
        throw SwiftCardanoMultitoolError.operationError("GitHub gave an invalid download address for \(asset.name).")
    }
    // Decide this first: there is no reason to download a file that cannot be installed.
    guard asset.sha256 != nil || allowUnverified else {
        throw SwiftCardanoMultitoolError.operationError(
            "GitHub gives no SHA-256 digest for \(asset.name), so the file cannot be checked. Pass --allow-unverified to install it anyway."
        )
    }

    let archive = try await downloadFile(from: url, allowPrivateHosts: allowPrivateHosts)
    defer { try? FileManager.default.removeItem(at: archive.deletingLastPathComponent()) }

    let digest = try sha256(of: archive)
    if let expected = asset.sha256, digest != expected {
        throw SwiftCardanoMultitoolError.operationError(
            "\(asset.name) was not installed: its SHA-256 digest is \(digest), but GitHub lists \(expected)."
        )
    }
    try processDownloadedAsset(archivePath: archive, binaryName: binaryName, installDir: installDir)
    return digest
}

/// Say which file was installed and whether it was checked.
func reportReleaseDigest(_ digest: String, asset: GitHubAsset) {
    if asset.sha256 != nil {
        spacedPrint("SHA-256 \(.success("✓ matches the digest from GitHub")): \(.muted(digest))")
    } else {
        noora.warning(.alert(
            "\(asset.name) was installed without a check, because of --allow-unverified.",
            takeaway: "SHA-256: \(digest)"
        ))
    }
}

/// The SHA-256 digest of a file in lowercase hex, read in pieces.
func sha256(of file: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    var hasher = SHA256()
    while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
        hasher.update(data: chunk)
    }
    return Data(hasher.finalize()).toHex
}

/// A new folder in the temporary directory that only this user can read or change.
func makePrivateTemporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("scm-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(
        at: directory,
        withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700]
    )
    return directory
}

/// Download a release file, returning the local URL. The file is alone in a new private
/// folder, which the caller removes.
func downloadFile(from url: URL, allowPrivateHosts: Bool = false) async throws -> URL {
    guard url.scheme?.lowercased() == "https" || allowPrivateHosts else {
        throw SwiftCardanoMultitoolError.downloadFailed(url, "Release files are only downloaded over https.")
    }
    let name = url.lastPathComponent
    guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else {
        throw SwiftCardanoMultitoolError.downloadFailed(url, "The address names no file.")
    }
    let directory = try makePrivateTemporaryDirectory()
    do {
        let file = directory.appendingPathComponent(name)
        try await RemoteFetch.download(
            from: url,
            to: file,
            maxBytes: 4_000_000_000,
            timeout: 3600,
            allowPrivateHosts: allowPrivateHosts
        )
        return file
    } catch {
        try? FileManager.default.removeItem(at: directory)
        throw error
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
func findBinary(named binaryName: String, in directory: URL) -> URL? {
    guard let enumerator = FileManager.default.enumerator(
        at: directory,
        includingPropertiesForKeys: [.isRegularFileKey]
    ) else { return nil }

    for case let url as URL in enumerator {
        guard url.lastPathComponent == binaryName else { continue }
        let isRegular = (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile ?? false
        if isRegular { return url }
    }
    return nil
}

/// Copy a binary to the install directory and make it executable.
func installBinary(named binaryName: String, from sourceDir: URL, to installDir: URL) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: installDir, withIntermediateDirectories: true)

    guard let source = findBinary(named: binaryName, in: sourceDir) else {
        throw SwiftCardanoMultitoolError.fileNotFound(FilePath(sourceDir.appendingPathComponent(binaryName).path))
    }

    try replaceBinary(at: installDir.appendingPathComponent(binaryName), with: source)
}

/// Put an executable copy of `source` at `destination`. The copy is complete before it takes
/// the place of the old file, so a failure leaves the old one working.
private func replaceBinary(at destination: URL, with source: URL) throws {
    let fm = FileManager.default
    let staged = destination.deletingLastPathComponent()
        .appendingPathComponent(".\(destination.lastPathComponent)-\(UUID().uuidString)")
    do {
        try fm.copyItem(at: source, to: staged)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staged.path)
        guard rename(staged.path, destination.path) == 0 else {
            throw SwiftCardanoMultitoolError.operationError(
                "Could not replace \(destination.path): \(String(cString: strerror(errno)))"
            )
        }
    } catch {
        try? fm.removeItem(at: staged)
        throw error
    }
}

/// Process a downloaded asset: extract if it's an archive, otherwise treat it as a direct binary.
func processDownloadedAsset(archivePath: URL, binaryName: String, installDir: URL) throws {
    let fm = FileManager.default
    let name = archivePath.lastPathComponent.lowercased()

    if name.hasSuffix(".tar.gz") || name.hasSuffix(".tgz")
        || name.hasSuffix(".tar.bz2") || name.hasSuffix(".zip") {
        let extractDir = try makePrivateTemporaryDirectory()
        defer { try? fm.removeItem(at: extractDir) }
        try extractArchive(at: archivePath, to: extractDir)
        try installBinary(named: binaryName, from: extractDir, to: installDir)
    } else {
        // Treat as a bare binary file
        try fm.createDirectory(at: installDir, withIntermediateDirectories: true)
        try replaceBinary(at: installDir.appendingPathComponent(binaryName), with: archivePath)
    }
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
        let which = try await SystemProcessRunner().run(
            URL(fileURLWithPath: "/usr/bin/which"),
            arguments: [binary]
        )
        guard which.exitCode == 0 else {
            throw SwiftCardanoMultitoolError.operationError(
                "'\(binary)' not found in PATH. Install it first with: scm install \(binary)"
            )
        }
        let path = String(data: which.stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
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
