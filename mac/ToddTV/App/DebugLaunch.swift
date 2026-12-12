#if DEBUG
import Foundation
import ToddTVCore

/// Launch options for Debug builds only, read from `UserDefaults` so they work both as launch arguments
/// (`ToddTV -ToddTVDebugPlaylist /path.m3u`) and as `defaults write io.github.bassmantl.ToddTV <key> <value>`
/// for a launch through `open` (which passes no arguments). They exist so screenshots and the large-catalog
/// check never touch `~/Library/Application Support/ToddTV`. Release builds have none of this.
///
/// | Key | Value | Effect |
/// |---|---|---|
/// | `ToddTVDebugSupportDirectory` | folder | favorites and `xtream.json` come from here, not Application Support |
/// | `ToddTVDebugPlaylist` | .m3u path | load only this file (no network) |
/// | `ToddTVDebugSourceLabel` | text | the source name shown for that file |
/// | `ToddTVDebugSidebar` | `hidden` | start with the sidebar hidden |
/// | `ToddTVDebugMode` | `guide` | start on the guide |
/// | `ToddTVDebugSearch` | text | start with this search |
/// | `ToddTVDebugSelection` | `favorites` or a group name | start on that sidebar row |
/// | `ToddTVDebugPlay` | row number | play that row once the catalog has loaded |
/// | `ToddTVDebugFullscreen` | `1` | enter full screen once the window is up |
/// | `ToddTVDebugFavoritePlaying` | `1` | after the play row starts, press the star (it writes the favorites file in the support directory) |
/// | `ToddTVDebugKeepChrome` | `1` | in full screen, never hide the pill and card (for screenshots) |
/// | `ToddTVDebugMaterials` | `1` | use the materials of macOS 14 to 25 even on macOS 26 and later |
/// | `ToddTVDebugFixture` | `small`, `big` or a number | a made-up catalog and guide instead of a playlist: `small` is 55 channels with an XMLTV guide, `big` 30,000 Xtream-style channels whose guide answers one channel at a time, a number is that many (see `DebugGuideFixture`) |
/// | `ToddTVDebugFixtureDelay` | seconds | hold each fixture guide answer back this long |
/// | `ToddTVDebugFixtureStream` | URL | the stream every fixture channel plays (an HLS playlist you serve yourself); by default none plays |
/// | `ToddTVDebugGuideWindow` | `later`, `earlier`, `+2`, `-1` | start with the guide paged by that many windows of three hours |
/// | `ToddTVDebugGuideSelect` | row number or `playing` | once loaded, scroll the guide to that row (or the playing channel) and select the show on now |
/// | `ToddTVDebugBenchmark` | `1` | scroll and filter the loaded catalog, write timings, quit |
/// | `ToddTVDebugBenchmark` | `guide` | scroll the guide, page it and switch modes, write timings, quit |
/// | `ToddTVDebugSelfTest` | `1` | drive the window with synthesized events, write PASS or FAIL lines, quit |
/// | `ToddTVDebugSelfTest` | `guide` | drive the guide with synthesized events, write PASS or FAIL lines, quit |
/// | `ToddTVDebugScript` | file | run a script of clicks, typing and checks (`App/DebugScript.swift`), write PASS or FAIL lines, quit |
/// | `ToddTVDebugOutput` | file | where those tools write their report |
enum DebugLaunch {
    private static func string(_ key: String) -> String? {
        let value = UserDefaults.standard.string(forKey: key)?.trimmed
        return value?.isEmpty == false ? value : nil
    }

    static var supportDirectory: URL? {
        string("ToddTVDebugSupportDirectory").map { URL(fileURLWithPath: $0, isDirectory: true) }
    }
    /// The playlist to load. A fixture stands in for one, so it makes this non-nil (the file is never read).
    static var playlist: URL? {
        if fixtureChannelCount != nil { return URL(fileURLWithPath: "/dev/null") }
        return string("ToddTVDebugPlaylist").map { URL(fileURLWithPath: $0) }
    }
    static var fixtureChannelCount: Int? {
        switch string("ToddTVDebugFixture") {
        case nil: nil
        case "small": DebugGuideFixture.smallCount
        case "big": DebugGuideFixture.bigCount
        case let number?: Int(number).flatMap { $0 > 0 ? $0 : nil }
        }
    }
    /// Seconds each fixture guide answer is held back (`ToddTVDebugFixtureDelay`), to see the rows while they load.
    static var fixtureDelay: TimeInterval { string("ToddTVDebugFixtureDelay").flatMap { TimeInterval($0) } ?? 0 }
    static var fixtureStream: URL? { string("ToddTVDebugFixtureStream").flatMap { URL(string: $0) } }
    /// The session the program guide uses: the fixture's, which answers from memory, or the real one.
    static var guideSession: URLSession? { fixtureChannelCount == nil ? nil : DebugGuideFixture.session() }
    /// How many windows of three hours the guide starts away from now (negative is earlier).
    static var guidePages: Int {
        switch string("ToddTVDebugGuideWindow") {
        case "later": 1
        case "earlier": -1
        case let value?: Int(value) ?? 0
        case nil: 0
        }
    }
    enum GuideSelect {
        case playing
        case row(Int)
    }
    static var guideSelect: GuideSelect? {
        guard let value = string("ToddTVDebugGuideSelect") else { return nil }
        return value == "playing" ? .playing : Int(value).map(GuideSelect.row)
    }
    static var sourceLabel: String { string("ToddTVDebugSourceLabel") ?? "Debug playlist" }
    static var hidesSidebar: Bool { string("ToddTVDebugSidebar") == "hidden" }
    static var startsInGuide: Bool { string("ToddTVDebugMode") == "guide" }
    static var searchText: String? { string("ToddTVDebugSearch") }
    static var selection: String? { string("ToddTVDebugSelection") }
    static var playRow: Int? { string("ToddTVDebugPlay").flatMap(Int.init) }
    static var entersFullscreen: Bool { string("ToddTVDebugFullscreen") == "1" }
    static var favoritesPlayingChannel: Bool { string("ToddTVDebugFavoritePlaying") == "1" }
    static var keepsFullscreenChrome: Bool { string("ToddTVDebugKeepChrome") == "1" }
    static var forcesMaterials: Bool { string("ToddTVDebugMaterials") == "1" }
    static var runsBenchmark: Bool { string("ToddTVDebugBenchmark") == "1" }
    static var runsGuideBenchmark: Bool { string("ToddTVDebugBenchmark") == "guide" }
    static var runsSelfTest: Bool { string("ToddTVDebugSelfTest") == "1" }
    static var runsGuideSelfTest: Bool { string("ToddTVDebugSelfTest") == "guide" }
    static var script: URL? { string("ToddTVDebugScript").map { URL(fileURLWithPath: $0) } }
    static var outputFile: URL? { string("ToddTVDebugOutput").map { URL(fileURLWithPath: $0) } }

    /// The startup load of a debug playlist, with the same status texts the real load writes.
    static func loader(for file: URL) -> @Sendable (@escaping @Sendable (String) -> Void) async -> StartupCatalogResult {
        let label = sourceLabel
        if let count = fixtureChannelCount {
            return { status in
                status("Loading \(label)…")
                let channels = DebugGuideFixture.channels(count: count)
                status(label)
                return StartupCatalogResult(channels: channels, status: label)
            }
        }
        return { status in
            status("Loading \(label)…")
            do {
                let channels = try await FilePlaylistSource(fileURL: file).load()
                status(label)
                return StartupCatalogResult(channels: channels, status: label)
            } catch {
                status("Could not load \(label).")
                return StartupCatalogResult(channels: nil, status: "Could not load \(label).")
            }
        }
    }
}
#endif
