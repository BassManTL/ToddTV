import Foundation

/// What the library does with a finished catalog load.
public enum CatalogLoadOutcome: Sendable {
    /// Show these channels. The status line already says where they came from.
    case replace([Channel])
    /// The load failed while a catalog is showing: keep it, and put this on the status line.
    case keep(status: String)
    /// The load failed and nothing is showing: the library stays empty, and the status line keeps the load's
    /// last text.
    case failed
    /// Change nothing: the load was cancelled, or a newer load (or the app closing) has taken over.
    case discard
}

/// The decision at the end of `LoadPlaylistAsync` in `MainWindow.xaml.cs`, for a load that may run again
/// while the app is open (the Settings window changed the sources).
///
/// Windows has two rules for this, and so does the Mac. A load that was cancelled, or has been replaced by
/// a newer one (`_playlistLoadGeneration`), changes nothing. A load that fails while channels are already
/// showing leaves them in place and adds "Previous playlist kept." to the status, so the list on screen is
/// never swapped for an empty one by a typo in a server address.
public enum CatalogReload {
    /// The words Windows adds after the failure text.
    public static let previousKept = "Previous playlist kept."

    /// - Parameters:
    ///   - result: what `StartupCatalog.load` returned.
    ///   - isCurrent: this load is still the latest one, and the app is not shutting down.
    ///   - hasCatalog: a catalog is on screen (`_channels is not null`).
    public static func outcome(for result: StartupCatalogResult, isCurrent: Bool, hasCatalog: Bool) -> CatalogLoadOutcome {
        guard isCurrent, !result.isCancelled else { return .discard }
        if let channels = result.channels, !channels.isEmpty { return .replace(channels) }
        return hasCatalog ? .keep(status: keptStatus(result.status)) : .failed
    }

    /// `status` followed by "Previous playlist kept.". Windows words it that way for the account, playlist
    /// and download failures; the single-account failures ("Xtream sign-in was rejected.") get it here too,
    /// because the status should say what is on screen whatever failed.
    public static func keptStatus(_ status: String) -> String {
        let text = status.trimmed
        if text.isEmpty { return previousKept }
        if text.hasSuffix(previousKept) { return text }
        return "\(text) \(previousKept)"
    }
}

extension ChannelCatalog {
    /// The channel of this catalog that stands for `channel` from an earlier load, or nil when the catalog has
    /// none.
    ///
    /// Every load makes its channels anew, each with a new `id`, so the channel playing and the show picked in
    /// the guide would point at channels that are no longer listed. What survives a reload is the favorite
    /// identity (`FavoritesStore.identity(for:)`: the Xtream stream, or the playlist entry's host, name and
    /// group), so the counterpart is the channel with the same favorite hash. When several share it, the one
    /// with the same stream address comes first, then the first in the catalog. A channel this catalog already
    /// holds is its own counterpart.
    public func counterpart(of channel: Channel) -> Channel? {
        if let same = channels.first(where: { $0.id == channel.id }) { return same }
        let hash = FavoritesStore.favoriteHash(for: channel)
        var first: Channel?
        for index in favoriteHashes.indices where favoriteHashes[index] == hash {
            let candidate = channels[index]
            if candidate.streamURL == channel.streamURL { return candidate }
            if first == nil { first = candidate }
        }
        return first
    }
}
