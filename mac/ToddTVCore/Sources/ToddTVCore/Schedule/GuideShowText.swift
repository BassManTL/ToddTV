import Foundation

/// The words for one show in the grid's detail strip and for VoiceOver.
public struct GuideShowDetails: Equatable, Sendable {
    public let title: String
    public let channelName: String
    /// "10:00–11:00 PM".
    public let timeSpan: String
    /// "On now · 47m elapsed", "Starts in 13 min" or "Ended".
    public let status: String

    /// "3ABN Kids · 9:30–10:30 AM · On now · 17m elapsed": what the strip shows under the title.
    public var summary: String { "\(channelName) · \(timeSpan) · \(status)" }

    /// What a block says to VoiceOver: "Story Time, 3ABN Kids, 9:30–10:30 AM, On now, 17m elapsed". The middle
    /// dot in the status becomes a comma so it is not read out as a symbol.
    public var accessibilityLabel: String {
        let spokenStatus = status.replacingOccurrences(of: " \u{B7} ", with: ", ")
        return "\(title), \(channelName), \(timeSpan), \(spokenStatus)"
    }
}

extension GuideScheduleText {
    /// The detail strip's words for `listing` on `channelName`, as of `now`.
    public func details(of listing: ProgramListing, channelName: String, now: Date) -> GuideShowDetails {
        GuideShowDetails(
            title: listing.title, channelName: channelName,
            timeSpan: timeSpan(of: listing), status: Self.status(of: listing, now: now))
    }

    /// The start time under a show's title in its block: "9:30" in a clock with AM and PM (the header says
    /// which half of the day), "21:30" in one without.
    public func blockTime(of listing: ProgramListing) -> String {
        listing.start.formatted(compactTime)
    }

    /// The text of the now line's pill, in the same style as the block times: "9:47".
    public func nowPillText(at now: Date) -> String {
        now.formatted(compactTime)
    }

    /// The date control's text: "Today · Sat, Dec 12", "Tomorrow · Sun, Dec 13", "Yesterday · Fri, Dec 11", or
    /// just "Mon, Dec 14" further away. It names the day the window starts on.
    public func dayLabel(for window: GuideScheduleWindow, now: Date) -> String {
        let calendar = calendar
        let day = window.start.formatted(dateStyle)
        let distance = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: window.start)).day ?? 0
        switch distance {
        case 0: return "Today \u{B7} \(day)"
        case 1: return "Tomorrow \u{B7} \(day)"
        case -1: return "Yesterday \u{B7} \(day)"
        default: return day
        }
    }

    // The formats below repeat the private ones in `GuideScheduleText`, from its public locale and time zone.

    private var calendar: Calendar {
        var calendar = locale.calendar
        calendar.timeZone = timeZone
        return calendar
    }

    private var style: Date.FormatStyle {
        Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone)
    }

    private var compactTime: Date.FormatStyle { style.hour(.defaultDigits(amPM: .omitted)).minute() }
    private var dateStyle: Date.FormatStyle { style.weekday(.abbreviated).month(.abbreviated).day() }
}
