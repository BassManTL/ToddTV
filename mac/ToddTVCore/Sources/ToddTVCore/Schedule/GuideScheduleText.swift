import Foundation

/// One label of the grid's time header.
public struct GuideSlotLabel: Equatable, Sendable, Identifiable {
    /// The start of the slot it names.
    public let start: Date
    /// The time to show: "9:30" in a locale that uses AM and PM, "21:30" in one that doesn't. An
    /// anchor label keeps the AM or PM ("9:00 PM"), so the reader knows which half of the day it is.
    public let text: String
    /// Set on the first label and on every label whose slot starts a new day: the date to show beside it
    /// ("Wed, Jan 15"). `nil` on the others.
    public let dateText: String?

    public var id: Date { start }
    /// The first label, or one at a day boundary. The grid shows the date (and the AM or PM) here.
    public var isAnchor: Bool { dateText != nil }
}

/// The words and times the guide grid shows, written for a locale and a time zone. Pass both (a test
/// passes fixed ones); `.current` follows the viewer's settings, including a 12 or 24 hour clock.
///
/// Only the times depend on them; `status(of:now:)` and `channelSubtitle(listings:now:)` don't.
public struct GuideScheduleText: Sendable {
    public var locale: Locale
    public var timeZone: TimeZone

    public init(locale: Locale = .current, timeZone: TimeZone = .current) {
        self.locale = locale
        self.timeZone = timeZone
    }

    // MARK: Header

    /// The labels for the six slots of `window`. The first is an anchor, and so is any slot that starts a
    /// new day in `timeZone`.
    public func slotLabels(for window: GuideScheduleWindow) -> [GuideSlotLabel] {
        let calendar = self.calendar
        var previousStart: Date?
        return window.slotStarts.map { start in
            let startsDay = previousStart.map { calendar.startOfDay(for: $0) != calendar.startOfDay(for: start) } ?? true
            previousStart = start
            return GuideSlotLabel(
                start: start,
                text: startsDay ? start.formatted(fullTime) : compactTime(start),
                dateText: startsDay ? start.formatted(date) : nil)
        }
    }

    // MARK: Selected show

    /// The show's time span: "10:00–11:00 PM". The AM or PM is written once when both ends share it, and
    /// twice when they don't ("11:00 PM–1:00 AM"); a 24 hour clock has none ("22:00–23:00").
    public func timeSpan(of listing: ProgramListing) -> String {
        let start = (full: listing.start.formatted(fullTime), compact: compactTime(listing.start))
        let end = (full: listing.stop.formatted(fullTime), compact: compactTime(listing.stop))
        let separator = "\u{2013}"

        // Under 12 hours, the same AM or PM at both ends means the same half of the day.
        if listing.stop.timeIntervalSince(listing.start) < 12 * 3600,
           let startPeriod = Self.dayPeriod(full: start.full, compact: start.compact),
           startPeriod == Self.dayPeriod(full: end.full, compact: end.compact) {
            // "10:00 PM" puts it last, so it stays on the end; a locale that puts it first keeps it on the start.
            return start.full.hasPrefix(start.compact)
                ? start.compact + separator + end.full
                : start.full + separator + end.compact
        }
        return start.full + separator + end.full
    }

    /// Where the show stands against `now`: "On now · 47m elapsed", "Starts in 13 min" or "Ended".
    ///
    /// A show that has not started counts the minutes up: it starts in 1 min until it starts. From an hour
    /// it reads "Starts in 1h 05m", the way the elapsed time does.
    public static func status(of listing: ProgramListing, now: Date) -> String {
        switch GuideListingState(listing: listing, now: now) {
        case .onNow:
            let elapsed = ProgramGuideDisplay.elapsedText(minutes: Int64(now.timeIntervalSince(listing.start) / 60))
            return "On now \u{B7} \(elapsed)"
        case .upcoming:
            let minutes = Int64((listing.start.timeIntervalSince(now) / 60).rounded(.up))
            let wait = minutes < 60
                ? "\(minutes) min"
                : "\(minutes / 60)h \(minutes % 60 < 10 ? "0" : "")\(minutes % 60)m"
            return "Starts in \(wait)"
        case .past:
            return "Ended"
        }
    }

    // MARK: Channel list

    /// The line under a channel's name in the channel list: "Now · Midday News", or `nil` when nothing is
    /// on. The show is the one the guide panel calls "Now".
    public static func channelSubtitle(listings: [ProgramListing], now: Date) -> String? {
        ProgramGuideDisplay.currentListing(in: listings, now: now).map { "Now \u{B7} \($0.title)" }
    }

    // MARK: Formatting

    private var calendar: Calendar {
        var calendar = locale.calendar
        calendar.timeZone = timeZone
        return calendar
    }

    private var style: Date.FormatStyle {
        Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone)
    }

    /// The locale's own time: "9:30 PM" or "21:30".
    private var fullTime: Date.FormatStyle { style.hour().minute() }
    /// The same without the AM or PM.
    // Removing the period through .hour(amPM: .omitted) can change the hour cycle.
    // Keep the localized digits and punctuation from the full clock instead.
    func compactTime(_ date: Date) -> String {
        let clock = date.formatted(fullTime.attributed)
        return clock.runs.filter { $0.dateField != .amPM }
            .map { String(clock[$0.range].characters) }
            .joined().trimmingCharacters(in: .whitespaces)
    }
    private var date: Date.FormatStyle { style.weekday(.abbreviated).month(.abbreviated).day() }

    /// The AM or PM in `full` (what `compact` doesn't have), or `nil` for a clock without one.
    private static func dayPeriod(full: String, compact: String) -> String? {
        guard full != compact, full.contains(compact) else { return nil }
        let rest = full.replacingOccurrences(of: compact, with: "").trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? nil : rest
    }
}
