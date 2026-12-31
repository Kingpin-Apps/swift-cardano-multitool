import ArgumentParser
import SwiftCardanoUtils

extension RunMainCommand {
    struct Ogmios: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Run ogmios.")
        
        mutating func run() async throws {
            let config = try await MultitoolConfig.load()
            
            try await withFlatNodeConfig(config, container: config.ogmios?.container) { config in
                try await ServiceRunner.run(container: config.ogmios?.container) { runner in
                    let ogmios = try await SwiftCardanoUtils.Ogmios(
                        configuration: config.toSwiftCardanoUtilsConfig(),
                        commandRunner: runner
                    )
                    
                    try await ogmios.start()
                }
            }
        }
    }
}
