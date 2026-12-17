import Foundation

/// Where a listing stands against the clock. Uses the rule of the guide panel (`ProgramGuideDisplay`):
/// a listing is on from its start up to, but not including, its stop.
public enum GuideListingState: Equatable, Sendable {
    /// It ended at or before now. A listing with no length that has begun counts as past.
    case past
    case onNow
    case upcoming

    public init(listing: ProgramListing, now: Date) {
        if listing.isOnNow(at: now) {
            self = .onNow
        } else if listing.start > now {
            self = .upcoming
        } else {
            self = .past
        }
    }
}
