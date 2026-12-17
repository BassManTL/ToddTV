import Foundation
import Testing
import os
import zlib
@testable import ToddTVCore

// Shared helpers for the program guide tests.

/// 2025-01-15 12:00:00 UTC, the "now" of most guide tests. XMLTV fixtures are written around it.
let guideNow = Date(timeIntervalSince1970: 1_736_942_400)

/// A clock the tests move by hand, so cache expiry never needs a real wait.
final class GuideTestClock: Sendable {
    private let current: OSAllocatedUnfairLock<Date>

    init(_ start: Date = guideNow) {
        current = OSAllocatedUnfairLock(initialState: start)
    }

    var now: @Sendable () -> Date {
        { [self] in current.withLock { $0 } }
    }

    func advance(by seconds: TimeInterval) {
        current.withLock { $0 = $0.addingTimeInterval(seconds) }
    }
}

/// Waits (briefly polling) for something that happens on another task.
func waitUntil(
    timeout: Duration = .seconds(5), _ condition: @Sendable () -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        if ContinuousClock.now >= deadline { return false }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return true
}

/// A scratch folder that is removed with the test's `defer`.
struct GuideTempDirectory {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("ToddTVGuideTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    @discardableResult
    func file(_ name: String, _ data: Data) throws -> URL {
        let file = url.appendingPathComponent(name)
        try data.write(to: file)
        return file
    }

    /// Names of the files currently inside.
    var contents: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted()
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}

/// A fixture loaded through `Bundle.module`.
func guideFixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

// MARK: XMLTV text

/// XMLTV start/stop text for `date` in UTC, e.g. `20250115120000 +0000`.
func xmltvTime(_ date: Date, suffix: String = " +0000") -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    return String(format: "%04d%02d%02d%02d%02d%02d", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!) + suffix
}

/// One `<programme>` element. `titleMarkup` is placed inside the element as written.
func programme(
    channel: String, start: Date, stop: Date, title: String? = nil, titleMarkup: String? = nil
) -> String {
    let inner = titleMarkup ?? title.map { "<title lang=\"en\">\($0)</title>" } ?? ""
    return "<programme start=\"\(xmltvTime(start))\" stop=\"\(xmltvTime(stop))\" channel=\"\(channel)\">\(inner)</programme>"
}

/// A whole XMLTV document around `body`.
func xmltvDocument(_ body: String) -> Data {
    Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE tv SYSTEM \"xmltv.dtd\">\n<tv generator-info-name=\"test\">\n\(body)\n</tv>\n".utf8)
}

// MARK: gzip

/// gzip-compresses `data` (a gzip header, a deflate stream, and a CRC32 + length trailer).
func gzipped(_ data: Data, level: Int32 = 6) -> Data {
    var stream = z_stream()
    let initialised = deflateInit2_(
        &stream, level, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
    precondition(initialised == Z_OK)
    defer { deflateEnd(&stream) }

    var input = [UInt8](data)
    var output = [UInt8](repeating: 0, count: Int(deflateBound(&stream, uLong(input.count))) + 64)
    let outputCapacity = output.count
    let produced = input.withUnsafeMutableBufferPointer { inBuffer in
        output.withUnsafeMutableBufferPointer { outBuffer -> Int in
            stream.next_in = inBuffer.baseAddress
            stream.avail_in = uInt(inBuffer.count)
            stream.next_out = outBuffer.baseAddress
            stream.avail_out = uInt(outputCapacity)
            let status = deflate(&stream, Z_FINISH)
            precondition(status == Z_STREAM_END)
            return outputCapacity - Int(stream.avail_out)
        }
    }
    return Data(output[0..<produced])
}

// MARK: Controllable network

/// A fake network where the test decides when (and whether) each request is answered, for tests
/// of concurrency, cancellation and timeouts. Each test uses its own host.
final class GuideGateProtocol: URLProtocol, @unchecked Sendable {
    /// What happened on one host.
    final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var pending: [GuideGateProtocol] = []
        private var started = 0
        private var stopped = 0
        private var active = 0
        private var peak = 0
        private var seenURLs: [URL] = []

        var startedCount: Int { lock.withLock { started } }
        /// Requests the loading system has ended, by completing, failing or cancelling them.
        var stoppedCount: Int { lock.withLock { stopped } }
        /// The most requests that were waiting for an answer at the same moment.
        var peakConcurrency: Int { lock.withLock { peak } }
        var pendingCount: Int { lock.withLock { pending.count } }
        var urls: [URL] { lock.withLock { seenURLs } }

        fileprivate func begin(_ request: GuideGateProtocol) {
            lock.withLock {
                pending.append(request)
                seenURLs.append(request.request.url!)
                started += 1
                active += 1
                peak = max(peak, active)
            }
        }

        fileprivate func end(_ request: GuideGateProtocol) {
            lock.withLock {
                stopped += 1
                if let index = pending.firstIndex(where: { $0 === request }) {
                    pending.remove(at: index)
                    active -= 1
                }
            }
        }

        /// Answers the oldest waiting request. Returns `false` when none is waiting.
        @discardableResult
        func respond(status: Int = 200, headers: [String: String] = [:], body: Data = Data()) -> Bool {
            let request: GuideGateProtocol? = lock.withLock {
                guard !pending.isEmpty else { return nil }
                active -= 1
                return pending.removeFirst()
            }
            guard let request else { return false }
            let response = HTTPURLResponse(
                url: request.request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            request.client?.urlProtocol(request, didReceive: response, cacheStoragePolicy: .notAllowed)
            request.client?.urlProtocol(request, didLoad: body)
            request.client?.urlProtocolDidFinishLoading(request)
            return true
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var gates: [String: Gate] = [:]

    static func gate(for host: String) -> Gate {
        lock.withLock {
            if let gate = gates[host] { return gate }
            let gate = Gate()
            gates[host] = gate
            return gate
        }
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GuideGateProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.gate(for: request.url?.host?.lowercased() ?? "").begin(self)
    }

    override func stopLoading() {
        Self.gate(for: request.url?.host?.lowercased() ?? "").end(self)
    }
}

// MARK: Building services

/// A service over `channels` with the test clock, a private temp folder and the given limits.
func makeGuideService(
    channels: [Channel],
    session: URLSession,
    clock: GuideTestClock,
    temporaryDirectory: URL,
    configure: (inout ProgramGuideService.Configuration) -> Void = { _ in }
) -> ProgramGuideService {
    var configuration = ProgramGuideService.Configuration()
    configuration.now = clock.now
    configuration.temporaryDirectory = temporaryDirectory
    configure(&configuration)
    return ProgramGuideService(channels: channels, session: session, configuration: configuration)
}

func xmlTVChannel(_ name: String, id: String, sources: [URL]) -> Channel {
    Channel(
        name: name, group: "Live", streamURL: URL(string: "https://stream.invalid/\(id).m3u8")!,
        guide: .xmlTV(channelID: id, sourceURLs: sources))
}

func xtreamChannel(
    _ name: String, endpoint: XtreamProgramGuideEndpoint, streamID: String
) -> Channel {
    Channel(
        name: name, group: "Live", streamURL: URL(string: "https://stream.invalid/\(streamID).m3u8")!,
        guide: .xtream(endpoint: endpoint, streamID: streamID, channelID: nil))
}

func xtreamEndpoint(host: String) -> XtreamProgramGuideEndpoint {
    XtreamProgramGuideEndpoint(serverURL: URL(string: "https://\(host)/")!, username: "u", password: "p")
}

/// A `get_short_epg` JSON body with one listing around `guideNow`.
func shortEPG(_ items: [[String: Any]]) -> Data {
    try! JSONSerialization.data(withJSONObject: ["epg_listings": items])
}

func epgItem(title: String, start: Date, stop: Date) -> [String: Any] {
    [
        "title": title,
        "start_timestamp": String(Int64(start.timeIntervalSince1970)),
        "stop_timestamp": String(Int64(stop.timeIntervalSince1970)),
    ]
}

// MARK: Scripted stub server

/// What a stubbed host answers right now. Tests change it between calls (fail, then recover).
final class GuideReplies: Sendable {
    struct Reply: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
    }

    private let current: OSAllocatedUnfairLock<Reply>

    init(_ reply: Reply = Reply()) {
        current = OSAllocatedUnfairLock(initialState: reply)
    }

    init(body: Data, status: Int = 200, headers: [String: String] = [:]) {
        current = OSAllocatedUnfairLock(initialState: Reply(status: status, headers: headers, body: body))
    }

    func set(body: Data, status: Int = 200, headers: [String: String] = [:]) {
        current.withLock { $0 = Reply(status: status, headers: headers, body: body) }
    }

    /// Makes `host` answer with these replies.
    func serve(host: String) {
        StubURLProtocol.register(host: host) { [self] request in
            let reply = current.withLock { $0 }
            return (StubURLProtocol.response(request, status: reply.status, headers: reply.headers), reply.body)
        }
    }
}

/// One test's world: a private temp folder, a clock, and a stubbed network session.
struct GuideHarness {
    let directory: GuideTempDirectory
    let clock = GuideTestClock()
    let session = StubURLProtocol.makeSession()

    init() throws {
        directory = try GuideTempDirectory()
    }

    func service(
        _ channels: [Channel],
        session overrideSession: URLSession? = nil,
        configure: (inout ProgramGuideService.Configuration) -> Void = { _ in }
    ) -> ProgramGuideService {
        makeGuideService(
            channels: channels, session: overrideSession ?? session, clock: clock,
            temporaryDirectory: directory.url, configure: configure)
    }

    func cleanup() {
        directory.remove()
    }
}

/// A fresh host serving `replies`, and its `guide.xml` URL.
func stubbedSource(_ replies: GuideReplies, path: String = "guide.xml") -> (host: String, url: URL) {
    let host = StubURLProtocol.uniqueHost()
    replies.serve(host: host)
    return (host, URL(string: "https://\(host)/\(path)")!)
}

func requestCount(host: String) -> Int {
    StubURLProtocol.requests(host: host).count
}
