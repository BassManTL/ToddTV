import Foundation
import Testing
@testable import ToddTVCore

@Suite struct PlaybackScreenStateTests {
    /// A screen that is playing a channel with a picture.
    private func playingScreen() -> PlayerScreenState {
        var screen = PlayerScreenState()
        screen.start(channelName: "News 24", isManualResync: false)
        screen.opened()
        screen.playbackStateChanged(isPlaying: true)
        screen.pictureReported(width: 1280, height: 720)
        return screen
    }

    @Test func startsIdle() {
        let screen = PlayerScreenState()
        #expect(screen.panel == .idle)
        #expect(screen.title == "Player")
        #expect(screen.statusText == nil)
        #expect(screen.errorChannelName == "")
        #expect(!screen.isVideoVisible)
        #expect(!screen.isPlaying)
        #expect(!screen.isResyncing)
    }

    // MARK: Start

    @Test func startShowsConnectingUnderTheChannelName() {
        var screen = PlayerScreenState()
        screen.start(channelName: "News 24", isManualResync: false)
        #expect(screen.panel == .loading)
        #expect(screen.title == "News 24")
        #expect(screen.statusText == nil)
        #expect(!screen.isResyncing)
    }

    @Test func startClearsAnOldStatusLine() {
        var screen = PlayerScreenState()
        screen.setIdle(status: PlayerScreenState.endedStatus)
        #expect(screen.statusText == "Playback ended.")
        screen.start(channelName: "News 24", isManualResync: false)
        #expect(screen.statusText == nil)
    }

    @Test func startLeavesTheErrorPanel() {
        var screen = PlayerScreenState()
        screen.showError(channelName: "Broken")
        screen.start(channelName: "News 24", isManualResync: false)
        #expect(screen.panel == .loading)
        #expect(screen.title == "News 24")
    }

    @Test func aManualResyncStartIsMarked() {
        var screen = PlayerScreenState()
        screen.start(channelName: "News 24", isManualResync: true)
        #expect(screen.isResyncing)
    }

    // MARK: Opened and playing

    @Test func openedRemovesTheConnectingPanel() {
        var screen = PlayerScreenState()
        screen.start(channelName: "News 24", isManualResync: false)
        screen.opened()
        #expect(screen.panel == .video)
        #expect(screen.statusText == nil)
    }

    @Test func openedClearsTheStatusLineWhileResyncing() {
        var screen = PlayerScreenState()
        screen.reconnect(channelName: "News 24", status: "Reconnecting…")
        screen.start(channelName: "News 24", isManualResync: true)
        screen.opened()
        #expect(screen.statusText == nil)
        #expect(screen.panel == .video)
    }

    @Test func openedLeavesAnotherPanelAlone() {
        var screen = PlayerScreenState()
        screen.opened()
        #expect(screen.panel == .idle)
    }

    @Test func playingEndsAResync() {
        var screen = PlayerScreenState()
        screen.start(channelName: "News 24", isManualResync: true)
        screen.opened()
        screen.playbackStateChanged(isPlaying: false)
        #expect(screen.isResyncing)
        screen.playbackStateChanged(isPlaying: true)
        #expect(!screen.isResyncing)
        #expect(screen.isPlaying)
    }

    // MARK: Video

    @Test func videoWaitsForPlayingAndAPicture() {
        var screen = PlayerScreenState()
        screen.start(channelName: "News 24", isManualResync: false)
        screen.opened()

        screen.pictureReported(width: 1280, height: 720)
        #expect(!screen.isVideoVisible)  // not playing yet

        screen.playbackStateChanged(isPlaying: true)
        screen.pictureReported(width: 0, height: 0)
        #expect(!screen.isVideoVisible)  // audio only
        screen.pictureReported(width: 1280, height: 0)
        #expect(!screen.isVideoVisible)
        screen.pictureReported(width: 0, height: 720)
        #expect(!screen.isVideoVisible)

        screen.pictureReported(width: 1280, height: 720)
        #expect(screen.isVideoVisible)
    }

    @Test func videoStaysOnceShownEvenIfPlaybackStalls() {
        var screen = playingScreen()
        screen.playbackStateChanged(isPlaying: false)
        screen.pictureReported(width: 0, height: 0)
        #expect(screen.isVideoVisible)
    }

    // MARK: Failed

    @Test func failureShowsTheErrorPanel() {
        var screen = playingScreen()
        screen.showError(channelName: "News 24")
        #expect(screen.panel == .error)
        #expect(screen.errorChannelName == "News 24")
        #expect(screen.title == "Playback error")
        #expect(screen.statusText == nil)
        #expect(!screen.isVideoVisible)
        #expect(!screen.isPlaying)
        #expect(!screen.isResyncing)
    }

    @Test func failureWhileConnectingDropsTheStatusLine() {
        var screen = PlayerScreenState()
        screen.reconnect(channelName: "News 24", status: "Reconnecting…")
        screen.showError(channelName: "News 24")
        #expect(screen.statusText == nil)
        #expect(!screen.isResyncing)
    }

    // MARK: Ended

    @Test func endShowsIdleWithAStatusLine() {
        var screen = playingScreen()
        screen.setIdle(status: PlayerScreenState.endedStatus)
        #expect(screen.panel == .idle)
        #expect(screen.title == "Player")
        #expect(screen.statusText == "Playback ended.")
        #expect(!screen.isVideoVisible)
        #expect(!screen.isPlaying)
    }

    // MARK: Stop

    @Test func stopHidesTheVideoButLeavesThePanelAndTitle() {
        var screen = playingScreen()
        screen.stop()
        #expect(!screen.isVideoVisible)
        #expect(!screen.isPlaying)
        #expect(screen.panel == .video)
        #expect(screen.title == "News 24")
    }

    @Test func stopEndsAResync() {
        var screen = PlayerScreenState()
        screen.start(channelName: "News 24", isManualResync: true)
        screen.stop()
        #expect(!screen.isResyncing)
    }

    @Test func releasingThePlaybackKeepsTheResyncFlag() {
        var screen = PlayerScreenState()
        screen.start(channelName: "News 24", isManualResync: true)
        screen.playbackStateChanged(isPlaying: true)
        screen.playbackStateChanged(isPlaying: false)
        screen.start(channelName: "News 24", isManualResync: true)
        screen.releasePlayback()
        #expect(screen.isResyncing)
        #expect(!screen.isPlaying)
    }

    // MARK: Resync

    @Test func reconnectShowsConnectingWithTheStatus() {
        var screen = playingScreen()
        screen.reconnect(channelName: "News 24", status: "Reconnecting…")
        #expect(screen.panel == .loading)
        #expect(screen.title == "News 24")
        #expect(screen.statusText == "Reconnecting…")
        #expect(screen.isResyncing)
        #expect(!screen.isVideoVisible)
        #expect(!screen.isPlaying)
    }

    @Test func reconnectAfterAnErrorLeavesTheErrorPanel() {
        var screen = PlayerScreenState()
        screen.showError(channelName: "Broken")
        screen.reconnect(channelName: "Broken", status: "Reconnecting…")
        #expect(screen.panel == .loading)
        #expect(screen.title == "Broken")
    }

    @Test func theRestartAfterAReconnectDropsTheStatusLine() {
        var screen = PlayerScreenState()
        screen.reconnect(channelName: "News 24", status: "Reconnecting…")
        screen.stop()
        screen.start(channelName: "News 24", isManualResync: true)
        #expect(screen.statusText == nil)
        #expect(screen.isResyncing)
        #expect(screen.panel == .loading)
    }

    // MARK: Resync button

    @Test func resyncNeedsPlayingAnActiveChannelAndNoResync() {
        var screen = playingScreen()
        #expect(screen.canResync(hasActiveChannel: true))
        #expect(!screen.canResync(hasActiveChannel: false))

        screen.playbackStateChanged(isPlaying: false)
        #expect(!screen.canResync(hasActiveChannel: true))

        var resyncing = PlayerScreenState()
        resyncing.start(channelName: "News 24", isManualResync: true)
        resyncing.opened()
        resyncing.playbackStateChanged(isPlaying: true)
        // Reaching "playing" ended the resync, so Resync is back.
        #expect(resyncing.canResync(hasActiveChannel: true))
        resyncing.reconnect(channelName: "News 24", status: "Reconnecting…")
        #expect(!resyncing.canResync(hasActiveChannel: true))
    }

    @Test func connectingIsNotResyncable() {
        var screen = PlayerScreenState()
        screen.start(channelName: "News 24", isManualResync: false)
        #expect(!screen.canResync(hasActiveChannel: true))
    }
}

@Suite struct PlaybackVersionsTests {
    @Test func startsAtZero() {
        let versions = PlaybackVersions()
        #expect(versions.playback == 0)
        #expect(versions.attempt == 0)
    }

    @Test func aNewSelectionInvalidatesEarlierCallbacks() {
        var versions = PlaybackVersions()
        let first = versions.beginPlayback()
        let attempt = versions.beginAttempt()
        #expect(versions.isCurrent(playback: first))
        #expect(versions.isCurrent(playback: first, attempt: attempt))

        let second = versions.beginPlayback()
        #expect(second != first)
        #expect(!versions.isCurrent(playback: first))
        #expect(!versions.isCurrent(playback: first, attempt: attempt))
        // The attempt number alone is not enough: it belongs to the old selection.
        #expect(!versions.isCurrent(playback: first, attempt: versions.attempt))
    }

    @Test func aNewAttemptInvalidatesTheOldPlayer() {
        var versions = PlaybackVersions()
        let version = versions.beginPlayback()
        let old = versions.beginAttempt()
        let new = versions.beginAttempt()
        #expect(!versions.isCurrent(playback: version, attempt: old))
        #expect(versions.isCurrent(playback: version, attempt: new))
        // The selection itself is still current.
        #expect(versions.isCurrent(playback: version))
    }

    @Test func releasingTheAttemptInvalidatesItsCallbacksButNotTheSelection() {
        var versions = PlaybackVersions()
        let version = versions.beginPlayback()
        let attempt = versions.beginAttempt()
        versions.releaseAttempt()
        #expect(!versions.isCurrent(playback: version, attempt: attempt))
        #expect(versions.isCurrent(playback: version))
    }

    @Test func stopThenStartGivesAFreshSelection() {
        var versions = PlaybackVersions()
        let first = versions.beginPlayback()
        _ = versions.beginAttempt()
        // StopPlayback, then StartPlayback's own increment.
        versions.beginPlayback()
        versions.releaseAttempt()
        let second = versions.beginPlayback()
        #expect(second > first)
        #expect(!versions.isCurrent(playback: first))
        #expect(versions.isCurrent(playback: second))
    }
}
