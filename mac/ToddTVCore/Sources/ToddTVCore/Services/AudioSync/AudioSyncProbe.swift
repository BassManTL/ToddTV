import Foundation

/// Decides whether a channel's HLS stream is one the A/V sync engine can work on.
///
/// Windows learns this when the first `.ts` segment is requested. AVPlayer gives the Mac no such hook,
/// so the Mac reads the playlist instead: a stream is a candidate when its media playlist has a `.ts`
/// segment, no `#EXT-X-BYTERANGE` and no `#EXT-X-KEY` other than `METHOD=NONE`.
public enum AudioSyncProbe {
    /// Fetches the playlist (10 s limit per request); a master playlist leads to its first variant.
    /// Any failure answers `false`.
    public static func isCandidate(
        playlistURL: URL,
        headers: [String: String],
        session: URLSession = URLSession(configuration: .ephemeral)
    ) async -> Bool {
        await isCandidate(playlistURL: playlistURL, headers: headers, session: session, limits: .standard)
    }

    static func isCandidate(
        playlistURL: URL,
        headers: [String: String],
        session: URLSession,
        limits: AudioSyncLimits
    ) async -> Bool {
        do {
            var (lines, baseURL) = try await fetchPlaylist(playlistURL, headers: headers, session: session, limits: limits)
            if HLSPlaylistText.isMaster(lines) {
                guard let reference = HLSPlaylistText.firstVariantReference(lines),
                      let variantURL = HLSPlaylistText.resolve(reference, against: baseURL) else {
                    return false
                }
                (lines, baseURL) = try await fetchPlaylist(variantURL, headers: headers, session: session, limits: limits)
            }
            return HLSPlaylistText.isPatchableMediaPlaylist(lines, baseURL: baseURL)
        } catch {
            return false
        }
    }

    private static func fetchPlaylist(
        _ url: URL, headers: [String: String], session: URLSession, limits: AudioSyncLimits
    ) async throws -> (lines: [String], baseURL: URL) {
        let fetched = try await AudioSyncDownloader.fetch(
            url, headers: headers, session: session, resource: .playlist,
            maximumBytes: limits.maximumPlaylistBytes, timeoutSeconds: limits.playlistTimeoutSeconds)
        guard let text = HLSPlaylistText.decode(fetched.data) else { throw AudioSyncDownloadError.notAPlaylist }
        guard let lines = HLSPlaylistText.lines(text, atMost: limits.maximumPlaylistLines) else {
            throw AudioSyncDownloadError.tooLarge(resource: .playlist)
        }
        return (lines, fetched.finalURL)
    }
}
