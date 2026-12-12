import Foundation
import Testing
@testable import ToddTVCore

@Suite struct SettingsValidationTests {
    private func account(server: String = "https://provider.example.com", username: String = "u", password: String = "p")
        -> SourcesSettings.Account
    {
        SourcesSettings.Account(serverURL: server, username: username, password: password)
    }

    // MARK: - Accounts

    @Test func aCompleteAccountIsValid() {
        let validation = account().validation
        #expect(validation.isValid)
        #expect(validation.messages.isEmpty)
    }

    @Test(arguments: [
        "https://provider.example.com", "http://provider.example.com:8080", "  https://provider.example.com/  ",
        "http://provider.example.com/base/player_api.php", "HTTPS://Provider.Example.com", "http://[::1]:8080/x",
    ])
    func acceptsServerAddresses(server: String) {
        #expect(account(server: server).validation.server == nil)
    }

    @Test(arguments: [
        ("", SourcesValidationText.serverMissing),
        ("   ", SourcesValidationText.serverMissing),
        ("provider.example.com", SourcesValidationText.serverScheme),
        ("provider.example.com:8080", SourcesValidationText.serverScheme),
        ("ftp://provider.example.com", SourcesValidationText.serverScheme),
        ("http:provider.example.com", SourcesValidationText.serverScheme),
        ("/just/a/path", SourcesValidationText.serverScheme),
        ("http://", SourcesValidationText.serverHost),
        ("https://user:pw@provider.example.com", SourcesValidationText.serverUserInfo),
        ("https://user@provider.example.com", SourcesValidationText.serverUserInfo),
        ("https://provider.example.com/?x=1", SourcesValidationText.serverQuery),
        ("https://provider.example.com/#top", SourcesValidationText.serverQuery),
        ("https://provider.example.com:99999", SourcesValidationText.serverInvalid),
    ])
    func explainsWhyAServerIsRefused(server: String, message: String) {
        #expect(account(server: server).validation.server == message)
    }

    /// The form must accept exactly what the config reader accepts, or a saved file could be
    /// refused at startup (or a good address refused in the form).
    @Test(arguments: [
        "", " ", "h", "provider.example.com", "https://provider.example.com", "http://provider.example.com:0",
        "https://provider.example.com:65535", "https://provider.example.com:65536", "https://a b.example.com",
        "https://provider.example.com/a b/", "mailto:a@b.example.com", "https://", "https:///path",
        "https://provider.example.com/player_api.php", "https://provider.example.com?", "https://provider.example.com#",
        "https://@provider.example.com", "javascript:alert(1)", "http://127.0.0.1:25461", "https://xn--bcher-kva.example",
    ])
    func serverRulesAgreeWithTheCredentialsReader(server: String) {
        let accepted = XtreamCredentials.make(serverURL: server, username: "u", password: "p") != nil
        #expect((account(server: server).validation.server == nil) == accepted)
    }

    @Test(arguments: ["", "  ", "\t\n"])
    func usernameAndPasswordCannotBeBlank(blank: String) {
        let validation = account(username: blank, password: blank).validation
        #expect(validation.username == SourcesValidationText.usernameMissing)
        #expect(validation.password == SourcesValidationText.passwordMissing)
        #expect(validation.messages == [SourcesValidationText.usernameMissing, SourcesValidationText.passwordMissing])
        #expect(!validation.isValid)
    }

    @Test func aPasswordWithSpacesAroundItIsKeptAsTyped() {
        let typed = account(password: "  pass word  ")
        #expect(typed.validation.isValid)
        #expect(typed.tidied.password == "  pass word  ")
        #expect(typed.credentials?.password == "  pass word  ")
    }

    @Test func theNameIsOptionalAndLabelsLikeTheApp() {
        var named = account()
        #expect(named.label(at: 2) == "Account 3")
        named.name = "  Home; Living Room "
        #expect(named.label(at: 2) == "Home  Living Room")
        #expect(named.validation.isValid)
        #expect(SourcesSettings.Account.defaultLabel(at: 0) == "Account 1")
    }

    // MARK: - Playlists

    @Test(arguments: [
        "https://iptv-org.github.io/iptv/languages/eng.m3u", "http://l.example.com/list.m3u8?token=abc",
        "  https://l.example.com/a.m3u  ", "http://l.example.com:8080/get.php?username=u&password=p&type=m3u_plus",
    ])
    func acceptsPlaylistAddresses(url: String) {
        #expect(SourcesSettings.Playlist(url: url).validationMessage == nil)
    }

    @Test(arguments: [
        ("", SourcesValidationText.playlistMissing),
        ("l.example.com/list.m3u", SourcesValidationText.playlistScheme),
        ("file:///Users/someone/list.m3u", SourcesValidationText.playlistScheme),
        ("/Users/someone/list.m3u", SourcesValidationText.playlistScheme),
        ("C:\\Users\\someone\\list.m3u", SourcesValidationText.playlistScheme),
        ("ftp://l.example.com/list.m3u", SourcesValidationText.playlistScheme),
        ("https://", SourcesValidationText.playlistHost),
        ("https://user:pw@l.example.com/list.m3u", SourcesValidationText.playlistUserInfo),
        ("https://l.example.com:99999/list.m3u", SourcesValidationText.playlistInvalid),
    ])
    func explainsWhyAPlaylistIsRefused(url: String, message: String) {
        #expect(SourcesSettings.Playlist(url: url).validationMessage == message)
    }

    /// Windows reads playlist entries with `Uri.TryCreate` and only keeps http(s) addresses with
    /// a host and no user info: no local files. The form takes exactly what the reader takes.
    @Test(arguments: [
        "https://l.example.com/a.m3u", "file:///tmp/a.m3u", "/tmp/a.m3u", "https://u@l.example.com/a.m3u",
        "https://l.example.com", "https://l.example.com/a b.m3u", "http://l.example.com:70000/a.m3u", "a.m3u",
        "https://l.example.com/a.m3u#frag", "HTTP://L.EXAMPLE.COM/A.M3U",
    ])
    func playlistRulesAgreeWithTheConfigReader(url: String) throws {
        let folder = try TemporaryDirectory()
        let file = try folder.write(#"{"playlists":[\#(SourcesSettingsFile.jsonString(url))]}"#, to: "xtream.json")
        let accepted = XtreamAccountProfiles.readConfigurationFile(file) != nil
        #expect((SourcesSettings.Playlist(url: url).validationMessage == nil) == accepted)
    }
}

/// `SourcesAliases` mirrors private lists in `XtreamAccountProfiles.swift` (and the C# it ports).
/// These tests fail when either side gains or loses a name.
@Suite struct SettingsAliasTests {
    /// The `[...]` literal assigned to `name` in a source file of this repository.
    private func declaredList(_ name: String, in relativePath: String) throws -> [String] {
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: repository.appendingPathComponent(relativePath), encoding: .utf8)
        let pattern = try Regex(#"\b"# + name + #"\s*=\s*[\[{]([^\]}]*)[\]}]"#)
        let match = try #require(source.firstMatch(of: pattern), "no \(name) list in \(relativePath)")
        let body = try #require(match.output[1].substring)
        return body.matches(of: /"([^"]*)"/).map { String($0.output.1) }
    }

    @Test(arguments: [
        ("serverAliases", "ServerAliases", SourcesAliases.server),
        ("usernameAliases", "UsernameAliases", SourcesAliases.username),
        ("passwordAliases", "PasswordAliases", SourcesAliases.password),
    ])
    func mirrorsTheConfigReadersAliases(swiftName: String, csharpName: String, mirrored: [String]) throws {
        #expect(try declaredList(swiftName, in: "mac/ToddTVCore/Sources/ToddTVCore/Services/XtreamAccountProfiles.swift") == mirrored)
        #expect(try declaredList(csharpName, in: "Services/XtreamAccountProfiles.cs") == mirrored)
    }

    /// The reader treats every credential alias at the top level as "this file is one account".
    /// A lone alias with a playlist list is then an incomplete account, so the file is refused;
    /// any other name leaves a valid playlists-only file.
    @Test(arguments: SourcesAliases.server + SourcesAliases.username + SourcesAliases.password + ["name", "servers", "login", "pwd"])
    func everyMirroredAliasIsACredentialToTheReader(name: String) throws {
        let folder = try TemporaryDirectory()
        let file = try folder.write(#"{"\#(name)":"x","playlists":["https://l.example.com/a.m3u"]}"#, to: "xtream.json")
        let isCredential = XtreamAccountProfiles.readConfigurationFile(file) == nil
        #expect(isCredential == SourcesAliases.isCredential(name))
    }
}
