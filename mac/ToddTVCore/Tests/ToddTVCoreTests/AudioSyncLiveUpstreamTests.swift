import Foundation
import Testing
@testable import ToddTVCore

/// The same proxy, but its upstream is a real HTTP server on loopback and it uses a real `URLSession`:
/// this covers what `StubURLProtocol` can't show (real redirects, bodies that end when the connection closes,
/// a server that stops answering).
@Suite struct AudioSyncLiveUpstreamTests {
    private func withProxy<T>(
        limits: AudioSyncLimits = .standard,
        _ body: (AudioSyncProxy, AudioSyncEventRecorder) async throws -> T
    ) async throws -> T {
        let proxy = AudioSyncProxy(session: LoopbackTestClient.session(), limits: limits)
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

    private func proxiedSegments(in playback: AudioSyncPlayback) async throws -> [URL] {
        let (data, response) = try await LoopbackTestClient.get(playback.url)
        #expect(response.statusCode == 200)
        return HLSPlaylistText.lines(String(decoding: data, as: UTF8.self))
            .filter { $0.hasPrefix("http://127.0.0.1:") }
            .compactMap { URL(string: $0) }
    }

    private let playlist = Data("#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6.0,\nseg.ts\n".utf8)

    @Test func patchesASegmentFromARealServerAndForwardsHeaders() async throws {
        let source = StandardSegment()
        let server = try await LocalUpstreamServer { [playlist] request in
            switch request.path {
            case "/live/index.m3u8": .response(headers: ["Content-Type": "application/vnd.apple.mpegurl"], body: playlist)
            case "/live/seg.ts": .response(headers: ["Content-Type": "video/mp2t"], body: source.data)
            default: .response(status: 404, body: Data())
            }
        }
        defer { server.stop() }

        try await withProxy { proxy, recorder in
            let playback = try await proxy.playbackURL(
                for: server.url("/live/index.m3u8"), offsetMilliseconds: 100,
                headers: ["User-Agent": "Channel/3", "Referer": "https://portal.example.com/"])
            let segments = try await proxiedSegments(in: playback)
            #expect(segments.count == 1)
            let (data, response) = try await LoopbackTestClient.get(try #require(segments.first))
            #expect(response.statusCode == 200)
            #expect(data == MpegTsTiming.applySignedOffset(source.data, milliseconds: 100).data)
            #expect(await recorder.waitForEvents(count: 1).map(\.kind) == [.patched])

            #expect(server.requests.map(\.path) == ["/live/index.m3u8", "/live/seg.ts"])
            for request in server.requests {
                #expect(request.headers["user-agent"] == "Channel/3")
                #expect(request.headers["referer"] == "https://portal.example.com/")
            }
        }
    }

    @Test func relativeUrisFollowARealRedirect() async throws {
        let server = try await LocalUpstreamServer { [playlist] request in
            switch request.path {
            case "/short": .redirect("/edge/a/index.m3u8")
            case "/edge/a/index.m3u8": .response(body: playlist)
            default: .response(status: 404, body: Data())
            }
        }
        defer { server.stop() }

        try await withProxy { proxy, _ in
            let playback = try await proxy.playbackURL(for: server.url("/short"), offsetMilliseconds: 100, headers: [:])
            let segments = try await proxiedSegments(in: playback)
            let segment = try #require(segments.first)
            #expect(await proxy.resource(at: segment)?.upstream == server.url("/edge/a/seg.ts"))
        }
    }

    @Test func aSegmentAnnouncedOverTheCapIsRefusedBeforeItsBody() async throws {
        var limits = AudioSyncLimits.standard
        limits.maximumSegmentBytes = 100_000
        let server = try await LocalUpstreamServer { [playlist] request in
            request.path.hasSuffix(".m3u8")
                ? .response(body: playlist)
                : .response(body: Data(repeating: 0x47, count: 188), announcedLength: 5_000_000)
        }
        defer { server.stop() }

        try await withProxy(limits: limits) { proxy, recorder in
            let playback = try await proxy.playbackURL(for: server.url("/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let segment = try #require(try await proxiedSegments(in: playback).first)
            let (_, response) = try await LoopbackTestClient.get(segment, followRedirects: false)
            #expect(LoopbackTestClient.fallbackLocation(of: response) == server.url("/seg.ts").absoluteString)
            #expect(await recorder.waitForEvents(count: 1).map(\.kind) == [.failed])
        }
    }

    @Test func aBodyWithNoLengthIsCutOffAtTheCap() async throws {
        var limits = AudioSyncLimits.standard
        limits.maximumSegmentBytes = 100_000
        let server = try await LocalUpstreamServer { [playlist] request in
            request.path.hasSuffix(".m3u8")
                ? .response(body: playlist)
                : .response(body: Data(repeating: 0x47, count: 3_000_000), omitLength: true)
        }
        defer { server.stop() }

        try await withProxy(limits: limits) { proxy, recorder in
            let playback = try await proxy.playbackURL(for: server.url("/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let segment = try #require(try await proxiedSegments(in: playback).first)
            let (_, response) = try await LoopbackTestClient.get(segment, followRedirects: false)
            #expect(LoopbackTestClient.fallbackLocation(of: response) == server.url("/seg.ts").absoluteString)
            #expect(await recorder.waitForEvents(count: 1).map(\.kind) == [.failed])
        }
    }

    @Test func aServerThatStopsAnsweringIsCutOffAtTheDeadline() async throws {
        var limits = AudioSyncLimits.standard
        limits.segmentTimeoutSeconds = 0.4
        let server = try await LocalUpstreamServer { [playlist] request in
            request.path.hasSuffix(".m3u8") ? .response(body: playlist) : .stall
        }
        defer { server.stop() }

        try await withProxy(limits: limits) { proxy, recorder in
            let playback = try await proxy.playbackURL(for: server.url("/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let segment = try #require(try await proxiedSegments(in: playback).first)
            let started = Date()
            let (_, response) = try await LoopbackTestClient.get(segment, followRedirects: false)
            #expect(LoopbackTestClient.fallbackLocation(of: response) == server.url("/seg.ts").absoluteString)
            #expect(Date().timeIntervalSince(started) < 5)
            #expect(await recorder.waitForEvents(count: 1).map(\.kind) == [.failed])
        }
    }

    @Test func upstreamErrorStatusesSendThePlayerToTheOriginalSegment() async throws {
        let server = try await LocalUpstreamServer { [playlist] request in
            request.path.hasSuffix(".m3u8") ? .response(body: playlist) : .response(status: 500, body: Data("boom".utf8))
        }
        defer { server.stop() }

        try await withProxy { proxy, recorder in
            let playback = try await proxy.playbackURL(for: server.url("/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let segment = try #require(try await proxiedSegments(in: playback).first)
            let (_, response) = try await LoopbackTestClient.get(segment, followRedirects: false)
            #expect(LoopbackTestClient.fallbackLocation(of: response) == server.url("/seg.ts").absoluteString)
            #expect(await recorder.waitForEvents(count: 1).map(\.kind) == [.failed])
        }
    }

    @Test func endingAnAttemptStopsAStalledDownload() async throws {
        let server = try await LocalUpstreamServer { [playlist] request in
            request.path.hasSuffix(".m3u8") ? .response(body: playlist) : .stall
        }
        defer { server.stop() }

        try await withProxy { proxy, recorder in
            let playback = try await proxy.playbackURL(for: server.url("/index.m3u8"), offsetMilliseconds: 100, headers: [:])
            let segment = try #require(try await proxiedSegments(in: playback).first)
            let request = Task { try await LoopbackTestClient.get(segment) }
            // Wait until the proxy has asked the server for the segment, then end the attempt.
            for _ in 0..<100 where !server.requests.contains(where: { $0.path.hasSuffix(".ts") }) {
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            #expect(server.requests.contains { $0.path.hasSuffix(".ts") })
            await proxy.endAttempt(playback.attempt)

            // The waiting client is dropped instead of waiting out the 10 s deadline, and no event is reported.
            let started = Date()
            _ = try? await request.value
            #expect(Date().timeIntervalSince(started) < 5)
            #expect(await recorder.settled().isEmpty)
        }
    }
}
