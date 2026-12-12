import AVFoundation
import CoreMedia
import Foundation
import ToddTVCore

/// Reading the tracks for the encoding readout (`SelectedOrFirstVideoTrack`, `TryGetVideoProperties`,
/// `IsUnsupportedVideoTrack` and the audio equivalents).
extension PlaybackAttempt {
    /// What the item's tracks say about the stream. The picture size is left at 0; the controller fills it in
    /// from `pictureSize`. Reading a track's format takes an asynchronous load, so a track whose format is not
    /// available yet is reported without properties (`GetEncodingProperties` throwing, on Windows).
    func loadEncodingTracks() async -> EncodingReadoutInput {
        var input = EncodingReadoutInput()
        var video: [LoadedTrack] = []
        var audio: [LoadedTrack] = []
        for itemTrack in trackList {
            guard let assetTrack = itemTrack.assetTrack else { continue }
            let mediaType = assetTrack.mediaType
            let loaded = LoadedTrack(
                isEnabled: itemTrack.isEnabled,
                formats: (try? await assetTrack.load(.formatDescriptions)) ?? [],
                isDecodable: (try? await assetTrack.load(.isDecodable)) ?? true)
            if mediaType == .video {
                video.append(loaded)
            } else if mediaType == .audio {
                audio.append(loaded)
            }
        }

        if let track = Self.selectedOrFirst(video) {
            input.hasVideoTrack = true
            input.isVideoUnsupported = !track.isDecodable
            if let format = track.formats.first {
                let size = CMVideoFormatDescriptionGetDimensions(format)
                input.videoProperties = VideoEncodingProperties(
                    subtype: FourCC.string(CMFormatDescriptionGetMediaSubType(format)),
                    width: Int(size.width), height: Int(size.height))
            }
        }
        if let track = Self.selectedOrFirst(audio) {
            input.hasAudioTrack = true
            if let format = track.formats.first {
                let rate = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee.mSampleRate ?? 0
                input.audioProperties = AudioEncodingProperties(
                    subtype: FourCC.string(CMFormatDescriptionGetMediaSubType(format)),
                    sampleRate: Int(rate.rounded()))
            }
        }
        return input
    }

    private struct LoadedTrack {
        let isEnabled: Bool
        let formats: [CMFormatDescription]
        let isDecodable: Bool
    }

    /// The Windows `SelectedIndex` track, or the first one. AVFoundation marks the track in use as enabled.
    private static func selectedOrFirst(_ tracks: [LoadedTrack]) -> LoadedTrack? {
        tracks.first(where: \.isEnabled) ?? tracks.first
    }
}
