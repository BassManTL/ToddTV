import Foundation
import Testing
@testable import ToddTVCore

@Suite struct PlaylistParserTests {
    private let base = URL(string: "https://lists.example.com/dir/playlist.m3u")!

    // MARK: - The full fixture

    @Test func parsesTheFullFixture() throws {
        let channels = try PlaylistParser.parse(SourcesFixtures.text("sources-playlist-full.m3u"), baseURL: base)
        #expect(channels.map(\.name) == [
            "News One, Live", "Sports Two", "Plain Channel", "Named Stream.m3u8", "Blank Guide",
        ])
        #expect(channels.map(\.group) == ["News;World", "Sports", "Uncategorized", "Uncategorized", "Blank guide id"])
        #expect(channels.map(\.streamURL.absoluteString) == [
            "https://stream.example.com/news/index.m3u8",
            "https://lists.example.com/relative/sports.m3u8",
            "https://stream.example.com:8443/plain.ts",
            "https://stream.example.com/lists/Named%20Stream.m3u8",
            "https://stream.example.com/blank.m3u8",
        ])
        #expect(channels[0].logo == "https://img.example.com/news.png")
        #expect(channels[1].logo == nil)
    }

    @Test func vlcHeadersApplyToTheNextChannelOnly() throws {
        let channels = try PlaylistParser.parse(SourcesFixtures.text("sources-playlist-full.m3u"), baseURL: base)
        #expect(channels[0].userAgent == "CustomAgent/1.0 (a=b)")
        #expect(channels[0].referrer == "https://referrer.example.com/")
        #expect(channels[1].userAgent == nil)
        #expect(channels[1].referrer == nil)
    }

    @Test func guideRoutesComeFromTheHeaderAndTheChannelsGuideID() throws {
        let channels = try PlaylistParser.parse(SourcesFixtures.text("sources-playlist-full.m3u"), baseURL: base)
        guard case .xmlTV(let channelID, let sources)? = channels[0].guide else {
            Issue.record("Expected an XMLTV route for the first channel")
            return
        }
        #expect(channelID == "news.one")
        // Repeats and the ftp address are dropped; `x-tvg-url` and `url-tvg` both count.
        #expect(sources.map(\.absoluteString) == [
            "https://guide.example.com/epg.xml.gz", "http://guide.example.com/other.xml", "https://guide2.example.com/e.xml",
        ])
        #expect(channels[1].guide == nil, "no tvg-id")
        #expect(channels[4].guide == nil, "a blank tvg-id is no id")
    }

    // MARK: - Refusals

    @Test(arguments: [
        "<html><body>Sign in</body></html>",
        "<!DOCTYPE html>\n<title>x</title>",
        "<!doctype HTML>",
        "#EXTM3U\n#EXTINF:-1,A\nhttps://x.example.com/a.m3u8\n<HTML>",
    ])
    func rejectsHTMLPages(content: String) {
        #expect(throws: InvalidDataError("The response was not a playlist.")) {
            try PlaylistParser.parse(content, baseURL: nil)
        }
    }

    @Test func relativeAddressesNeedAPlaylistMarker() throws {
        let bare = "stream.m3u8\nother/stream.m3u8"
        #expect(try PlaylistParser.parse(bare, baseURL: base).isEmpty)
        #expect(try PlaylistParser.parse("#EXTM3U\nstream.m3u8", baseURL: base).map(\.streamURL.absoluteString)
            == ["https://lists.example.com/dir/stream.m3u8"])
        #expect(try PlaylistParser.parse("#extinf:-1,A\n../up.m3u8", baseURL: base).map(\.streamURL.absoluteString)
            == ["https://lists.example.com/up.m3u8"])
        #expect(try PlaylistParser.parse("#EXTM3U\n//cdn.example.com/x.m3u8", baseURL: base).map(\.streamURL.absoluteString)
            == ["https://cdn.example.com/x.m3u8"])
    }

    @Test func relativeAddressesNeedABase() throws {
        #expect(try PlaylistParser.parse("#EXTM3U\nstream.m3u8", baseURL: nil).isEmpty)
        #expect(try PlaylistParser.parse("#EXTM3U\nhttps://x.example.com/a.m3u8", baseURL: nil).count == 1)
    }

    @Test func aFileBaseNeverYieldsAChannelFromARelativeAddress() throws {
        let fileBase = URL(fileURLWithPath: "/tmp/list.m3u")
        #expect(try PlaylistParser.parse("#EXTM3U\nstream.m3u8", baseURL: fileBase).isEmpty)
    }

    @Test func onlyHTTPAndHTTPSAreChannels() throws {
        let content = """
        #EXTM3U
        #EXTINF:-1,Rtmp
        rtmp://x.example.com/live
        #EXTINF:-1,File
        file:///etc/hosts
        #EXTINF:-1,Ftp
        ftp://x.example.com/a
        #EXTINF:-1,Colon
        channel:1/stream.m3u8
        #EXTINF:-1,No host
        http://
        #EXTINF:-1,Bad port
        http://x.example.com:99999/a
        #EXTINF:-1,Upper
        HTTP://X.EXAMPLE.COM/a.m3u8
        #EXTINF:-1,Secure
        https://x.example.com/b.m3u8
        """
        let channels = try PlaylistParser.parse(content, baseURL: base)
        #expect(channels.map(\.name) == ["Upper", "Secure"])
    }

    @Test func aRejectedAddressStillClearsTheEntryState() throws {
        let content = """
        #EXTM3U
        #EXTINF:-1 tvg-logo="logo.png" group-title="Gone",Gone
        #EXTVLCOPT:http-user-agent=Agent
        rtmp://x.example.com/live
        https://x.example.com/next.m3u8
        """
        let channel = try #require(try PlaylistParser.parse(content, baseURL: nil).first)
        #expect(channel.name == "next.m3u8")
        #expect(channel.group == "Uncategorized")
        #expect(channel.logo == nil)
        #expect(channel.userAgent == nil)
    }

    // MARK: - Titles, groups and attributes

    @Test func aQuotedCommaDoesNotEndTheAttributes() throws {
        let content = #"""
        #EXTM3U
        #EXTINF:-1 tvg-name="A, B" group-title="G, H",The Title
        https://x.example.com/a.m3u8
        """#
        let channel = try #require(try PlaylistParser.parse(content, baseURL: nil).first)
        #expect(channel.name == "The Title")
        #expect(channel.group == "G, H")
    }

    @Test func theTitleKeepsLaterCommasAndIsTrimmed() throws {
        let channel = try #require(try PlaylistParser.parse(
            "#EXTM3U\n#EXTINF:-1 group-title=\"G\",  One, Two,  \nhttps://x.example.com/a", baseURL: nil).first)
        #expect(channel.name == "One, Two,")
    }

    @Test func aTitleWithoutACommaBecomesTheFileName() throws {
        let content = """
        #EXTM3U
        #EXTINF:-1 group-title="G"
        https://x.example.com/live/My%20Channel.m3u8?token=1
        https://x.example.com/
        https://x.example.com
        https://x.example.com/live/
        https://x.example.com/a//
        """
        let names = try PlaylistParser.parse(content, baseURL: nil).map(\.name)
        #expect(names == ["My Channel.m3u8", "x.example.com", "x.example.com", "live", "x.example.com"])
    }

    @Test func anEmptyTitleIsKeptEmpty() throws {
        let channel = try #require(try PlaylistParser.parse("#EXTM3U\n#EXTINF:-1,\nhttps://x.example.com/a.m3u8", baseURL: nil).first)
        #expect(channel.name == "")
    }

    @Test func attributeKeysIgnoreCaseAndAcceptBothQuotesAndSpaces() throws {
        let content = """
        #EXTM3U
        #EXTINF:-1 GROUP-TITLE='Single Quoted' TVG-LOGO = "spaced.png",A
        https://x.example.com/a.m3u8
        """
        let channel = try #require(try PlaylistParser.parse(content, baseURL: nil).first)
        #expect(channel.group == "Single Quoted")
        #expect(channel.logo == "spaced.png")
    }

    @Test func theFirstMatchingAttributeWins() throws {
        let content = #"#EXTINF:-1 group-title="First" group-title="Second",A"# + "\nhttps://x.example.com/a.m3u8"
        #expect(try PlaylistParser.parse(content, baseURL: nil).first?.group == "First")
    }

    @Test func anEmptyAttributeValueIsKeptNotDefaulted() throws {
        let content = #"#EXTINF:-1 group-title="" tvg-logo="",A"# + "\nhttps://x.example.com/a.m3u8"
        let channel = try #require(try PlaylistParser.parse(content, baseURL: nil).first)
        #expect(channel.group == "")
        #expect(channel.logo == "")
    }

    @Test func quotesPairFromTheLeftAndAnUnclosedOneMatchesNothing() throws {
        let content = #"#EXTINF:-1 group-title="Open tvg-logo="x.png",A"# + "\nhttps://x.example.com/a.m3u8"
        // The regex pairs the first quote with the second, so `Open tvg-logo=` is the value.
        let channel = try #require(try PlaylistParser.parse(content, baseURL: nil).first)
        #expect(channel.group == "Open tvg-logo=")
        #expect(PlaylistParser.attributes(in: #"group-title="never closed"# ).isEmpty)
    }

    @Test func attributeScanningMatchesTheRegex() {
        let found = PlaylistParser.attributes(in: #"x a-b_1="v 1" bad = 'q' junk= noquote c='' =x d:"e""#)
        #expect(found.map(\.key) == ["a-b_1", "bad", "c"])
        #expect(found.map(\.value) == ["v 1", "q", ""])
    }

    // MARK: - VLC options

    @Test func vlcOptionPrefixesIgnoreCaseAndValuesAreTrimmed() throws {
        let content = """
        #EXTM3U
        #extvlcopt:HTTP-USER-AGENT=  Agent X
        #EXTVLCOPT:http-referrer=  https://ref.example.com/page
        #EXTVLCOPT:http-origin=ignored
        https://x.example.com/a.m3u8
        """
        let channel = try #require(try PlaylistParser.parse(content, baseURL: nil).first)
        #expect(channel.userAgent == "Agent X")
        #expect(channel.referrer == "https://ref.example.com/page")
    }

    @Test func anEmptyHeaderValueStaysEmpty() throws {
        let content = "#EXTM3U\n#EXTVLCOPT:http-user-agent=\nhttps://x.example.com/a.m3u8"
        #expect(try PlaylistParser.parse(content, baseURL: nil).first?.userAgent == "")
    }

    @Test func aHeaderValueWithALineBreakIsDropped() {
        #expect(PlaylistParser.header("#EXTVLCOPT:http-user-agent=Agent") == "Agent")
        #expect(PlaylistParser.header("#EXTVLCOPT:http-user-agent=Agent\nInjected: yes") == nil)
        #expect(PlaylistParser.header("#EXTVLCOPT:http-user-agent=Agent\rInjected: yes") == nil)
        #expect(PlaylistParser.header("#EXTVLCOPT:http-referrer=a=b=c") == "a=b=c")
    }

    // MARK: - Guide declarations

    @Test func guideAddressesNeedAnAbsoluteHTTPAddressAndAreListedOnce() throws {
        let content = """
        #EXTM3U url-tvg="HTTP://Guide.Example.com/a.xml,http://guide.example.com:80/a.xml#frag,/relative.xml,,notaurl" x-tvg-url="https://guide.example.com/b.xml"
        #EXTINF:-1 tvg-id="id",A
        https://x.example.com/a.m3u8
        """
        guard case .xmlTV(_, let sources)? = try PlaylistParser.parse(content, baseURL: nil).first?.guide else {
            Issue.record("Expected an XMLTV route")
            return
        }
        #expect(sources.count == 2)
        #expect(sources.last?.absoluteString == "https://guide.example.com/b.xml")
    }

    @Test func aGuideIDWithoutDeclaredSourcesHasNoRoute() throws {
        let content = "#EXTM3U\n#EXTINF:-1 tvg-id=\"id\",A\nhttps://x.example.com/a.m3u8"
        #expect(try PlaylistParser.parse(content, baseURL: nil).first?.guide == nil)
    }

    @Test func theGuideIDIsTrimmed() throws {
        let content = "#EXTM3U x-tvg-url=\"https://g.example.com/a.xml\"\n#EXTINF:-1 tvg-id=\" id.one \",A\nhttps://x.example.com/a.m3u8"
        guard case .xmlTV(let channelID, _)? = try PlaylistParser.parse(content, baseURL: nil).first?.guide else {
            Issue.record("Expected an XMLTV route")
            return
        }
        #expect(channelID == "id.one")
    }

    @Test func onlyTheHeaderLineDeclaresGuides() throws {
        let content = """
        #EXTM3U
        #EXTINF:-1 tvg-id="id" x-tvg-url="https://g.example.com/a.xml",A
        https://x.example.com/a.m3u8
        """
        #expect(try PlaylistParser.parse(content, baseURL: nil).first?.guide == nil)
    }

    // MARK: - HLS detection

    @Test func recognizesHLSManifests() throws {
        #expect(PlaylistParser.isHLSManifest(try SourcesFixtures.text("sources-hls-media.m3u8")))
        #expect(PlaylistParser.isHLSManifest(try SourcesFixtures.text("sources-hls-master.m3u8")))
        #expect(PlaylistParser.isHLSManifest("#ext-x-targetduration:6"))
        #expect(!PlaylistParser.isHLSManifest(try SourcesFixtures.text("sources-playlist-full.m3u")))
    }

    // MARK: - Line handling

    @Test func windowsLineEndingsAndBlankLinesAreFine() throws {
        let content = "#EXTM3U\r\n\r\n#EXTINF:-1,A\r\n  https://x.example.com/a.m3u8  \r\n\r\n#EXTINF:-1,B\r\nhttps://x.example.com/b.m3u8\r\n"
        #expect(try PlaylistParser.parse(content, baseURL: nil).map(\.name) == ["A", "B"])
    }

    @Test func aLoneCarriageReturnIsRemovedNotTreatedAsALineBreak() throws {
        // Same as the Windows code, which strips every CR and then splits on LF.
        let content = "#EXTM3U\r#EXTINF:-1,A\rhttps://x.example.com/a.m3u8"
        #expect(try PlaylistParser.parse(content, baseURL: nil).isEmpty)
    }

    @Test func otherCommentLinesAreSkipped() throws {
        let content = "#EXTM3U\n#EXTGRP:News\n#PLAYLIST:x\n#EXTINF:-1,A\n# note\nhttps://x.example.com/a.m3u8"
        #expect(try PlaylistParser.parse(content, baseURL: nil).map(\.name) == ["A"])
    }

    @Test func addressesWithSpacesAreEscapedLikeUri() throws {
        let channel = try #require(try PlaylistParser.parse("#EXTM3U\nhttps://x.example.com/a b.m3u8", baseURL: nil).first)
        #expect(channel.streamURL.absoluteString == "https://x.example.com/a%20b.m3u8")
        #expect(channel.name == "a b.m3u8")
    }

    @Test func aLargeCatalogParsesQuickly() throws {
        var content = "#EXTM3U x-tvg-url=\"https://g.example.com/a.xml\"\n"
        for number in 0..<20_000 {
            content += "#EXTINF:-1 tvg-id=\"c\(number)\" tvg-logo=\"https://img.example.com/\(number).png\" group-title=\"Group \(number % 50)\",Channel \(number)\nhttps://stream.example.com/\(number)/index.m3u8\n"
        }
        let started = ContinuousClock.now
        let channels = try PlaylistParser.parse(content, baseURL: base)
        #expect(channels.count == 20_000)
        #expect(channels[19_999].name == "Channel 19999")
        #expect(ContinuousClock.now - started < .seconds(20))
    }
}
