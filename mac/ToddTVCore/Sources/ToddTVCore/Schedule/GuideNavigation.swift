import Foundation

/// Moving the selection around the grid with the arrow keys. Pure rules; the grid applies them.
public enum GuideNavigation {
    public enum Direction: Sendable {
        case left
        case right
    }

    /// The point in time a vertical move keeps: the left edge of the selected block. Moving up or down picks
    /// the show on at that moment in the next row, and moving back returns to where it started.
    public static func anchor(of block: GuideRowBlock) -> Double {
        block.startFraction
    }

    /// The block of a row to select for a vertical move: the one that holds `anchor` (a fraction of the
    /// window), or the nearest one when the anchor falls in a gap. `nil` for a row with no blocks.
    public static func block(in blocks: [GuideRowBlock], at anchor: Double) -> GuideRowBlock? {
        if let holding = blocks.first(where: { $0.startFraction <= anchor && anchor < $0.endFraction }) { return holding }
        func distance(_ block: GuideRowBlock) -> Double {
            anchor < block.startFraction ? block.startFraction - anchor : anchor - block.endFraction
        }
        // `min(by:)` keeps the first of equal distances, so a tie goes to the left.
        return blocks.min { distance($0) < distance($1) }
    }

    /// The block to select after `listing` when the left or right arrow is pressed, or `nil` at the end of
    /// the row. A show another show cut in two has two blocks; the move steps over both.
    public static func neighbor(in blocks: [GuideRowBlock], of listing: ProgramListing, toward direction: Direction) -> GuideRowBlock? {
        switch direction {
        case .left:
            guard let first = blocks.firstIndex(where: { $0.listing == listing }), first > 0 else { return nil }
            return blocks[first - 1]
        case .right:
            guard let last = blocks.lastIndex(where: { $0.listing == listing }), last + 1 < blocks.count else { return nil }
            return blocks[last + 1]
        }
    }

    /// The row a vertical move goes to: the nearest one in the direction of `step` (1 down, -1 up) that
    /// `hasBlocks`, skipping rows with a message instead of shows. `nil` when there is none within `limit`
    /// rows, so a key press in a catalog of 30,000 channels with no guide does not look through all of them.
    public static func row(from row: Int, step: Int, count: Int, limit: Int = 100, hasBlocks: (Int) -> Bool) -> Int? {
        guard step != 0 else { return nil }
        var candidate = row + step
        var looked = 0
        while candidate >= 0 && candidate < count && looked < limit {
            if hasBlocks(candidate) { return candidate }
            candidate += step
            looked += 1
        }
        return nil
    }
}
