import Testing
@testable import ToddTVCore

@Suite struct SourceStatusTests {
    @Test(arguments: [
        ("Loading IPTV-org English…", "IPTV-org English"),
        ("Loading Local demo…", "Local demo"),
        ("Loading Xtream live TV…", "Xtream live TV"),
        ("Loading Configured playlists…", "Configured playlists"),
        ("Could not load IPTV-org English.", "IPTV-org English"),
        ("IPTV-org English", "IPTV-org English"),
        ("Local demo", "Local demo"),
        ("Xtream live TV — 1 account loaded", "Xtream live TV"),
        ("Xtream live TV — 1 of 2 accounts loaded", "Xtream live TV"),
        ("Configured playlists — 2 of 3 sources loaded", "Configured playlists"),
    ])
    func theTextsTheStartupLoadWritesNameTheirSource(status: String, name: String) {
        #expect(SourceStatus.sourceName(in: status) == name)
    }

    @Test(arguments: [
        "",
        "Added to favorites.",
        "Removed from favorites.",
        "Favorites could not be saved locally.",
        "Xtream sign-in was rejected.",
        "No Xtream accounts could be loaded.",
        "Xtream account file could not be used. Default channels loaded.",
        "Loading …",
        "Could not load .",
    ])
    func otherTextsNameNoSource(status: String) {
        #expect(SourceStatus.sourceName(in: status) == nil)
    }
}
