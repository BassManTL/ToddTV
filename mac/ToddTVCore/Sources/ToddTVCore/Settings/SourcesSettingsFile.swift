import Foundation

/// What `SourcesSettingsFile.load(from:)` found.
public struct SourcesLoadResult: Sendable, Equatable {
    /// Everything that could be read, in file order.
    public var settings: SourcesSettings
    /// What was left out, and why. Empty for a clean file and for a missing one.
    public var problems: [SourcesProblem]
    /// False when there is no file yet (first run).
    public var fileExists: Bool
    /// The file holds members the apps don't read (a `"notes"` on an account, a top-level `"_comment"`), or a
    /// value of the wrong kind under a name they do read. Neither app minds them, so the Settings window does not
    /// list them as problems, but a save writes the canonical file without them.
    public var hasExtraFields: Bool

    public init(settings: SourcesSettings, problems: [SourcesProblem], fileExists: Bool, hasExtraFields: Bool = false) {
        self.settings = settings
        self.problems = problems
        self.fileExists = fileExists
        self.hasExtraFields = hasExtraFields
    }

    /// Writing `settings` back would lose something the file holds (the entries in `problems`, or the extra
    /// fields), so the first save copies the file to `<name>.bak` first.
    public var isLossy: Bool { fileExists && (!problems.isEmpty || hasExtraFields) }
}

/// Saving refused to write a file the apps would reject as a whole.
public enum SourcesSaveError: Error, Sendable, Equatable, CustomStringConvertible {
    /// The `number`th account (from 1) is incomplete or invalid.
    case invalidAccount(number: Int)
    /// The `number`th playlist (from 1) is not an http(s) address.
    case invalidPlaylist(number: Int)

    public var description: String {
        switch self {
        case .invalidAccount(let number): "Account \(number) is incomplete, so nothing was saved."
        case .invalidPlaylist(let number): "Playlist \(number) isn't a valid address, so nothing was saved."
        }
    }
}

/// Reads and writes `xtream.json` for the Settings window.
///
/// Reading is tolerant: the same property aliases, letter-case rules and shapes as
/// `XtreamAccountProfiles` (an `accounts` list, a single account at the top level, a `playlists`
/// list), but one bad entry is left out and reported instead of refusing the whole file.
///
/// Writing always uses the canonical shape, which the Windows reader (`TryParseConfiguration` in
/// `Services/XtreamAccountProfiles.cs`) and `XtreamAccountProfiles` both accept:
///
///     {"accounts":[{"name","serverUrl","username","password"}],"playlists":["https://…"]}
///
/// `name` is left out when blank, and so is each list when empty (both readers refuse an empty
/// list or a blank name). Settings with no sources at all remove the file, so the apps fall back
/// to the IPTV-org English list as on first run.
public enum SourcesSettingsFile {
    public static let fileName = "xtream.json"

    /// `~/Library/Application Support/ToddTV/xtream.json`, the file `StartupCatalog` reads.
    public static func defaultFileURL() -> URL {
        StartupCatalog.defaultApplicationSupportDirectory().appendingPathComponent(fileName)
    }

    // MARK: - Reading

    /// Reads the sources in `url`. A missing file is empty settings with no problems.
    public static func load(from url: URL) -> SourcesLoadResult {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return SourcesLoadResult(settings: SourcesSettings(), problems: [], fileExists: false)
        }
        guard !isDirectory.boolValue, let data = try? Data(contentsOf: url) else {
            return SourcesLoadResult(settings: SourcesSettings(), problems: [.unreadableFile], fileExists: true)
        }
        let reading = read(data)
        return SourcesLoadResult(
            settings: reading.settings, problems: reading.problems, fileExists: true,
            hasExtraFields: reading.hasExtraFields)
    }

    /// What `read` found in a file's contents.
    struct Reading {
        var settings = SourcesSettings()
        var problems: [SourcesProblem] = []
        var hasExtraFields = false
    }

    /// Reads file contents: the same text decoding and JSON rules as `XtreamAccountProfiles`.
    static func read(_ data: Data) -> Reading {
        guard let root = ConfigJSON.parse(SourceText.decode(data)) else { return Reading(problems: [.notJSON]) }
        guard let members = Field.members(of: root) else { return Reading(problems: [.notAnObject]) }

        var reader = Reader()
        // The older one-account shape. Unlike the strict reader, an account written at the top
        // level is kept even when an `accounts` list is there too.
        let hasTopLevelAccount = members.contains(where: { SourcesAliases.isCredential($0.name) })
        if hasTopLevelAccount {
            reader.readAccount(root, at: .topLevel)
        }
        reader.noteExtraFields(in: members) { name in
            InvariantText.equalsIgnoringCase(name, SourcesProblem.SourcesListName.accounts.rawValue)
                || InvariantText.equalsIgnoringCase(name, SourcesProblem.SourcesListName.playlists.rawValue)
                || (hasTopLevelAccount && SourcesAliases.isAccountField(name))
        }
        if let items = reader.list(.accounts, in: members) {
            for (index, item) in items.enumerated() {
                reader.readAccount(item, at: .listed(index + 1))
            }
        }
        if let items = reader.list(.playlists, in: members) {
            for (index, item) in items.enumerated() {
                reader.readPlaylist(item, number: index + 1)
            }
        }
        // This reader keeps what it can; the apps' reader refuses some files this one reads cleanly. Say so, or
        // the window would show a clean file that the app won't load.
        if reader.problems.isEmpty, XtreamAccountProfiles.parseConfiguration(root) == nil {
            reader.problems.append(.unusableUntilSaved)
        }
        return Reading(settings: reader.settings, problems: reader.problems, hasExtraFields: reader.hasExtraFields)
    }

    /// One object member. `ConfigJSON.Member` is a tuple, and a closure over that tuple trips a
    /// "circular reference" in the Swift 6 compiler outside the file that declares it, so the
    /// reader copies members into this first.
    private struct Field {
        let name: String
        let value: ConfigJSON

        static func members(of node: ConfigJSON) -> [Field]? {
            guard case .object(let members) = node else { return nil }
            var fields: [Field] = []
            for member in members {
                fields.append(Field(name: member.name, value: member.value))
            }
            return fields
        }
    }

    private struct Reader {
        var settings = SourcesSettings()
        var problems: [SourcesProblem] = []
        var hasExtraFields = false

        /// Notes a member that a save would drop without a problem to say so: one whose name `isKnown` does not
        /// accept, or an account field whose value is not text (the readers pass it over).
        mutating func noteExtraFields(in members: [Field], isKnown: (String) -> Bool) {
            for member in members {
                if !isKnown(member.name) {
                    hasExtraFields = true
                } else if SourcesAliases.isCredential(member.name), !Self.isText(member.value) {
                    hasExtraFields = true
                }
            }
        }

        private static func isText(_ value: ConfigJSON) -> Bool {
            if case .string = value { true } else { false }
        }

        /// The first member named `name` (letter case ignored), if it is a list.
        mutating func list(_ name: SourcesProblem.SourcesListName, in members: [Field]) -> [ConfigJSON]? {
            let matches = members.filter { InvariantText.equalsIgnoringCase($0.name, name.rawValue) }
            guard let first = matches.first else { return nil }
            if matches.count > 1 { problems.append(.repeatedList(name)) }
            guard case .array(let items) = first.value else {
                problems.append(.notAList(name))
                return nil
            }
            return items
        }

        mutating func readAccount(_ node: ConfigJSON, at position: SourcesProblem.AccountPosition) {
            guard let members = Field.members(of: node) else {
                problems.append(.account(position, name: nil, .notAnObject))
                return
            }
            let (name, nameIsText) = Self.readName(members)
            let server: String, username: String, password: String
            do {
                server = try Self.readOne(members, SourcesAliases.server, .server)
                username = try Self.readOne(members, SourcesAliases.username, .username)
                password = try Self.readOne(members, SourcesAliases.password, .password)
            } catch {
                problems.append(.account(position, name: name, error.issue))
                return
            }

            let account = SourcesSettings.Account(name: name ?? "", serverURL: server, username: username, password: password)
                .tidied
            if let reason = account.validation.server {
                problems.append(.account(position, name: name, .invalidServer(reason)))
                return
            }
            if !nameIsText { problems.append(.account(position, name: nil, .nameNotText)) }
            // The top-level account's members are the file's own, which `read` looks over.
            if case .listed = position { noteExtraFields(in: members, isKnown: SourcesAliases.isAccountField) }
            settings.accounts.append(account)
        }

        mutating func readPlaylist(_ node: ConfigJSON, number: Int) {
            guard case .string(let text) = node else {
                problems.append(.playlist(number: number, .notText))
                return
            }
            let playlist = SourcesSettings.Playlist(url: text).tidied
            if let reason = playlist.validationMessage {
                problems.append(.playlist(number: number, .invalid(reason)))
                return
            }
            settings.playlists.append(playlist)
        }

        /// The first non-blank text under `name`. `nameIsText` is false when a `name` is there but
        /// none of them is text.
        private static func readName(_ members: [Field]) -> (name: String?, nameIsText: Bool) {
            let names = members.filter { InvariantText.equalsIgnoringCase($0.name, "name") }.map(\.value)
            for case .string(let text) in names where !text.isBlank {
                return (text.trimmed, true)
            }
            let allText = names.allSatisfy { if case .string = $0 { true } else { false } }
            return (nil, allText)
        }

        private struct FieldError: Error {
            let issue: SourcesProblem.AccountIssue
        }

        /// The value under any of `aliases` (letter case ignored). Members that are not text, or
        /// blank, are passed over; the rest must agree once trimmed.
        private static func readOne(_ members: [Field], _ aliases: [String], _ field: SourcesProblem.Field) throws(FieldError) -> String {
            var found: String?
            for member in members where aliases.contains(where: { InvariantText.equalsIgnoringCase($0, member.name) }) {
                guard case .string(let text) = member.value, !text.isBlank else { continue }
                if let found, !found.trimmed.utf8.elementsEqual(text.trimmed.utf8) { throw FieldError(issue: .conflicting(field)) }
                if found == nil { found = text }
            }
            guard let found else { throw FieldError(issue: .missing(field)) }
            return found
        }
    }

    // MARK: - Writing

    /// The canonical file for `settings`, pretty-printed, UTF-8 without a byte order mark.
    /// Throws `SourcesSaveError` when an entry is invalid: the apps would refuse the whole file.
    public static func encode(_ settings: SourcesSettings) throws -> Data {
        for (index, account) in settings.accounts.enumerated() where !account.validation.isValid {
            throw SourcesSaveError.invalidAccount(number: index + 1)
        }
        for (index, playlist) in settings.playlists.enumerated() where playlist.validationMessage != nil {
            throw SourcesSaveError.invalidPlaylist(number: index + 1)
        }

        var sections: [String] = []
        if !settings.accounts.isEmpty {
            let items = settings.accounts.map { raw in
                let account = raw.tidied
                var fields: [(String, String)] = []
                if !account.name.isEmpty { fields.append(("name", account.name)) }
                fields += [("serverUrl", account.serverURL), ("username", account.username), ("password", account.password)]
                let lines = fields.map { "      \(jsonString($0.0)): \(jsonString($0.1))" }
                return "    {\n" + lines.joined(separator: ",\n") + "\n    }"
            }
            sections.append("  \"accounts\": [\n" + items.joined(separator: ",\n") + "\n  ]")
        }
        if !settings.playlists.isEmpty {
            let items = settings.playlists.map { "    " + jsonString($0.url.trimmed) }
            sections.append("  \"playlists\": [\n" + items.joined(separator: ",\n") + "\n  ]")
        }
        let text = sections.isEmpty ? "{}\n" : "{\n" + sections.joined(separator: ",\n") + "\n}\n"
        return Data(text.utf8)
    }

    /// Writes `settings` to `url` (see the type's notes): atomically, owner-only (0600), creating
    /// the folder owner-only (0700) when it is missing. Empty settings remove the file.
    public static func save(_ settings: SourcesSettings, to url: URL) throws {
        if settings.isEmpty {
            // `unlink`, not `removeItem`: it never deletes a folder that happens to have the name.
            guard unlink(url.path) == 0 || errno == ENOENT else { throw OwnerOnlyFile.posixError() }
            return
        }
        try OwnerOnlyFile.write(encode(settings), to: url)
    }

    /// Copies the file at `url` to `<name>.bak` beside it (owner-only, replacing an older backup)
    /// and returns the copy's address. Done before the first save over a file whose load lost
    /// something, so nothing a person wrote by hand disappears for good.
    @discardableResult
    public static func backUp(_ url: URL) throws -> URL {
        let backup = url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".bak")
        try OwnerOnlyFile.write(Data(contentsOf: url), to: backup)
        return backup
    }

    /// A JSON string literal: quotes, backslashes and control characters escaped, everything else
    /// as UTF-8.
    static func jsonString(_ text: String) -> String {
        var output = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": output += "\\\""
            case "\\": output += "\\\\"
            case "\n": output += "\\n"
            case "\r": output += "\\r"
            case "\t": output += "\\t"
            case "\u{08}": output += "\\b"
            case "\u{0C}": output += "\\f"
            case _ where scalar.value < 0x20: output += String(format: "\\u%04X", scalar.value)
            default: output.unicodeScalars.append(scalar)
            }
        }
        return output + "\""
    }
}

/// The property names `XtreamAccountProfiles` accepts for each account field, letter case ignored.
/// They mirror the private lists there (and `Services/XtreamAccountProfiles.cs`);
/// `SettingsAliasTests` fails when the lists drift apart.
enum SourcesAliases {
    static let server = ["serverUrl", "server", "url", "baseUrl", "host"]
    static let username = ["username", "user", "userName"]
    static let password = ["password", "pass"]

    static func isCredential(_ name: String) -> Bool {
        [server, username, password].contains { aliases in
            aliases.contains { InvariantText.equalsIgnoringCase($0, name) }
        }
    }

    /// A member an account may have: a credential alias, or its `name`.
    static func isAccountField(_ name: String) -> Bool {
        isCredential(name) || InvariantText.equalsIgnoringCase(name, "name")
    }
}

/// Atomic owner-only file writes.
enum OwnerOnlyFile {
    /// Writes `data` to a temporary file in the destination folder with permissions 0600, then
    /// renames it over `url`, so readers see the old file or the new one and never part of one.
    /// Creates the folder with 0700 when it is missing.
    static func write(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try createDirectoryIfMissing(directory)

        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw posixError() }
        var renamed = false
        defer { if !renamed { unlink(temporary.path) } }

        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        // `open` applies the umask; set the mode explicitly before the file gets its real name.
        guard fchmod(descriptor, 0o600) == 0 else { throw posixError() }
        try handle.write(contentsOf: data)
        try handle.synchronize()
        try handle.close()

        guard rename(temporary.path, url.path) == 0 else { throw posixError() }
        renamed = true
    }

    private static func createDirectoryIfMissing(_ directory: URL) throws {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue { return }
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // The umask may have narrowed the mode; it can't have widened it, but say it exactly.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    static func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
