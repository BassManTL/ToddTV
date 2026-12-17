import Foundation
import Testing
@testable import ToddTVCore

@Suite struct XtreamAccountProfilesTests {
    private let account = #"{"serverUrl":"https://a.example.com","username":"u","password":"p"}"#

    /// Reads `json` through a real file, the way the app does.
    private func read(_ json: String) throws -> PlaylistConfiguration? {
        let folder = try TemporaryDirectory()
        return XtreamAccountProfiles.readConfigurationFile(try folder.write(json, to: "xtream.json"))
    }

    /// Runs `json` through both entry points; they must agree for any file without repeated names.
    private func both(_ json: String) throws -> PlaylistConfiguration? {
        let fromFile = try read(json)
        let fromValue = (try? JSONValue.parse(json)).flatMap(XtreamAccountProfiles.parseConfiguration)
        #expect((fromFile == nil) == (fromValue == nil), "file and parsed-value readers disagree on \(json)")
        return fromFile
    }

    // MARK: - Valid shapes

    @Test func readsAccountsAndPlaylistsTogether() throws {
        let configuration = try #require(try both(SourcesFixtures.text("sources-config-accounts.json")))
        #expect(configuration.sourceCount == 3)
        #expect(configuration.accounts.map(\.label) == ["First  One", "Account 2"])
        #expect(configuration.accounts.map(\.credentials.serverURL.absoluteString) == [
            "https://first.example.com:8443/", "http://second.example.com/base/",
        ])
        #expect(configuration.accounts.map(\.credentials.username) == ["first-user", "second-user"])
        #expect(configuration.accounts.map(\.credentials.password) == ["first-password", "second-password"])
        #expect(configuration.playlistURLs.map(\.absoluteString) == ["https://iptv-org.github.io/iptv/languages/eng.m3u"])
    }

    @Test func readsAOneAccountFileWrittenAtTheTopLevel() throws {
        let configuration = try #require(try both(SourcesFixtures.text("sources-config-legacy.json")))
        #expect(configuration.accounts.map(\.label) == ["Only"])
        #expect(configuration.accounts[0].credentials.serverURL.absoluteString == "https://only.example.com/")
        #expect(configuration.accounts[0].credentials.username == "only-user")
        #expect(configuration.playlistURLs.isEmpty)
    }

    @Test func readsAPlaylistsOnlyFile() throws {
        let configuration = try #require(try both(SourcesFixtures.text("sources-config-playlists.json")))
        #expect(configuration.accounts.isEmpty)
        #expect(configuration.playlistURLs.map(\.absoluteString) == [
            "https://iptv-org.github.io/iptv/languages/eng.m3u", "http://other.example.com/list.m3u8?token=abc",
        ])
        #expect(configuration.sourceCount == 2)
    }

    @Test func aTopLevelAccountMayAlsoListPlaylists() throws {
        let configuration = try #require(try both(
            #"{"server":"https://a.example.com","user":"u","pass":"p","playlists":["https://l.example.com/a.m3u"]}"#))
        #expect(configuration.accounts.count == 1)
        #expect(configuration.playlistURLs.count == 1)
    }

    @Test func accountsAreNumberedWhenUnnamed() throws {
        let configuration = try #require(try both("""
        {"accounts":[\(account),\(account),{"name":"Named","serverUrl":"https://b.example.com","username":"u","password":"p"},\(account)]}
        """))
        #expect(configuration.accounts.map(\.label) == ["Account 1", "Account 2", "Named", "Account 4"])
    }

    @Test func propertyNamesIgnoreLetterCaseAndUnknownOnesAreIgnored() throws {
        let configuration = try #require(try both("""
        {"ACCOUNTS":[{"SERVERURL":"https://a.example.com","UserName":"u","PASS":"p","NAME":"X","comment":[1,2]}],
         "Playlists":["https://l.example.com/a.m3u"],"note":null}
        """))
        #expect(configuration.accounts.map(\.label) == ["X"])
        #expect(configuration.playlistURLs.count == 1)
    }

    @Test(arguments: ["serverUrl", "server", "url", "baseUrl", "host", "SERVER"])
    func acceptsEveryServerAlias(alias: String) throws {
        let configuration = try #require(try both(#"{"\#(alias)":"https://a.example.com","username":"u","password":"p"}"#))
        #expect(configuration.accounts.count == 1)
    }

    @Test(arguments: ["username", "user", "userName", "USER"])
    func acceptsEveryUserNameAlias(alias: String) throws {
        let configuration = try #require(try both(#"{"server":"https://a.example.com","\#(alias)":"u","password":"p"}"#))
        #expect(configuration.accounts[0].credentials.username == "u")
    }

    @Test(arguments: ["password", "pass", "PASS"])
    func acceptsEveryPasswordAlias(alias: String) throws {
        let configuration = try #require(try both(#"{"server":"https://a.example.com","user":"u","\#(alias)":"p"}"#))
        #expect(configuration.accounts[0].credentials.password == "p")
    }

    @Test func aliasesMayRepeatWhenTheyAgree() throws {
        let configuration = try #require(try both(
            #"{"server":"https://a.example.com","serverUrl":"https://a.example.com","user":"u","username":"u","pass":"p"}"#))
        #expect(configuration.accounts.count == 1)
    }

    @Test func labelsLoseTheirSemicolonsAndPadding() throws {
        let configuration = try #require(try both(
            #"{"accounts":[{"name":"  My;Provider  ","serverUrl":"https://a.example.com","username":"u","password":"p"}]}"#))
        #expect(configuration.accounts[0].label == "My Provider")
    }

    @Test func escapesAndUnicodeInStringsAreDecoded() throws {
        let configuration = try #require(try read(
            #"{"accounts":[{"name":"Café 😀 \"q\" \\ \/","serverUrl":"https://a.example.com","username":"u","password":"p"}]}"#))
        #expect(configuration.accounts[0].label == "Caf\u{E9} \u{1F600} \"q\" \\ /")
        #expect(configuration.accounts[0].credentials.username == "u")
    }

    // MARK: - Refused shapes

    @Test(arguments: [
        // Not an object, or nothing usable in it.
        "[]", #""x""#, "null", "7", "true", "{}", #"{"name":"x"}"#, #"{"comment":"nothing here"}"#,
        // accounts
        #"{"accounts":[]}"#, #"{"accounts":{}}"#, #"{"accounts":"x"}"#, #"{"accounts":null}"#, #"{"accounts":[1]}"#,
        #"{"accounts":[[]]}"#, #"{"accounts":[null]}"#,
        // playlists
        #"{"playlists":[]}"#, #"{"playlists":{}}"#, #"{"playlists":"https://l.example.com/a.m3u"}"#, #"{"playlists":null}"#,
        #"{"playlists":["not a url"]}"#, #"{"playlists":["/relative/a.m3u"]}"#, #"{"playlists":["ftp://l.example.com/a.m3u"]}"#,
        #"{"playlists":["file:///tmp/a.m3u"]}"#, #"{"playlists":["https://"]}"#, #"{"playlists":[1]}"#, #"{"playlists":[null]}"#,
        #"{"playlists":["https://l.example.com/a.m3u", 1]}"#, #"{"playlists":["https://l.example.com/a.m3u", "ftp://x/y"]}"#,
        #"{"playlists":["https://user:secret@l.example.com/a.m3u"]}"#, #"{"playlists":["https://user@l.example.com/a.m3u"]}"#,
        #"{"playlists":["https://a.example.com/x.m3u"],"Playlists":["https://b.example.com/x.m3u"]}"#,
    ])
    func refusesShapesThatAreNotConfigurations(json: String) throws {
        #expect(try both(json) == nil)
    }

    @Test(arguments: [
        // Missing or blank credentials.
        #"{"serverUrl":"https://a.example.com","username":"u"}"#,
        #"{"serverUrl":"https://a.example.com","password":"p"}"#,
        #"{"username":"u","password":"p"}"#,
        #"{"serverUrl":"https://a.example.com","username":"  ","password":"p"}"#,
        #"{"serverUrl":"https://a.example.com","username":"u","password":""}"#,
        #"{"serverUrl":"","username":"u","password":"p"}"#,
        // Wrong types.
        #"{"serverUrl":1,"username":"u","password":"p"}"#,
        #"{"serverUrl":"https://a.example.com","username":["u"],"password":"p"}"#,
        #"{"serverUrl":"https://a.example.com","username":"u","password":null}"#,
        // Conflicting aliases.
        #"{"serverUrl":"https://a.example.com","server":"https://b.example.com","username":"u","password":"p"}"#,
        #"{"serverUrl":"https://a.example.com","user":"u","username":"v","password":"p"}"#,
        #"{"serverUrl":"https://a.example.com","user":"u","password":"p","pass":"q"}"#,
        #"{"serverUrl":"https://a.example.com","user":"u","USER":"U","password":"p"}"#,
        // An alias with a bad value poisons the account even when another alias is good.
        #"{"serverUrl":"https://a.example.com","user":"u","username":7,"password":"p"}"#,
        #"{"serverUrl":"https://a.example.com","user":"u","username":"","password":"p"}"#,
        // Server addresses that are not plain servers.
        #"{"serverUrl":"ftp://a.example.com","username":"u","password":"p"}"#,
        #"{"serverUrl":"a.example.com","username":"u","password":"p"}"#,
        #"{"serverUrl":"https://user:pw@a.example.com","username":"u","password":"p"}"#,
        #"{"serverUrl":"https://a.example.com/?token=1","username":"u","password":"p"}"#,
        // Labels.
        #"{"name":"","serverUrl":"https://a.example.com","username":"u","password":"p"}"#,
        #"{"name":"   ","serverUrl":"https://a.example.com","username":"u","password":"p"}"#,
        #"{"name":5,"serverUrl":"https://a.example.com","username":"u","password":"p"}"#,
        #"{"name":null,"serverUrl":"https://a.example.com","username":"u","password":"p"}"#,
        #"{"name":"A","Name":"B","serverUrl":"https://a.example.com","username":"u","password":"p"}"#,
    ])
    func refusesAnAccountThatIsNotValid(json: String) throws {
        #expect(try both(json) == nil)
        #expect(try both(#"{"accounts":[\#(json)]}"#) == nil)
    }

    @Test func oneBadAccountRefusesTheWholeFile() throws {
        #expect(try both(#"{"accounts":[\#(account),{"serverUrl":"https://b.example.com","username":"u"}]}"#) == nil)
        #expect(try both(#"{"accounts":[{"name":"x"},\#(account)]}"#) == nil)
    }

    @Test func aBadPlaylistRefusesValidAccounts() throws {
        #expect(try both(#"{"accounts":[\#(account)],"playlists":["ftp://x.example.com/a"]}"#) == nil)
        #expect(try both(#"{"accounts":[\#(account)],"playlists":[]}"#) == nil)
    }

    @Test func accountsCannotBeMixedWithTopLevelCredentials() throws {
        #expect(try both(#"{"accounts":[\#(account)],"username":"u"}"#) == nil)
        #expect(try both(#"{"accounts":[\#(account)],"host":"https://x.example.com"}"#) == nil)
        #expect(try both(#"{"accounts":[\#(account)],"PASS":"p"}"#) == nil)
        // `name` and `playlists` are not credentials.
        #expect(try both(#"{"name":"top","accounts":[\#(account)]}"#)?.accounts.count == 1)
    }

    @Test func twoAccountsPropertiesAreRefused() throws {
        #expect(try both(#"{"accounts":[\#(account)],"Accounts":[\#(account)]}"#) == nil)
    }

    // MARK: - The file reader keeps repeated names

    @Test func aRepeatedPropertyNameIsAConflictEvenWithAnIdenticalValue() throws {
        #expect(try read(#"{"serverUrl":"https://a.example.com","username":"u","username":"v","password":"p"}"#) == nil)
        #expect(try read(#"{"serverUrl":"https://a.example.com","username":"u","username":"u","password":"p"}"#) != nil,
                "the same value twice is no conflict")
        #expect(try read(#"{"accounts":[\#(account)],"accounts":[\#(account)]}"#) == nil)
        #expect(try read(#"{"playlists":["https://l.example.com/a.m3u"],"playlists":["https://l.example.com/b.m3u"]}"#) == nil)
        #expect(try read(#"{"name":"A","name":"B","serverUrl":"https://a.example.com","username":"u","password":"p"}"#) == nil)
    }

    @Test func repeatedNamesInUnrelatedPropertiesDoNotMatter() throws {
        #expect(try read(#"{"comment":1,"comment":2,"playlists":["https://l.example.com/a.m3u"]}"#) != nil)
    }

    // MARK: - JSON syntax is strict, like JsonDocument

    @Test(arguments: [
        "", "   ", "{", #"{"playlists":["https://l.example.com/a.m3u"]"#, #"{"playlists":["https://l.example.com/a.m3u"],}"#,
        #"{"playlists":["https://l.example.com/a.m3u",]}"#, #"{'playlists':[]}"#, #"{playlists:[]}"#,
        "{\"playlists\":[\"https://l.example.com/a.m3u\"]} extra", "{\"a\":01}", "{\"a\":-}", "{\"a\":1.}", "{\"a\":.5}",
        "{\"a\":\"line\nbreak\"}", #"{"a":"bad \x escape"}"#, #"{"a":"\u12"}"#, "{\"a\":tru}", "{\"a\":nul}",
        "// comment\n{\"playlists\":[\"https://l.example.com/a.m3u\"]}", "{\"a\":1 /* c */}",
    ])
    func refusesInvalidJSON(json: String) throws {
        #expect(try read(json) == nil)
    }

    @Test func acceptsNumbersWhitespaceAndLiterals() throws {
        let json = "\u{20}\t\r\n{\"n\":[0,-1,1.5e+3,2E-2,true,false,null],\"playlists\":[\"https://l.example.com/a.m3u\"]}\n"
        #expect(try read(json)?.playlistURLs.count == 1)
    }

    @Test func nestingDeeperThanSixtyFourIsRefused() throws {
        func nested(_ depth: Int) -> String {
            String(repeating: "[", count: depth) + String(repeating: "]", count: depth)
        }
        // The root object is depth 1; `a` holds an array chain that makes it `depth` deep in total.
        #expect(try read(#"{"a":\#(nested(63)),"playlists":["https://l.example.com/a.m3u"]}"#) != nil)
        #expect(try read(#"{"a":\#(nested(64)),"playlists":["https://l.example.com/a.m3u"]}"#) == nil)
    }

    // MARK: - Files

    @Test func aMissingOrUnreadableFileIsNil() throws {
        let folder = try TemporaryDirectory()
        #expect(XtreamAccountProfiles.readConfigurationFile(folder.file("missing.json")) == nil)
        #expect(XtreamAccountProfiles.readConfigurationFile(folder.url) == nil, "a folder is not a file")
    }

    @Test func byteOrderMarksAreAccepted() throws {
        let folder = try TemporaryDirectory()
        let json = #"{"playlists":["https://l.example.com/a.m3u"]}"#
        let utf8 = try folder.write(Data([0xEF, 0xBB, 0xBF]) + Data(json.utf8), to: "utf8.json")
        let utf16 = try folder.write(Data([0xFF, 0xFE]) + json.data(using: .utf16LittleEndian)!, to: "utf16.json")
        #expect(XtreamAccountProfiles.readConfigurationFile(utf8)?.playlistURLs.count == 1)
        #expect(XtreamAccountProfiles.readConfigurationFile(utf16)?.playlistURLs.count == 1)
    }

    @Test func theShippedExampleFileIsValid() throws {
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("xtream.example.json")
        try #require(FileManager.default.fileExists(atPath: example.path), "xtream.example.json not found")
        let configuration = try #require(XtreamAccountProfiles.readConfigurationFile(example))
        #expect(configuration.accounts.isEmpty)
        #expect(configuration.playlistURLs == [HTTPPlaylistSource.iptvOrgEnglishURL])
    }

    // MARK: - Finding the file

    @Test func findsTheFileInTheSupportFolder() throws {
        let support = try TemporaryDirectory()
        #expect(XtreamAccountProfiles.findFirstExistingFile(applicationSupportDirectory: support.url) == nil)
        let file = try support.write("{}", to: "xtream.json")
        #expect(XtreamAccountProfiles.findFirstExistingFile(applicationSupportDirectory: support.url) == file)
    }

    @Test func aFolderNamedLikeTheFileDoesNotCount() throws {
        let support = try TemporaryDirectory()
        try FileManager.default.createDirectory(at: support.file("xtream.json"), withIntermediateDirectories: false)
        #expect(XtreamAccountProfiles.findFirstExistingFile(applicationSupportDirectory: support.url) == nil)
    }

    @Test func aMissingSupportFolderIsFine() throws {
        let parent = try TemporaryDirectory()
        let missing = parent.file("does-not-exist")
        #expect(XtreamAccountProfiles.findFirstExistingFile(applicationSupportDirectory: missing) == nil)
    }
}

extension PlaylistConfiguration: CustomTestStringConvertible {
    public var testDescription: String { "PlaylistConfiguration(accounts: \(accounts.count), playlists: \(playlistURLs.count))" }
}
