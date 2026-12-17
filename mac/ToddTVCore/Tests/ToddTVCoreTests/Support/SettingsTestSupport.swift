import Foundation
import Testing
@testable import ToddTVCore

// Shared helpers for the Settings tests (sources file, validation, import, sign-in check).

/// An account's values without its id, so two reads of the same file compare equal.
struct AccountValues: Equatable, CustomTestStringConvertible {
    var name: String
    var server: String
    var username: String
    var password: String

    init(_ name: String, _ server: String, _ username: String, _ password: String) {
        self.name = name
        self.server = server
        self.username = username
        self.password = password
    }

    init(_ account: SourcesSettings.Account) {
        self.init(account.name, account.serverURL, account.username, account.password)
    }

    // Test fixtures only hold placeholder passwords, but keep failure output in the same habit.
    var testDescription: String { "(\(name.debugDescription), \(server), \(username), password: \(password.count) chars)" }
}

extension SourcesSettings {
    var accountValues: [AccountValues] { accounts.map(AccountValues.init) }
    var playlistURLs: [String] { playlists.map(\.url) }

    static func with(accounts: [AccountValues] = [], playlists: [String] = []) -> SourcesSettings {
        SourcesSettings(
            accounts: accounts.map { SourcesSettings.Account(name: $0.name, serverURL: $0.server, username: $0.username, password: $0.password) },
            playlists: playlists.map { SourcesSettings.Playlist(url: $0) })
    }
}

enum SettingsFiles {
    /// Loads `json` through a real file, the way the Settings window does.
    static func load(_ json: String) throws -> SourcesLoadResult {
        let folder = try TemporaryDirectory()
        return SourcesSettingsFile.load(from: try folder.write(json, to: "xtream.json"))
    }

    /// POSIX permission bits of the item at `url`.
    static func permissions(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try #require(attributes[.posixPermissions] as? Int)
    }
}
