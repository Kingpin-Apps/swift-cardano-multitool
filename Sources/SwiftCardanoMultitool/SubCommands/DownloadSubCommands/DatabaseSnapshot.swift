import Foundation
import ArgumentParser
import Noora
import SystemPackage
import SwiftCardanoCore
import SwiftCardanoUtils


extension DownloadMainCommand {
    struct DatabaseSnapshot: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Download blockchain snapshot.")
        
        @Option(name: .shortAndLong, help: "The network to download database snapshot for. Will use the default network if not specified.")
        var network: Network? = nil
        
        @Option(
            name: .shortAndLong,
            help: "Directory to download into. The snapshot is unpacked into a db directory inside it. Defaults to download_dir in the mithril config section, then to the parent of the node's database directory. A path inside the container when mithril-client runs in one.",
            completion: .directory
        )
        var downloadDir: String? = nil
        
        @Flag(
            name: [.customShort("y"), .long],
            help: "Delete a database that is already in the download directory without asking for confirmation."
        )
        var yes = false
        
        @Flag(help: "Download the snapshot even if the installed cardano-node is too old for its ledger state.")
        var ignoreNodeVersion = false
        
        /// Wizard to interactively gather missing parameters
        mutating func wizard() async throws {
            network = noora.singleChoicePrompt(
                title: "Cardano Network",
                question: "Select the Cardano network to download snapshot for:",
                options: Network.allCases.filter({ network in
                    network != .guildnet && network != .sanchonet && network !=
                        .custom(0)
                }),
                description: "Available networks: mainnet, preview, preprod.",
            )
        }
        
        /// Main execution function
        mutating func run() async throws {
            
            var config = try await MultitoolConfig.load()
            
            if network == nil {
                if let cardanoConfig = config.cardano {
                    network = cardanoConfig.network
                } else {
                    try await self.wizard()
                }
            }
            guard let network else { throw ExitCode.failure }
            
            // The section is optional: without it, the client in PATH is used.
            var mithrilConfig = try config.mithril ?? MithrilConfig.default()
            let isContainerized = mithrilConfig.container != nil
            if mithrilConfig.binary == nil && !isContainerized {
                mithrilConfig.binary = try MithrilConfig.default().binary
            }
            
            let download = try await MithrilSnapshotDownload.resolve(
                network: network,
                config: config,
                // The client runs in the configured working directory, not in this one.
                downloadDir: downloadDir.map {
                    isContainerized
                        ? FilePath($0)
                        : FilePath(URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).path)
                }
            )
            
            let nodeVersion = await Self.nodeVersion(config: config)
            let nodeContainer = config.cardano?.network == network ? config.cardano?.container : nil
            config.mithril = mithrilConfig
            if config.cardano == nil {
                config.cardano = try CardanoConfig.default()
            }
            config.cardano?.network = network
            // The client runs where its own section says, not in the container of the node.
            config.cardano?.container = nil
            
            let mithril = try await MithrilClient(
                configuration: config.toSwiftCardanoUtilsConfig()
            )
            
            let directory: any NodeDatabaseDirectory
            if isContainerized {
                var shellConfig = config
                shellConfig.mithril?.binary = "sh"
                let shell = try await MithrilClient(configuration: shellConfig.toSwiftCardanoUtilsConfig())
                directory = ContainerDatabaseDirectory(path: download.databaseDir) {
                    try await shell.runCommand($0)
                }
            } else {
                directory = HostDatabaseDirectory(path: mithril.workingDirectory.pushing(download.databaseDir))
            }
            
            let snapshot = try MithrilSnapshot(
                output: try await mithril.runCommand(download.showLatestArguments)
            )
            try checkNodeVersion(nodeVersion, for: snapshot)
            try await makeRoom(for: snapshot, in: directory, nodeContainer: nodeContainer)
            
            print(
                noora.format("Downloading the \(.primary(network.description)) snapshot to: \(.primary(directory.path.string))"),
                terminator: "\n\n"
            )
            
            let _ = try await noora.progressStep(
                message: "Downloading latest snapshot...",
                successMessage: "Successfully downloaded the latest snapshot.",
                errorMessage: "Failed to download the latest snapshot",
                showSpinner: true
            ) { updateMessage in
                return try await mithril.runCommand(download.arguments(for: snapshot.hash))
            }
        }
        
        /// The version of the node that is to use the database, if it can be found out.
        static func nodeVersion(config: MultitoolConfig) async -> ToolVersion? {
            if let container = config.cardano?.container {
                // The tag of the image, such as `latest`, does not always tell.
                let image = container.imageName.split(separator: "/").last ?? ""
                return image.split(separator: ":").dropFirst().first.flatMap { ToolVersion(in: String($0)) }
            }
            let tool = InstallableTool.cardanoNode
            guard let node = ToolInstaller(tool: tool, config: config).installedBinary() else { return nil }
            return try? await ToolInstaller.version(of: node, tool: tool)
        }
        
        /// Asks whether to go on when the node is too old for the snapshot. Comes before anything
        /// is deleted.
        private func checkNodeVersion(_ version: ToolVersion?, for snapshot: MithrilSnapshot) throws {
            guard !ignoreNodeVersion, let problem = version.flatMap(snapshot.problem(forNode:)) else { return }
            guard !yes && isInteractiveSession() else {
                throw SwiftCardanoMultitoolError.operationError(
                    problem + ". Update cardano-node first, or pass --ignore-node-version to download "
                        + "the snapshot anyway. Nothing was deleted"
                )
            }
            noora.warning(.alert("\(problem).", takeaway: "Update cardano-node before you download the snapshot."))
            let confirmed = askForConfirmation(
                title: "Node Version",
                question: "Download the snapshot anyway?",
                description: "Your node will rebuild the ledger state when it starts.",
                skipFlag: "--ignore-node-version"
            )
            guard confirmed else {
                noora.info("Download cancelled. Nothing was changed.")
                throw ExitCode.success
            }
        }
        
        /// Checks that the snapshot fits, and empties the directory once the user agreed.
        ///
        /// The client only unpacks into an empty directory. It checks the disk space after that,
        /// which would be too late for the database that was there.
        private func makeRoom(
            for snapshot: MithrilSnapshot,
            in directory: any NodeDatabaseDirectory,
            nodeContainer: ContainerConfig?
        ) async throws {
            let path = directory.path
            
            func checkNotInUse(_ state: NodeDatabaseState) async throws {
                try state.checkNotInUse(at: path)
                // The lock of a node inside a virtual machine does not show on this side of it.
                if let nodeContainer, try await isRunning(nodeContainer) {
                    throw SwiftCardanoMultitoolError.operationError(
                        "The node container \(nodeContainer.containerName ?? "") is running. Stop it first"
                    )
                }
            }
            
            let state = try await directory.state()
            let hasDatabase = try state.containsDatabase(at: path)
            if hasDatabase {
                try await checkNotInUse(state)
            }
            try await snapshot.checkSpace(in: state, at: path) {
                hasDatabase ? try await directory.allocatedSize() : 0
            }
            
            if hasDatabase {
                if !yes {
                    guard isInteractiveSession() else {
                        throw SwiftCardanoMultitoolError.operationError(
                            "A database already exists at \(path). Pass --yes to delete it"
                        )
                    }
                    let confirmed = askForConfirmation(
                        title: "Existing Database",
                        question: "Delete the database at \(path.string)?",
                        description: "The snapshot needs an empty directory. This cannot be undone."
                    )
                    guard confirmed else {
                        noora.info("Download cancelled. The existing database was not changed.")
                        throw ExitCode.success
                    }
                    // A node can have been started while the question was open.
                    try await checkNotInUse(try await directory.state())
                }
                spacedPrint("\nDeleting the existing database at: \(.primary(path.string))")
            }
            if !state.entries.isEmpty {
                try await directory.delete()
            }
        }
        
        /// Whether the container with the configured name is running. One without a name is not
        /// looked for.
        private func isRunning(_ container: ContainerConfig) async throws -> Bool {
            guard let name = container.containerName else { return false }
            let result = try await Processes.current.run(
                URL(fileURLWithPath: "/usr/bin/env"),
                arguments: [container.runtime.executable, "inspect", name]
            )
            return result.exitCode == 0 && Self.reportsRunning(result.stdout)
        }
        
        /// Reads `docker inspect` (`State.Status`) and `container inspect` (`status`, or
        /// `status.state` in newer versions).
        static func reportsRunning(_ inspected: Data) -> Bool {
            let containers = (try? JSONSerialization.jsonObject(with: inspected)) as? [[String: Any]]
            return (containers ?? []).contains {
                let status = ($0["State"] as? [String: Any])?["Status"]
                    ?? ($0["status"] as? [String: Any])?["state"]
                    ?? $0["status"]
                return status as? String == "running"
            }
        }
    }
}
