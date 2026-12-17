import Foundation
import Testing
@testable import ToddTVCore

@Suite struct AudioSyncRouteTests {
    @Test func base64URLHasNoPaddingOrUnsafeCharacters() throws {
        // 0xFB 0xFF encodes with '+' and '/' in plain base64.
        #expect(Data([0xFB, 0xFF, 0xFE]).base64URLEncodedString() == "-__-")
        let longer = Data("https://example.com/a b/ü?x=1&y=2".utf8).base64URLEncodedString()
        #expect(!longer.contains("="))
        #expect(!longer.contains("+"))
        #expect(!longer.contains("/"))
    }

    @Test func pathsRoundTrip() throws {
        for kind in [AudioSyncRoute.Kind.playlist, .segment] {
            let path = AudioSyncRoute.path(token: "tok-en_1", kind: kind, resourceID: "Ab_9-xYz")
            let parsed = try #require(AudioSyncRoute.parse(path: path))
            #expect(parsed == AudioSyncRoute.Parsed(token: "tok-en_1", kind: kind, resourceID: "Ab_9-xYz"))
        }
    }

    @Test func pathsEndInTheExtensionAVPlayerExpects() {
        #expect(AudioSyncRoute.path(token: "t", kind: .playlist, resourceID: "id").hasSuffix("/p/id.m3u8"))
        #expect(AudioSyncRoute.path(token: "t", kind: .segment, resourceID: "id").hasSuffix("/s/id.ts"))
    }

    @Test func malformedPathsAreRejected() {
        #expect(AudioSyncRoute.parse(path: "/tok/s/abc.ts") != nil)

        for path in [
            "/", "", "/tok/s", "/tok/s/abc.ts/extra", "/tok/x/abc.ts", "//s/abc.ts",
            "/tok/s/abc.m3u8",                  // wrong extension for the kind
            "/tok/p/abc.ts", "/tok/s/abc", "/tok/s/.ts", "/tok/s/!!!.ts", "/tok/s/a=b.ts", "/tok/s/a+b.ts",
            "/to k/s/abc.ts", "/tok/s/a%2Fb.ts",
            "/tok/s/\(String(repeating: "a", count: AudioSyncRoute.maximumResourceIDLength + 1)).ts",
        ] {
            #expect(AudioSyncRoute.parse(path: path) == nil, "\(path)")
        }
        let longest = String(repeating: "a", count: AudioSyncRoute.maximumResourceIDLength)
        #expect(AudioSyncRoute.parse(path: "/tok/s/\(longest).ts") != nil)
    }

    @Test func transportStreamPathCheckIgnoresQueryAndCase() throws {
        func endsInTs(_ text: String) throws -> Bool { try #require(URL(string: text)).pathEndsInTransportStream }
        #expect(try endsInTs("https://x.test/a/seg.ts"))
        #expect(try endsInTs("https://x.test/a/SEG.TS"))
        #expect(try endsInTs("https://x.test/a/seg.ts?token=1"))
        #expect(try !endsInTs("https://x.test/a/seg.tsx"))
        #expect(try !endsInTs("https://x.test/a/seg.m4s?name=a.ts"))
        #expect(try !endsInTs("https://x.test/a/seg.ts/"))
        #expect(try !endsInTs("https://x.test/"))
    }
}

@Suite struct AudioSyncPlaylistRewriterTests {
    /// Writes proxied URLs as `PROXY/<p|s>/<upstream>` and blocked ones as `BLOCKED`, so expected output is
    /// easy to read.
    private let rewriter = AudioSyncPlaylistRewriter(
        proxyURL: { upstream, kind in "PROXY/\(kind.rawValue)/\(upstream.absoluteString)" },
        blockedURL: "BLOCKED")

    private func rewrite(_ lines: [String], base: String = "https://example.com/live/master.m3u8") throws -> [String] {
        let output = try rewriter.rewrite(lines.joined(separator: "\n") + "\n", baseURL: try #require(URL(string: base)))
        #expect(output.hasSuffix("\n"))
        return HLSPlaylistText.lines(output)
    }

    @Test func masterPlaylistRoutesVariantsAndRenditionsThroughTheProxy() throws {
        let output = try rewrite([
            "#EXTM3U",
            "#EXT-X-VERSION:3",
            #"#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="English, Main",URI="audio/en.m3u8",DEFAULT=YES"#,
            #"#EXT-X-STREAM-INF:BANDWIDTH=800000,AUDIO="aud""#,
            "low/index.m3u8",
            "",
            "#EXT-X-STREAM-INF:BANDWIDTH=1600000",
            "https://cdn.example.com/hi/index.m3u8?x=1",
            #"#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=100000,URI="iframe/low.m3u8""#,
            #"#EXT-X-SESSION-KEY:METHOD=AES-128,URI="keys/session.key""#,
        ])
        #expect(output == [
            "#EXTM3U",
            "#EXT-X-VERSION:3",
            #"#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="English, Main",URI="PROXY/p/https://example.com/live/audio/en.m3u8",DEFAULT=YES"#,
            #"#EXT-X-STREAM-INF:BANDWIDTH=800000,AUDIO="aud""#,
            "PROXY/p/https://example.com/live/low/index.m3u8",
            "",
            "#EXT-X-STREAM-INF:BANDWIDTH=1600000",
            "PROXY/p/https://cdn.example.com/hi/index.m3u8?x=1",
            #"#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=100000,URI="PROXY/p/https://example.com/live/iframe/low.m3u8""#,
            #"#EXT-X-SESSION-KEY:METHOD=AES-128,URI="https://example.com/live/keys/session.key""#,
        ])
    }

    @Test func mediaPlaylistRoutesOnlyTransportStreamSegments() throws {
        let output = try rewrite([
            "#EXTM3U",
            "#EXT-X-TARGETDURATION:6",
            "#EXT-X-MEDIA-SEQUENCE:100",
            #"#EXT-X-KEY:METHOD=AES-128,URI="../keys/k1.bin",IV=0x1234"#,
            #"#EXT-X-MAP:URI="init.mp4""#,
            "#EXTINF:6.0,",
            "seg100.ts",
            "#EXTINF:6.0,",
            "SEG101.TS?token=a,b",
            "#EXTINF:6.0,",
            "http://cdn.example.com/abs/seg102.ts",
            "#EXTINF:6.0,",
            "seg103.aac",
            "#EXTINF:6.0,",
            "../other/seg104.m4s",
            "#EXT-X-ENDLIST",
        ], base: "https://example.com/live/stream/index.m3u8")
        #expect(output == [
            "#EXTM3U",
            "#EXT-X-TARGETDURATION:6",
            "#EXT-X-MEDIA-SEQUENCE:100",
            #"#EXT-X-KEY:METHOD=AES-128,URI="https://example.com/live/keys/k1.bin",IV=0x1234"#,
            #"#EXT-X-MAP:URI="https://example.com/live/stream/init.mp4""#,
            "#EXTINF:6.0,",
            "PROXY/s/https://example.com/live/stream/seg100.ts",
            "#EXTINF:6.0,",
            "PROXY/s/https://example.com/live/stream/SEG101.TS?token=a,b",
            "#EXTINF:6.0,",
            "PROXY/s/http://cdn.example.com/abs/seg102.ts",
            "#EXTINF:6.0,",
            "https://example.com/live/stream/seg103.aac",
            "#EXTINF:6.0,",
            "https://example.com/live/other/seg104.m4s",
            "#EXT-X-ENDLIST",
        ])
    }

    @Test func byteRangePlaylistsStayDirect() throws {
        let output = try rewrite([
            "#EXTM3U",
            "#EXTINF:6.0,",
            "#EXT-X-BYTERANGE:1000@0",
            "media.ts",
            "#EXTINF:6.0,",
            "#EXT-X-BYTERANGE:1000",
            "media.ts",
        ], base: "https://example.com/v/index.m3u8")
        #expect(output.filter { $0.contains("PROXY") }.isEmpty)
        #expect(output.filter { $0 == "https://example.com/v/media.ts" }.count == 2)
    }

    @Test func byteRangeAnywhereKeepsEverySegmentDirect() throws {
        let output = try rewrite([
            "#EXTM3U",
            "#EXTINF:6.0,",
            "plain.ts",
            "#EXTINF:6.0,",
            "#EXT-X-BYTERANGE:1000@0",
            "ranged.ts",
        ], base: "https://example.com/v/index.m3u8")
        #expect(output[2] == "https://example.com/v/plain.ts")
        #expect(output[5] == "https://example.com/v/ranged.ts")
    }

    @Test func absoluteReferencesAreLeftExactlyAsWritten() throws {
        let output = try rewrite([
            "#EXTM3U",
            "#EXTINF:6.0,",
            "https://cdn.example.com/a/seg.aac?x=1&y=%20z",
            #"#EXT-X-KEY:METHOD=AES-128,URI="HTTPS://Keys.Example.com/k?id=1",IV=0x01"#,
        ])
        #expect(output[2] == "https://cdn.example.com/a/seg.aac?x=1&y=%20z")
        #expect(output[3] == #"#EXT-X-KEY:METHOD=AES-128,URI="HTTPS://Keys.Example.com/k?id=1",IV=0x01"#)
    }

    @Test func protocolRelativeAndRootRelativeReferencesResolve() throws {
        let output = try rewrite([
            "#EXTM3U",
            "#EXTINF:6.0,",
            "//cdn.example.org/p/seg.ts",
            "#EXTINF:6.0,",
            "/root/seg.ts",
            "#EXTINF:6.0,",
            "?part=2",
        ], base: "https://example.com/live/stream/index.m3u8?session=1")
        #expect(output[2] == "PROXY/s/https://cdn.example.org/p/seg.ts")
        #expect(output[4] == "PROXY/s/https://example.com/root/seg.ts")
        #expect(output[6] == "https://example.com/live/stream/index.m3u8?part=2")
    }

    /// A remote playlist must never hand the player a local file (or any other scheme): each such reference
    /// becomes the blocked URL, and everything around it stays as it was.
    @Test func referencesThatAreNotHttpAreBlockedAndTheRestKeepsItsShape() throws {
        let output = try rewrite([
            "#EXTM3U",
            "#EXT-X-MEDIA-SEQUENCE:7",
            #"#EXT-X-KEY:METHOD=AES-128,URI="file:///Users/me/key.bin",IV=0x01"#,
            #"#EXT-X-MAP:URI="data:video/mp4;base64,AAAA""#,
            "#EXTINF:6.0,",
            "file:///etc/passwd.ts",
            "#EXTINF:6.0,",
            "seg8.ts",
            "#EXTINF:6.0,",
            "FILE:/private/tmp/x.aac",
            "#EXTINF:6.0,",
            "ftp://example.com/seg10.ts",
            "#EXTINF:6.0,",
            "http:///no-host.ts",
            "#EXTINF:6.0,",
            "seg12.ts",
        ], base: "https://example.com/live/index.m3u8")
        #expect(output == [
            "#EXTM3U",
            "#EXT-X-MEDIA-SEQUENCE:7",
            #"#EXT-X-KEY:METHOD=AES-128,URI="BLOCKED",IV=0x01"#,
            #"#EXT-X-MAP:URI="BLOCKED""#,
            "#EXTINF:6.0,",
            "BLOCKED",
            "#EXTINF:6.0,",
            "PROXY/s/https://example.com/live/seg8.ts",
            "#EXTINF:6.0,",
            "BLOCKED",
            "#EXTINF:6.0,",
            "BLOCKED",
            "#EXTINF:6.0,",
            "BLOCKED",
            "#EXTINF:6.0,",
            "PROXY/s/https://example.com/live/seg12.ts",
        ])
    }

    @Test func nonHttpVariantsRenditionsAndKeysAreBlocked() throws {
        let output = try rewrite([
            "#EXTM3U",
            #"#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="x",URI="ftp://example.com/audio.m3u8""#,
            #"#EXT-X-SESSION-KEY:METHOD=SAMPLE-AES,URI="skd://license/abc",KEYFORMAT="com.apple.streamingkeydelivery""#,
            #"#EXT-X-SESSION-DATA:DATA-ID="com.x",URI="file:///etc/hosts""#,
            #"#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=1,URI="javascript:alert(1)""#,
            "#EXT-X-STREAM-INF:BANDWIDTH=1",
            "file:///etc/hosts",
            "#EXT-X-STREAM-INF:BANDWIDTH=2",
            "ok/index.m3u8",
        ])
        #expect(output == [
            "#EXTM3U",
            #"#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="x",URI="BLOCKED""#,
            #"#EXT-X-SESSION-KEY:METHOD=SAMPLE-AES,URI="BLOCKED",KEYFORMAT="com.apple.streamingkeydelivery""#,
            #"#EXT-X-SESSION-DATA:DATA-ID="com.x",URI="BLOCKED""#,
            #"#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=1,URI="BLOCKED""#,
            "#EXT-X-STREAM-INF:BANDWIDTH=1",
            "BLOCKED",
            "#EXT-X-STREAM-INF:BANDWIDTH=2",
            "PROXY/p/https://example.com/live/ok/index.m3u8",
        ])
    }

    @Test func interstitialAssetsAreReferencesToo() throws {
        let output = try rewrite([
            "#EXTM3U",
            #"#EXT-X-DATERANGE:ID="ad1",CLASS="com.apple.hls.interstitial",X-ASSET-URI="ads/1.m3u8",START-DATE="2025-01-15T12:00:00Z""#,
            #"#EXT-X-DATERANGE:ID="ad2",CLASS="com.apple.hls.interstitial",X-ASSET-LIST="file:///tmp/list.json""#,
        ])
        #expect(output[1] == #"#EXT-X-DATERANGE:ID="ad1",CLASS="com.apple.hls.interstitial",X-ASSET-URI="https://example.com/live/ads/1.m3u8",START-DATE="2025-01-15T12:00:00Z""#)
        #expect(output[2] == #"#EXT-X-DATERANGE:ID="ad2",CLASS="com.apple.hls.interstitial",X-ASSET-LIST="BLOCKED""#)
    }

    // MARK: Limits

    private func limited(lines: Int = .max, bytes: Int = .max) -> AudioSyncPlaylistRewriter {
        AudioSyncPlaylistRewriter(
            proxyURL: { upstream, kind in "PROXY/\(kind.rawValue)/\(upstream.absoluteString)" },
            blockedURL: "BLOCKED", maximumLines: lines, maximumBytes: bytes)
    }

    private let base = URL(string: "https://example.com/live/index.m3u8")!

    @Test func thePlaylistMayHaveUpToTheLineLimit() throws {
        let text = "#EXTM3U\n" + String(repeating: "#EXTINF:6,\nseg.ts\n", count: 4)   // 9 lines
        #expect(try limited(lines: 9).rewrite(text, baseURL: base).hasPrefix("#EXTM3U\n"))
        #expect(throws: AudioSyncDownloadError.tooLarge(resource: .playlist)) {
            try limited(lines: 8).rewrite(text, baseURL: base)
        }
        // Empty lines count: they are what makes a small playlist cost the most to split.
        #expect(throws: AudioSyncDownloadError.tooLarge(resource: .playlist)) {
            try limited(lines: 100).rewrite("#EXTM3U" + String(repeating: "\n", count: 101), baseURL: base)
        }
        #expect(throws: AudioSyncDownloadError.tooLarge(resource: .playlist)) {
            try limited(lines: 100).rewrite("#EXTM3U" + String(repeating: "\r", count: 101), baseURL: base)
        }
    }

    @Test func theRewrittenTextMayTakeUpToTheByteLimit() throws {
        let text = "#EXTM3U\n#EXTINF:6,\nseg.ts\n#EXT-X-KEY:METHOD=AES-128,URI=\"k.bin\",IV=0x01\n"
        let full = try limited().rewrite(text, baseURL: base)
        #expect(full.contains("PROXY/s/https://example.com/live/seg.ts"))
        #expect(try limited(bytes: full.utf8.count).rewrite(text, baseURL: base) == full)
        #expect(throws: AudioSyncDownloadError.tooLarge(resource: .playlist)) {
            try limited(bytes: full.utf8.count - 1).rewrite(text, baseURL: base)
        }
    }

    /// Two-byte lines become long absolute URLs: the input is small, the output is not.
    @Test func referencesThatGrowPastTheLimitStopTheRewrite() throws {
        let longBase = URL(string: "https://example.com/" + String(repeating: "deep/", count: 400) + "index.m3u8")!
        let text = "#EXTM3U\n" + String(repeating: "#EXTINF:6,\nx\n", count: 2000)    // about 24 KB
        #expect(throws: AudioSyncDownloadError.tooLarge(resource: .playlist)) {
            try limited(bytes: 1024 * 1024).rewrite(text, baseURL: longBase)
        }
        #expect(try limited().rewrite(text, baseURL: longBase).utf8.count > 3 * 1024 * 1024)
    }

    /// A tag line packed with URI attributes is written in one pass and stops at the limit too.
    @Test func aLineOfManyReferencesStopsAtTheLimit() throws {
        let attributes = Array(repeating: #"URI="k""#, count: 200_000).joined(separator: ",")
        let text = "#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,\(attributes)\n"
        #expect(throws: AudioSyncDownloadError.tooLarge(resource: .playlist)) {
            try limited(bytes: 64 * 1024).rewrite(text, baseURL: base)
        }
        let small = "#EXTM3U\n#EXT-X-KEY:METHOD=AES-128," + Array(repeating: #"URI="k""#, count: 3).joined(separator: ",") + "\n"
        #expect(try limited().rewrite(small, baseURL: base) == """
        #EXTM3U
        #EXT-X-KEY:METHOD=AES-128,URI="https://example.com/live/k",URI="https://example.com/live/k",URI="https://example.com/live/k"

        """)
    }

    @Test func standardLimitsLeaveRoomForADayOfSegments() {
        #expect(AudioSyncLimits.standard.maximumPlaylistLines == 250_000)
        #expect(AudioSyncLimits.standard.maximumRewrittenPlaylistBytes == 32 * 1024 * 1024)
        #expect(AudioSyncLimits.standard.maximumPlaylistBytes == 16 * 1024 * 1024)
    }

    @Test func otherUriAttributesBecomeAbsoluteAndNothingElseChanges() throws {
        let output = try rewrite([
            "#EXTM3U",
            #"#EXT-X-CONTENT-STEERING:SERVER-URI="steer.json",PATHWAY-ID="a""#,
            #"#EXT-X-DATERANGE:ID="x",X-COM-EXAMPLE-NOTE="asset.json",CLASS="c""#,
            #"#EXT-X-PART:DURATION=0.3,URI="part1.m4s""#,
            #"#EXT-X-PRELOAD-HINT:TYPE=PART,URI="part2.m4s""#,
            #"#EXT-X-RENDITION-REPORT:URI="../audio/live.m3u8",LAST-MSN=9"#,
            "# A comment with URI=\"not-a-tag.ts\" in it",
        ], base: "https://example.com/live/video/index.m3u8")
        #expect(output == [
            "#EXTM3U",
            #"#EXT-X-CONTENT-STEERING:SERVER-URI="https://example.com/live/video/steer.json",PATHWAY-ID="a""#,
            #"#EXT-X-DATERANGE:ID="x",X-COM-EXAMPLE-NOTE="asset.json",CLASS="c""#,
            #"#EXT-X-PART:DURATION=0.3,URI="https://example.com/live/video/part1.m4s""#,
            #"#EXT-X-PRELOAD-HINT:TYPE=PART,URI="https://example.com/live/video/part2.m4s""#,
            #"#EXT-X-RENDITION-REPORT:URI="https://example.com/live/audio/live.m3u8",LAST-MSN=9"#,
            "# A comment with URI=\"not-a-tag.ts\" in it",
        ])
    }

    @Test func mediaSequenceIsNotConfusedWithMedia() throws {
        let output = try rewrite(["#EXTM3U", "#EXT-X-MEDIA-SEQUENCE:7", #"#EXT-X-MEDIA-SEQUENCE:8,URI="x""#])
        #expect(output[1] == "#EXT-X-MEDIA-SEQUENCE:7")
    }

    @Test func windowsLineEndingsAreAccepted() throws {
        let text = "#EXTM3U\r\n#EXTINF:6.0,\r\nseg.ts\r\n"
        let output = try rewriter.rewrite(text, baseURL: try #require(URL(string: "https://example.com/a/index.m3u8")))
        #expect(output == "#EXTM3U\n#EXTINF:6.0,\nPROXY/s/https://example.com/a/seg.ts\n")
    }

    @Test func surroundingWhitespaceOnAReferenceIsDropped() throws {
        let output = try rewrite(["#EXTM3U", "#EXTINF:6.0,", "  seg.ts  "], base: "https://example.com/a/index.m3u8")
        #expect(output[2] == "PROXY/s/https://example.com/a/seg.ts")
    }
}

@Suite struct HLSPlaylistTextTests {
    @Test func decodeNeedsAnExtM3uHeader() {
        #expect(HLSPlaylistText.decode(Data("#EXTM3U\nseg.ts\n".utf8)) != nil)
        #expect(HLSPlaylistText.decode(Data("\n\n#EXTM3U\nseg.ts\n".utf8)) != nil)
        #expect(HLSPlaylistText.decode(Data("<html>not a playlist</html>".utf8)) == nil)
        #expect(HLSPlaylistText.decode(Data()) == nil)
        #expect(HLSPlaylistText.decode(Data("seg.ts\n#EXTM3U\n".utf8)) == nil)
    }

    @Test func decodeDropsAByteOrderMarkAndFallsBackToLatin1() throws {
        let bom = Data([0xEF, 0xBB, 0xBF]) + Data("#EXTM3U\nseg.ts\n".utf8)
        #expect(HLSPlaylistText.decode(bom)?.hasPrefix("#EXTM3U") == true)

        let latin1 = Data("#EXTM3U\n#EXTINF:1,caf".utf8) + Data([0xE9]) + Data("\nseg.ts\n".utf8)
        let decoded = try #require(HLSPlaylistText.decode(latin1))
        #expect(decoded.contains("café"))
    }

    @Test func attributesHandleQuotesCommasAndSpaces() throws {
        let line = #"#EXT-X-MEDIA:TYPE=AUDIO, NAME="a, b=c",URI="x/y.m3u8",DEFAULT=YES"#
        let attributes = HLSPlaylistText.attributes(of: line)
        #expect(attributes.map(\.name) == ["TYPE", "NAME", "URI", "DEFAULT"])
        #expect(attributes.map(\.value) == ["AUDIO", "a, b=c", "x/y.m3u8", "YES"])
        #expect(attributes.map(\.isQuoted) == [false, true, true, false])
        let uri = try #require(attributes.first { $0.name == "URI" })
        #expect(line[uri.valueRange] == "x/y.m3u8")
    }

    @Test func attributesOfALineWithoutAColonAreEmpty() {
        #expect(HLSPlaylistText.attributes(of: "#EXT-X-ENDLIST").isEmpty)
    }

    @Test func lineSplittingHandlesEveryLineEnding() {
        #expect(HLSPlaylistText.lines("a\r\nb\nc\rd\n") == ["a", "b", "c", "d"])
        #expect(HLSPlaylistText.lines("a\n\nb") == ["a", "", "b"])
        #expect(HLSPlaylistText.lines("").isEmpty)
    }

    @Test func firstVariantIsTheLineAfterTheFirstStreamInf() {
        let lines = HLSPlaylistText.lines("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\n\nfirst.m3u8\n#EXT-X-STREAM-INF:BANDWIDTH=2\nsecond.m3u8\n")
        #expect(HLSPlaylistText.isMaster(lines))
        #expect(HLSPlaylistText.firstVariantReference(lines) == "first.m3u8")
        #expect(HLSPlaylistText.firstVariantReference(HLSPlaylistText.lines("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\n")) == nil)
        #expect(!HLSPlaylistText.isMaster(HLSPlaylistText.lines("#EXTM3U\n#EXTINF:1,\nseg.ts\n")))
    }
}
