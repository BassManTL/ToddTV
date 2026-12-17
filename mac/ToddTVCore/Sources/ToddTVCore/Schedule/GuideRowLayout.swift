import Foundation

/// One show's block in a channel's row of the guide grid. Positions are fractions of the window's width.
public struct GuideRowBlock: Equatable, Sendable, Identifiable {
    public struct ID: Hashable, Sendable {
        public let listing: ProgramListing
        /// 0 for the first block of a listing; 1 or more only when another listing that starts inside it
        /// splits it (see `GuideRowLayout`).
        public let piece: Int
    }

    /// The show. `listing.start` and `listing.stop` are its real times, not where the block is drawn.
    public let listing: ProgramListing
    /// The left edge, 0 at the window's left edge and below 1.
    public let startFraction: Double
    /// The width, above 0. `startFraction + widthFraction` is at most 1.
    public let widthFraction: Double
    /// The show began before the window: the block is cut off at the left edge.
    public let isStartClipped: Bool
    /// The show ends after the window: the block is cut off at the right edge.
    public let isEndClipped: Bool
    /// Past, on now or upcoming, judged by the part of the show that is drawn: a block that lies wholly
    /// before the now line is past even if its listing runs on under a later one, and a block cut off at a
    /// window edge counts as running on beyond it. So at most one block is on now, and when the now line
    /// is in the window it is the block that holds the line.
    public let state: GuideListingState
    let piece: Int

    public var id: ID { ID(listing: listing, piece: piece) }
    public var endFraction: Double { startFraction + widthFraction }
}

/// The blocks to draw in one channel's row for a window, and where the now line goes.
///
/// A row is one lane, so two listings can't both be drawn where they overlap. The rule, which keeps the
/// grid in step with the guide panel's "Now" (`ProgramGuideDisplay`): at every moment the block shows the
/// listing that is on then and started most recently; when two started together, the one that sorts first
/// (by stop, then title) wins. So a listing that starts inside another takes over from its start, and
/// the earlier one carries on after it if it is still on (as a second block of the same listing, with
/// `id.piece` 1). A drawn block can therefore be narrower than its listing's span.
///
/// Also:
/// - Listings that end at or before the window's start, or start at or after its end, are dropped.
/// - A listing with no length (or a stop before its start) is dropped.
/// - Duplicates (same start, stop and title) count once, and the order of the input doesn't matter.
/// - Parts of the window that no listing covers have no block.
/// - Blocks come back left to right and never overlap.
public struct GuideRowLayout: Equatable, Sendable {
    public let blocks: [GuideRowBlock]
    /// Where the now line goes, as a fraction of the window's width; `nil` when now is outside the window.
    /// It is the same for every row.
    public let nowFraction: Double?

    public init(listings: [ProgramListing], window: GuideScheduleWindow, now: Date) {
        nowFraction = window.fraction(of: now)

        let candidates = listings
            .filter { $0.stop > $0.start && $0.stop > window.start && $0.start < window.end }
            .orderedAndDeduplicated()

        // Every moment at which the shown listing can change, inside the window.
        var edges: Set<Date> = [window.start, window.end]
        for listing in candidates {
            edges.insert(max(listing.start, window.start))
            edges.insert(min(listing.stop, window.end))
        }
        let times = edges.sorted()

        var runs: [(index: Int, from: Date, to: Date)] = []
        for (from, to) in zip(times, times.dropFirst()) {
            guard let index = Self.shown(among: candidates, at: from) else { continue }
            if let last = runs.last, last.index == index, last.to == from {
                runs[runs.count - 1].to = to
            } else {
                runs.append((index, from, to))
            }
        }

        var pieces: [Int: Int] = [:]
        blocks = runs.map { run in
            let listing = candidates[run.index]
            let piece = pieces[run.index, default: 0]
            pieces[run.index] = piece + 1
            let isStartClipped = run.from == window.start && listing.start < window.start
            let isEndClipped = run.to == window.end && listing.stop > window.end
            let state: GuideListingState
            if !isEndClipped && run.to <= now {
                state = .past
            } else if !isStartClipped && run.from > now {
                state = .upcoming
            } else {
                state = .onNow
            }
            return GuideRowBlock(
                listing: listing,
                startFraction: run.from.timeIntervalSince(window.start) / GuideScheduleWindow.length,
                widthFraction: run.to.timeIntervalSince(run.from) / GuideScheduleWindow.length,
                isStartClipped: isStartClipped,
                isEndClipped: isEndClipped,
                state: state,
                piece: piece)
        }
    }

    /// The index of the listing a block shows at `time`: the one on then that started most recently, the
    /// first of them when several started together. `candidates` is in start, stop, title order.
    private static func shown(among candidates: [ProgramListing], at time: Date) -> Int? {
        var best: Int?
        for (index, listing) in candidates.enumerated() where listing.isOnNow(at: time) {
            if let current = best, listing.start <= candidates[current].start { continue }
            best = index
        }
        return best
    }
}
