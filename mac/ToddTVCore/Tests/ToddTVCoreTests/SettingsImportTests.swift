import Foundation
import Testing
@testable import ToddTVCore

@Suite struct SettingsImportTests {
    private let home = AccountValues("Home", "https://provider.example.com", "demo-user", "demo-pass")
    private let list = "https://iptv-org.github.io/iptv/languages/eng.m3u"

    @Test func addsNewSourcesAfterTheCurrentOnes() {
        var settings = SourcesSettings.with(accounts: [home], playlists: [list])
        let other = AccountValues("Other", "http://other.example.com:8080", "u", "p")
        let summary = settings.merge(.with(accounts: [other], playlists: ["https://l.example.com/a.m3u"]))
        #expect(settings.accountValues == [home, other])
        #expect(settings.playlistURLs == [list, "https://l.example.com/a.m3u"])
        #expect(summary.addedAccounts == 1)
        #expect(summary.addedPlaylists == 1)
        #expect(summary.duplicateCount == 0)
        #expect(summary.problems.isEmpty)
    }

    @Test(arguments: [
        "https://PROVIDER.example.com", "https://provider.example.com/", "https://provider.example.com:443",
        "https://provider.example.com/player_api.php", "  https://provider.example.com//  ",
    ])
    func anAccountOnTheSameServerWithTheSameUsernameIsADuplicate(server: String) {
        var settings = SourcesSettings.with(accounts: [home])
        let summary = settings.merge(.with(accounts: [AccountValues("Renamed", server, " demo-user ", "a-different-password")]))
        #expect(settings.accountValues == [home])
        #expect(summary.duplicateAccounts == 1)
        #expect(summary.addedAccounts == 0)
    }

    @Test(arguments: [
        ("http://provider.example.com", "demo-user"), ("https://provider.example.com:8443", "demo-user"),
        ("https://provider.example.com/other", "demo-user"), ("https://provider.example.com", "Demo-User"),
        ("https://provider.example.com", "someone-else"),
    ])
    func anotherServerOrUsernameIsANewAccount(server: String, username: String) {
        var settings = SourcesSettings.with(accounts: [home])
        let summary = settings.merge(.with(accounts: [AccountValues("", server, username, "p")]))
        #expect(summary.addedAccounts == 1)
        #expect(settings.accounts.count == 2)
    }

    @Test(arguments: [
        "HTTPS://IPTV-ORG.github.io/iptv/languages/eng.m3u", "https://iptv-org.github.io:443/iptv/languages/eng.m3u",
        "https://iptv-org.github.io/iptv/languages/eng.m3u#top", " https://iptv-org.github.io/iptv/languages/eng.m3u ",
    ])
    func theSamePlaylistAddressIsADuplicate(url: String) {
        var settings = SourcesSettings.with(playlists: [list])
        let summary = settings.merge(.with(playlists: [url]))
        #expect(settings.playlistURLs == [list])
        #expect(summary.duplicatePlaylists == 1)
    }

    @Test(arguments: [
        "https://iptv-org.github.io/iptv/languages/ENG.m3u", "https://iptv-org.github.io/iptv/languages/eng.m3u?x=1",
        "http://iptv-org.github.io/iptv/languages/eng.m3u",
    ])
    func aDifferentPathQueryOrSchemeIsANewPlaylist(url: String) {
        var settings = SourcesSettings.with(playlists: [list])
        #expect(settings.merge(.with(playlists: [url])).addedPlaylists == 1)
    }

    @Test func duplicatesInsideTheImportedFileCountToo() {
        var settings = SourcesSettings()
        let summary = settings.merge(.with(accounts: [home, home], playlists: [list, list, list]))
        #expect(settings.accounts.count == 1)
        #expect(settings.playlists.count == 1)
        #expect(summary.duplicateAccounts == 1)
        #expect(summary.duplicatePlaylists == 2)
    }

    @Test func importedEntriesGetTheirOwnIDs() {
        var settings = SourcesSettings.with(accounts: [home])
        let other = SourcesSettings.with(accounts: [AccountValues("", "https://b.example.com", "u", "p")])
        _ = settings.merge(other)
        #expect(settings.accounts[1].id != other.accounts[0].id)
        #expect(Set(settings.accounts.map(\.id)).count == 2)
    }

    @Test func invalidEntriesAreRejectedWithAReason() {
        var settings = SourcesSettings()
        let summary = settings.merge(.with(
            accounts: [AccountValues("Bad", "provider.example.com", "u", "p"), AccountValues("", "https://b.example.com", "u", "")],
            playlists: ["/tmp/list.m3u"]))
        #expect(settings.isEmpty)
        #expect(summary.problems == [
            .account(.listed(1), name: "Bad", .invalidServer(SourcesValidationText.serverScheme)),
            .account(.listed(2), name: "", .missing(.password)),
            .playlist(number: 1, .invalid(SourcesValidationText.playlistScheme)),
        ])
    }

    @Test func findsTheAccountAnEditWouldDuplicate() {
        let settings = SourcesSettings.with(
            accounts: [home, AccountValues("Other", "https://other.example.com", "u", "p")],
            playlists: [list])
        var edited = settings.accounts[1]
        #expect(settings.account(duplicating: edited) == nil, "an account is not a duplicate of itself")
        edited.serverURL = "HTTPS://provider.example.com/"
        edited.username = "demo-user"
        #expect(settings.account(duplicating: edited)?.id == settings.accounts[0].id)
        #expect(settings.account(duplicating: SourcesSettings.Account(serverURL: "nope", username: "u", password: "p")) == nil)

        var playlist = SourcesSettings.Playlist(url: "HTTPS://iptv-org.github.io/iptv/languages/eng.m3u")
        #expect(settings.playlist(duplicating: playlist)?.id == settings.playlists[0].id)
        #expect(settings.playlist(duplicating: settings.playlists[0]) == nil)
        playlist.url = "https://l.example.com/other.m3u"
        #expect(settings.playlist(duplicating: playlist) == nil)
    }

    // MARK: - From a file

    @Test func importsAWindowsFileAndReportsItsBadEntries() throws {
        let folder = try TemporaryDirectory()
        let file = try folder.write("""
        {"accounts":[
          {"name":"Home","server":"https://provider.example.com","user":"demo-user","pass":"demo-pass"},
          {"name":"New","serverUrl":"https://new.example.com","username":"u","password":"p"},
          {"name":"Broken","serverUrl":"https://broken.example.com","username":"u"}
        ],"playlists":["\(list)","https://l.example.com/new.m3u"]}
        """, to: "Windows xtream.json")
        var settings = SourcesSettings.with(accounts: [home], playlists: [list])
        let summary = settings.importFile(at: file)
        #expect(settings.accounts.map(\.name) == ["Home", "New"])
        #expect(settings.playlistURLs == [list, "https://l.example.com/new.m3u"])
        #expect(summary.addedAccounts == 1)
        #expect(summary.addedPlaylists == 1)
        #expect(summary.duplicateAccounts == 1)
        #expect(summary.duplicatePlaylists == 1)
        #expect(summary.problems == [.account(.listed(3), name: "Broken", .missing(.password))])
        #expect(summary.title == "Import Finished")
        #expect(summary.message == """
        Added 1 account and 1 playlist.
        Already in your list, so skipped: 1 account and 1 playlist.
        1 problem:
        • Account 3 (“Broken”): skipped, it has no password.
        """)
    }

    @Test func aMissingFileImportsNothing() throws {
        var settings = SourcesSettings()
        let folder = try TemporaryDirectory()
        let summary = settings.importFile(at: folder.file("gone.json"))
        #expect(summary.problems == [.unreadableFile])
        #expect(summary.title == "Nothing Imported")
        #expect(summary.message == "1 problem:\n• The file couldn't be read.")
    }

    @Test func aFileThatIsNotJSONImportsNothing() throws {
        var settings = SourcesSettings.with(accounts: [home])
        let folder = try TemporaryDirectory()
        let summary = settings.importFile(at: try folder.write("{,}", to: "xtream.json"))
        #expect(summary.problems == [.notJSON])
        #expect(settings.accountValues == [home])
    }

    @Test func summaryWording() {
        var summary = SourcesImportSummary()
        #expect(summary.message == "The file has no accounts or playlists.")
        summary.addedAccounts = 2
        #expect(summary.message == "Added 2 accounts.")
        summary.duplicatePlaylists = 3
        #expect(summary.message == "Added 2 accounts.\nAlready in your list, so skipped: 3 playlists.")
        summary.addedAccounts = 0
        #expect(summary.title == "Nothing Imported")
        #expect(SourcesImportSummary.list(accounts: 1, playlists: 2) == "1 account and 2 playlists")
    }
}
