import Foundation
import Testing
@testable import ToddTVCore

/// The window is 21:00 to 00:00 on 2025-01-15 in Halifax, and now is 21:47 unless a test says otherwise.
@Suite struct GuideRowContentTests {
    typealias T = ScheduleTest

    private let now = T.at("21:47")
    private var window: GuideScheduleWindow { GuideScheduleWindow(now: now, timeZone: T.halifax) }

    private func content(_ state: GuideRowState, window override: GuideScheduleWindow? = nil) -> GuideRowContent {
        GuideRowContent(state: state, window: override ?? window, now: now)
    }

    // MARK: What a row shows

    @Test func aRowStillLoadingShowsThePlaceholder() {
        #expect(content(.loading) == .loading)
    }

    @Test func aRowWithNoGuideShowsTheDashedMessage() {
        #expect(content(.noGuide) == .noGuide)
    }

    @Test func listingsInTheWindowBecomeBlocks() {
        let listings = [T.listing("News", "21:00", "22:00"), T.listing("Film", "22:00", "23:30")]
        let row = content(.listings(listings))
        #expect(row == .blocks(GuideRowLayout(listings: listings, window: window, now: now).blocks))
        #expect(row.blocks.map(\.listing.title) == ["News", "Film"])
    }

    @Test func listingsOutsideTheWindowShowNoListingsForThisTime() {
        // Xtream gives the show on now and the next few; a window two pages on holds none of them.
        let listings = [T.listing("News", "21:00", "22:00"), T.listing("Film", "22:00", "23:30")]
        let later = window.later().later()
        #expect(content(.listings(listings), window: later) == .noListings)
        #expect(content(.listings(listings), window: later).blocks.isEmpty)
    }

    @Test func listingsEndingWhereTheWindowStartsAreNotInIt() {
        let listings = [T.listing("Earlier", "20:00", "21:00")]
        #expect(content(.listings(listings)) == .noListings)
    }

    @Test func theStateOfARowComesFromItsChannelAndItsLoadedListings() {
        let url = URL(string: "http://example.test/stream")!
        let guided = Channel(name: "A", group: "", streamURL: url, guide: .xmlTV(channelID: "a", sourceURLs: [url]))
        let plain = Channel(name: "B", group: "", streamURL: url)
        let listing = T.listing("News", "21:00", "22:00")
        #expect(content(GuideRowState(channel: guided, loaded: nil)) == .loading)
        #expect(content(GuideRowState(channel: guided, loaded: [])) == .noGuide)
        #expect(content(GuideRowState(channel: plain, loaded: nil)) == .noGuide)
        #expect(content(GuideRowState(channel: guided, loaded: [listing])).blocks.count == 1)
    }

    // MARK: Dressing a block

    @Test func aWindowHoldingNowKeepsTheLayoutsStates() throws {
        let listings = [
            T.listing("Past", "21:00", "21:30"), T.listing("Now", "21:30", "22:30"), T.listing("Next", "22:30", "23:00"),
        ]
        let blocks = content(.listings(listings)).blocks
        #expect(blocks.map { $0.displayState(now: now, windowHoldsNow: true) } == [.past, .onNow, .upcoming])
    }

    @Test func aShowCutOffInAnEarlierWindowIsPastWhenItEndedBeforeNow() throws {
        // The window before this one is 18:00 to 21:00; a show from 20:00 to 21:15 is cut off at 21:00 but
        // ended before now (21:47). The layout calls it on now, because the cut edge "runs on".
        let earlier = window.earlier()
        let show = T.listing("Cut", "20:00", "21:15")
        let block = try #require(GuideRowLayout(listings: [show], window: earlier, now: now).blocks.first)
        #expect(block.isEndClipped)
        #expect(block.state == .onNow)
        #expect(block.displayState(now: now, windowHoldsNow: false) == .past)
    }

    @Test func aShowCutOffInALaterWindowKeepsItsOwnState() throws {
        let later = window.later()   // 00:00 to 03:00
        let running = T.listing("Overnight", "22:00", "2025-01-16 01:00")
        let upcoming = T.listing("Late", "2025-01-16 00:30", "2025-01-16 04:00")
        let blocks = GuideRowLayout(listings: [running, upcoming], window: later, now: now).blocks
        let states = blocks.map { $0.displayState(now: now, windowHoldsNow: false) }
        // "Overnight" is not on now at 21:47, so it is upcoming; it starts at 22:00.
        #expect(states == [.upcoming, .upcoming])
    }

    @Test func aLongShowRunningThroughNowIsOnNowInAnyWindow() throws {
        let later = window.later()
        let movie = T.listing("Marathon", "21:00", "2025-01-16 02:00")
        let block = try #require(GuideRowLayout(listings: [movie], window: later, now: now).blocks.first)
        #expect(block.displayState(now: now, windowHoldsNow: false) == .onNow)
    }

    // MARK: The show to select

    @Test func openingSelectsTheShowOnNow() {
        let listings = [T.listing("Past", "21:00", "21:30"), T.listing("Now", "21:30", "22:30"), T.listing("Next", "22:30", "23:00")]
        #expect(GuideDefaultSelection.listing(in: listings, window: window, now: now)?.title == "Now")
    }

    @Test func openingSelectsTheFirstShowWhenNothingIsOnNow() {
        let listings = [T.listing("Early", "21:00", "21:30"), T.listing("Later", "22:30", "23:00")]
        #expect(GuideDefaultSelection.listing(in: listings, window: window, now: now)?.title == "Early")
    }

    @Test func aWindowOffNowSelectsItsFirstShow() {
        let listings = [T.listing("Midnight", "2025-01-16 00:00", "2025-01-16 01:00"), T.listing("One", "2025-01-16 01:00", "2025-01-16 02:00")]
        #expect(GuideDefaultSelection.listing(in: listings, window: window.later(), now: now)?.title == "Midnight")
    }

    @Test func aWindowWithNoShowsSelectsNothing() {
        #expect(GuideDefaultSelection.listing(in: [], window: window, now: now) == nil)
        #expect(GuideDefaultSelection.listing(in: [T.listing("Gone", "10:00", "11:00")], window: window, now: now) == nil)
    }
}
