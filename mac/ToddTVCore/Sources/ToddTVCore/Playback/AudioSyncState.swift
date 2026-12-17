import Foundation

/// What the A/V Sync button and popup need to know about the player. The window decides these, not the
/// A/V sync state.
public struct AudioSyncContext: Sendable, Equatable {
    /// A channel is active and its stream is HLS (`_activeChannel is not null && IsHlsUri(...)`).
    public var isHLSChannelActive: Bool
    /// A manual resync or reconnect is under way (`_resyncInProgress`).
    public var isResyncing: Bool

    public init(isHLSChannelActive: Bool, isResyncing: Bool) {
        self.isHLSChannelActive = isHLSChannelActive
        self.isResyncing = isResyncing
    }
}

/// Everything the A/V Sync button and popup show, worked out from `AudioSyncState` and its context
/// (`UpdateAudioSyncDisplay`).
public struct AudioSyncDisplay: Sendable, Equatable {
    public var isButtonEnabled: Bool
    /// "A/V Sync", or "Sync +200 ms" once a patch has been confirmed.
    public var buttonLabel: String
    /// The pending offset in the popup's corner: "0 ms", "+50 ms", "-100 ms".
    public var offsetText: String
    public var isEarlierEnabled: Bool
    public var isLaterEnabled: Bool
    public var isApplyEnabled: Bool
    public var isResetEnabled: Bool
    public var statusText: String
}

/// The A/V sync fields and rules of `MainWindow.xaml.cs`: the pending and applied offsets, whether the stream
/// is a candidate, and the popup's status line.
///
/// Offsets are signed milliseconds: positive delays audio, negative delays video.
public struct AudioSyncState: Sendable, Equatable {
    /// `MaximumAudioSyncStepMs`: the offset never goes past ±1000 ms.
    public static let maximumOffsetMilliseconds = 1000
    public static let stepMilliseconds = 50

    public static let defaultStatus = "Available only for regular, unencrypted HLS MPEG-TS with H.264/AAC."
    public static let candidateStatus =
        "MPEG-TS media segments detected. Apply a signed offset to verify H.264/AAC timing support."
    public static let resetStatus = "Audio sync reset."
    /// Shown while reconnecting after a reset.
    public static let resetReconnectStatus = "Audio sync reset; reconnecting without segment changes…"
    public static let applyReconnectStatus = "Reconnecting and checking MPEG-TS segments…"
    /// The plain Resync button's status.
    public static let resyncStatus = "Reconnecting…"

    /// The channel the offsets belong to (`_audioSyncChannel`).
    public private(set) var channelID: UUID?
    public private(set) var pendingOffset = 0
    public private(set) var appliedOffset = 0
    /// The stream has MPEG-TS media segments the engine can work on (`_audioSyncTsCandidate`).
    public private(set) var isCandidate = false
    /// A segment was patched on this playback (`_audioSyncPatchConfirmed`).
    public private(set) var isPatchConfirmed = false
    public private(set) var statusText = AudioSyncState.defaultStatus

    public init() {}

    // MARK: Channel and playback lifetime

    /// `StartPlayback`'s first lines. A different channel starts over with both offsets at 0 and the default
    /// status; the same channel (a resync) keeps them. Returns `true` when the channel changed.
    @discardableResult
    public mutating func beginChannel(_ id: UUID) -> Bool {
        guard id != channelID else { return false }
        channelID = id
        pendingOffset = 0
        appliedOffset = 0
        statusText = Self.defaultStatus
        return true
    }

    /// A reloaded catalog gave the channel these offsets belong to a new `Channel` (the same stream under a new
    /// id), and playback went on without a restart. The offsets and the status stay with it, so a Resync after
    /// the reload does not count as a different channel. Offsets that belong to another channel are left alone.
    public mutating func channelReloaded(from oldID: UUID, to newID: UUID) {
        if channelID == oldID { channelID = newID }
    }

    /// `ReleasePlaybackResources`: the next playback has to find out again whether the stream is a candidate.
    public mutating func releasePlayback() {
        isCandidate = false
        isPatchConfirmed = false
    }

    /// `ReportAudioSyncCandidate`, once the caller has checked the attempt is still current. The "detected"
    /// hint only shows while no offset is applied.
    public mutating func markCandidate() {
        isCandidate = true
        if appliedOffset == 0 { statusText = Self.candidateStatus }
    }

    /// `ReportAudioSyncStatus` for a segment outcome, once the caller has checked the attempt is still
    /// current. Outcomes for an offset that is no longer the applied one are dropped.
    public mutating func report(_ event: AudioSyncEvent) {
        guard event.offsetMilliseconds == appliedOffset else { return }
        if event.isPatchConfirmed { isPatchConfirmed = true }
        statusText = event.statusText
    }

    /// Shows a message in the popup (`UpdateAudioSyncDisplay(status)`).
    public mutating func setStatus(_ text: String) {
        statusText = text
    }

    // MARK: Popup buttons

    /// `AudioEarlier_Click`.
    public mutating func audioEarlier() {
        pendingOffset = max(-Self.maximumOffsetMilliseconds, pendingOffset - Self.stepMilliseconds)
        statusText = "Pending: audio \(abs(pendingOffset)) ms earlier (video delayed). Choose Apply once."
    }

    /// `AudioLater_Click`.
    public mutating func audioLater() {
        pendingOffset = min(Self.maximumOffsetMilliseconds, pendingOffset + Self.stepMilliseconds)
        statusText = "Pending: audio \(pendingOffset) ms later (audio delayed). Choose Apply once."
    }

    /// `ApplyAudioSync_Click`. Returns the status to reconnect with, or `nil` when Apply does nothing (no HLS
    /// channel, the stream is not a candidate, or a reconnect is already running).
    public mutating func apply(_ context: AudioSyncContext) -> String? {
        guard context.isHLSChannelActive, isCandidate, !context.isResyncing else { return nil }
        appliedOffset = pendingOffset
        return appliedOffset == 0 ? Self.resetReconnectStatus : Self.applyReconnectStatus
    }

    /// `ResetAudioSync_Click`. Both offsets go to 0 and the status says so. Returns the status to reconnect
    /// with when an offset was applied (so the stream has to be fetched again without it), otherwise `nil`.
    public mutating func reset(_ context: AudioSyncContext) -> String? {
        pendingOffset = 0
        let shouldReconnect = appliedOffset != 0 && context.isHLSChannelActive && !context.isResyncing
        appliedOffset = 0
        statusText = Self.resetStatus
        return shouldReconnect ? Self.resetReconnectStatus : nil
    }

    // MARK: Display

    /// `UpdateAudioSyncDisplay`.
    public func display(_ context: AudioSyncContext) -> AudioSyncDisplay {
        let isHLS = context.isHLSChannelActive
        let isCandidateNow = isHLS && isCandidate
        let hasOffset = pendingOffset != 0 || appliedOffset != 0
        let canOpenForReset = isHLS && hasOffset
        return AudioSyncDisplay(
            isButtonEnabled: (isCandidateNow || canOpenForReset) && !context.isResyncing,
            buttonLabel: appliedOffset == 0 || !isPatchConfirmed
                ? "A/V Sync" : "Sync \(Self.signed(appliedOffset)) ms",
            offsetText: pendingOffset == 0 ? "0 ms" : "\(Self.signed(pendingOffset)) ms",
            isEarlierEnabled: isCandidateNow && pendingOffset > -Self.maximumOffsetMilliseconds,
            isLaterEnabled: isCandidateNow && pendingOffset < Self.maximumOffsetMilliseconds,
            isApplyEnabled: isCandidateNow && !context.isResyncing && pendingOffset != appliedOffset,
            isResetEnabled: isHLS && !context.isResyncing && hasOffset,
            statusText: statusText)
    }

    /// The .NET format `+#;-#`: an explicit sign, no leading zeros.
    static func signed(_ value: Int) -> String {
        value < 0 ? "-\(abs(value))" : "+\(value)"
    }
}
