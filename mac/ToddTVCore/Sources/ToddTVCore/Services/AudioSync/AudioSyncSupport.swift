import Foundation

/// Limits shared by the probe and the proxy. The segment values come straight from the Windows app
/// (`MainWindow.xaml.cs`: a 10 s timeout per segment, `MaximumAdaptiveSegmentBytes = 32 MiB`).
struct AudioSyncLimits: Sendable {
    /// Total deadline for downloading one segment, like `request.CancelAfter(TimeSpan.FromSeconds(10))`.
    var segmentTimeoutSeconds: Double = 10
    /// `MaximumAdaptiveSegmentBytes`.
    var maximumSegmentBytes: Int = 32 * 1024 * 1024
    /// Total deadline for fetching one playlist.
    var playlistTimeoutSeconds: Double = 10
    /// Playlists are text; this only stops a hostile server from filling memory.
    var maximumPlaylistBytes: Int = 16 * 1024 * 1024
    /// Most lines a playlist may have. A day of two-second segments, with a tag or two each, is about
    /// 130,000 lines; without this a playlist of empty lines would cost far more memory than its bytes.
    var maximumPlaylistLines: Int = 250_000
    /// Most bytes a rewritten playlist may take. Rewriting makes references longer (a relative name
    /// becomes an absolute or loopback URL), so tiny lines could otherwise grow a playlist many times over.
    var maximumRewrittenPlaylistBytes: Int = 32 * 1024 * 1024
    /// How long a client of the proxy gets to send its request head.
    var requestHeadTimeoutSeconds: Double = 10
    /// How long a client of the proxy gets to take a whole response (a reader that stalls frees its slot).
    var responseWriteTimeoutSeconds: Double = 30
    /// How many playlists and segments one attempt remembers (`AudioSyncResourceTable`). A live window is
    /// a few dozen segments; 8192 two-second segments is four and a half hours of an event or a film.
    var resourceCapacity = AudioSyncResourceTable.Capacity(playlists: 512, segments: 8192)

    static let standard = AudioSyncLimits()
}

/// Why a download for the A/V sync probe or proxy failed. The messages for segments are the .NET exception
/// messages of `DownloadAdaptiveSegmentAsync`.
enum AudioSyncDownloadError: Error, Equatable, LocalizedError, Sendable {
    /// Not a 2xx answer, or not an HTTP(S) answer at all.
    case requestFailed(resource: AudioSyncResource)
    /// The body (or the announced `Content-Length`) is over the cap.
    case tooLarge(resource: AudioSyncResource)
    /// The playlist body is not an HLS playlist (no `#EXTM3U`).
    case notAPlaylist

    var errorDescription: String? {
        switch self {
        case .requestFailed(.segment): "Media segment request failed."
        case .requestFailed(.playlist): "Playlist request failed."
        case .tooLarge(.segment): "Media segment exceeds the pilot size limit."
        case .tooLarge(.playlist): "Playlist exceeds the size limit."
        case .notAPlaylist: "The response is not an HLS playlist."
        }
    }
}

enum AudioSyncResource: Equatable, Sendable {
    case segment
    case playlist
}

enum AudioSyncDefaults {
    /// Windows: `"ToddTV/1.0 (Windows Playback)"`. The channel's own user agent still wins.
    static let userAgent = "ToddTV/1.0 (Mac Playback)"
}

extension URL {
    /// Windows: `args.ResourceUri.AbsolutePath.EndsWith(".ts", OrdinalIgnoreCase)`.
    var pathEndsInTransportStream: Bool {
        let path = URLComponents(url: self, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? self.path
        return path.lowercased().hasSuffix(".ts")
    }

    var isHTTPOrHTTPS: Bool {
        guard let scheme = scheme?.lowercased() else { return false }
        return (scheme == "http" || scheme == "https") && host?.isEmpty == false
    }
}

extension Data {
    /// RFC 4648 base64url without padding.
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// A result that arrives once, possibly before anyone is waiting for it. The first `complete` wins.
final class OneShot<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var outcome: Result<Value, Error>?
    private var waiter: CheckedContinuation<Value, Error>?

    var isComplete: Bool {
        lock.withLock { outcome != nil }
    }

    func complete(_ result: Result<Value, Error>) {
        lock.lock()
        guard outcome == nil else {
            lock.unlock()
            return
        }
        outcome = result
        let waiting = waiter
        waiter = nil
        lock.unlock()
        waiting?.resume(with: result)
    }

    /// Waits for the result. `onWaiting` runs once the wait is registered (so nothing can be missed).
    func wait(onWaiting: () -> Void = {}) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if let outcome {
                lock.unlock()
                continuation.resume(with: outcome)
            } else {
                waiter = continuation
                lock.unlock()
            }
            onWaiting()
        }
    }
}
