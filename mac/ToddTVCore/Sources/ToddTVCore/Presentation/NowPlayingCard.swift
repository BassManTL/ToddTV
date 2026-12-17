import Foundation

/// The words and the progress bar of the now-playing card, worked out from a channel's guide listings.
public struct NowPlayingCardContent: Equatable, Sendable {
    /// The title of the programme on now.
    public var nowTitle: String?
    /// "12m elapsed" or "1h 05m elapsed".
    public var elapsedText: String?
    /// How far through the programme on now it is, 0 to 1.
    public var progress: Double?
    /// The short local start time of the next programme, such as "3:05 PM".
    public var nextTime: String?
    public var nextTitle: String?

    public init(
        nowTitle: String? = nil, elapsedText: String? = nil, progress: Double? = nil,
        nextTime: String? = nil, nextTitle: String? = nil
    ) {
        self.nowTitle = nowTitle
        self.elapsedText = elapsedText
        self.progress = progress
        self.nextTime = nextTime
        self.nextTitle = nextTitle
    }

    /// What the card shows for a channel with no guide data.
    public static let none = NowPlayingCardContent()

    public static let noGuideText = "No guide info for this channel"
    /// A guide that has the next programme but nothing on now.
    public static let nothingNowText = "Nothing on now"
    public static let noNextText = "No guide info"

    /// "Now" in the accent colour.
    public static let nowLabel = "Now"

    /// The rest of the first line, after "Now": " · Midday News · 30m elapsed". With nothing on now, the whole
    /// line: "Nothing on now" when a next programme is known, otherwise the no-guide text.
    public var nowRest: String {
        guard let nowTitle else { return nextTitle == nil ? Self.noGuideText : Self.nothingNowText }
        return [" · \(nowTitle)", elapsedText].compactMap { $0 }.joined(separator: " · ")
    }

    /// Whether the first line starts with the accent-coloured "Now".
    public var hasNow: Bool { nowTitle != nil }

    /// "Next · 3:05 PM", or "Next" with no next programme.
    public var nextHeading: String {
        nextTime.map { "Next · \($0)" } ?? "Next"
    }

    /// The next programme's title, or "No guide info".
    public var nextLine: String { nextTitle ?? Self.noNextText }

    /// The card for `listings` at `now`, or nil when no listing is on now or still to come (the same rule as the
    /// old now/next header: `ProgramGuideDisplay.make`).
    public static func make(
        listings: [ProgramListing], now: Date, timeZone: TimeZone = .current, locale: Locale = .current
    ) -> NowPlayingCardContent? {
        guard let display = ProgramGuideDisplay.make(listings: listings, now: now, timeZone: timeZone, locale: locale)
        else { return nil }
        let selection = ProgramSelection(listings: listings, now: now)

        var content = NowPlayingCardContent()
        content.nowTitle = display.nowTitle
        content.elapsedText = display.elapsedText
        if let current = selection.current {
            let length = current.stop.timeIntervalSince(current.start)
            if length > 0 {
                content.progress = min(max(now.timeIntervalSince(current.start) / length, 0), 1)
            }
        }
        content.nextTitle = display.nextTitle
        if let next = selection.next {
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.timeZone = timeZone
            formatter.dateStyle = .none
            formatter.timeStyle = .short
            content.nextTime = formatter.string(from: next.start)
        }
        return content
    }
}

/// The listing on now and the one that follows, picked the way `ProgramGuideDisplay.make` picks them.
struct ProgramSelection {
    var current: ProgramListing?
    var next: ProgramListing?

    init(listings: [ProgramListing], now: Date) {
        for listing in listings {
            if listing.start <= now && listing.stop > now {
                if let best = current, listing.start <= best.start { continue }
                current = listing
            } else if listing.start > now {
                if let best = next, listing.start >= best.start { continue }
                next = listing
            }
        }
    }
}
