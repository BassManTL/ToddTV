import Foundation

/// Fake network for tests. Each test registers a handler under its own host name
/// (`StubURLProtocol.uniqueHost()`), so tests running in parallel never share handlers,
/// then passes `StubURLProtocol.makeSession()` to the code under test.
///
///     let host = StubURLProtocol.uniqueHost()
///     StubURLProtocol.register(host: host) { request in
///         (StubURLProtocol.ok(request), Data("#EXTM3U".utf8))
///     }
///     let session = StubURLProtocol.makeSession()
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: Handler] = [:]
    nonisolated(unsafe) private static var recorded: [String: [URLRequest]] = [:]

    static func uniqueHost() -> String {
        "t\(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")).test"
    }

    static func register(host: String, handler: @escaping Handler) {
        lock.withLock { handlers[host.lowercased()] = handler }
    }

    /// Requests seen for `host`, in order.
    static func requests(host: String) -> [URLRequest] {
        lock.withLock { recorded[host.lowercased()] ?? [] }
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    /// A 200 response for `request` with optional headers.
    static func ok(_ request: URLRequest, headers: [String: String] = [:]) -> HTTPURLResponse {
        response(request, status: 200, headers: headers)
    }

    static func response(_ request: URLRequest, status: Int, headers: [String: String] = [:]) -> HTTPURLResponse {
        HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let host = request.url?.host?.lowercased() ?? ""
        let handler = Self.lock.withLock { () -> Handler? in
            Self.recorded[host, default: []].append(request)
            return Self.handlers[host]
        }
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
