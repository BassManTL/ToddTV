import Foundation

/// What a channel's row in the guide grid draws for one window: the one place that turns a row's state into
/// the blocks, or the message, that the row shows.
public enum GuideRowContent: Equatable, Sendable {
    /// The channel has a guide and its listings have not arrived.
    case loading
    /// The channel has no guide, or its load came back empty: "No guide info for this channel".
    case noGuide
    /// The channel has listings but none fall in the window: "No listings for this time". Xtream short guides
    /// cover only the show on now and the next few, so paging far from now often lands here.
    case noListings
    /// The blocks to draw, left to right. Never empty.
    case blocks([GuideRowBlock])

    public init(state: GuideRowState, window: GuideScheduleWindow, now: Date) {
        switch state {
        case .loading:
            self = .loading
        case .noGuide:
            self = .noGuide
        case .listings(let listings):
            let blocks = GuideRowLayout(listings: listings, window: window, now: now).blocks
            self = blocks.isEmpty ? .noListings : .blocks(blocks)
        }
    }

    /// The blocks, or none for every other case.
    public var blocks: [GuideRowBlock] {
        if case .blocks(let blocks) = self { return blocks }
        return []
    }
}

extension GuideRowBlock {
    /// How to dress the block: past, on now or upcoming.
    ///
    /// `state` treats a block cut off at a window edge as running on beyond it, which is right only while the
    /// now line is in the window. In a window wholly before or after now, a cut-off show is judged by its own
    /// times instead, so an earlier window's last block is not shown as on now unless that show really is.
    public func displayState(now: Date, windowHoldsNow: Bool) -> GuideListingState {
        windowHoldsNow ? state : GuideListingState(listing: listing, now: now)
    }
}

/// The show to select when the guide opens on a channel, or is asked to show what is on.
public enum GuideDefaultSelection {
    /// The show on now when the window holds the now line; otherwise (or when nothing is on) the first show
    /// in the window. `nil` when no show falls in the window.
    public static func listing(in listings: [ProgramListing], window: GuideScheduleWindow, now: Date) -> ProgramListing? {
        let blocks = GuideRowLayout(listings: listings, window: window, now: now).blocks
        let holdsNow = window.contains(now)
        let onNow = blocks.first { $0.displayState(now: now, windowHoldsNow: holdsNow) == .onNow }
        return (onNow ?? blocks.first)?.listing
    }
}
