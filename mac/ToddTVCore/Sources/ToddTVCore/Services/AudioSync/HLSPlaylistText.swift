import Foundation

/// A `NAME=value` pair from an HLS tag, with where its value sits in the line so it can be replaced in place.
struct HLSAttribute {
    let name: String
    /// The value without its quotes.
    let value: String
    /// The range of `value` inside the line (inside the quotes, when there are any).
    let valueRange: Range<String.Index>
    let isQuoted: Bool
}

/// Just enough HLS text handling for the A/V sync probe and proxy. Not a general playlist parser.
enum HLSPlaylistText {
    /// Splits on CRLF, LF or a lone CR.
    static func lines(_ text: String) -> [String] {
        lines(text, atMost: .max) ?? []
    }

    /// Splits like `lines(_:)`, giving up (`nil`) as soon as there would be more than `maximumCount` lines.
    static func lines(_ text: String, atMost maximumCount: Int) -> [String]? {
        var lines: [String] = []
        var current = ""
        var previousWasCR = false
        for character in text.unicodeScalars {
            switch character {
            case "\r":
                guard lines.count < maximumCount else { return nil }
                lines.append(current)
                current = ""
                previousWasCR = true
            case "\n":
                if previousWasCR {
                    previousWasCR = false
                } else {
                    guard lines.count < maximumCount else { return nil }
                    lines.append(current)
                    current = ""
                }
            default:
                previousWasCR = false
                current.unicodeScalars.append(character)
            }
        }
        if !current.isEmpty {
            guard lines.count < maximumCount else { return nil }
            lines.append(current)
        }
        return lines
    }

    /// The playlist as text: UTF-8 (a leading BOM is dropped), else Latin-1. `nil` unless the first
    /// non-blank line is `#EXTM3U`.
    static func decode(_ data: Data) -> String? {
        var bytes = data
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes = bytes.dropFirst(3) }
        guard let text = String(data: bytes, encoding: .utf8) ?? String(data: bytes, encoding: .isoLatin1) else {
            return nil
        }
        guard let first = firstNonBlankLine(of: text), first.trimmed.hasPrefix("#EXTM3U") else {
            return nil
        }
        return text
    }

    /// The first line holding more than white space, found without splitting the rest of the text.
    private static func firstNonBlankLine(of text: String) -> String? {
        var current = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if scalar == "\r" || scalar == "\n" {
                let line = String(current)
                if !line.isBlank { return line }
                current = String.UnicodeScalarView()
            } else {
                current.append(scalar)
            }
        }
        let line = String(current)
        return line.isBlank ? nil : line
    }

    /// `#EXT-X-KEY` from `#EXT-X-KEY:METHOD=NONE`. Comparing whole names keeps `#EXT-X-MEDIA` apart from
    /// `#EXT-X-MEDIA-SEQUENCE`. Not a tag at all (a URI line, a plain comment): `nil`.
    static func tagName(of line: String) -> String? {
        let trimmed = line.trimmed
        guard trimmed.hasPrefix("#EXT") else { return nil }
        if let colon = trimmed.firstIndex(of: ":") { return String(trimmed[..<colon]) }
        return trimmed
    }

    /// Master playlists list variants with `#EXT-X-STREAM-INF`.
    static func isMaster(_ lines: [String]) -> Bool {
        lines.contains { tagName(of: $0) == "#EXT-X-STREAM-INF" }
    }

    /// The URI line after the first `#EXT-X-STREAM-INF`.
    static func firstVariantReference(_ lines: [String]) -> String? {
        var afterStreamInf = false
        for line in lines {
            let trimmed = line.trimmed
            if tagName(of: trimmed) == "#EXT-X-STREAM-INF" {
                afterStreamInf = true
            } else if afterStreamInf, !trimmed.isEmpty, !trimmed.hasPrefix("#") {
                return trimmed
            }
        }
        return nil
    }

    /// The attributes of a tag line such as `#EXT-X-KEY:METHOD=AES-128,URI="key.bin"`.
    static func attributes(of line: String) -> [HLSAttribute] {
        guard let colon = line.firstIndex(of: ":") else { return [] }
        var attributes: [HLSAttribute] = []
        var index = line.index(after: colon)
        while index < line.endIndex {
            while index < line.endIndex, line[index] == "," || line[index] == " " || line[index] == "\t" {
                index = line.index(after: index)
            }
            guard index < line.endIndex else { break }
            guard let equals = line[index...].firstIndex(of: "=") else { break }
            let name = String(line[index..<equals]).trimmed
            index = line.index(after: equals)
            if index < line.endIndex, line[index] == "\"" {
                let start = line.index(after: index)
                let end = line[start...].firstIndex(of: "\"") ?? line.endIndex
                attributes.append(HLSAttribute(
                    name: name, value: String(line[start..<end]), valueRange: start..<end, isQuoted: true))
                index = end < line.endIndex ? line.index(after: end) : end
            } else {
                let end = line[index...].firstIndex(of: ",") ?? line.endIndex
                attributes.append(HLSAttribute(
                    name: name, value: String(line[index..<end]), valueRange: index..<end, isQuoted: false))
                index = end
            }
        }
        return attributes
    }

    /// Resolves a playlist reference against the playlist's own (post-redirect) URL.
    static func resolve(_ reference: String, against base: URL) -> URL? {
        guard !reference.isEmpty, let url = URL(string: reference, relativeTo: base) else { return nil }
        return url.absoluteURL
    }

    /// `true` when `reference` already names a scheme, so it needs no resolving.
    static func isAbsolute(_ reference: String) -> Bool {
        URL(string: reference)?.scheme != nil
    }

    /// Whether a media playlist can be patched: a `.ts` segment, no byte ranges, no encryption.
    static func isPatchableMediaPlaylist(_ lines: [String], baseURL: URL) -> Bool {
        var hasTransportStreamSegment = false
        for line in lines {
            let trimmed = line.trimmed
            let tag = tagName(of: trimmed)
            if tag == "#EXT-X-BYTERANGE" { return false }
            if tag == "#EXT-X-KEY" {
                let method = attributes(of: trimmed).first { $0.name == "METHOD" }?.value
                if method != "NONE" { return false }
            } else if !trimmed.isEmpty, !trimmed.hasPrefix("#"),
                      let url = resolve(trimmed, against: baseURL), url.pathEndsInTransportStream {
                hasTransportStreamSegment = true
            }
        }
        return hasTransportStreamSegment
    }
}
