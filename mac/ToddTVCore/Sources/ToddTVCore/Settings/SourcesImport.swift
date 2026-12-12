import Foundation

/// What importing another `xtream.json` did.
public struct SourcesImportSummary: Sendable, Equatable {
    public var addedAccounts = 0
    public var addedPlaylists = 0
    /// Accounts left out because the list already had one with the same normalized server and
    /// username (or the imported file listed it twice).
    public var duplicateAccounts = 0
    /// Playlists left out because the list already had the same address.
    public var duplicatePlaylists = 0
    /// Entries (or the whole file) that could not be read, and why.
    public var problems: [SourcesProblem] = []

    public init() {}

    public var addedCount: Int { addedAccounts + addedPlaylists }
    public var duplicateCount: Int { duplicateAccounts + duplicatePlaylists }

    /// A title for the alert after an import.
    public var title: String { addedCount > 0 ? "Import Finished" : "Nothing Imported" }

    /// What happened, one line per kind of outcome, for the alert's message.
    public var message: String {
        var lines: [String] = []
        if addedCount > 0 {
            lines.append("Added \(Self.list(accounts: addedAccounts, playlists: addedPlaylists)).")
        }
        if duplicateCount > 0 {
            lines.append("Already in your list, so skipped: \(Self.list(accounts: duplicateAccounts, playlists: duplicatePlaylists)).")
        }
        if !problems.isEmpty {
            lines.append(problems.count == 1 ? "1 problem:" : "\(problems.count) problems:")
            lines += problems.map { "• \($0.message)" }
        }
        if lines.isEmpty { lines.append("The file has no accounts or playlists.") }
        return lines.joined(separator: "\n")
    }

    /// `2 accounts and 1 playlist`, leaving out a kind with none.
    static func list(accounts: Int, playlists: Int) -> String {
        let parts = [(accounts, "account"), (playlists, "playlist")]
            .filter { $0.0 > 0 }
            .map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }
        return parts.joined(separator: " and ")
    }
}

extension SourcesSettings {
    /// Another account in the list (not `account` itself, matched by id) that signs in to the same
    /// server with the same username, or nil. Same rule as importing.
    public func account(duplicating account: Account) -> Account? {
        guard let key = account.duplicateKey else { return nil }
        return accounts.first { $0.id != account.id && $0.duplicateKey == key }
    }

    /// Another playlist in the list (not `playlist` itself) with the same address, or nil.
    public func playlist(duplicating playlist: Playlist) -> Playlist? {
        guard let key = playlist.duplicateKey else { return nil }
        return playlists.first { $0.id != playlist.id && $0.duplicateKey == key }
    }

    /// Adds the sources of the `xtream.json` at `url` (a Windows one, say) after the current ones.
    /// The file is read like `SourcesSettingsFile.load(from:)`: its bad entries are reported in the
    /// summary and the rest still import.
    public mutating func importFile(at url: URL) -> SourcesImportSummary {
        let loaded = SourcesSettingsFile.load(from: url)
        var summary = merge(loaded.settings)
        // The imported entries are saved in this file's shape, so the other file's shape doesn't matter.
        let problems = loaded.problems.filter { $0 != .unusableUntilSaved }
        summary.problems = (loaded.fileExists ? problems : [.unreadableFile]) + summary.problems
        return summary
    }

    /// Adds `other`'s accounts and playlists after the current ones, leaving out duplicates: an
    /// account with the same normalized server and username as one already here, a playlist with
    /// the same address. Invalid entries are left out and reported.
    public mutating func merge(_ other: SourcesSettings) -> SourcesImportSummary {
        var summary = SourcesImportSummary()

        var accountKeys = Set(accounts.compactMap(\.duplicateKey))
        for (index, account) in other.accounts.enumerated() {
            guard let key = account.duplicateKey else {
                summary.problems.append(.account(.listed(index + 1), name: account.name, Self.issue(account.validation)))
                continue
            }
            guard accountKeys.insert(key).inserted else {
                summary.duplicateAccounts += 1
                continue
            }
            accounts.append(SourcesSettings.Account(
                name: account.name, serverURL: account.serverURL, username: account.username, password: account.password
            ).tidied)
            summary.addedAccounts += 1
        }

        var playlistKeys = Set(playlists.compactMap(\.duplicateKey))
        for (index, playlist) in other.playlists.enumerated() {
            guard let key = playlist.duplicateKey else {
                summary.problems.append(.playlist(
                    number: index + 1, .invalid(playlist.validationMessage ?? SourcesValidationText.playlistInvalid)))
                continue
            }
            guard playlistKeys.insert(key).inserted else {
                summary.duplicatePlaylists += 1
                continue
            }
            playlists.append(SourcesSettings.Playlist(url: playlist.url).tidied)
            summary.addedPlaylists += 1
        }
        return summary
    }

    private static func issue(_ validation: AccountValidation) -> SourcesProblem.AccountIssue {
        if let server = validation.server {
            return server == SourcesValidationText.serverMissing ? .missing(.server) : .invalidServer(server)
        }
        return validation.username != nil ? .missing(.username) : .missing(.password)
    }
}
