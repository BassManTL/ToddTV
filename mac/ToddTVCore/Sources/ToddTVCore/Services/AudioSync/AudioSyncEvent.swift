import Foundation

/// What happened to one segment the proxy handled, with the status line for it.
/// The strings are the ones `MainWindow.xaml.cs` shows (`HandleAudioSyncSegmentAsync`).
public struct AudioSyncEvent: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// The timestamps were shifted (`MpegTsTiming` returned `true`).
        case patched
        /// The parser declined the segment; it was served unchanged. `detail` is `MpegTsTimingResult.Detail`.
        case unsupported(detail: String)
        /// The segment could not be downloaded or inspected.
        case failed
    }

    /// The `AudioSyncPlayback.attempt` the segment belongs to.
    public let attempt: Int
    /// The signed offset of that attempt, in milliseconds (positive delays audio, negative delays video).
    public let offsetMilliseconds: Int
    public let kind: Kind

    public init(attempt: Int, offsetMilliseconds: Int, kind: Kind) {
        self.attempt = attempt
        self.offsetMilliseconds = offsetMilliseconds
        self.kind = kind
    }

    /// `true` for `.patched`: the Windows `patchConfirmed` flag.
    public var isPatchConfirmed: Bool {
        if case .patched = kind { return true }
        return false
    }

    public var statusText: String {
        switch kind {
        case .patched:
            let correction = offsetMilliseconds > 0
                ? "Audio delayed \(offsetMilliseconds) ms"
                : "Video delayed \(abs(offsetMilliseconds)) ms"
            return "\(correction) on compatible MPEG-TS segments."
        case .unsupported(let detail):
            return "Audio sync unsupported for this segment (\(detail)) Playback is unchanged."
        case .failed:
            return "Audio sync could not inspect this segment; stock playback continues."
        }
    }
}

/// What `AudioSyncProxy.playbackURL` hands the player.
///
/// Never prints its values: `url` holds the attempt's live token, which is all another local program needs to
/// use the proxy. `description`, `debugDescription` and `dump` show none of them.
public struct AudioSyncPlayback: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable {
    /// The `http://127.0.0.1:<port>/...` playlist URL for AVPlayer.
    public let url: URL
    /// Identifies this attempt in `AudioSyncEvent.attempt` and `AudioSyncProxy.endAttempt(_:)`.
    public let attempt: Int

    public init(url: URL, attempt: Int) {
        self.url = url
        self.attempt = attempt
    }

    public var description: String { "A/V sync playback" }
    public var debugDescription: String { "AudioSyncPlayback" }
    /// No children: `dump` and the debugger's summary show only the type.
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

public enum AudioSyncProxyError: Error, Equatable, LocalizedError, Sendable {
    /// The channel URL is not http or https.
    case unsupportedURL
    /// The proxy was stopped while the request was being set up.
    case notRunning

    public var errorDescription: String? {
        switch self {
        case .unsupportedURL: "The A/V sync proxy only handles http and https streams."
        case .notRunning: "The A/V sync proxy is not running."
        }
    }
}
