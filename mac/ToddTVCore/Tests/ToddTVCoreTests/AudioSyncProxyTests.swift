import Foundation
import Testing
@testable import ToddTVCore

/// A fake upstream server: paths map to bodies, and every request is recorded by `StubURLProtocol`.
final class StubSite: @unchecked Sendable {
    struct File {
        var status = 200
        var body = Data()
        var headers: [String: String] = [:]
    }

    let host = StubURLProtocol.uniqueHost()
    private let lock = NSLock()
    private var files: [String: File] = [:]

    init() {
        StubURLProtocol.register(host: host) { [self] request in
            guard let file = lock.withLock({ files[request.url!.path] }) else {
                return (StubURLProtocol.response(request, status: 404), Data())
            }
            return (StubURLProtocol.response(request, status: file.status, headers: file.headers), file.body)
        }
    }

    func set(_ path: String, text: String, status: Int = 200, headers: [String: String] = [:]) {
        set(path, data: Data(text.utf8), status: status, headers: headers)
    }

    func set(_ path: String, data: Data, status: Int = 200, headers: [String: String] = [:]) {
        lock.withLock { files[path] = File(status: status, body: data, headers: headers) }
    }

    func url(_ path: String) -> URL { URL(string: "https://\(host)\(path)")! }

    var requests: [URLRequest] { StubURLProtocol.requests(host: host) }
    func requests(path: String) -> [URLRequest] { requests.filter { $0.url!.path == path } }
}

@Suite struct AudioSyncEventTests {
    @Test func statusTextsMatchTheWindowsStrings() {
        func text(_ offset: Int, _ kind: AudioSyncEvent.Kind) -> String {
            AudioSyncEvent(attempt: 1, offsetMilliseconds: offset, kind: kind).statusText
        }
        #expect(text(50, .patched) == "Audio delayed 50 ms on compatible MPEG-TS segments.")
        #expect(text(-150, .patched) == "Video delayed 150 ms on compatible MPEG-TS segments.")
        #expect(text(100, .unsupported(detail: "A continuity-counter gap was found."))
            == "Audio sync unsupported for this segment (A continuity-counter gap was found.) Playback is unchanged.")
        #expect(text(-100, .unsupported(detail: "Not an aligned MPEG-TS segment."))
            == "Audio sync unsupported for this segment (Not an aligned MPEG-TS segment.) Playback is unchanged.")
        #expect(text(100, .failed) == "Audio sync could not inspect this segment; stock playback continues.")
    }

    @Test func aPlaybackNeverPrintsItsUrlOrToken() throws {
        let token = AudioSyncProxy.makeToken()
        let playback = AudioSyncPlayback(
            url: try #require(URL(string: "http://127.0.0.1:50123/\(token)/p/abcdefghijklmno.m3u8")), attempt: 7)
        let printed = PrintedForms(of: playback)
        for text in printed.all {
            for secret in [token, "127.0.0.1", "50123", "abcdefghijklmno", "m3u8", "http"] {
                #expect(!text.contains(secret), "\(secret) printed in \(printed.label(of: text))")
            }
        }
        #expect(String(describing: playback) == "A/V sync playback")
        #expect(String(reflecting: playback) == "AudioSyncPlayback")
        #expect(Mirror(reflecting: playback).children.isEmpty)
    }

    @Test func onlyAPatchConfirmsTheSync() {
        #expect(AudioSyncEvent(attempt: 1, offsetMilliseconds: 50, kind: .patched).isPatchConfirmed)
        #expect(!AudioSyncEvent(attempt: 1, offsetMilliseconds: 50, kind: .unsupported(detail: "x")).isPatchConfirmed)
        #expect(!AudioSyncEvent(attempt: 1, offsetMilliseconds: 50, kind: .failed).isPatchConfirmed)
    }
}

/// The proxy end to end: AVPlayer's side is a real loopback connection, the upstream is `StubURLProtocol`.
@Suite struct AudioSyncProxyTests {
    typealias Builder = TsSegmentBuilder

    // MARK: Helpers

    private func withProxy<T>(
        limits: AudioSyncLimits = .standard,
        session: URLSession = StubURLProtocol.makeSession(),
        _ body: (AudioSyncProxy, AudioSyncEventRecorder) async throws -> T
    ) async throws -> T {
        let proxy = AudioSyncProxy(session: session, limits: limits)
        let recorder = AudioSyncEventRecorder(proxy.events)
        do {
            let result = try await body(proxy, recorder)
            await proxy.stop()
            return result
        } catch {
            await proxy.stop()
            throw error
        }
    }

    private func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

    /// The lines of the playlist the proxy serves at `url`.
    private func playlist(at url: URL) async throws -> [String] {
        let (data, response) = try await LoopbackTestClient.get(url)
        #expect(response.statusCode == 200)
        return HLSPlaylistText.lines(text(data))
    }

    /// The loopback URL a line points at: a bare URL line, or the `URI` attribute of a tag.
    private func loopbackURL(_ line: String) -> URL? {
        let reference = line.hasPrefix("#")
            ? HLSPlaylistText.attributes(of: line).first { $0.name == "URI" }?.value
            : line
        guard let url = reference.flatMap({ URL(string: $0) }), url.host == "127.0.0.1" else { return nil }
        return url
    }

    /// Every resource the lines send through the proxy: its route, and the upstream the attempt issued for it.
    private func proxied(
        _ lines: [String], by proxy: AudioSyncProxy
    ) async throws -> [(route: AudioSyncRoute.Parsed, upstream: URL)] {
        var found: [(route: AudioSyncRoute.Parsed, upstream: URL)] = []
        for url in lines.compactMap(loopbackURL) {
            let route = try #require(AudioSyncRoute.parse(path: url.path))
            let resource = try #require(await proxy.resource(at: url), "\(url) was not issued")
            #expect(resource.kind == route.kind)
            found.append((route, resource.upstream))
        }
        return found
    }

    private let mediaPlaylist = "#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXT-X-MEDIA-SEQUENCE:1\n#EXTINF:6.0,\nseg1.ts\n#EXTINF:6.0,\nseg2.ts\n"

    /// A site with a media playlist at /live/index.m3u8 and two standard segments.
    private func liveSite() -> StubSite {
        let site = StubSite()
        site.set("/live/index.m3u8", text: mediaPlaylist)
        site.set("/live/seg1.ts", data: StandardSegment().data)
        site.set("/live/seg2.ts", data: StandardSegment(audioPts: [10_000]).data)
        return site
    }

    private func segmentURL(from playlist: [String], index: Int = 0) throws -> URL {
        let lines = playlist.filter { $0.hasPrefix("http://127.0.0.1:") }
        return try #require(URL(string: lines[index]))
    }

    // MARK: Playlist rewriting

    @Test func masterPlaylistIsRewrittenToPointAtTheProxy() async throws {
        let site = StubSite()
        site.set("/live/master.m3u8", text: """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="English",URI="audio/en.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=800000,AUDIO="aud"
        low/index.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=1600000
        https://cdn.example.com/hi/index.m3u8
        #EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=100000,URI="iframe/low.m3u8"
        #EXT-X-SESSION-KEY:METHOD=AES-128,URI="keys/session.key"
        """)
        try await withProxy { proxy, _ in
            let playback = try await proxy.playbackURL(for: site.url("/live/master.m3u8"), offsetMilliseconds: 100, headers: [:])
            let (data, response) = try await LoopbackTestClient.get(playback.url)
            #expect(response.statusCode == 200)
            #expect(response.value(forHTTPHeaderField: "Content-Type") == "application/vnd.apple.mpegurl")
            #expect(response.value(forHTTPHeaderField: "Content-Length") == "\(data.count)")
            let lines = HLSPlaylistText.lines(text(data))

            let token = try #require(AudioSyncRoute.parse(path: playback.url.path)).token
            let proxied = try await proxied(lines, by: proxy)
            #expect(proxied.map(\.upstream.absoluteString) == [
                "https://\(site.host)/live/audio/en.m3u8",
                "https://\(site.host)/live/low/index.m3u8",
                "https://cdn.example.com/hi/index.m3u8",
                "https://\(site.host)/live/iframe/low.m3u8",
            ])
            #expect(proxied.allSatisfy { $0.route.kind == .playlist && $0.route.token == token })
            #expect(lines.contains(#"#EXT-X-SESSION-KEY:METHOD=AES-128,URI="https://\#(site.host)/live/keys/session.key""#))
            #expect(lines.contains("#EXT-X-STREAM-INF:BANDWIDTH=800000,AUDIO=\"aud\""))
        }
    }

    @Test func mediaPlaylistSendsOnlyTsSegmentsThroughTheProxy() async throws {
        let site = StubSite()
        site.set("/v/index.m3u8", text: """
        #EXTM3U
        #EXT-X-KEY:METHOD=NONE
        #EXT-X-MAP:URI="init.mp4"
        #EXTINF:6.0,
        seg1.ts
        #EXTINF:6.0,
        seg2.aac
        """)
        try await withProxy { proxy, _ in
            let playback = try await proxy.playbackURL(for: site.url("/v/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let lines = try await playlist(at: playback.url)
            let proxied = try await proxied(lines, by: proxy)
            #expect(proxied.count == 1)
            #expect(proxied.first?.route.kind == .segment)
            #expect(proxied.first?.upstream.absoluteString == "https://\(site.host)/v/seg1.ts")
            #expect(lines.contains("https://\(site.host)/v/seg2.aac"))
            #expect(lines.contains(#"#EXT-X-MAP:URI="https://\#(site.host)/v/init.mp4""#))
        }
    }

    @Test func byteRangePlaylistsAreLeftDirect() async throws {
        let site = StubSite()
        site.set("/v/index.m3u8", text: "#EXTM3U\n#EXTINF:6.0,\n#EXT-X-BYTERANGE:1000@0\nmedia.ts\n")
        try await withProxy { proxy, _ in
            let playback = try await proxy.playbackURL(for: site.url("/v/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let lines = try await playlist(at: playback.url)
            #expect(lines.compactMap(loopbackURL).isEmpty)
            #expect(lines.contains("https://\(site.host)/v/media.ts"))
        }
    }

    /// A playlist naming a local file gets a loopback URL in its place that always fails; nothing local is
    /// read, and the rest of the playlist still works.
    @Test func localReferencesBecomeAUrlThatAlwaysFails() async throws {
        let directory = try TemporaryDirectory()
        try directory.write("LOCAL-SECRET", to: "local.ts")
        let site = liveSite()
        site.set("/live/index.m3u8", text: "#EXTM3U\n#EXTINF:6.0,\n\(directory.file("local.ts").absoluteString)\n#EXTINF:6.0,\nseg1.ts\n")
        try await withProxy { proxy, _ in
            let playback = try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let lines = try await playlist(at: playback.url)
            let namesTheFile = lines.contains(where: { line in line.contains("file:") || line.contains("local.ts") })
            #expect(!namesTheFile)
            let references = lines.filter { !$0.hasPrefix("#") }
            #expect(references.count == 2)
            let blocked = try #require(URL(string: references[0]))
            #expect(blocked.host == "127.0.0.1" && blocked.port == playback.url.port && blocked.path == "/blocked")
            let (body, response) = try await LoopbackTestClient.get(blocked)
            #expect(response.statusCode == 404)
            #expect(!String(decoding: body, as: UTF8.self).contains("LOCAL-SECRET"))
            #expect(try await LoopbackTestClient.get(try #require(URL(string: references[1]))).1.statusCode == 200)
        }
    }

    @Test func relativeUrisResolveAgainstTheUrlAfterRedirects() async throws {
        let original = StubURLProtocol.uniqueHost()
        let final = StubURLProtocol.uniqueHost()
        StubURLProtocol.register(host: original) { request in
            let response = HTTPURLResponse(
                url: URL(string: "https://\(final)/edge/a/index.m3u8")!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
            return (response, Data("#EXTM3U\n#EXTINF:6,\nseg.ts\n#EXTINF:6,\n../seg.aac\n".utf8))
        }
        try await withProxy { proxy, _ in
            let playback = try await proxy.playbackURL(for: URL(string: "https://\(original)/short")!, offsetMilliseconds: 100, headers: [:])
            let lines = try await playlist(at: playback.url)
            #expect(try await proxied(lines, by: proxy).map(\.upstream.absoluteString) == ["https://\(final)/edge/a/seg.ts"])
            #expect(lines.contains("https://\(final)/edge/seg.aac"))
        }
    }

    @Test func nothingIsCachedBetweenPlaylistRequests() async throws {
        let site = liveSite()
        try await withProxy { proxy, _ in
            let playback = try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let first = try await playlist(at: playback.url)
            site.set("/live/index.m3u8", text: mediaPlaylist + "#EXTINF:6.0,\nseg3.ts\n")
            let second = try await playlist(at: playback.url)
            #expect(first.compactMap(loopbackURL).count == 2)
            #expect(second.compactMap(loopbackURL).count == 3)
            // A reload names the same segments with the same loopback URLs.
            #expect(Array(second.compactMap(loopbackURL).prefix(2)) == first.compactMap(loopbackURL))
            #expect(site.requests(path: "/live/index.m3u8").count == 2)
        }
    }

    @Test func aPlaylistThatFailsUpstreamIsA502() async throws {
        let site = StubSite()
        site.set("/gone.m3u8", text: "no", status: 404)
        site.set("/html.m3u8", text: "<html>blocked</html>")
        try await withProxy { proxy, recorder in
            for path in ["/gone.m3u8", "/html.m3u8", "/missing.m3u8"] {
                let playback = try await proxy.playbackURL(for: site.url(path), offsetMilliseconds: 100, headers: [:])
                let (_, response) = try await LoopbackTestClient.get(playback.url)
                #expect(response.statusCode == 502, "\(path)")
            }
            #expect(await recorder.settled().isEmpty)
        }
    }

    @Test func aPlaylistOverTheLineOrRewriteLimitIsA502() async throws {
        var limits = AudioSyncLimits.standard
        limits.maximumPlaylistLines = 50
        limits.maximumRewrittenPlaylistBytes = 1500
        let site = StubSite()
        site.set("/lines.m3u8", text: "#EXTM3U\n" + String(repeating: "\n", count: 60))
        // 49 lines of 330 bytes, rewritten to about 2 KB: each `a.ts` becomes a loopback URL.
        site.set("/grows.m3u8", text: "#EXTM3U\n" + String(repeating: "#EXTINF:6,\na.ts\n", count: 24))
        site.set("/fits.m3u8", text: "#EXTM3U\n" + String(repeating: "#EXTINF:6,\na.ts\n", count: 2))
        try await withProxy(limits: limits) { proxy, recorder in
            for (path, status) in [("/lines.m3u8", 502), ("/grows.m3u8", 502), ("/fits.m3u8", 200)] {
                let playback = try await proxy.playbackURL(for: site.url(path), offsetMilliseconds: 100, headers: [:])
                let (_, response) = try await LoopbackTestClient.get(playback.url)
                #expect(response.statusCode == status, "\(path)")
            }
            #expect(await recorder.settled().isEmpty)
        }
    }

    @Test func aStalledPlaylistServerIsA502AfterTheDeadline() async throws {
        var limits = AudioSyncLimits.standard
        limits.playlistTimeoutSeconds = 0.3
        try await withProxy(limits: limits, session: HangingURLProtocol.makeSession()) { proxy, _ in
            let playback = try await proxy.playbackURL(for: URL(string: "https://slow.test/a.m3u8")!, offsetMilliseconds: 100, headers: [:])
            let (_, response) = try await LoopbackTestClient.get(playback.url)
            #expect(response.statusCode == 502)
        }
    }

    // MARK: Segments

    @Test func segmentsArePatchedEndToEnd() async throws {
        let site = liveSite()
        let source = StandardSegment()
        try await withProxy { proxy, recorder in
            let playback = try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let lines = try await playlist(at: playback.url)
            let (data, response) = try await LoopbackTestClient.get(try segmentURL(from: lines))

            #expect(response.statusCode == 200)
            #expect(response.value(forHTTPHeaderField: "Content-Type") == "video/mp2t")
            #expect(response.value(forHTTPHeaderField: "Content-Length") == "\(source.data.count)")
            #expect(data == MpegTsTiming.applySignedOffset(source.data, milliseconds: 100).data)
            #expect(data != source.data)
            #expect(Builder.decodeTimestamp([UInt8](data), at: source.audio[0].ptsOffset) == 900_000 + 9000)
            #expect(Builder.decodeTimestamp([UInt8](data), at: source.video[0].ptsOffset) == 900_000)

            let events = await recorder.waitForEvents(count: 1)
            #expect(events == [AudioSyncEvent(attempt: playback.attempt, offsetMilliseconds: 100, kind: .patched)])
            #expect(events.first?.statusText == "Audio delayed 100 ms on compatible MPEG-TS segments.")
        }
    }

    @Test func aNegativeOffsetDelaysVideo() async throws {
        let site = liveSite()
        let source = StandardSegment()
        try await withProxy { proxy, recorder in
            let playback = try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: -150, headers: [:])
            let lines = try await playlist(at: playback.url)
            let (data, _) = try await LoopbackTestClient.get(try segmentURL(from: lines))
            #expect(Builder.decodeTimestamp([UInt8](data), at: source.video[0].ptsOffset) == 900_000 + 13_500)
            #expect(Builder.decodeTimestamp([UInt8](data), at: source.audio[0].ptsOffset) == 900_000)
            let events = await recorder.waitForEvents(count: 1)
            #expect(events.first?.statusText == "Video delayed 150 ms on compatible MPEG-TS segments.")
        }
    }

    @Test func theOriginalBytesAreServedWhenTheParserDeclines() async throws {
        let site = StubSite()
        site.set("/v/index.m3u8", text: "#EXTM3U\n#EXTINF:6,\nbad.ts\n#EXTINF:6,\nshort.ts\n")
        let aligned = Data(repeating: 0x00, count: 188 * 3)      // 188-aligned, but no sync bytes
        let misaligned = Data(repeating: 0x47, count: 200)
        site.set("/v/bad.ts", data: aligned)
        site.set("/v/short.ts", data: misaligned)
        try await withProxy { proxy, recorder in
            let playback = try await proxy.playbackURL(for: site.url("/v/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let lines = try await playlist(at: playback.url)

            let (first, firstResponse) = try await LoopbackTestClient.get(try segmentURL(from: lines, index: 0))
            #expect(firstResponse.statusCode == 200)
            #expect(firstResponse.value(forHTTPHeaderField: "Content-Type") == "video/mp2t")
            #expect(first == aligned)
            let (second, _) = try await LoopbackTestClient.get(try segmentURL(from: lines, index: 1))
            #expect(second == misaligned)

            let events = await recorder.waitForEvents(count: 2)
            #expect(events.map(\.kind) == [
                .unsupported(detail: "MPEG-TS sync byte was missing."),
                .unsupported(detail: "Not an aligned MPEG-TS segment."),
            ])
            #expect(events[0].statusText
                == "Audio sync unsupported for this segment (MPEG-TS sync byte was missing.) Playback is unchanged.")
        }
    }

    /// Windows lets `AdaptiveMediaSource` download a segment itself when the hook can't: the proxy sends the
    /// player to the original segment with a redirect.
    @Test func aSegmentThatFailsUpstreamRedirectsToTheOriginalAndIsAFailedEvent() async throws {
        let site = StubSite()
        site.set("/v/index.m3u8", text: "#EXTM3U\n#EXTINF:6,\ngone.ts\n#EXTINF:6,\nmissing-host.ts\n")
        site.set("/v/gone.ts", text: "nope", status: 404)
        try await withProxy { proxy, recorder in
            let playback = try await proxy.playbackURL(for: site.url("/v/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let lines = try await playlist(at: playback.url)
            let (body, response) = try await LoopbackTestClient.get(try segmentURL(from: lines, index: 0), followRedirects: false)
            #expect(response.statusCode == 302)
            #expect(response.value(forHTTPHeaderField: "Location") == "https://\(site.host)/v/gone.ts")
            #expect(response.value(forHTTPHeaderField: "Content-Length") == "\(body.count)")

            let events = await recorder.waitForEvents(count: 1)
            #expect(events == [AudioSyncEvent(attempt: playback.attempt, offsetMilliseconds: 100, kind: .failed)])
            #expect(events.first?.statusText == "Audio sync could not inspect this segment; stock playback continues.")
        }
    }

    @Test func aSegmentOverTheSizeCapIsRedirectedToTheOriginal() async throws {
        var limits = AudioSyncLimits.standard
        limits.maximumSegmentBytes = 1000
        let site = StubSite()
        site.set("/v/index.m3u8", text: "#EXTM3U\n#EXTINF:6,\nlarge.ts\n#EXTINF:6,\nannounced.ts\n#EXTINF:6,\nexact.ts\n")
        site.set("/v/large.ts", data: Data(repeating: 0x47, count: 1001))
        site.set("/v/announced.ts", data: Data(repeating: 0x47, count: 10), headers: ["Content-Length": "5000"])
        site.set("/v/exact.ts", data: Data(repeating: 0x47, count: 1000))
        try await withProxy(limits: limits) { proxy, recorder in
            let playback = try await proxy.playbackURL(for: site.url("/v/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let lines = try await playlist(at: playback.url)
            let large = try await LoopbackTestClient.get(try segmentURL(from: lines, index: 0), followRedirects: false)
            let announced = try await LoopbackTestClient.get(try segmentURL(from: lines, index: 1), followRedirects: false)
            let exact = try await LoopbackTestClient.get(try segmentURL(from: lines, index: 2), followRedirects: false)
            #expect(LoopbackTestClient.fallbackLocation(of: large.1) == "https://\(site.host)/v/large.ts")
            #expect(LoopbackTestClient.fallbackLocation(of: announced.1) == "https://\(site.host)/v/announced.ts")
            #expect(exact.1.statusCode == 200)
            #expect(exact.0.count == 1000)

            let events = await recorder.waitForEvents(count: 3)
            #expect(events.map(\.kind) == [.failed, .failed, .unsupported(detail: "Not an aligned MPEG-TS segment.")])
        }
    }

    @Test func aStalledSegmentServerRedirectsToTheOriginalAfterTheDeadline() async throws {
        var limits = AudioSyncLimits.standard
        limits.segmentTimeoutSeconds = 0.3
        // The playlist comes from a stub host; its one segment lives on a host that accepts and never answers.
        let site = StubSite()
        let hangingHost = "hang-\(UUID().uuidString.lowercased()).test"
        site.set("/v/index.m3u8", text: "#EXTM3U\n#EXTINF:6,\nhttps://\(hangingHost)/seg.ts\n")

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SplitProtocol.self]
        try await withProxy(limits: limits, session: URLSession(configuration: configuration)) { proxy, recorder in
            let playback = try await proxy.playbackURL(for: site.url("/v/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let lines = try await playlist(at: playback.url)
            let started = Date()
            let (_, response) = try await LoopbackTestClient.get(try segmentURL(from: lines), followRedirects: false)
            #expect(LoopbackTestClient.fallbackLocation(of: response) == "https://\(hangingHost)/seg.ts")
            #expect(Date().timeIntervalSince(started) < 5)
            #expect(await recorder.waitForEvents(count: 1).map(\.kind) == [.failed])
        }
    }

    @Test func aFailedSegmentRedirectsEvenWhenNothingWasAskedOfTheSync() async throws {
        // At 0 ms the proxy only relays; a segment it can't relay still reaches the player, from the original.
        let site = StubSite()
        site.set("/v/index.m3u8", text: "#EXTM3U\n#EXTINF:6,\ngone.ts\n")
        try await withProxy { proxy, recorder in
            let playback = try await proxy.playbackURL(for: site.url("/v/index.m3u8"), offsetMilliseconds: 0, headers: [:])
            let segment = try segmentURL(from: try await playlist(at: playback.url))
            let (body, response) = try await LoopbackTestClient.get(segment, followRedirects: false)
            #expect(LoopbackTestClient.fallbackLocation(of: response) == "https://\(site.host)/v/gone.ts")
            #expect(!body.isEmpty)
            #expect(await recorder.settled().isEmpty)

            // A HEAD gets the same status and Location, with no body.
            let (headBody, head) = try await LoopbackTestClient.get(segment, method: "HEAD", followRedirects: false)
            #expect(LoopbackTestClient.fallbackLocation(of: head) == "https://\(site.host)/v/gone.ts")
            #expect(headBody.isEmpty)
        }
    }

    /// A playlist can't put a raw line break in a reference (it ends the line), and `URL(string:)`
    /// percent-encodes other control characters, so the failed segment's 302 carries `%0D%0A` or `%09`;
    /// `redirectResponse` refuses a raw one as a second layer. Either way the head holds only the proxy's
    /// own headers.
    @Test func aControlCharacterInAReferenceCannotInjectAHeader() async throws {
        let site = StubSite()
        site.set("/v/index.m3u8", text: """
        #EXTM3U
        #EXTINF:6,
        seg.ts?x=%0D%0ASet-Cookie:%20pwned=1
        #EXTINF:6,
        seg.ts?x=\u{09}Set-Cookie:\u{7F}pwned=1
        """)
        try await withProxy { proxy, _ in
            let playback = try await proxy.playbackURL(for: site.url("/v/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let port = UInt16(try #require(playback.url.port))
            let segments = try await playlist(at: playback.url).compactMap(loopbackURL)
            #expect(segments.count == 2)
            for segment in segments {
                let request = Data("GET \(segment.path) HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8)
                let answer = text(try #require(await LoopbackTestClient.exchange(port: port, request: request)))
                let head = try #require(answer.components(separatedBy: "\r\n\r\n").first)
                #expect(head.hasPrefix("HTTP/1.1 302 ") || head.hasPrefix("HTTP/1.1 502 "), "\(head)")
                let names = head.components(separatedBy: "\r\n").dropFirst().map { $0.prefix { $0 != ":" }.lowercased() }
                // Only the headers the proxy writes itself, whatever the answer was.
                #expect(Set(names).isSubset(of: ["content-type", "content-length", "cache-control", "location", "connection"]),
                        "\(names)")
                #expect(!names.contains("set-cookie"))
                #expect(names.filter { $0 == "location" }.count <= 1)
            }
        }
    }

    @Test func aRedirectIsNeverBuiltForALocationWithAControlCharacter() {
        let safe = LoopbackHTTP.redirectResponse(to: "https://cdn.example.com/a/seg.ts?x=1")
        #expect(safe.map(text)?.hasPrefix("HTTP/1.1 302 Found\r\n") == true)
        #expect(safe.map(text)?.contains("Location: https://cdn.example.com/a/seg.ts?x=1\r\n") == true)
        #expect(safe.map(text)?.contains("Connection: close\r\n") == true)

        for hostile in [
            "https://h/a\r\nSet-Cookie: x=1", "https://h/a\nSet-Cookie: x=1", "https://h/a\rSet-Cookie: x=1",
            "https://h/a\u{0}", "https://h/a\t", "https://h/a\u{7F}", "",
        ] {
            #expect(LoopbackHTTP.redirectResponse(to: hostile) == nil, "\(hostile.debugDescription)")
        }
        #expect(LoopbackHTTP.reason(for: 302) == "Found")
    }

    @Test func aZeroOffsetRelaysSegmentsUntouchedAndSilently() async throws {
        let site = liveSite()
        let source = StandardSegment()
        try await withProxy { proxy, recorder in
            let playback = try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: 0, headers: [:])
            let lines = try await playlist(at: playback.url)
            let (data, response) = try await LoopbackTestClient.get(try segmentURL(from: lines))
            #expect(response.statusCode == 200)
            #expect(data == source.data)
            #expect(await recorder.settled().isEmpty)
        }
    }

    @Test func manySegmentsAtOnceAreAllPatched() async throws {
        let site = liveSite()
        let expected = MpegTsTiming.applySignedOffset(StandardSegment().data, milliseconds: 50).data
        try await withProxy { proxy, recorder in
            let playback = try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: 50, headers: [:])
            let lines = try await playlist(at: playback.url)
            let url = try segmentURL(from: lines)
            let bodies = try await withThrowingTaskGroup(of: Data.self) { group in
                for _ in 0..<16 { group.addTask { try await LoopbackTestClient.get(url).0 } }
                var all: [Data] = []
                for try await body in group { all.append(body) }
                return all
            }
            #expect(bodies.count == 16)
            #expect(bodies.allSatisfy { $0 == expected })
            let events = await recorder.waitForEvents(count: 16)
            #expect(events.count == 16)
            #expect(events.allSatisfy { $0.kind == .patched })
        }
    }

    // MARK: Headers

    @Test func channelHeadersGoUpstreamOnPlaylistAndSegmentRequests() async throws {
        let site = liveSite()
        let headers = ["User-Agent": "Channel/2.0", "Referer": "https://portal.example.com/watch"]
        try await withProxy { proxy, recorder in
            let playback = try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: 100, headers: headers)
            let lines = try await playlist(at: playback.url)
            _ = try await LoopbackTestClient.get(try segmentURL(from: lines))
            _ = await recorder.waitForEvents(count: 1)

            let upstream = site.requests
            #expect(upstream.count == 2)
            for request in upstream {
                #expect(request.value(forHTTPHeaderField: "User-Agent") == "Channel/2.0")
                #expect(request.value(forHTTPHeaderField: "Referer") == "https://portal.example.com/watch")
            }
        }
    }

    @Test func aMacUserAgentIsUsedWhenTheChannelSetsNone() async throws {
        let site = liveSite()
        try await withProxy { proxy, _ in
            let playback = try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            _ = try await playlist(at: playback.url)
            #expect(site.requests.first?.value(forHTTPHeaderField: "User-Agent") == "ToddTV/1.0 (Mac Playback)")
        }
    }

    // MARK: Tokens and routes

    @Test func requestsWithoutALiveTokenAreA404() async throws {
        let site = liveSite()
        try await withProxy { proxy, recorder in
            let playback = try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let good = try #require(AudioSyncRoute.parse(path: playback.url.path))
            let port = try #require(playback.url.port)
            func url(_ path: String) -> URL { URL(string: "http://127.0.0.1:\(port)\(path)")! }

            let wrongToken = AudioSyncRoute.path(token: "not-the-token", kind: .playlist, resourceID: good.resourceID)
            let segmentPath = AudioSyncRoute.path(token: "not-the-token", kind: .segment, resourceID: good.resourceID)
            for path in ["/", "/favicon.ico", "/index.m3u8", wrongToken, segmentPath, "/\(good.token)", "/\(good.token)/p", "/\(good.token)/p/zzz.m3u8"] {
                let (_, response) = try await LoopbackTestClient.get(url(path))
                #expect(response.statusCode == 404, "\(path)")
            }
            // Nothing was fetched upstream for any of them.
            #expect(site.requests.isEmpty)
            #expect(await recorder.settled().isEmpty)

            // The real one still works.
            let (_, response) = try await LoopbackTestClient.get(playback.url)
            #expect(response.statusCode == 200)
        }
    }

    @Test func aTokenIsNotAKeyToArbitrarySchemes() async throws {
        let site = liveSite()
        try await withProxy { proxy, _ in
            let playback = try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let token = try #require(AudioSyncRoute.parse(path: playback.url.path)).token
            let port = try #require(playback.url.port)
            for target in ["file:///etc/hosts", "ftp://example.com/a.ts"] {
                let encoded = Data(target.utf8).base64URLEncodedString()
                for (kind, ext) in [("s", "ts"), ("p", "m3u8")] {
                    let url = URL(string: "http://127.0.0.1:\(port)/\(token)/\(kind)/\(encoded).\(ext)")!
                    let (_, response) = try await LoopbackTestClient.get(url)
                    #expect(response.statusCode == 404, "\(target)")
                }
            }
        }
    }

    /// The old paths carried the upstream URL; a live token then fetched whatever a path named. Now a token
    /// reaches only what its own attempt issued.
    @Test func aLiveTokenReachesOnlyWhatItsAttemptIssued() async throws {
        let site = liveSite()
        let elsewhere = StubSite()
        elsewhere.set("/private/data.ts", data: StandardSegment().data)
        elsewhere.set("/private/list.m3u8", text: mediaPlaylist)
        try await withProxy { proxy, recorder in
            let playback = try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let other = try await proxy.playbackURL(for: site.url("/live/index.m3u8?other=1"), offsetMilliseconds: 100, headers: [:])
            let token = try #require(AudioSyncRoute.parse(path: playback.url.path)).token
            let port = try #require(playback.url.port)
            let segment = try segmentURL(from: try await playlist(at: playback.url))
            let segmentID = try #require(AudioSyncRoute.parse(path: segment.path)).resourceID
            let otherSegment = try segmentURL(from: try await playlist(at: other.url))
            let otherID = try #require(AudioSyncRoute.parse(path: otherSegment.path)).resourceID
            let requestsBefore = site.requests.count

            var paths: [String] = []
            for (kind, path) in [(AudioSyncRoute.Kind.segment, "/private/data.ts"), (.playlist, "/private/list.m3u8")] {
                // The old way of naming an upstream: its URL, base64url-encoded.
                let encoded = Data(elsewhere.url(path).absoluteString.utf8).base64URLEncodedString()
                paths.append(AudioSyncRoute.path(token: token, kind: kind, resourceID: String(encoded.prefix(64))))
                paths.append("/\(token)/\(kind.rawValue)/\(encoded).\(kind.pathExtension)")
            }
            paths += [
                AudioSyncRoute.path(token: token, kind: .segment, resourceID: "AAAAAAAAAAAAAAA"),
                AudioSyncRoute.path(token: token, kind: .segment, resourceID: otherID),       // another attempt's id
                AudioSyncRoute.path(token: token, kind: .playlist, resourceID: segmentID),    // an id of another kind
            ]
            for path in paths {
                let (_, response) = try await LoopbackTestClient.get(URL(string: "http://127.0.0.1:\(port)\(path)")!)
                #expect(response.statusCode == 404, "\(path)")
            }
            #expect(elsewhere.requests.isEmpty, "nothing the attempt never issued was fetched")
            #expect(site.requests.count == requestsBefore)
            #expect(await recorder.settled().isEmpty)

            // What it did issue still works.
            #expect(try await LoopbackTestClient.get(segment).1.statusCode == 200)
        }
    }

    @Test func noLoopbackUrlHoldsAnyPartOfTheUpstream() async throws {
        let site = StubSite()
        let cdn = StubSite()
        let user = "someuser", password = "s3cret-pass", query = "q-token-77"
        let media = "#EXTM3U\n#EXTINF:6,\nseg-\(user)-1.ts?auth=\(query)\n#EXTINF:6,\nhttps://\(cdn.host)/\(password)/2.ts?auth=\(query)\n"
        site.set("/live/\(user)/\(password)/video/\(password).m3u8", text: media)
        site.set("/live/\(user)/\(password)/audio/\(user).m3u8", text: media)
        cdn.set("/edge/\(user)/hi.m3u8", text: media)
        let upstream = site.url("/live/\(user)/\(password)/123.m3u8?token=\(query)")
        site.set("/live/\(user)/\(password)/123.m3u8", text: """
        #EXTM3U
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="Main",URI="audio/\(user).m3u8?auth=\(query)"
        #EXT-X-STREAM-INF:BANDWIDTH=1,AUDIO="a"
        video/\(password).m3u8?auth=\(query)
        #EXT-X-STREAM-INF:BANDWIDTH=2
        https://\(cdn.host)/edge/\(user)/hi.m3u8?auth=\(query)
        """)

        try await withProxy { proxy, _ in
            let playback = try await proxy.playbackURL(for: upstream, offsetMilliseconds: 100, headers: [:])
            var loopback = [playback.url]
            let master = try await playlist(at: playback.url).compactMap(loopbackURL)
            #expect(master.count == 3)
            loopback += master
            for variant in master {
                let segments = try await playlist(at: variant).compactMap(loopbackURL)
                #expect(segments.count == 2, "\(variant)")
                loopback += segments
            }

            let secrets = [site.host, cdn.host, user, password, query, "live", "edge", "123", "auth"]
            for url in loopback {
                for secret in secrets {
                    #expect(!url.absoluteString.contains(secret), "\(secret) in a loopback URL")
                }
                #expect(url.query == nil && url.fragment == nil && url.user == nil)
                let parts = url.path.split(separator: "/", omittingEmptySubsequences: false)
                #expect(parts.count == 4)
                let id = parts.last.map { String($0.prefix { $0 != "." }) } ?? ""
                #expect(id.count == 15, "an id holds 11 bytes: no room for a URL")
            }
            // And the cross-host CDN entries still work through those ids.
            #expect(cdn.requests(path: "/edge/\(user)/hi.m3u8").count == 1)
            let cdnSegment = try #require(loopback.last)
            _ = try await LoopbackTestClient.get(cdnSegment, followRedirects: false)
            #expect(cdn.requests(path: "/\(password)/2.ts").count == 1)
        }
    }

    @Test func eachAttemptNamesTheSameStreamDifferently() async throws {
        let site = liveSite()
        try await withProxy { proxy, _ in
            let first = try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let firstSegment = try segmentURL(from: try await playlist(at: first.url))
            let second = try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: 150, headers: [:])
            let secondSegment = try segmentURL(from: try await playlist(at: second.url))
            #expect(AudioSyncRoute.parse(path: first.url.path)?.resourceID != AudioSyncRoute.parse(path: second.url.path)?.resourceID)
            #expect(AudioSyncRoute.parse(path: firstSegment.path)?.resourceID != AudioSyncRoute.parse(path: secondSegment.path)?.resourceID)
            #expect(try await LoopbackTestClient.get(firstSegment).1.statusCode == 404, "revoked with its attempt")
            #expect(try await LoopbackTestClient.get(secondSegment).1.statusCode == 200)
        }
    }

    @Test func eachAttemptRemembersABoundedNumberOfResources() async throws {
        var limits = AudioSyncLimits.standard
        limits.resourceCapacity = .init(playlists: 2, segments: 3)
        let site = StubSite()
        site.set("/v/master.m3u8", text: (1...4).map { "#EXT-X-STREAM-INF:BANDWIDTH=\($0)\nv\($0).m3u8" }
            .joined(separator: "\n").replacingOccurrences(of: "#EXT-X-STREAM-INF:BANDWIDTH=1", with: "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1"))
        for index in 1...4 {
            site.set("/v/v\(index).m3u8", text: "#EXTM3U\n" + (1...5).map { "#EXTINF:6,\nv\(index)-\($0).ts" }.joined(separator: "\n"))
        }
        for index in 1...5 { site.set("/v/v4-\(index).ts", data: StandardSegment().data) }
        try await withProxy(limits: limits) { proxy, _ in
            let playback = try await proxy.playbackURL(for: site.url("/v/master.m3u8"), offsetMilliseconds: 0, headers: [:])
            let variants = try await playlist(at: playback.url).compactMap(loopbackURL)
            #expect(variants.count == 4)
            var statuses: [Int] = []
            for variant in variants { statuses.append(try await LoopbackTestClient.get(variant).1.statusCode) }
            #expect(statuses == [404, 404, 200, 200], "only the newest two playlists are held")

            let segments = try await playlist(at: variants[3]).compactMap(loopbackURL)
            statuses = []
            for segment in segments { statuses.append(try await LoopbackTestClient.get(segment).1.statusCode) }
            #expect(statuses == [404, 404, 200, 200, 200], "only the newest three segments are held")
            // The starting playlist is never dropped.
            #expect(try await LoopbackTestClient.get(playback.url).1.statusCode == 200)
        }
    }

    @Test func tokensAreRandomAndLongEnough() async throws {
        let site = liveSite()
        try await withProxy { proxy, _ in
            var tokens = Set<String>()
            for index in 0..<5 {
                let playback = try await proxy.playbackURL(for: site.url("/live/index.m3u8?n=\(index)"), offsetMilliseconds: 100, headers: [:])
                let token = try #require(AudioSyncRoute.parse(path: playback.url.path)).token
                // 128 bits is 22 base64url characters; these carry 192 bits.
                #expect(token.count >= 22)
                #expect(token.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
                tokens.insert(token)
            }
            #expect(tokens.count == 5)
        }
        #expect(AudioSyncProxy.makeToken() != AudioSyncProxy.makeToken())
        #expect(AudioSyncProxy.makeToken().count == 32)
    }

    @Test func aNewAttemptForTheSameStreamRevokesTheOldToken() async throws {
        let site = liveSite()
        try await withProxy { proxy, _ in
            let first = try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let second = try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: 150, headers: [:])
            #expect(first.attempt != second.attempt)
            #expect(first.url != second.url)
            #expect(first.url.port == second.url.port)

            let (_, stale) = try await LoopbackTestClient.get(first.url)
            let (_, fresh) = try await LoopbackTestClient.get(second.url)
            #expect(stale.statusCode == 404)
            #expect(fresh.statusCode == 200)
        }
    }

    // MARK: Overlapping starts

    enum ResumeOrder: String, CaseIterable, Sendable {
        case olderLast, olderFirst
    }

    /// Two calls for one stream overlap; the older one may resume after the newer one. Whichever resumes
    /// first, the older call is superseded (`CancellationError`) and the newer call's URL stays live.
    @Test(arguments: ResumeOrder.allCases)
    func anOlderCallForTheSameStreamNeverRevokesANewerOne(order: ResumeOrder) async throws {
        let site = liveSite()
        let upstream = site.url("/live/index.m3u8")
        try await withProxy { proxy, _ in
            try await proxy.start()
            let gates = ResumeGates()
            await proxy.setResumeHook { await gates.hold() }

            let older = Task { try await proxy.playbackURL(for: upstream, offsetMilliseconds: 100, headers: [:]) }
            await gates.waitForArrivals(1)
            let newer = Task { try await proxy.playbackURL(for: upstream, offsetMilliseconds: 150, headers: [:]) }
            await gates.waitForArrivals(2)
            #expect(await proxy.pendingStartCount == 1)

            let playback: AudioSyncPlayback
            switch order {
            case .olderLast:
                await gates.open(1)
                playback = try await newer.value
                await gates.open(0)
                await #expect(throws: CancellationError.self) { try await older.value }
            case .olderFirst:
                await gates.open(0)
                await #expect(throws: CancellationError.self) { try await older.value }
                await gates.open(1)
                playback = try await newer.value
            }
            #expect(try await LoopbackTestClient.get(playback.url).1.statusCode == 200)
            #expect(await proxy.pendingStartCount == 0)
            #expect(site.requests(path: "/live/index.m3u8").count == 1)
        }
    }

    /// Calls for different streams never supersede each other.
    @Test func overlappingCallsForDifferentStreamsBothSucceed() async throws {
        let site = liveSite()
        try await withProxy { proxy, _ in
            try await proxy.start()
            let gates = ResumeGates()
            await proxy.setResumeHook { await gates.hold() }
            let first = Task { try await proxy.playbackURL(for: site.url("/live/index.m3u8?a"), offsetMilliseconds: 100, headers: [:]) }
            await gates.waitForArrivals(1)
            let second = Task { try await proxy.playbackURL(for: site.url("/live/index.m3u8?b"), offsetMilliseconds: 100, headers: [:]) }
            await gates.waitForArrivals(2)
            await gates.open(1)
            await gates.open(0)
            for playback in [try await first.value, try await second.value] {
                #expect(try await LoopbackTestClient.get(playback.url).1.statusCode == 200)
            }
            #expect(await proxy.pendingStartCount == 0)
        }
    }

    /// A call that began before `stop()` never makes an attempt on the listener a later start opens.
    @Test func aCallOvertakenByStopMakesNoAttempt() async throws {
        let site = liveSite()
        try await withProxy { proxy, _ in
            try await proxy.start()
            let gates = ResumeGates()
            await proxy.setResumeHook { await gates.hold() }
            let early = Task { try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: 100, headers: [:]) }
            await gates.waitForArrivals(1)

            await proxy.stop()
            #expect(await proxy.pendingStartCount == 0)
            await proxy.setResumeHook(nil)
            try await proxy.start()
            await gates.open(0)
            await #expect(throws: CancellationError.self) { try await early.value }
            #expect(site.requests.isEmpty)

            let playback = try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            #expect(try await LoopbackTestClient.get(playback.url).1.statusCode == 200)
        }
    }

    /// Without a hook, on the real start path: two calls for one stream while the listener starts. Whether
    /// they overlap and however they resume, one URL works, a call that fails was superseded, and nothing
    /// is left pending. (Which call is newer can't be seen from here; the tests above pin that down.)
    @Test func overlappingCallsWhileTheListenerStartsLeaveOneWorkingUrl() async throws {
        let site = liveSite()
        for _ in 0..<10 {
            try await withProxy { proxy, _ in
                let upstream = site.url("/live/index.m3u8")
                async let first = capturePlayback { try await proxy.playbackURL(for: upstream, offsetMilliseconds: 100, headers: [:]) }
                async let second = capturePlayback { try await proxy.playbackURL(for: upstream, offsetMilliseconds: 150, headers: [:]) }
                let results = await [first, second]
                let live = try await withThrowingTaskGroup(of: Bool.self) { group in
                    for case .success(let playback) in results {
                        group.addTask { try await LoopbackTestClient.get(playback.url).1.statusCode == 200 }
                    }
                    return try await group.reduce(into: [Bool]()) { $0.append($1) }
                }
                // Both succeed only when they didn't overlap; then the later one revoked the earlier.
                #expect(live.contains(true))
                #expect(live.filter { $0 }.count == 1)
                for case .failure(let error) in results { #expect(error is CancellationError) }
                #expect(await proxy.pendingStartCount == 0)
            }
        }
    }

    @Test func endingAnAttemptRevokesItsToken() async throws {
        let site = liveSite()
        try await withProxy { proxy, _ in
            let playback = try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let lines = try await playlist(at: playback.url)
            let segment = try segmentURL(from: lines)
            #expect(try await LoopbackTestClient.get(segment).1.statusCode == 200)

            await proxy.endAttempt(playback.attempt)
            #expect(try await LoopbackTestClient.get(segment).1.statusCode == 404)
            #expect(try await LoopbackTestClient.get(playback.url).1.statusCode == 404)
            await proxy.endAttempt(9999)   // unknown attempts are ignored
        }
    }

    @Test func onlyTheNewestAttemptsStayValid() async throws {
        let site = liveSite()
        try await withProxy { proxy, _ in
            var urls: [URL] = []
            for index in 0..<(AudioSyncProxy.maximumLiveAttempts + 2) {
                let playback = try await proxy.playbackURL(for: site.url("/live/index.m3u8?channel=\(index)"), offsetMilliseconds: 100, headers: [:])
                urls.append(playback.url)
            }
            var statuses: [Int] = []
            for url in urls { statuses.append(try await LoopbackTestClient.get(url).1.statusCode) }
            #expect(statuses == [404, 404] + Array(repeating: 200, count: AudioSyncProxy.maximumLiveAttempts))
        }
    }

    @Test func eventsCarryTheirOwnAttempt() async throws {
        let site = liveSite()
        let other = liveSite()
        try await withProxy { proxy, recorder in
            let a = try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let b = try await proxy.playbackURL(for: other.url("/live/index.m3u8"), offsetMilliseconds: -50, headers: [:])
            for playback in [a, b] {
                let lines = try await playlist(at: playback.url)
                _ = try await LoopbackTestClient.get(try segmentURL(from: lines))
            }
            let events = await recorder.waitForEvents(count: 2)
            #expect(Set(events.map(\.attempt)) == [a.attempt, b.attempt])
            #expect(events.first { $0.attempt == a.attempt }?.offsetMilliseconds == 100)
            #expect(events.first { $0.attempt == b.attempt }?.offsetMilliseconds == -50)
        }
    }

    @Test func nonHttpStreamsAreRejected() async throws {
        try await withProxy { proxy, _ in
            for text in ["file:///tmp/a.m3u8", "ftp://example.com/a.m3u8", "rtsp://example.com/live"] {
                await #expect(throws: AudioSyncProxyError.unsupportedURL) {
                    _ = try await proxy.playbackURL(for: URL(string: text)!, offsetMilliseconds: 100, headers: [:])
                }
            }
        }
    }

    // MARK: HTTP behaviour

    @Test func headRequestsGetHeadersOnlyAndNoEvents() async throws {
        let site = liveSite()
        try await withProxy { proxy, recorder in
            let playback = try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let (body, response) = try await LoopbackTestClient.get(playback.url)
            let (headBody, headResponse) = try await LoopbackTestClient.get(playback.url, method: "HEAD")
            #expect(headResponse.statusCode == 200)
            #expect(headBody.isEmpty)
            #expect(headResponse.value(forHTTPHeaderField: "Content-Length") == "\(body.count)")
            #expect(headResponse.value(forHTTPHeaderField: "Content-Type") == response.value(forHTTPHeaderField: "Content-Type"))

            let segment = try segmentURL(from: HLSPlaylistText.lines(text(body)))
            let (segmentBody, segmentHead) = try await LoopbackTestClient.get(segment, method: "HEAD")
            #expect(segmentHead.statusCode == 200)
            #expect(segmentBody.isEmpty)
            #expect(segmentHead.value(forHTTPHeaderField: "Content-Length") == "\(StandardSegment().data.count)")
            #expect(await recorder.settled().isEmpty)
        }
    }

    @Test func otherMethodsAreA405() async throws {
        let site = liveSite()
        try await withProxy { proxy, _ in
            let playback = try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let port = try #require(playback.url.port)
            for method in ["POST", "PUT", "DELETE", "OPTIONS", "BREW"] {
                let request = Data("\(method) \(playback.url.path) HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 0\r\n\r\n".utf8)
                let answer = try #require(await LoopbackTestClient.exchange(port: UInt16(port), request: request))
                let head = text(answer)
                #expect(head.hasPrefix("HTTP/1.1 405 Method Not Allowed\r\n"), "\(method)")
                #expect(head.contains("Allow: GET, HEAD\r\n"))
                #expect(head.contains("Connection: close\r\n"))
            }
            #expect(site.requests.isEmpty)
        }
    }

    @Test func malformedRequestsAreA400() async throws {
        let site = liveSite()
        try await withProxy { proxy, _ in
            let playback = try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let port = UInt16(try #require(playback.url.port))
            for raw in ["garbage\r\n\r\n", "GET\r\n\r\n", "GET /x HTTP/2.0\r\n\r\n", "get /x HTTP/1.1\r\n\r\n", "GET x HTTP/1.1\r\n\r\n", "GET http://example.com/x HTTP/1.1\r\n\r\n"] {
                let answer = try #require(await LoopbackTestClient.exchange(port: port, request: Data(raw.utf8)), "\(raw.debugDescription)")
                #expect(text(answer).hasPrefix("HTTP/1.1 400 Bad Request\r\n"), "\(raw.debugDescription)")
            }
        }
    }

    @Test func aRangeRequestGetsTheWholeBodyWithA200() async throws {
        let site = liveSite()
        try await withProxy { proxy, _ in
            let playback = try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let port = UInt16(try #require(playback.url.port))
            let request = Data("GET \(playback.url.path) HTTP/1.1\r\nHost: 127.0.0.1\r\nRange: bytes=0-9\r\n\r\n".utf8)
            let answer = text(try #require(await LoopbackTestClient.exchange(port: port, request: request)))
            #expect(answer.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(answer.contains("#EXTM3U"))
        }
    }

    @Test func anOversizedRequestHeadIsRefusedAndTheProxyKeepsWorking() async throws {
        let site = liveSite()
        try await withProxy { proxy, _ in
            let playback = try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let port = UInt16(try #require(playback.url.port))
            let huge = "GET \(playback.url.path) HTTP/1.1\r\nHost: 127.0.0.1\r\nX-Padding: " + String(repeating: "a", count: 200_000)
            // The server answers 431 and closes; depending on timing the client may see the reset instead.
            let answer = await LoopbackTestClient.exchange(port: port, request: Data(huge.utf8))
            if let answer { #expect(text(answer).hasPrefix("HTTP/1.1 431 ")) }
            #expect(try await LoopbackTestClient.get(playback.url).1.statusCode == 200)
        }
        #expect(LoopbackHTTP.maximumRequestHeadBytes == 16 * 1024)
    }

    @Test func aClientThatNeverFinishesItsRequestIsDropped() async throws {
        var limits = AudioSyncLimits.standard
        limits.requestHeadTimeoutSeconds = 0.3
        let site = liveSite()
        try await withProxy(limits: limits) { proxy, _ in
            let playback = try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let port = UInt16(try #require(playback.url.port))
            let started = Date()
            let answer = await LoopbackTestClient.exchange(port: port, request: Data("GET /x HTTP/1.1\r\nHost: 127".utf8), timeout: 5)
            #expect(answer == nil)
            #expect(Date().timeIntervalSince(started) < 3)
        }
    }

    @Test func requestHeadParsingStripsTheQueryString() {
        #expect(LoopbackHTTP.parseRequestLine(Data("GET /a/b?x=1#y HTTP/1.1\r\nHost: h\r\n\r\n".utf8)) == LoopbackRequest(method: "GET", path: "/a/b"))
        #expect(LoopbackHTTP.parseRequestLine(Data("HEAD / HTTP/1.0\r\n\r\n".utf8)) == LoopbackRequest(method: "HEAD", path: "/"))
        #expect(LoopbackHTTP.requestHead(in: Data("GET / HTTP/1.1\r\nHost: h\r\n".utf8)) == nil)
        #expect(LoopbackHTTP.requestHead(in: Data("GET / HTTP/1.1\r\n\r\nextra".utf8)) == Data("GET / HTTP/1.1\r\n\r\n".utf8))
    }

    // MARK: Binding and lifecycle

    @Test func theListenerIsBoundToLoopbackOnly() async throws {
        let site = liveSite()
        try await withProxy { proxy, _ in
            let playback = try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let port = UInt16(try #require(playback.url.port))
            #expect(playback.url.host == "127.0.0.1")
            #expect(LoopbackTestClient.canConnect(host: "127.0.0.1", port: port))
            // IPv6 loopback is not bound.
            #expect(!LoopbackTestClient.canConnect(host: "::1", port: port))
            // Nor is any address of a real interface (en0 and friends), which is what 0.0.0.0 would expose.
            for address in LoopbackTestClient.nonLoopbackIPv4Addresses() {
                #expect(!LoopbackTestClient.canConnect(host: address, port: port), "\(address)")
            }
        }
    }

    @Test func stoppingClosesThePortAndRevokesEverything() async throws {
        let site = liveSite()
        try await withProxy { proxy, _ in
            let playback = try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let port = UInt16(try #require(playback.url.port))
            #expect(LoopbackTestClient.canConnect(host: "127.0.0.1", port: port))

            await proxy.stop()
            // Give the listener a moment to close.
            var closed = false
            for _ in 0..<50 where !closed {
                closed = !LoopbackTestClient.canConnect(host: "127.0.0.1", port: port)
                if !closed { try await Task.sleep(nanoseconds: 20_000_000) }
            }
            #expect(closed)
            await #expect(throws: (any Error).self) { _ = try await LoopbackTestClient.get(playback.url) }
        }
    }

    @Test func theProxyCanBeRestartedAfterStopping() async throws {
        let site = liveSite()
        try await withProxy { proxy, _ in
            let first = try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            await proxy.stop()
            let second = try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            #expect(try await LoopbackTestClient.get(second.url).1.statusCode == 200)
            #expect(first.attempt != second.attempt)
        }
    }

    @Test func stoppingWhileStartingLeavesAProxyThatStillWorks() async throws {
        let site = liveSite()
        try await withProxy { proxy, _ in
            for round in 0..<15 {
                let racing = Task { try? await proxy.playbackURL(for: site.url("/live/index.m3u8?round=\(round)"), offsetMilliseconds: 100, headers: [:]) }
                if round % 2 == 0 { await Task.yield() }
                await proxy.stop()
                _ = await racing.value

                let playback = try await proxy.playbackURL(for: site.url("/live/index.m3u8"), offsetMilliseconds: 100, headers: [:])
                #expect(try await LoopbackTestClient.get(playback.url).1.statusCode == 200, "round \(round)")
            }
        }
    }

    @Test func startingTwiceAndStartingConcurrentlyUsesOneListener() async throws {
        let site = liveSite()
        try await withProxy { proxy, _ in
            try await proxy.start()
            try await proxy.start()
            let ports = try await withThrowingTaskGroup(of: Int?.self) { group in
                for index in 0..<8 {
                    group.addTask {
                        try await proxy.playbackURL(for: site.url("/live/index.m3u8?n=\(index)"), offsetMilliseconds: 100, headers: [:]).url.port
                    }
                }
                var all: [Int?] = []
                for try await port in group { all.append(port) }
                return all
            }
            #expect(Set(ports).count == 1)
            #expect(ports.first! != nil)
        }
    }

    @Test func aStartedProxyAnswersWithoutAnyAttempt() async throws {
        try await withProxy { proxy, _ in
            try await proxy.start()
            // No attempt, no token: everything is a 404, but something is listening.
            let port = try await proxy.playbackURL(for: URL(string: "https://example.com/a.m3u8")!, offsetMilliseconds: 10, headers: [:]).url.port
            let (_, response) = try await LoopbackTestClient.get(URL(string: "http://127.0.0.1:\(try #require(port))/")!)
            #expect(response.statusCode == 404)
        }
    }
}

/// Serves `StubURLProtocol` hosts normally, except hosts starting with `hang-`, which accept and never answer.
final class SplitProtocol: URLProtocol, @unchecked Sendable {
    private let delegate = StubURLProtocolBridge()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if request.url?.host?.hasPrefix("hang-") == true { return }
        delegate.load(request, into: self)
    }

    override func stopLoading() {}
}

/// Runs a request through `StubURLProtocol`'s registered handlers from inside another protocol.
final class StubURLProtocolBridge: @unchecked Sendable {
    func load(_ request: URLRequest, into protocolInstance: URLProtocol) {
        let session = StubURLProtocol.makeSession()
        // URLProtocol is not Sendable, but its client callbacks are made from whatever thread finishes the load.
        nonisolated(unsafe) let owner = protocolInstance
        session.dataTask(with: request) { data, response, error in
            let client = owner.client
            if let error {
                client?.urlProtocol(owner, didFailWithError: error)
                return
            }
            if let response { client?.urlProtocol(owner, didReceive: response, cacheStoragePolicy: .notAllowed) }
            if let data { client?.urlProtocol(owner, didLoad: data) }
            client?.urlProtocolDidFinishLoading(owner)
        }.resume()
    }
}

/// Holds each `playbackURL` call at the proxy's resume hook, numbered in the order they arrive, until the
/// test opens its gate.
private actor ResumeGates {
    private var arrivals = 0
    private var opened: Set<Int> = []
    private var held: [Int: CheckedContinuation<Void, Never>] = [:]
    private var arrivalWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    func hold() async {
        let index = arrivals
        arrivals += 1
        let ready = arrivalWaiters.filter { $0.count <= arrivals }
        arrivalWaiters.removeAll { $0.count <= arrivals }
        for waiter in ready { waiter.continuation.resume() }
        guard !opened.contains(index) else { return }
        await withCheckedContinuation { held[index] = $0 }
    }

    func waitForArrivals(_ count: Int) async {
        guard arrivals < count else { return }
        await withCheckedContinuation { arrivalWaiters.append((count, $0)) }
    }

    func open(_ index: Int) {
        opened.insert(index)
        held.removeValue(forKey: index)?.resume()
    }
}

private func capturePlayback(_ operation: () async throws -> AudioSyncPlayback) async -> Result<AudioSyncPlayback, Error> {
    do { return .success(try await operation()) } catch { return .failure(error) }
}
