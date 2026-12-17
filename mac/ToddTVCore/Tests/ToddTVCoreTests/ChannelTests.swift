import Foundation
import Testing
@testable import ToddTVCore

@Suite struct ChannelTests {
    @Test func descriptionNeverShowsTheStreamURL() {
        let channel = Channel(
            name: "News", group: "Live",
            streamURL: URL(string: "https://example.com/live/user/secret/1.m3u8")!)
        #expect(channel.description == "News")
        #expect(!String(describing: channel).contains("secret"))
        #expect(!String(reflecting: channel).contains("secret"))
    }

    @Test func equalityUsesIdentityOnly() {
        let url = URL(string: "https://example.com/a.m3u8")!
        let a = Channel(name: "A", group: "G", streamURL: url)
        let b = Channel(name: "A", group: "G", streamURL: url)
        var renamed = a
        renamed.name = "Renamed"
        #expect(a != b)
        #expect(a == renamed)
    }

    @Test func xtreamGuideEndpointEscapesCredentialsAndHidesThem() {
        let endpoint = XtreamProgramGuideEndpoint(
            serverURL: URL(string: "https://provider.example.com:8443/base/")!,
            username: "user name", password: "p&ss/word")
        let url = endpoint.requestURL(streamID: "42")
        #expect(url.absoluteString ==
            "https://provider.example.com:8443/base/player_api.php?username=user%20name&password=p%26ss%2Fword&action=get_short_epg&stream_id=42&limit=6")
        #expect(endpoint.description == "Xtream short guide endpoint")
    }
}
