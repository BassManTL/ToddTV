import Foundation
import os

/// Port of `Services/PlaylistSources.cs`: the local file source, the HTTP source, and the source
/// that loads a whole configuration. `PlaylistSource` itself lives in `PlaylistSource.swift`.

// MARK: - File source

/// Port of `FilePlaylistSource`: a playlist file on disk (the bundled demo catalog).
public struct FilePlaylistSource: PlaylistSource {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load() async throws -> [Channel] {
        try Task.checkCancellation()
        let content = SourceText.decode(try Data(contentsOf: fileURL))
        try Task.checkCancellation()
        if PlaylistParser.isHLSManifest(content) {
            throw InvalidDataError("Local HLS media playlists are not channel catalogs.")
        }
        // The file's own address is the base. Relative entries resolve to `file:` addresses and are
        // dropped, as on Windows: a catalog on disk lists full http(s) stream addresses.
        return try PlaylistParser.parse(content, baseURL: fileURL.standardizedFileURL)
    }
}

// MARK: - HTTP source

/// Port of `HttpPlaylistSource`: one M3U catalog (or one HLS stream) behind an http(s) address.
public struct HTTPPlaylistSource: PlaylistSource {
    public static let iptvOrgEnglishURL = URL(string: "https://iptv-org.github.io/iptv/languages/eng.m3u")!

    public let url: URL
    private let session: URLSession
    private let timeoutSeconds: Double
    private let maximumBytes: Int

    public init(url: URL, session: URLSession = URLSession(configuration: .ephemeral)) {
        self.init(url: url, session: session, timeoutSeconds: SourceHTTP.timeoutSeconds)
    }

    init(url: URL, session: URLSession, timeoutSeconds: Double, maximumBytes: Int = SourceHTTP.maximumBodyBytes) {
        self.url = url
        self.session = session
        self.timeoutSeconds = timeoutSeconds
        self.maximumBytes = maximumBytes
    }

    public func load() async throws -> [Channel] {
        let (data, response) = try await SourceHTTP.get(
            url, session: session, followRedirects: true, timeoutSeconds: timeoutSeconds, maximumBytes: maximumBytes)
        try SourceHTTP.ensureSuccess(response)
        let content = SourceHTTP.text(from: data, response: response)
        // The address after redirects, like `response.RequestMessage.RequestUri`.
        let effectiveURL = response.url ?? url

        if PlaylistParser.isHLSManifest(content) {
            return [Channel(
                name: PlaylistParser.dotNetHost(of: effectiveURL), group: "Direct stream", streamURL: effectiveURL)]
        }

        let channels = try PlaylistParser.parse(content, baseURL: effectiveURL)
        guard let prefix = Self.playlistName(of: url) ?? Self.playlistName(of: effectiveURL) else { return channels }
        return channels.map { channel in
            var prefixed = channel
            // The identity is taken before the group changes, so favorites survive the prefix.
            prefixed.favoriteIdentity = FavoritesStore.identity(for: channel)
            prefixed.group = Self.prefixGroups(channel.group, with: prefix)
            return prefixed
        }
    }

    /// Port of `GetPlaylistName`: the file name of an `.m3u` / `.m3u8` address without its
    /// extension, `;` replaced by a space. Nil for any other address.
    static func playlistName(of address: URL) -> String? {
        let path = address.path(percentEncoded: true)
        let start = path.lastIndex(of: "/").map { path.index(after: $0) } ?? path.startIndex
        let escapedName = String(path[start...])
        let fileName = escapedName.removingPercentEncoding ?? escapedName
        let fileExtension = Self.fileExtension(of: fileName)
        guard fileExtension.lowercased() == ".m3u" || fileExtension.lowercased() == ".m3u8" else { return nil }
        let name = String(fileName.dropLast(fileExtension.count))
            .replacingOccurrences(of: ";", with: " ").trimmed
        return name.isEmpty ? nil : name
    }

    /// `Path.GetExtension` (Windows): from the last `.` to the end, unless that is the final
    /// character or a path separator comes first.
    static func fileExtension(of fileName: String) -> String {
        for index in fileName.indices.reversed() {
            let character = fileName[index]
            if character == "." {
                let next = fileName.index(after: index)
                return next == fileName.endIndex ? "" : String(fileName[index...])
            }
            if character == "/" || character == "\\" || character == ":" { break }
        }
        return ""
    }

    /// Port of `PrefixGroups`: every `;`-separated group gets `name -- ` in front.
    static func prefixGroups(_ group: String, with name: String) -> String {
        let groups = group.splitAndTrim(";")
        return groups.isEmpty
            ? "\(name) -- \(PlaylistParser.uncategorized)"
            : groups.map { "\(name) -- \($0)" }.joined(separator: ";")
    }
}

// MARK: - Configuration source

/// Thrown when no source in a configuration produced channels. `sourceCount` is 0 for an empty
/// configuration. Port of `ConfiguredPlaylistsLoadException`.
public struct ConfiguredPlaylistsLoadError: Error, Sendable, Equatable {
    public let sourceCount: Int

    public init(sourceCount: Int) {
        self.sourceCount = sourceCount
    }
}

/// Port of `ConfiguredPlaylistsSource`: loads every source in a configuration independently,
/// so a failed provider or catalog does not hide the ones that loaded. At most four loads run
/// at once. Accounts come first, then the playlist addresses, each in file order.
public final class ConfiguredPlaylistsSource: PlaylistSource {
    private let sources: [any PlaylistSource]
    private let successfulCount = OSAllocatedUnfairLock(initialState: 0)

    public init(configuration: PlaylistConfiguration, session: URLSession = URLSession(configuration: .ephemeral)) {
        let accounts: [any PlaylistSource] = configuration.accounts.map {
            XtreamAccountSource(profile: $0, session: session)
        }
        let playlists: [any PlaylistSource] = configuration.playlistURLs.map {
            HTTPPlaylistSource(url: $0, session: session)
        }
        sources = accounts + playlists
    }

    public var sourceCount: Int { sources.count }

    /// How many sources produced at least one channel in the last `load()`.
    public var successfulSourceCount: Int { successfulCount.withLock { $0 } }

    public func load() async throws -> [Channel] {
        let sources = sources
        if sources.isEmpty { throw ConfiguredPlaylistsLoadError(sourceCount: 0) }

        let results = try await LimitedConcurrency.run(count: sources.count, limit: 4) { index in
            try await Self.loadOne(sources[index])
        }
        try Task.checkCancellation()

        let successful = results.compactMap { $0 }
        successfulCount.withLock { $0 = successful.count }
        if successful.isEmpty { throw ConfiguredPlaylistsLoadError(sourceCount: sources.count) }
        return successful.flatMap { $0 }
    }

    /// A source that fails, or loads no channels, counts as not loaded. Only the caller's own
    /// cancellation escapes.
    private static func loadOne(_ source: any PlaylistSource) async throws -> [Channel]? {
        do {
            let channels = try await source.load()
            return channels.isEmpty ? nil : channels
        } catch {
            if Task.isCancelled { throw CancellationError() }
            return nil
        }
    }
}

// MARK: - Shared helpers (internal)

/// Runs `count` jobs with at most `limit` in flight, like the C# `SemaphoreSlim`, and returns
/// the results in job order whatever order they finish in.
enum LimitedConcurrency {
    static func run<T: Sendable>(
        count: Int, limit: Int, _ work: @escaping @Sendable (Int) async throws -> T
    ) async throws -> [T] {
        try await withThrowingTaskGroup(of: (Int, T).self) { group in
            var results = [T?](repeating: nil, count: count)
            var next = 0
            func startNext(_ group: inout ThrowingTaskGroup<(Int, T), any Error>) {
                let index = next
                next += 1
                group.addTask { (index, try await work(index)) }
            }
            while next < min(limit, count) { startNext(&group) }
            while let (index, value) = try await group.next() {
                results[index] = value
                if next < count { startNext(&group) }
            }
            return results.map { $0! }
        }
    }
}

/// Fetching shared by the HTTP sources. Both Windows sources use an `HttpClient` with a 25 second
/// total timeout, and the Xtream one also turns redirects off.
enum SourceHTTP {
    static let timeoutSeconds: Double = 25

    /// The most body bytes one catalog or Xtream API response may have: about two million M3U channels.
    /// Windows has no cap of its own (.NET stops buffering at 2 GiB); without one, a hostile or broken
    /// server could fill memory at launch before the configured-source and demo fallbacks run.
    static let maximumBodyBytes = 256 * 1024 * 1024

    /// `HttpRequestException` from `EnsureSuccessStatusCode`.
    struct StatusError: Error, Equatable {
        let statusCode: Int
    }

    /// A 2xx body over the byte budget, announced by `Content-Length` or counted as it arrived. Like a
    /// network failure, it fails the source (and so starts the same fallbacks).
    struct TooLargeError: Error, Equatable {}

    /// GET with a total deadline. A caller cancellation surfaces as `CancellationError`; a missed
    /// deadline as `TimeoutError`; a 2xx body over `maximumBytes` as `TooLargeError`; anything else the
    /// session raises (usually `URLError`) as is.
    ///
    /// The body streams in and the transfer stops as soon as it passes `maximumBytes`. The body of a
    /// non-2xx answer is not read at all: callers only look at its status.
    ///
    /// `handlesCookies: false` neither sends the session's cookies nor stores any the answer sets. Windows
    /// makes a new handler for every Xtream API call, so no cookie outlives the call there; on the Mac the
    /// session is shared, and two accounts on one server would otherwise share a session cookie.
    static func get(
        _ url: URL, session: URLSession, followRedirects: Bool, handlesCookies: Bool = true, timeoutSeconds: Double,
        maximumBytes: Int = maximumBodyBytes
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = handlesCookies
        let finalRequest = request
        do {
            return try await withTimeout(seconds: timeoutSeconds) {
                try await BodyCollector.fetch(
                    finalRequest, session: session, followRedirects: followRedirects, maximumBytes: maximumBytes)
            }
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
    }

    /// Receives one response for `get`: refuses redirects when asked to (`AllowAutoRedirect = false`),
    /// and collects a 2xx body up to the budget.
    private final class BodyCollector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let followRedirects: Bool
        private let maximumBytes: Int
        private let lock = NSLock()
        private var body = Data()
        private var response: HTTPURLResponse?
        private let outcome = OneShot<(Data, HTTPURLResponse)>()

        private init(followRedirects: Bool, maximumBytes: Int) {
            self.followRedirects = followRedirects
            self.maximumBytes = maximumBytes
        }

        static func fetch(
            _ request: URLRequest, session: URLSession, followRedirects: Bool, maximumBytes: Int
        ) async throws -> (Data, HTTPURLResponse) {
            let collector = BodyCollector(followRedirects: followRedirects, maximumBytes: maximumBytes)
            let task = session.dataTask(with: request)
            // A per-task delegate: it sees this task only, and leaves the session's own delegate alone.
            task.delegate = collector
            return try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await collector.outcome.wait { task.resume() }
            } onCancel: {
                task.cancel()
            }
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            // `nil` delivers the 3xx itself as the response.
            completionHandler(followRedirects ? request : nil)
        }

        func urlSession(
            _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
            completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
        ) {
            guard let http = response as? HTTPURLResponse else {
                outcome.complete(.failure(URLError(.badServerResponse)))
                completionHandler(.cancel)
                return
            }
            guard (200...299).contains(http.statusCode) else {
                outcome.complete(.success((Data(), http)))
                completionHandler(.cancel)
                return
            }
            if http.expectedContentLength > Int64(maximumBytes) {
                outcome.complete(.failure(TooLargeError()))
                completionHandler(.cancel)
                return
            }
            lock.withLock { self.response = http }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard !outcome.isComplete else { return }
            let overflow = lock.withLock { () -> Bool in
                guard data.count <= maximumBytes - body.count else { return true }
                body.append(data)
                return false
            }
            if overflow {
                outcome.complete(.failure(TooLargeError()))
                dataTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let (body, response) = lock.withLock { (self.body, self.response) }
            if let error {
                outcome.complete(.failure(error))
            } else if let response {
                outcome.complete(.success((body, response)))
            } else {
                outcome.complete(.failure(URLError(.badServerResponse)))
            }
        }
    }

    /// `EnsureSuccessStatusCode`: only 2xx passes. With redirects off, a 3xx fails here too.
    static func ensureSuccess(_ response: HTTPURLResponse) throws {
        guard (200...299).contains(response.statusCode) else { throw StatusError(statusCode: response.statusCode) }
    }

    /// `ReadAsStringAsync`: the charset in `Content-Type`, else a byte order mark, else UTF-8.
    static func text(from data: Data, response: HTTPURLResponse) -> String {
        SourceText.decode(data, declared: declaredEncoding(of: response))
    }

    private static func declaredEncoding(of response: HTTPURLResponse) -> String.Encoding? {
        guard let contentType = response.value(forHTTPHeaderField: "Content-Type") else { return nil }
        for parameter in contentType.split(separator: ";").dropFirst() {
            let pieces = parameter.split(separator: "=", maxSplits: 1)
            guard pieces.count == 2, String(pieces[0]).trimmed.lowercased() == "charset" else { continue }
            let name = String(pieces[1]).trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            let encoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            guard encoding != kCFStringEncodingInvalidId else { return nil }
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))
        }
        return nil
    }
}

/// `File.ReadAllText` and `HttpContent.ReadAsStringAsync` decoding: a byte order mark picks
/// UTF-8/16/32 and is dropped, otherwise UTF-8, and bad bytes become U+FFFD instead of failing.
enum SourceText {
    static func decode(_ data: Data, declared: String.Encoding? = nil) -> String {
        let (encoding, bomLength) = encodingAndBOM(of: data, declared: declared)
        let payload = data.dropFirst(bomLength)
        if encoding != .utf8, let text = String(data: Data(payload), encoding: encoding) {
            return text
        }
        return String(decoding: payload, as: UTF8.self)
    }

    private static let byteOrderMarks: [(encoding: String.Encoding, bytes: [UInt8])] = [
        (.utf32LittleEndian, [0xFF, 0xFE, 0x00, 0x00]),
        (.utf32BigEndian, [0x00, 0x00, 0xFE, 0xFF]),
        (.utf8, [0xEF, 0xBB, 0xBF]),
        (.utf16LittleEndian, [0xFF, 0xFE]),
        (.utf16BigEndian, [0xFE, 0xFF]),
    ]

    private static func encodingAndBOM(of data: Data, declared: String.Encoding?) -> (String.Encoding, Int) {
        let marks = byteOrderMarks.filter { data.starts(with: $0.bytes) }
        if let declared {
            // A declared charset wins; only its own byte order mark is dropped.
            return (declared, marks.first { $0.encoding == declared }?.bytes.count ?? 0)
        }
        if let mark = marks.first { return (mark.encoding, mark.bytes.count) }
        return (.utf8, 0)
    }
}
