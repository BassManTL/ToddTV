import Foundation
import Testing
@testable import ToddTVCore

@Suite struct GuideScheduleWindowTests {
    typealias T = ScheduleTest

    private func window(now: String, in zone: TimeZone = T.halifax) -> GuideScheduleWindow {
        GuideScheduleWindow(now: T.at(now, in: zone), timeZone: zone)
    }

    // MARK: The window the grid opens on

    @Test func theWindowStartsAtTheHalfHourBeforeNowMinusThirtyMinutes() {
        let opened = window(now: "9:47")
        #expect(opened.start == T.at("9:00"))
        #expect(opened.end == T.at("12:00"))
    }

    @Test("Now floors to the half hour, and the window starts 30 minutes before that", arguments: [
        ("9:00:00", "8:30"), ("9:00:01", "8:30"), ("9:29:59", "8:30"),
        ("9:30:00", "9:00"), ("9:47:00", "9:00"), ("9:59:59", "9:00"),
        ("10:00:00", "9:30"), ("23:59:59", "23:00"),
        ("2025-01-15 0:10", "2025-01-14 23:30"), ("2025-01-15 0:30", "2025-01-15 0:00"),
    ])
    func flooring(now: String, expectedStart: String) {
        #expect(window(now: now).start == T.at(expectedStart), "\(now)")
    }

    @Test func aFractionOfASecondDoesNotMoveTheHalfHour() {
        let justBefore = T.at("9:29:59").addingTimeInterval(0.999)
        #expect(GuideScheduleWindow(now: justBefore, timeZone: T.halifax).start == T.at("8:30"))
    }

    @Test func theSlotsAreSixHalfHoursAndTheWindowThreeHours() {
        let opened = window(now: "9:47")
        #expect(GuideScheduleWindow.slotCount == 6)
        #expect(GuideScheduleWindow.slotLength == 1800)
        #expect(GuideScheduleWindow.length == 3 * 3600)
        #expect(opened.slotStarts == ["9:00", "9:30", "10:00", "10:30", "11:00", "11:30"].map { T.at($0) })
        #expect(opened.end.timeIntervalSince(opened.start) == 10_800)
    }

    // MARK: The half hour is the viewer's

    @Test func theHalfHourIsInTheViewersZoneNotUTC() {
        let kathmandu = TimeZone(identifier: "Asia/Kathmandu")!   // UTC+5:45
        let newfoundland = TimeZone(identifier: "America/St_Johns")!   // UTC-3:30
        let chatham = TimeZone(identifier: "Pacific/Chatham")!   // UTC+13:45 in January
        for zone in [kathmandu, newfoundland, chatham, TimeZone(identifier: "UTC")!, T.halifax] {
            let opened = window(now: "9:47", in: zone)
            #expect(T.clock(opened.start, in: zone) == "9:00", "\(zone.identifier)")
            #expect(opened.slotStarts.map { T.clock($0, in: zone) } == ["9:00", "9:30", "10:00", "10:30", "11:00", "11:30"],
                    "\(zone.identifier)")
        }
        // In Kathmandu 9:47 local is 04:02 UTC; a UTC-based floor would have put the start at 3:30 UTC = 9:15 local.
        let kathmanduStart = window(now: "9:47", in: kathmandu).start
        #expect(kathmanduStart == T.at("9:00", in: kathmandu))
    }

    @Test func aDaylightSavingChangeDoesNotMoveTheStartOffTheHalfHour() {
        let utc = TimeZone(identifier: "UTC")!
        func start(_ now: String) -> Date {
            GuideScheduleWindow(now: T.at(now, in: utc), timeZone: T.halifax).start
        }

        // 2025-03-09: Halifax clocks jump from 02:00 AST (06:00 UTC) to 03:00 ADT.
        // 03:10 ADT floors to 03:00 ADT, which is that same moment; thirty minutes before it is 01:30 AST.
        #expect(start("2025-03-09 06:10") == T.at("2025-03-09 05:30", in: utc))
        #expect(T.clock(start("2025-03-09 06:10")) == "1:30")

        // 2025-11-02: clocks go from 02:00 ADT (05:00 UTC) back to 01:00 AST.
        // The second 01:10 (05:10 UTC) floors to 01:00 AST, the changeover itself; the start is 30 minutes
        // before that (01:30 ADT, the first time round).
        #expect(start("2025-11-02 05:10") == T.at("2025-11-02 04:30", in: utc))
        // The first 01:10 (04:10 UTC) floors to 01:00 ADT; the start is 00:30 ADT.
        #expect(start("2025-11-02 04:10") == T.at("2025-11-02 03:30", in: utc))
        #expect(T.clock(start("2025-11-02 04:10")) == "0:30")
    }

    // MARK: Moving

    @Test func earlierAndLaterMoveByTheWindowsLength() {
        let opened = window(now: "9:47")
        #expect(opened.later().start == T.at("12:00"))
        #expect(opened.later().later().start == T.at("15:00"))
        #expect(opened.earlier().start == T.at("6:00"))
        #expect(opened.earlier().later() == opened)
        #expect(opened.later().earlier() == opened)
        #expect(opened.later().end == opened.end.addingTimeInterval(10_800))
        #expect(opened.earlier().end == opened.start, "the windows meet, with no gap and no overlap")
    }

    @Test func nowResetsTheWindow() {
        let moved = window(now: "9:47").later().later().earlier()
        #expect(moved != window(now: "9:47"))
        #expect(GuideScheduleWindow(now: T.at("9:47"), timeZone: T.halifax) == window(now: "9:47"))
        // An hour later the same button gives the later window.
        #expect(window(now: "10:47").start == T.at("10:00"))
    }

    // MARK: Position

    @Test func aDatesFractionRunsFromTheLeftEdgeUpToButNotIncludingTheRight() throws {
        let opened = window(now: "9:47")   // 9:00 - 12:00
        #expect(opened.fraction(of: T.at("9:00")) == 0)
        #expect(opened.fraction(of: T.at("10:30")) == 0.5)
        #expect(try #require(opened.fraction(of: T.at("9:47"))) == 47.0 / 180.0)
        let almostEnd = try #require(opened.fraction(of: T.at("11:59:59")))
        #expect(almostEnd < 1 && almostEnd > 0.999)
        #expect(opened.fraction(of: T.at("12:00")) == nil)
        #expect(opened.fraction(of: T.at("8:59:59")) == nil)
        #expect(opened.fraction(of: T.at("2025-01-16 9:47")) == nil)
        #expect(opened.contains(T.at("9:00")) && !opened.contains(T.at("12:00")))
    }
}
