import Foundation
import Testing
@testable import ToddTVCore

@Suite struct AudioSyncProbeTests {
    private let mediaTs = """
    #EXTM3U
    #EXT-X-TARGETDURATION:6
    #EXT-X-MEDIA-SEQUENCE:1
    #EXTINF:6.0,
    seg1.ts
    #EXTINF:6.0,
    seg2.ts
    """

    /// Serves `files` (path -> body) under a fresh stub host and returns the host.
    private func serve(_ files: [String: String], status: Int = 200) -> String {
        let host = StubURLProtocol.uniqueHost()
        StubURLProtocol.register(host: host) { request in
            guard let body = files[request.url!.path] else {
                return (StubURLProtocol.response(request, status: 404), Data())
            }
            return (StubURLProtocol.response(request, status: status), Data(body.utf8))
        }
        return host
    }

    private func probe(_ url: String, headers: [String: String] = [:]) async -> Bool {
        await AudioSyncProbe.isCandidate(
            playlistURL: URL(string: url)!, headers: headers, session: StubURLProtocol.makeSession())
    }

    // MARK: Media playlists

    @Test func tsMediaPlaylistIsACandidate() async {
        let host = serve(["/live/index.m3u8": mediaTs])
        #expect(await probe("https://\(host)/live/index.m3u8"))
    }

    @Test func segmentExtensionIsCheckedOnTheResolvedPathIgnoringCase() async {
        let upper = serve(["/a.m3u8": "#EXTM3U\n#EXTINF:6,\nSEG.TS\n"])
        #expect(await probe("https://\(upper)/a.m3u8"))

        let query = serve(["/a.m3u8": "#EXTM3U\n#EXTINF:6,\nseg.ts?token=abc\n"])
        #expect(await probe("https://\(query)/a.m3u8"))

        let absolute = serve(["/a.m3u8": "#EXTM3U\n#EXTINF:6,\nhttps://cdn.example.com/x/seg.ts\n"])
        #expect(await probe("https://\(absolute)/a.m3u8"))

        let notTs = serve(["/a.m3u8": "#EXTM3U\n#EXTINF:6,\nseg.tsx\n#EXTINF:6,\nseg.mp4?name=a.ts\n"])
        #expect(await !probe("https://\(notTs)/a.m3u8"))
    }

    @Test func oneTsSegmentAmongOthersIsEnough() async {
        let host = serve(["/a.m3u8": "#EXTM3U\n#EXTINF:6,\nseg.aac\n#EXTINF:6,\nseg.ts\n"])
        #expect(await probe("https://\(host)/a.m3u8"))
    }

    @Test func fragmentedMp4IsNotACandidate() async {
        let host = serve(["/a.m3u8": """
        #EXTM3U
        #EXT-X-VERSION:7
        #EXT-X-MAP:URI="init.mp4"
        #EXTINF:6.0,
        seg1.m4s
        #EXTINF:6.0,
        seg2.m4s
        """])
        #expect(await !probe("https://\(host)/a.m3u8"))
    }

    @Test func byteRangesAreNotACandidate() async {
        let host = serve(["/a.m3u8": """
        #EXTM3U
        #EXTINF:6.0,
        #EXT-X-BYTERANGE:1000@0
        media.ts
        """])
        #expect(await !probe("https://\(host)/a.m3u8"))

        // Even when only a later segment uses one.
        let late = serve(["/a.m3u8": "#EXTM3U\n#EXTINF:6,\nseg1.ts\n#EXTINF:6,\n#EXT-X-BYTERANGE:10\nseg2.ts\n"])
        #expect(await !probe("https://\(late)/a.m3u8"))
    }

    @Test func encryptionIsNotACandidateUnlessMethodIsNone() async {
        for method in ["AES-128", "SAMPLE-AES", "SAMPLE-AES-CTR"] {
            let host = serve(["/a.m3u8": "#EXTM3U\n#EXT-X-KEY:METHOD=\(method),URI=\"k.bin\"\n#EXTINF:6,\nseg.ts\n"])
            #expect(await !probe("https://\(host)/a.m3u8"), "\(method)")
        }
        let none = serve(["/a.m3u8": "#EXTM3U\n#EXT-X-KEY:METHOD=NONE\n#EXTINF:6,\nseg.ts\n"])
        #expect(await probe("https://\(none)/a.m3u8"))

        // A key that turns on later is still a key.
        let later = serve(["/a.m3u8": "#EXTM3U\n#EXTINF:6,\nseg1.ts\n#EXT-X-KEY:METHOD=AES-128,URI=\"k\"\n#EXTINF:6,\nseg2.ts\n"])
        #expect(await !probe("https://\(later)/a.m3u8"))

        // A key tag without a METHOD can't be called "none".
        let noMethod = serve(["/a.m3u8": "#EXTM3U\n#EXT-X-KEY:URI=\"k\"\n#EXTINF:6,\nseg.ts\n"])
        #expect(await !probe("https://\(noMethod)/a.m3u8"))
    }

    @Test func playlistWithoutSegmentsIsNotACandidate() async {
        let host = serve(["/a.m3u8": "#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXT-X-ENDLIST\n"])
        #expect(await !probe("https://\(host)/a.m3u8"))
    }

    @Test func byteOrderMarkAndWindowsLineEndingsAreFine() async {
        let host = StubURLProtocol.uniqueHost()
        StubURLProtocol.register(host: host) { request in
            (StubURLProtocol.ok(request), Data([0xEF, 0xBB, 0xBF]) + Data("#EXTM3U\r\n#EXTINF:6,\r\nseg.ts\r\n".utf8))
        }
        #expect(await probe("https://\(host)/a.m3u8"))
    }

    // MARK: Master playlists

    @Test func masterPlaylistLeadsToItsFirstVariant() async {
        let host = serve([
            "/live/master.m3u8": """
            #EXTM3U
            #EXT-X-STREAM-INF:BANDWIDTH=800000
            low/index.m3u8
            #EXT-X-STREAM-INF:BANDWIDTH=1600000
            high/index.m3u8
            """,
            "/live/low/index.m3u8": mediaTs,
            "/live/high/index.m3u8": "#EXTM3U\n#EXTINF:6,\nx.m4s\n",
        ])
        #expect(await probe("https://\(host)/live/master.m3u8"))
        let paths = StubURLProtocol.requests(host: host).map { $0.url!.path }
        #expect(paths == ["/live/master.m3u8", "/live/low/index.m3u8"])
    }

    @Test func onlyTheFirstVariantDecides() async {
        let host = serve([
            "/master.m3u8": "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nfmp4.m3u8\n#EXT-X-STREAM-INF:BANDWIDTH=2\nts.m3u8\n",
            "/fmp4.m3u8": "#EXTM3U\n#EXT-X-MAP:URI=\"i.mp4\"\n#EXTINF:6,\nseg.m4s\n",
            "/ts.m3u8": mediaTs,
        ])
        #expect(await !probe("https://\(host)/master.m3u8"))
    }

    @Test func absoluteVariantUrlsAreFollowed() async {
        let cdn = serve(["/v/index.m3u8": mediaTs])
        let host = serve(["/master.m3u8": "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nhttps://\(cdn)/v/index.m3u8\n"])
        #expect(await probe("https://\(host)/master.m3u8"))
    }

    @Test func masterWithoutAVariantUriIsNotACandidate() async {
        let host = serve(["/master.m3u8": "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\n"])
        #expect(await !probe("https://\(host)/master.m3u8"))
    }

    @Test func relativeVariantsResolveAgainstTheUrlAfterRedirects() async {
        let original = StubURLProtocol.uniqueHost()
        let final = StubURLProtocol.uniqueHost()
        StubURLProtocol.register(host: original) { request in
            // Pretend the server redirected: the response reports where the bytes really came from.
            let response = HTTPURLResponse(
                url: URL(string: "https://\(final)/edge/master.m3u8")!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
            return (response, Data("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nv.m3u8\n".utf8))
        }
        StubURLProtocol.register(host: final) { request in
            (StubURLProtocol.ok(request), Data("#EXTM3U\n#EXTINF:6,\nseg.ts\n".utf8))
        }
        #expect(await probe("https://\(original)/short"))
        #expect(StubURLProtocol.requests(host: final).map { $0.url!.path } == ["/edge/v.m3u8"])
    }

    // MARK: Failures

    @Test func requestFailuresAreNotCandidates() async {
        #expect(await !probe("https://\(serve([:]))/missing.m3u8"))                       // 404
        #expect(await !probe("https://\(serve(["/a.m3u8": mediaTs], status: 500))/a.m3u8"))    // 500
        #expect(await !probe("https://\(StubURLProtocol.uniqueHost())/a.m3u8"))              // unreachable
    }

    @Test func aBodyThatIsNotAPlaylistIsNotACandidate() async {
        let html = serve(["/a.m3u8": "<html><body>seg.ts</body></html>"])
        #expect(await !probe("https://\(html)/a.m3u8"))
        let empty = serve(["/a.m3u8": ""])
        #expect(await !probe("https://\(empty)/a.m3u8"))
    }

    @Test func aFailingVariantIsNotACandidate() async {
        let host = serve(["/master.m3u8": "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\ngone.m3u8\n"])
        #expect(await !probe("https://\(host)/master.m3u8"))
    }

    @Test func nonHttpUrlsAreNotCandidates() async {
        #expect(await !probe("file:///tmp/a.m3u8"))
        #expect(await !probe("ftp://example.com/a.m3u8"))
    }

    @Test func aStalledServerTimesOutAsNotACandidate() async {
        var limits = AudioSyncLimits.standard
        limits.playlistTimeoutSeconds = 0.3
        let started = Date()
        let result = await AudioSyncProbe.isCandidate(
            playlistURL: URL(string: "https://slow.test/a.m3u8")!, headers: [:],
            session: HangingURLProtocol.makeSession(), limits: limits)
        #expect(!result)
        #expect(Date().timeIntervalSince(started) < 5)
    }

    @Test func aPlaylistOverTheLineLimitIsNotACandidate() async {
        var limits = AudioSyncLimits.standard
        limits.maximumPlaylistLines = 20
        let short = "#EXTM3U\n" + String(repeating: "#EXTINF:6,\nseg.ts\n", count: 9)        // 19 lines
        let long = "#EXTM3U\n" + String(repeating: "#EXTINF:6,\nseg.ts\n", count: 10)        // 21 lines
        let host = serve(["/short.m3u8": short, "/long.m3u8": long])
        for (path, expected) in [("/short.m3u8", true), ("/long.m3u8", false)] {
            let result = await AudioSyncProbe.isCandidate(
                playlistURL: URL(string: "https://\(host)\(path)")!, headers: [:],
                session: StubURLProtocol.makeSession(), limits: limits)
            #expect(result == expected, "\(path)")
        }
    }

    @Test func timeoutsAreTenSecondsAsOnWindows() {
        #expect(AudioSyncLimits.standard.playlistTimeoutSeconds == 10)
        #expect(AudioSyncLimits.standard.segmentTimeoutSeconds == 10)
        #expect(AudioSyncLimits.standard.maximumSegmentBytes == 32 * 1024 * 1024)
    }

    // MARK: Headers

    @Test func channelHeadersAreSentOnEveryRequest() async {
        let host = serve([
            "/master.m3u8": "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nv.m3u8\n",
            "/v.m3u8": mediaTs,
        ])
        let headers = ["User-Agent": "MyPlayer/9.9", "Referer": "https://portal.example.com/"]
        #expect(await probe("https://\(host)/master.m3u8", headers: headers))
        let requests = StubURLProtocol.requests(host: host)
        #expect(requests.count == 2)
        for request in requests {
            #expect(request.value(forHTTPHeaderField: "User-Agent") == "MyPlayer/9.9")
            #expect(request.value(forHTTPHeaderField: "Referer") == "https://portal.example.com/")
        }
    }

    @Test func aMacUserAgentIsSentWhenTheChannelHasNone() async {
        let host = serve(["/a.m3u8": mediaTs])
        #expect(await probe("https://\(host)/a.m3u8"))
        #expect(StubURLProtocol.requests(host: host).first?.value(forHTTPHeaderField: "User-Agent") == "ToddTV/1.0 (Mac Playback)")

        // A user agent in any letter case counts as the channel's own.
        let other = serve(["/a.m3u8": mediaTs])
        #expect(await probe("https://\(other)/a.m3u8", headers: ["user-agent": "lower/1"]))
        #expect(StubURLProtocol.requests(host: other).first?.value(forHTTPHeaderField: "User-Agent") == "lower/1")
    }
}
