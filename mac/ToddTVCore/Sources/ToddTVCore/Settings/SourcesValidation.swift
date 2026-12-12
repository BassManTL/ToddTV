import Foundation

/// The Settings form's messages for an account, one per field. Nil means the field is fine.
///
/// An account is valid exactly when the apps would accept it from `xtream.json`: the server is
/// what `XtreamCredentials.make` accepts, and the username and password are not blank. The name
/// is optional and has no rule; a blank name gets the default label.
public struct AccountValidation: Sendable, Equatable {
    public var server: String?
    public var username: String?
    public var password: String?

    public init(server: String? = nil, username: String? = nil, password: String? = nil) {
        self.server = server
        self.username = username
        self.password = password
    }

    public var isValid: Bool { server == nil && username == nil && password == nil }

    /// The messages in form order, for a summary.
    public var messages: [String] { [server, username, password].compactMap { $0 } }
}

public enum SourcesValidationText {
    public static let serverMissing = "Enter the provider's server address."
    public static let serverScheme = "The server address must start with http:// or https://."
    public static let serverHost = "The server address needs a host name, like provider.example.com."
    public static let serverUserInfo = "Leave the username and password out of the server address."
    public static let serverQuery = "Leave out the ? or # part of the server address."
    public static let serverInvalid = "This isn't a valid server address."
    public static let usernameMissing = "Enter your username."
    public static let passwordMissing = "Enter your password."

    /// The note under the server field when the address was typed without `http://` or `https://`.
    public static func serverWillUse(_ address: String) -> String { "Will use \(address)" }

    public static let playlistMissing = "Enter the playlist's address."
    public static let playlistScheme = "The playlist address must start with http:// or https://."
    public static let playlistHost = "The playlist address needs a host name."
    public static let playlistUserInfo = "Leave the username and password out of the address before the host name."
    public static let playlistInvalid = "This isn't a valid playlist address."
}

extension SourcesSettings.Account {
    /// The form's messages for this account.
    public var validation: AccountValidation {
        AccountValidation(
            server: Self.serverMessage(serverURL),
            username: username.isBlank ? SourcesValidationText.usernameMissing : nil,
            password: password.isBlank ? SourcesValidationText.passwordMissing : nil)
    }

    /// Why `text` is not a server address the apps accept, or nil when it is. The final word is
    /// `XtreamCredentials.make`, so the form accepts exactly what the config reader accepts; the
    /// checks before it only pick the most helpful message.
    static func serverMessage(_ text: String) -> String? {
        let trimmed = text.trimmed
        if trimmed.isEmpty { return SourcesValidationText.serverMissing }
        if XtreamCredentials.make(serverURL: trimmed, username: "u", password: "p") != nil { return nil }
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              trimmed.range(of: "://") != nil
        else { return SourcesValidationText.serverScheme }
        guard scheme == "http" || scheme == "https" else { return SourcesValidationText.serverScheme }
        if PlaylistParser.hasUserInfo(trimmed) { return SourcesValidationText.serverUserInfo }
        if url.host.isNilOrBlank { return SourcesValidationText.serverHost }
        if url.query != nil || url.fragment != nil { return SourcesValidationText.serverQuery }
        return SourcesValidationText.serverInvalid
    }
}

// MARK: - A server typed without a scheme

extension SourcesSettings.Account {
    /// Providers often hand out a server as `host:port` (`provider.example.com:8080`). The apps' readers need
    /// the scheme, so the Settings form accepts the short form, puts the scheme in front when it saves, and
    /// says so under the field. `validation`, `credentials` and the file readers stay strict; the form
    /// uses `formValidation` and saves `assumingScheme`, so the file always holds a full address.
    ///
    /// The scheme is `http`, except for port 443, which only ever means TLS (`https`). Text that already has a
    /// scheme (anything with `:/` in it) is never changed, so `ftp://…` and `file:///…` stay refused, and
    /// user info (`user:password@host`), spaces, a query or a fragment still fail the reader's own checks.
    public var assumingScheme: SourcesSettings.Account {
        guard let assumed = Self.assumedServerAddress(serverURL) else { return self }
        var account = self
        account.serverURL = assumed
        return account
    }

    /// "Will use http://provider.example.com:8080": what the form shows under the server field while the
    /// address is typed without a scheme and would be accepted with one. Nil otherwise.
    public var assumedServerNote: String? {
        Self.assumedServerAddress(serverURL).map(SourcesValidationText.serverWillUse)
    }

    /// The messages the Settings form shows: `validation` for the account as `assumingScheme` saves it. For a
    /// server typed without a scheme that still fails, the message is about the address as it would be
    /// used, not "must start with http://", which would contradict the form accepting the short form.
    public var formValidation: AccountValidation {
        var validation = assumingScheme.validation
        validation.server = Self.formServerMessage(serverURL)
        return validation
    }

    /// The address `assumingScheme` saves for `text`, or nil when `text` has a scheme already, is blank, or
    /// would not be a valid address with one.
    static func assumedServerAddress(_ text: String) -> String? {
        let trimmed = text.trimmed
        guard !trimmed.isEmpty, !hasScheme(trimmed), !containsWhitespace(trimmed) else { return nil }
        let candidate = assumedScheme(for: trimmed) + "://" + trimmed
        return XtreamCredentials.make(serverURL: candidate, username: "u", password: "p") == nil ? nil : candidate
    }

    static func formServerMessage(_ text: String) -> String? {
        let trimmed = text.trimmed
        if trimmed.isEmpty { return SourcesValidationText.serverMissing }
        if hasScheme(trimmed) { return serverMessage(trimmed) }
        if containsWhitespace(trimmed) { return SourcesValidationText.serverInvalid }
        // With `http://` in front, "must start with http://" is never the problem; an address that does not
        // even parse (a bad port, `javascript:alert(1)`) is just not a server address.
        let message = serverMessage(assumedScheme(for: trimmed) + "://" + trimmed)
        return message == SourcesValidationText.serverScheme ? SourcesValidationText.serverInvalid : message
    }

    /// `http:/x` and `host:/path` count as having a scheme, so a slip in `://` is refused, not "fixed".
    private static func hasScheme(_ text: String) -> Bool {
        text.contains(":/")
    }

    private static func containsWhitespace(_ text: String) -> Bool {
        text.contains { $0.isWhitespace || $0.isNewline }
    }

    /// `https` when the text ends its host in `:443` (before any path), else `http`.
    private static func assumedScheme(for text: String) -> String {
        let authority = text.prefix { $0 != "/" }
        return authority.hasSuffix(":443") ? "https" : "http"
    }
}

extension SourcesSettings.Playlist {
    /// Why this is not a playlist address the apps accept, or nil when it is. The Windows reader
    /// (`TryParsePlaylists`) takes absolute http(s) addresses with a host and no user info, and
    /// nothing else: no local files.
    public var validationMessage: String? {
        let trimmed = url.trimmed
        if trimmed.isEmpty { return SourcesValidationText.playlistMissing }
        if PlaylistParser.absoluteHTTPURL(trimmed) != nil {
            return PlaylistParser.hasUserInfo(trimmed) ? SourcesValidationText.playlistUserInfo : nil
        }
        guard let parsed = URL(string: trimmed), let scheme = parsed.scheme?.lowercased(),
              trimmed.range(of: "://") != nil, scheme == "http" || scheme == "https"
        else { return SourcesValidationText.playlistScheme }
        if parsed.host.isNilOrBlank { return SourcesValidationText.playlistHost }
        return SourcesValidationText.playlistInvalid
    }
}
