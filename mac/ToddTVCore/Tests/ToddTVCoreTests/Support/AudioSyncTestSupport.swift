import Darwin
import Foundation
@testable import ToddTVCore

/// Talks to the A/V sync proxy the way AVPlayer would, over a real loopback connection.
enum LoopbackTestClient {
    /// A plain ephemeral session that never goes through a system HTTP proxy.
    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForRequest = 15
        return URLSession(configuration: configuration)
    }

    /// `followRedirects: false` returns a 3xx answer as it is, so a test can read its `Location`.
    static func get(
        _ url: URL, method: String = "GET", session: URLSession? = nil, followRedirects: Bool = true
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        let (data, response) = try await (session ?? Self.session())
            .data(for: request, delegate: followRedirects ? nil : NoRedirectDelegate())
        return (data, response as! HTTPURLResponse)
    }

    /// Answers every redirect with "don't follow", so the 3xx response itself reaches the caller.
    private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? { nil }
    }

    /// What a failed segment must answer: a redirect to the original segment, so the player fetches it itself.
    static func fallbackLocation(of response: HTTPURLResponse) -> String? {
        response.statusCode == 302 ? response.value(forHTTPHeaderField: "Location") : nil
    }

    /// Sends raw bytes to 127.0.0.1:`port` and returns everything the server answers until it closes the
    /// connection. `nil` when the connection could not be made or was reset before any data came back.
    static func exchange(port: UInt16, request: Data, timeout: TimeInterval = 5) async -> Data? {
        await Task.detached { exchangeBlocking(port: port, request: request, timeout: timeout) }.value
    }

    private static func exchangeBlocking(port: UInt16, request: Data, timeout: TimeInterval) -> Data? {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var limit = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { return nil }

        let sent = request.withUnsafeBytes { buffer -> Bool in
            var offset = 0
            while offset < buffer.count {
                let written = send(descriptor, buffer.baseAddress! + offset, buffer.count - offset, 0)
                if written <= 0 { return false }
                offset += written
            }
            return true
        }
        _ = sent   // The server may answer and close before it has read everything; read what it said.

        var response = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = recv(descriptor, &chunk, chunk.count, 0)
            if count <= 0 { break }
            response.append(chunk, count: count)
        }
        return response.isEmpty ? nil : response
    }

    /// Opens a connection to `host`:`port` (an IPv4 or IPv6 literal) and reports whether it was accepted.
    static func canConnect(host: String, port: UInt16) -> Bool {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        hints.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV
        var results: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &results) == 0, let first = results else { return false }
        defer { freeaddrinfo(results) }
        let descriptor = socket(first.pointee.ai_family, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        return connect(descriptor, first.pointee.ai_addr, first.pointee.ai_addrlen) == 0
    }

    /// This Mac's non-loopback IPv4 addresses on interfaces that are up.
    static func nonLoopbackIPv4Addresses() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var addresses: [String] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            let flags = Int32(entry.pointee.ifa_flags)
            if let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
               flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    addresses.append(String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
                }
            }
            cursor = entry.pointee.ifa_next
        }
        return addresses
    }
}

/// Collects everything a proxy's `events` stream yields, so a test can wait for what it expects.
final class AudioSyncEventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [AudioSyncEvent] = []
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<AudioSyncEvent>) {
        task = Task { [weak self] in
            for await event in stream {
                self?.lock.withLock { self?.recorded.append(event) }
            }
        }
    }

    deinit { task?.cancel() }

    var events: [AudioSyncEvent] { lock.withLock { recorded } }

    /// Waits until at least `count` events were recorded (or `timeout` passes) and returns them all.
    func waitForEvents(count: Int, timeout: TimeInterval = 5) async -> [AudioSyncEvent] {
        let deadline = Date().addingTimeInterval(timeout)
        while events.count < count, Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return events
    }

    /// Gives stray events a moment to show up, then returns everything recorded.
    func settled() async -> [AudioSyncEvent] {
        try? await Task.sleep(nanoseconds: 200_000_000)
        return events
    }
}

/// A server that accepts the request and never answers, to exercise deadlines and cancellation.
final class HangingURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {}
    override func stopLoading() {}

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HangingURLProtocol.self]
        return URLSession(configuration: configuration)
    }
}

/// A server that streams `chunks` pieces of `size` bytes with no `Content-Length`, so only counting the
/// bytes as they arrive can enforce a cap. Ask for `https://x.test/?chunks=40&size=1000`.
final class ChunkedURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private let lock = NSLock()
    private var stopped = false

    override func startLoading() {
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let chunks = Int(items.first { $0.name == "chunks" }?.value ?? "") ?? 1
        let size = Int(items.first { $0.name == "size" }?.value ?? "") ?? 1
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for _ in 0..<chunks {
            if lock.withLock({ stopped }) { return }
            client?.urlProtocol(self, didLoad: Data(repeating: 0x47, count: size))
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        lock.withLock { stopped = true }
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ChunkedURLProtocol.self]
        return URLSession(configuration: configuration)
    }
}
