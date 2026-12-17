import Foundation

/// What a channel's row in the guide shows before there is anything to draw.
public enum GuideRowState: Equatable, Sendable {
    /// The channel has a guide and its listings have not arrived.
    case loading
    /// The listings, ordered by start with duplicates removed. Never empty.
    case listings([ProgramListing])
    /// Nothing to show: the channel has no guide, or its load came back empty (the provider failed, or
    /// has nothing for this channel).
    case noGuide

    /// - Parameters:
    ///   - channel: the row's channel.
    ///   - loaded: its listings once loaded, or `nil` while they are not; typically
    ///     `ProgramGuideService.cachedListings(for:)` or the result of `listings(for:)`.
    public init(channel: Channel, loaded: [ProgramListing]?) {
        guard channel.guide != nil else {
            self = .noGuide
            return
        }
        switch loaded {
        case nil: self = .loading
        case let listings? where listings.isEmpty: self = .noGuide
        case let listings?: self = .listings(listings)
        }
    }

    /// The listings to lay out; empty while loading or when there is no guide.
    public var listings: [ProgramListing] {
        if case .listings(let listings) = self { return listings }
        return []
    }
}
