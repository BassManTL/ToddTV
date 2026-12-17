import Foundation

extension SidebarSelection {
    /// The row to show once a new catalog has loaded and the person was looking at `self`: the same row when
    /// the new catalog still has it, otherwise All Channels. All Channels and Favorites always stay.
    ///
    /// A group is found the way the library finds one, ignoring letter case, and comes back spelled as the
    /// new catalog spells it (`ChannelLibrary.groups`, "All groups" first). Windows resets to the first group
    /// on every load; the Mac keeps the person's place across a reload from the Settings window.
    ///
    /// - Parameter groups: the new catalog's group list, "All groups" first.
    public func keptAfterReload(groups: [String]) -> SidebarSelection {
        guard case .group(let name) = self else { return self }
        let key = ChannelCatalog.key(for: name)
        let match = groups.dropFirst().first { ChannelCatalog.key(for: $0) == key }
        return match.map { .group($0) } ?? .allChannels
    }
}
