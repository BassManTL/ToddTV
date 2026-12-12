import Foundation

/// One validated Xtream account and the safe label used in the library. Port of `XtreamAccountProfile`.
public struct XtreamAccountProfile: Sendable {
    public let credentials: XtreamCredentials
    public let label: String

    public init(credentials: XtreamCredentials, label: String) {
        self.credentials = credentials
        self.label = label
    }
}

/// A validated startup configuration: Xtream accounts and/or remote M3U catalogs.
/// Port of `PlaylistConfiguration`.
public struct PlaylistConfiguration: Sendable {
    public let accounts: [XtreamAccountProfile]
    public let playlistURLs: [URL]

    public init(accounts: [XtreamAccountProfile], playlistURLs: [URL]) {
        self.accounts = accounts
        self.playlistURLs = playlistURLs
    }

    public var sourceCount: Int { accounts.count + playlistURLs.count }
}

/// Reads `xtream.json`. Port of `XtreamAccountProfiles`.
///
/// The file is deliberately small and strict. Three shapes are valid: one top-level account
/// (with an optional `playlists` array), an `accounts` array (with an optional `playlists`
/// array), or a non-empty `playlists` array alone. Every other shape is refused as a whole, and
/// nothing about a refused file, values included, is reported, so callers can only show a
/// generic failure.
///
/// (`TryReadFile` and `TryParse`, the accounts-only readers of the Windows class, are not
/// ported: nothing in the Windows app calls them.)
public enum XtreamAccountProfiles {
    private static let serverAliases = ["serverUrl", "server", "url", "baseUrl", "host"]
    private static let usernameAliases = ["username", "user", "userName"]
    private static let passwordAliases = ["password", "pass"]

    /// Port of `FindFirstExistingFile`, for the Application Support folder only: the Mac app does not look
    /// beside `ToddTV.app`, because macOS moves a downloaded app to a hidden random location (App
    /// Translocation) and a file beside it would not be there. A folder named `xtream.json` does not count.
    public static func findFirstExistingFile(applicationSupportDirectory: URL) -> URL? {
        let candidate = applicationSupportDirectory.appendingPathComponent("xtream.json")
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory), !isDirectory.boolValue {
            return candidate
        }
        return nil
    }

    /// Port of `TryReadConfigurationFile`. Nil when the file cannot be read, is not valid JSON,
    /// or does not have one of the valid shapes.
    public static func readConfigurationFile(_ url: URL) -> PlaylistConfiguration? {
        guard let data = try? Data(contentsOf: url),
              let root = ConfigJSON.parse(SourceText.decode(data)) else { return nil }
        return parseConfiguration(root)
    }

    /// Port of `TryParseConfiguration`.
    public static func parseConfiguration(_ root: JSONValue) -> PlaylistConfiguration? {
        parseConfiguration(ConfigJSON(root))
    }

    // MARK: - Shapes

    static func parseConfiguration(_ root: ConfigJSON) -> PlaylistConfiguration? {
        guard case .object(let members) = root else { return nil }

        let accountsProperties = members.filter { InvariantText.equalsIgnoringCase($0.name, "accounts") }
        let playlistsProperties = members.filter { InvariantText.equalsIgnoringCase($0.name, "playlists") }

        var playlists: [URL] = []
        if playlistsProperties.count > 1 { return nil }
        if let property = playlistsProperties.first {
            guard let parsed = parsePlaylists(property.value) else { return nil }
            playlists = parsed
        }

        if accountsProperties.isEmpty {
            if !members.contains(where: { isCredentialProperty($0.name) }) {
                // Playlists only.
                if playlists.isEmpty { return nil }
                return PlaylistConfiguration(accounts: [], playlistURLs: playlists)
            }
            // One account written at the top level.
            guard let profile = parseAccount(root, number: 1) else { return nil }
            return PlaylistConfiguration(accounts: [profile], playlistURLs: playlists)
        }

        guard accountsProperties.count == 1, case .array(let items) = accountsProperties[0].value,
              !members.contains(where: { isCredentialProperty($0.name) }), !items.isEmpty else { return nil }

        var accounts: [XtreamAccountProfile] = []
        for (index, item) in items.enumerated() {
            guard let account = parseAccount(item, number: index + 1) else { return nil }
            accounts.append(account)
        }
        return PlaylistConfiguration(accounts: accounts, playlistURLs: playlists)
    }

    /// Port of `TryParseAccount`: server, user name and password (each under one of its aliases,
    /// all aliases present agreeing) and an optional `name`.
    private static func parseAccount(_ node: ConfigJSON, number: Int) -> XtreamAccountProfile? {
        guard case .object(let members) = node,
              let server = readOne(members, aliases: serverAliases),
              let username = readOne(members, aliases: usernameAliases),
              let password = readOne(members, aliases: passwordAliases),
              let credentials = XtreamCredentials.make(serverURL: server, username: username, password: password)
        else { return nil }
        switch readOptionalLabel(members) {
        case .refused: return nil
        case .none: return XtreamAccountProfile(credentials: credentials, label: "Account \(number)")
        case .label(let label): return XtreamAccountProfile(credentials: credentials, label: label)
        }
    }

    private enum OptionalLabel {
        case refused
        case none
        case label(String)
    }

    /// Port of `TryReadOptionalLabel`. A label cannot contain `;`, which separates groups.
    private static func readOptionalLabel(_ members: [ConfigJSON.Member]) -> OptionalLabel {
        let names = members.filter { InvariantText.equalsIgnoringCase($0.name, "name") }
        if names.isEmpty { return .none }
        guard names.count == 1, case .string(let text) = names[0].value else { return .refused }
        let value = text.trimmed
        if value.isBlank { return .refused }
        return .label(value.replacingOccurrences(of: ";", with: " "))
    }

    /// Port of `TryParsePlaylists`: a non-empty array of absolute http(s) addresses with a host
    /// and no user name or password in them.
    private static func parsePlaylists(_ node: ConfigJSON) -> [URL]? {
        guard case .array(let items) = node, !items.isEmpty else { return nil }
        var urls: [URL] = []
        for item in items {
            guard case .string(let text) = item, let url = PlaylistParser.absoluteHTTPURL(text),
                  !PlaylistParser.hasUserInfo(text.trimmed) else { return nil }
            urls.append(url)
        }
        return urls
    }

    /// Port of `TryReadOne`: the value under any of `aliases` (letter case ignored). Every
    /// matching member must be a non-blank string, at least one must exist, and they must all
    /// be exactly equal.
    private static func readOne(_ members: [ConfigJSON.Member], aliases: [String]) -> String? {
        var matches: [String] = []
        for member in members where aliases.contains(where: { InvariantText.equalsIgnoringCase($0, member.name) }) {
            guard case .string(let text) = member.value, !text.isBlank else { return nil }
            matches.append(text)
        }
        // `Distinct(StringComparer.Ordinal)`: byte-for-byte, not Swift's canonical equivalence.
        guard let first = matches.first, matches.allSatisfy({ $0.utf8.elementsEqual(first.utf8) }) else { return nil }
        return first
    }

    private static func isCredentialProperty(_ name: String) -> Bool {
        [serverAliases, usernameAliases, passwordAliases].contains { aliases in
            aliases.contains { InvariantText.equalsIgnoringCase($0, name) }
        }
    }
}

// MARK: - Ordered JSON

/// A JSON tree that keeps every object member in file order, repeated names included, like
/// `JsonElement.EnumerateObject`. The config rules depend on it: `"user"` written twice with
/// different values must be refused, and a dictionary would silently keep the last one.
enum ConfigJSON: Sendable {
    typealias Member = (name: String, value: ConfigJSON)

    case string(String)
    case array([ConfigJSON])
    case object([Member])
    /// A number, boolean or null: the config never accepts one where it matters.
    case other

    /// From an already parsed value. A parsed dictionary has no repeated names.
    init(_ value: JSONValue) {
        switch value {
        case .string(let text): self = .string(text)
        case .array(let items): self = .array(items.map(ConfigJSON.init))
        case .object(let members): self = .object(members.keys.sorted().map { ($0, ConfigJSON(members[$0]!)) })
        case .number, .bool, .null: self = .other
        }
    }

    /// Parses JSON text the way `JsonDocument.Parse` does with default options: standard JSON
    /// only (no comments, no trailing commas), nesting up to 64 deep, nothing after the value.
    /// Nil for anything else.
    static func parse(_ text: String) -> ConfigJSON? {
        var parser = Parser(bytes: Array(text.utf8))
        parser.skipWhitespace()
        guard let value = parser.parseValue(depth: 0) else { return nil }
        parser.skipWhitespace()
        return parser.isAtEnd ? value : nil
    }

    private struct Parser {
        let bytes: [UInt8]
        var index = 0
        static let maximumDepth = 64

        init(bytes: [UInt8]) { self.bytes = bytes }

        var isAtEnd: Bool { index >= bytes.count }

        mutating func skipWhitespace() {
            while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) { index += 1 }
        }

        mutating func parseValue(depth: Int) -> ConfigJSON? {
            guard index < bytes.count else { return nil }
            switch bytes[index] {
            case UInt8(ascii: "{"): return parseObject(depth: depth + 1)
            case UInt8(ascii: "["): return parseArray(depth: depth + 1)
            case UInt8(ascii: "\""): return parseString().map(ConfigJSON.string)
            case UInt8(ascii: "t"): return consume("true") ? .other : nil
            case UInt8(ascii: "f"): return consume("false") ? .other : nil
            case UInt8(ascii: "n"): return consume("null") ? .other : nil
            default: return parseNumber() ? .other : nil
            }
        }

        mutating func consume(_ word: String) -> Bool {
            let expected = Array(word.utf8)
            guard index + expected.count <= bytes.count, Array(bytes[index..<index + expected.count]) == expected else { return false }
            index += expected.count
            return true
        }

        mutating func parseObject(depth: Int) -> ConfigJSON? {
            guard depth <= Self.maximumDepth else { return nil }
            index += 1
            var members: [Member] = []
            skipWhitespace()
            if index < bytes.count, bytes[index] == UInt8(ascii: "}") {
                index += 1
                return .object(members)
            }
            while true {
                skipWhitespace()
                guard index < bytes.count, bytes[index] == UInt8(ascii: "\""), let name = parseString() else { return nil }
                skipWhitespace()
                guard index < bytes.count, bytes[index] == UInt8(ascii: ":") else { return nil }
                index += 1
                skipWhitespace()
                guard let value = parseValue(depth: depth) else { return nil }
                members.append((name, value))
                skipWhitespace()
                guard index < bytes.count else { return nil }
                if bytes[index] == UInt8(ascii: ",") { index += 1; continue }
                if bytes[index] == UInt8(ascii: "}") { index += 1; return .object(members) }
                return nil
            }
        }

        mutating func parseArray(depth: Int) -> ConfigJSON? {
            guard depth <= Self.maximumDepth else { return nil }
            index += 1
            var items: [ConfigJSON] = []
            skipWhitespace()
            if index < bytes.count, bytes[index] == UInt8(ascii: "]") {
                index += 1
                return .array(items)
            }
            while true {
                skipWhitespace()
                guard let value = parseValue(depth: depth) else { return nil }
                items.append(value)
                skipWhitespace()
                guard index < bytes.count else { return nil }
                if bytes[index] == UInt8(ascii: ",") { index += 1; continue }
                if bytes[index] == UInt8(ascii: "]") { index += 1; return .array(items) }
                return nil
            }
        }

        /// A string token, escapes decoded. Raw control characters are not allowed in JSON strings.
        mutating func parseString() -> String? {
            index += 1
            var output: [UInt8] = []
            while index < bytes.count {
                let byte = bytes[index]
                index += 1
                switch byte {
                case UInt8(ascii: "\""):
                    return String(decoding: output, as: UTF8.self)
                case 0x00..<0x20:
                    return nil
                case UInt8(ascii: "\\"):
                    guard index < bytes.count else { return nil }
                    let escape = bytes[index]
                    index += 1
                    switch escape {
                    case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): output.append(escape)
                    case UInt8(ascii: "b"): output.append(0x08)
                    case UInt8(ascii: "f"): output.append(0x0C)
                    case UInt8(ascii: "n"): output.append(0x0A)
                    case UInt8(ascii: "r"): output.append(0x0D)
                    case UInt8(ascii: "t"): output.append(0x09)
                    case UInt8(ascii: "u"):
                        guard var unit = parseHex4() else { return nil }
                        if (0xD800..<0xDC00).contains(unit), index + 1 < bytes.count,
                           bytes[index] == UInt8(ascii: "\\"), bytes[index + 1] == UInt8(ascii: "u") {
                            let saved = index
                            index += 2
                            if let low = parseHex4(), (0xDC00..<0xE000).contains(low) {
                                unit = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00)
                            } else {
                                index = saved
                            }
                        }
                        // A lone surrogate cannot be text; it becomes the replacement character.
                        output.append(contentsOf: Array(String(Unicode.Scalar(unit) ?? "\u{FFFD}").utf8))
                    default:
                        return nil
                    }
                default:
                    output.append(byte)
                }
            }
            return nil
        }

        mutating func parseHex4() -> UInt32? {
            guard index + 4 <= bytes.count else { return nil }
            var value: UInt32 = 0
            for offset in 0..<4 {
                guard let digit = Character(UnicodeScalar(bytes[index + offset])).hexDigitValue else { return nil }
                value = value * 16 + UInt32(digit)
            }
            index += 4
            return value
        }

        /// `-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?`
        mutating func parseNumber() -> Bool {
            func isDigit(_ i: Int) -> Bool { i < bytes.count && bytes[i] >= 0x30 && bytes[i] <= 0x39 }
            var cursor = index
            if cursor < bytes.count, bytes[cursor] == UInt8(ascii: "-") { cursor += 1 }
            guard isDigit(cursor) else { return false }
            if bytes[cursor] == 0x30 { cursor += 1 } else { while isDigit(cursor) { cursor += 1 } }
            if cursor < bytes.count, bytes[cursor] == UInt8(ascii: ".") {
                cursor += 1
                guard isDigit(cursor) else { return false }
                while isDigit(cursor) { cursor += 1 }
            }
            if cursor < bytes.count, bytes[cursor] == UInt8(ascii: "e") || bytes[cursor] == UInt8(ascii: "E") {
                cursor += 1
                if cursor < bytes.count, bytes[cursor] == UInt8(ascii: "+") || bytes[cursor] == UInt8(ascii: "-") { cursor += 1 }
                guard isDigit(cursor) else { return false }
                while isDigit(cursor) { cursor += 1 }
            }
            index = cursor
            return true
        }
    }
}
