import Foundation

/// How a channel's M3U group string reads on the second line of its row.
public enum ChannelGroupLabel {
    /// What a channel with no group shows.
    public static let ungrouped = "Ungrouped"

    /// "Comedy;Animation" reads "Comedy · Animation". A channel can list several groups separated by `;`; the
    /// empty pieces and the blanks around each are dropped. No group at all reads "Ungrouped".
    public static func text(for group: String) -> String {
        let names = group.splitAndTrim(";")
        return names.isEmpty ? ungrouped : names.joined(separator: " · ")
    }
}

/// How group names read in the sidebar, on a row's second line and in the list's footer.
///
/// A playlist's groups are named "<playlist> -- <group>" (`HTTPPlaylistSource.prefixGroups`, as on Windows), so
/// two playlists' groups stay apart. When the catalog's groups carry only one such prefix, there is nothing to
/// keep apart and the prefix is noise: "eng -- Movies" reads "Movies", and "eng -- Uncategorized" reads
/// "Uncategorized". With two prefixes or more, every name shows whole. A group without the prefix shows as it
/// is, and so does a prefixed group whose short name is also another group's name.
///
/// Only the words shown change: filtering, counts, favorites and the saved file keep the full name.
public struct ChannelGroupDisplay: Equatable, Sendable {
    /// What `HTTPPlaylistSource.prefixGroups` puts between the playlist's name and the group's.
    public static let separator = " -- "
    /// Every name as it is.
    public static let whole = ChannelGroupDisplay(droppedPrefix: nil, keptWhole: [])

    /// The prefix left out, such as "eng -- ", or nil when names show whole.
    public let droppedPrefix: String?
    /// Groups (by `ChannelCatalog.key(for:)`) that keep their prefix, because the short name is taken.
    private let keptWhole: Set<String>

    private init(droppedPrefix: String?, keptWhole: Set<String>) {
        self.droppedPrefix = droppedPrefix
        self.keptWhole = keptWhole
    }

    /// The display for a catalog's groups, such as `ChannelCatalog.groups` (its "All groups" entry has no
    /// prefix and changes nothing).
    public init(groups: some Sequence<String>) {
        let groups = Array(groups)
        let prefixes = Set(groups.compactMap(Self.prefix(of:)))
        guard prefixes.count == 1, let prefix = prefixes.first else {
            self = .whole
            return
        }
        let unprefixed = Set(groups.filter { Self.prefix(of: $0) == nil }.map(ChannelCatalog.key(for:)))
        let kept = groups.filter { group in
            guard Self.prefix(of: group) != nil else { return false }
            return unprefixed.contains(ChannelCatalog.key(for: String(group.dropFirst(prefix.count))))
        }
        self.init(droppedPrefix: prefix, keptWhole: Set(kept.map(ChannelCatalog.key(for:))))
    }

    /// A group's name as shown: "eng -- Movies" reads "Movies" when the prefix is dropped.
    public func name(of group: String) -> String {
        guard let droppedPrefix, group.hasPrefix(droppedPrefix), group.count > droppedPrefix.count,
              !keptWhole.contains(ChannelCatalog.key(for: group))
        else { return group }
        return String(group.dropFirst(droppedPrefix.count))
    }

    /// A channel's group string as its row shows it: `ChannelGroupLabel.text(for:)` with each name shortened.
    /// "eng -- Entertainment;eng -- Family" reads "Entertainment · Family".
    public func label(for channelGroup: String) -> String {
        let names = channelGroup.splitAndTrim(";")
        return names.isEmpty ? ChannelGroupLabel.ungrouped : names.map(name(of:)).joined(separator: " · ")
    }

    /// "eng -- " for "eng -- Movies": the text up to and with the first separator, when there is a name on both
    /// sides of it. Nil for a group without one.
    static func prefix(of group: String) -> String? {
        guard let range = group.range(of: separator), range.lowerBound > group.startIndex,
              range.upperBound < group.endIndex
        else { return nil }
        let name = group[..<range.lowerBound]
        guard !name.allSatisfy(\.isWhitespace) else { return nil }
        return String(group[..<range.upperBound])
    }
}
