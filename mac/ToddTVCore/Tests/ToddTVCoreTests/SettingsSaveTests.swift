import Foundation
import Testing
@testable import ToddTVCore

@Suite struct SettingsSaveTests {
    private let home = AccountValues("Home", "https://provider.example.com", "demo-user", "demo-pass")
    private let backup = AccountValues("", "http://backup.example.com:8080/base/player_api.php", "other", "pw")
    private let list = "https://iptv-org.github.io/iptv/languages/eng.m3u"

    // MARK: - The canonical file

    @Test func writesTheCanonicalShape() throws {
        let data = try SourcesSettingsFile.encode(.with(accounts: [home, backup], playlists: [list]))
        #expect(String(decoding: data, as: UTF8.self) == """
        {
          "accounts": [
            {
              "name": "Home",
              "serverUrl": "https://provider.example.com",
              "username": "demo-user",
              "password": "demo-pass"
            },
            {
              "serverUrl": "http://backup.example.com:8080/base/player_api.php",
              "username": "other",
              "password": "pw"
            }
          ],
          "playlists": [
            "https://iptv-org.github.io/iptv/languages/eng.m3u"
          ]
        }

        """)
    }

    @Test func leavesOutAnEmptyList() throws {
        // Both readers refuse an empty `accounts` or `playlists` list.
        let accountsOnly = String(decoding: try SourcesSettingsFile.encode(.with(accounts: [home])), as: UTF8.self)
        #expect(!accountsOnly.contains("playlists"))
        let playlistsOnly = String(decoding: try SourcesSettingsFile.encode(.with(playlists: [list])), as: UTF8.self)
        #expect(playlistsOnly == "{\n  \"playlists\": [\n    \"\(list)\"\n  ]\n}\n")
    }

    @Test func writesTidiedValues() throws {
        let typed = AccountValues("  Spaced  ", "  https://provider.example.com  ", "  user  ", "  pass  ")
        let text = String(decoding: try SourcesSettingsFile.encode(.with(accounts: [typed], playlists: ["  \(list)  "])), as: UTF8.self)
        #expect(text.contains(#""name": "Spaced","#))
        #expect(text.contains(#""serverUrl": "https://provider.example.com","#))
        #expect(text.contains(#""username": "user","#))
        #expect(text.contains(#""password": "  pass  ""#))
        #expect(text.contains("\"\(list)\""))
    }

    @Test func escapesWhatJSONNeedsEscaped() {
        #expect(SourcesSettingsFile.jsonString("a\"b\\c/d") == #""a\"b\\c/d""#)
        #expect(SourcesSettingsFile.jsonString("\n\r\t\u{08}\u{0C}\u{01}\u{1F}") == #""\n\r\t\b\f\u0001\u001F""#)
        #expect(SourcesSettingsFile.jsonString("Télé 📺 ünï") == "\"Télé 📺 ünï\"")
    }

    @Test func refusesToWriteAFileTheAppsWouldReject() throws {
        let incomplete = AccountValues("", "https://provider.example.com", "u", " ")
        #expect(throws: SourcesSaveError.invalidAccount(number: 2)) {
            try SourcesSettingsFile.encode(.with(accounts: [home, incomplete]))
        }
        #expect(throws: SourcesSaveError.invalidPlaylist(number: 1)) {
            try SourcesSettingsFile.encode(.with(accounts: [home], playlists: ["file:///tmp/list.m3u"]))
        }
    }

    @Test func aRefusedSaveLeavesTheOldFileAlone() throws {
        let folder = try TemporaryDirectory()
        let url = try folder.write("{\"keep\":true}", to: "xtream.json")
        #expect(throws: SourcesSaveError.self) {
            try SourcesSettingsFile.save(.with(playlists: ["not an address"]), to: url)
        }
        #expect(try String(contentsOf: url, encoding: .utf8) == "{\"keep\":true}")
    }

    // MARK: - Round trip

    /// Awkward values: quotes, backslashes, a `;` in the name, non-ASCII text, a password with
    /// spaces and JSON syntax in it, a server path, a playlist with a query.
    private var awkward: SourcesSettings {
        .with(
            accounts: [
                AccountValues("Mum's \"TV\"; Kitchen", "https://Provider.Example.com:8443/base/", "user\\name", #"  p@ss "w{o}rd": ,  "#),
                AccountValues("", "http://provider.example.com/player_api.php", "ünïcode-ユーザー", "pässwörd📺"),
                home,
            ],
            playlists: [list, "http://l.example.com/list.m3u8?token=abc&x=%20y"])
    }

    @Test func theStrictReaderReadsBackExactlyWhatWasWritten() throws {
        let folder = try TemporaryDirectory()
        let url = folder.file("xtream.json")
        let settings = awkward
        try SourcesSettingsFile.save(settings, to: url)

        let configuration = try #require(XtreamAccountProfiles.readConfigurationFile(url))
        #expect(configuration.accounts.map(\.label) == settings.accounts.indices.map { settings.accounts[$0].label(at: $0) })
        #expect(configuration.accounts.map(\.label) == ["Mum's \"TV\"  Kitchen", "Account 2", "Home"])
        for (written, read) in zip(settings.accounts, configuration.accounts) {
            let expected = try #require(written.credentials)
            #expect(read.credentials.serverURL == expected.serverURL)
            #expect(read.credentials.serverIdentity == expected.serverIdentity)
            #expect(read.credentials.username == written.username)
            #expect(read.credentials.password == written.password)
        }
        #expect(configuration.playlistURLs.map(\.absoluteString) == settings.playlistURLs)

        // The reader that takes an already-parsed value (System.Text.Json's view of the file) agrees.
        let parsed = try JSONValue.parse(Data(contentsOf: url))
        #expect(XtreamAccountProfiles.parseConfiguration(parsed)?.sourceCount == 5)
    }

    @Test func theSettingsReaderReadsBackExactlyWhatWasWritten() throws {
        let folder = try TemporaryDirectory()
        let url = folder.file("xtream.json")
        try SourcesSettingsFile.save(awkward, to: url)
        let loaded = SourcesSettingsFile.load(from: url)
        #expect(loaded.problems.isEmpty)
        #expect(loaded.settings.accountValues == awkward.accountValues)
        #expect(loaded.settings.playlistURLs == awkward.playlistURLs)
    }

    @Test func aFixtureSurvivesALoadAndSave() throws {
        let folder = try TemporaryDirectory()
        let original = try folder.write(SourcesFixtures.text("sources-config-accounts.json"), to: "original.json")
        let resaved = folder.file("xtream.json")
        try SourcesSettingsFile.save(SourcesSettingsFile.load(from: original).settings, to: resaved)

        let before = try #require(XtreamAccountProfiles.readConfigurationFile(original))
        let after = try #require(XtreamAccountProfiles.readConfigurationFile(resaved))
        #expect(after.accounts.map(\.label) == before.accounts.map(\.label))
        #expect(after.accounts.map(\.credentials.serverURL) == before.accounts.map(\.credentials.serverURL))
        #expect(after.accounts.map(\.credentials.username) == before.accounts.map(\.credentials.username))
        #expect(after.accounts.map(\.credentials.password) == before.accounts.map(\.credentials.password))
        #expect(after.playlistURLs == before.playlistURLs)
    }

    // MARK: - Files and permissions

    @Test func theFileIsOwnerOnly() throws {
        let folder = try TemporaryDirectory()
        let url = folder.file("xtream.json")
        try SourcesSettingsFile.save(.with(accounts: [home]), to: url)
        #expect(try SettingsFiles.permissions(url) == 0o600)
    }

    @Test func aMissingFolderIsCreatedOwnerOnly() throws {
        let folder = try TemporaryDirectory()
        let url = folder.url.appendingPathComponent("Application Support/ToddTV/xtream.json")
        try SourcesSettingsFile.save(.with(accounts: [home]), to: url)
        #expect(try SettingsFiles.permissions(url.deletingLastPathComponent()) == 0o700)
        #expect(try SettingsFiles.permissions(url) == 0o600)
    }

    @Test func anExistingFolderKeepsItsPermissions() throws {
        let folder = try TemporaryDirectory()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.url.path)
        try SourcesSettingsFile.save(.with(accounts: [home]), to: folder.file("xtream.json"))
        #expect(try SettingsFiles.permissions(folder.url) == 0o755)
    }

    @Test func replacingAReadableFileMakesItOwnerOnly() throws {
        let folder = try TemporaryDirectory()
        let url = try folder.write("{}", to: "xtream.json")
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        try SourcesSettingsFile.save(.with(accounts: [home]), to: url)
        #expect(try SettingsFiles.permissions(url) == 0o600)
    }

    @Test func theFileIsReplacedByRenameAndNoTemporaryFileIsLeft() throws {
        let folder = try TemporaryDirectory()
        let url = try folder.write("{}", to: "xtream.json")
        let before = try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int)
        try SourcesSettingsFile.save(.with(accounts: [home]), to: url)
        let after = try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int)
        #expect(before != after, "a new file was renamed into place, not the old one rewritten")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path) == ["xtream.json"])
    }

    @Test func aFailedWriteLeavesNoTemporaryFile() throws {
        let folder = try TemporaryDirectory()
        // A folder where the file should be: the final rename fails.
        try FileManager.default.createDirectory(at: folder.file("xtream.json"), withIntermediateDirectories: true)
        try "inside".write(to: folder.file("xtream.json/keep.txt"), atomically: false, encoding: .utf8)
        #expect(throws: POSIXError.self) {
            try SourcesSettingsFile.save(.with(accounts: [home]), to: folder.file("xtream.json"))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path) == ["xtream.json"])
        #expect(FileManager.default.fileExists(atPath: folder.file("xtream.json/keep.txt").path))
    }

    @Test func savingNothingRemovesTheFile() throws {
        let folder = try TemporaryDirectory()
        let url = try folder.write("{}", to: "xtream.json")
        try SourcesSettingsFile.save(SourcesSettings(), to: url)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        // And again, with nothing there.
        try SourcesSettingsFile.save(SourcesSettings(), to: url)
    }

    @Test func savingNothingNeverRemovesAFolder() throws {
        let folder = try TemporaryDirectory()
        try FileManager.default.createDirectory(at: folder.file("xtream.json"), withIntermediateDirectories: true)
        #expect(throws: POSIXError.self) { try SourcesSettingsFile.save(SourcesSettings(), to: folder.file("xtream.json")) }
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: folder.file("xtream.json").path, isDirectory: &isDirectory))
        #expect(isDirectory.boolValue)
    }

    @Test func theBackupIsAnOwnerOnlyCopy() throws {
        let folder = try TemporaryDirectory()
        let url = try folder.write("{\"accounts\":[1],}", to: "xtream.json")
        let copy = try SourcesSettingsFile.backUp(url)
        #expect(copy == folder.file("xtream.json.bak"))
        #expect(try String(contentsOf: copy, encoding: .utf8) == "{\"accounts\":[1],}")
        #expect(try SettingsFiles.permissions(copy) == 0o600)
        // A later backup replaces the older one.
        try "{}".write(to: url, atomically: false, encoding: .utf8)
        try SourcesSettingsFile.backUp(url)
        #expect(try String(contentsOf: copy, encoding: .utf8) == "{}")
    }

    @Test func theDefaultFileIsInApplicationSupport() {
        let url = SourcesSettingsFile.defaultFileURL()
        #expect(url.lastPathComponent == "xtream.json")
        #expect(url.deletingLastPathComponent() == StartupCatalog.defaultApplicationSupportDirectory())
    }

    // MARK: - Never printed

    @Test func passwordsNeverReachDescriptions() {
        let secret = "hunter2-secret"
        let settings = SourcesSettings(
            accounts: [SourcesSettings.Account(name: "Home", serverURL: "https://u:\(secret)@provider.example.com",
                                               username: "u", password: secret)],
            playlists: [SourcesSettings.Playlist(url: "http://l.example.com/get.php?username=u&password=\(secret)")])
        var dumped = ""
        dump(settings, to: &dumped)
        let printed = [
            String(describing: settings), String(reflecting: settings), dumped,
            String(describing: settings.accounts[0]), String(reflecting: settings.accounts[0]),
            String(describing: settings.playlists[0]), "\(settings.accounts)",
        ]
        for text in printed {
            #expect(!text.contains(secret), "password printed in: \(text.replacingOccurrences(of: secret, with: "<SECRET>"))")
        }
        #expect(String(describing: settings.accounts[0]).contains("redacted"))
        #expect(String(describing: settings.playlists[0]) == #"Playlist("http://l.example.com/get.php?…")"#)
    }
}
