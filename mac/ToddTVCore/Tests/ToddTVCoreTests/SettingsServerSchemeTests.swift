import Foundation
import Testing
@testable import ToddTVCore

/// A server typed as `host:port`, the way many providers hand it out. The form accepts it and saves
/// `http://host:port`; the file readers (here and on Windows) stay strict and always see a full address.
@Suite struct SettingsServerSchemeTests {
    private func account(server: String) -> SourcesSettings.Account {
        SourcesSettings.Account(serverURL: server, username: "u", password: "p")
    }

    // MARK: - What is accepted

    @Test(arguments: [
        ("provider.example.com:8080", "http://provider.example.com:8080"),
        ("provider.example.com", "http://provider.example.com"),
        ("  Provider.Example.com:8080/base  ", "http://Provider.Example.com:8080/base"),
        ("provider.example.com:8080/player_api.php", "http://provider.example.com:8080/player_api.php"),
        ("192.168.1.5:25461", "http://192.168.1.5:25461"),
        ("localhost:8080", "http://localhost:8080"),
        ("[::1]:8080", "http://[::1]:8080"),
        // Port 443 only ever means TLS.
        ("provider.example.com:443", "https://provider.example.com:443"),
        ("provider.example.com:443/base", "https://provider.example.com:443/base"),
        ("[::1]:443", "https://[::1]:443"),
        ("provider.example.com:4430", "http://provider.example.com:4430"),
    ])
    func putsASchemeInFrontOfAServerTypedWithoutOne(typed: String, saved: String) {
        let draft = account(server: typed)
        #expect(draft.formValidation.server == nil)
        #expect(draft.assumingScheme.serverURL == saved)
        #expect(draft.assumedServerNote == "Will use \(saved)")
        // The result is a full address the strict rules accept.
        #expect(draft.assumingScheme.validation.isValid)
    }

    @Test func theNoteNamesTheAddressThatWillBeSaved() {
        #expect(account(server: "provider.example.com:8080").assumedServerNote
            == "Will use http://provider.example.com:8080")
        #expect(SourcesValidationText.serverWillUse("http://x.test") == "Will use http://x.test")
    }

    @Test(arguments: [
        "https://provider.example.com", "http://provider.example.com:8080", "  https://provider.example.com/  ",
        "HTTPS://Provider.Example.com", "http://[::1]:8080/x", "",
    ])
    func leavesAnAddressThatHasASchemeAlone(typed: String) {
        let draft = account(server: typed)
        #expect(draft.assumingScheme.serverURL == typed)
        #expect(draft.assumedServerNote == nil)
        #expect(draft.formValidation.server == draft.validation.server)
    }

    // MARK: - What is still refused

    @Test(arguments: [
        // User info.
        ("user:pw@provider.example.com", SourcesValidationText.serverUserInfo),
        ("user@provider.example.com:8080", SourcesValidationText.serverUserInfo),
        ("https://user:pw@provider.example.com", SourcesValidationText.serverUserInfo),
        // Spaces.
        ("provider example.com", SourcesValidationText.serverInvalid),
        ("provider.example.com :8080", SourcesValidationText.serverInvalid),
        ("provider.example.com:80 80", SourcesValidationText.serverInvalid),
        ("provider.example.com\n:8080", SourcesValidationText.serverInvalid),
        // Another scheme.
        ("ftp://provider.example.com", SourcesValidationText.serverScheme),
        ("file:///Users/someone/xtream", SourcesValidationText.serverScheme),
        ("rtsp://provider.example.com:554", SourcesValidationText.serverScheme),
        ("http:/provider.example.com", SourcesValidationText.serverScheme),
        ("provider.example.com:/path", SourcesValidationText.serverScheme),
        // Not an address.
        ("javascript:alert(1)", SourcesValidationText.serverInvalid),
        ("provider.example.com:abc", SourcesValidationText.serverInvalid),
        ("provider.example.com:99999", SourcesValidationText.serverInvalid),
        ("provider.example.com?x=1", SourcesValidationText.serverQuery),
        ("provider.example.com:8080#top", SourcesValidationText.serverQuery),
        ("/just/a/path", SourcesValidationText.serverHost),
        ("//provider.example.com", SourcesValidationText.serverHost),
        ("", SourcesValidationText.serverMissing),
        ("   ", SourcesValidationText.serverMissing),
    ])
    func stillRefuses(typed: String, message: String) {
        let draft = account(server: typed)
        #expect(draft.formValidation.server == message, "\(typed.debugDescription) gave \(String(describing: draft.formValidation.server))")
        #expect(draft.assumedServerNote == nil)
        #expect(draft.assumingScheme.serverURL == typed)
        #expect(!draft.formValidation.isValid)
    }

    /// Whatever is typed, the form accepts it exactly when the strict credentials reader accepts what the
    /// form would save, and nothing else changes: the other fields and the id are untouched.
    @Test(arguments: [
        "", " ", "h", "provider.example.com", "provider.example.com:8080", "provider.example.com:443",
        "https://provider.example.com", "http://provider.example.com:0", "provider.example.com:65535",
        "provider.example.com:65536", "a b.example.com", "provider.example.com/a b/", "mailto:a@b.example.com",
        "https://", "https:///path", "provider.example.com/player_api.php", "provider.example.com?",
        "provider.example.com#", "@provider.example.com", "javascript:alert(1)", "127.0.0.1:25461",
        "xn--bcher-kva.example", "[::1]", "[::1", "[::1]:", "provider.example.com:", ":8080", "http:", "http://:8080",
    ])
    func theFormAcceptsExactlyWhatTheReaderWouldAfterTheSchemeIsPutIn(typed: String) {
        let draft = account(server: typed)
        let saved = draft.assumingScheme
        let readerAccepts = XtreamCredentials.make(serverURL: saved.serverURL, username: "u", password: "p") != nil
        #expect((draft.formValidation.server == nil) == readerAccepts)
        #expect((draft.formValidation.server == nil) == (saved.validation.server == nil))
        #expect(saved.id == draft.id)
        #expect(saved.username == "u" && saved.password == "p" && saved.name == draft.name)
    }

    @Test func otherFieldsAreJudgedAsBefore() {
        let draft = SourcesSettings.Account(serverURL: "provider.example.com:8080", username: " ", password: "")
        #expect(draft.formValidation.server == nil)
        #expect(draft.formValidation.username == SourcesValidationText.usernameMissing)
        #expect(draft.formValidation.password == SourcesValidationText.passwordMissing)
    }

    // MARK: - The strict readers stay strict

    @Test func theStrictRulesStillRefuseTheShortForm() {
        let draft = account(server: "provider.example.com:8080")
        #expect(draft.validation.server == SourcesValidationText.serverScheme)
        #expect(draft.credentials == nil)
    }

    @Test func savingNeverWritesAnAddressWithoutAScheme() throws {
        let draft = account(server: "provider.example.com:8080")
        #expect(throws: SourcesSaveError.invalidAccount(number: 1)) {
            try SourcesSettingsFile.encode(SourcesSettings(accounts: [draft]))
        }
        let data = try SourcesSettingsFile.encode(SourcesSettings(accounts: [draft.assumingScheme.tidied]))
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains(#""serverUrl": "http://provider.example.com:8080""#))
    }

    @Test func aFileWithoutASchemeIsReportedNotAccepted() throws {
        // The Windows reader refuses such a file as a whole, so Settings must not show it as a good account.
        let result = try SettingsFiles.load(
            #"{"accounts":[{"serverUrl":"provider.example.com:8080","username":"u","password":"p"}]}"#)
        #expect(result.settings.accounts.isEmpty)
        #expect(result.problems.count == 1)
    }

    // MARK: - What the apps read back

    @Test(arguments: ["provider.example.com:8080", "provider.example.com", "provider.example.com:443/base"])
    func theSavedFileLoadsInTheAppsReader(typed: String) throws {
        let saved = account(server: typed).assumingScheme.tidied
        let folder = try TemporaryDirectory()
        let file = folder.file("xtream.json")
        try SourcesSettingsFile.save(SourcesSettings(accounts: [saved]), to: file)

        let configuration = try #require(XtreamAccountProfiles.readConfigurationFile(file))
        let credentials = try #require(configuration.accounts.first?.credentials)
        #expect(saved.credentials?.serverIdentity == credentials.serverIdentity)
        #expect(configuration.accounts.count == 1)
    }

    @Test func theSavedAddressIsTheNormalizedOneTheAppsUse() throws {
        let saved = account(server: "provider.example.com:8080").assumingScheme.tidied
        #expect(saved.credentials?.serverURL.absoluteString == "http://provider.example.com:8080/")
        #expect(saved.credentials?.serverIdentity == "http://provider.example.com:8080")
        let https = account(server: "provider.example.com:443").assumingScheme.tidied
        #expect(https.credentials?.serverIdentity == "https://provider.example.com")
    }

    @Test func theShortFormIsADuplicateOfTheSameServerWithItsScheme() {
        let existing = SourcesSettings.Account(serverURL: "http://provider.example.com:8080", username: "u", password: "p")
        let settings = SourcesSettings(accounts: [existing])
        let draft = account(server: "Provider.Example.com:8080")
        #expect(settings.account(duplicating: draft) == nil)  // the strict key cannot read the short form
        #expect(settings.account(duplicating: draft.assumingScheme)?.id == existing.id)
    }
}
