import Foundation

/// What the provider's sign-in answer says about the account, when it says it.
public struct XtreamAccountInfo: Sendable, Equatable {
    /// `user_info.status`, e.g. `Active`.
    public var status: String?
    /// `user_info.exp_date`, a Unix time. Nil when missing, empty or 0 (no expiry).
    public var expiryDate: Date?
    /// `user_info.max_connections`. Nil when missing, not a whole number, or 0.
    public var maxConnections: Int?

    public init(status: String? = nil, expiryDate: Date? = nil, maxConnections: Int? = nil) {
        self.status = status
        self.expiryDate = expiryDate
        self.maxConnections = maxConnections
    }

    /// Reads the sign-in document (`player_api.php` without an action). Servers send these as
    /// text or numbers interchangeably.
    init(account: JSONValue) {
        let userInfo = account["user_info"]
        status = userInfo?.scalar("status")?.trimmed
        expiryDate = userInfo?.scalar("exp_date").flatMap { Double($0.trimmed) }.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
        maxConnections = userInfo?.scalar("max_connections").flatMap { Int($0.trimmed) }.flatMap { $0 > 0 ? $0 : nil }
    }

    /// One line per value present: `Status: Active`, `Expires: March 4, 2027`, `Connections: up to 2`.
    public func details(locale: Locale = .current, timeZone: TimeZone = .current) -> [String] {
        var lines: [String] = []
        if let status, !status.isEmpty { lines.append("Status: \(status)") }
        if let expiryDate {
            let style = Date.FormatStyle(date: .long, time: .omitted, locale: locale, calendar: locale.calendar, timeZone: timeZone)
            lines.append("Expires: \(expiryDate.formatted(style))")
        }
        if let maxConnections {
            lines.append(maxConnections == 1 ? "Connections: 1 at a time" : "Connections: up to \(maxConnections) at a time")
        }
        return lines
    }
}

/// The outcome of "Check Sign-In".
public enum XtreamSignInResult: Sendable, Equatable {
    /// The provider accepted the account.
    case signedIn(XtreamAccountInfo)
    /// The account could not sign in. The reason is never `.empty`: no channels are fetched.
    case failed(XtreamLoadFailure)
    /// The form is incomplete or invalid, so nothing was sent. The text is the first form message.
    case invalid(String)

    public var succeeded: Bool {
        if case .signedIn = self { true } else { false }
    }

    /// The headline: `Signed in.`, or the app's own failure text for the reason (the status line
    /// the library would show for the same failure).
    public var message: String {
        switch self {
        case .signedIn: "Signed in."
        case .failed(let reason): StartupCatalog.failureText(for: reason)
        case .invalid(let text): text
        }
    }

    /// What to try next after a failure; nil after a sign-in.
    public var advice: String? {
        switch self {
        case .signedIn, .invalid: nil
        case .failed(.credentialsRejected):
            "Check the username and password. If they're right, ask your provider whether the account is active."
        case .failed(.serverInvalid):
            "Check the server address: it should be the one your provider gives for Xtream Codes apps."
        case .failed(.connection), .failed(.empty):
            "Check the server address, including any port number, and your internet connection."
        }
    }
}

/// Tries one account's sign-in the way the app's catalog load starts: the same request and the
/// same account checks (`XtreamCodesSource.signIn`, the port of `ValidateAccount`), with a shorter
/// deadline and without fetching categories or channels.
public struct XtreamSignInCheck: Sendable {
    /// Seconds before a server that doesn't answer counts as unreachable.
    public static let defaultTimeoutSeconds: Double = 10

    private let session: URLSession
    private let timeoutSeconds: Double

    public init(session: URLSession = URLSession(configuration: .ephemeral), timeoutSeconds: Double = defaultTimeoutSeconds) {
        self.session = session
        self.timeoutSeconds = timeoutSeconds
    }

    /// Signs in with `account`. Throws only `CancellationError`, when the calling task is cancelled.
    public func check(_ account: SourcesSettings.Account) async throws -> XtreamSignInResult {
        guard let credentials = account.credentials else {
            return .invalid(account.validation.messages.first ?? SourcesValidationText.serverInvalid)
        }
        let source = XtreamCodesSource(credentials: credentials, session: session, timeoutSeconds: timeoutSeconds)
        do {
            return .signedIn(XtreamAccountInfo(account: try await source.signIn()))
        } catch let error as XtreamLoadError {
            if Task.isCancelled { throw CancellationError() }
            return .failed(error.reason)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            return .failed(.connection)
        }
    }
}
