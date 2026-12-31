import Foundation
import Testing

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@testable import SwiftCardanoMultitool

@Suite("RemoteFetch")
struct RemoteFetchTests {

    private func url(_ text: String) throws -> URL { try #require(URL(string: text)) }

    @Test("a loopback address is refused before a request is made, unless allowed")
    func loopback() async throws {
        let server = try LoopbackServer(body: Data("ok".utf8))
        defer { server.stop() }
        await #expect(throws: RemoteFetchError.privateHost("127.0.0.1")) {
            try await RemoteFetch.data(from: try url(server.url()))
        }
        #expect(server.hits.isEmpty)
        #expect(try await RemoteFetch.data(from: try url(server.url()), allowPrivateHosts: true) == Data("ok".utf8))
    }

    @Test("private, link-local and odd spellings of addresses are refused", arguments: [
        "http://10.1.2.3/", "http://172.16.0.1/", "http://192.168.1.1/", "http://169.254.169.254/latest",
        "http://localhost/", "http://[::1]/", "http://[fe80::1]/", "http://[fd00::1]/",
        "http://[::ffff:127.0.0.1]/", "http://0.0.0.0/", "http://2130706433/", "http://0x7f.1/",
    ])
    func privateAddresses(_ text: String) throws {
        #expect(throws: RemoteFetchError.self) {
            try RemoteFetch.check(try url(text), allowPrivateHosts: false)
        }
    }

    @Test("public addresses are allowed", arguments: ["https://1.1.1.1/", "http://[2606:4700:4700::1111]/"])
    func publicAddresses(_ text: String) throws {
        try RemoteFetch.check(try url(text), allowPrivateHosts: false)
    }

    @Test("only http and https are allowed", arguments: ["file:///etc/hosts", "ftp://1.1.1.1/a", "data:text/plain,a"])
    func schemes(_ text: String) async throws {
        await #expect(throws: RemoteFetchError.self) {
            try await RemoteFetch.data(from: try url(text), allowPrivateHosts: true)
        }
    }

    @Test("an error status is an error, whatever the body", arguments: ["404 Not Found", "500 Oops", "304 Not Modified"])
    func statuses(_ status: String) async throws {
        let server = try LoopbackServer(body: Data("{}".utf8), status: status)
        defer { server.stop() }
        await #expect(throws: RemoteFetchError.status(try #require(Int(status.prefix(3))))) {
            try await RemoteFetch.data(from: try url(server.url()), allowPrivateHosts: true)
        }
    }

    @Test("a body over the limit is stopped, announced or not", arguments: [true, false])
    func sizeLimit(hidesLength: Bool) async throws {
        let server = try LoopbackServer(["/": .init(body: Data(repeating: 0x20, count: 300_000), hidesLength: hidesLength)])
        defer { server.stop() }
        await #expect(throws: RemoteFetchError.tooLarge(limit: 100_000)) {
            try await RemoteFetch.data(from: try url(server.url()), maxBytes: 100_000, allowPrivateHosts: true)
        }
        #expect(try await RemoteFetch.data(from: try url(server.url()), maxBytes: 300_000, allowPrivateHosts: true).count == 300_000)
    }

    @Test("a server that does not answer is given up")
    func deadline() async throws {
        let server = try LoopbackServer(["/": .init(body: Data("late".utf8), delay: 3)])
        defer { server.stop() }
        await #expect(throws: RemoteFetchError.timedOut(seconds: 1)) {
            try await RemoteFetch.data(from: try url(server.url()), timeout: 1, allowPrivateHosts: true)
        }
    }

    @Test("redirects are followed, but each is checked and they are limited")
    func redirects() async throws {
        let server = try LoopbackServer([
            "/ok": .init(status: "302 Found", headers: ["Location: /target"]),
            "/target": .init(body: Data("here".utf8)),
            "/file": .init(status: "302 Found", headers: ["Location: ftp://127.0.0.1/a"]),
            "/loop": .init(status: "302 Found", headers: ["Location: /loop"]),
        ])
        defer { server.stop() }
        #expect(try await RemoteFetch.data(from: try url(server.url("/ok")), allowPrivateHosts: true) == Data("here".utf8))
        await #expect(throws: (any Error).self) {
            try await RemoteFetch.data(from: try url(server.url("/file")), allowPrivateHosts: true)
        }
        await #expect(throws: RemoteFetchError.tooManyRedirects) {
            try await RemoteFetch.data(from: try url(server.url("/loop")), allowPrivateHosts: true)
        }
        #expect(server.hits.count < 12)
    }

    /// What the fetch decides when `from` redirects to `to`. Asked directly, without a request.
    private func follows(from: String, to: String) async throws -> Bool {
        let fetch = FetchDelegate(sink: MemorySink(), maxBytes: 100, allowPrivateHosts: false)
        let source = try url(from)
        let response = try #require(HTTPURLResponse(url: source, statusCode: 302, httpVersion: nil, headerFields: ["Location": to]))
        let request = URLRequest(url: try url(to))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: source)
        return await withCheckedContinuation { continuation in
            fetch.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: request) {
                continuation.resume(returning: $0 != nil)
            }
        }
    }

    @Test("a public server cannot redirect to a private address, another scheme, or from https to http")
    func redirectTargets() async throws {
        #expect(try await follows(from: "https://1.1.1.1/", to: "https://1.1.1.1/other"))
        #expect(try await follows(from: "http://1.1.1.1/", to: "https://1.1.1.1/other"))
        #expect(try await !follows(from: "https://1.1.1.1/", to: "https://127.0.0.1/admin"))
        #expect(try await !follows(from: "http://1.1.1.1/", to: "http://169.254.169.254/latest"))
        #expect(try await !follows(from: "https://1.1.1.1/", to: "http://1.1.1.1/plain"))
        #expect(try await !follows(from: "https://1.1.1.1/", to: "file:///etc/hosts"))
    }
}
