import Foundation
import Testing
@testable import ToddTVCore

@Suite struct GuideShowTextTests {
    typealias T = ScheduleTest

    private let english = GuideScheduleText(locale: T.english, timeZone: T.halifax)
    private let british = GuideScheduleText(locale: T.british, timeZone: T.halifax)
    private let now = T.at("21:47")

    // MARK: Details

    @Test func theDetailsGatherTheTitleChannelSpanAndStatus() {
        let details = english.details(of: T.listing("Story Time", "21:30", "22:30"), channelName: "3ABN Kids", now: now)
        #expect(details.title == "Story Time")
        #expect(details.channelName == "3ABN Kids")
        #expect(T.plain(details.timeSpan) == "9:30–10:30 PM")
        #expect(details.status == "On now \u{B7} 17m elapsed")
        #expect(T.plain(details.summary) == "3ABN Kids \u{B7} 9:30–10:30 PM \u{B7} On now \u{B7} 17m elapsed")
    }

    @Test func theStatusFollowsTheClock() {
        let upcoming = english.details(of: T.listing("Late News", "22:00", "22:30"), channelName: "CH", now: now)
        let ended = english.details(of: T.listing("Early News", "21:00", "21:30"), channelName: "CH", now: now)
        #expect(upcoming.status == "Starts in 13 min")
        #expect(ended.status == "Ended")
    }

    @Test func voiceOverHearsTitleChannelTimeAndStatusWithoutTheMiddleDot() {
        let details = english.details(of: T.listing("Story Time", "21:30", "22:30"), channelName: "3ABN Kids", now: now)
        #expect(T.plain(details.accessibilityLabel) == "Story Time, 3ABN Kids, 9:30–10:30 PM, On now, 17m elapsed")
        let ended = english.details(of: T.listing("News", "21:00", "21:30"), channelName: "CH", now: now)
        #expect(T.plain(ended.accessibilityLabel) == "News, CH, 9:00–9:30 PM, Ended")
    }

    // MARK: Times

    @Test func aBlockShowsItsStartTimeWithoutAMOrPM() {
        #expect(english.blockTime(of: T.listing("A", "21:30", "22:30")) == "9:30")
        #expect(english.blockTime(of: T.listing("A", "2025-01-16 00:05", "2025-01-16 01:00")) == "12:05")
        #expect(british.blockTime(of: T.listing("A", "21:30", "22:30")) == "21:30")
    }

    @Test func theNowPillShowsTheTimeInTheSameStyle() {
        #expect(english.nowPillText(at: now) == "9:47")
        #expect(british.nowPillText(at: now) == "21:47")
    }

    // MARK: The date control

    @Test func theDateControlNamesTheWindowsDayRelativeToNow() {
        func label(_ start: String, now current: String = "21:47") -> String {
            T.plain(english.dayLabel(for: GuideScheduleWindow(start: T.at(start)), now: T.at(current)))
        }
        #expect(label("21:00") == "Today \u{B7} Wed, Jan 15")
        #expect(label("2025-01-16 00:00") == "Tomorrow \u{B7} Thu, Jan 16")
        #expect(label("2025-01-14 21:00") == "Yesterday \u{B7} Tue, Jan 14")
        #expect(label("2025-01-18 03:00") == "Sat, Jan 18")
        #expect(label("2025-01-12 03:00") == "Sun, Jan 12")
    }

    @Test func aWindowAcrossMidnightIsNamedForTheDayItStartsOn() {
        let window = GuideScheduleWindow(start: T.at("22:30"))
        #expect(T.plain(english.dayLabel(for: window, now: T.at("22:40"))) == "Today \u{B7} Wed, Jan 15")
        #expect(T.plain(english.dayLabel(for: window.later(), now: T.at("22:40"))) == "Tomorrow \u{B7} Thu, Jan 16")
    }

    @Test func theDateIsTheViewersDayNotUTCs() {
        // 21:47 in Halifax on Jan 15 is already Jan 16 in UTC.
        let utc = GuideScheduleText(locale: T.english, timeZone: TimeZone(identifier: "UTC")!)
        let window = GuideScheduleWindow(now: now, timeZone: T.halifax)
        #expect(T.plain(english.dayLabel(for: window, now: now)) == "Today \u{B7} Wed, Jan 15")
        #expect(T.plain(utc.dayLabel(for: window, now: now)) == "Today \u{B7} Thu, Jan 16")
    }

    @Test func aDayAcrossTheSpringChangeStillCountsAsTomorrow() {
        // 2025-03-09 is the day the clocks go forward in Halifax (23 hours long).
        let now = T.at("2025-03-08 21:00")
        let window = GuideScheduleWindow(start: T.at("2025-03-09 00:00"))
        #expect(T.plain(english.dayLabel(for: window, now: now)) == "Tomorrow \u{B7} Sun, Mar 9")
        let after = GuideScheduleWindow(start: T.at("2025-03-10 00:00"))
        #expect(T.plain(english.dayLabel(for: after, now: now)) == "Mon, Mar 10")
    }
}
