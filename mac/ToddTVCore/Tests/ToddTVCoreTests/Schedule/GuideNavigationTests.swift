import Foundation
import Testing
@testable import ToddTVCore

/// The window is 21:00 to 00:00 on 2025-01-15 in Halifax.
@Suite struct GuideNavigationTests {
    typealias T = ScheduleTest

    private let window = GuideScheduleWindow(now: T.at("21:47"), timeZone: T.halifax)
    private let now = T.at("21:47")

    private func blocks(_ listings: [ProgramListing]) -> [GuideRowBlock] {
        GuideRowLayout(listings: listings, window: window, now: now).blocks
    }

    private var row: [GuideRowBlock] {
        blocks([T.listing("A", "21:00", "21:30"), T.listing("B", "21:30", "22:30"), T.listing("C", "23:00", "23:30")])
    }

    // MARK: Up and down

    @Test func aVerticalMoveKeepsTheTimeOfTheLeftEdge() throws {
        let row = row
        let anchor = GuideNavigation.anchor(of: row[1])
        #expect(anchor == 30.0 / 180.0)
        let other = blocks([T.listing("X", "21:00", "21:45"), T.listing("Y", "21:45", "22:15")])
        #expect(GuideNavigation.block(in: other, at: anchor)?.listing.title == "X")
        #expect(GuideNavigation.block(in: other, at: 44.0 / 180.0)?.listing.title == "X")
        #expect(GuideNavigation.block(in: other, at: 45.0 / 180.0)?.listing.title == "Y")
    }

    @Test func aGapPicksTheNearestBlock() {
        let row = row   // C starts at 23:00 (120); B ends at 22:30 (90)
        #expect(GuideNavigation.block(in: row, at: 95.0 / 180.0)?.listing.title == "B")
        #expect(GuideNavigation.block(in: row, at: 115.0 / 180.0)?.listing.title == "C")
    }

    @Test func aGapExactlyBetweenTwoBlocksPicksTheLeftOne() {
        // 21:00-21:45 ends at 0.25 and 23:15-23:45 starts at 0.75, both exact in binary; 0.5 is 22:30.
        let row = blocks([T.listing("A", "21:00", "21:45"), T.listing("C", "23:15", "23:45")])
        #expect(GuideNavigation.block(in: row, at: 0.5)?.listing.title == "A")
    }

    @Test func aRowWithNoBlocksHasNothingToSelect() {
        #expect(GuideNavigation.block(in: [], at: 0.5) == nil)
    }

    @Test func theLeftEdgeBelongsToTheBlockThatStartsThere() {
        let row = row
        #expect(GuideNavigation.block(in: row, at: 0)?.listing.title == "A")
        #expect(GuideNavigation.block(in: row, at: 30.0 / 180.0)?.listing.title == "B")
    }

    @Test func theRowAfterOneSkipsRowsWithoutShows() {
        let hasBlocks: (Int) -> Bool = { [1, 4].contains($0) }
        #expect(GuideNavigation.row(from: 0, step: 1, count: 6, hasBlocks: hasBlocks) == 1)
        #expect(GuideNavigation.row(from: 1, step: 1, count: 6, hasBlocks: hasBlocks) == 4)
        #expect(GuideNavigation.row(from: 4, step: 1, count: 6, hasBlocks: hasBlocks) == nil)
        #expect(GuideNavigation.row(from: 4, step: -1, count: 6, hasBlocks: hasBlocks) == 1)
        #expect(GuideNavigation.row(from: 1, step: -1, count: 6, hasBlocks: hasBlocks) == nil)
    }

    @Test func aMoveLooksOnlyAsFarAsTheLimit() {
        let hasBlocks: (Int) -> Bool = { $0 == 50 }
        #expect(GuideNavigation.row(from: 0, step: 1, count: 100, limit: 50, hasBlocks: hasBlocks) == 50)
        #expect(GuideNavigation.row(from: 0, step: 1, count: 100, limit: 49, hasBlocks: hasBlocks) == nil)
        #expect(GuideNavigation.row(from: 99, step: -1, count: 100, limit: 49, hasBlocks: hasBlocks) == 50)
        #expect(GuideNavigation.row(from: 99, step: -1, count: 100, limit: 48, hasBlocks: hasBlocks) == nil)
    }

    @Test func aMoveFromOutsideTheRowsStillFindsTheNearestOne() {
        // From "nothing selected" (-1) a step down finds the first row with shows.
        #expect(GuideNavigation.row(from: -1, step: 1, count: 3, hasBlocks: { $0 == 2 }) == 2)
        #expect(GuideNavigation.row(from: 0, step: 0, count: 3, hasBlocks: { _ in true }) == nil)
        #expect(GuideNavigation.row(from: 0, step: 1, count: 0, hasBlocks: { _ in true }) == nil)
    }

    // MARK: Left and right

    @Test func rightGoesToTheNextBlockAndLeftToThePreviousOne() {
        let row = row
        let a = row[0].listing, b = row[1].listing, c = row[2].listing
        #expect(GuideNavigation.neighbor(in: row, of: a, toward: .right)?.listing == b)
        #expect(GuideNavigation.neighbor(in: row, of: b, toward: .right)?.listing == c)
        #expect(GuideNavigation.neighbor(in: row, of: c, toward: .right) == nil)
        #expect(GuideNavigation.neighbor(in: row, of: c, toward: .left)?.listing == b)
        #expect(GuideNavigation.neighbor(in: row, of: a, toward: .left) == nil)
    }

    @Test func aShowThatIsNotInTheRowHasNoNeighbors() {
        let row = blocks([T.listing("A", "21:00", "21:30")])
        let stranger = T.listing("Z", "22:00", "23:00")
        #expect(GuideNavigation.neighbor(in: row, of: stranger, toward: .left) == nil)
        #expect(GuideNavigation.neighbor(in: row, of: stranger, toward: .right) == nil)
    }

    @Test func aShowCutInTwoIsSteppedOverAsOne() {
        // "Long" runs 21:00 to 23:00; "Inset" starts inside it, so Long has a block on each side of Inset.
        let row = blocks([T.listing("Long", "21:00", "23:00"), T.listing("Inset", "21:30", "22:00")])
        #expect(row.map(\.listing.title) == ["Long", "Inset", "Long"])
        let long = row[0].listing, inset = row[1].listing
        // The move steps over both of Long's blocks, so from Long there is nothing further either way.
        #expect(GuideNavigation.neighbor(in: row, of: long, toward: .right) == nil)
        #expect(GuideNavigation.neighbor(in: row, of: long, toward: .left) == nil)
        #expect(GuideNavigation.neighbor(in: row, of: inset, toward: .right)?.listing == long)
        #expect(GuideNavigation.neighbor(in: row, of: inset, toward: .left)?.listing == long)
    }
}
