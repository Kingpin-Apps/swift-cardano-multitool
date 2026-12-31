import Foundation
import SystemPackage
import Testing
@testable import SwiftCardanoMultitool

@Suite("ToolVersion")
struct ToolVersionTests {
    @Test("reads the version from tags and from what tools print", arguments: [
        ("cardano-cli-11.9.0.0", "11.9.0.0"),
        ("v2.12", "2.12"),
        ("v2026-10-07", "2026-10-07"),
        ("cardano-node 11.1.2 - darwin-aarch64 - ghc-9.6\ngit rev 0123", "11.1.2"),
        ("mithril-client 0.12.38+bf2724d", "0.12.38"),
        ("Cardano HW CLI Tool version 1.20.0", "1.20.0"),
    ])
    func reads(text: String, version: String) {
        #expect(ToolVersion(in: text)?.description == version)
    }

    @Test("has no version without numbers and dots")
    func none() {
        #expect(ToolVersion(in: "command not found (127)") == nil)
    }

    @Test("compares by number, and ignores zeros at the end")
    func compares() throws {
        func version(_ text: String) throws -> ToolVersion { try #require(ToolVersion(in: text)) }
        let (nine, ten) = (try version("1.9.0"), try version("1.10.0"))
        #expect(nine < ten)
        let (short, long) = (try version("2.12"), try version("2.12.0"))
        #expect(short == long)
        #expect(!(short < long))
        let (older, newer) = (try version("2025-12-15"), try version("2026-10-07"))
        #expect(older < newer)
    }
}

@Suite("Release assets")
struct ReleaseAssetTests {
    /// The names in the releases of December 2026.
    static let releases: [String: [String]] = [
        "cardano-cli": [
            "cardano-cli-11.9.0.0-aarch64-darwin.tar.gz", "cardano-cli-11.9.0.0-aarch64-linux.tar.gz",
            "cardano-cli-11.9.0.0-sha256sums.txt", "cardano-cli-11.9.0.0-win64.zip",
            "cardano-cli-11.9.0.0-x86_64-linux.tar.gz",
        ],
        "cardano-hw-cli": [
            "autocomplete.sh", "cardano-hw-cli-1.20.0_linux-arm64.tar.gz",
            "cardano-hw-cli-1.20.0_linux-x64.tar.gz", "cardano-hw-cli-1.20.0_mac-arm64.tar.gz",
            "cardano-hw-cli-1.20.0_windows-x64.zip", "cardano-hw-cli_1.20.0-1.deb",
        ],
        "cardano-signer": [
            "cardano-signer-1.35.0_linux-arm64.tar.gz", "cardano-signer-1.35.0_linux-x64.tar.gz",
            "cardano-signer-1.35.0_mac-x64.tar.gz", "cardano-signer-1.35.0_windows-x64.tar.gz",
        ],
        "cardano-wallet": [
            "cardano-wallet-v2026-10-07-docker-image.tgz", "cardano-wallet-v2026-10-07-linux64.tar.gz",
            "cardano-wallet-v2026-10-07-macos-silicon.tar.gz", "cardano-wallet.exe-v2026-10-07-win64.zip",
        ],
        "mithril": [
            "CHECKSUM.asc", "mithril-2650.0-linux-arm64.tar.gz", "mithril-2650.0-linux-x64.tar.gz",
            "mithril-2650.0-macos-arm64.tar.gz", "mithril-2650.0-windows-x64.tar.gz",
            "mithril-client-cli_0.14.5+bf2724d-1_amd64.deb", "mithril-explorer-2650.0.tar.gz",
        ],
    ]

    static let mac = ["macos", "darwin", "apple", "mac-"]
    static let arm = ["arm64", "aarch64", "silicon"]
    static let intel = ["x86_64", "amd64", "x64", "linux64"]

    @Test("finds the file for a platform", arguments: [
        ("cardano-cli", mac, arm, "cardano-cli-11.9.0.0-aarch64-darwin.tar.gz"),
        ("cardano-cli", ["linux"], intel, "cardano-cli-11.9.0.0-x86_64-linux.tar.gz"),
        ("cardano-hw-cli", mac, arm, "cardano-hw-cli-1.20.0_mac-arm64.tar.gz"),
        ("cardano-hw-cli", ["linux"], intel, "cardano-hw-cli-1.20.0_linux-x64.tar.gz"),
        ("cardano-signer", mac, intel, "cardano-signer-1.35.0_mac-x64.tar.gz"),
        ("cardano-wallet", mac, arm, "cardano-wallet-v2026-10-07-macos-silicon.tar.gz"),
        ("cardano-wallet", ["linux"], intel, "cardano-wallet-v2026-10-07-linux64.tar.gz"),
        ("mithril", mac, arm, "mithril-2650.0-macos-arm64.tar.gz"),
        ("mithril", ["linux"], intel, "mithril-2650.0-linux-x64.tar.gz"),
    ])
    func finds(tool: String, os: [String], arch: [String], expected: String) throws {
        let names = try #require(Self.releases[tool])
        let release = GitHubRelease(tagName: "v1", assets: names.map { .init(name: $0, browserDownloadUrl: "") })
        #expect(findMatchingAsset(in: release, osKeywords: os, archKeywords: arch)?.name == expected)
    }

    #if os(macOS) && arch(arm64)
    @Test("takes the Intel build on Apple silicon when there is no other")
    func rosetta() {
        let assets = Self.releases["cardano-signer"]!.map { GitHubAsset(name: $0, browserDownloadUrl: "") }
        let match = findMatchingAsset(in: GitHubRelease(tagName: "v1", assets: assets))
        #expect(match?.name == "cardano-signer-1.35.0_mac-x64.tar.gz")
    }
    #endif

    @Test("accepts a file with the right checksum only")
    func digest() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appendingPathComponent("file")
            try Data("abc".utf8).write(to: file)
            let good = "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
            try verifyDigest(good, of: file, name: "file")
            #expect(throws: SwiftCardanoMultitoolError.self) {
                try verifyDigest("sha256:00", of: file, name: "file")
            }
        }
    }
}

@Suite("ToolInstaller")
struct ToolInstallerTests {
    /// A shell script that prints a version, in place of a tool.
    static func script(_ version: String) -> String { "#!/bin/sh\necho 'tool \(version)'\n" }

    static func write(_ content: String, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }

    /// An installer of a tool whose latest release prints `latest`.
    static func installer(
        latest: String, tag: String? = nil, isTagVersion: Bool = true, content: String? = nil,
        dir: URL?, path: String = "", updateOnly: Bool = false
    ) -> ToolInstaller {
        var tool = InstallableTool(name: "scm-test-tool", repository: "a/b", isTagVersion: isTagVersion)
        tool.configuredPath = { $0.ogmios?.binary }
        let name = "tool-\(CurrentPlatform.os)-\(CurrentPlatform.arch)"
        var installer = ToolInstaller(tool: tool, installDir: dir, updateOnly: updateOnly, searchPath: path)
        installer.fetchRelease = { _ in
            GitHubRelease(tagName: tag ?? "v\(latest)", assets: [.init(name: name, browserDownloadUrl: "")])
        }
        installer.download = { asset, directory in
            let file = directory.appendingPathComponent(asset.name)
            try Data((content ?? script(latest)).utf8).write(to: file)
            return file
        }
        return installer
    }

    static func read(_ directory: URL) throws -> String {
        try String(contentsOf: directory.appendingPathComponent("scm-test-tool"), encoding: .utf8)
    }

    @Test("installs a tool that is not there")
    func installs() async throws {
        try await withTemporaryDirectory { dir in
            let outcome = try await Self.installer(latest: "1.2.0", dir: dir).run()
            #expect(outcome == .installed(dir.appendingPathComponent("scm-test-tool")))
            let content = try Self.read(dir)
            #expect(content == Self.script("1.2.0"))
        }
    }

    @Test("--update needs an installed tool")
    func updateOnly() async throws {
        try await withTemporaryDirectory { dir in
            await #expect(throws: SwiftCardanoMultitoolError.self) {
                try await Self.installer(latest: "1.2.0", dir: dir, updateOnly: true).run()
            }
            let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            #expect(files.isEmpty)
        }
    }

    @Test("updates an older binary, and leaves nothing else behind", arguments: [true, false])
    func updates(isTagVersion: Bool) async throws {
        try await withTemporaryDirectory { dir in
            try Self.write(Self.script("1.9.0"), to: dir.appendingPathComponent("scm-test-tool"))
            let outcome = try await Self.installer(
                latest: "1.10.0", tag: isTagVersion ? nil : "2650.0", isTagVersion: isTagVersion, dir: dir
            ).run()
            #expect(outcome == .updated(dir.resolvingSymlinksInPath().appendingPathComponent("scm-test-tool")))
            let content = try Self.read(dir)
            #expect(content == Self.script("1.10.0"))
            let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            #expect(files == ["scm-test-tool"])
        }
    }

    @Test("leaves a binary that is as new or newer", arguments: ["1.10.0", "1.11.0"], [true, false])
    func upToDate(installed: String, isTagVersion: Bool) async throws {
        try await withTemporaryDirectory { dir in
            try Self.write(Self.script(installed), to: dir.appendingPathComponent("scm-test-tool"))
            var installer = Self.installer(
                latest: "1.10.0", tag: isTagVersion ? nil : "2650.0", isTagVersion: isTagVersion, dir: dir
            )
            installer.confirm = { _, _ in Issue.record("asked"); return true }
            guard case .upToDate = try await installer.run() else { Issue.record("not up to date"); return }
            let content = try Self.read(dir)
            #expect(content == Self.script(installed))
        }
    }

    @Test("changes nothing when the answer is no", arguments: [true, false])
    func cancelled(isTagVersion: Bool) async throws {
        try await withTemporaryDirectory { dir in
            try Self.write(Self.script("1.0.0"), to: dir.appendingPathComponent("scm-test-tool"))
            var installer = Self.installer(latest: "1.10.0", isTagVersion: isTagVersion, dir: dir)
            installer.confirm = { question, _ in
                #expect(question == "Update scm-test-tool from 1.0.0 to 1.10.0?")
                return false
            }
            let outcome = try await installer.run()
            #expect(outcome == .cancelled)
            let content = try Self.read(dir)
            #expect(content == Self.script("1.0.0"))
        }
    }

    @Test("keeps the old binary when the new one does not run")
    func brokenDownload() async throws {
        try await withTemporaryDirectory { dir in
            try Self.write(Self.script("1.0.0"), to: dir.appendingPathComponent("scm-test-tool"))
            await #expect(throws: (any Error).self) {
                try await Self.installer(latest: "1.1.0", content: "#!/bin/sh\nexit 1\n", dir: dir).run()
            }
            let content = try Self.read(dir)
            #expect(content == Self.script("1.0.0"))
        }
    }

    @Test("replaces a binary that does not run")
    func brokenInstalled() async throws {
        try await withTemporaryDirectory { dir in
            try Self.write("#!/bin/sh\nexit 1\n", to: dir.appendingPathComponent("scm-test-tool"))
            guard case .updated = try await Self.installer(latest: "1.1.0", dir: dir).run() else {
                Issue.record("not updated"); return
            }
            let content = try Self.read(dir)
            #expect(content == Self.script("1.1.0"))
        }
    }

    @Test("updates the binary that a link in PATH points to")
    func followsLink() async throws {
        try await withTemporaryDirectory { dir in
            let real = dir.appendingPathComponent("real")
            try Self.write(Self.script("1.0.0"), to: real.appendingPathComponent("scm-test-tool"))
            let bin = dir.appendingPathComponent("bin")
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(
                at: bin.appendingPathComponent("scm-test-tool"),
                withDestinationURL: real.appendingPathComponent("scm-test-tool")
            )
            _ = try await Self.installer(latest: "1.1.0", dir: nil, path: "/nowhere:\(bin.path)").run()
            let content = try Self.read(real)
            #expect(content == Self.script("1.1.0"))
            let link = try FileManager.default.destinationOfSymbolicLink(
                atPath: bin.appendingPathComponent("scm-test-tool").path
            )
            #expect(link.hasSuffix("real/scm-test-tool"))
        }
    }

    @Test("does not touch what Homebrew, Nix or a release directory holds", arguments: [
        "/opt/homebrew/Cellar/ogmios/7.0.0/bin/ogmios",
        "/nix/store/abc-ogmios-7.0.0/bin/ogmios",
        "/opt/cardano-node-11.1.2-macos-arm64/bin/cardano-node",
    ])
    func refuses(path: String) {
        let installer = Self.installer(latest: "1.0.0", dir: nil)
        #expect(throws: SwiftCardanoMultitoolError.self) {
            try installer.checkReplaceable(URL(fileURLWithPath: path))
        }
    }

    @Test("replaces a binary in any other directory", arguments: [
        "/Users/me/.local/bin/ogmios", "/Users/me/cardano/mithril/ogmios", "/opt/python3.12/bin/ogmios",
    ])
    func accepts(path: String) throws {
        try Self.installer(latest: "1.0.0", dir: nil).checkReplaceable(URL(fileURLWithPath: path))
    }

    @Test("installs the libraries next to the binary")
    func libraries() throws {
        try withTemporaryDirectory { dir in
            let source = dir.appendingPathComponent("source")
            let contents = [
                "tool": "loads HID.node and libsodium.23.dylib", "HID.node": "", "README.md": "",
                "libsodium.23.dylib": "loads libffi.so.7", "libffi.so.7": "", "libunused.dylib": "",
            ]
            for (name, content) in contents {
                try Self.write(content, to: source.appendingPathComponent(name))
            }
            let target = dir.appendingPathComponent("target")
            try installBinary(source.appendingPathComponent("tool"), named: "tool", to: target)
            let files = try FileManager.default.contentsOfDirectory(atPath: target.path).sorted()
            #expect(files == ["HID.node", "libffi.so.7", "libsodium.23.dylib", "tool"])
        }
    }

    @Test("finds a binary that has the platform in its name")
    func platformName() throws {
        try withTemporaryDirectory { dir in
            let name = "tool-\(CurrentPlatform.arch)-\(CurrentPlatform.os)"
            try Self.write("tool", to: dir.appendingPathComponent("unpacked/\(name)"))
            #expect(findPlatformBinary(named: "tool", in: dir)?.lastPathComponent == name)
            #expect(findPlatformBinary(named: "other", in: dir) == nil)
        }
    }
}

private func withTemporaryDirectory<T>(_ body: (URL) async throws -> T) async throws -> T {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("scm-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    return try await body(directory)
}

private func withTemporaryDirectory<T>(_ body: (URL) throws -> T) throws -> T {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("scm-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    return try body(directory)
}
