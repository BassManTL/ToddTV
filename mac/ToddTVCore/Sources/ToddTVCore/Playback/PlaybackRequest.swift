import Foundation

/// How a channel is opened: whether it is HLS, and the headers it needs. Port of `IsHlsUri` and the header
/// setup of `CreateMediaSourceAsync`.
///
/// Never prints its values: `url` can hold an Xtream username and password, and `referer` can identify the
/// account too. `description`, `debugDescription` and `dump` show none of them.
public struct PlaybackRequest: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable {
    /// Windows: "ToddTV/1.0 (Windows Playback)".
    public static let defaultUserAgent = "ToddTV/1.0 (Mac Playback)"

    public let url: URL
    public let isHLS: Bool
    /// The channel's own user agent when it has one, otherwise `defaultUserAgent`.
    public let userAgent: String
    /// The channel's referrer, when it is a valid absolute URL.
    public let referer: String?

    public init(channel: Channel) {
        url = channel.streamURL
        isHLS = Self.isHLS(channel.streamURL)
        if let agent = channel.userAgent, !agent.isBlank {
            userAgent = agent.trimmed
        } else {
            userAgent = Self.defaultUserAgent
        }
        if let value = channel.referrer, !value.isBlank, Self.isAbsoluteURL(value.trimmed) {
            referer = value.trimmed
        } else {
            referer = nil
        }
    }

    /// The headers for requests the app makes itself (the A/V sync probe and proxy).
    public var headers: [String: String] {
        var result = ["User-Agent": userAgent]
        if let referer { result["Referer"] = referer }
        return result
    }

    /// `IsHlsUri`: the path (not the query) ends in `.m3u8`, in any case.
    public static func isHLS(_ url: URL) -> Bool {
        let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? url.path
        return path.lowercased().hasSuffix(".m3u8")
    }

    /// `Uri.TryCreate(text, UriKind.Absolute, ...)`: parses and has a scheme.
    static func isAbsoluteURL(_ text: String) -> Bool {
        guard let components = URLComponents(string: text), let scheme = components.scheme else { return false }
        return !scheme.isEmpty
    }

    public var description: String { "Playback request" }
    public var debugDescription: String { "PlaybackRequest" }
    /// No children: `dump` and the debugger's summary show only the type.
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// The volume slider and the mute button. The mute state survives channel changes.
public struct VolumeState: Sendable, Equatable {
    public static let maximumLevel = 100.0
    public static let defaultLevel = 80.0

    /// The slider's value, 0 to 100.
    public private(set) var level = VolumeState.defaultLevel
    public private(set) var isMuted = false

    public init() {}

    /// What `AVPlayer.volume` gets: `level / 100`.
    public var playerVolume: Float { Float(level / Self.maximumLevel) }
    /// `MuteButton.Content`.
    public var muteButtonLabel: String { isMuted ? "Unmute" : "Mute" }

    public mutating func setLevel(_ value: Double) {
        level = min(max(value, 0), Self.maximumLevel)
    }

    public mutating func toggleMute() {
        isMuted.toggle()
    }
}
