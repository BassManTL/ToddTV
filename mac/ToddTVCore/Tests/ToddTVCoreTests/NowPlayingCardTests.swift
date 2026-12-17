import Foundation
import Testing
@testable import ToddTVCore

@Suite struct NowPlayingCardTests {
    private let utc = TimeZone(identifier: "UTC")!
    private let english = Locale(identifier: "en_US")

    private func listing(_ title: String, _ start: Double, length: Double) -> ProgramListing {
        let begin = guideNow.addingTimeInterval(start * 60)
        return ProgramListing(title: title, start: begin, stop: begin.addingTimeInterval(length * 60))
    }

    private func make(_ listings: [ProgramListing], now: Date = guideNow) -> NowPlayingCardContent? {
        NowPlayingCardContent.make(listings: listings, now: now, timeZone: utc, locale: english)
    }

    private func plain(_ text: String?) -> String? {
        text?.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{A0}", with: " ")
    }

    @Test func nothingOnNowOrNextHidesTheGuide() {
        #expect(make([]) == nil)
        #expect(make([listing("Over", -90, length: 60)]) == nil)
    }

    @Test func nowAndNext() throws {
        let card = try #require(make([listing("Midday News", -30, length: 60), listing("Weather", 30, length: 30)]))
        #expect(card.nowTitle == "Midday News")
        #expect(card.elapsedText == "30m elapsed")
        #expect(card.progress == 0.5)
        #expect(plain(card.nextTime) == "12:30 PM")
        #expect(card.nextTitle == "Weather")
        #expect(NowPlayingCardContent.nowLabel == "Now")
        #expect(card.nowRest == " · Midday News · 30m elapsed")
        #expect(plain(card.nextHeading) == "Next · 12:30 PM")
        #expect(card.nextLine == "Weather")
    }

    @Test func aLongProgrammeShowsHoursAndMinutes() throws {
        let card = try #require(make([listing("Movie", -65, length: 130)]))
        #expect(card.elapsedText == "1h 05m elapsed")
        #expect(card.progress == 0.5)
    }

    @Test func nowOnlyHasNoNext() throws {
        let card = try #require(make([listing("Midday News", -15, length: 60)]))
        #expect(card.progress == 0.25)
        #expect(card.nextTime == nil)
        #expect(card.nextTitle == nil)
        #expect(card.nextHeading == "Next")
        #expect(card.nextLine == "No guide info")
    }

    @Test func nextOnlySaysNothingIsOnNow() throws {
        let card = try #require(make([listing("Later", 30, length: 30)]))
        #expect(card.nowTitle == nil)
        #expect(card.progress == nil)
        #expect(!card.hasNow)
        #expect(card.nowRest == "Nothing on now")
        #expect(card.nextTitle == "Later")
    }

    @Test func noGuideSaysSo() {
        let card = NowPlayingCardContent.none
        #expect(!card.hasNow)
        #expect(card.nowRest == "No guide info for this channel")
        #expect(card.nextHeading == "Next")
        #expect(card.nextLine == "No guide info")
        #expect(card.progress == nil)
    }

    @Test func aProgrammeThatJustStartedIsAtZeroAndOneAboutToEndIsNearOne() throws {
        #expect(try #require(make([listing("Starts now", 0, length: 60)])).progress == 0)
        let almost = try #require(make([listing("Ending", -59, length: 60)]))
        #expect(almost.progress.map { $0 > 0.98 && $0 < 1 } == true)
    }

    @Test func itPicksTheSameProgrammesAsTheOldHeader() throws {
        // Overlapping listings, a tie on the start, and two later ones: the card must agree with `ProgramGuideDisplay`.
        let listings = [
            listing("Early", -90, length: 120), listing("Late start", -10, length: 40),
            listing("Tie A", -10, length: 20), listing("Soon", 5, length: 10), listing("Soon too", 5, length: 30),
            listing("Far", 60, length: 30),
        ]
        let display = try #require(ProgramGuideDisplay.make(listings: listings, now: guideNow, timeZone: utc, locale: english))
        let card = try #require(make(listings))
        #expect(card.nowTitle == display.nowTitle)
        #expect(card.elapsedText == display.elapsedText)
        #expect(card.nextTitle == display.nextTitle)
        #expect(plain(display.nextText) == "Next \(plain(card.nextTime)!): \(card.nextTitle!)")
        #expect(card.nowTitle == "Late start")
        #expect(card.nextTitle == "Soon")
    }
}
