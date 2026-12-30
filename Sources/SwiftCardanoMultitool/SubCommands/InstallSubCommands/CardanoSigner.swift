import Foundation
import ArgumentParser
import Noora
import SystemPackage

extension InstallMainCommand {
    struct CardanoSigner: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "cardano-signer",
            abstract: "Install cardano-signer."
        )

        @Option(
            name: [.customShort("d"), .customLong("install-dir")],
            help: "Directory to install the binary into. Defaults to ~/.local/bin.",
            completion: .directory
        )
        var installDir: String?

        @Option(
            name: .shortAndLong,
            help: "Install method."
        )
        var method: InstallMethod?

        @Option(
            name: [.customShort("i"), .customLong("image")],
            help: "Container image to pull. Required when using docker or apple-container (no official image exists)."
        )
        var image: String?

        @OptionGroup var releaseOptions: ReleaseInstallOptions

        mutating func wizard() async throws {
            if method == nil {
                let selected: InstallMethod = noora.singleChoicePrompt(
                    title: "Install Method",
                    question: "How would you like to install cardano-signer?",
                    options: InstallMethod.available,
                    description: "Choose an installation method."
                )
                method = selected
            }

            if method == .binary && installDir == nil {
                let defaultDir = defaultInstallDirectory().path
                let useDefault = noora.yesOrNoChoicePrompt(
                    title: "Install Directory",
                    question: "Install to \(defaultDir)?",
                    defaultAnswer: true,
                    description: "Choose 'no' to specify a custom directory."
                )
                if !useDefault {
                    installDir = try filePathPrompt(
                        title: "Install Directory",
                        question: "Enter the full path to the install directory:",
                        selection: .directories,
                        mustExist: false
                    ).string
                }
            }

            let isContainerMethod = method == .docker || method == .appleContainer
            if isContainerMethod && image == nil {
                image = noora.textPrompt(
                    title: "Container Image",
                    prompt: "Enter the full image name (e.g. myregistry/cardano-signer:latest):"
                )
            }
        }

        mutating func run() async throws {
            let isContainerMethod = method == .docker || method == .appleContainer
            if method == nil || (isContainerMethod && image == nil) {
                try await wizard()
            }

            guard let installMethod = method else {
                throw ExitCode.failure
            }

            switch installMethod {
                case .binary:
                    try await installBinaryRelease()
                case .docker:
                    guard let img = image, !img.isEmpty else {
                        noora.error(.alert(
                            "No container image specified for cardano-signer.",
                            takeaways: ["Use --image to specify a Docker image (e.g. --image myregistry/cardano-signer:latest)."]
                        ))
                        throw ExitCode.failure
                    }
                    try await pullImage(cli: "docker", image: img)
                case .appleContainer:
                    guard let img = image, !img.isEmpty else {
                        noora.error(.alert(
                            "No container image specified for cardano-signer.",
                            takeaways: ["Use --image to specify an Apple Container image (e.g. --image myregistry/cardano-signer:latest)."]
                        ))
                        throw ExitCode.failure
                    }
                    try await pullImage(cli: "container", image: img)
            }
        }

        private func installBinaryRelease() async throws {
            let installDirURL = installDir.map { URL(fileURLWithPath: $0) } ?? defaultInstallDirectory()

            let release = try await noora.progressStep(
                message: "Fetching latest cardano-signer release...",
                successMessage: "Found latest release.",
                errorMessage: "Failed to fetch release information.",
                showSpinner: true
            ) { _ in
                return try await fetchLatestRelease(owner: "gitmachtl", repo: "cardano-signer")
            }

            guard let asset = findMatchingAsset(
                in: release,
                excludeKeywords: ["sha256", "checksum", ".sig", ".asc", "source", "-src", "-debug", "windows", "-win", ".js", ".pkg"]
            ) else {
                noora.error(.alert(
                    "No compatible binary found for your platform (\(CurrentPlatform.os)/\(CurrentPlatform.arch)).",
                    takeaways: [
                        "Check available assets at: https://github.com/gitmachtl/cardano-signer/releases",
                        "You may need to build from source for your platform."
                    ]
                ))
                throw ExitCode.failure
            }

            spacedPrint("Found asset: \(.primary(asset.name)) from release \(.secondary(release.tagName))")

            let allowUnverified = releaseOptions.allowUnverified
            let digest = try await noora.progressStep(
                message: "Downloading and installing cardano-signer \(release.tagName)...",
                successMessage: "cardano-signer \(release.tagName) installed to \(installDirURL.path)",
                errorMessage: "Failed to install cardano-signer.",
                showSpinner: true
            ) { _ in
                try await installReleaseAsset(
                    asset,
                    binaryName: "cardano-signer",
                    installDir: installDirURL,
                    allowUnverified: allowUnverified
                )
            }
            reportReleaseDigest(digest, asset: asset)

            warnIfNotInPath(installDirURL)
        }

        private func pullImage(cli: String, image: String) async throws {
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
    }
}
