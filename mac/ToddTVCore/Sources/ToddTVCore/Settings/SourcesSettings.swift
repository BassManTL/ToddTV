import Foundation

/// The channel sources in `xtream.json` as the Settings window edits them: Xtream accounts and M3U
/// playlist addresses, in file order.
///
/// Unlike `PlaylistConfiguration`, which only ever holds a validated file, this holds whatever
/// the person has typed so far. `SourcesSettingsFile` reads it tolerantly and writes it in the
/// canonical shape both the Windows and the Mac app read.
public struct SourcesSettings: Sendable, Equatable, CustomStringConvertible {
    public var accounts: [Account]
    public var playlists: [Playlist]

    public init(accounts: [Account] = [], playlists: [Playlist] = []) {
        self.accounts = accounts
        self.playlists = playlists
    }

    /// No accounts and no playlists: the app shows the free IPTV-org English list.
    public var isEmpty: Bool { accounts.isEmpty && playlists.isEmpty }

    /// The label the library uses for the account with this id, or nil when it is not in the list.
    public func label(forAccount id: Account.ID) -> String? {
        accounts.firstIndex { $0.id == id }.map { accounts[$0].label(at: $0) }
    }

    public var description: String {
        "SourcesSettings(accounts: \(accounts), playlists: \(playlists))"
    }

    /// One Xtream Codes account. The id is made when the account is created or read, and stays the
    /// same while the Settings window edits it; it is not written to the file.
    ///
    /// Never prints its password: `description`, `debugDescription` and `dump` all redact it.
    public struct Account: Sendable, Equatable, Identifiable, CustomStringConvertible, CustomDebugStringConvertible,
        CustomReflectable
    {
        public let id: UUID
        /// Optional. Blank means "use the default label" (`Account <n>`).
        public var name: String
        /// As typed, e.g. `https://provider.example.com`. The apps normalize it when they read it.
        public var serverURL: String
        public var username: String
        public var password: String

        public init(id: UUID = UUID(), name: String = "", serverURL: String = "", username: String = "", password: String = "") {
            self.id = id
            self.name = name
            self.serverURL = serverURL
            self.username = username
            self.password = password
        }

        /// The library label for this account at `position` (0-based) in the list: the trimmed
        /// name with `;` replaced (groups use `;` as a separator), or `Account <position + 1>`.
        /// Same rule as `XtreamAccountProfiles`.
        public func label(at position: Int) -> String {
            let trimmedName = name.trimmed
            return trimmedName.isEmpty
                ? Self.defaultLabel(at: position) : trimmedName.replacingOccurrences(of: ";", with: " ")
        }

        /// `Account <position + 1>`: what an unnamed account is called.
        public static func defaultLabel(at position: Int) -> String { "Account \(position + 1)" }

        /// The same values with surrounding spaces removed where the apps ignore them: name, server
        /// and username. The password is kept exactly as typed.
        public var tidied: Account {
            Account(id: id, name: name.trimmed, serverURL: serverURL.trimmed, username: username.trimmed, password: password)
        }

        /// What the apps sign in with, or nil while the account is incomplete or invalid.
        public var credentials: XtreamCredentials? {
            XtreamCredentials.make(serverURL: serverURL, username: username, password: password)
        }

        /// Two accounts with the same key are the same sign-in on the same server: the normalized
        /// server (`scheme://host[:port][/base path]`, scheme and host in lower case, the default
        /// port and a `player_api.php` ending dropped) and the trimmed username. Nil when invalid.
        var duplicateKey: String? {
            credentials.map { "\($0.serverIdentity)\n\($0.username)" }
        }

        public var description: String {
            "Account(name: \(name.debugDescription), server: \(printableAddress(serverURL).debugDescription), "
                + "username: \(username.debugDescription), password: \(password.isEmpty ? "empty" : "redacted"))"
        }

        public var debugDescription: String { description }

        public var customMirror: Mirror {
            Mirror(self, children: [
                "id": id, "name": name, "serverURL": printableAddress(serverURL), "username": username,
                "password": password.isEmpty ? "empty" : "redacted",
            ], displayStyle: .struct)
        }
    }

    /// One M3U playlist address. The id works like `Account.id`. Prints without its query, where
    /// playlist addresses often carry a password.
    public struct Playlist: Sendable, Equatable, Identifiable, CustomStringConvertible, CustomReflectable {
        public let id: UUID
        /// As typed, e.g. `https://iptv-org.github.io/iptv/languages/eng.m3u`.
        public var url: String

        public init(id: UUID = UUID(), url: String = "") {
            self.id = id
            self.url = url
        }

        /// The address with surrounding spaces removed.
        public var tidied: Playlist { Playlist(id: id, url: url.trimmed) }

        /// Two playlists with the same key are the same address, compared the way .NET `Uri.Equals`
        /// does: scheme and host ignoring case, the default port and the fragment ignored, an empty
        /// path the same as `/`. Nil when invalid.
        var duplicateKey: String? {
            guard validationMessage == nil, let url = PlaylistParser.absoluteHTTPURL(url) else { return nil }
            let scheme = (url.scheme ?? "").lowercased()
            let host = PlaylistParser.dotNetHost(of: url)
            let port = url.port.flatMap { $0 == PlaylistParser.defaultPort(forScheme: scheme) ? nil : ":\($0)" } ?? ""
            let path = url.path(percentEncoded: true)
            let query = url.query(percentEncoded: true).map { "?\($0)" } ?? ""
            return "\(scheme)://\(host)\(port)\(path.isEmpty ? "/" : path)\(query)"
        }

        public var description: String { "Playlist(\(printableAddress(url).debugDescription))" }

        public var customMirror: Mirror {
            Mirror(self, children: ["id": id, "url": printableAddress(url)], displayStyle: .struct)
        }
    }
}

/// An address made safe to print. Playlist addresses often carry a username and password in their
/// query (`get.php?username=…&password=…`), and a mistyped server may have them before an `@`, so
/// the query and fragment become `?…` and user info becomes `…@`.
func printableAddress(_ address: String) -> String {
    var text = address.trimmed
    if let query = text.firstIndex(where: { $0 == "?" || $0 == "#" }) {
        text = String(text[..<query]) + "?…"
    }
    let authorityStart = text.range(of: "://")?.upperBound ?? text.startIndex
    let authorityEnd = text[authorityStart...].firstIndex { $0 == "/" || $0 == "?" } ?? text.endIndex
    if let at = text[authorityStart..<authorityEnd].lastIndex(of: "@") {
        text.replaceSubrange(authorityStart...at, with: "…@")
    }
    return text
}
