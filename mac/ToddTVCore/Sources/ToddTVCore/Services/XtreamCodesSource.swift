import Foundation

/// A validated Xtream Codes server address and sign-in. Port of `XtreamCredentials`.
///
/// Never prints its values: the password is part of every playback address.
public struct XtreamCredentials: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    /// The server base, normalized: `scheme://host[:port]/[base path]/`, no query, no
    /// `player_api.php`.
    public let serverURL: URL
    public let username: String
    public let password: String
    /// `scheme://host[:port][/base path]` without the closing slash: what favorites use to
    /// recognize this server.
    let serverIdentity: String

    private init(serverURL: URL, username: String, password: String, serverIdentity: String) {
        self.serverURL = serverURL
        self.username = username
        self.password = password
        self.serverIdentity = serverIdentity
    }

    public var description: String { "Xtream credentials" }
    public var debugDescription: String { "XtreamCredentials" }

    /// Port of `TryCreate`. Nil unless all three values are present and the server is an http(s)
    /// address with a host, without user info, query or fragment. A `player_api.php` ending is
    /// dropped, so a pasted API address works as a server address.
    public static func make(serverURL: String?, username: String?, password: String?) -> XtreamCredentials? {
        guard let serverURL, !serverURL.isBlank, let username, !username.isBlank, let password, !password.isBlank
        else { return nil }
        let text = serverURL.trimmed
        guard let url = URL(string: text), url.scheme != nil, PlaylistParser.isUsableHTTP(url),
              !PlaylistParser.hasUserInfo(text), url.query == nil, url.fragment == nil,
              let scheme = url.scheme?.lowercased() else { return nil }

        var path = url.path(percentEncoded: true)
        while path.hasSuffix("/") { path.removeLast() }
        let apiSuffix = "/player_api.php"
        if path.lowercased().hasSuffix(apiSuffix) { path.removeLast(apiSuffix.count) }

        var server = "\(scheme)://\(PlaylistParser.dotNetHost(of: url))"
        if let port = url.port, port != PlaylistParser.defaultPort(forScheme: scheme) { server += ":\(port)" }
        guard let normalized = URL(string: server + (path.isEmpty ? "/" : path + "/")) else { return nil }
        return XtreamCredentials(
            serverURL: normalized, username: username.trimmed, password: password, serverIdentity: server + path)
    }
}

public enum XtreamLoadFailure: Sendable, Equatable {
    /// The server could not be reached, timed out, or answered with an HTTP error or a redirect.
    case connection
    /// The server answered, but the account is not signed in, expired or disabled.
    case credentialsRejected
    /// The server answered with something that is not an Xtream response.
    case serverInvalid
    /// A valid account with no live channels.
    case empty
}

/// Port of `XtreamLoadException`.
public struct XtreamLoadError: Error, Sendable, Equatable {
    public let reason: XtreamLoadFailure

    public init(_ reason: XtreamLoadFailure) {
        self.reason = reason
    }
}

/// Port of `XtreamCodesSource`: one Xtream account's live channels, from its `player_api.php`.
///
/// Mac difference: every channel plays `.m3u8`, because AVPlayer cannot play raw MPEG-TS. The
/// direct `.ts` address is kept in `alternateStreamURL`, as on Windows, but only when the
/// account lists both `m3u8` and `ts`.
public final class XtreamCodesSource: PlaylistSource {
    private let credentials: XtreamCredentials
    private let session: URLSession
    private let timeoutSeconds: Double
    private let maximumBytes: Int
    private let guideEndpoint: XtreamProgramGuideEndpoint

    public convenience init(credentials: XtreamCredentials, session: URLSession = URLSession(configuration: .ephemeral)) {
        self.init(credentials: credentials, session: session, timeoutSeconds: SourceHTTP.timeoutSeconds)
    }

    init(
        credentials: XtreamCredentials, session: URLSession, timeoutSeconds: Double,
        maximumBytes: Int = SourceHTTP.maximumBodyBytes
    ) {
        self.credentials = credentials
        self.session = session
        self.timeoutSeconds = timeoutSeconds
        self.maximumBytes = maximumBytes
        guideEndpoint = XtreamProgramGuideEndpoint(
            serverURL: credentials.serverURL, username: credentials.username, password: credentials.password)
    }

    public func load() async throws -> [Channel] {
        let account = try await signIn()
        let offersDirectTS = Self.offersDirectTS(account)

        let categories: [String: String]
        do {
            categories = try await loadCategories()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            // Some providers omit or restrict categories. A valid stream list is still useful.
            categories = [:]
        }

        let streams = try await fetchJSON(action: "get_live_streams")
        guard let items = streams.arrayValue else { throw XtreamLoadError(.serverInvalid) }

        var channels: [Channel] = []
        for stream in items {
            guard stream.objectValue != nil, let streamID = stream.scalar("stream_id") else { continue }
            let name = stream.scalar("name") ?? "Live channel \(streamID)"
            let group = stream.scalar("category_id").flatMap { categories[Self.categoryKey($0)] }
                ?? PlaylistParser.uncategorized
            channels.append(Channel(
                name: name,
                group: group,
                streamURL: playbackURL(streamID: streamID, format: "m3u8"),
                favoriteIdentity: "xtream|\(credentials.serverIdentity)|\(streamID)",
                alternateStreamURL: offersDirectTS ? playbackURL(streamID: streamID, format: "ts") : nil,
                guide: .xtream(endpoint: guideEndpoint, streamID: streamID, channelID: stream.scalar("epg_channel_id"))))
        }
        if channels.isEmpty { throw XtreamLoadError(.empty) }
        return channels
    }

    // MARK: - Requests

    /// The sign-in call `load()` starts with (`player_api.php` without an action), checked by
    /// `validateAccount`. Returns the account document. Throws `XtreamLoadError` (`.connection`,
    /// `.serverInvalid`, `.credentialsRejected`) or `CancellationError`.
    func signIn() async throws -> JSONValue {
        let account = try await fetchJSON(action: nil)
        try Self.validateAccount(account)
        return account
    }

    /// Category IDs compare ignoring letter case (`StringComparer.OrdinalIgnoreCase`).
    private static func categoryKey(_ id: String) -> String { InvariantText.uppercased(id) }

    private func loadCategories() async throws -> [String: String] {
        let document = try await requestJSON(action: "get_live_categories")
        guard let items = document.arrayValue else { throw InvalidDataError() }
        var categories: [String: String] = [:]
        for category in items {
            if let id = category.scalar("category_id"), let name = category.scalar("category_name") {
                categories[Self.categoryKey(id)] = name
            }
        }
        return categories
    }

    private struct InvalidJSON: Error {}

    /// One API call. Errors are the raw ones: `XtreamLoadError` for a rejected sign-in,
    /// `SourceHTTP.StatusError`, the session's errors, `InvalidJSON`, `CancellationError`.
    private func requestJSON(action: String?) async throws -> JSONValue {
        // `AllowAutoRedirect = false`: a server that redirects an API call is not followed. A new handler per
        // call on Windows: no cookie from another call (or another account on the same server) is sent.
        let (data, response) = try await SourceHTTP.get(
            apiURL(action: action), session: session, followRedirects: false, handlesCookies: false,
            timeoutSeconds: timeoutSeconds, maximumBytes: maximumBytes)
        if action != "get_live_categories", response.statusCode == 401 || response.statusCode == 403 {
            throw XtreamLoadError(.credentialsRejected)
        }
        try SourceHTTP.ensureSuccess(response)
        do {
            return try JSONValue.parse(SourceHTTP.text(from: data, response: response))
        } catch {
            throw InvalidJSON()
        }
    }

    /// An API call whose failures become `XtreamLoadError`: unreachable or HTTP error is
    /// `.connection`, unreadable JSON is `.serverInvalid`. Caller cancellation is rethrown.
    private func fetchJSON(action: String?) async throws -> JSONValue {
        do {
            return try await requestJSON(action: action)
        } catch let error as XtreamLoadError {
            throw error
        } catch let error as CancellationError {
            throw error
        } catch is InvalidJSON {
            throw XtreamLoadError(.serverInvalid)
        } catch {
            throw XtreamLoadError(.connection)
        }
    }

    private func apiURL(action: String?) -> URL {
        var query = "username=\(Self.escape(credentials.username))&password=\(Self.escape(credentials.password))"
        if let action, !action.isEmpty { query += "&action=\(Self.escape(action))" }
        return URL(string: credentials.serverURL.absoluteString + "player_api.php?" + query)!
    }

    private func playbackURL(streamID: String, format: String) -> URL {
        let path = "live/\(Self.escape(credentials.username))/\(Self.escape(credentials.password))/\(Self.escape(streamID)).\(format)"
        return URL(string: credentials.serverURL.absoluteString + path)!
    }

    /// `Uri.EscapeDataString`.
    private static func escape(_ value: String) -> String {
        XtreamProgramGuideEndpoint.escape(value)
    }

    // MARK: - Account checks

    /// Port of `ValidateAccount`: `user_info.auth` must exist, and be a "yes", and the status
    /// must not name a known inactive state.
    static func validateAccount(_ root: JSONValue) throws {
        guard root.objectValue != nil, let userInfo = root["user_info"], userInfo.objectValue != nil,
              let auth = userInfo["auth"] else { throw XtreamLoadError(.serverInvalid) }
        if !isAuthenticated(auth) || (userInfo["status"].map(isKnownInactive) ?? false) {
            throw XtreamLoadError(.credentialsRejected)
        }
    }

    /// Port of `IsAuthenticated`: servers send `auth` as a number, a boolean or a word.
    static func isAuthenticated(_ value: JSONValue) -> Bool {
        switch value {
        case .bool(let flag):
            return flag
        case .number(let raw):
            if let integer = Int64(raw) { return integer != 0 }
            if let number = Double(raw) { return number != 0 }
            return false
        case .string(let text):
            return ["1", "true", "yes", "active", "enabled"].contains(text.trimmed.lowercased())
        default:
            return false
        }
    }

    /// Port of `IsKnownInactive`.
    static func isKnownInactive(_ value: JSONValue) -> Bool {
        guard let status = value.scalarString else { return false }
        return ["banned", "disabled", "expired", "inactive", "suspended", "not active", "trial expired"]
            .contains(status.trimmed.lowercased())
    }

    /// Port of `SelectOutput`, reduced to the one fact the Mac needs: whether the account lists
    /// both HLS and direct TS (see the type's note on playback).
    static func offersDirectTS(_ account: JSONValue) -> Bool {
        guard let formats = account["user_info"]?["allowed_output_formats"]?.arrayValue else { return false }
        let values = formats.compactMap { $0.stringValue?.trimmed.lowercased() }.filter { !$0.isEmpty }
        return values.contains("m3u8") && values.contains("ts")
    }
}
