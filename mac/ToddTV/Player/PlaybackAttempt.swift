import AVFoundation
import Foundation
import ToddTVCore

/// One AVPlayer with one item: a single playback attempt. The Mac's version of the `MediaPlayer` that
/// `StartPlaybackAttemptAsync` creates, with the same events:
///
/// | Windows | Mac |
/// |---|---|
/// | `MediaOpened` | the item's status becomes `.readyToPlay` |
/// | `MediaFailed` | the item's or the player's status becomes `.failed`, or `AVPlayerItemFailedToPlayToEndTime` |
/// | `MediaEnded` | `AVPlayerItemDidPlayToEndTime` |
/// | `PlaybackStateChanged` | `timeControlStatus` |
/// | `NaturalVideoSizeChanged` | `presentationSize` |
/// | track changes | the item's `tracks` |
///
/// The attempt only reports that something changed. The controller reads the current values, so a late or
/// repeated callback does no harm. `opened` and `failed` are reported at most once each.
@MainActor
final class PlaybackAttempt {
    enum Change {
        case opened
        case failed
        case ended
        case pictureSizeChanged
        case playbackStateChanged
        case tracksChanged
    }

    let player: AVPlayer
    private let item: AVPlayerItem
    private var observations: [NSKeyValueObservation] = []
    private var notificationTokens: [any NSObjectProtocol] = []
    private var hasOpened = false
    private var hasFailed = false
    private var isTornDown = false
    private let onChange: @MainActor (PlaybackAttempt, Change) -> Void

    /// - Parameters:
    ///   - request: the channel's user agent and Referer. They are set on the asset for a loopback proxy URL
    ///     too: the proxy ignores them, but AVPlayer also fetches whatever the proxy leaves pointing at the
    ///     provider, and a Referer-checked channel refuses those fetches without them.
    ///   - onChange: called on the main actor.
    init(
        url: URL,
        request: PlaybackRequest,
        volume: Float,
        isMuted: Bool,
        onChange: @escaping @MainActor (PlaybackAttempt, Change) -> Void
    ) {
        var options: [String: Any] = [AVURLAssetHTTPUserAgentKey: request.userAgent]
        if let referer = request.referer {
            options["AVURLAssetHTTPHeaderFieldsKey"] = ["Referer": referer]
        }
        // AVFoundation's default only forbids a local playlist pointing at the network. A provider's playlist
        // must not be able to point AVFoundation at `file:` URLs on this Mac either.
        let restrictions: AVAssetReferenceRestrictions = [.forbidRemoteReferenceToLocal, .forbidLocalReferenceToRemote]
        options[AVURLAssetReferenceRestrictionsKey] = NSNumber(value: restrictions.rawValue)
        let asset = AVURLAsset(url: url, options: options)
        item = AVPlayerItem(asset: asset)
        player = AVPlayer(playerItem: item)
        player.volume = volume
        player.isMuted = isMuted
        self.onChange = onChange
        observe()
    }

    /// The player is "playing" (`PlaybackState == Playing`).
    var isPlaying: Bool { player.timeControlStatus == .playing }

    /// The picture size, or zero until the player knows it (`NaturalVideoWidth` and `NaturalVideoHeight`).
    var pictureSize: (width: Int, height: Int) {
        let size = item.presentationSize
        return (Int(size.width.rounded()), Int(size.height.rounded()))
    }

    /// The item's tracks, for the encoding readout.
    var trackList: [AVPlayerItemTrack] { item.tracks }

    func play() {
        player.play()
    }

    func setVolume(_ volume: Float) {
        player.volume = volume
    }

    func setMuted(_ isMuted: Bool) {
        player.isMuted = isMuted
    }

    /// `ReleasePlaybackResources` for the player: stop, drop the source and ignore anything still on its way.
    func tearDown() {
        guard !isTornDown else { return }
        isTornDown = true
        for observation in observations { observation.invalidate() }
        observations.removeAll()
        for token in notificationTokens { NotificationCenter.default.removeObserver(token) }
        notificationTokens.removeAll()
        player.pause()
        item.asset.cancelLoading()
        player.replaceCurrentItem(with: nil)
    }

    // MARK: Observing

    private func observe() {
        // KVO callbacks arrive on whatever thread AVFoundation uses, so each one hops to the main actor and
        // the handler reads the current values from there.
        //
        // The item is already attached to the player here, so its status (and the player's) may have moved on
        // before the observers exist. `.initial` delivers the current value at once, so a status that is
        // already `.readyToPlay` or `.failed` is not missed.
        observations = [
            item.observe(\.status, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor in self?.statusChanged() }
            },
            player.observe(\.status, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor in self?.playerStatusChanged() }
            },
            item.observe(\.presentationSize, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.report(.pictureSizeChanged) }
            },
            item.observe(\.tracks, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.report(.tracksChanged) }
            },
            player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.report(.playbackStateChanged) }
            },
        ]

        let center = NotificationCenter.default
        notificationTokens = [
            center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) {
                [weak self] _ in
                Task { @MainActor in self?.report(.ended) }
            },
            center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) {
                [weak self] _ in
                Task { @MainActor in self?.reportFailure() }
            },
        ]
    }

    private func statusChanged() {
        switch item.status {
        case .readyToPlay:
            guard !hasOpened else { return }
            hasOpened = true
            report(.opened)
        case .failed:
            reportFailure()
        case .unknown:
            break
        @unknown default:
            break
        }
    }

    /// The player itself failed (not only its item): report it like an item failure, once.
    private func playerStatusChanged() {
        if player.status == .failed { reportFailure() }
    }

    private func reportFailure() {
        guard !hasFailed else { return }
        hasFailed = true
        report(.failed)
    }

    private func report(_ change: Change) {
        guard !isTornDown else { return }
        onChange(self, change)
    }
}
