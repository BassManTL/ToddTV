import Foundation
import Testing
@testable import ToddTVCore

@Suite struct ProgramGuideDisplayTests {
    private let utc = TimeZone(identifier: "UTC")!
    private let english = Locale(identifier: "en_US")

    /// A listing that starts `start` minutes from `guideNow` (negative = already started) and runs `length` minutes.
    private func listing(_ title: String, _ start: Double, length: Double) -> ProgramListing {
        let begin = guideNow.addingTimeInterval(start * 60)
        return ProgramListing(title: title, start: begin, stop: begin.addingTimeInterval(length * 60))
    }

    private func make(
        _ listings: [ProgramListing], now: Date = guideNow, timeZone: TimeZone? = nil, locale: Locale? = nil
    ) -> ProgramGuideDisplayState? {
        ProgramGuideDisplay.make(
            listings: listings, now: now, timeZone: timeZone ?? utc, locale: locale ?? english)
    }

    /// Newer macOS puts a narrow no-break space before "PM"; compare with an ordinary one.
    private func plain(_ text: String?) -> String? {
        text?.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{A0}", with: " ")
    }

    // MARK: Visibility

    @Test func nothingToShowHidesThePanel() {
        #expect(make([]) == nil)
        #expect(make([listing("Over", -90, length: 60)]) == nil)
        // A programme that ends exactly now is over.
        #expect(make([listing("JustEnded", -60, length: 60)]) == nil)
    }

    // MARK: Now and next

    @Test func nowOnly() throws {
        let state = try #require(make([listing("Midday News", -30, length: 60)]))
        #expect(state.nowText == "Now: Midday News")
        #expect(state.nowTitle == "Midday News")
        #expect(state.elapsedText == "30m elapsed")
        #expect(state.nextText == nil)
        #expect(state.nextTitle == nil)
    }

    @Test func nextOnly() throws {
        let state = try #require(make([listing("Weather & Traffic", 30, length: 30)]))
        #expect(state.nowText == nil)
        #expect(state.nowTitle == nil)
        #expect(state.elapsedText == nil)
        #expect(plain(state.nextText) == "Next 12:30 PM: Weather & Traffic")
        #expect(state.nextTitle == "Weather & Traffic")
    }

    @Test func nowAndNext() throws {
        let state = try #require(make([
            listing("Midday News", -30, length: 60),
            listing("Weather", 30, length: 30),
        ]))
        #expect(state == ProgramGuideDisplayState(
            nowText: "Now: Midday News", nowTitle: "Midday News", elapsedText: "30m elapsed",
            nextText: state.nextText, nextTitle: "Weather"))
        #expect(plain(state.nextText) == "Next 12:30 PM: Weather")
    }

    @Test func aProgrammeStartingNowIsCurrentAndOneEndingNowIsNot() throws {
        let state = try #require(make([
            listing("Ended", -60, length: 60),
            listing("Starting", 0, length: 30),
        ]))
        #expect(state.nowTitle == "Starting")
        #expect(state.elapsedText == "0m elapsed")
        #expect(state.nextText == nil)
    }

    // MARK: Elapsed text

    @Test("Elapsed time reads minutes under an hour and h mm over", arguments: [
        (0.0, "0m elapsed"), (1, "1m elapsed"), (59, "59m elapsed"), (59.9, "59m elapsed"),
        (60, "1h 00m elapsed"), (65, "1h 05m elapsed"), (119.9, "1h 59m elapsed"), (120, "2h 00m elapsed"),
        (609, "10h 09m elapsed"), (1500, "25h 00m elapsed"),
    ])
    func elapsedText(_ minutes: Double, _ expected: String) throws {
        let state = try #require(make([listing("Long", -minutes, length: minutes + 10)]))
        #expect(state.elapsedText == expected)
    }

    @Test func elapsedMinutesAreTruncatedNotRounded() throws {
        let start = guideNow.addingTimeInterval(-(5 * 60 + 59.9))
        let state = try #require(make([ProgramListing(title: "Show", start: start, stop: guideNow.addingTimeInterval(600))]))
        #expect(state.elapsedText == "5m elapsed")
    }

    // MARK: Choosing

    @Test func overlappingProgrammesUseTheMostRecentStart() throws {
        let state = try #require(make([
            listing("Older", -50, length: 100),
            listing("Newer", -10, length: 40),
            listing("Oldest", -80, length: 200),
        ]))
        #expect(state.nowTitle == "Newer")
        #expect(state.elapsedText == "10m elapsed")
    }

    @Test func tiesKeepTheFirstListed() throws {
        let state = try #require(make([
            listing("FirstNow", -10, length: 40),
            listing("SecondNow", -10, length: 30),
            listing("FirstNext", 20, length: 30),
            listing("SecondNext", 20, length: 10),
        ]))
        #expect(state.nowTitle == "FirstNow")
        #expect(state.nextTitle == "FirstNext")
    }

    @Test func nextIsTheEarliestStartRegardlessOfOrder() throws {
        let state = try #require(make([
            listing("Later", 90, length: 30),
            listing("Soonest", 15, length: 30),
            listing("Middle", 45, length: 30),
        ]))
        #expect(state.nextTitle == "Soonest")
        #expect(state.nowText == nil)
    }

    // MARK: Time formatting

    @Test func nextTimeUsesTheGivenZoneAndLocale() throws {
        let listings = [listing("Show", 30, length: 30)]  // 12:30 UTC
        let kolkata = TimeZone(identifier: "Asia/Kolkata")!
        #expect(plain(make(listings, timeZone: kolkata)?.nextText) == "Next 6:00 PM: Show")
        let halifax = TimeZone(identifier: "America/Halifax")!
        #expect(plain(make(listings, timeZone: halifax)?.nextText) == "Next 8:30 AM: Show")
        #expect(plain(make(listings, locale: Locale(identifier: "en_GB"))?.nextText) == "Next 12:30: Show")
        #expect(plain(make(listings, timeZone: TimeZone(identifier: "Europe/Berlin")!, locale: Locale(identifier: "de_DE"))?.nextText)
            == "Next 13:30: Show")
    }

    // MARK: The window's clock

    @Test func timingMatchesTheWindow() {
        #expect(ProgramGuideTiming.tickInterval == 30)
        #expect(ProgramGuideTiming.refetchInterval == 240)
        #expect(ProgramGuideTiming.isRefetchDue(lastFetch: nil, now: guideNow))
        #expect(!ProgramGuideTiming.isRefetchDue(lastFetch: guideNow, now: guideNow))
        #expect(!ProgramGuideTiming.isRefetchDue(lastFetch: guideNow, now: guideNow.addingTimeInterval(239.9)))
        #expect(ProgramGuideTiming.isRefetchDue(lastFetch: guideNow, now: guideNow.addingTimeInterval(240)))
        #expect(ProgramGuideTiming.isRefetchDue(lastFetch: guideNow, now: guideNow.addingTimeInterval(3600)))
    }
}
