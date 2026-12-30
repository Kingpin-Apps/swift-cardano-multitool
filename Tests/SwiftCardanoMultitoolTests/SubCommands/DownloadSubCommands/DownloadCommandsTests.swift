import ArgumentParser
import Foundation
import SwiftCardanoCore
import Testing
@testable import SwiftCardanoMultitool

@Suite("DownloadMainCommand")
struct DownloadCommandsTests {

    @Test("ConfigurationFiles: parses --network and all profile flags")
    func configurationFilesParsesAll() throws {
        let cmd = try DownloadMainCommand.ConfigurationFiles.parse([
            "--network", "preview",
            "--block-producer",
            "--db-sync",
            "--submit-api"
        ])
        #expect(cmd.network == .preview)
        #expect(cmd.blockProducer == true)
        #expect(cmd.dbSync == true)
        #expect(cmd.submitApi == true)
    }

    @Test("DatabaseSnapshot: parses --network")
    func databaseSnapshotParsesNetwork() throws {
        let cmd = try DownloadMainCommand.DatabaseSnapshot.parse(["--network", "mainnet"])
        #expect(cmd.network == .mainnet)
    }
}

@Suite("Node configuration download")
struct ConfigurationDownloadTests {
    private let genesis = Data(#"{"networkMagic":2}"#.utf8)

    private func config(shelleyHash: String, extra: String = "") -> LoopbackServer.Answer {
        .init(body: Data(#"{"ShelleyGenesisFile":"shelley-genesis.json","ShelleyGenesisHash":"\#(shelleyHash)"\#(extra)}"#.utf8))
    }

    private func fetch(_ answers: [String: LoopbackServer.Answer]) async throws -> [String] {
        let server = try LoopbackServer(answers)
        defer { server.stop() }
        return try await ConfigurationDownload.fetch(
            ["config.json", "shelley-genesis.json", "checkpoints.json"],
            from: try #require(URL(string: server.url("/preview/"))),
            allowPrivateHosts: true
        ).map(\.name)
    }

    @Test("a complete set with the right genesis hash is accepted")
    func complete() async throws {
        let hash = try HashUtils.anchorDataHash(genesis)
        #expect(try await fetch([
            "/preview/config.json": config(shelleyHash: hash),
            "/preview/shelley-genesis.json": .init(body: genesis),
            "/preview/checkpoints.json": .init(body: Data("{}".utf8)),
        ]) == ["config.json", "shelley-genesis.json", "checkpoints.json"])
        #expect(try await fetch([
            "/preview/config.json": config(shelleyHash: hash),
            "/preview/shelley-genesis.json": .init(body: genesis),
        ]) == ["config.json", "shelley-genesis.json"], "a file that nothing refers to may be missing")
    }

    @Test("a wrong hash, a missing file or an error page fails the whole set")
    func incomplete() async throws {
        let hash = try HashUtils.anchorDataHash(genesis)
        let sets: [[String: LoopbackServer.Answer]] = [
            ["/preview/config.json": config(shelleyHash: String(repeating: "0", count: 64)), "/preview/shelley-genesis.json": .init(body: genesis)],
            ["/preview/config.json": config(shelleyHash: hash)],
            ["/preview/config.json": config(shelleyHash: hash, extra: #","CheckpointsFile":"checkpoints.json""#), "/preview/shelley-genesis.json": .init(body: genesis)],
            ["/preview/config.json": .init(body: Data("<html>".utf8)), "/preview/shelley-genesis.json": .init(body: genesis)],
        ]
        for answers in sets {
            await #expect(throws: (any Error).self) { try await fetch(answers) }
        }
    }
}
