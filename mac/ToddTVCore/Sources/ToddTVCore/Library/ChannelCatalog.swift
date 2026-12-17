import Foundation

/// A loaded set of channels, indexed for the library panel's group list and filters.
///
/// Building one is the expensive part of showing a catalog (it splits and folds every distinct
/// group string once and hashes every channel's favorite identity), so it is a plain `Sendable` value the app can build away from the main
/// actor and then hand to `ChannelLibrary.load(_:)`.
public struct ChannelCatalog: Sendable {
    /// The first row of the group list; it selects every channel (`AllGroups` in `MainWindow.xaml.cs`).
    public static let allGroups = "All groups"

    /// One distinct `Channel.group` string, split on `;` the way `ChannelGroups` does.
    struct GroupSet: Sendable {
        /// The whole string, as the search box matches it.
        let text: String
        /// The trimmed, non-empty parts, in their own spelling.
        let parts: [String]
        /// Each part folded for the case-insensitive match (`StringComparer.OrdinalIgnoreCase`).
        let keys: [String]
    }

    public let channels: [Channel]
    /// Each channel's favorite hash (`FavoritesStore.favoriteHash(for:)`), in the order of `channels`. It is
    /// a SHA-256 per channel, so it is worked out once here and the filters only look it up
    /// (`FavoritesStore.contains(hash:)`).
    public let favoriteHashes: [String]
    /// "All groups", then each distinct group sorted case-insensitively.
    public let groups: [String]
    /// Distinct group strings; many channels share one, so each is split only once.
    let groupSets: [GroupSet]
    /// For each channel, its index in `groupSets`.
    let groupSetIndex: [Int]

    public static let empty = ChannelCatalog(channels: [])

    /// - Parameter locale: the locale of the group sort (`StringComparer.CurrentCultureIgnoreCase`).
    public init(channels: [Channel], locale: Locale = .current) {
        var setIndexByText: [String: Int] = [:]
        var sets: [GroupSet] = []
        var indexes: [Int] = []
        indexes.reserveCapacity(channels.count)
        for channel in channels {
            if let existing = setIndexByText[channel.group] {
                indexes.append(existing)
            } else {
                let parts = channel.group.splitAndTrim(";")
                setIndexByText[channel.group] = sets.count
                indexes.append(sets.count)
                sets.append(GroupSet(text: channel.group, parts: parts, keys: parts.map(Self.key(for:))))
            }
        }

        // `SelectMany(ChannelGroups).Distinct(OrdinalIgnoreCase)`: the first spelling of a group
        // names it. Groups are folded the same way when a group is picked, so the two agree.
        var seen = Set<String>()
        var distinct: [String] = []
        for set in sets {
            for (part, key) in zip(set.parts, set.keys) where seen.insert(key).inserted {
                distinct.append(part)
            }
        }
        // `OrderBy` is stable; the index breaks ties the comparison leaves.
        let sorted = distinct.enumerated().sorted { left, right in
            let order = left.element.compare(right.element, options: [.caseInsensitive], range: nil, locale: locale)
            return order == .orderedSame ? left.offset < right.offset : order == .orderedAscending
        }

        self.channels = channels
        self.favoriteHashes = channels.map(FavoritesStore.favoriteHash(for:))
        self.groups = [Self.allGroups] + sorted.map(\.element)
        self.groupSets = sets
        self.groupSetIndex = indexes
    }

    /// The case-insensitive identity of a group name (.NET `ToUpperInvariant`).
    static func key(for group: String) -> String { InvariantText.uppercased(group) }
}
