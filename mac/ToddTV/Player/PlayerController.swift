import AVFoundation
import Foundation
import Observation
import ToddTVCore

/// The right panel's state: playback, overlays, guide, encoding readout, volume, A/V sync.
///
/// This is the playback half of `MainWindow.xaml.cs`. The rules live in ToddTVCore (`PlayerScreenState`,
/// `AudioSyncState`, `EncodingReadoutState`, `PlaybackVersions`, ...); this class connects them to AVPlayer,
/// the program guide service, the A/V sync proxy and the clock. Everything here runs on the main actor, which
/// plays the part of the WPF dispatcher.
@MainActor
@Observable
final class PlayerController {
    // MARK: Hand-off points (used by AppModel)

    /// The channel being played or connected (`_activeChannel`).
    private(set) var activeChannel: Channel?

    // MARK: State the panel shows

    private(set) var screen = PlayerScreenState()
    private(set) var audioSync = AudioSyncState()
    private(set) var encoding = EncodingReadoutState()
    private(set) var volume = VolumeState()
    /// The now/next text, or `nil` while the guide panel is hidden.
    private(set) var guideDisplay: ProgramGuideDisplayState?
    /// The same programmes as the words and progress bar of the now-playing card, or `nil` with no guide data.
    private(set) var nowPlayingCard: NowPlayingCardContent?
    /// The current attempt's player, for the video layer.
    private(set) var videoPlayer: AVPlayer?
    /// The A/V Sync popup is open.
    var isAudioSyncPopoverPresented = false

    var guideLayout: ProgramGuideLayout { ProgramGuideLayout(display: guideDisplay) }
    var audioSyncDisplay: AudioSyncDisplay { audioSync.display(audioSyncContext) }
    var canResync: Bool { screen.canResync(hasActiveChannel: activeChannel != nil) }

    // MARK: Internals

    @ObservationIgnored private var versions = PlaybackVersions()
    /// The ids the channel playing had before a reload handed the player its new `Channel`
    /// (`adoptReloadedChannel`). The work started for this playback (the attempt, the probe, a reconnect) still
    /// holds the old one and still counts. Cleared when playback stops.
    @ObservationIgnored private var adoptedChannelIDs: Set<UUID> = []
    @ObservationIgnored private var attempt: PlaybackAttempt?
    @ObservationIgnored private var attemptProxyID: Int?
    /// What the item's tracks said last time they were read; the picture size is added on every update.
    @ObservationIgnored private var trackInput = EncodingReadoutInput()
    @ObservationIgnored private var encodingDelay: Task<Void, Never>?
    @ObservationIgnored private var trackLoad: Task<Void, Never>?
    @ObservationIgnored private var probe: Task<Void, Never>?

    @ObservationIgnored private let proxy = AudioSyncProxy()
    @ObservationIgnored private var proxyEvents: Task<Void, Never>?
    @ObservationIgnored private let probeSession = URLSession(configuration: .ephemeral)

    /// The program guide of the loaded catalog, or nil before one has loaded. A newly loaded catalog replaces it
    /// (`catalogLoaded`), and a view that reads it follows the replacement. The channel list and the guide grid
    /// ask it what is on.
    private(set) var programGuide: ProgramGuideService?
    @ObservationIgnored private var guideRequest: (id: Int, task: Task<Void, Never>)?
    @ObservationIgnored private var guideRequestCount = 0
    @ObservationIgnored private var guideListings: [ProgramListing] = []
    @ObservationIgnored private var lastGuideFetch: Date?
    @ObservationIgnored private var guideClock: Task<Void, Never>?

    init() {
        // `events` has exactly one consumer: this task, for the controller's whole life.
        let events = proxy.events
        proxyEvents = Task { [weak self] in
            for await event in events {
                self?.handleProxyEvent(event)
            }
        }
    }

    // MARK: Hand-off points

    /// Start (or restart) playback (`StartPlayback`). Called by the library.
    func play(_ channel: Channel) {
        startPlayback(channel, isManualResync: false)
    }

    /// A new catalog loaded: replace the program guide service (`ReplaceProgramGuide`).
    ///
    /// A reload makes every channel anew, so `playing` is the new catalog's channel for the one playing (found
    /// by `ChannelCatalog.counterpart(of:)`), or nil when the catalog has none. The player takes it in place of
    /// the old one without restarting the stream, and the card asks the new service for its guide; until it
    /// answers, the card keeps the programmes it had. A channel the new catalog lacks plays on with no guide.
    func catalogLoaded(_ channels: [Channel], playing: Channel?) {
        let adopted = playing.map(adoptReloadedChannel) ?? false
        let shown = (listings: guideListings, fetched: lastGuideFetch)
        cancelProgramGuideSelection()
        let previous = programGuide
        #if DEBUG
        let service = ProgramGuideService(channels: channels, session: DebugLaunch.guideSession ?? URLSession(configuration: .ephemeral))
        #else
        let service = ProgramGuideService(channels: channels)
        #endif
        programGuide = service
        previous?.shutDown()
        service.startBackgroundLoads()

        guard adopted, let channel = activeChannel else { return }
        if channel.guide != nil, !shown.listings.isEmpty {
            guideListings = shown.listings
            lastGuideFetch = shown.fetched
            updateProgramGuideDisplay()
            startGuideClock()
        }
        refreshProgramGuide(for: channel, playbackVersion: versions.playback)
    }

    /// Takes `channel`, the reloaded catalog's channel for the one playing, as the active channel, so the list
    /// tints its row, a click on it does not restart it, and the guide finds it. The stream is not touched.
    /// Returns false when nothing is playing.
    private func adoptReloadedChannel(_ channel: Channel) -> Bool {
        guard let current = activeChannel else { return false }
        guard current.id != channel.id else { return true }
        adoptedChannelIDs.insert(current.id)
        audioSync.channelReloaded(from: current.id, to: channel.id)
        activeChannel = channel
        return true
    }

    /// Stop everything (`Window_Closing`): the guide, playback and the A/V sync proxy.
    func shutDown() {
        programGuide?.shutDown()
        programGuide = nil
        stopPlayback()
        proxyEvents?.cancel()
        proxyEvents = nil
        let proxy = proxy
        Task { await proxy.stop() }
    }

    // MARK: Buttons

    /// `Resync_Click`.
    func resync() {
        guard canResync else { return }
        reconnectCurrentChannel(status: AudioSyncState.resyncStatus)
    }

    /// `Mute_Click`. A new player picks the mute state up when it is created.
    func toggleMute() {
        volume.toggleMute()
        attempt?.setMuted(volume.isMuted)
    }

    /// `VolumeSlider_ValueChanged`.
    func setVolume(_ level: Double) {
        volume.setLevel(level)
        attempt?.setVolume(volume.playerVolume)
    }

    func audioEarlier() { audioSync.audioEarlier() }

    func audioLater() { audioSync.audioLater() }

    /// `ApplyAudioSync_Click`.
    func applyAudioSync() {
        guard let status = audioSync.apply(audioSyncContext) else { return }
        isAudioSyncPopoverPresented = false
        reconnectCurrentChannel(status: status)
    }

    /// `ResetAudioSync_Click`.
    func resetAudioSync() {
        let status = audioSync.reset(audioSyncContext)
        isAudioSyncPopoverPresented = false
        if let status { reconnectCurrentChannel(status: status) }
    }

    // MARK: Starting

    /// `StartPlayback`.
    private func startPlayback(_ channel: Channel, isManualResync: Bool) {
        audioSync.beginChannel(channel.id)
        stopPlayback()
        let version = versions.beginPlayback()
        activeChannel = channel
        screen.start(channelName: channel.name, isManualResync: isManualResync)
        refreshProgramGuide(for: channel, playbackVersion: version)
        Task { await startAttempt(channel, version: version) }
    }

    /// `StartPlaybackAttemptAsync`. There is only the primary attempt on the Mac: no direct-transport fallback.
    private func startAttempt(_ channel: Channel, version: Int) async {
        guard isCurrentSelection(version, channel) else { return }
        let attemptVersion = versions.beginAttempt()
        let request = PlaybackRequest(channel: channel)
        do {
            var url = request.url
            var proxyID: Int?
            let offset = audioSync.appliedOffset
            if request.isHLS && offset != 0 {
                // AVPlayer has no hook into segment downloads, so a stream with an offset plays through the
                // loopback proxy, which patches the segments. The proxy leaves some URLs pointing straight at the
                // provider (keys, maps, byte-range segments, segments it had to hand back), so the asset still
                // carries the channel's user agent and Referer, as it does without the proxy.
                let playback = try await proxy.playbackURL(
                    for: request.url, offsetMilliseconds: offset, headers: request.headers)
                guard isCurrentAttempt(version, attemptVersion, channel) else {
                    await proxy.endAttempt(playback.attempt)
                    return
                }
                url = playback.url
                proxyID = playback.attempt
            }

            let attempt = PlaybackAttempt(
                url: url, request: request, volume: volume.playerVolume, isMuted: volume.isMuted
            ) { [weak self] attempt, change in
                self?.handle(change, from: attempt, channel: channel, version: version, attemptVersion: attemptVersion)
            }
            self.attempt = attempt
            attemptProxyID = proxyID
            videoPlayer = attempt.player
            attempt.play()
            if request.isHLS { startProbe(request, channel: channel, version: version, attemptVersion: attemptVersion) }
        } catch {
            guard isCurrentAttempt(version, attemptVersion, channel) else { return }
            showPlaybackError(channel.name)
        }
    }

    // MARK: Player events

    /// `UpdatePlayback`: a change counts only while its player is the current one.
    private func handle(
        _ change: PlaybackAttempt.Change, from source: PlaybackAttempt,
        channel: Channel, version: Int, attemptVersion: Int
    ) {
        guard source === attempt, activeChannel != nil,
              versions.isCurrent(playback: version, attempt: attemptVersion)
        else { return }

        switch change {
        case .opened:
            syncPlaybackState(from: source)
            showVideoWhenAvailable(source)
            screen.opened()
            updateEncodingReadout(delayedVideoNotice: false)
            loadTracks(of: source, version: version, attemptVersion: attemptVersion)
            updateEncodingDelay(source, version: version, attemptVersion: attemptVersion)
        case .failed:
            showPlaybackError(channel.name)
        case .ended:
            setIdle(status: PlayerScreenState.endedStatus)
        case .pictureSizeChanged:
            syncPlaybackState(from: source)
            showVideoWhenAvailable(source)
            updateEncodingReadout(delayedVideoNotice: false)
        case .playbackStateChanged:
            syncPlaybackState(from: source)
            showVideoWhenAvailable(source)
            updateEncodingDelay(source, version: version, attemptVersion: attemptVersion)
        case .tracksChanged:
            loadTracks(of: source, version: version, attemptVersion: attemptVersion)
        }
    }

    /// Reads the player's state when something happens, the way the WPF handlers read `PlaybackState`.
    private func syncPlaybackState(from source: PlaybackAttempt) {
        screen.playbackStateChanged(isPlaying: source.isPlaying)
    }

    /// `ShowVideoWhenAvailable`.
    private func showVideoWhenAvailable(_ source: PlaybackAttempt) {
        let size = source.pictureSize
        screen.pictureReported(width: size.width, height: size.height)
    }

    // MARK: Encoding readout

    /// `UpdateEncodingReadout`.
    private func updateEncodingReadout(delayedVideoNotice: Bool) {
        guard let attempt else { return }
        var input = trackInput
        let size = attempt.pictureSize
        input.outputWidth = size.width
        input.outputHeight = size.height
        encoding.update(input, delayedVideoNotice: delayedVideoNotice)
    }

    /// The tracks changed (or the stream opened): read them again, then refresh the readout. Windows does this
    /// in the track event handlers; AVFoundation needs an asynchronous load first.
    private func loadTracks(of source: PlaybackAttempt, version: Int, attemptVersion: Int) {
        trackLoad?.cancel()
        trackLoad = Task { [weak self] in
            let input = await source.loadEncodingTracks()
            guard let self, !Task.isCancelled, source === self.attempt, self.activeChannel != nil,
                  self.versions.isCurrent(playback: version, attempt: attemptVersion)
            else { return }
            self.trackInput = input
            self.updateEncodingReadout(delayedVideoNotice: false)
            self.updateEncodingDelay(source, version: version, attemptVersion: attemptVersion)
        }
    }

    /// `UpdateEncodingDelay`: 5 s of playing with no picture earns the audio-only readout. Every call starts
    /// the wait again.
    private func updateEncodingDelay(_ source: PlaybackAttempt, version: Int, attemptVersion: Int) {
        cancelEncodingDelay()
        guard source === attempt, source.isPlaying else { return }
        encodingDelay = Task { [weak self] in
            try? await Task.sleep(for: PlaybackTiming.videoNoticeDelay)
            guard let self, !Task.isCancelled,
                  self.versions.isCurrent(playback: version, attempt: attemptVersion),
                  source === self.attempt, source.isPlaying
            else { return }
            // `ShouldTryDirectTransport` is always false on the Mac.
            self.updateEncodingReadout(delayedVideoNotice: true)
        }
    }

    private func cancelEncodingDelay() {
        encodingDelay?.cancel()
        encodingDelay = nil
    }

    // MARK: Stopping

    /// `StopPlayback`.
    private func stopPlayback() {
        versions.beginPlayback()
        activeChannel = nil
        adoptedChannelIDs = []
        cancelProgramGuideSelection()
        screen.stop()
        releasePlaybackResources()
    }

    /// `ReleasePlaybackResources`.
    private func releasePlaybackResources() {
        versions.releaseAttempt()
        audioSync.releasePlayback()
        cancelEncodingDelay()
        trackLoad?.cancel()
        trackLoad = nil
        probe?.cancel()
        probe = nil
        trackInput = EncodingReadoutInput()
        encoding.reset()
        screen.releasePlayback()
        attempt?.tearDown()
        attempt = nil
        videoPlayer = nil
        if let id = attemptProxyID {
            attemptProxyID = nil
            let proxy = proxy
            Task { await proxy.endAttempt(id) }
        }
    }

    /// `SetIdle`.
    private func setIdle(status: String) {
        stopPlayback()
        screen.setIdle(status: status)
    }

    /// `ShowPlaybackError`.
    private func showPlaybackError(_ channelName: String) {
        stopPlayback()
        screen.showError(channelName: channelName)
    }

    // MARK: Reconnecting

    /// `ReconnectCurrentChannelAsync`: stop, show "Connecting…" with `status`, and start again after 250 ms as a
    /// manual resync.
    private func reconnectCurrentChannel(status: String) {
        guard let channel = activeChannel else { return }
        stopPlayback()
        activeChannel = channel
        let version = versions.playback
        screen.reconnect(channelName: channel.name, status: status)
        audioSync.setStatus(status)

        Task { [weak self] in
            try? await Task.sleep(for: PlaybackTiming.reconnectDelay)
            guard let self, self.isCurrentSelection(version, channel) else { return }
            self.startPlayback(channel, isManualResync: true)
        }
    }

    // MARK: Guards

    /// `IsCurrentSelection`.
    private func isCurrentSelection(_ version: Int, _ channel: Channel) -> Bool {
        versions.isCurrent(playback: version) && isActive(channel)
    }

    /// `IsCurrentAttempt`.
    private func isCurrentAttempt(_ version: Int, _ attemptVersion: Int, _ channel: Channel) -> Bool {
        versions.isCurrent(playback: version, attempt: attemptVersion) && isActive(channel)
    }

    /// `ReferenceEquals(_activeChannel, channel)`, where the channel may also be the one a reload replaced.
    private func isActive(_ channel: Channel) -> Bool {
        activeChannel?.id == channel.id || adoptedChannelIDs.contains(channel.id)
    }

    // MARK: A/V sync

    private var audioSyncContext: AudioSyncContext {
        AudioSyncContext(
            isHLSChannelActive: activeChannel.map { PlaybackRequest.isHLS($0.streamURL) } ?? false,
            isResyncing: screen.isResyncing)
    }

    /// Windows learns a stream is a candidate when its first `.ts` segment is requested. AVPlayer gives no such
    /// hook, so the Mac reads the playlist once the attempt starts.
    private func startProbe(_ request: PlaybackRequest, channel: Channel, version: Int, attemptVersion: Int) {
        probe?.cancel()
        let session = probeSession
        probe = Task { [weak self] in
            let isCandidate = await AudioSyncProbe.isCandidate(
                playlistURL: request.url, headers: request.headers, session: session)
            guard let self, !Task.isCancelled, isCandidate,
                  self.isCurrentAttempt(version, attemptVersion, channel)
            else { return }
            self.audioSync.markCandidate()
        }
    }

    /// `ReportAudioSyncStatus`: an outcome counts only for the current attempt, and only at the applied offset
    /// (`AudioSyncState.report` checks the offset).
    private func handleProxyEvent(_ event: AudioSyncEvent) {
        guard activeChannel != nil, let id = attemptProxyID, event.attempt == id else { return }
        audioSync.report(event)
    }

    // MARK: Program guide

    /// `RefreshProgramGuideAsync`.
    private func refreshProgramGuide(for channel: Channel, playbackVersion: Int) {
        guard let service = programGuide, channel.guide != nil, isCurrentSelection(playbackVersion, channel) else {
            clearProgramGuideDisplay()
            return
        }

        guideRequest?.task.cancel()
        guideRequestCount += 1
        let id = guideRequestCount
        let task = Task { [weak self] in
            let listings: [ProgramListing]
            do {
                listings = try await service.listings(for: channel)
            } catch {
                // `CancellationError`: a newer request, or the selection moved on.
                self?.finishGuideRequest(id)
                return
            }
            self?.guideListingsArrived(
                listings, id: id, service: service, channel: channel, playbackVersion: playbackVersion)
        }
        guideRequest = (id, task)
    }

    private func guideListingsArrived(
        _ listings: [ProgramListing], id: Int, service: ProgramGuideService,
        channel: Channel, playbackVersion: Int
    ) {
        defer { finishGuideRequest(id) }
        guard guideRequest?.id == id, service === programGuide,
              isCurrentSelection(playbackVersion, channel)
        else { return }
        guideListings = listings
        lastGuideFetch = Date()
        updateProgramGuideDisplay()
        // Keep retry and refresh ticks alive while this guide-backed channel is active; a transient failure
        // stays hidden and can recover without a reselect.
        startGuideClock()
    }

    private func finishGuideRequest(_ id: Int) {
        if guideRequest?.id == id { guideRequest = nil }
    }

    /// `GuideClock_Tick`.
    private func guideClockTicked() {
        updateProgramGuideDisplay()
        if guideRequest == nil, let channel = activeChannel,
           ProgramGuideTiming.isRefetchDue(lastFetch: lastGuideFetch, now: Date()) {
            refreshProgramGuide(for: channel, playbackVersion: versions.playback)
        }
    }

    private func startGuideClock() {
        guard guideClock == nil else { return }
        guideClock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(ProgramGuideTiming.tickInterval))
                guard !Task.isCancelled else { return }
                self?.guideClockTicked()
            }
        }
    }

    /// `UpdateProgramGuideDisplay`.
    private func updateProgramGuideDisplay() {
        let now = Date()
        guard activeChannel != nil, !guideListings.isEmpty,
              let display = ProgramGuideDisplay.make(listings: guideListings, now: now)
        else {
            clearProgramGuideDisplay()
            return
        }
        guideDisplay = display
        nowPlayingCard = NowPlayingCardContent.make(listings: guideListings, now: now)
    }

    /// `CancelProgramGuideSelection`.
    private func cancelProgramGuideSelection() {
        guideRequest?.task.cancel()
        guideRequest = nil
        guideClock?.cancel()
        guideClock = nil
        guideListings = []
        lastGuideFetch = nil
        clearProgramGuideDisplay()
    }

    /// `ClearProgramGuideDisplay`.
    private func clearProgramGuideDisplay() {
        guideDisplay = nil
        nowPlayingCard = nil
    }
}
