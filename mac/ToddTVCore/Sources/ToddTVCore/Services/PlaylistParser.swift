import Foundation

/// Where the Windows code throws `InvalidDataException`: the data was readable but is not what
/// the caller needs (an HTML page instead of a playlist, a local HLS media playlist, an empty
/// catalog). The text is fixed wording and never contains a URL or a credential.
public struct InvalidDataError: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String

    public init(_ message: String = "The data is invalid.") {
        self.message = message
    }

    public var description: String { message }
}

/// Parses M3U/M3U8 channel catalogs. Port of `Services/PlaylistParser.cs`.
public enum PlaylistParser {
    static let uncategorized = "Uncategorized"

    /// Port of `Parse`. Throws `InvalidDataError` when the content is an HTML page.
    ///
    /// Relative stream addresses resolve against `baseURL`, and only when the content declares
    /// itself a playlist (`#EXTM3U` or `#EXTINF:` appears somewhere), so an arbitrary text file
    /// with bare words is not read as channels.
    public static func parse(_ content: String, baseURL: URL? = nil) throws -> [Channel] {
        if content.containsIgnoringCase("<html") || content.containsIgnoringCase("<!doctype html") {
            throw InvalidDataError("The response was not a playlist.")
        }
        let relativeAllowed = content.containsIgnoringCase("#EXTM3U") || content.containsIgnoringCase("#EXTINF:")
        let guideURLs = declaredGuideURLs(in: content)

        var result: [Channel] = []
        var name: String?
        var logo: String?
        var userAgent: String?
        var referrer: String?
        var guideID: String?
        var group = uncategorized

        for rawLine in lines(of: content) {
            let line = rawLine.trimmed
            if line.isEmpty { continue }

            if hasPrefixIgnoringASCIICase(line, "#EXTINF:") {
                let scalars = Array(line.unicodeScalars)
                let comma = titleComma(in: scalars)
                name = comma.map { string(scalars[($0 + 1)...]).trimmed }
                let attributes = comma.map { string(scalars[..<$0]) } ?? line
                group = attribute(attributes, "group-title") ?? uncategorized
                logo = attribute(attributes, "tvg-logo")
                guideID = attribute(attributes, "tvg-id")
                continue
            }
            if hasPrefixIgnoringASCIICase(line, "#EXTVLCOPT:http-user-agent=") {
                userAgent = header(line)
                continue
            }
            if hasPrefixIgnoringASCIICase(line, "#EXTVLCOPT:http-referrer=") {
                referrer = header(line)
                continue
            }
            if line.hasPrefix("#") { continue }

            if let url = streamURL(for: line, baseURL: baseURL, relativeAllowed: relativeAllowed) {
                var guide: ProgramGuideRoute?
                if let guideID, !guideID.isBlank, !guideURLs.isEmpty {
                    guide = .xmlTV(channelID: guideID.trimmed, sourceURLs: guideURLs)
                }
                result.append(Channel(
                    name: name ?? friendlyName(for: url),
                    group: group,
                    streamURL: url,
                    logo: logo,
                    userAgent: userAgent,
                    referrer: referrer,
                    guide: guide))
            }
            name = nil
            logo = nil
            userAgent = nil
            referrer = nil
            guideID = nil
            group = uncategorized
        }
        return result
    }

    /// Port of `IsHlsManifest`: an HLS media or master playlist, which is one stream, not a catalog.
    public static func isHLSManifest(_ text: String) -> Bool {
        text.containsIgnoringCase("#EXT-X-STREAM-INF") || text.containsIgnoringCase("#EXT-X-TARGETDURATION")
    }

    // MARK: - Lines

    /// .NET `content.Replace("\r", "").Split('\n')`. Works on Unicode scalars so a following
    /// combining mark can never glue itself to the line break.
    private static func lines(of content: String) -> [String] {
        let withoutCR = content.replacingOccurrences(of: "\r", with: "")
        return withoutCR.unicodeScalars
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { String(Substring($0)) }
    }

    private static func string(_ scalars: some Sequence<Unicode.Scalar>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    /// `StartsWith(prefix, StringComparison.OrdinalIgnoreCase)` for an ASCII prefix.
    private static func hasPrefixIgnoringASCIICase(_ text: String, _ prefix: String) -> Bool {
        var textBytes = text.utf8.makeIterator()
        for expected in prefix.utf8 {
            guard let actual = textBytes.next(), asciiLowercased(actual) == asciiLowercased(expected) else { return false }
        }
        return true
    }

    private static func asciiLowercased(_ byte: UInt8) -> UInt8 {
        (byte >= 0x41 && byte <= 0x5A) ? byte + 0x20 : byte
    }

    // MARK: - Titles, headers, attributes

    /// Port of `TitleComma`: the first comma outside double quotes ends the attributes.
    private static func titleComma(in scalars: [Unicode.Scalar]) -> Int? {
        var quoted = false
        for (index, scalar) in scalars.enumerated() {
            if scalar == "\"" {
                quoted.toggle()
            } else if scalar == "," && !quoted {
                return index
            }
        }
        return nil
    }

    /// Port of `Header`: the value after the first `=`. A value holding a line break is dropped.
    /// (`parse` splits on line breaks first, so only a direct call can pass one in.)
    static func header(_ line: String) -> String? {
        let start = line.firstIndex(of: "=").map { line.index(after: $0) } ?? line.startIndex
        let value = String(line[start...]).trimmed
        return value.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\r\n" }) ? nil : value
    }

    /// Port of `Attribute`: the value of the first attribute named `key` (any letter case).
    /// An attribute written with an empty value returns an empty string, not nil.
    private static func attribute(_ text: String, _ key: String) -> String? {
        attributes(in: text).first { $0.key.lowercased() == key.lowercased() }?.value
    }

    /// Port of the `Attributes` regex:
    /// `(?<key>[A-Za-z0-9_-]+)\s*=\s*(?:"(?<value>[^"]*)"|'(?<value>[^']*)')`, all matches in order.
    ///
    /// A key that is not followed by `=` and a closed quote cannot match from any later position
    /// inside the same key either, so the scan resumes after the key.
    static func attributes(in text: String) -> [(key: String, value: String)] {
        let scalars = Array(text.unicodeScalars)
        var matches: [(key: String, value: String)] = []
        var index = 0
        while index < scalars.count {
            guard isKeyScalar(scalars[index]) else {
                index += 1
                continue
            }
            var keyEnd = index
            while keyEnd < scalars.count, isKeyScalar(scalars[keyEnd]) { keyEnd += 1 }

            var cursor = keyEnd
            while cursor < scalars.count, scalars[cursor].properties.isWhitespace { cursor += 1 }
            guard cursor < scalars.count, scalars[cursor] == "=" else {
                index = keyEnd
                continue
            }
            cursor += 1
            while cursor < scalars.count, scalars[cursor].properties.isWhitespace { cursor += 1 }
            guard cursor < scalars.count, scalars[cursor] == "\"" || scalars[cursor] == "'" else {
                index = keyEnd
                continue
            }
            let quote = scalars[cursor]
            let valueStart = cursor + 1
            guard let valueEnd = scalars[valueStart...].firstIndex(of: quote) else {
                index = keyEnd
                continue
            }
            matches.append((string(scalars[index..<keyEnd]), string(scalars[valueStart..<valueEnd])))
            index = valueEnd + 1
        }
        return matches
    }

    private static func isKeyScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x5F, 0x2D: return true  // 0-9 A-Z a-z _ -
        default: return false
        }
    }

    /// Port of `DeclaredGuideUris`: the XMLTV addresses an `#EXTM3U` header line declares in
    /// `x-tvg-url` / `url-tvg`, comma separated, http(s) only, without repeats.
    private static func declaredGuideURLs(in content: String) -> [URL] {
        var result: [URL] = []
        var seen = Set<String>()
        for rawLine in lines(of: content) {
            let line = rawLine.trimmed
            guard hasPrefixIgnoringASCIICase(line, "#EXTM3U") else { continue }
            for match in attributes(in: line) {
                let key = match.key.lowercased()
                guard key == "x-tvg-url" || key == "url-tvg" else { continue }
                for candidate in match.value.split(separator: ",", omittingEmptySubsequences: false) {
                    guard let url = absoluteHTTPURL(String(candidate).trimmed) else { continue }
                    if seen.insert(equalityKey(for: url)).inserted { result.append(url) }
                }
            }
        }
        return result
    }

    /// What .NET `Uri.Equals` compares: scheme, host, port and the rest, ignoring case in the
    /// scheme and host, the default port, user info and the fragment.
    private static func equalityKey(for url: URL) -> String {
        let scheme = (url.scheme ?? "").lowercased()
        let host = (url.host ?? "").lowercased()
        let port = url.port.flatMap { $0 == defaultPort(forScheme: scheme) ? nil : ":\($0)" } ?? ""
        let path = url.path(percentEncoded: true)
        let query = url.query.map { "?\($0)" } ?? ""
        return "\(scheme)://\(host)\(port)\(path)\(query)"
    }

    // MARK: - Stream addresses

    /// Port of the `Uri.TryCreate` pair in `Parse`: an absolute address, or (when the content
    /// declares itself a playlist) one resolved against the base. Only http(s) survives.
    private static func streamURL(for line: String, baseURL: URL?, relativeAllowed: Bool) -> URL? {
        if let parsed = URL(string: line), parsed.scheme != nil {
            return isUsableHTTP(parsed) ? parsed : nil
        }
        guard relativeAllowed, let baseURL, let relative = URL(string: line, relativeTo: baseURL) else { return nil }
        let resolved = relative.absoluteURL
        return isUsableHTTP(resolved) ? resolved : nil
    }

    /// An absolute http(s) address with a host, or nil. Shared by the guide and config readers.
    static func absoluteHTTPURL(_ text: String) -> URL? {
        guard let url = URL(string: text.trimmed), url.scheme != nil, isUsableHTTP(url) else { return nil }
        return url
    }

    /// http or https, a host, and a port .NET would accept (0...65535).
    static func isUsableHTTP(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isBlank else { return false }
        if let port = url.port, !(0...65535).contains(port) { return false }
        return true
    }

    /// `Uri.UserInfo` is non-empty: something before the `@` in the address's authority.
    static func hasUserInfo(_ text: String) -> Bool {
        guard let schemeEnd = text.range(of: "://") else { return false }
        let authority = text[schemeEnd.upperBound...].prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        guard let at = authority.lastIndex(of: "@") else { return false }
        return !authority[..<at].isEmpty
    }

    static func defaultPort(forScheme scheme: String) -> Int? {
        switch scheme {
        case "http": 80
        case "https": 443
        default: nil
        }
    }

    /// .NET `Uri.Host`: lower case, IPv6 literals in brackets.
    static func dotNetHost(of url: URL) -> String {
        let host = (url.host ?? "").lowercased()
        return host.contains(":") ? "[\(host)]" : host
    }

    /// Port of `Friendly`: the last path segment, unescaped, or the host when there is none.
    private static func friendlyName(for url: URL) -> String {
        let path = url.path(percentEncoded: true)
        var end = path.endIndex
        if path.hasSuffix("/") { end = path.index(before: end) }
        let start = path[..<end].lastIndex(of: "/").map { path.index(after: $0) } ?? path.startIndex
        let segment = String(path[start..<end]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if segment.isEmpty { return dotNetHost(of: url) }
        return segment.removingPercentEncoding ?? segment
    }
}
