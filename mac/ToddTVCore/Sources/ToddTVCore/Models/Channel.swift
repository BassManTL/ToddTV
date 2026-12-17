import Foundation

/// One playable channel. Port of `Models/Channel.cs`.
///
/// The Windows app compares channels by reference (`ReferenceEquals`). Here each
/// channel gets an `id` when it is created, and equality and hashing use only that
/// id, so a channel never hashes or compares its stream URL (Xtream playback URLs
/// carry the account password).
public struct Channel: Identifiable, Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let id: UUID
    public var name: String
    /// One or more groups separated by `;` (M3U `group-title` can list several).
    public var group: String
    public var streamURL: URL
    public var logo: String?
    public var userAgent: String?
    public var referrer: String?
    /// Stable identity for favorites. `nil` means "derive it" (see `FavoritesStore.identity(for:)`).
    public var favoriteIdentity: String?
    /// The Xtream direct `.ts` stream. Kept for parity with Windows; the Mac app does not
    /// play it, because AVFoundation cannot play raw MPEG-TS outside HLS.
    public var alternateStreamURL: URL?
    public var guide: ProgramGuideRoute?

    public init(
        id: UUID = UUID(),
        name: String,
        group: String,
        streamURL: URL,
        logo: String? = nil,
        userAgent: String? = nil,
        referrer: String? = nil,
        favoriteIdentity: String? = nil,
        alternateStreamURL: URL? = nil,
        guide: ProgramGuideRoute? = nil
    ) {
        self.id = id
        self.name = name
        self.group = group
        self.streamURL = streamURL
        self.logo = logo
        self.userAgent = userAgent
        self.referrer = referrer
        self.favoriteIdentity = favoriteIdentity
        self.alternateStreamURL = alternateStreamURL
        self.guide = guide
    }

    public static func == (lhs: Channel, rhs: Channel) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }

    // Keep stream URLs, including authenticated Xtream URLs, out of any text
    // that could reach the screen, logs or accessibility.
    public var description: String { name }
    public var debugDescription: String { "Channel(\(name))" }
}

/// Where a channel's guide listings come from.
public enum ProgramGuideRoute: Sendable {
    /// An XMLTV file declared by the playlist (`x-tvg-url` / `url-tvg`), matched by `tvg-id`.
    case xmlTV(channelID: String, sourceURLs: [URL])
    /// The Xtream account's `get_short_epg` API.
    case xtream(endpoint: XtreamProgramGuideEndpoint, streamID: String, channelID: String?)
}

/// Keeps one authenticated short-guide base URL per account, never in display text.
/// Compared by identity, like the Windows class.
public final class XtreamProgramGuideEndpoint: Hashable, Sendable, CustomStringConvertible {
    private let baseURL: URL

    public init(serverURL: URL, username: String, password: String) {
        let query = "username=\(Self.escape(username))&password=\(Self.escape(password))&action=get_short_epg"
        baseURL = URL(string: "player_api.php?\(query)", relativeTo: serverURL)!.absoluteURL
    }

    public func requestURL(streamID: String, limit: Int = 6) -> URL {
        URL(string: baseURL.absoluteString + "&stream_id=\(Self.escape(streamID))&limit=\(limit)")!
    }

    public var description: String { "Xtream short guide endpoint" }

    public static func == (lhs: XtreamProgramGuideEndpoint, rhs: XtreamProgramGuideEndpoint) -> Bool { lhs === rhs }
    public func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

    /// Same as .NET `Uri.EscapeDataString`: escape everything except RFC 3986 unreserved characters.
    static func escape(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .rfc3986Unreserved) ?? value
    }
}

extension CharacterSet {
    /// RFC 3986 unreserved characters: what .NET's `Uri.EscapeDataString` leaves alone.
    public static let rfc3986Unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
}

/// One guide entry. Port of `ProgramListing` in `ProgramGuideService.cs`.
public struct ProgramListing: Hashable, Sendable {
    public var title: String
    public var start: Date
    public var stop: Date

    public init(title: String, start: Date, stop: Date) {
        self.title = title
        self.start = start
        self.stop = stop
    }
}
