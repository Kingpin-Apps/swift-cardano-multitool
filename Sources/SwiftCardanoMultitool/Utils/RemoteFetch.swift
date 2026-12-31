import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import ArgumentParser

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Why a download was refused or failed.
public enum RemoteFetchError: Error, LocalizedError, Equatable {
    case unsupportedScheme(String)
    case missingHost(String)
    case unresolvedHost(String)
    case privateHost(String)
    case insecureRedirect(String)
    case tooManyRedirects
    case status(Int)
    case tooLarge(limit: Int)
    case timedOut(seconds: Int)
    case failed(String)

    public var errorDescription: String? {
        switch self {
            case .unsupportedScheme(let url):
                return "Only http and https URLs can be downloaded: \(url.displaySafe())"
            case .missingHost(let url):
                return "The URL has no host: \(url.displaySafe())"
            case .unresolvedHost(let host):
                return "The host \(host.displaySafe()) could not be found."
            case .privateHost(let host):
                return "\(host.displaySafe()) is a loopback, private or link-local address. Pass --allow-private-hosts to download from it."
            case .insecureRedirect(let url):
                return "The server redirects from https to an http URL: \(url.displaySafe())"
            case .tooManyRedirects:
                return "The server redirects too often."
            case .status(let code):
                return "The server answered with HTTP status \(code)."
            case .tooLarge(let limit):
                return "The download is larger than the limit of \(limit) bytes."
            case .timedOut(let seconds):
                return "The download did not finish within \(seconds) seconds."
            case .failed(let reason):
                return reason.displaySafe()
        }
    }
}

/// The one way scm downloads documents and release files.
///
/// Only http and https are allowed, only a 2xx answer counts, the size is limited
/// while the body arrives, and the whole transfer has a deadline. The URL and every
/// redirect are checked before they are requested: a host that is, or resolves to, a
/// loopback, private or link-local address is refused unless `allowPrivateHosts` is
/// set. The host is resolved again when the request is made, so a name server that
/// changes its answer in between can get past the check.
enum RemoteFetch {
    /// Enough for governance metadata and registry entries.
    static let documentLimit = 2_000_000
    static let maxRedirects = 5

    /// Download into memory.
    static func data(
        from url: URL,
        headers: [String: String] = [:],
        maxBytes: Int = documentLimit,
        timeout: Int = 30,
        allowPrivateHosts: Bool = false
    ) async throws -> Data {
        var request = URLRequest(url: url)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        return try await run(request, sink: MemorySink(), maxBytes: maxBytes, timeout: timeout, allowPrivateHosts: allowPrivateHosts)
    }

    /// Download into `file`, which must not exist yet.
    static func download(
        from url: URL,
        to file: URL,
        maxBytes: Int,
        timeout: Int,
        allowPrivateHosts: Bool = false
    ) async throws {
        guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw RemoteFetchError.failed("Could not create \(file.path).")
        }
        let sink = FileSink(handle: try FileHandle(forWritingTo: file))
        do {
            _ = try await run(URLRequest(url: url), sink: sink, maxBytes: maxBytes, timeout: timeout, allowPrivateHosts: allowPrivateHosts)
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    private static func run(
        _ request: URLRequest,
        sink: any FetchSink,
        maxBytes: Int,
        timeout: Int,
        allowPrivateHosts: Bool
    ) async throws -> Data {
        // Resolving can block, so keep it off the cooperative threads.
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            DispatchQueue.global().async {
                continuation.resume(with: Result { try check(request.url, allowPrivateHosts: allowPrivateHosts) })
            }
        }
        let fetch = FetchDelegate(sink: sink, maxBytes: maxBytes, allowPrivateHosts: allowPrivateHosts)
        return try await fetch.start(request, timeout: timeout)
    }

    /// Whether `url` may be requested at all.
    static func check(_ url: URL?, allowPrivateHosts: Bool) throws {
        guard let url else { throw RemoteFetchError.missingHost("") }
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw RemoteFetchError.unsupportedScheme(url.absoluteString)
        }
        guard let host = host(of: url) else {
            throw RemoteFetchError.missingHost(url.absoluteString)
        }
        if !allowPrivateHosts, try isPrivate(host: host) {
            throw RemoteFetchError.privateHost(host)
        }
    }

    /// Whether the host of `url` is, or resolves to, an address of this machine or its
    /// local network. For addresses the user configured, such as a registry: when the
    /// user points scm at a private host, that host is allowed.
    static func isPrivate(_ url: URL) -> Bool {
        guard let host = host(of: url) else { return false }
        return (try? isPrivate(host: host)) ?? false
    }

    private static func host(of url: URL) -> String? {
        guard let host = url.host, !host.isEmpty else { return nil }
        return host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    }

    private static func isPrivate(host: String) throws -> Bool {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        #if canImport(Glibc)
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        #else
        hints.ai_socktype = SOCK_STREAM
        #endif
        var list: UnsafeMutablePointer<addrinfo>?
        // Also reads numeric forms such as 127.1 and 2130706433.
        guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list else {
            throw RemoteFetchError.unresolvedHost(host)
        }
        defer { freeaddrinfo(first) }

        var next: UnsafeMutablePointer<addrinfo>? = first
        while let entry = next {
            next = entry.pointee.ai_next
            guard let address = entry.pointee.ai_addr else { continue }
            if entry.pointee.ai_family == AF_INET {
                let bytes = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    withUnsafeBytes(of: $0.pointee.sin_addr) { Array($0) }
                }
                if isPrivateAddress(bytes) { return true }
            } else if entry.pointee.ai_family == AF_INET6 {
                let bytes = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                    withUnsafeBytes(of: $0.pointee.sin6_addr) { Array($0) }
                }
                if isPrivateAddress(bytes) { return true }
            }
        }
        return false
    }

    /// Whether an address of 4 or 16 bytes is anything other than a public unicast one.
    static func isPrivateAddress(_ bytes: [UInt8]) -> Bool {
        if bytes.count == 4 {
            switch (bytes[0], bytes[1]) {
                case (0, _), (10, _), (127, _): return true
                case (100, 64...127): return true  // carrier-grade NAT
                case (169, 254): return true
                case (172, 16...31): return true
                case (192, 168): return true
                case (192, 0): return bytes[2] == 0
                case (224..., _): return true  // multicast, reserved, broadcast
                default: return false
            }
        }
        guard bytes.count == 16 else { return true }
        // Addresses that carry an IPv4 address: compatible, mapped, NAT64 and 6to4.
        if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == bytes[11], bytes[10] == 0 || bytes[10] == 0xFF {
            return isPrivateAddress(Array(bytes[12...]))
        }
        if bytes[0..<4].elementsEqual([0x00, 0x64, 0xFF, 0x9B]) {
            return !bytes[4..<12].allSatisfy { $0 == 0 } || isPrivateAddress(Array(bytes[12...]))
        }
        if bytes[0] == 0x20, bytes[1] == 0x02 {
            return isPrivateAddress(Array(bytes[2..<6]))
        }
        if bytes[0] & 0xFE == 0xFC { return true }  // unique local
        if bytes[0] == 0xFE, bytes[1] >= 0x80 { return true }  // link local, site local
        return bytes[0] == 0xFF  // multicast
    }
}

/// Where the body goes. Used from the delegate queue only, one call at a time.
protocol FetchSink: AnyObject {
    func write(_ chunk: Data) throws
    func finish() throws -> Data
}

final class MemorySink: FetchSink {
    private var body = Data()
    func write(_ chunk: Data) { body.append(chunk) }
    func finish() -> Data { body }
}

private final class FileSink: FetchSink {
    private let handle: FileHandle
    init(handle: FileHandle) { self.handle = handle }
    func write(_ chunk: Data) throws { try handle.write(contentsOf: chunk) }
    func finish() throws -> Data {
        try handle.close()
        return Data()
    }
}

/// One download. It is the delegate of its own session, because on Linux a delegate
/// given to a single task is never called.
final class FetchDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let sink: any FetchSink
    private let maxBytes: Int
    private let allowPrivateHosts: Bool
    // Used on the delegate queue only, except `continuation`, which is set before the task starts.
    private var received = 0
    private var redirects = 0
    private var continuation: CheckedContinuation<Data, any Error>?
    // The first reason to stop, also set by the deadline, so it needs the lock.
    private let lock = NSLock()
    private var failure: (any Error)?
    private var isAnsweringRedirect = false

    init(sink: any FetchSink, maxBytes: Int, allowPrivateHosts: Bool) {
        self.sink = sink
        self.maxBytes = maxBytes
        self.allowPrivateHosts = allowPrivateHosts
    }

    func start(_ request: URLRequest, timeout: Int) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = TimeInterval(min(timeout, 60))
        configuration.timeoutIntervalForResource = TimeInterval(timeout)
        configuration.httpShouldSetCookies = false
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        defer { session.finishTasksAndInvalidate() }

        let task = session.dataTask(with: request)
        let deadline = DispatchWorkItem { [weak self] in
            self?.stop(task, RemoteFetchError.timedOut(seconds: timeout))
        }
        defer { deadline.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(timeout), execute: deadline)
                task.resume()
            }
        } onCancel: {
            self.stop(task, CancellationError())
        }
    }

    private func stop(_ task: URLSessionTask, _ error: any Error) {
        // On Linux the program crashes when a task is cancelled before its redirect is answered.
        let mustWait = lock.withLock {
            if failure == nil { failure = error }
            return isAnsweringRedirect
        }
        if !mustWait { task.cancel() }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        redirects += 1
        lock.withLock { isAnsweringRedirect = true }
        do {
            guard redirects <= RemoteFetch.maxRedirects else { throw RemoteFetchError.tooManyRedirects }
            if response.url?.scheme?.lowercased() == "https", request.url?.scheme?.lowercased() == "http" {
                throw RemoteFetchError.insecureRedirect(request.url?.absoluteString ?? "")
            }
            try RemoteFetch.check(request.url, allowPrivateHosts: allowPrivateHosts)
        } catch {
            stop(task, error)
        }
        // The deadline or a cancelled caller may have stopped the fetch during the check.
        completionHandler(lock.withLock { failure == nil } ? request : nil)
        let stopped = lock.withLock {
            isAnsweringRedirect = false
            return failure != nil
        }
        if stopped { task.cancel() }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        do {
            guard let http = response as? HTTPURLResponse else {
                throw RemoteFetchError.failed("The server did not send an HTTP answer.")
            }
            guard (200..<300).contains(http.statusCode) else { throw RemoteFetchError.status(http.statusCode) }
            guard response.expectedContentLength <= Int64(maxBytes) else {
                throw RemoteFetchError.tooLarge(limit: maxBytes)
            }
            completionHandler(.allow)
        } catch {
            stop(dataTask, error)
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard lock.withLock({ failure == nil }) else { return }
        guard data.count <= maxBytes - received else {
            stop(dataTask, RemoteFetchError.tooLarge(limit: maxBytes))
            return
        }
        received += data.count
        do {
            try sink.write(data)
        } catch {
            stop(dataTask, error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let reason = lock.withLock { failure } ?? error.map {
            // The session has a limit for an idle connection, which can end just before the deadline.
            ($0 as? URLError)?.code == .timedOut
                ? RemoteFetchError.timedOut(seconds: Int(session.configuration.timeoutIntervalForRequest))
                : .failed($0.localizedDescription)
        }
        let body = Result { try sink.finish() }
        let result = reason.map { Result<Data, any Error>.failure($0) } ?? body
        continuation?.resume(with: result)
        continuation = nil
    }
}

/// The option of every command that downloads a document from a URL it is given.
struct RemoteFetchOptions: ParsableArguments {
    @Flag(name: .long, help: "Allow downloads from loopback, private and link-local addresses.")
    var allowPrivateHosts: Bool = false
}
