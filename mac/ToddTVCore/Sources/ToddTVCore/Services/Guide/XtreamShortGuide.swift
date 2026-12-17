import Foundation

/// Port of the Xtream half of `ProgramGuideService.cs`: reading a `get_short_epg` response.
enum XtreamShortGuide {
    /// Port of `ParseXtream`.
    static func parse(_ root: JSONValue, now: Date) -> [ProgramListing] {
        guard case .object = root, let listings = root["epg_listings"]?.arrayValue else { return [] }
        let earliest = now.addingTimeInterval(-XMLTVReader.pastWindow)
        let latest = now.addingTimeInterval(XMLTVReader.futureWindow)
        var result: [ProgramListing] = []
        for item in listings {
            guard case .object = item,
                  let start = readTime(item, unixKey: "start_timestamp", fallbackKey: "start"),
                  let stop = readTime(item, unixKey: "stop_timestamp", fallbackKey: "end"),
                  stop > start, stop > earliest, start < latest,
                  let rawTitle = scalar(item, "title")
            else { continue }
            let title = decodeTitle(rawTitle).trimmed
            if !title.isEmpty { result.append(ProgramListing(title: title, start: start, stop: stop)) }
        }
        return result.orderedAndDeduplicated()
    }

    /// Port of `TryReadTime`: the Unix-seconds property (a JSON integer or an integer string),
    /// or else the text property when it carries an explicit UTC offset.
    static func readTime(_ item: JSONValue, unixKey: String, fallbackKey: String) -> Date? {
        if let unix = item[unixKey] {
            let seconds: Int64?
            switch unix {
            case .number(let raw): seconds = Int64(raw)
            case .string(let text): seconds = GuideTimeParsing.parseInteger(text)
            default: seconds = nil
            }
            // A value outside .NET's range falls through to the text property, as the C# catch does.
            if let seconds, GuideTimeParsing.unixSecondsRange.contains(seconds) {
                return Date(timeIntervalSince1970: Double(seconds))
            }
        }
        guard let text = scalar(item, fallbackKey), GuideTimeParsing.endsWithExplicitOffset(text) else { return nil }
        return GuideTimeParsing.parseText(text)
    }

    /// The C# `TryScalar` of this file: a non-empty string, or a number's text. Booleans and
    /// everything else are not scalars here, unlike `JSONValue.scalarString`.
    static func scalar(_ item: JSONValue, _ key: String) -> String? {
        switch item[key] {
        case .string(let text)? where !text.isEmpty: return text
        case .number(let raw)? where !raw.isEmpty: return raw
        default: return nil
        }
    }

    /// Port of `DecodeTitle`. Some Xtream servers send titles as base64 or base64url. A value is
    /// decoded only when it is made of base64 characters, decodes to strictly valid UTF-8 without
    /// control characters (other than tab, CR, LF), and re-encodes to the same text; otherwise it
    /// is returned untouched.
    static func decodeTitle(_ value: String) -> String {
        let compact = String(String.UnicodeScalarView(value.unicodeScalars.filter { !$0.properties.isWhitespace }))
        // .NET's letter-or-digit test also lets non-ASCII letters through, but those fail to decode
        // below anyway, so "all ASCII base64 characters" is the same test.
        let units = Array(compact.utf16)
        guard units.count >= 4, units.allSatisfy(isBase64Character) else { return value }

        // base64url to base64, then pad to a multiple of four with '='.
        var normalized = units.map { unit -> UInt8 in
            switch unit {
            case 0x2D: return 0x2B  // '-' -> '+'
            case 0x5F: return 0x2F  // '_' -> '/'
            default: return UInt8(unit)
            }
        }
        normalized.append(contentsOf: [UInt8](repeating: 0x3D, count: (4 - normalized.count % 4) % 4))

        guard let bytes = decodeBase64(normalized),
              // Strict UTF-8: any invalid sequence makes the title "not base64 text".
              let decoded = strictUTF8(bytes), !decoded.isEmpty,
              !decoded.unicodeScalars.contains(where: isDisallowedControl)
        else { return value }

        // Reject non-canonical encodings (stray padding or non-zero trailing bits).
        let roundTrip = trimmingPadding(Array(Data(bytes).base64EncodedString().utf8))
        guard roundTrip == trimmingPadding(normalized) else { return value }
        return decoded
    }

    private static func isBase64Character(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x2B, 0x2F, 0x3D, 0x2D, 0x5F: return true
        default: return false
        }
    }

    private static func isDisallowedControl(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        guard value <= 0x1F || (0x7F...0x9F).contains(value) else { return false }
        return value != 0x09 && value != 0x0D && value != 0x0A
    }

    private static func trimmingPadding(_ text: [UInt8]) -> [UInt8] {
        var result = text
        while result.last == 0x3D { result.removeLast() }
        return result
    }

    /// `Convert.FromBase64String` for text that has no white space: only `=` may follow the
    /// data, at most two of them, and the total length is a multiple of four.
    private static func decodeBase64(_ text: [UInt8]) -> [UInt8]? {
        guard text.count % 4 == 0 else { return nil }
        let data = trimmingPadding(text)
        guard text.count - data.count <= 2, data.count % 4 != 1 else { return nil }
        var result: [UInt8] = []
        result.reserveCapacity(data.count * 3 / 4)
        var accumulator: UInt32 = 0
        var bits = 0
        for character in data {
            guard let value = base64Value(character) else { return nil }
            accumulator = (accumulator << 6) | UInt32(value)
            bits += 6
            if bits >= 8 {
                bits -= 8
                result.append(UInt8((accumulator >> UInt32(bits)) & 0xFF))
            }
        }
        return result
    }

    private static func base64Value(_ character: UInt8) -> Int? {
        switch character {
        case 0x41...0x5A: return Int(character) - 0x41
        case 0x61...0x7A: return Int(character) - 0x61 + 26
        case 0x30...0x39: return Int(character) - 0x30 + 52
        case 0x2B: return 62
        case 0x2F: return 63
        default: return nil
        }
    }

    /// `new UTF8Encoding(false, true).GetString`: invalid bytes fail instead of becoming U+FFFD.
    /// A byte order mark is kept as a character, as .NET keeps it.
    private static func strictUTF8(_ bytes: [UInt8]) -> String? {
        let decoded = String(decoding: bytes, as: UTF8.self)
        return decoded.utf8.elementsEqual(bytes) ? decoded : nil
    }
}
