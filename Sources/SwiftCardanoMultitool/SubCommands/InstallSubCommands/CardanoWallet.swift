import Foundation
import ArgumentParser
import Noora
import SystemPackage
import SwiftCardanoUtils

extension InstallMainCommand {
    struct CardanoWallet: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "cardano-wallet",
            abstract: "Install cardano-wallet."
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
            help: "Container image to pull. If omitted, the official image is used."
        )
        var image: String?

        @OptionGroup var releaseOptions: ReleaseInstallOptions

        private static let officialImage = "cardanofoundation/cardano-wallet"

        mutating func wizard() async throws {
            if method == nil {
                let selected: InstallMethod = noora.singleChoicePrompt(
                    title: "Install Method",
                    question: "How would you like to install cardano-wallet?",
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
                let defaultImage = "\(Self.officialImage):latest"
                let useDefault = noora.yesOrNoChoicePrompt(
                    title: "Container Image",
                    question: "Use default image (\(defaultImage))?",
                    defaultAnswer: true,
                    description: "Choose 'no' to specify a custom image."
                )
                if !useDefault {
                    image = noora.textPrompt(
                        title: "Container Image",
                        prompt: "Enter the full image name (e.g. \(defaultImage)):"
                    )
                }
            }
        }

        mutating func run() async throws {
            if method == nil {
                try await wizard()
            }

            guard let installMethod = method else {
                throw ExitCode.failure
            }

            switch installMethod {
                case .binary:
                    try await installBinaryRelease()
                case .docker:
                    let img = image ?? "\(Self.officialImage):latest"
                    try await pullImage(cli: "docker", image: img)
                case .appleContainer:
                    let img = image ?? "\(Self.officialImage):latest"
                    try await pullImage(cli: "container", image: img)
            }
        }

        private func installBinaryRelease() async throws {
            let installDirURL = installDir.map { URL(fileURLWithPath: $0) } ?? defaultInstallDirectory()

            let release = try await noora.progressStep(
                message: "Fetching latest cardano-wallet release...",
                successMessage: "Found latest release.",
                errorMessage: "Failed to fetch release information.",
                showSpinner: true
            ) { _ in
                return try await fetchLatestRelease(owner: "cardano-foundation", repo: "cardano-wallet")
            }

            guard let asset = findMatchingAsset(in: release) else {
                noora.error(.alert(
                    "No compatible binary found for your platform (\(CurrentPlatform.os)/\(CurrentPlatform.arch)).",
                    takeaways: [
                        "Check available assets at: https://github.com/cardano-foundation/cardano-wallet/releases",
                        "You may need to build from source for your platform."
                    ]
                ))
                throw ExitCode.failure
            }

            spacedPrint("Found asset: \(.primary(asset.name)) from release \(.secondary(release.tagName))")

            let allowUnverified = releaseOptions.allowUnverified
            let digest = try await noora.progressStep(
                message: "Downloading and installing cardano-wallet \(release.tagName)...",
                successMessage: "cardano-wallet \(release.tagName) installed to \(installDirURL.path)",
                errorMessage: "Failed to install cardano-wallet.",
                showSpinner: true
            ) { _ in
                try await installReleaseAsset(
                    asset,
                    binaryName: "cardano-wallet",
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
