import Foundation
import Testing
@testable import ToddTVCore

@Suite struct GuideRowStateTests {
    typealias T = ScheduleTest

    private let withGuide = Channel(
        name: "With", group: "Live", streamURL: URL(string: "https://stream.invalid/1.m3u8")!,
        guide: .xmlTV(channelID: "with", sourceURLs: [URL(string: "https://guide.invalid/g.xml")!]))
    private let withoutGuide = Channel(name: "Without", group: "Live", streamURL: URL(string: "https://stream.invalid/2.m3u8")!)
    private let shows = [T.listing("A", "21:00", "21:30")]

    @Test func aChannelWithAGuideIsLoadingUntilItsListingsArrive() {
        #expect(GuideRowState(channel: withGuide, loaded: nil) == .loading)
        #expect(GuideRowState(channel: withGuide, loaded: nil).listings.isEmpty)
    }

    @Test func listingsShowAsListings() {
        #expect(GuideRowState(channel: withGuide, loaded: shows) == .listings(shows))
        #expect(GuideRowState(channel: withGuide, loaded: shows).listings == shows)
    }

    @Test func aLoadThatCameBackEmptyIsNoGuide() {
        #expect(GuideRowState(channel: withGuide, loaded: []) == .noGuide)
        #expect(GuideRowState(channel: withGuide, loaded: []).listings.isEmpty)
    }

    @Test func aChannelWithoutAGuideIsNoGuideWhateverTheLoadSays() {
        #expect(GuideRowState(channel: withoutGuide, loaded: nil) == .noGuide, "there is nothing to wait for")
        #expect(GuideRowState(channel: withoutGuide, loaded: []) == .noGuide)
        #expect(GuideRowState(channel: withoutGuide, loaded: shows) == .noGuide)
    }

    @Test func anXtreamChannelBehavesTheSame() {
        let endpoint = XtreamProgramGuideEndpoint(serverURL: URL(string: "https://x.invalid/")!, username: "u", password: "p")
        let xtream = Channel(
            name: "X", group: "Live", streamURL: URL(string: "https://stream.invalid/3.m3u8")!,
            guide: .xtream(endpoint: endpoint, streamID: "3", channelID: nil))
        #expect(GuideRowState(channel: xtream, loaded: nil) == .loading)
        #expect(GuideRowState(channel: xtream, loaded: []) == .noGuide)
        #expect(GuideRowState(channel: xtream, loaded: shows) == .listings(shows))
    }
}
