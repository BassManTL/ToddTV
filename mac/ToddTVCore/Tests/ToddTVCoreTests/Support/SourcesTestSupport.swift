import Foundation
import Testing
@testable import ToddTVCore

// Shared helpers for the channel-source tests (parser, sources, Xtream, config, favorites, startup).

/// Fixtures named `sources-*` in `Fixtures/`.
enum SourcesFixtures {
    static func data(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    static func text(_ name: String) throws -> String {
        String(decoding: try data(name), as: UTF8.self)
    }

    static func url(_ name: String) throws -> URL {
        try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
    }
}

/// A scratch folder that disappears with the value.
final class TemporaryDirectory {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ToddTVCoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        // A test may leave a folder read-only on purpose.
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        try? FileManager.default.removeItem(at: url)
    }

    func file(_ name: String) -> URL { url.appendingPathComponent(name) }

    @discardableResult
    func write(_ text: String, to name: String) throws -> URL {
        let target = file(name)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: target)
        return target
    }

    @discardableResult
    func write(_ data: Data, to name: String) throws -> URL {
        let target = file(name)
        try data.write(to: target)
        return target
    }
}

/// Thread-safe list the status callbacks append to.
final class StatusLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []

    func append(_ text: String) { lock.withLock { entries.append(text) } }
    var all: [String] { lock.withLock { entries } }
}

// MARK: - Xtream server stand-in

struct XtreamReply {
    var status = 200
    var body: String

    static func json(_ body: String) -> XtreamReply { XtreamReply(body: body) }
    static func status(_ code: Int) -> XtreamReply { XtreamReply(status: code, body: "") }
}

enum XtreamStub {
    static let account = #"{"user_info":{"auth":1,"status":"Active","allowed_output_formats":["m3u8","ts"]}}"#
    static let noStreams = "[]"

    /// Serves the three Xtream API calls (`action` absent, `get_live_categories`, `get_live_streams`)
    /// on `host`, from the fixtures unless told otherwise.
    static func register(
        host: String,
        account: XtreamReply? = nil,
        categories: XtreamReply? = nil,
        streams: XtreamReply? = nil
    ) throws {
        let accountReply = try account ?? .json(SourcesFixtures.text("sources-xtream-account.json"))
        let categoriesReply = try categories ?? .json(SourcesFixtures.text("sources-xtream-categories.json"))
        let streamsReply = try streams ?? .json(SourcesFixtures.text("sources-xtream-streams.json"))
        StubURLProtocol.register(host: host) { request in
            let action = queryValue("action", in: request)
            let reply: XtreamReply
            switch action {
            case nil: reply = accountReply
            case "get_live_categories": reply = categoriesReply
            case "get_live_streams": reply = streamsReply
            default: reply = .status(404)
            }
            return (StubURLProtocol.response(request, status: reply.status), Data(reply.body.utf8))
        }
    }

    static func queryValue(_ name: String, in request: URLRequest) -> String? {
        guard let url = request.url else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }

    /// An account on `host` with the fixture credentials.
    static func credentials(host: String, base: String = "") -> XtreamCredentials {
        XtreamCredentials.make(serverURL: "https://\(host)\(base)", username: "user", password: "pass")!
    }

    static func profile(host: String, label: String = "Account 1") -> XtreamAccountProfile {
        XtreamAccountProfile(credentials: credentials(host: host), label: label)
    }

    /// The `action` of each request seen on `host`, `nil` for the account call.
    static func actions(host: String) -> [String?] {
        StubURLProtocol.requests(host: host).map { queryValue("action", in: $0) }
    }
}

/// One M3U playlist with a single channel, for the places that only need "a source that works".
func singleChannelPlaylist(name: String = "Channel", group: String = "Group") -> Data {
    Data("#EXTM3U\n#EXTINF:-1 group-title=\"\(group)\",\(name)\nhttps://stream.example.com/\(name).m3u8\n".utf8)
}

// MARK: - A scriptable URL protocol

/// Like `StubURLProtocol`, for the cases it cannot do: redirects, requests that never answer,
/// slow answers, and counting how many requests are in flight. Same rules: one `uniqueHost()` per test.
final class ScriptedURLProtocol: URLProtocol, @unchecked Sendable {
    enum Reply: Sendable {
        case response(status: Int = 200, headers: [String: String] = [:], body: Data = Data())
        case redirect(to: URL, status: Int = 302)
        case hang
        case fail(URLError.Code)
        indirect case after(TimeInterval, Reply)
    }

    typealias Handler = @Sendable (URLRequest) -> Reply

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: Handler] = [:]
    nonisolated(unsafe) private static var recorded: [String: [URLRequest]] = [:]
    nonisolated(unsafe) private static var inFlight: [String: Int] = [:]
    nonisolated(unsafe) private static var peak: [String: Int] = [:]

    static func register(host: String, handler: @escaping Handler) {
        lock.withLock { handlers[host.lowercased()] = handler }
    }

    static func requests(host: String) -> [URLRequest] {
        lock.withLock { recorded[host.lowercased()] ?? [] }
    }

    /// The most requests to `host` that were open at the same moment.
    static func peakInFlight(host: String) -> Int {
        lock.withLock { peak[host.lowercased()] ?? 0 }
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ScriptedURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    private let state = NSLock()
    private var stopped = false
    private var counted = false

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let host = request.url?.host?.lowercased() ?? ""
        let handler = Self.lock.withLock { () -> Handler? in
            Self.recorded[host, default: []].append(request)
            let open = (Self.inFlight[host] ?? 0) + 1
            Self.inFlight[host] = open
            Self.peak[host] = max(Self.peak[host] ?? 0, open)
            return Self.handlers[host]
        }
        state.withLock { counted = true }
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            release(host)
            return
        }
        perform(handler(request), host: host)
    }

    override func stopLoading() {
        state.withLock { stopped = true }
        release(request.url?.host?.lowercased() ?? "")
    }

    private func release(_ host: String) {
        let wasCounted = state.withLock { () -> Bool in
            defer { counted = false }
            return counted
        }
        if wasCounted { Self.lock.withLock { Self.inFlight[host, default: 1] -= 1 } }
    }

    private func perform(_ reply: Reply, host: String) {
        switch reply {
        case .hang:
            break
        case .fail(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
            release(host)
        case .after(let delay, let next):
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [self] in
                if !state.withLock({ stopped }) { perform(next, host: host) }
            }
        case .redirect(let target, let status):
            let response = HTTPURLResponse(
                url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                headerFields: ["Location": target.absoluteString])!
            // Like a real HTTP load: offer the redirect to the session, and if its delegate declines
            // (returns nil), the 3xx response itself is what the task receives.
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            if !state.withLock({ stopped }) {
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocolDidFinishLoading(self)
            }
            release(host)
        case .response(let status, let headers, let body):
            let response = HTTPURLResponse(
                url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
            release(host)
        }
    }
}
