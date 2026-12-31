import Foundation
import ArgumentParser
import Noora

struct ToolInstallOptions: ParsableArguments {
    @Option(
        name: [.customShort("d"), .customLong("install-dir")],
        help: "Directory to install the binary into. Defaults to where the tool is installed, or else to ~/.local/bin.",
        completion: .directory
    )
    var installDir: String?

    @Option(name: .shortAndLong, help: "Install method.")
    var method: InstallMethod?

    @Option(
        name: [.customShort("i"), .customLong("image")],
        help: "Container image to pull. If omitted, the official image is used, if there is one."
    )
    var image: String?

    @Flag(name: .shortAndLong, help: "Update the installed tool to the latest release without asking for confirmation.")
    var update = false

    @Flag(help: "Install a release file even when GitHub gives no SHA-256 digest to check it with.")
    var allowUnverified = false
}

/// A subcommand that installs or updates one tool.
protocol ToolInstallCommand: AsyncParsableCommand {
    static var tool: InstallableTool { get }
    var options: ToolInstallOptions { get set }
}

extension ToolInstallCommand {
    static var configuration: CommandConfiguration { tool.commandConfiguration() }

    mutating func run() async throws {
        let tool = Self.tool
        var installer = ToolInstaller(
            tool: tool,
            installDir: options.installDir.map {
                URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath)
            },
            updateOnly: options.update,
            config: await installConfig()
        )

        if options.method == nil {
            // An installed binary is updated where it is, so there is nothing to choose.
            if options.update || installer.installedBinary() != nil || !isInteractiveSession() {
                options.method = .binary
            } else {
                chooseMethod()
                installer.installDir = options.installDir.map { URL(fileURLWithPath: $0) }
            }
        }

        if let requirement = tool.requirement {
            noora.warning(.alert("\(requirement)"))
        }

        switch options.method {
            case .docker: try await pullImage(cli: "docker")
            case .appleContainer: try await pullImage(cli: "container")
            case .binary, nil: try await installBinary(with: installer)
        }
    }

    private func installBinary(with installer: ToolInstaller) async throws {
        let tool = Self.tool
        var installer = installer
        let skip = options.update || !isInteractiveSession()
        installer.confirm = { question, description in
            skip || askForConfirmation(
                title: "Update", question: question, description: description, skipFlag: "--update"
            )
        }

        let allowUnverified = options.allowUnverified
        installer.download = { try await downloadAsset($0, to: $1, allowUnverified: allowUnverified) }

        switch try await installer.run() {
            case .installed(let binary):
                warnIfNotInPath(binary.deletingLastPathComponent())
            case .updated:
                if tool.isService {
                    noora.info(.alert("If \(tool.name) is running, restart it to use the new version."))
                }
            case .upToDate:
                noora.success(.alert("\(tool.name) is up to date."))
            case .cancelled:
                noora.info("Update cancelled. Nothing was changed.")
        }
    }

    /// Pulling an image that is already there updates it.
    private func pullImage(cli: String) async throws {
        let tool = Self.tool
        guard let image = options.image ?? tool.image.map({ "\($0):latest" }), !image.isEmpty else {
            noora.error(.alert(
                "There is no official container image for \(tool.name).",
                takeaways: ["Name one with --image (e.g. --image myregistry/\(tool.name):latest)."]
            ))
            throw ExitCode.failure
        }
        if options.image == nil && tool.isBundledInNodeImage {
            noora.warning(.alert(
                "No standalone \(tool.name) image is available.",
                takeaway: "Pulling '\(image)' instead, which bundles \(tool.name)."
            ))
        }
        let _ = try await noora.progressStep(
            message: "Pulling image \(image)...",
            successMessage: "Successfully pulled \(image).",
            errorMessage: "Failed to pull image.",
            showSpinner: true
        ) { _ in
            try await pullContainerImage(cli: cli, image: image)
            return image
        }
    }

    // MARK: - Wizard

    private mutating func chooseMethod() {
        let tool = Self.tool
        let method: InstallMethod = noora.singleChoicePrompt(
            title: "Install Method",
            question: "How would you like to install \(tool.name)?",
            options: InstallMethod.available,
            description: "Choose an installation method."
        )
        options.method = method

        if method == .binary {
            guard options.installDir == nil else { return }
            let useDefault = noora.yesOrNoChoicePrompt(
                title: "Install Directory",
                question: "Install to \(defaultInstallDirectory().path)?",
                defaultAnswer: true,
                description: "Choose 'no' to specify a custom directory."
            )
            if !useDefault {
                options.installDir = try? filePathPrompt(
                    title: "Install Directory",
                    question: "Enter the full path to the install directory:",
                    selection: .directories,
                    mustExist: false
                ).string
            }
        } else if options.image == nil {
            if let image = tool.image {
                let useDefault = noora.yesOrNoChoicePrompt(
                    title: "Container Image",
                    question: "Use \(tool.isBundledInNodeImage ? "the cardano-node" : "the default") image (\(image):latest)?",
                    defaultAnswer: true,
                    description: "Choose 'no' to specify a custom image."
                )
                if useDefault { return }
            }
            options.image = noora.textPrompt(
                title: "Container Image",
                prompt: "Enter the full image name (e.g. \(tool.image ?? "myregistry/\(tool.name)"):latest):"
            )
        }
    }
}

extension InstallableTool {
    fileprivate func commandConfiguration() -> CommandConfiguration {
        CommandConfiguration(
            commandName: name == "mithril-client" ? "mithril" : name,
            abstract: "Install \(name), or update it if it is installed."
        )
    }
}

/// The config, if there is one. Often `install` comes before it.
private func installConfig() async -> MultitoolConfig? {
    if let override = Configs.override { return override }
    guard let path = Environment.getFilePath(.config),
        FileManager.default.fileExists(atPath: path.string)
    else { return nil }
    return try? await MultitoolConfig.load(from: path)
}

// MARK: - Commands

extension InstallMainCommand {
    struct CardanoNode: ToolInstallCommand {
        static let tool = InstallableTool.cardanoNode
        @OptionGroup var options: ToolInstallOptions
    }
    struct CardanoDbSync: ToolInstallCommand {
        static let tool = InstallableTool.cardanoDbSync
        @OptionGroup var options: ToolInstallOptions
    }
    struct CardanoCLI: ToolInstallCommand {
        static let tool = InstallableTool.cardanoCLI
        @OptionGroup var options: ToolInstallOptions
    }
    struct CardanoHWCLI: ToolInstallCommand {
        static let tool = InstallableTool.cardanoHWCLI
        @OptionGroup var options: ToolInstallOptions
    }
    struct CardanoSigner: ToolInstallCommand {
        static let tool = InstallableTool.cardanoSigner
        @OptionGroup var options: ToolInstallOptions
    }
    struct CardanoSubmitAPI: ToolInstallCommand {
        static let tool = InstallableTool.cardanoSubmitAPI
        @OptionGroup var options: ToolInstallOptions
    }
    struct CardanoWallet: ToolInstallCommand {
        static let tool = InstallableTool.cardanoWallet
        @OptionGroup var options: ToolInstallOptions
    }
    struct Kupo: ToolInstallCommand {
        static let tool = InstallableTool.kupo
        @OptionGroup var options: ToolInstallOptions
    }
    struct Mithril: ToolInstallCommand {
        static let tool = InstallableTool.mithrilClient
        @OptionGroup var options: ToolInstallOptions
    }
    struct Ogmios: ToolInstallCommand {
        static let tool = InstallableTool.ogmios
        @OptionGroup var options: ToolInstallOptions
    }
}
