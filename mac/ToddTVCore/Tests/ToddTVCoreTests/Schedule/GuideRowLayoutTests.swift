import Foundation
import Testing
@testable import ToddTVCore

/// The window is 21:00 to 00:00 on 2025-01-15 in Halifax, and now is 21:47 unless a test says otherwise.
@Suite struct GuideRowLayoutTests {
    typealias T = ScheduleTest

    private let window = GuideScheduleWindow(now: T.at("21:47"), timeZone: T.halifax)
    private let now = T.at("21:47")

    private func layout(_ listings: [ProgramListing], now override: Date? = nil) -> GuideRowLayout {
        GuideRowLayout(listings: listings, window: window, now: override ?? now)
    }

    /// (title, start minute, end minute) of each block, counted from the window's start.
    private func spans(_ layout: GuideRowLayout) -> [String] {
        layout.blocks.map { block in
            let from = (block.startFraction * 180).rounded()
            let to = (block.endFraction * 180).rounded()
            return "\(block.listing.title) \(Int(from))-\(Int(to))"
        }
    }

    // MARK: Position and size

    @Test func aBlockIsAFractionOfTheWindow() throws {
        let row = layout([T.listing("Film", "21:30", "22:30")])
        let block = try #require(row.blocks.first)
        #expect(row.blocks.count == 1)
        #expect(block.startFraction == 30.0 / 180.0)
        #expect(block.widthFraction == 60.0 / 180.0)
        #expect(block.endFraction == 90.0 / 180.0)
        #expect(block.listing == T.listing("Film", "21:30", "22:30"))
        #expect(!block.isStartClipped && !block.isEndClipped)
    }

    @Test func blocksComeLeftToRightWhateverTheInputOrder() {
        let listings = [
            T.listing("C", "22:30", "23:00"), T.listing("A", "21:00", "21:30"), T.listing("B", "21:30", "22:30"),
        ]
        #expect(spans(layout(listings)) == ["A 0-30", "B 30-90", "C 90-120"])
        #expect(layout(listings) == layout(listings.reversed()))
    }

    // MARK: Clipping and dropping

    @Test func aShowThatBeganBeforeTheWindowIsClippedOnTheLeft() throws {
        let block = try #require(layout([T.listing("Long", "19:00", "21:30")]).blocks.first)
        #expect(block.startFraction == 0)
        #expect(block.widthFraction == 30.0 / 180.0)
        #expect(block.isStartClipped)
        #expect(!block.isEndClipped)
    }

    @Test func aShowThatEndsAfterTheWindowIsClippedOnTheRight() throws {
        let block = try #require(layout([T.listing("Late", "23:30", "2025-01-16 01:00")]).blocks.first)
        #expect(block.startFraction == 150.0 / 180.0)
        #expect(block.endFraction == 1)
        #expect(!block.isStartClipped)
        #expect(block.isEndClipped)
    }

    @Test func aShowThatCoversTheWholeWindowIsClippedOnBothSides() throws {
        let block = try #require(layout([T.listing("Marathon", "18:00", "2025-01-16 02:00")]).blocks.first)
        #expect(block.startFraction == 0 && block.widthFraction == 1)
        #expect(block.isStartClipped && block.isEndClipped)
    }

    @Test func aShowThatStartsOrEndsExactlyAtAnEdgeIsNotClipped() throws {
        let block = try #require(layout([T.listing("Exact", "21:00", "2025-01-16 00:00")]).blocks.first)
        #expect(block.startFraction == 0 && block.widthFraction == 1)
        #expect(!block.isStartClipped && !block.isEndClipped)
    }

    @Test func showsEntirelyOutsideTheWindowAreDropped() {
        let outside = [
            T.listing("Before", "18:00", "20:59"),
            T.listing("EndsAtTheStart", "20:00", "21:00"),
            T.listing("StartsAtTheEnd", "2025-01-16 00:00", "2025-01-16 01:00"),
            T.listing("After", "2025-01-16 06:00", "2025-01-16 07:00"),
            T.listing("Yesterday", "2025-01-14 21:00", "2025-01-14 23:00"),
        ]
        #expect(layout(outside).blocks.isEmpty)
        #expect(layout([]).blocks.isEmpty)
        #expect(layout(outside + [T.listing("Inside", "22:00", "22:30")]).blocks.map(\.listing.title) == ["Inside"])
    }

    @Test func aShowWithNoLengthOrANegativeOneIsDropped() {
        let degenerate = [
            T.listing("Instant", "22:00", "22:00"),
            T.listing("Backwards", "22:30", "22:00"),
        ]
        #expect(layout(degenerate).blocks.isEmpty)
        #expect(layout(degenerate + [T.listing("Real", "22:00", "22:30")]).blocks.map(\.listing.title) == ["Real"])
    }

    @Test func aVeryShortShowStillGetsABlock() throws {
        let block = try #require(layout([T.listing("Spot", "22:00:00", "22:01:00")]).blocks.first)
        #expect(block.widthFraction == 1.0 / 180.0)
    }

    @Test func gapsHaveNoBlock() {
        #expect(spans(layout([T.listing("A", "21:00", "21:30"), T.listing("B", "22:00", "22:30")])) == ["A 0-30", "B 60-90"])
    }

    // MARK: Overlaps

    @Test func aLaterStartTakesOverFromItsStart() {
        let row = layout([T.listing("A", "21:00", "22:00"), T.listing("B", "21:50", "23:00")])
        #expect(spans(row) == ["A 0-50", "B 50-120"])
        // The listings keep their real times.
        #expect(row.blocks[0].listing.stop == T.at("22:00"))
        #expect(row.blocks[1].listing.start == T.at("21:50"))
    }

    @Test func aShowThatStartsInsideAnotherSplitsIt() {
        let row = layout([T.listing("Outer", "21:00", "23:00"), T.listing("Inner", "21:30", "22:00")])
        #expect(spans(row) == ["Outer 0-30", "Inner 30-60", "Outer 60-120"])
        #expect(row.blocks[0].id != row.blocks[2].id, "two blocks of one listing still have their own ids")
        #expect(row.blocks[0].id.piece == 0 && row.blocks[2].id.piece == 1)
        #expect(Set(row.blocks.map(\.id)).count == 3)
    }

    @Test func showsThatStartTogetherShowTheOneThatSortsFirstThenTheOther() {
        // Same start: the shorter one (stop sorts first) is shown while it runs, then the longer takes the rest.
        let row = layout([T.listing("Long", "21:00", "22:00"), T.listing("Short", "21:00", "21:30")])
        #expect(spans(row) == ["Short 0-30", "Long 30-60"])
        // Same start and stop: the title decides, and the duplicate-looking one is hidden entirely.
        let tied = layout([T.listing("b", "21:00", "21:30"), T.listing("a", "21:00", "21:30")])
        #expect(spans(tied) == ["a 0-30"])
    }

    @Test func exactDuplicatesAreShownOnce() {
        let show = T.listing("News", "21:00", "21:30")
        #expect(spans(layout([show, show, show])) == ["News 0-30"])
    }

    @Test func overlapsOutsideTheWindowAreIgnored() {
        // Both start before the window; at the left edge the later start is shown.
        let row = layout([T.listing("Old", "19:00", "21:30"), T.listing("Newer", "20:00", "22:00")])
        #expect(spans(row) == ["Newer 0-60"])
        #expect(row.blocks[0].isStartClipped)
    }

    @Test func theBlockOnNowIsTheListingTheGuidePanelCallsNow() {
        let listings = [
            T.listing("A", "21:00", "22:00"), T.listing("B", "21:50", "23:00"),
            T.listing("Outer", "22:30", "23:30"), T.listing("Inner", "22:45", "23:00"),
            T.listing("Same", "23:30", "23:45"), T.listing("Same2", "23:30", "23:50"),
        ]
        // Every minute of the window, the grid and the panel agree on what is on.
        for minute in 0..<180 {
            let moment = window.start.addingTimeInterval(Double(minute) * 60 + 30)
            let row = layout(listings, now: moment)
            let onNow = row.blocks.filter { $0.state == .onNow }
            let expected = ProgramGuideDisplay.currentListing(in: listings, now: moment)
            #expect(onNow.count <= 1, "minute \(minute)")
            // The block that holds this moment shows what the panel shows.
            let shown = row.blocks.first { $0.startFraction * 180 <= Double(minute) + 0.5 && $0.endFraction * 180 > Double(minute) + 0.5 }
            #expect(shown?.listing == expected, "minute \(minute)")
        }
    }

    // MARK: Determinism

    @Test func theInputOrderNeverChangesTheLayout() {
        let listings = [
            T.listing("A", "20:30", "21:20"), T.listing("B", "21:10", "21:40"), T.listing("C", "21:10", "22:30"),
            T.listing("D", "22:00", "22:10"), T.listing("E", "22:00", "22:10"), T.listing("F", "22:20", "2025-01-16 00:30"),
            T.listing("Zero", "22:15", "22:15"),
        ]
        let reference = layout(listings)
        #expect(!reference.blocks.isEmpty)
        for rotation in 0..<listings.count {
            let rotated = Array(listings[rotation...] + listings[..<rotation])
            #expect(layout(rotated) == reference, "rotation \(rotation)")
            #expect(layout(rotated.reversed()) == reference, "reversed rotation \(rotation)")
        }
    }

    @Test func blocksNeverOverlapAndStayInsideTheWindow() {
        // A fixed pseudo-random set of listings, so the test is repeatable.
        var seed: UInt64 = 0x2545F4914F6CDD1D
        func next(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(bound))
        }
        for round in 0..<40 {
            var listings: [ProgramListing] = []
            for index in 0..<(5 + next(20)) {
                let start = window.start.addingTimeInterval(Double(next(300) - 60) * 60)
                let length = Double(next(120) - 10) * 60
                listings.append(ProgramListing(title: "L\(next(6))", start: start, stop: start.addingTimeInterval(length)))
                _ = index
            }
            let row = layout(listings, now: window.start.addingTimeInterval(Double(next(180)) * 60))
            var previousEnd = 0.0
            for block in row.blocks {
                #expect(block.widthFraction > 0, "round \(round)")
                #expect(block.startFraction >= previousEnd - 1e-12, "round \(round)")
                #expect(block.endFraction <= 1 + 1e-12, "round \(round)")
                previousEnd = block.endFraction
            }
            #expect(Set(row.blocks.map(\.id)).count == row.blocks.count, "round \(round)")
        }
    }

    // MARK: State

    @Test func eachBlockIsPastOnNowOrUpcoming() {
        let row = layout([
            T.listing("Past", "21:00", "21:30"),
            T.listing("Now", "21:30", "22:00"),
            T.listing("Next", "22:00", "22:30"),
        ])
        #expect(row.blocks.map(\.state) == [.past, .onNow, .upcoming])
    }

    @Test("A show is on from its start up to but not including its stop", arguments: [
        ("21:29:59", GuideListingState.upcoming), ("21:30:00", .onNow), ("21:59:59", .onNow), ("22:00:00", .past),
    ])
    func stateAtTheEdges(moment: String, expected: GuideListingState) throws {
        let block = try #require(layout([T.listing("Show", "21:30", "22:00")], now: T.at(moment)).blocks.first)
        #expect(block.state == expected, "\(moment)")
    }

    @Test func aShowRunningOnUnderALaterOneIsPastWhereItIsDrawn() throws {
        // A is still on at 21:55 by its own times, but B took over at 21:50, so A's block lies before the line.
        let row = layout([T.listing("A", "21:00", "22:00"), T.listing("B", "21:50", "23:00")], now: T.at("21:55"))
        #expect(row.blocks.map(\.state) == [.past, .onNow])
        #expect(row.blocks.map(\.listing.title) == ["A", "B"])
        #expect(ProgramGuideDisplay.currentListing(in: [T.listing("A", "21:00", "22:00"), T.listing("B", "21:50", "23:00")],
                                                   now: T.at("21:55"))?.title == "B")
        // The split pieces: the first lies before the line, the one that holds it is on now.
        let split = layout([T.listing("Outer", "21:00", "23:00"), T.listing("Inner", "21:30", "22:00")], now: T.at("22:30"))
        #expect(split.blocks.map(\.state) == [.past, .past, .onNow])
        #expect(split.blocks.map(\.listing.title) == ["Outer", "Inner", "Outer"])
    }

    @Test func aBlockCutOffAtTheWindowEdgeIsJudgedByTheWholeShow() throws {
        // The show runs 22:00 to 03:00; the window ends at 00:00 and now is 02:00, beyond it.
        let beyond = layout([T.listing("Night", "22:00", "2025-01-16 03:00")], now: T.at("2025-01-16 02:00"))
        #expect(beyond.blocks.map(\.state) == [.onNow])
        #expect(beyond.nowFraction == nil)
        // And one that began before the window and is over by now.
        #expect(layout([T.listing("Early", "19:00", "21:30")], now: T.at("21:50")).blocks.map(\.state) == [.past])
        // Now is before the window and the show is already on: its block is the one on now.
        #expect(layout([T.listing("Long", "19:00", "23:30")], now: T.at("20:00")).blocks.map(\.state) == [.onNow])
        // Now is before the window and the show is yet to start: upcoming.
        #expect(layout([T.listing("Later", "22:00", "23:00")], now: T.at("20:00")).blocks.map(\.state) == [.upcoming])
    }

    @Test func aClippedShowStillHasItsOwnState() throws {
        let past = try #require(layout([T.listing("Ended", "19:00", "21:30")], now: T.at("21:47")).blocks.first)
        #expect(past.state == .past)
        let onNow = try #require(layout([T.listing("Long", "19:00", "23:30")], now: T.at("21:47")).blocks.first)
        #expect(onNow.state == .onNow)
    }

    // MARK: The now line

    @Test func theNowLineIsAFractionOfTheWindowOrNilOutsideIt() throws {
        #expect(try #require(layout([]).nowFraction) == 47.0 / 180.0)
        #expect(layout([], now: T.at("21:00")).nowFraction == 0)
        #expect(layout([], now: T.at("20:59:59")).nowFraction == nil)
        #expect(layout([], now: T.at("2025-01-16 00:00")).nowFraction == nil)
        #expect(layout([], now: T.at("2025-01-16 08:00")).nowFraction == nil)
        // The same for every row, and for a row with nothing in it.
        #expect(layout([T.listing("A", "21:00", "22:00")]).nowFraction == layout([]).nowFraction)
        #expect(layout([], now: now).nowFraction == window.fraction(of: now))
    }

    @Test func movingTheWindowMovesOrHidesTheNowLine() {
        let later = GuideRowLayout(listings: [], window: window.later(), now: now)
        #expect(later.nowFraction == nil)
        let earlier = GuideRowLayout(listings: [], window: window.earlier(), now: now)
        #expect(earlier.nowFraction == nil)
        let show = T.listing("Show", "2025-01-16 00:30", "2025-01-16 01:30")
        let laterRow = GuideRowLayout(listings: [show], window: window.later(), now: now)
        #expect(laterRow.blocks.map(\.state) == [.upcoming])
        #expect(laterRow.blocks.first?.startFraction == 30.0 / 180.0)
    }
}
