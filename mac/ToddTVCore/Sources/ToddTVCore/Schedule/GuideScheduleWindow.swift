import Foundation

/// The stretch of time the TV Guide grid shows: three hours in six slots of 30 minutes.
///
/// A window is a plain value. The grid keeps one, replaces it with `earlier()` or `later()` for the
/// Earlier and Later buttons, and with `init(now:timeZone:)` for the Now button. It never changes by
/// itself as time passes, so the grid doesn't jump under the viewer; the now line moves instead.
public struct GuideScheduleWindow: Hashable, Sendable {
    public static let slotLength: TimeInterval = 30 * 60
    public static let slotCount = 6
    /// Three hours.
    public static let length: TimeInterval = slotLength * Double(slotCount)

    /// The left edge of the first slot.
    public let start: Date

    /// A window that starts exactly at `start`. Pass a half-hour boundary of the viewer's time zone, or
    /// the slots won't fall on :00 and :30.
    public init(start: Date) {
        self.start = start
    }

    /// The window the grid opens on, and the one the Now button returns to: `now` floored to the half hour
    /// in `timeZone`, minus 30 minutes, so the show that began a moment ago is still in view. At 9:47 that
    /// is 9:00 to 12:00.
    ///
    /// The half hour is the viewer's, so a zone whose offset is not a whole number of half hours (Nepal,
    /// +5:45) still gets slots on its own :00 and :30.
    public init(now: Date, timeZone: TimeZone = .current) {
        let offset = Double(timeZone.secondsFromGMT(for: now))
        let localSeconds = now.timeIntervalSince1970 + offset
        let flooredLocal = (localSeconds / Self.slotLength).rounded(.down) * Self.slotLength
        start = Date(timeIntervalSince1970: flooredLocal - offset - Self.slotLength)
    }

    /// The right edge of the last slot. The window holds `start` and everything before `end`.
    public var end: Date { start.addingTimeInterval(Self.length) }

    /// The start of each of the six slots.
    public var slotStarts: [Date] {
        (0..<Self.slotCount).map { start.addingTimeInterval(Double($0) * Self.slotLength) }
    }

    /// The window before this one, three hours back (the Earlier button).
    public func earlier() -> GuideScheduleWindow {
        GuideScheduleWindow(start: start.addingTimeInterval(-Self.length))
    }

    /// The window after this one, three hours on (the Later button).
    public func later() -> GuideScheduleWindow {
        GuideScheduleWindow(start: end)
    }

    public func contains(_ date: Date) -> Bool {
        date >= start && date < end
    }

    /// Where `date` falls across the window, 0 at the left edge and up to (not including) 1 at the right;
    /// `nil` when it is outside. The now line's position is `fraction(of: now)`.
    public func fraction(of date: Date) -> Double? {
        guard contains(date) else { return nil }
        return date.timeIntervalSince(start) / Self.length
    }
}
