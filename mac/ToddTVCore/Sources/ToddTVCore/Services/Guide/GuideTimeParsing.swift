import Foundation

/// Date parsing for guide data, ported from `ProgramGuideService.cs`.
///
/// Everything here is calendar arithmetic on plain integers (proleptic Gregorian, UTC), so results
/// do not depend on the Mac's time zone or locale, and the accepted ranges match .NET's
/// `DateTimeOffset` (years 1 to 9999, offsets within ±14 hours).
enum GuideTimeParsing {
    /// `DateTimeOffset.FromUnixTimeSeconds` accepts this range.
    static let unixSecondsRange: ClosedRange<Int64> = -62_135_596_800...253_402_300_799

    // MARK: XMLTV

    /// Port of `TryParseXmlTvTime`: `yyyyMMddHHmmss`, optionally followed (after optional
    /// whitespace) by `Z`, `±hhmm` or `±hh:mm`. No suffix means UTC.
    static func parseXMLTV(_ value: String?) -> Date? {
        guard let value, !value.isBlank else { return nil }
        let text = Array(value.trimmed.utf16)
        guard text.count >= 14, text[0..<14].allSatisfy(isDigit) else { return nil }
        let suffix = Array(String(decoding: text[14...], as: UTF16.self).trimmed.utf16)

        var offsetMinutes = 0
        if suffix.isEmpty || (suffix.count == 1 && (suffix[0] == 0x5A || suffix[0] == 0x7A)) {
            // No suffix, or "Z".
        } else {
            var offset = suffix
            if offset.count == 5, isSign(offset[0]), offset[1...].allSatisfy(isDigit) {
                offset.insert(0x3A, at: 3)  // "+0100" -> "+01:00"
            }
            guard offset.count == 6, isSign(offset[0]), isDigit(offset[1]), isDigit(offset[2]),
                  offset[3] == 0x3A, isDigit(offset[4]), isDigit(offset[5]),
                  let parsed = signedMinutes(sign: offset[0], hours: number(offset[1...2]), minutes: number(offset[4...5]))
            else { return nil }
            offsetMinutes = parsed
        }

        return makeDate(
            year: number(text[0...3]), month: number(text[4...5]), day: number(text[6...7]),
            hour: number(text[8...9]), minute: number(text[10...11]), second: number(text[12...13]),
            fraction: 0, offsetMinutes: offsetMinutes)
    }

    // MARK: Xtream

    /// Port of the `ExplicitOffset` regex `(?:Z|[+-]\d{2}:?\d{2})$` (ignoring case). .NET's `$`
    /// also matches before one final newline.
    static func endsWithExplicitOffset(_ text: String) -> Bool {
        let units = Array(withoutOneTrailingNewline(text).utf16)
        guard let last = units.last else { return false }
        if last == 0x5A || last == 0x7A { return true }
        for length in [5, 6] where units.count >= length {
            let tail = Array(units.suffix(length))
            guard isSign(tail[0]), isDigit(tail[1]), isDigit(tail[2]) else { continue }
            if length == 6, tail[3] != 0x3A { continue }
            if isDigit(tail[length - 2]), isDigit(tail[length - 1]) { return true }
        }
        return false
    }

    /// The shapes of `DateTimeOffset.TryParse(text, CultureInfo.InvariantCulture, AllowWhiteSpaces)` that a
    /// server can plausibly send with an explicit offset, read culture-free (English month names, `AM` / `PM`,
    /// and the invariant culture's month-first `M/d/yyyy`):
    /// - a date: `yyyy-M-d`, `M/d/yyyy`, or `d MMM yyyy` with `Jan` or `January` in any letter case;
    /// - optionally a time `H:mm[:ss[.fraction]]` after `T` (ISO dates only) or spaces; after spaces it may
    ///   end in `AM` or `PM`, which .NET applies to hours 0 to 12 and accepts on later hours only as `PM`.
    ///   A date alone means midnight;
    /// - optional spaces, then `Z`, `±hh:mm` or `±hhmm`.
    ///
    /// Day and month may have one digit, as in .NET. .NET's other free-form shapes (day names, two-digit
    /// years, the month name first, no space around the month name) are not recognised.
    static func parseText(_ value: String) -> Date? {
        var reader = TextReader(bytes: Array(withoutOneTrailingNewline(value).utf8))
        reader.skipSpaces()
        let dateStart = reader.index
        var date = reader.isoDate()
        let isISODate = date != nil
        if date == nil {
            reader.index = dateStart
            date = reader.slashDate()
        }
        if date == nil {
            reader.index = dateStart
            date = reader.namedMonthDate()
        }
        guard let date else { return nil }

        var hour = 0, minute = 0, second = 0
        var fraction = 0.0
        let afterDate = reader.index
        reader.skipSpaces()
        if reader.atOffset {
            // A date on its own: midnight.
        } else {
            reader.index = afterDate
            let afterT = isISODate && (reader.accept(0x54) || reader.accept(0x74))
            if !afterT {
                guard reader.skipSpaces() else { return nil }
            }
            guard let time = reader.time() else { return nil }
            (hour, minute, second, fraction) = time
            let afterTime = reader.index
            reader.skipSpaces()
            if !afterT, let isPM = reader.dayPeriod() {
                if hour <= 12 {
                    hour = hour % 12 + (isPM ? 12 : 0)
                } else {
                    guard isPM else { return nil }
                }
            } else {
                reader.index = afterTime
            }
            reader.skipSpaces()
        }

        guard let offsetMinutes = reader.offset(), reader.isAtEnd else { return nil }
        return makeDate(
            year: date.year, month: date.month, day: date.day, hour: hour, minute: minute, second: second,
            fraction: fraction, offsetMinutes: offsetMinutes)
    }

    /// A cursor over ASCII text for `parseText`.
    private struct TextReader {
        let bytes: [UInt8]
        var index = 0

        var isAtEnd: Bool { index == bytes.count }

        /// At `Z`, `+` or `-`.
        var atOffset: Bool {
            guard index < bytes.count else { return false }
            return [0x5A, 0x7A, 0x2B, 0x2D].contains(bytes[index])
        }

        /// Skips white space; true when there was any.
        @discardableResult
        mutating func skipSpaces() -> Bool {
            let start = index
            while index < bytes.count, isSpace(bytes[index]) { index += 1 }
            return index > start
        }

        mutating func accept(_ byte: UInt8) -> Bool {
            guard index < bytes.count, bytes[index] == byte else { return false }
            index += 1
            return true
        }

        /// Between `range.lowerBound` and `range.upperBound` digits.
        mutating func digits(_ range: ClosedRange<Int>) -> Int? {
            var count = 0
            var result = 0
            while index < bytes.count, count < range.upperBound, let digit = asciiDigit(bytes[index]) {
                result = result * 10 + digit
                index += 1
                count += 1
            }
            return range.contains(count) ? result : nil
        }

        /// `yyyy-M-d`.
        mutating func isoDate() -> (year: Int, month: Int, day: Int)? {
            guard let year = digits(4...4), accept(0x2D), let month = digits(1...2), accept(0x2D),
                  let day = digits(1...2) else { return nil }
            return (year, month, day)
        }

        /// `M/d/yyyy`, the invariant culture's order.
        mutating func slashDate() -> (year: Int, month: Int, day: Int)? {
            guard let month = digits(1...2), accept(0x2F), let day = digits(1...2), accept(0x2F),
                  let year = digits(4...4) else { return nil }
            return (year, month, day)
        }

        /// `d MMM yyyy`, the month as an English name or its three-letter abbreviation.
        mutating func namedMonthDate() -> (year: Int, month: Int, day: Int)? {
            guard let day = digits(1...2), skipSpaces() else { return nil }
            let start = index
            while index < bytes.count, isLetter(bytes[index]) { index += 1 }
            let name = String(decoding: bytes[start..<index], as: UTF8.self).lowercased()
            guard let month = Self.monthNames.firstIndex(where: { $0 == name || (name.count == 3 && $0.hasPrefix(name)) }),
                  skipSpaces(), let year = digits(4...4) else { return nil }
            return (year, month + 1, day)
        }

        private static let monthNames = [
            "january", "february", "march", "april", "may", "june",
            "july", "august", "september", "october", "november", "december",
        ]

        /// `H:mm[:ss[.fraction]]`; the fraction may also follow a comma.
        mutating func time() -> (hour: Int, minute: Int, second: Int, fraction: Double)? {
            guard let hour = digits(1...2), accept(0x3A), let minute = digits(2...2) else { return nil }
            var second = 0
            var fraction = 0.0
            if accept(0x3A) {
                guard let parsedSecond = digits(2...2) else { return nil }
                second = parsedSecond
                if accept(0x2E) || accept(0x2C) {
                    var scale = 0.1
                    var count = 0
                    while index < bytes.count, let digit = asciiDigit(bytes[index]) {
                        if count < 7 { fraction += Double(digit) * scale }
                        scale /= 10
                        count += 1
                        index += 1
                    }
                    guard count > 0 else { return nil }
                }
            }
            return (hour, minute, second, fraction)
        }

        /// `AM` (false) or `PM` (true), in any letter case, as a whole word.
        mutating func dayPeriod() -> Bool? {
            guard index + 1 < bytes.count, bytes[index + 1] | 0x20 == 0x6D else { return nil }
            let isPM: Bool
            switch bytes[index] | 0x20 {
            case 0x61: isPM = false
            case 0x70: isPM = true
            default: return nil
            }
            guard index + 2 == bytes.count || !isLetter(bytes[index + 2]) else { return nil }
            index += 2
            return isPM
        }

        /// `Z`, `±hh:mm` or `±hhmm`, as minutes east of UTC.
        mutating func offset() -> Int? {
            guard index < bytes.count else { return nil }
            if bytes[index] == 0x5A || bytes[index] == 0x7A {
                index += 1
                return 0
            }
            let sign = UInt16(bytes[index])
            guard isSign(sign) else { return nil }
            index += 1
            guard let hours = digits(2...2) else { return nil }
            _ = accept(0x3A)
            guard let minutes = digits(2...2) else { return nil }
            return signedMinutes(sign: sign, hours: hours, minutes: minutes)
        }

        private func isLetter(_ byte: UInt8) -> Bool { (byte | 0x20) >= 0x61 && (byte | 0x20) <= 0x7A }
    }

    /// `long.TryParse(text, NumberStyles.Integer, CultureInfo.InvariantCulture)`: optional
    /// surrounding white space and a sign, then digits.
    static func parseInteger(_ text: String) -> Int64? {
        let whitespace = CharacterSet(charactersIn: " \t\n\u{0B}\u{0C}\r")
        let trimmed = text.trimmingCharacters(in: whitespace)
        guard trimmed.utf8.allSatisfy({ $0 == 0x2B || $0 == 0x2D || asciiDigit($0) != nil }) else { return nil }
        return Int64(trimmed)
    }

    // MARK: Calendar

    private static func makeDate(
        year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int,
        fraction: Double, offsetMinutes: Int
    ) -> Date? {
        guard (1...9999).contains(year), (1...12).contains(month),
              day >= 1, day <= daysInMonth(year: year, month: month),
              (0...23).contains(hour), (0...59).contains(minute), (0...59).contains(second)
        else { return nil }
        let local = daysFromCivil(year: year, month: month, day: day) * 86_400
            + Int64(hour * 3600 + minute * 60 + second)
        let utc = local - Int64(offsetMinutes * 60)
        guard unixSecondsRange.contains(utc) else { return nil }
        return Date(timeIntervalSince1970: Double(utc) + fraction)
    }

    private static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 2: return (year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)) ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    /// Days since 1970-01-01 for a proleptic Gregorian date (Howard Hinnant's algorithm).
    private static func daysFromCivil(year: Int, month: Int, day: Int) -> Int64 {
        let y = Int64(month <= 2 ? year - 1 : year)
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let shiftedMonth = Int64(month > 2 ? month - 3 : month + 9)
        let dayOfYear = (153 * shiftedMonth + 2) / 5 + Int64(day) - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    /// A UTC offset in minutes. .NET rejects offsets beyond ±14:00 and minutes above 59.
    private static func signedMinutes(sign: UInt16, hours: Int, minutes: Int) -> Int? {
        guard minutes <= 59 else { return nil }
        let total = hours * 60 + minutes
        guard total <= 14 * 60 else { return nil }
        return sign == 0x2D ? -total : total
    }

    // MARK: Characters

    private static func withoutOneTrailingNewline(_ text: String) -> String {
        text.hasSuffix("\n") ? String(text.dropLast()) : text
    }

    private static func isDigit(_ unit: UInt16) -> Bool { unit >= 0x30 && unit <= 0x39 }
    private static func isSign(_ unit: UInt16) -> Bool { unit == 0x2B || unit == 0x2D }
    private static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || (byte >= 0x09 && byte <= 0x0D) }

    private static func asciiDigit(_ byte: UInt8) -> Int? {
        byte >= 0x30 && byte <= 0x39 ? Int(byte - 0x30) : nil
    }

    private static func number(_ units: ArraySlice<UInt16>) -> Int {
        units.reduce(0) { $0 * 10 + Int($1 - 0x30) }
    }
}
