import Foundation
import Testing
@testable import ToddTVCore

@Suite struct PlaybackEncodingTests {
    // MARK: NormalizeSubtype

    @Test(arguments: [
        // The Windows names.
        ("H264", "H.264"), ("H264ES", "H.264"), ("h-264", "H.264"), ("AVC1", "H.264"), ("avc1_es", "H.264"),
        ("H265", "HEVC"), ("H.265", "HEVC"), ("HEVC", "HEVC"), ("hev1", "HEVC"), ("HVC1", "HEVC"),
        ("MPEG2", "MPEG-2"), ("MPG2", "MPEG-2"), ("MPEG-2", "MPEG-2"),
        ("VP80", "VP8"), ("VP8", "VP8"), ("VP90", "VP9"), ("VP9", "VP9"), ("AV01", "AV1"),
        ("AAC", "AAC"), ("ADTS", "AAC"), ("MP3", "MP3"), ("AC3", "Dolby AC-3"), ("EAC3", "Dolby E-AC-3"),
        ("Opus", "Opus"), ("FLAC", "FLAC"), ("PCM", "PCM"),
        // The codes AVFoundation reports.
        ("avc3", "H.264"), ("hvc1", "HEVC"), ("mp4a", "AAC"), ("ac-3", "Dolby AC-3"), ("ec-3", "Dolby E-AC-3"),
        ("vp09", "VP9"), ("vp08", "VP8"), ("mp2v", "MPEG-2"), ("lpcm", "PCM"), (".mp3", "MP3"), ("mp3 ", "MP3"),
        ("fLaC", "FLAC"), ("opus", "Opus"),
        // What an HLS transport stream reports for its AAC track: the code is "aac " with a trailing space.
        ("aac ", "AAC"),
    ])
    func knownSubtypes(subtype: String, expected: String) {
        #expect(EncodingDescription.normalizeSubtype(subtype, isVideo: true) == expected)
        #expect(EncodingDescription.normalizeSubtype(subtype, isVideo: false) == expected)
    }

    @Test func blankSubtypeHasNoName() {
        #expect(EncodingDescription.normalizeSubtype(nil, isVideo: true) == nil)
        #expect(EncodingDescription.normalizeSubtype("", isVideo: false) == nil)
        #expect(EncodingDescription.normalizeSubtype("  \t ", isVideo: true) == nil)
    }

    @Test func unknownShortSubtypeIsShownUppercased() {
        #expect(EncodingDescription.normalizeSubtype("alac", isVideo: false) == "ALAC")
        #expect(EncodingDescription.normalizeSubtype("  Theora ", isVideo: true) == "THEORA")
        // Twelve characters is the longest that is shown; the dash counts.
        #expect(EncodingDescription.normalizeSubtype("abcdefghijkl", isVideo: true) == "ABCDEFGHIJKL")
    }

    @Test func unknownLongSubtypeFallsBackToTheKind() {
        #expect(EncodingDescription.normalizeSubtype("abcdefghijklm", isVideo: true) == "Video")
        #expect(EncodingDescription.normalizeSubtype("abcdefghijklm", isVideo: false) == "Audio")
        #expect(EncodingDescription.normalizeSubtype("{3F40F4F0-5622-4FF8}", isVideo: false) == "Audio")
    }

    @Test func fourCharacterCodesBecomeText() {
        #expect(FourCC.string(0x6176_6331) == "avc1")
        #expect(FourCC.string(0x6563_2D33) == "ec-3")
        #expect(FourCC.string(0x2E6D_7033) == ".mp3")
        #expect(FourCC.string(0x6D70_3320) == "mp3 ")
        #expect(FourCC.string(0x0000_0061) == "???a")
    }

    // MARK: DescribeVideo and DescribeAudio

    @Test func videoWithSize() {
        let video = VideoEncodingProperties(subtype: "avc1", width: 1920, height: 1080)
        #expect(EncodingDescription.describeVideo(video, width: 1920, height: 1080) == "H.264 1920×1080")
        // The size passed in wins over the track's own.
        #expect(EncodingDescription.describeVideo(video, width: 1280, height: 720) == "H.264 1280×720")
    }

    @Test func videoWithoutSizeShowsOnlyTheCodec() {
        let video = VideoEncodingProperties(subtype: "hvc1", width: 0, height: 0)
        #expect(EncodingDescription.describeVideo(video, width: 0, height: 0) == "HEVC")
        #expect(EncodingDescription.describeVideo(video, width: 640, height: 0) == "HEVC")
    }

    @Test func videoWithoutPropertiesNeedsASize() {
        #expect(EncodingDescription.describeVideo(nil, width: 0, height: 0) == nil)
        #expect(EncodingDescription.describeVideo(nil, width: 640, height: 0) == nil)
        #expect(EncodingDescription.describeVideo(nil, width: 640, height: 360) == "Video 640×360")
    }

    @Test func videoWithoutASubtypeIsJustVideo() {
        let video = VideoEncodingProperties(subtype: nil, width: 0, height: 0)
        #expect(EncodingDescription.describeVideo(video, width: 0, height: 0) == "Video")
    }

    @Test func audioShowsTheRateInKilohertz() {
        func describe(_ rate: Int, _ subtype: String? = "mp4a") -> String? {
            EncodingDescription.describeAudio(AudioEncodingProperties(subtype: subtype, sampleRate: rate))
        }
        #expect(describe(48000) == "AAC 48 kHz")
        #expect(describe(44100) == "AAC 44.1 kHz")
        #expect(describe(32000) == "AAC 32 kHz")
        #expect(describe(22050) == "AAC 22.1 kHz")
        #expect(describe(11025) == "AAC 11 kHz")
        #expect(describe(1000) == "AAC 1 kHz")
        #expect(describe(96000, "ec-3") == "Dolby E-AC-3 96 kHz")
        #expect(describe(48000, nil) == "Audio 48 kHz")
    }

    @Test func audioBelowOneKilohertzShowsOnlyTheCodec() {
        #expect(EncodingDescription.describeAudio(AudioEncodingProperties(subtype: "ac-3", sampleRate: 999)) == "Dolby AC-3")
        #expect(EncodingDescription.describeAudio(AudioEncodingProperties(subtype: nil, sampleRate: 0)) == "Audio")
    }

    @Test func audioWithoutPropertiesHasNoDescription() {
        #expect(EncodingDescription.describeAudio(nil) == nil)
    }

    @Test func joiningUsesADot() {
        #expect(EncodingDescription.joinEncoding("H.264 1920×1080", "AAC 48 kHz") == "H.264 1920×1080 · AAC 48 kHz")
        #expect(EncodingDescription.joinEncoding("H.264", nil) == "H.264")
        #expect(EncodingDescription.joinEncoding(nil, "AAC") == "AAC")
        #expect(EncodingDescription.joinEncoding(nil, nil) == "")
    }

    // MARK: The readout

    private let h264 = VideoEncodingProperties(subtype: "avc1", width: 1280, height: 720)
    private let aac = AudioEncodingProperties(subtype: "mp4a", sampleRate: 48000)

    @Test func startsHidden() {
        let readout = EncodingReadoutState()
        #expect(readout.text == "")
        #expect(!readout.isVisible)
        #expect(readout.tooltip == nil)
        #expect(!readout.isNoticeMatured)
    }

    @Test func showsTheEncodingWhileThereIsAPicture() {
        var readout = EncodingReadoutState()
        readout.update(
            EncodingReadoutInput(
                hasVideoTrack: true, videoProperties: h264, hasAudioTrack: true, audioProperties: aac,
                outputWidth: 1920, outputHeight: 1080),
            delayedVideoNotice: false)
        // The picture size the player reports wins over the track's.
        #expect(readout.text == "H.264 1920×1080 · AAC 48 kHz")
        #expect(readout.isVisible)
        #expect(readout.tooltip == readout.text)
    }

    @Test func beforeThePictureTheTracksSpeakForThemselves() {
        var readout = EncodingReadoutState()
        readout.update(
            EncodingReadoutInput(
                hasVideoTrack: true, videoProperties: h264, hasAudioTrack: true, audioProperties: aac),
            delayedVideoNotice: false)
        #expect(readout.text == "H.264 1280×720 · AAC 48 kHz")
    }

    @Test func noTracksYetShowsNothing() {
        var readout = EncodingReadoutState()
        readout.update(EncodingReadoutInput(), delayedVideoNotice: false)
        #expect(readout.text == "")
        #expect(!readout.isVisible)
    }

    @Test func audioOnlyAfterTheDelayNamesTheMissingPicture() {
        var readout = EncodingReadoutState()
        readout.update(
            EncodingReadoutInput(
                hasVideoTrack: true, videoProperties: h264, hasAudioTrack: true, audioProperties: aac),
            delayedVideoNotice: true)
        #expect(readout.isNoticeMatured)
        #expect(readout.text == "AAC 48 kHz · H.264 1280×720; no video output reported")
    }

    @Test func unsupportedVideoSaysMacOS() {
        var readout = EncodingReadoutState()
        readout.update(
            EncodingReadoutInput(
                hasVideoTrack: true, videoProperties: VideoEncodingProperties(subtype: "mp2v", width: 720, height: 576),
                isVideoUnsupported: true, hasAudioTrack: true, audioProperties: aac),
            delayedVideoNotice: true)
        #expect(readout.text == "AAC 48 kHz · MPEG-2 720×576 unsupported by macOS")
    }

    @Test func unsupportedVideoWithoutPropertiesIsJustVideo() {
        var readout = EncodingReadoutState()
        readout.update(
            EncodingReadoutInput(
                hasVideoTrack: true, isVideoUnsupported: true, hasAudioTrack: true, audioProperties: aac),
            delayedVideoNotice: true)
        #expect(readout.text == "AAC 48 kHz · Video unsupported by macOS")
    }

    @Test func videoTrackWithoutPropertiesIsAVideoTrack() {
        var readout = EncodingReadoutState()
        readout.update(
            EncodingReadoutInput(hasVideoTrack: true, hasAudioTrack: true, audioProperties: aac),
            delayedVideoNotice: true)
        #expect(readout.text == "AAC 48 kHz · Video track; no video output reported")
    }

    @Test func noVideoTrackAtAllIsSaidSo() {
        var readout = EncodingReadoutState()
        readout.update(
            EncodingReadoutInput(hasAudioTrack: true, audioProperties: aac), delayedVideoNotice: true)
        #expect(readout.text == "AAC 48 kHz · no video track reported")
    }

    @Test func anAudioTrackWithUnknownPropertiesIsStillAudio() {
        var readout = EncodingReadoutState()
        readout.update(
            EncodingReadoutInput(hasVideoTrack: true, videoProperties: h264, hasAudioTrack: true),
            delayedVideoNotice: true)
        #expect(readout.text == "Audio playing · H.264 1280×720; no video output reported")

        readout.update(EncodingReadoutInput(hasAudioTrack: true), delayedVideoNotice: false)
        #expect(readout.text == "Audio playing · no video track reported")
    }

    @Test func audioPropertiesWithoutATrackStillCountAsAudio() {
        var readout = EncodingReadoutState()
        readout.update(EncodingReadoutInput(audioProperties: aac), delayedVideoNotice: true)
        #expect(readout.text == "AAC 48 kHz · no video track reported")
    }

    @Test func nothingReportedAfterTheDelay() {
        var readout = EncodingReadoutState()
        readout.update(EncodingReadoutInput(), delayedVideoNotice: true)
        #expect(readout.text == "Encoding unreported · no video output reported")
        #expect(readout.isVisible)
    }

    @Test func theNoticeStaysUntilAPictureAppears() {
        var readout = EncodingReadoutState()
        let tracks = EncodingReadoutInput(
            hasVideoTrack: true, videoProperties: h264, hasAudioTrack: true, audioProperties: aac)
        readout.update(tracks, delayedVideoNotice: true)
        #expect(readout.text.hasSuffix("no video output reported"))

        // A later update that is not the delayed one keeps the notice.
        readout.update(tracks, delayedVideoNotice: false)
        #expect(readout.isNoticeMatured)
        #expect(readout.text == "AAC 48 kHz · H.264 1280×720; no video output reported")

        // A picture ends it, and it stays ended if the picture goes away again before the next delay.
        var withPicture = tracks
        withPicture.outputWidth = 1280
        withPicture.outputHeight = 720
        readout.update(withPicture, delayedVideoNotice: false)
        #expect(!readout.isNoticeMatured)
        #expect(readout.text == "H.264 1280×720 · AAC 48 kHz")
        readout.update(tracks, delayedVideoNotice: false)
        #expect(readout.text == "H.264 1280×720 · AAC 48 kHz")
    }

    @Test func aPictureCancelsTheNoticeEvenOnTheDelayedUpdate() {
        var readout = EncodingReadoutState()
        readout.update(
            EncodingReadoutInput(
                hasVideoTrack: true, videoProperties: h264, hasAudioTrack: true, audioProperties: aac,
                outputWidth: 1280, outputHeight: 720),
            delayedVideoNotice: true)
        #expect(!readout.isNoticeMatured)
        #expect(readout.text == "H.264 1280×720 · AAC 48 kHz")
    }

    @Test func onlyAWidthIsNotAPicture() {
        var readout = EncodingReadoutState()
        readout.update(
            EncodingReadoutInput(hasAudioTrack: true, audioProperties: aac, outputWidth: 1280, outputHeight: 0),
            delayedVideoNotice: true)
        #expect(readout.isNoticeMatured)
        #expect(readout.text == "AAC 48 kHz · no video track reported")
    }

    @Test func resetForgetsTheNoticeAndTheText() {
        var readout = EncodingReadoutState()
        readout.update(EncodingReadoutInput(hasAudioTrack: true, audioProperties: aac), delayedVideoNotice: true)
        #expect(readout.isNoticeMatured)
        readout.reset()
        #expect(readout == EncodingReadoutState())
        // A fresh playback starts without the notice.
        readout.update(EncodingReadoutInput(hasAudioTrack: true, audioProperties: aac), delayedVideoNotice: false)
        #expect(readout.text == "AAC 48 kHz")
    }
}
