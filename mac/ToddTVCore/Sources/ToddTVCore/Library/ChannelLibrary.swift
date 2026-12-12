import Foundation

/// What the favorite button shows (`UpdateFavoriteButton`).
public struct FavoriteButtonState: Equatable, Sendable {
    /// The button works only while a channel is selected.
    public var isEnabled: Bool
    /// Whether the selected channel is a favorite.
    public var isFavorite: Bool

    /// "★" (drawn in teal) for a favorite, "☆" otherwise.
    public var symbol: String { isFavorite ? "★" : "☆" }
    /// The tooltip and the accessibility name.
    public var actionLabel: String { isFavorite ? "Remove from favorites" : "Add to favorites" }
}

/// What a press of the favorite button did (`Favorite_Click`).
public enum FavoriteToggleOutcome: Equatable, Sendable {
    case added
    case removed
    /// The favorites file could not be written, so nothing changed.
    case notSaved

    /// The text the source status line shows afterwards.
    public var statusText: String {
        switch self {
        case .added: "Added to favorites."
        case .removed: "Removed from favorites."
        case .notSaved: "Favorites could not be saved locally."
        }
    }
}

/// The rows of the channel list, as one immutable snapshot.
///
/// A list view keeps the snapshot it was last given, so a row number it reads or reports always
/// refers to the rows it is showing, even while the library changes underneath. Copying one is
/// cheap (two array references).
public struct ChannelRows: Sendable {
    private let channels: [Channel]
    private let indexes: [Int]

    init(channels: [Channel], indexes: [Int]) {
        self.channels = channels
        self.indexes = indexes
    }

    public static let empty = ChannelRows(channels: [], indexes: [])

    public var count: Int { indexes.count }
    public subscript(row: Int) -> Channel { channels[indexes[row]] }
}

/// The state behind the left panel: the loaded catalog, the group / favorites / search filters, the
/// selected channel, and the rules that connect them to playback. A port of the list handling in
/// `MainWindow.xaml.cs` (`MatchesFilters`, `RefreshChannels`, `ChannelList_SelectionChanged`,
/// `UpdateFavoriteButton`, `Favorite_Click`, `ChannelList_PreviewMouseLeftButtonDown`,
/// `ChannelList_KeyDown`, and the list half of `LoadPlaylistAsync`), with no UI in it.
///
/// Playback is decided here but never started here. A change the user makes to the selection, a
/// click on the selected row, or Enter returns the channel to play, or nil. Loading a catalog,
/// changing a filter and toggling a favorite never return one (WPF's `_suppressChannelAutoplay`).
///
/// Not `Sendable`: it holds a `FavoritesStore`, which one actor owns.
public struct ChannelLibrary {
    public static let allGroups = ChannelCatalog.allGroups

    private let favorites: FavoritesStore
    private let locale: Locale
    /// nil until the first catalog loads (`_channels is null`): the count and the "no results" text stay hidden.
    private var catalog: ChannelCatalog?
    /// Indexes into `catalog.channels` of the channels that pass the filters, in catalog order.
    private var visible: [Int] = []

    /// The selected row of the group list. 0 is "All groups".
    public private(set) var selectedGroupIndex = 0
    /// The search box's text, as typed. The filter trims it.
    public private(set) var searchText = ""
    public private(set) var favoritesOnly = false
    /// The selected channel. It is always one of the visible rows, or nil.
    public private(set) var selectedChannel: Channel?
    /// The selected channel's row in the channel list.
    public private(set) var selectedRow: Int?

    /// Bumped each time a catalog loads: the group list reloads.
    public private(set) var catalogRevision = 0
    /// Bumped each time the channel rows change: the channel list reloads.
    public private(set) var rowsRevision = 0
    /// Bumped when the rows change because the user changed a filter or a catalog loaded, but not
    /// when a favorite change removed a row: the channel list scrolls back to the top.
    public private(set) var scrollResetRevision = 0

    /// - Parameter locale: formats the channel count.
    public init(favorites: FavoritesStore, locale: Locale = .current) {
        self.favorites = favorites
        self.locale = locale
    }

    // MARK: - What the panel shows

    /// The rows of the group list: "All groups" first.
    public var groups: [String] { catalog?.groups ?? [Self.allGroups] }

    public var rows: ChannelRows {
        catalog.map { ChannelRows(channels: $0.channels, indexes: visible) } ?? .empty
    }

    public var visibleCount: Int { visible.count }

    /// "1 channel", "2,928 channels", or "" before the first catalog loads.
    public var countText: String {
        guard catalog != nil else { return "" }
        return visible.count == 1 ? "1 channel" : "\(visible.count.formatted(.number.locale(locale))) channels"
    }

    /// "No channels match these filters." shows over the list when a loaded catalog has no match.
    public var showsNoResults: Bool { catalog != nil && visible.isEmpty }
    public static let noResultsText = "No channels match these filters."

    public var favoriteButton: FavoriteButtonState {
        FavoriteButtonState(
            isEnabled: selectedChannel != nil,
            isFavorite: selectedChannel.map(favorites.isFavorite) ?? false)
    }

    // MARK: - Loading

    /// The list half of `LoadPlaylistAsync`: reload the favorites, show the groups with "All groups"
    /// selected, clear the search, refresh, and clear the selection. Never plays anything. The
    /// "Favorites only" box keeps its setting.
    public mutating func load(_ newCatalog: ChannelCatalog) {
        favorites.reload()
        catalog = newCatalog
        catalogRevision += 1
        selectedGroupIndex = 0
        searchText = ""
        selectedChannel = nil
        selectedRow = nil
        refresh(force: true, resetsScroll: true)
    }

    public mutating func load(channels: [Channel]) {
        load(ChannelCatalog(channels: channels, locale: locale))
    }

    // MARK: - Filters

    /// The group list's selection changed. An index outside the list is ignored.
    public mutating func selectGroup(at index: Int) {
        guard groups.indices.contains(index), index != selectedGroupIndex else { return }
        selectedGroupIndex = index
        refresh(force: false, resetsScroll: true)
    }

    public mutating func setSearchText(_ text: String) {
        guard text != searchText else { return }
        searchText = text
        refresh(force: false, resetsScroll: true)
    }

    public mutating func setFavoritesOnly(_ enabled: Bool) {
        guard enabled != favoritesOnly else { return }
        favoritesOnly = enabled
        refresh(force: false, resetsScroll: true)
    }

    /// Port of `RefreshChannels` and `MatchesFilters`: the group (any of a channel's `;`-separated
    /// groups, case-insensitive), the trimmed search text in the name or in the whole group string, and
    /// favorites. A channel must pass all three, so the order is only about cost: the cheap tests run
    /// first and favorites last, as a set lookup of the hash the catalog worked out once. A selected
    /// channel the filters now hide is deselected, and nothing plays.
    private mutating func refresh(force: Bool, resetsScroll: Bool) {
        guard let catalog else { return }

        // Work per distinct group string, not per channel: 30,000 channels share a few hundred.
        let groupSets = catalog.groupSets
        var inGroup: [Bool]?
        if catalog.groups.indices.contains(selectedGroupIndex), catalog.groups[selectedGroupIndex] != Self.allGroups {
            let key = ChannelCatalog.key(for: catalog.groups[selectedGroupIndex])
            inGroup = groupSets.map { $0.keys.contains(key) }
        }
        let search = searchText.trimmed
        let groupMatchesSearch: [Bool]? = search.isEmpty ? nil : groupSets.map { $0.text.containsIgnoringCase(search) }
        let favoritesOnly = favoritesOnly
        let favorites = favorites
        let favoriteHashes = catalog.favoriteHashes

        var next: [Int] = []
        next.reserveCapacity(catalog.channels.count)
        for index in catalog.channels.indices {
            let set = catalog.groupSetIndex[index]
            if let inGroup, !inGroup[set] { continue }
            if let groupMatchesSearch, !groupMatchesSearch[set],
               !catalog.channels[index].name.containsIgnoringCase(search) { continue }
            if favoritesOnly, !favorites.contains(hash: favoriteHashes[index]) { continue }
            next.append(index)
        }

        let changed = force || next != visible
        visible = next

        if let selected = selectedChannel {
            selectedRow = next.firstIndex { catalog.channels[$0].id == selected.id }
            if selectedRow == nil { selectedChannel = nil }
        }

        if changed {
            rowsRevision += 1
            if resetsScroll { scrollResetRevision += 1 }
        }
    }

    // MARK: - Selection and playback

    /// `ChannelList_SelectionChanged`: the user moved the selection (a click on another row, the
    /// arrow keys). Returns the channel to play: the new selection, unless the player is already on
    /// it. Selecting what is already selected, or a channel the filters hide, changes nothing.
    public mutating func select(_ channel: Channel?, isActive: (Channel) -> Bool) -> Channel? {
        guard channel?.id != selectedChannel?.id else { return nil }
        guard let channel else {
            selectedChannel = nil
            selectedRow = nil
            return nil
        }
        guard let catalog, let row = visible.firstIndex(where: { catalog.channels[$0].id == channel.id }) else { return nil }
        selectedChannel = catalog.channels[visible[row]]
        selectedRow = row
        return isActive(channel) ? nil : channel
    }

    /// `ChannelList_PreviewMouseLeftButtonDown`: the mouse went down on a row that is already
    /// selected. That plays it again unless the player is on it, which is how a channel that failed
    /// or ended is retried. A press on any other row is handled by `select` once the selection moves.
    public func pressSelected(_ channel: Channel, isActive: (Channel) -> Bool) -> Channel? {
        guard channel.id == selectedChannel?.id, !isActive(channel) else { return nil }
        return channel
    }

    /// `ChannelList_KeyDown` for Enter: plays the selected channel unless the player is on it.
    public func activateSelection(isActive: (Channel) -> Bool) -> Channel? {
        guard let selectedChannel, !isActive(selectedChannel) else { return nil }
        return selectedChannel
    }

    // MARK: - Favorites

    /// `Favorite_Click`. Returns nil when nothing is selected. Otherwise it flips the selected
    /// channel's favorite and refreshes (removing a favorite while "Favorites only" is on hides the
    /// channel, which deselects it), unless the favorites file could not be written.
    public mutating func toggleFavorite() -> FavoriteToggleOutcome? {
        guard let channel = selectedChannel else { return nil }
        return toggleFavorite(of: channel)
    }

    /// The same flip for any channel: the one that is playing while the selection has moved on, or the row
    /// that was right-clicked.
    public mutating func toggleFavorite(of channel: Channel) -> FavoriteToggleOutcome {
        let makeFavorite = !favorites.isFavorite(channel)
        guard favorites.setFavorite(channel, makeFavorite) else { return .notSaved }
        refresh(force: false, resetsScroll: false)
        return makeFavorite ? .added : .removed
    }
}
