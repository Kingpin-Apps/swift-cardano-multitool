import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// A small HTTP server on 127.0.0.1 that gives one fixed answer per path.
final class LoopbackServer: @unchecked Sendable {
    struct Answer {
        var status = "200 OK"
        var headers: [String] = []
        var body = Data()
        /// Leave out Content-Length, so that the client learns the size only as the body arrives.
        var hidesLength = false
        /// Wait this long before the answer.
        var delay: TimeInterval = 0
    }

    let port: UInt16
    private let descriptor: Int32
    private let lock = NSLock()
    private var answers: [String: Answer]
    private var requests: [String] = []

    /// Answers by path, for example `/a`. Any other path gets a 404.
    init(_ answers: [String: Answer]) throws {
        #if canImport(Darwin)
        let stream = SOCK_STREAM
        #else
        let stream = Int32(SOCK_STREAM.rawValue)
        #endif
        let listener = socket(AF_INET, stream, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, size) }
        }
        guard listener >= 0, bound == 0, listen(listener, 16) == 0 else {
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(listener, $0, &size) }
        }
        descriptor = listener
        port = UInt16(bigEndian: address.sin_port)
        self.answers = answers
        Thread.detachNewThread { [weak self] in
            while true {
                let client = accept(listener, nil, nil)
                guard client >= 0 else { return }
                guard let self else { close(client); return }
                self.serve(client)
                close(client)
            }
        }
    }

    convenience init(body: Data, status: String = "200 OK") throws {
        try self.init(["/": Answer(status: status, body: body)])
    }

    func stop() {
        shutdown(descriptor, Int32(SHUT_RDWR))
        close(descriptor)
    }

    func url(_ path: String = "/") -> String { "http://127.0.0.1:\(port)\(path)" }

    /// The paths that were requested, in order.
    var hits: [String] { lock.withLock { requests } }

    func answer(_ path: String, with answer: Answer) { lock.withLock { answers[path] = answer } }

    private func serve(_ client: Int32) {
        #if canImport(Darwin)
        var on: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let flags: Int32 = 0
        #else
        let flags = Int32(MSG_NOSIGNAL.rawValue)
        #endif
        var buffer = [UInt8](repeating: 0, count: 8192)
        let count = recv(client, &buffer, buffer.count, 0)
        guard count > 0 else { return }
        let request = String(decoding: buffer[..<count], as: UTF8.self).split(separator: " ")
        let path = request.count > 1 ? String(request[1]) : "/"
        let answer = lock.withLock {
            requests.append(path)
            return answers[path] ?? Answer(status: "404 Not Found")
        }
        if answer.delay > 0 { Thread.sleep(forTimeInterval: answer.delay) }

        var headers = answer.headers + ["Connection: close"]
        if !answer.hidesLength { headers.append("Content-Length: \(answer.body.count)") }
        var response = Data("HTTP/1.1 \(answer.status)\r\n\(headers.joined(separator: "\r\n"))\r\n\r\n".utf8)
        response.append(answer.body)
        response.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let sent = send(client, bytes.baseAddress! + offset, bytes.count - offset, flags)
                guard sent > 0 else { return }
                offset += sent
            }
        }
    }
}

/// Run `body` with a new empty folder that is removed afterwards.
func withTemporaryFolder<T>(_ body: (URL) async throws -> T) async throws -> T {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("scm-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    return try await body(folder)
}
