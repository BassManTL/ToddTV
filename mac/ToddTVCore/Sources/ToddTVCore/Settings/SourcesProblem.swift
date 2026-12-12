import Foundation

/// Something in an `xtream.json` that could not be read and was left out. The rest of the file
/// still loads. Messages name the entry and the field, never a value.
public enum SourcesProblem: Sendable, Equatable, CustomStringConvertible {
    /// The file exists but could not be read.
    case unreadableFile
    /// The file is not standard JSON (comments and trailing commas count), so nothing was read.
    case notJSON
    /// The file is JSON, but not an object (`{ … }`), so nothing was read.
    case notAnObject
    /// `accounts` or `playlists` is there but is not a list.
    case notAList(SourcesListName)
    /// `accounts` or `playlists` appears more than once; only the first was read.
    case repeatedList(SourcesListName)
    /// One account was left out, or lost its name.
    case account(AccountPosition, name: String?, AccountIssue)
    /// One playlist was left out. `number` counts from 1 in the file's list.
    case playlist(number: Int, PlaylistIssue)
    /// Everything in the file was read, but the apps refuse it as a whole (`XtreamAccountProfiles`): an
    /// account at the top level beside an `accounts` list, a blank or repeated `name`, an empty list. A save
    /// here writes the shape they accept. Reported only when nothing else is, since any other problem already
    /// means the next save rewrites the file.
    case unusableUntilSaved

    public enum SourcesListName: String, Sendable, Equatable {
        case accounts
        case playlists
    }

    /// Where the account was in the file.
    public enum AccountPosition: Sendable, Equatable {
        /// The single account written at the top level of the file (the older shape).
        case topLevel
        /// The `number`th entry (from 1) of the `accounts` list.
        case listed(Int)
    }

    public enum AccountIssue: Sendable, Equatable {
        case notAnObject
        case missing(Field)
        case invalidServer(String)
        /// Two aliases of one field (`server` and `url`, say) hold different values.
        case conflicting(Field)
        /// The account loaded, but its `name` was not text and was left out.
        case nameNotText
    }

    public enum Field: String, Sendable, Equatable {
        case server
        case username
        case password
    }

    public enum PlaylistIssue: Sendable, Equatable {
        case notText
        case invalid(String)
    }

    /// True when the problem is about the file's shape, not about something in it that was left out.
    public var leavesSomethingOut: Bool { self != .unusableUntilSaved }

    /// True when the whole file was refused, so nothing in it was read.
    public var isWholeFile: Bool {
        switch self {
        case .unreadableFile, .notJSON, .notAnObject: true
        default: false
        }
    }

    /// One sentence for the Settings window.
    public var message: String {
        switch self {
        case .unreadableFile:
            return "The file couldn't be read."
        case .notJSON:
            return "The file isn't valid JSON, so nothing in it could be read."
        case .notAnObject:
            return "The file doesn't have the expected { … } layout, so nothing in it could be read."
        case .notAList(let list):
            return "“\(list.rawValue)” isn't a list, so it was skipped."
        case .repeatedList(let list):
            return "“\(list.rawValue)” appears more than once; only the first one was read."
        case .account(let position, let name, let issue):
            return "\(Self.accountTitle(position, name: name)): \(Self.text(for: issue))"
        case .playlist(let number, let issue):
            switch issue {
            case .notText: return "Playlist \(number) was skipped: it isn't an address."
            case .invalid(let reason): return "Playlist \(number) was skipped. \(reason)"
            }
        case .unusableUntilSaved:
            return "ToddTV can't use this file until it's saved here."
        }
    }

    public var description: String { message }

    private static func accountTitle(_ position: AccountPosition, name: String?) -> String {
        let base = switch position {
        case .topLevel: "The account at the top of the file"
        case .listed(let number): "Account \(number)"
        }
        guard let name, !name.isBlank else { return base }
        return "\(base) (“\(name.trimmed)”)"
    }

    private static func text(for issue: AccountIssue) -> String {
        switch issue {
        case .notAnObject: "skipped, it isn't an account."
        case .missing(.server): "skipped, it has no server address."
        case .missing(.username): "skipped, it has no username."
        case .missing(.password): "skipped, it has no password."
        case .invalidServer(let reason): "skipped. \(reason)"
        case .conflicting(.server): "skipped, it has two different server addresses."
        case .conflicting(.username): "skipped, it has two different usernames."
        case .conflicting(.password): "skipped, it has two different passwords."
        case .nameNotText: "its name isn't text, so it was left out."
        }
    }
}

/// The words of the Settings window's notice about what the last read of the file found: a headline, the
/// problems one per line, and what the next save does about them.
public struct SourcesLoadNotice: Sendable, Equatable {
    public var headline: String
    public var lines: [String]
    public var note: String
    /// Nothing is wrong any more: the file only needed saving, and it has been saved.
    public var isResolved = false

    /// Nil when there is nothing to say.
    /// - Parameters:
    ///   - backupName: the backup's file name, once the first save has made it.
    ///   - isSaved: the window has saved the file since it read it. A file that only needed saving again is
    ///     fine from then on.
    public init?(problems: [SourcesProblem], fileName: String, backupName: String?, isSaved: Bool = false) {
        guard !problems.isEmpty else { return nil }
        let isWholeFile = problems.contains(where: \.isWholeFile)
        let leavesSomethingOut = problems.contains(where: \.leavesSomethingOut)
        if isSaved, !leavesSomethingOut {
            headline = "\(fileName) was saved in a form ToddTV can use"
            lines = []
            note = backupName.map { "The original file was saved as \($0) before your change." } ?? ""
            isResolved = true
            return
        }
        headline = isWholeFile ? "\(fileName) couldn't be read"
            : leavesSomethingOut ? "Part of \(fileName) couldn't be read"
            : "\(fileName) needs to be saved again"
        lines = problems.map(\.message)
        if let backupName {
            note = "The original file was saved as \(backupName) before your change."
        } else if isWholeFile {
            note = "What you add here replaces the file. The original will be saved as \(fileName).bak first."
        } else if leavesSomethingOut {
            note = "The entries above were left out. Your next change saves the file without them, after saving the original as \(fileName).bak."
        } else {
            note = "Nothing in it was left out. Your next change saves it in a form ToddTV can use, after saving the original as \(fileName).bak."
        }
    }
}
