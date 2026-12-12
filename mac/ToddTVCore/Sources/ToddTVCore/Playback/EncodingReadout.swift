import Foundation

/// What AVFoundation reports about a video track (the Windows `VideoEncodingProperties`).
public struct VideoEncodingProperties: Sendable, Equatable {
    /// The codec's four-character code or name (`avc1`, `hvc1`, ...); see `FourCC.string(_:)`.
    public var subtype: String?
    public var width: Int
    public var height: Int

    public init(subtype: String?, width: Int, height: Int) {
        self.subtype = subtype
        self.width = width
        self.height = height
    }
}

/// What AVFoundation reports about an audio track (the Windows `AudioEncodingProperties`).
public struct AudioEncodingProperties: Sendable, Equatable {
    public var subtype: String?
    /// Samples per second.
    public var sampleRate: Int

    public init(subtype: String?, sampleRate: Int) {
        self.subtype = subtype
        self.sampleRate = sampleRate
    }
}

/// Everything `UpdateEncodingReadout` reads. A track can exist while its properties are still unknown
/// (`GetEncodingProperties` threw on Windows; the format is not loaded yet on the Mac), so the track and its
/// properties are separate.
public struct EncodingReadoutInput: Sendable, Equatable {
    public var hasVideoTrack: Bool
    public var videoProperties: VideoEncodingProperties?
    /// The decoder can't play the video track (`MediaDecoderStatus.UnsupportedSubtype` or
    /// `UnsupportedEncoderProperties` on Windows; a track AVFoundation reports as not decodable on the Mac).
    public var isVideoUnsupported: Bool
    public var hasAudioTrack: Bool
    public var audioProperties: AudioEncodingProperties?
    /// The picture size the player reports (`NaturalVideoWidth` / `NaturalVideoHeight`; `presentationSize`).
    public var outputWidth: Int
    public var outputHeight: Int

    public init(
        hasVideoTrack: Bool = false,
        videoProperties: VideoEncodingProperties? = nil,
        isVideoUnsupported: Bool = false,
        hasAudioTrack: Bool = false,
        audioProperties: AudioEncodingProperties? = nil,
        outputWidth: Int = 0,
        outputHeight: Int = 0
    ) {
        self.hasVideoTrack = hasVideoTrack
        self.videoProperties = videoProperties
        self.isVideoUnsupported = isVideoUnsupported
        self.hasAudioTrack = hasAudioTrack
        self.audioProperties = audioProperties
        self.outputWidth = outputWidth
        self.outputHeight = outputHeight
    }
}

/// The bottom-bar encoding text. Port of `UpdateEncodingReadout` and its helpers in `MainWindow.xaml.cs`.
public enum EncodingDescription {
    /// `NormalizeSubtype`, with the codes AVFoundation uses added to the Windows ones.
    public static func normalizeSubtype(_ subtype: String?, isVideo: Bool) -> String? {
        guard let subtype, !subtype.isBlank else { return nil }
        let value = subtype.trimmed.uppercased()
        let key = value
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: ".", with: "")
            .replacingOccurrences(of: " ", with: "")
        switch key {
        case "H264", "H264ES", "AVC1", "AVC1ES", "AVC3": return "H.264"
        case "H265", "H265ES", "HEVC", "HEVCES", "HEV1", "HEV1ES", "HVC1", "HVC1ES": return "HEVC"
        case "MPEG2", "MPG2", "MP2V": return "MPEG-2"
        case "VP80", "VP8", "VP08": return "VP8"
        case "VP90", "VP9", "VP09": return "VP9"
        case "AV01": return "AV1"
        case "AAC", "ADTS", "MP4A": return "AAC"
        case "MP3": return "MP3"
        case "AC3": return "Dolby AC-3"
        case "EAC3", "EC3": return "Dolby E-AC-3"
        case "OPUS": return "Opus"
        case "FLAC": return "FLAC"
        case "PCM", "LPCM": return "PCM"
        default:
            // .NET `value.Length <= 12`: length in UTF-16 code units.
            if value.utf16.count <= 12 { return value }
            return isVideo ? "Video" : "Audio"
        }
    }

    /// `DescribeVideo`: "H.264 1920×1080", or just the codec when no size is known.
    public static func describeVideo(_ properties: VideoEncodingProperties?, width: Int, height: Int) -> String? {
        if properties == nil && (width == 0 || height == 0) { return nil }
        let codec = normalizeSubtype(properties?.subtype, isVideo: true) ?? "Video"
        return width > 0 && height > 0 ? "\(codec) \(width)×\(height)" : codec
    }

    /// `DescribeAudio`: "AAC 48 kHz" or "AAC 44.1 kHz"; the rate is left out below 1000 Hz.
    public static func describeAudio(_ properties: AudioEncodingProperties?) -> String? {
        guard let properties else { return nil }
        let codec = normalizeSubtype(properties.subtype, isVideo: false) ?? "Audio"
        guard properties.sampleRate >= 1000 else { return codec }
        return "\(codec) \(kilohertz(properties.sampleRate)) kHz"
    }

    /// `JoinEncoding`.
    public static func joinEncoding(_ video: String?, _ audio: String?) -> String {
        if let video, let audio { return "\(video) · \(audio)" }
        return video ?? audio ?? ""
    }

    /// .NET `{rate / 1000.0:0.#}`: one decimal digit at most, halves rounded away from zero, no trailing ".0".
    static func kilohertz(_ hertz: Int) -> String {
        let tenths = (hertz + 50) / 100
        let whole = tenths / 10
        let fraction = tenths % 10
        return fraction == 0 ? "\(whole)" : "\(whole).\(fraction)"
    }
}

/// The readout's text and the one piece of state behind it. A video notice "matures" once a stream has played
/// for 5 s with no picture; it stays that way until a picture appears or the playback is released.
public struct EncodingReadoutState: Sendable, Equatable {
    public private(set) var text = ""
    public private(set) var isNoticeMatured = false

    /// The text is hidden when blank.
    public var isVisible: Bool { !text.isBlank }
    /// The tooltip is the text itself.
    public var tooltip: String? { isVisible ? text : nil }

    public init() {}

    /// `UpdateEncodingReadout`. `delayedVideoNotice` is `true` for the call 5 s after playback started.
    public mutating func update(_ input: EncodingReadoutInput, delayedVideoNotice: Bool) {
        let hasVideoOutput = input.outputWidth > 0 && input.outputHeight > 0
        if hasVideoOutput {
            isNoticeMatured = false
        } else if delayedVideoNotice {
            isNoticeMatured = true
        }
        let width = hasVideoOutput ? input.outputWidth : input.videoProperties?.width ?? 0
        let height = hasVideoOutput ? input.outputHeight : input.videoProperties?.height ?? 0
        let video = EncodingDescription.describeVideo(input.videoProperties, width: width, height: height)
        let audio = EncodingDescription.describeAudio(input.audioProperties)

        if hasVideoOutput || !isNoticeMatured {
            text = EncodingDescription.joinEncoding(video, audio)
        } else if input.hasAudioTrack || input.audioProperties != nil {
            let audioDescription = audio ?? "Audio playing"
            if input.isVideoUnsupported {
                text = "\(audioDescription) · \(video ?? "Video") unsupported by macOS"
            } else if input.hasVideoTrack {
                text = "\(audioDescription) · \(video ?? "Video track"); no video output reported"
            } else {
                text = "\(audioDescription) · no video track reported"
            }
        } else {
            text = "Encoding unreported · no video output reported"
        }
    }

    /// `ReleasePlaybackResources`: forget the notice and clear the text.
    public mutating func reset() {
        isNoticeMatured = false
        text = ""
    }
}

public enum FourCC {
    /// A four-character code as text, such as `0x61766331` → "avc1". Bytes outside printable ASCII become "?".
    public static func string(_ code: UInt32) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> UInt32($0)) & 0xFF) }
        let scalars = bytes.map { (0x20...0x7E).contains($0) ? Character(UnicodeScalar($0)) : "?" }
        return String(scalars)
    }
}
