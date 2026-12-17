import Foundation

/// How the window runs the guide clock. From `MainWindow.xaml.cs`.
public enum ProgramGuideTiming {
    /// The guide clock ticks this often (`_guideClock.Interval`).
    public static let tickInterval: TimeInterval = 30
    /// A tick fetches the listings again once this long has passed since the last fetch.
    public static let refetchInterval: TimeInterval = 4 * 60

    /// The refetch rule of `GuideClock_Tick`. `lastFetch` is `nil` before the first fetch, which
    /// always counts as due. The window also requires that no fetch is already running and that a
    /// channel is active.
    public static func isRefetchDue(lastFetch: Date?, now: Date) -> Bool {
        guard let lastFetch else { return true }
        return now.timeIntervalSince(lastFetch) >= refetchInterval
    }
}

/// What the guide panel shows. A `nil` text means that row is hidden.
public struct ProgramGuideDisplayState: Equatable, Sendable {
    /// "Now: <title>".
    public var nowText: String?
    /// The current programme's title, for the tooltip.
    public var nowTitle: String?
    /// "12m elapsed" or "1h 05m elapsed". Present whenever `nowText` is.
    public var elapsedText: String?
    /// "Next <short local time>: <title>".
    public var nextText: String?
    /// The next programme's title, for the tooltip.
    public var nextTitle: String?

    public init(
        nowText: String? = nil, nowTitle: String? = nil, elapsedText: String? = nil,
        nextText: String? = nil, nextTitle: String? = nil
    ) {
        self.nowText = nowText
        self.nowTitle = nowTitle
        self.elapsedText = elapsedText
        self.nextText = nextText
        self.nextTitle = nextTitle
    }
}

/// Port of the text and selection logic of `UpdateProgramGuideDisplay`.
public enum ProgramGuideDisplay {
    /// The panel's content at `now`, or `nil` when it should be hidden (no listing is on now or
    /// still to come). "Now" is the listing that started most recently and has not ended; "next"
    /// is the listing that starts soonest after `now`.
    /// - Parameters:
    ///   - timeZone: the zone the next programme's start time is shown in (`ToLocalTime()`).
    ///   - locale: sets the short time format (`:t`), such as "3:05 PM" or "15:05".
    public static func make(
        listings: [ProgramListing],
        now: Date,
        timeZone: TimeZone = .current,
        locale: Locale = .current
    ) -> ProgramGuideDisplayState? {
        let current = currentListing(in: listings, now: now)
        let next = nextListing(in: listings, now: now)
        guard current != nil || next != nil else { return nil }

        var state = ProgramGuideDisplayState()
        if let current {
            state.nowText = "Now: \(current.title)"
            state.nowTitle = current.title
            state.elapsedText = elapsedText(minutes: Int64(now.timeIntervalSince(current.start) / 60))
        }
        if let next {
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.timeZone = timeZone
            formatter.dateStyle = .none
            formatter.timeStyle = .short
            state.nextText = "Next \(formatter.string(from: next.start)): \(next.title)"
            state.nextTitle = next.title
        }
        return state
    }

    /// The listing on now: of those that have started and not ended, the one that started most recently.
    /// Ties keep the first listing, like `OrderByDescending(...).FirstOrDefault()`. The schedule grid and
    /// the channel list pick "now" through this too, so they never disagree with the panel.
    static func currentListing(in listings: [ProgramListing], now: Date) -> ProgramListing? {
        var current: ProgramListing?
        for listing in listings where listing.isOnNow(at: now) {
            if let best = current, listing.start <= best.start { continue }
            current = listing
        }
        return current
    }

    /// The listing that starts soonest after `now`; ties keep the first.
    static func nextListing(in listings: [ProgramListing], now: Date) -> ProgramListing? {
        var next: ProgramListing?
        for listing in listings where listing.start > now {
            if let best = next, listing.start >= best.start { continue }
            next = listing
        }
        return next
    }

    /// "12m elapsed" or "1h 05m elapsed".
    static func elapsedText(minutes: Int64) -> String {
        guard minutes >= 60 else { return "\(minutes)m elapsed" }
        let remainder = minutes % 60
        return "\(minutes / 60)h \(remainder < 10 ? "0" : "")\(remainder)m elapsed"
    }
}

extension ProgramListing {
    /// Started and not ended: `start <= now < stop`. A listing that ends exactly now is over, and one
    /// that starts exactly now is on.
    func isOnNow(at now: Date) -> Bool {
        start <= now && stop > now
    }
}
