import Foundation
import Testing
@testable import ToddTVCore

@Suite struct GuideScheduleTextTests {
    typealias T = ScheduleTest

    private let english = GuideScheduleText(locale: T.english, timeZone: T.halifax)
    private let british = GuideScheduleText(locale: T.british, timeZone: T.halifax)

    private func labels(_ text: GuideScheduleText, from start: String) -> [GuideSlotLabel] {
        text.slotLabels(for: GuideScheduleWindow(start: T.at(start)))
    }

    private func span(_ text: GuideScheduleText, _ start: String, _ stop: String) -> String {
        T.plain(text.timeSpan(of: T.listing("Show", start, stop)))
    }

    // MARK: Slot labels

    @Test func twelveHourLabelsKeepAMAndPMOnlyAtTheFirstLabel() {
        let result = labels(english, from: "21:00")
        #expect(result.map { T.plain($0.text) } == ["9:00 PM", "9:30", "10:00", "10:30", "11:00", "11:30"])
        #expect(result.map(\.isAnchor) == [true, false, false, false, false, false])
        #expect(T.plain(result[0].dateText) == "Wed, Jan 15")
        #expect(result.dropFirst().allSatisfy { $0.dateText == nil })
        #expect(result.map(\.start) == GuideScheduleWindow(start: T.at("21:00")).slotStarts)
    }

    @Test func aLabelAtMidnightIsAnAnchorWithTheNewDate() {
        let result = labels(english, from: "22:30")
        #expect(result.map { T.plain($0.text) } == ["10:30 PM", "11:00", "11:30", "12:00 AM", "12:30", "1:00"])
        #expect(result.map(\.isAnchor) == [true, false, false, true, false, false])
        #expect(result.map { T.plain($0.dateText) } == ["Wed, Jan 15", nil, nil, "Thu, Jan 16", nil, nil])
    }

    @Test func twentyFourHourLabelsHaveNoAMOrPM() {
        let result = labels(british, from: "22:30")
        #expect(result.map(\.text) == ["22:30", "23:00", "23:30", "00:00", "00:30", "01:00"])
        #expect(result.map(\.isAnchor) == [true, false, false, true, false, false])
        #expect(T.plain(result[0].dateText) == "Wed 15 Jan")
        #expect(T.plain(result[3].dateText) == "Thu 16 Jan")
    }

    @Test func theZoneDecidesWhichHourAndWhichDay() {
        // 02:00 UTC on the 16th is 22:00 on the 15th in Halifax and 02:00 in London.
        let start = T.at("2025-01-16 02:00", in: TimeZone(identifier: "UTC")!)
        let window = GuideScheduleWindow(start: start)
        let halifax = GuideScheduleText(locale: T.british, timeZone: T.halifax).slotLabels(for: window)
        let london = GuideScheduleText(locale: T.british, timeZone: TimeZone(identifier: "Europe/London")!).slotLabels(for: window)
        #expect(halifax.map(\.text) == ["22:00", "22:30", "23:00", "23:30", "00:00", "00:30"])
        #expect(london.map(\.text) == ["02:00", "02:30", "03:00", "03:30", "04:00", "04:30"])
        #expect(halifax.map(\.isAnchor) == [true, false, false, false, true, false])
        #expect(london.map(\.isAnchor) == [true, false, false, false, false, false])
    }

    @Test func aLocaleThatPutsTheDayPeriodFirstKeepsItAtTheAnchorOnly() {
        let korean = GuideScheduleText(locale: Locale(identifier: "ko_KR"), timeZone: T.halifax)
        let result = labels(korean, from: "21:00")
        #expect(result.map { T.plain($0.text) } == ["\u{C624}\u{D6C4} 9:00", "9:30", "10:00", "10:30", "11:00", "11:30"])
    }

    @Test func aWindowAcrossASpringForwardLabelsTheClockAsItReads() {
        // 2025-03-09 in Halifax: 01:30 AST, then 03:00 ADT.
        let start = T.at("2025-03-09 05:30", in: TimeZone(identifier: "UTC")!)
        let result = GuideScheduleText(locale: T.british, timeZone: T.halifax).slotLabels(for: GuideScheduleWindow(start: start))
        #expect(result.map(\.text) == ["01:30", "03:00", "03:30", "04:00", "04:30", "05:00"])
        #expect(result.map(\.isAnchor) == [true, false, false, false, false, false], "the skipped hour is not a new day")
    }

    @Test func sixLabelsForEveryWindow() {
        for now in ["9:47", "0:05", "23:59", "12:00"] {
            let window = GuideScheduleWindow(now: T.at(now), timeZone: T.halifax)
            #expect(english.slotLabels(for: window).count == 6, "\(now)")
            #expect(english.slotLabels(for: window).first?.isAnchor == true)
        }
    }

    // MARK: Time span

    @Test("The AM or PM is written once when both ends share it", arguments: [
        ("22:00", "23:00", "10:00\u{2013}11:00 PM"),
        ("9:00", "10:30", "9:00\u{2013}10:30 AM"),
        ("12:00", "13:00", "12:00\u{2013}1:00 PM"),
        ("0:00", "1:00", "12:00\u{2013}1:00 AM"),
        ("20:15", "20:45", "8:15\u{2013}8:45 PM"),
    ])
    func sharedDayPeriod(start: String, stop: String, expected: String) {
        #expect(span(english, start, stop) == expected)
    }

    @Test("Both are written when the show crosses AM and PM", arguments: [
        ("23:00", "2025-01-16 1:00", "11:00 PM\u{2013}1:00 AM"),
        ("11:00", "13:00", "11:00 AM\u{2013}1:00 PM"),
        ("11:30", "12:00", "11:30 AM\u{2013}12:00 PM"),
        ("23:30", "2025-01-16 0:00", "11:30 PM\u{2013}12:00 AM"),
    ])
    func differentDayPeriods(start: String, stop: String, expected: String) {
        #expect(span(english, start, stop) == expected)
    }

    @Test func aShowOverTwelveHoursLongWritesBothEnds() {
        // Same hour and AM/PM at both ends, a day apart: "10:00-10:00 PM" would be wrong.
        #expect(span(english, "22:00", "2025-01-16 22:00") == "10:00 PM\u{2013}10:00 PM")
        #expect(span(english, "9:00", "2025-01-16 9:00") == "9:00 AM\u{2013}9:00 AM")
    }

    @Test func aTwentyFourHourClockHasNoDayPeriod() {
        #expect(span(british, "22:00", "23:00") == "22:00\u{2013}23:00")
        #expect(span(british, "23:00", "2025-01-16 1:00") == "23:00\u{2013}01:00")
    }

    @Test func aLocaleThatPutsTheDayPeriodFirstWritesItBeforeTheFirstTime() {
        let korean = GuideScheduleText(locale: Locale(identifier: "ko_KR"), timeZone: T.halifax)
        #expect(span(korean, "22:00", "23:00") == "\u{C624}\u{D6C4} 10:00\u{2013}11:00")
        #expect(span(korean, "11:00", "13:00") == "\u{C624}\u{C804} 11:00\u{2013}\u{C624}\u{D6C4} 1:00")
    }

    @Test func theSpanFollowsTheZone() {
        // 02:00 to 03:00 UTC is 10:00 to 11:00 PM in Halifax and 02:00 to 03:00 in London.
        let show = ProgramListing(
            title: "Show", start: T.at("2025-01-16 02:00", in: TimeZone(identifier: "UTC")!),
            stop: T.at("2025-01-16 03:00", in: TimeZone(identifier: "UTC")!))
        #expect(T.plain(english.timeSpan(of: show)) == "10:00\u{2013}11:00 PM")
        let london = GuideScheduleText(locale: T.english, timeZone: TimeZone(identifier: "Europe/London")!)
        #expect(T.plain(london.timeSpan(of: show)) == "2:00\u{2013}3:00 AM")
    }

    // MARK: Status

    private func status(_ listing: ProgramListing, now: String) -> String {
        GuideScheduleText.status(of: listing, now: T.at(now))
    }

    @Test("A show on now says how long it has run", arguments: [
        ("21:00:00", "On now \u{B7} 0m elapsed"), ("21:47:00", "On now \u{B7} 47m elapsed"),
        ("21:47:59", "On now \u{B7} 47m elapsed"), ("21:59:59", "On now \u{B7} 59m elapsed"),
        ("22:00:00", "On now \u{B7} 1h 00m elapsed"), ("22:05:00", "On now \u{B7} 1h 05m elapsed"),
        ("22:45:00", "On now \u{B7} 1h 45m elapsed"), ("23:59:59", "On now \u{B7} 2h 59m elapsed"),
    ])
    func onNow(now: String, expected: String) {
        #expect(status(T.listing("Film", "21:00", "2025-01-16 00:00"), now: now) == expected)
    }

    @Test("A show yet to start says when, counting up to the next minute", arguments: [
        ("21:47:00", "Starts in 13 min"), ("21:47:30", "Starts in 13 min"), ("21:47:01", "Starts in 13 min"),
        ("21:46:59", "Starts in 14 min"), ("21:59:59", "Starts in 1 min"), ("21:59:00", "Starts in 1 min"),
        ("21:00:00", "Starts in 1h 00m"), ("20:55:00", "Starts in 1h 05m"), ("19:35:00", "Starts in 2h 25m"),
    ])
    func upcoming(now: String, expected: String) {
        // The show starts at 22:00; at 22:00:00 itself it is on, not upcoming ("On now \u{B7} 0m elapsed").
        #expect(status(T.listing("Late", "22:00", "23:00"), now: now) == expected, "\(now)")
    }

    @Test func aShowThatHasEndedSaysEnded() {
        let listing = T.listing("Over", "21:00", "21:30")
        #expect(status(listing, now: "21:30:00") == "Ended", "a show ends the moment it stops")
        #expect(status(listing, now: "21:30:01") == "Ended")
        #expect(status(listing, now: "2025-01-16 08:00") == "Ended")
    }

    @Test func aShowWithNoLengthIsEndedOnceItHasStarted() {
        let instant = T.listing("Blip", "22:00", "22:00")
        #expect(status(instant, now: "22:00:00") == "Ended")
        #expect(status(instant, now: "21:50:00") == "Starts in 10 min")
    }

    @Test func aShowADayAheadCountsInHours() {
        #expect(status(T.listing("Tomorrow", "2025-01-16 21:00", "2025-01-16 22:00"), now: "21:00") == "Starts in 24h 00m")
    }

    // MARK: Channel list subtitle

    @Test func theSubtitleNamesTheShowOnNow() {
        let listings = [T.listing("Earlier", "21:00", "21:30"), T.listing("Midday News", "21:30", "22:30"), T.listing("Later", "22:30", "23:00")]
        #expect(GuideScheduleText.channelSubtitle(listings: listings, now: T.at("21:47")) == "Now \u{B7} Midday News")
    }

    @Test func theSubtitleIsNilWhenNothingIsOn() {
        let listings = [T.listing("Earlier", "21:00", "21:30"), T.listing("Later", "22:30", "23:00")]
        #expect(GuideScheduleText.channelSubtitle(listings: listings, now: T.at("21:47")) == nil)
        #expect(GuideScheduleText.channelSubtitle(listings: [], now: T.at("21:47")) == nil)
        #expect(GuideScheduleText.channelSubtitle(listings: listings, now: T.at("21:30")) == nil, "a show that ends now is over")
        #expect(GuideScheduleText.channelSubtitle(listings: listings, now: T.at("22:30")) == "Now \u{B7} Later", "and one that starts now is on")
    }

    @Test func theSubtitlePicksTheSameShowAsTheGuidePanel() throws {
        // Two shows are on; the panel says "Now" for the one that started most recently, and so does the list.
        let listings = [T.listing("Old", "21:00", "22:30"), T.listing("New", "21:40", "22:00"), T.listing("TiedFirst", "21:40", "22:10")]
        let now = T.at("21:50")
        let panel = try #require(ProgramGuideDisplay.make(listings: listings, now: now, timeZone: T.halifax, locale: T.english))
        #expect(panel.nowTitle == "New")
        #expect(GuideScheduleText.channelSubtitle(listings: listings, now: now) == "Now \u{B7} \(panel.nowTitle!)")
    }
}
