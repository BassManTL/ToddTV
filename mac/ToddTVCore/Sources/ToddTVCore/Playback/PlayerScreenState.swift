import Foundation

/// What the player panel shows, and the rules for moving between its states. Port of the panel code in
/// `StartPlayback`, `SetIdle`, `ShowPlaybackError`, `ReconnectCurrentChannelAsync` and the playback handlers
/// of `MainWindow.xaml.cs`.
public struct PlayerScreenState: Sendable, Equatable {
    /// Which overlay covers the video area.
    public enum Panel: Sendable, Equatable {
        /// "Choose a channel to watch".
        case idle
        /// "Connecting…".
        case loading
        /// "Playback unavailable".
        case error
        /// No overlay: the video shows (once `isVideoVisible`).
        case video
    }

    public static let idleTitle = "Player"
    public static let errorTitle = "Playback error"
    public static let endedStatus = "Playback ended."

    /// The header's title (`CurrentTitle`).
    public private(set) var title = PlayerScreenState.idleTitle
    /// The line under the title (`PlaybackStatus`); `nil` hides it.
    public private(set) var statusText: String?
    public private(set) var panel = Panel.idle
    /// The channel named in the error panel.
    public private(set) var errorChannelName = ""
    /// The video layer shows only once the player is playing and reports a picture size.
    public private(set) var isVideoVisible = false
    /// The player's state is "playing" (`PlaybackState == Playing`).
    public private(set) var isPlaying = false
    /// A manual resync or reconnect is under way (`_resyncInProgress`).
    public private(set) var isResyncing = false

    public init() {}

    /// `CanResync`: the Resync button is enabled only while playing and not already resyncing.
    public func canResync(hasActiveChannel: Bool) -> Bool {
        !isResyncing && hasActiveChannel && isPlaying
    }

    /// `StartPlayback` (after its `StopPlayback`): "Connecting…" under the channel's name.
    public mutating func start(channelName: String, isManualResync: Bool) {
        isResyncing = isManualResync
        title = channelName
        statusText = nil
        panel = .loading
    }

    /// `StopPlayback`: nothing on screen changes except the video, which goes away, and the resync flag. The
    /// panel stays as it was, so a restart does not flash the idle panel.
    public mutating func stop() {
        isResyncing = false
        releasePlayback()
    }

    /// `ReleasePlaybackResources`: the player is gone, so the video hides and nothing is playing.
    public mutating func releasePlayback() {
        isVideoVisible = false
        isPlaying = false
    }

    /// `MediaOpened`: the connecting panel and any status line go away.
    public mutating func opened() {
        statusText = nil
        if panel == .loading { panel = .video }
    }

    /// `PlaybackStateChanged`. Reaching "playing" ends a resync.
    public mutating func playbackStateChanged(isPlaying: Bool) {
        self.isPlaying = isPlaying
        if isPlaying { isResyncing = false }
    }

    /// `ShowVideoWhenAvailable`: the video appears once the player is playing and reports a picture size.
    public mutating func pictureReported(width: Int, height: Int) {
        if isPlaying && width > 0 && height > 0 { isVideoVisible = true }
    }

    /// `ShowPlaybackError` (after its `StopPlayback`).
    public mutating func showError(channelName: String) {
        stop()
        panel = .error
        errorChannelName = channelName
        title = Self.errorTitle
        statusText = nil
    }

    /// `SetIdle` (after its `StopPlayback`): back to "Choose a channel to watch" with a status line.
    public mutating func setIdle(status: String) {
        stop()
        panel = .idle
        title = Self.idleTitle
        statusText = status
    }

    /// `ReconnectCurrentChannelAsync`: stop, then show "Connecting…" with `status` while waiting to restart.
    public mutating func reconnect(channelName: String, status: String) {
        stop()
        isResyncing = true
        title = channelName
        panel = .loading
        statusText = status
    }
}

/// `_playbackVersion` and `_attemptVersion`: every callback from a player carries the versions it was created
/// under, and is dropped when either has moved on, so a late callback from an old player never touches the
/// current one.
public struct PlaybackVersions: Sendable, Equatable {
    public private(set) var playback = 0
    public private(set) var attempt = 0

    public init() {}

    /// `StopPlayback` and the start of `StartPlayback`: a new selection invalidates everything before it.
    @discardableResult
    public mutating func beginPlayback() -> Int {
        playback += 1
        return playback
    }

    /// `StartPlaybackAttemptAsync`.
    @discardableResult
    public mutating func beginAttempt() -> Int {
        attempt += 1
        return attempt
    }

    /// `ReleasePlaybackResources`: callbacks of the player being released stop counting.
    public mutating func releaseAttempt() {
        attempt += 1
    }

    /// `IsCurrentSelection`, without the channel check.
    public func isCurrent(playback version: Int) -> Bool {
        version == playback
    }

    /// `IsCurrentAttempt`, without the channel check.
    public func isCurrent(playback version: Int, attempt attemptVersion: Int) -> Bool {
        version == playback && attemptVersion == attempt
    }
}
