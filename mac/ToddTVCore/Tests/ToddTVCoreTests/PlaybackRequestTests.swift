import Foundation
import Testing
@testable import ToddTVCore

@Suite struct PlaybackRequestTests {
    private func channel(
        _ url: String, userAgent: String? = nil, referrer: String? = nil
    ) -> Channel {
        Channel(
            name: "Test", group: "News", streamURL: URL(string: url)!, userAgent: userAgent, referrer: referrer)
    }

    // MARK: IsHlsUri

    @Test(arguments: [
        "https://example.com/live/stream.m3u8",
        "https://example.com/live/STREAM.M3U8",
        "https://example.com/live/stream.m3u8?token=abc.ts",
        "http://example.com:8080/live/user/pass/12.m3u8",
        "https://example.com/a%20b/index.M3u8#frag",
    ])
    func hlsUrls(url: String) {
        #expect(PlaybackRequest.isHLS(URL(string: url)!))
        #expect(PlaybackRequest(channel: channel(url)).isHLS)
    }

    @Test(arguments: [
        "https://example.com/live/stream.ts",
        "https://example.com/video.mp4",
        "https://example.com/live/stream.m3u8/segment",
        "https://example.com/play?file=stream.m3u8",
        "https://example.com/m3u8",
        "https://example.com/",
    ])
    func otherUrls(url: String) {
        #expect(!PlaybackRequest.isHLS(URL(string: url)!))
        #expect(!PlaybackRequest(channel: channel(url)).isHLS)
    }

    // MARK: Headers

    @Test func theDefaultUserAgentSaysMac() {
        let request = PlaybackRequest(channel: channel("https://example.com/a.m3u8"))
        #expect(request.userAgent == "ToddTV/1.0 (Mac Playback)")
        #expect(request.referer == nil)
        #expect(request.headers == ["User-Agent": "ToddTV/1.0 (Mac Playback)"])
    }

    @Test func aChannelsOwnUserAgentWins() {
        let request = PlaybackRequest(
            channel: channel("https://example.com/a.m3u8", userAgent: "  VLC/3.0.20 LibVLC/3.0.20 "))
        #expect(request.userAgent == "VLC/3.0.20 LibVLC/3.0.20")
        #expect(request.headers["User-Agent"] == "VLC/3.0.20 LibVLC/3.0.20")
    }

    @Test func aBlankUserAgentIsIgnored() {
        #expect(PlaybackRequest(channel: channel("https://example.com/a.m3u8", userAgent: "")).userAgent == PlaybackRequest.defaultUserAgent)
        #expect(PlaybackRequest(channel: channel("https://example.com/a.m3u8", userAgent: "   ")).userAgent == PlaybackRequest.defaultUserAgent)
    }

    @Test func aValidAbsoluteReferrerIsSent() {
        let request = PlaybackRequest(
            channel: channel("https://example.com/a.m3u8", referrer: " https://portal.example.com/watch "))
        #expect(request.referer == "https://portal.example.com/watch")
        #expect(request.headers["Referer"] == "https://portal.example.com/watch")
    }

    @Test(arguments: ["", "   ", "portal.example.com", "/watch", "not a url", "//portal.example.com/x"])
    func anInvalidOrRelativeReferrerIsDropped(referrer: String) {
        let request = PlaybackRequest(channel: channel("https://example.com/a.m3u8", referrer: referrer))
        #expect(request.referer == nil)
        #expect(request.headers["Referer"] == nil)
    }

    @Test func noReferrerMeansNoHeader() {
        #expect(PlaybackRequest(channel: channel("https://example.com/a.m3u8", referrer: nil)).referer == nil)
    }

    @Test func theRequestKeepsTheStreamURL() {
        let request = PlaybackRequest(channel: channel("https://example.com/a.m3u8?x=1"))
        #expect(request.url.absoluteString == "https://example.com/a.m3u8?x=1")
    }

    // MARK: Never printed

    @Test func descriptionsNeverShowTheAddressOrHeaders() {
        let request = PlaybackRequest(channel: channel(
            "http://provider.example.com:8080/live/someuser/hunter2-secret/1234.m3u8",
            userAgent: "AgentForAccount-77", referrer: "https://portal.example.com/watch?session=ref-secret"))
        let printed = PrintedForms(of: request)
        for text in printed.all {
            for secret in ["provider.example.com", "someuser", "hunter2-secret", "1234", "AgentForAccount-77",
                           "portal.example.com", "ref-secret", "http"] {
                #expect(!text.contains(secret), "\(secret) printed in \(printed.label(of: text))")
            }
        }
        #expect(String(describing: request) == "Playback request")
        #expect(String(reflecting: request) == "PlaybackRequest")
        #expect(Mirror(reflecting: request).children.isEmpty)
    }
}

/// Every way a value is commonly turned into text: `String(describing:)`, `String(reflecting:)`, string
/// interpolation, `dump`, and the same inside an array and an optional (which use the debug form).
struct PrintedForms {
    let forms: [(label: String, text: String)]

    init<Value>(of value: Value) {
        var dumped = ""
        dump(value, to: &dumped)
        let optional: Value? = value
        forms = [
            ("String(describing:)", String(describing: value)),
            ("String(reflecting:)", String(reflecting: value)),
            ("interpolation", "\(value)"),
            ("dump", dumped),
            ("array", String(describing: [value])),
            ("optional", String(describing: optional)),
        ]
    }

    var all: [String] { forms.map(\.text) }

    func label(of text: String) -> String { forms.first { $0.text == text }?.label ?? "?" }
}

@Suite struct PlaybackVolumeTests {
    @Test func startsAtEightyUnmuted() {
        let volume = VolumeState()
        #expect(volume.level == 80)
        #expect(!volume.isMuted)
        #expect(volume.muteButtonLabel == "Mute")
        #expect(abs(volume.playerVolume - 0.8) < 0.0001)
    }

    @Test func theLevelMapsToZeroToOne() {
        var volume = VolumeState()
        volume.setLevel(0)
        #expect(volume.playerVolume == 0)
        volume.setLevel(100)
        #expect(volume.playerVolume == 1)
        volume.setLevel(25)
        #expect(volume.playerVolume == 0.25)
    }

    @Test func theLevelIsHeldInsideTheSliderRange() {
        var volume = VolumeState()
        volume.setLevel(-5)
        #expect(volume.level == 0)
        volume.setLevel(140)
        #expect(volume.level == 100)
    }

    @Test func muteTogglesTheLabel() {
        var volume = VolumeState()
        volume.toggleMute()
        #expect(volume.isMuted)
        #expect(volume.muteButtonLabel == "Unmute")
        volume.toggleMute()
        #expect(!volume.isMuted)
        #expect(volume.muteButtonLabel == "Mute")
    }

    @Test func muteAndLevelAreIndependent() {
        var volume = VolumeState()
        volume.toggleMute()
        volume.setLevel(30)
        #expect(volume.isMuted)
        #expect(volume.level == 30)
    }
}

@Suite struct PlaybackTimingTests {
    @Test func theWaitsAreTheWindowsOnes() {
        #expect(PlaybackTiming.videoNoticeDelay == .seconds(5))
        #expect(PlaybackTiming.reconnectDelay == .milliseconds(250))
    }
}
