import Foundation
@testable import ToddTVCore

/// Fixed times and zones for the schedule tests; nothing here reads the clock.
enum ScheduleTest {
    /// UTC-4 in winter, UTC-3 from 2025-03-09 02:00.
    static let halifax = TimeZone(identifier: "America/Halifax")!
    static let english = Locale(identifier: "en_US")
    static let british = Locale(identifier: "en_GB")

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = halifax
        return calendar
    }

    /// "21:47", "21:47:30" (on 2025-01-15) or "2025-01-16 00:30[:15]", in `zone`.
    static func at(_ text: String, in zone: TimeZone = halifax) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = text.split(separator: " ")
        let day = parts.count == 2 ? parts[0].split(separator: "-").compactMap { Int($0) } : [2025, 1, 15]
        let clock = (parts.last ?? "").split(separator: ":").compactMap { Int($0) }
        let components = DateComponents(
            year: day[0], month: day[1], day: day[2], hour: clock[0], minute: clock[1],
            second: clock.count > 2 ? clock[2] : 0)
        return calendar.date(from: components)!
    }

    static func listing(_ title: String, _ start: String, _ stop: String) -> ProgramListing {
        ProgramListing(title: title, start: at(start), stop: at(stop))
    }

    /// The wall-clock hour and minute of `date` in `zone`, as "H:mm".
    static func clock(_ date: Date, in zone: TimeZone = halifax) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%d:%02d", parts.hour!, parts.minute!)
    }

    /// Newer macOS puts a narrow no-break space before "PM"; compare with an ordinary one.
    static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{A0}", with: " ")
    }

    static func plain(_ text: String?) -> String? { text.map(plain) }
}
