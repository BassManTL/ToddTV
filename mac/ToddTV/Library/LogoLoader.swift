import AppKit
import ToddTVCore

/// Downloads channel logos for the tiles, shrinks them, and keeps the recent ones in memory.
///
/// A catalog can name 30,000 logos, so nothing is fetched until a tile on screen asks, and a tile that scrolls
/// away cancels its request (the download is cancelled with it). A logo that fails to load or decode is not
/// asked for again, so the tile keeps its initials. So is one over the limits of `LogoDownload`: more than
/// 2 MiB, or wider or taller than 4096 pixels.
@MainActor
final class LogoLoader {
    static let shared = LogoLoader()

    /// The biggest side of the stored picture in pixels: the 46 pt card tile at 2×.
    private nonisolated static let thumbnailSize = 96

    private final class Entry {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    private let cache = NSCache<NSURL, Entry>()
    private var failed = Set<URL>()
    private let session: URLSession

    private init() {
        cache.countLimit = 1_000
        let configuration = URLSessionConfiguration.default
        configuration.httpMaximumConnectionsPerHost = 4
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 20
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.urlCache = URLCache(memoryCapacity: 8 << 20, diskCapacity: 64 << 20)
        session = URLSession(configuration: configuration)
    }

    /// The logo's address, if `text` is an http or https one.
    static func url(from text: String?) -> URL? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
              let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host != nil
        else { return nil }
        return url
    }

    func cachedImage(for url: URL) -> CGImage? {
        cache.object(forKey: url as NSURL)?.image
    }

    /// The logo, or nil when it cannot be had (or the caller was cancelled).
    func image(for url: URL) async -> CGImage? {
        if let image = cachedImage(for: url) { return image }
        if failed.contains(url) { return nil }
        do {
            let image = try await Self.fetch(url, session: session)
            cache.setObject(Entry(image), forKey: url as NSURL)
            return image
        } catch {
            // A cancelled request is a tile that scrolled away, not a bad logo.
            if !(error is CancellationError), (error as? URLError)?.code != .cancelled { failed.insert(url) }
            return nil
        }
    }

    /// Downloads and shrinks a logo away from the main actor: the bytes are counted as they come, and the
    /// picture's size is checked before it is decoded.
    private nonisolated static func fetch(_ url: URL, session: URLSession) async throws -> CGImage {
        let data = try await LogoDownload.data(from: url, session: session)
        try Task.checkCancellation()
        return try LogoDownload.thumbnail(from: data, maxPixelSize: thumbnailSize)
    }
}
