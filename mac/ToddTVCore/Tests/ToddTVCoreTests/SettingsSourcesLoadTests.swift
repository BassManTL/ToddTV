import Foundation
import Testing
@testable import ToddTVCore

@Suite struct SettingsSourcesLoadTests {
    private let good = #"{"serverUrl":"https://a.example.com","username":"u","password":"p"}"#

    // MARK: - Missing and valid files

    @Test func aMissingFileIsEmptyWithNoProblems() throws {
        let folder = try TemporaryDirectory()
        let result = SourcesSettingsFile.load(from: folder.file("xtream.json"))
        #expect(result.settings.isEmpty)
        #expect(result.problems.isEmpty)
        #expect(!result.fileExists)
        #expect(!result.isLossy)
    }

    @Test func readsAccountsAndPlaylistsInFileOrder() throws {
        let result = try SettingsFiles.load(SourcesFixtures.text("sources-config-accounts.json"))
        #expect(result.problems.isEmpty)
        #expect(result.fileExists)
        #expect(result.settings.accountValues == [
            AccountValues("First; One", "https://first.example.com:8443", "first-user", "first-password"),
            AccountValues("", "http://second.example.com/base/player_api.php", "second-user", "second-password"),
        ])
        #expect(result.settings.playlistURLs == ["https://iptv-org.github.io/iptv/languages/eng.m3u"])
    }

    @Test func labelsMatchTheStrictReader() throws {
        let json = try SourcesFixtures.text("sources-config-accounts.json")
        let settings = try SettingsFiles.load(json).settings
        let folder = try TemporaryDirectory()
        let strict = try #require(XtreamAccountProfiles.readConfigurationFile(folder.write(json, to: "x.json")))
        #expect(settings.accounts.indices.map { settings.accounts[$0].label(at: $0) } == strict.accounts.map(\.label))
        #expect(settings.label(forAccount: settings.accounts[1].id) == "Account 2")
        #expect(settings.label(forAccount: UUID()) == nil)
    }

    @Test func readsTheOneAccountTopLevelShape() throws {
        let result = try SettingsFiles.load(SourcesFixtures.text("sources-config-legacy.json"))
        #expect(result.problems.isEmpty)
        #expect(result.settings.accountValues == [AccountValues("Only", "https://only.example.com", "only-user", "only-password")])
        #expect(result.settings.playlists.isEmpty)
    }

    @Test func readsAPlaylistsOnlyFile() throws {
        let result = try SettingsFiles.load(SourcesFixtures.text("sources-config-playlists.json"))
        #expect(result.problems.isEmpty)
        #expect(result.settings.accounts.isEmpty)
        #expect(result.settings.playlistURLs == [
            "https://iptv-org.github.io/iptv/languages/eng.m3u", "http://other.example.com/list.m3u8?token=abc",
        ])
    }

    @Test func propertyNamesIgnoreLetterCaseAndUnknownOnesAreNotProblems() throws {
        let result = try SettingsFiles.load("""
        {"ACCOUNTS":[{"SERVERURL":"https://a.example.com","UserName":"u","PASS":"p","NAME":"X","comment":[1,2]}],
         "Playlists":["https://l.example.com/a.m3u"],"note":null}
        """)
        #expect(result.problems.isEmpty)
        #expect(result.settings.accountValues == [AccountValues("X", "https://a.example.com", "u", "p")])
        #expect(result.settings.playlistURLs == ["https://l.example.com/a.m3u"])
        // A save would drop "comment" and "note", so the first one backs the file up.
        #expect(result.hasExtraFields)
        #expect(result.isLossy)
    }

    // MARK: - Extra fields: not problems, but the first save backs the file up

    @Test func aNotesFieldOnAnAccountIsAnExtraField() throws {
        let result = try SettingsFiles.load(
            #"{"accounts":[{"name":"Home","serverUrl":"https://a.example.com","username":"u","password":"p","notes":"the old box"}]}"#)
        #expect(result.problems.isEmpty)
        #expect(result.settings.accounts.count == 1)
        #expect(result.hasExtraFields)
        #expect(result.isLossy)
    }

    @Test func aTopLevelCommentIsAnExtraField() throws {
        let result = try SettingsFiles.load(#"{"_comment":"written by hand","playlists":["https://l.example.com/a.m3u"]}"#)
        #expect(result.problems.isEmpty)
        #expect(result.hasExtraFields)
        #expect(result.isLossy)
    }

    @Test func aTopLevelAccountsFieldsAreNotExtraButOthersBesideThemAre() throws {
        let clean = try SettingsFiles.load(#"{"name":"Only","server":"https://a.example.com","user":"u","pass":"p"}"#)
        #expect(!clean.hasExtraFields)
        #expect(!clean.isLossy)
        let noted = try SettingsFiles.load(#"{"name":"Only","server":"https://a.example.com","user":"u","pass":"p","_comment":"x"}"#)
        #expect(noted.hasExtraFields)
    }

    @Test func aTopLevelNameWithNoAccountThereIsAnExtraField() throws {
        // Without credentials at the top level nothing reads a top-level "name".
        let result = try SettingsFiles.load(#"{"name":"My sources","playlists":["https://l.example.com/a.m3u"]}"#)
        #expect(result.problems.isEmpty)
        #expect(result.hasExtraFields)
    }

    @Test func aCredentialThatIsNotTextBesideOneThatIsIsAnExtraField() throws {
        // This reader passes over "server": 42 and uses "url"; a save keeps only the url. (The apps refuse the
        // file until then.)
        let result = try SettingsFiles.load(
            #"{"accounts":[{"server":42,"url":"https://a.example.com","user":"u","pass":"p"}]}"#)
        #expect(result.problems == [.unusableUntilSaved])
        #expect(result.settings.accounts.map(\.serverURL) == ["https://a.example.com"])
        #expect(result.hasExtraFields)
    }

    @Test(arguments: [
        #"{"accounts":[{"name":"Home","serverUrl":"https://a.example.com","username":"u","password":"p"}],"playlists":["https://l.example.com/a.m3u"]}"#,
        #"{"Accounts":[{"SERVER":"https://a.example.com","User":"u","Pass":"p"}]}"#,
        #"{"server":"https://a.example.com","user":"u","pass":"p","playlists":["https://l.example.com/a.m3u"]}"#,
    ])
    func aFileOfKnownFieldsHasNoExtraFields(json: String) throws {
        let result = try SettingsFiles.load(json)
        #expect(!result.hasExtraFields)
        #expect(!result.isLossy)
    }

    @Test func aFileWithExtraFieldsIsBackedUpOnTheFirstSave() throws {
        let folder = try TemporaryDirectory()
        let json = #"{"_comment":"hand-made","accounts":[{"serverUrl":"https://a.example.com","username":"u","password":"p","notes":"n"}]}"#
        let url = try folder.write(json, to: "xtream.json")
        let loaded = SourcesSettingsFile.load(from: url)
        #expect(loaded.isLossy)
        // What the Settings window does before its first save over a lossy file.
        let backup = try SourcesSettingsFile.backUp(url)
        try SourcesSettingsFile.save(loaded.settings, to: url)
        #expect(try String(contentsOf: backup, encoding: .utf8) == json)
        let saved = SourcesSettingsFile.load(from: url)
        #expect(!saved.hasExtraFields)
        #expect(saved.settings.accounts.count == 1)
    }

    @Test(arguments: SourcesAliases.server)
    func readsEveryServerAlias(alias: String) throws {
        let result = try SettingsFiles.load(#"{"accounts":[{"\#(alias.uppercased())":"https://a.example.com","user":"u","pass":"p"}]}"#)
        #expect(result.settings.accounts.map(\.serverURL) == ["https://a.example.com"])
    }

    @Test(arguments: SourcesAliases.username)
    func readsEveryUsernameAlias(alias: String) throws {
        let result = try SettingsFiles.load(#"{"accounts":[{"url":"https://a.example.com","\#(alias)":"someone","pass":"p"}]}"#)
        #expect(result.settings.accounts.map(\.username) == ["someone"])
    }

    @Test(arguments: SourcesAliases.password)
    func readsEveryPasswordAlias(alias: String) throws {
        let result = try SettingsFiles.load(#"{"accounts":[{"url":"https://a.example.com","user":"u","\#(alias)":"secret"}]}"#)
        #expect(result.settings.accounts.map(\.password) == ["secret"])
    }

    @Test func aliasesThatAgreeAreFine() throws {
        let result = try SettingsFiles.load(
            #"{"server":"https://a.example.com","url":"https://a.example.com","user":"u","username":"u","pass":"p"}"#)
        #expect(result.problems.isEmpty)
        #expect(result.settings.accounts.count == 1)
    }

    @Test func aliasesThatAgreeOnlyOnceTrimmedAreReadButTheAppCantUseThemYet() throws {
        // The apps compare aliases byte for byte; this reader trims them first, and a save writes one.
        let result = try SettingsFiles.load(
            #"{"server":"https://a.example.com","url":" https://a.example.com ","user":"u","username":"u","pass":"p"}"#)
        #expect(result.problems == [.unusableUntilSaved])
        #expect(result.settings.accounts.count == 1)
    }

    @Test func surroundingSpacesAreDroppedExceptFromThePassword() throws {
        let result = try SettingsFiles.load(
            #"{"accounts":[{"name":"  Home  ","serverUrl":"  https://a.example.com  ","username":"  u  ","password":"  p  "}]}"#)
        #expect(result.settings.accountValues == [AccountValues("Home", "https://a.example.com", "u", "  p  ")])
    }

    @Test func aByteOrderMarkIsSkipped() throws {
        let folder = try TemporaryDirectory()
        let url = try folder.write(Data([0xEF, 0xBB, 0xBF]) + Data(good.utf8), to: "xtream.json")
        #expect(SourcesSettingsFile.load(from: url).settings.accounts.count == 1)
    }

    @Test func aTopLevelAccountNextToAnAccountsListIsKeptFirst() throws {
        // The strict reader refuses this mix; the Settings window keeps both, says the app can't use the file
        // yet, and saves them as a list.
        let result = try SettingsFiles.load("""
        {"server":"https://top.example.com","user":"t","pass":"p","accounts":[\(good)]}
        """)
        #expect(result.problems == [.unusableUntilSaved])
        #expect(result.isLossy)
        #expect(result.settings.accounts.map(\.serverURL) == ["https://top.example.com", "https://a.example.com"])
    }

    // MARK: - One bad entry doesn't sink the file

    @Test func badAccountsAreLeftOutAndReportedAndTheRestLoad() throws {
        let result = try SettingsFiles.load("""
        {"accounts":[
          \(good),
          {"name":"No Password","serverUrl":"https://b.example.com","username":"u"},
          {"serverUrl":"ftp://c.example.com","username":"u","password":"p"},
          "not an account",
          {"server":"https://d.example.com","url":"https://e.example.com","user":"u","pass":"p"},
          {"serverUrl":"https://f.example.com","username":"  ","password":"p"},
          {"name":"Last","serverUrl":"https://g.example.com","username":"u","password":"p"}
        ]}
        """)
        #expect(result.settings.accounts.map(\.serverURL) == ["https://a.example.com", "https://g.example.com"])
        #expect(result.problems == [
            .account(.listed(2), name: "No Password", .missing(.password)),
            .account(.listed(3), name: nil, .invalidServer(SourcesValidationText.serverScheme)),
            .account(.listed(4), name: nil, .notAnObject),
            .account(.listed(5), name: nil, .conflicting(.server)),
            .account(.listed(6), name: nil, .missing(.username)),
        ])
        #expect(result.isLossy)
    }

    @Test func aMissingServerIsReportedBeforeTheOtherFields() throws {
        let result = try SettingsFiles.load(#"{"accounts":[{"name":"Nothing"}]}"#)
        #expect(result.problems == [.account(.listed(1), name: "Nothing", .missing(.server))])
    }

    @Test func aNameThatIsNotTextIsDroppedButTheAccountStays() throws {
        let result = try SettingsFiles.load(#"{"accounts":[{"name":7,"serverUrl":"https://a.example.com","username":"u","password":"p"}]}"#)
        #expect(result.settings.accountValues == [AccountValues("", "https://a.example.com", "u", "p")])
        #expect(result.problems == [.account(.listed(1), name: nil, .nameNotText)])
    }

    @Test func aBlankNameIsTheDefaultLabelButTheAppCantUseTheFileYet() throws {
        // The strict reader refuses a blank name; a save leaves it out.
        let result = try SettingsFiles.load(#"{"accounts":[{"name":"   ","serverUrl":"https://a.example.com","username":"u","password":"p"}]}"#)
        #expect(result.problems == [.unusableUntilSaved])
        #expect(result.settings.accounts[0].name == "")
        #expect(result.settings.accounts[0].label(at: 0) == "Account 1")
    }

    @Test func aBadTopLevelAccountIsReportedAsSuch() throws {
        let result = try SettingsFiles.load(#"{"server":"https://a.example.com","user":"u","playlists":["https://l.example.com/a.m3u"]}"#)
        #expect(result.problems == [.account(.topLevel, name: nil, .missing(.password))])
        #expect(result.settings.playlists.count == 1)
    }

    @Test func badPlaylistsAreLeftOutAndReported() throws {
        let result = try SettingsFiles.load("""
        {"playlists":["https://l.example.com/a.m3u", 5, "ftp://l.example.com/b.m3u", "/Users/someone/list.m3u",
                      "https://user:pw@l.example.com/c.m3u", "  https://l.example.com/d.m3u  "]}
        """)
        #expect(result.settings.playlistURLs == ["https://l.example.com/a.m3u", "https://l.example.com/d.m3u"])
        #expect(result.problems == [
            .playlist(number: 2, .notText),
            .playlist(number: 3, .invalid(SourcesValidationText.playlistScheme)),
            .playlist(number: 4, .invalid(SourcesValidationText.playlistScheme)),
            .playlist(number: 5, .invalid(SourcesValidationText.playlistUserInfo)),
        ])
    }

    @Test func emptyListsAreEmptyButTheAppCantUseTheFile() throws {
        let result = try SettingsFiles.load(#"{"accounts":[],"playlists":[]}"#)
        #expect(result.problems == [.unusableUntilSaved])
        #expect(result.settings.isEmpty)
    }

    @Test func listsThatAreNotListsAreReported() throws {
        let result = try SettingsFiles.load(#"{"accounts":{"a":1},"playlists":"https://l.example.com/a.m3u"}"#)
        #expect(result.problems == [.notAList(.accounts), .notAList(.playlists)])
        #expect(result.settings.isEmpty)
    }

    @Test func repeatedListsReadOnlyTheFirst() throws {
        let result = try SettingsFiles.load(#"{"accounts":[\#(good)],"Accounts":[],"playlists":["https://l.example.com/a.m3u"],"PLAYLISTS":[]}"#)
        #expect(result.settings.accounts.count == 1)
        #expect(result.settings.playlists.count == 1)
        #expect(result.problems == [.repeatedList(.accounts), .repeatedList(.playlists)])
    }

    // MARK: - Files the app refuses as a whole

    @Test(arguments: [
        #"{"server":"https://top.example.com","user":"t","pass":"p","accounts":[{"url":"https://a.example.com","user":"u","pass":"p"}]}"#,
        #"{"accounts":[{"name":"One","name":"Two","serverUrl":"https://a.example.com","username":"u","password":"p"}]}"#,
        #"{"playlists":[]}"#,
        "{}",
    ])
    func aFileTheStrictReaderRefusesSaysSo(json: String) throws {
        let folder = try TemporaryDirectory()
        let url = try folder.write(json, to: "xtream.json")
        #expect(XtreamAccountProfiles.readConfigurationFile(url) == nil)
        let result = SourcesSettingsFile.load(from: url)
        #expect(result.problems == [.unusableUntilSaved])
        #expect(result.isLossy)
    }

    @Test func savingARefusedFileWritesOneTheAppReads() throws {
        let folder = try TemporaryDirectory()
        let url = try folder.write(
            #"{"server":"https://top.example.com","user":"t","pass":"p","accounts":[\#(good)]}"#, to: "xtream.json")
        #expect(XtreamAccountProfiles.readConfigurationFile(url) == nil)
        let loaded = SourcesSettingsFile.load(from: url)
        try SourcesSettingsFile.save(loaded.settings, to: url)
        let strict = try #require(XtreamAccountProfiles.readConfigurationFile(url))
        #expect(strict.accounts.count == 2)
        #expect(SourcesSettingsFile.load(from: url).problems.isEmpty)
    }

    @Test func aFileWithOtherProblemsDoesNotAlsoSayTheAppCantUseIt() throws {
        // The strict reader refuses this too, but the skipped account already says the file will be rewritten.
        let result = try SettingsFiles.load(#"{"accounts":[\#(good),{"serverUrl":"https://b.example.com","username":"u"}]}"#)
        #expect(result.problems == [.account(.listed(2), name: nil, .missing(.password))])
    }

    @Test func importingARefusedFileDoesNotReportItsShape() throws {
        let folder = try TemporaryDirectory()
        let url = try folder.write(
            #"{"server":"https://top.example.com","user":"t","pass":"p","accounts":[\#(good)]}"#, to: "windows.json")
        var settings = SourcesSettings()
        let summary = settings.importFile(at: url)
        #expect(summary.addedAccounts == 2)
        #expect(summary.problems.isEmpty)
    }

    // MARK: - The notice

    @Test func theNoticeForAFileTheAppCantUseSaysNothingWasLeftOut() throws {
        let notice = try #require(SourcesLoadNotice(problems: [.unusableUntilSaved], fileName: "xtream.json", backupName: nil))
        #expect(notice.headline == "xtream.json needs to be saved again")
        #expect(notice.lines == ["ToddTV can't use this file until it's saved here."])
        #expect(notice.note
            == "Nothing in it was left out. Your next change saves it in a form ToddTV can use, after saving the original as xtream.json.bak.")
    }

    @Test func theNoticeKeepsItsWordsForLeftOutEntriesAndWholeFiles() throws {
        let partial = try #require(SourcesLoadNotice(
            problems: [.playlist(number: 2, .notText)], fileName: "xtream.json", backupName: nil))
        #expect(partial.headline == "Part of xtream.json couldn't be read")
        #expect(partial.note
            == "The entries above were left out. Your next change saves the file without them, after saving the original as xtream.json.bak.")
        let whole = try #require(SourcesLoadNotice(problems: [.notJSON], fileName: "xtream.json", backupName: nil))
        #expect(whole.headline == "xtream.json couldn't be read")
        #expect(whole.note == "What you add here replaces the file. The original will be saved as xtream.json.bak first.")
        let saved = try #require(SourcesLoadNotice(problems: [.unusableUntilSaved], fileName: "xtream.json", backupName: "xtream.json.bak"))
        #expect(saved.note == "The original file was saved as xtream.json.bak before your change.")
        #expect(SourcesLoadNotice(problems: [], fileName: "xtream.json", backupName: nil) == nil)
    }

    @Test func onceSavedAFileThatOnlyNeededSavingSaysItIsFine() throws {
        let notice = try #require(SourcesLoadNotice(
            problems: [.unusableUntilSaved], fileName: "xtream.json", backupName: "xtream.json.bak", isSaved: true))
        #expect(notice.headline == "xtream.json was saved in a form ToddTV can use")
        #expect(notice.isResolved)
        #expect(notice.lines.isEmpty)
        #expect(notice.note == "The original file was saved as xtream.json.bak before your change.")
        // What was left out stays listed after a save: it is gone from the file now.
        let partial = try #require(SourcesLoadNotice(
            problems: [.playlist(number: 2, .notText)], fileName: "xtream.json", backupName: "xtream.json.bak", isSaved: true))
        #expect(partial.headline == "Part of xtream.json couldn't be read")
        #expect(partial.lines == ["Playlist 2 was skipped: it isn't an address."])
        #expect(!partial.isResolved)
    }

    // MARK: - Whole-file problems

    @Test(arguments: [
        #"{"accounts":[],}"#, "// comment\n{}", "", "{} {}", "{\"a\":1", "'single'",
    ])
    func aFileThatIsNotStandardJSONReadsNothing(json: String) throws {
        let result = try SettingsFiles.load(json)
        #expect(result.problems == [.notJSON])
        #expect(result.settings.isEmpty)
        #expect(result.isLossy)
    }

    @Test(arguments: ["[]", #""text""#, "42", "null"])
    func aFileThatIsNotAnObjectReadsNothing(json: String) throws {
        #expect(try SettingsFiles.load(json).problems == [.notAnObject])
    }

    @Test func aFolderNamedLikeTheFileIsUnreadable() throws {
        let folder = try TemporaryDirectory()
        try FileManager.default.createDirectory(at: folder.file("xtream.json"), withIntermediateDirectories: true)
        let result = SourcesSettingsFile.load(from: folder.file("xtream.json"))
        #expect(result.problems == [.unreadableFile])
        #expect(result.fileExists)
    }

    // MARK: - Messages

    @Test func problemMessagesNameTheEntryButNeverAValue() throws {
        let result = try SettingsFiles.load("""
        {"accounts":[{"name":"Home","server":"https://u:hunter2-secret@a.example.com","user":"u","pass":"hunter2-secret"},
                     {"server":"https://a.example.com","user":"u","pass":"hunter2-secret","password":"other-secret"}],
         "playlists":["https://u:hunter2-secret@l.example.com/a.m3u"]}
        """)
        let messages = result.problems.map(\.message)
        #expect(messages == [
            "Account 1 (“Home”): skipped. \(SourcesValidationText.serverUserInfo)",
            "Account 2: skipped, it has two different passwords.",
            "Playlist 1 was skipped. \(SourcesValidationText.playlistUserInfo)",
        ])
        #expect(!messages.joined().contains("secret"))
    }

    @Test func wholeFileProblemsSayNothingWasRead() {
        #expect(SourcesProblem.notJSON.isWholeFile)
        #expect(SourcesProblem.notJSON.message == "The file isn't valid JSON, so nothing in it could be read.")
        #expect(SourcesProblem.unreadableFile.isWholeFile)
        #expect(!SourcesProblem.repeatedList(.accounts).isWholeFile)
        #expect(SourcesProblem.account(.topLevel, name: nil, .missing(.server)).message
            == "The account at the top of the file: skipped, it has no server address.")
    }
}
