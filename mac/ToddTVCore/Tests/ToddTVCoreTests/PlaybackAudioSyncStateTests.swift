import Foundation
import Testing
@testable import ToddTVCore

@Suite struct PlaybackAudioSyncStateTests {
    private let playingHLS = AudioSyncContext(isHLSChannelActive: true, isResyncing: false)
    private let resyncingHLS = AudioSyncContext(isHLSChannelActive: true, isResyncing: true)
    private let noHLS = AudioSyncContext(isHLSChannelActive: false, isResyncing: false)

    /// A state on an HLS channel whose stream was found to be a candidate.
    private func candidateState() -> AudioSyncState {
        var state = AudioSyncState()
        state.beginChannel(UUID())
        state.markCandidate()
        return state
    }

    // MARK: Starting state

    @Test func startsOffWithTheDefaultStatus() {
        let state = AudioSyncState()
        let display = state.display(noHLS)
        #expect(display.statusText == "Available only for regular, unencrypted HLS MPEG-TS with H.264/AAC.")
        #expect(display.buttonLabel == "A/V Sync")
        #expect(display.offsetText == "0 ms")
        #expect(!display.isButtonEnabled)
        #expect(!display.isEarlierEnabled)
        #expect(!display.isLaterEnabled)
        #expect(!display.isApplyEnabled)
        #expect(!display.isResetEnabled)
    }

    // MARK: Channel changes

    @Test func aNewChannelResetsTheOffsetsAndStatus() {
        var state = candidateState()
        state.audioLater()
        _ = state.apply(playingHLS)
        #expect(state.appliedOffset == 50)

        let changed = state.beginChannel(UUID())
        #expect(changed)
        #expect(state.pendingOffset == 0)
        #expect(state.appliedOffset == 0)
        #expect(state.statusText == AudioSyncState.defaultStatus)
    }

    @Test func theSameChannelKeepsItsOffsetsAcrossAResync() {
        var state = AudioSyncState()
        let id = UUID()
        let first = state.beginChannel(id)
        #expect(first)
        state.markCandidate()
        state.audioLater()
        state.audioLater()
        _ = state.apply(playingHLS)
        state.audioLater()

        let again = state.beginChannel(id)
        #expect(!again)
        #expect(state.pendingOffset == 150)
        #expect(state.appliedOffset == 100)
        // The status is not reset either.
        #expect(state.statusText == "Pending: audio 150 ms later (audio delayed). Choose Apply once.")
    }

    @Test func aReloadedChannelKeepsItsOffsetsUnderItsNewID() {
        var state = AudioSyncState()
        let old = UUID()
        state.beginChannel(old)
        state.markCandidate()
        state.audioLater()
        _ = state.apply(playingHLS)

        let new = UUID()
        state.channelReloaded(from: old, to: new)
        #expect(state.channelID == new)
        // The Resync after the reload starts the new id: the same channel, so nothing is reset.
        let changed = state.beginChannel(new)
        #expect(!changed)
        #expect(state.appliedOffset == 50)
        #expect(state.pendingOffset == 50)
    }

    @Test func aReloadOfAnotherChannelLeavesTheOffsetsAlone() {
        var state = AudioSyncState()
        let playing = UUID()
        state.beginChannel(playing)
        state.channelReloaded(from: UUID(), to: UUID())
        #expect(state.channelID == playing)
    }

    @Test func releasingThePlaybackForgetsCandidateAndConfirmation() {
        var state = candidateState()
        state.audioLater()
        _ = state.apply(playingHLS)
        state.report(AudioSyncEvent(attempt: 1, offsetMilliseconds: 50, kind: .patched))
        #expect(state.isCandidate)
        #expect(state.isPatchConfirmed)

        state.releasePlayback()
        #expect(!state.isCandidate)
        #expect(!state.isPatchConfirmed)
        // The offsets stay.
        #expect(state.appliedOffset == 50)
    }

    // MARK: Candidate

    @Test func aCandidateShowsTheDetectedHintWhileNothingIsApplied() {
        var state = AudioSyncState()
        state.beginChannel(UUID())
        state.markCandidate()
        #expect(state.isCandidate)
        #expect(state.statusText == "MPEG-TS media segments detected. Apply a signed offset to verify H.264/AAC timing support.")
    }

    @Test func aCandidateKeepsTheStatusWhileAnOffsetIsApplied() {
        var state = candidateState()
        state.audioLater()
        _ = state.apply(playingHLS)
        state.releasePlayback()
        let before = state.statusText
        state.markCandidate()
        #expect(state.isCandidate)
        #expect(state.statusText == before)
    }

    // MARK: Steps

    @Test func stepsAre50msAndStopAtOneSecond() {
        var state = candidateState()
        for _ in 0..<30 { state.audioLater() }
        #expect(state.pendingOffset == 1000)
        #expect(!state.display(playingHLS).isLaterEnabled)
        #expect(state.display(playingHLS).isEarlierEnabled)
        state.audioLater()
        #expect(state.pendingOffset == 1000)

        for _ in 0..<50 { state.audioEarlier() }
        #expect(state.pendingOffset == -1000)
        #expect(state.display(playingHLS).isLaterEnabled)
        #expect(!state.display(playingHLS).isEarlierEnabled)
        state.audioEarlier()
        #expect(state.pendingOffset == -1000)
    }

    @Test func stepsExplainThemselves() {
        var state = candidateState()
        state.audioLater()
        #expect(state.statusText == "Pending: audio 50 ms later (audio delayed). Choose Apply once.")
        state.audioEarlier()
        state.audioEarlier()
        #expect(state.pendingOffset == -50)
        #expect(state.statusText == "Pending: audio 50 ms earlier (video delayed). Choose Apply once.")
        state.audioEarlier()
        #expect(state.statusText == "Pending: audio 100 ms earlier (video delayed). Choose Apply once.")
    }

    @Test func offsetTextIsSigned() {
        var state = candidateState()
        #expect(state.display(playingHLS).offsetText == "0 ms")
        state.audioLater()
        #expect(state.display(playingHLS).offsetText == "+50 ms")
        state.audioEarlier()
        #expect(state.display(playingHLS).offsetText == "0 ms")
        state.audioEarlier()
        #expect(state.display(playingHLS).offsetText == "-50 ms")
        for _ in 0..<19 { state.audioEarlier() }
        #expect(state.display(playingHLS).offsetText == "-1000 ms")
    }

    // MARK: Apply

    @Test func applyTakesThePendingOffsetAndReconnects() {
        var state = candidateState()
        state.audioLater()
        let status = state.apply(playingHLS)
        #expect(status == "Reconnecting and checking MPEG-TS segments…")
        #expect(state.appliedOffset == 50)
    }

    @Test func applyingZeroReconnectsWithoutSegmentChanges() {
        var state = candidateState()
        state.audioLater()
        _ = state.apply(playingHLS)
        state.audioEarlier()
        let reconnect = state.apply(playingHLS)
        #expect(reconnect == "Audio sync reset; reconnecting without segment changes…")
        #expect(state.appliedOffset == 0)
    }

    @Test func applyDoesNothingWithoutAnHLSChannel() {
        var state = candidateState()
        state.audioLater()
        let reconnect = state.apply(noHLS)
        #expect(reconnect == nil)
        #expect(state.appliedOffset == 0)
    }

    @Test func applyDoesNothingUntilTheStreamIsACandidate() {
        var state = AudioSyncState()
        state.beginChannel(UUID())
        state.audioLater()
        let reconnect = state.apply(playingHLS)
        #expect(reconnect == nil)
        #expect(state.appliedOffset == 0)
    }

    @Test func applyDoesNothingDuringAResync() {
        var state = candidateState()
        state.audioLater()
        let reconnect = state.apply(resyncingHLS)
        #expect(reconnect == nil)
        #expect(state.appliedOffset == 0)
    }

    // MARK: Reset

    @Test func resetClearsBothOffsetsAndReconnectsWhenOneWasApplied() {
        var state = candidateState()
        state.audioLater()
        _ = state.apply(playingHLS)
        state.audioLater()

        let reconnect = state.reset(playingHLS)

        #expect(reconnect == "Audio sync reset; reconnecting without segment changes…")
        #expect(state.pendingOffset == 0)
        #expect(state.appliedOffset == 0)
        #expect(state.statusText == "Audio sync reset.")
    }

    @Test func resetOfAPendingOffsetOnlyDoesNotReconnect() {
        var state = candidateState()
        state.audioLater()
        let reconnect = state.reset(playingHLS)
        #expect(reconnect == nil)
        #expect(state.pendingOffset == 0)
        #expect(state.statusText == "Audio sync reset.")
    }

    @Test func resetDuringAResyncClearsTheOffsetsButDoesNotReconnect() {
        var state = candidateState()
        state.audioLater()
        _ = state.apply(playingHLS)
        let reconnect = state.reset(resyncingHLS)
        #expect(reconnect == nil)
        #expect(state.appliedOffset == 0)
    }

    @Test func resetWithoutAnHLSChannelDoesNotReconnect() {
        var state = candidateState()
        state.audioLater()
        _ = state.apply(playingHLS)
        let reconnect = state.reset(noHLS)
        #expect(reconnect == nil)
        #expect(state.appliedOffset == 0)
    }

    // MARK: Segment outcomes

    @Test func aPatchedSegmentConfirmsAndShowsTheCorrection() {
        var state = candidateState()
        state.audioLater()
        _ = state.apply(playingHLS)
        state.report(AudioSyncEvent(attempt: 3, offsetMilliseconds: 50, kind: .patched))
        #expect(state.isPatchConfirmed)
        #expect(state.statusText == "Audio delayed 50 ms on compatible MPEG-TS segments.")
        #expect(state.display(playingHLS).buttonLabel == "Sync +50 ms")
    }

    @Test func aNegativeOffsetDelaysVideo() {
        var state = candidateState()
        state.audioEarlier()
        state.audioEarlier()
        _ = state.apply(playingHLS)
        state.report(AudioSyncEvent(attempt: 3, offsetMilliseconds: -100, kind: .patched))
        #expect(state.statusText == "Video delayed 100 ms on compatible MPEG-TS segments.")
        #expect(state.display(playingHLS).buttonLabel == "Sync -100 ms")
    }

    @Test func anUnsupportedSegmentDoesNotConfirm() {
        var state = candidateState()
        state.audioLater()
        _ = state.apply(playingHLS)
        state.report(AudioSyncEvent(attempt: 3, offsetMilliseconds: 50, kind: .unsupported(detail: "Not H.264.")))
        #expect(!state.isPatchConfirmed)
        #expect(state.statusText == "Audio sync unsupported for this segment (Not H.264.) Playback is unchanged.")
        #expect(state.display(playingHLS).buttonLabel == "A/V Sync")
    }

    @Test func aFailedSegmentKeepsStockPlayback() {
        var state = candidateState()
        state.audioLater()
        _ = state.apply(playingHLS)
        state.report(AudioSyncEvent(attempt: 3, offsetMilliseconds: 50, kind: .failed))
        #expect(!state.isPatchConfirmed)
        #expect(state.statusText == "Audio sync could not inspect this segment; stock playback continues.")
    }

    @Test func outcomesForAnotherOffsetAreDropped() {
        var state = candidateState()
        state.audioLater()
        _ = state.apply(playingHLS)
        let before = state
        state.report(AudioSyncEvent(attempt: 2, offsetMilliseconds: 100, kind: .patched))
        #expect(state == before)
        #expect(!state.isPatchConfirmed)
    }

    @Test func theLabelReturnsToPlainWhenTheOffsetGoesBackToZero() {
        var state = candidateState()
        state.audioLater()
        _ = state.apply(playingHLS)
        state.report(AudioSyncEvent(attempt: 1, offsetMilliseconds: 50, kind: .patched))
        state.audioEarlier()
        _ = state.apply(playingHLS)
        #expect(state.display(playingHLS).buttonLabel == "A/V Sync")
    }

    // MARK: Enabled states

    @Test func buttonStatesForACandidateWithNothingPending() {
        let display = candidateState().display(playingHLS)
        #expect(display.isButtonEnabled)
        #expect(display.isEarlierEnabled)
        #expect(display.isLaterEnabled)
        #expect(!display.isApplyEnabled)  // pending == applied
        #expect(!display.isResetEnabled)  // nothing to reset
    }

    @Test func buttonStatesWithAPendingOffset() {
        var state = candidateState()
        state.audioLater()
        let display = state.display(playingHLS)
        #expect(display.isApplyEnabled)
        #expect(display.isResetEnabled)
    }

    @Test func aNonCandidateCanStillOpenToResetAnOffset() {
        var state = candidateState()
        state.audioLater()
        _ = state.apply(playingHLS)
        // The reconnect released the playback and the probe has not answered yet.
        state.releasePlayback()
        let display = state.display(playingHLS)
        #expect(display.isButtonEnabled)
        #expect(display.isResetEnabled)
        #expect(!display.isEarlierEnabled)
        #expect(!display.isLaterEnabled)
        #expect(!display.isApplyEnabled)
    }

    @Test func aNonCandidateWithNothingSetIsDisabled() {
        var state = candidateState()
        state.releasePlayback()
        let display = state.display(playingHLS)
        #expect(!display.isButtonEnabled)
        #expect(!display.isResetEnabled)
    }

    @Test func aResyncDisablesEverythingThatReconnects() {
        var state = candidateState()
        state.audioLater()
        let display = state.display(resyncingHLS)
        #expect(!display.isButtonEnabled)
        #expect(!display.isApplyEnabled)
        #expect(!display.isResetEnabled)
        // Stepping the pending offset is still allowed.
        #expect(display.isEarlierEnabled)
        #expect(display.isLaterEnabled)
    }

    @Test func withoutAnHLSChannelNothingIsEnabled() {
        var state = candidateState()
        state.audioLater()
        let display = state.display(noHLS)
        #expect(!display.isButtonEnabled)
        #expect(!display.isEarlierEnabled)
        #expect(!display.isLaterEnabled)
        #expect(!display.isApplyEnabled)
        #expect(!display.isResetEnabled)
    }

    @Test func setStatusReplacesTheText() {
        var state = AudioSyncState()
        state.setStatus(AudioSyncState.resyncStatus)
        #expect(state.display(noHLS).statusText == "Reconnecting…")
    }
}
