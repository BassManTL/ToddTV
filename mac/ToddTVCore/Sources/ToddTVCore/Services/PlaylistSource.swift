import Foundation

/// Something that produces a channel list. Port of `IPlaylistSource`.
///
/// Cancellation is Swift task cancellation: a source checks `Task.checkCancellation()`
/// (or lets URLSession throw `CancellationError` / `URLError.cancelled`) instead of
/// taking a token.
public protocol PlaylistSource: Sendable {
    func load() async throws -> [Channel]
}
