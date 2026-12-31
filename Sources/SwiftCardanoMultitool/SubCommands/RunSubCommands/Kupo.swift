import ArgumentParser
import SwiftCardanoUtils

extension RunMainCommand {
    struct Kupo: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Run kupo.")
        
        mutating func run() async throws {
            let config = try await MultitoolConfig.load()
            
            try await ServiceRunner.run(container: config.kupo?.container) { runner in
                let kupo = try await SwiftCardanoUtils.Kupo(
                    configuration: config.toSwiftCardanoUtilsConfig(),
                    commandRunner: runner
                )
                
                try await kupo.start()
            }
        }
    }
}
