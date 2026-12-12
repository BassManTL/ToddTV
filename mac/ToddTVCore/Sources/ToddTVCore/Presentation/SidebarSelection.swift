import Foundation

/// What the sidebar has selected: one row, out of "All Channels", "Favorites" and the groups.
///
/// The library keeps a group and a "favorites only" switch. The sidebar shows them as one list, so this type
/// maps between the two: "All Channels" is every group with favorites off, "Favorites" is favorites only over
/// every group, and a group is that group with favorites off.
public enum SidebarSelection: Hashable, Sendable {
    case allChannels
    case favorites
    /// A group, by the name the group list shows.
    case group(String)

    /// The selection the library's filters stand for.
    public init(library: ChannelLibrary) {
        if library.favoritesOnly {
            self = .favorites
        } else if library.selectedGroupIndex > 0, library.groups.indices.contains(library.selectedGroupIndex) {
            self = .group(library.groups[library.selectedGroupIndex])
        } else {
            self = .allChannels
        }
    }

    /// Sets the library's filters to this selection. The search text is kept. A group the catalog does not
    /// have changes nothing.
    public func apply(to library: inout ChannelLibrary) {
        switch self {
        case .allChannels:
            library.setFavoritesOnly(false)
            library.selectGroup(at: 0)
        case .favorites:
            library.selectGroup(at: 0)
            library.setFavoritesOnly(true)
        case .group(let name):
            guard let index = library.groups.firstIndex(of: name) else { return }
            library.setFavoritesOnly(false)
            library.selectGroup(at: index)
        }
    }

    /// What the channel list's footer calls the selection: "All groups", "Favorites" or the group's name, as
    /// `groupNames` shows it.
    public func footerLabel(groupNames: ChannelGroupDisplay = .whole) -> String {
        switch self {
        case .allChannels: ChannelCatalog.allGroups
        case .favorites: "Favorites"
        case .group(let name): groupNames.name(of: name)
        }
    }

    /// The channel list's footer: "2,928 channels · All groups". Empty before the first catalog loads.
    public func footerText(countText: String, groupNames: ChannelGroupDisplay = .whole) -> String {
        countText.isEmpty ? "" : "\(countText) · \(footerLabel(groupNames: groupNames))"
    }
}

/// The numbers beside the sidebar's rows.
public struct SidebarSummary: Equatable, Sendable {
    public struct Group: Equatable, Sendable, Identifiable {
        public var name: String
        public var count: Int
        public var id: String { name }

        public init(name: String, count: Int) {
            self.name = name
            self.count = count
        }
    }

    /// Every channel of the catalog.
    public var allCount: Int
    /// The channels of the catalog that are favorites.
    public var favoritesCount: Int
    /// Each group with the number of channels in it, in the group list's order ("All groups" left out).
    public var groups: [Group]

    public static let empty = SidebarSummary(allCount: 0, favoritesCount: 0, groups: [])

    public init(allCount: Int, favoritesCount: Int, groups: [Group]) {
        self.allCount = allCount
        self.favoritesCount = favoritesCount
        self.groups = groups
    }

    /// - Parameter favoritesCount: from `favoriteCount(in:favorites:)`, which needs the favorites file.
    public init(catalog: ChannelCatalog, favoritesCount: Int) {
        let counts = catalog.groupChannelCounts()
        self.init(
            allCount: catalog.channels.count,
            favoritesCount: favoritesCount,
            groups: zip(catalog.groups, counts).dropFirst().map { Group(name: $0, count: $1) })
    }

    /// How many channels of `catalog` are favorites: a set lookup of each hash the catalog worked out once, so it
    /// costs a few milliseconds for 30,000 channels. Call it when a catalog loads, after the library has
    /// reloaded the favorites file.
    public static func favoriteCount(in catalog: ChannelCatalog, favorites: FavoritesStore) -> Int {
        catalog.favoriteHashes.reduce(0) { $0 + (favorites.contains(hash: $1) ? 1 : 0) }
    }

    /// A favorite was added or removed.
    public mutating func favoriteChanged(isFavorite: Bool) {
        favoritesCount = max(favoritesCount + (isFavorite ? 1 : -1), 0)
    }
}

extension ChannelCatalog {
    /// How many channels each entry of `groups` holds, in the same order. The first entry ("All groups") is
    /// every channel. A channel that lists several groups counts once in each, and once when it repeats one.
    public func groupChannelCounts() -> [Int] {
        var channelsPerSet = [Int](repeating: 0, count: groupSets.count)
        for set in groupSetIndex { channelsPerSet[set] += 1 }

        var perKey: [String: Int] = [:]
        for (index, set) in groupSets.enumerated() {
            var seen = Set<String>()
            for key in set.keys where seen.insert(key).inserted {
                perKey[key, default: 0] += channelsPerSet[index]
            }
        }
        return groups.enumerated().map { offset, name in
            offset == 0 ? channels.count : perKey[Self.key(for: name)] ?? 0
        }
    }
}
