import Foundation
import SystemPackage

/// Installs the latest release of a tool, or updates the binary that is installed.
struct ToolInstaller {
    enum Outcome: Equatable {
        case installed(URL)
        case updated(URL)
        case upToDate(URL)
        case cancelled
    }

    let tool: InstallableTool
    /// The directory given on the command line.
    var installDir: URL?
    /// Whether to fail when the tool is not installed.
    var updateOnly = false
    var config: MultitoolConfig?
    var searchPath = ProcessInfo.processInfo.environment["PATH"] ?? ""

    /// Asks a question with a description, and returns whether to go on.
    var confirm: (String, String) -> Bool = { _, _ in true }
    var fetchRelease: @Sendable (InstallableTool) async throws -> GitHubRelease = {
        let parts = $0.repository.split(separator: "/").map(String.init)
        return try await fetchLatestRelease(owner: parts[0], repo: parts[1])
    }
    /// Downloads and verifies a file into a directory, and returns where it is.
    var download: @Sendable (GitHubAsset, URL) async throws -> URL = { try await downloadAsset($0, to: $1) }

    func run() async throws -> Outcome {
        let installed = installedBinary()
        if updateOnly && installed == nil {
            throw SwiftCardanoMultitoolError.operationError(
                "\(tool.name) is not installed\(installDir.map { " in \($0.path)" } ?? ""). "
                    + "Run the command without --update to install it"
            )
        }

        var current: ToolVersion?
        if let installed {
            // A binary that does not run has no version, and is replaced.
            current = try? await Self.version(of: installed, tool: tool)
            spacedPrint("\(.primary(tool.name)) \(.secondary(current?.description ?? "(does not run)")) is installed at \(.primary(installed.path))")
        }

        let release = try await noora.progressStep(
            message: "Fetching the latest \(tool.name) release...",
            successMessage: "Found the latest release.",
            errorMessage: "Failed to fetch the release information.",
            showSpinner: true
        ) { [fetchRelease, tool] _ in try await fetchRelease(tool) }

        // Ask before the download when the tag tells the version, and after it when not.
        let tagged = tool.isTagVersion ? ToolVersion(in: release.tagName) : nil
        if let installed {
            if let current, let tagged, current >= tagged { return .upToDate(installed) }
            try checkReplaceable(installed)
            if let tagged, !confirmUpdate(of: installed, from: current, to: tagged) { return .cancelled }
        }

        guard let asset = findMatchingAsset(in: release) else {
            throw SwiftCardanoMultitoolError.operationError(
                "Release \(release.tagName) has no \(tool.name) for \(CurrentPlatform.os)/\(CurrentPlatform.arch). "
                    + "See https://github.com/\(tool.repository)/releases"
            )
        }

        let workDir = FileManager.default.temporaryDirectory.appendingPathComponent("scm-install-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let (binary, new) = try await noora.progressStep(
            message: "Downloading \(asset.name)...",
            successMessage: "Downloaded \(asset.name).",
            errorMessage: "Failed to download \(tool.name).",
            showSpinner: true
        ) { [download, tool] _ in
            let file = try await download(asset, workDir)
            let binary = try unpackBinary(named: tool.name, from: file, to: workDir.appendingPathComponent("unpacked"))
            // Never replace a working binary with one that does not run here.
            return (binary, try await Self.version(of: binary, tool: tool))
        }

        if let installed, tagged == nil {
            if let current, current >= new { return .upToDate(installed) }
            guard confirmUpdate(of: installed, from: current, to: new) else { return .cancelled }
        }

        let directory = installed?.deletingLastPathComponent() ?? installDir ?? defaultInstallDirectory()
        let destination = try installBinary(binary, named: tool.name, to: directory)
        noora.success(.alert("\(tool.name) \(new.description) is installed at \(destination.path)"))
        return installed == nil ? .installed(destination) : .updated(destination)
    }

    /// The binary to update: in the given directory, or else the one that the config names, the
    /// first in `PATH`, or the one in the default directory. Links are followed.
    func installedBinary() -> URL? {
        let candidates: [URL]
        if let installDir {
            candidates = [installDir.appendingPathComponent(tool.name)]
        } else {
            candidates = [config.flatMap(tool.configuredPath)].compactMap { $0 }
                .filter { $0.isAbsolute }
                .map { URL(fileURLWithPath: $0.string) }
                + searchPath.split(separator: ":").map {
                    URL(fileURLWithPath: String($0)).appendingPathComponent(tool.name)
                }
                + [defaultInstallDirectory().appendingPathComponent(tool.name)]
        }
        return candidates.first {
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: $0.path, isDirectory: &isDirectory) && !isDirectory.boolValue
        }?.resolvingSymlinksInPath()
    }

    /// Throws if something other than `scm` looks after the directory of the binary.
    func checkReplaceable(_ binary: URL) throws {
        let directories = binary.deletingLastPathComponent().pathComponents
        if let cellar = directories.firstIndex(of: "Cellar"), cellar + 1 < directories.count {
            throw SwiftCardanoMultitoolError.operationError(
                "Homebrew installed \(tool.name). Update it with: brew upgrade \(directories[cellar + 1])"
            )
        }
        if binary.path.hasPrefix("/nix/store/") {
            throw SwiftCardanoMultitoolError.operationError("Nix installed \(tool.name). Update it with Nix")
        }
        // The user named the directory, so its name is no surprise.
        guard installDir == nil else { return }
        // For example cardano-node-11.1.2-macos-arm64, which holds other tools of that release.
        if let release = directories.last(where: { $0.contains(/[-_]v?\d+(?:[.-]\d+){2,}/) }) {
            throw SwiftCardanoMultitoolError.operationError(
                "\(binary.path) is part of the release directory \(release), so it was not changed. "
                    + "Install the new version somewhere else with --install-dir, and set its path in "
                    + "your scm config"
            )
        }
    }

    private func confirmUpdate(of binary: URL, from current: ToolVersion?, to new: ToolVersion) -> Bool {
        confirm(
            "Update \(tool.name) \(current.map { "from \($0) " } ?? "")to \(new)?",
            "This replaces \(binary.path)."
        )
    }

    static func version(of binary: URL, tool: InstallableTool) async throws -> ToolVersion {
        let result: ProcessOutcome
        do {
            result = try await Processes.current.run(binary, arguments: tool.versionArguments)
        } catch {
            throw SwiftCardanoMultitoolError.operationError(
                "\(tool.name) does not run on this machine (\(error.localizedDescription)). "
                    + "A Mac with Apple silicon needs Rosetta to run an Intel binary"
            )
        }
        let output = String(decoding: result.stdout + result.stderr, as: UTF8.self)
        guard result.exitCode == 0, let version = ToolVersion(in: output) else {
            throw SwiftCardanoMultitoolError.operationError(
                "\(tool.name) does not run on this machine (exit \(result.exitCode)): \(output.prefix(500))"
            )
        }
        return version
    }
}
