import Foundation
import Testing
@testable import ToddTVCore

private extension CatalogLoadOutcome {
    enum Kind { case replace, keep, failed, discard }

    var kind: Kind {
        switch self {
        case .replace: .replace
        case .keep: .keep
        case .failed: .failed
        case .discard: .discard
        }
    }
}

@Suite struct CatalogReloadTests {
    private func channel(_ name: String) -> Channel {
        Channel(name: name, group: "News", streamURL: URL(string: "https://stream.example.com/\(name).m3u8")!)
    }

    private func result(
        channels: [Channel]?, status: String = "Configured playlists — 1 of 1 sources loaded", isCancelled: Bool = false
    ) -> StartupCatalogResult {
        StartupCatalogResult(channels: channels, status: status, isCancelled: isCancelled)
    }

    // MARK: - Outcome

    @Test(arguments: [true, false])
    func aLoadThatBroughtChannelsReplacesTheCatalog(hasCatalog: Bool) {
        let loaded = [channel("One"), channel("Two")]
        let outcome = CatalogReload.outcome(for: result(channels: loaded), isCurrent: true, hasCatalog: hasCatalog)
        #expect(outcome.kind == .replace)
        if case .replace(let channels) = outcome { #expect(channels.map(\.name) == ["One", "Two"]) }
    }

    @Test func aFailedReloadKeepsTheCatalogAndSaysSo() {
        let failed = result(channels: nil, status: "No configured sources could be loaded.")
        let outcome = CatalogReload.outcome(for: failed, isCurrent: true, hasCatalog: true)
        #expect(outcome.kind == .keep)
        if case .keep(let status) = outcome {
            #expect(status == "No configured sources could be loaded. Previous playlist kept.")
        }
    }

    @Test func aFailedLoadWithNothingToKeepLeavesTheLibraryEmpty() {
        let failed = result(channels: nil, status: "Could not load Local demo.")
        #expect(CatalogReload.outcome(for: failed, isCurrent: true, hasCatalog: false).kind == .failed)
    }

    @Test(arguments: [true, false])
    func aLoadThatBroughtNoChannelsIsAFailureEvenWithAnEmptyList(hasCatalog: Bool) {
        let empty = result(channels: [], status: "Whatever")
        let outcome = CatalogReload.outcome(for: empty, isCurrent: true, hasCatalog: hasCatalog)
        #expect(outcome.kind == (hasCatalog ? .keep : .failed))
    }

    @Test(arguments: [true, false])
    func aCancelledLoadChangesNothing(hasCatalog: Bool) {
        let cancelled = result(channels: nil, status: "Loading Xtream live TV…", isCancelled: true)
        #expect(CatalogReload.outcome(for: cancelled, isCurrent: true, hasCatalog: hasCatalog).kind == .discard)
    }

    @Test(arguments: [true, false])
    func aLoadThatANewerOneReplacedChangesNothingWhetherItSucceededOrFailed(hasCatalog: Bool) {
        let succeeded = result(channels: [channel("One")])
        let failed = result(channels: nil, status: "Could not load Local demo.")
        #expect(CatalogReload.outcome(for: succeeded, isCurrent: false, hasCatalog: hasCatalog).kind == .discard)
        #expect(CatalogReload.outcome(for: failed, isCurrent: false, hasCatalog: hasCatalog).kind == .discard)
    }

    // MARK: - The status line

    @Test(arguments: [
        ("No Xtream accounts could be loaded.", "No Xtream accounts could be loaded. Previous playlist kept."),
        ("No configured sources could be loaded.", "No configured sources could be loaded. Previous playlist kept."),
        ("Could not load IPTV-org English.", "Could not load IPTV-org English. Previous playlist kept."),
        ("Xtream sign-in was rejected.", "Xtream sign-in was rejected. Previous playlist kept."),
        ("Xtream account file could not be used.", "Xtream account file could not be used. Previous playlist kept."),
        ("  Could not load Local demo.  ", "Could not load Local demo. Previous playlist kept."),
        ("", "Previous playlist kept."),
        ("No Xtream accounts could be loaded. Previous playlist kept.", "No Xtream accounts could be loaded. Previous playlist kept."),
    ])
    func keptStatusAddsThePreviousPlaylistSentence(status: String, expected: String) {
        #expect(CatalogReload.keptStatus(status) == expected)
    }

    @Test func theSentenceIsTheWindowsWording() {
        #expect(CatalogReload.previousKept == "Previous playlist kept.")
    }

    // MARK: - Keeping the sidebar row

    private let groups = [ChannelCatalog.allGroups, "Comedy", "News", "Sports"]

    @Test func allChannelsAndFavoritesAlwaysStay() {
        #expect(SidebarSelection.allChannels.keptAfterReload(groups: groups) == .allChannels)
        #expect(SidebarSelection.favorites.keptAfterReload(groups: groups) == .favorites)
        #expect(SidebarSelection.favorites.keptAfterReload(groups: [ChannelCatalog.allGroups]) == .favorites)
    }

    @Test func aGroupThatIsStillThereStays() {
        #expect(SidebarSelection.group("News").keptAfterReload(groups: groups) == .group("News"))
    }

    @Test func aGroupIsFoundIgnoringLetterCaseAndTakesTheNewSpelling() {
        #expect(SidebarSelection.group("news").keptAfterReload(groups: groups) == .group("News"))
        #expect(SidebarSelection.group("SPORTS").keptAfterReload(groups: groups) == .group("Sports"))
    }

    @Test func aGroupThatIsGoneGoesBackToAllChannels() {
        #expect(SidebarSelection.group("Movies").keptAfterReload(groups: groups) == .allChannels)
        #expect(SidebarSelection.group("Movies").keptAfterReload(groups: [ChannelCatalog.allGroups]) == .allChannels)
        #expect(SidebarSelection.group("Movies").keptAfterReload(groups: []) == .allChannels)
    }

    @Test func theAllGroupsRowIsNotAGroup() {
        #expect(SidebarSelection.group(ChannelCatalog.allGroups).keptAfterReload(groups: groups) == .allChannels)
    }

    /// End to end with the real library: the group the person was in is still selected after the load.
    @Test func theLibraryEndsUpOnTheKeptRow() throws {
        let folder = try TemporaryDirectory()
        let store = FavoritesStore(fileURL: folder.file("favorites.json"))
        var library = ChannelLibrary(favorites: store)
        library.load(channels: [channel("One"), channel("Two")])
        library.load(channels: [
            Channel(name: "A", group: "News", streamURL: URL(string: "https://s.example.com/a.m3u8")!),
            Channel(name: "B", group: "Sports", streamURL: URL(string: "https://s.example.com/b.m3u8")!),
        ])
        SidebarSelection.group("Sports").apply(to: &library)
        let before = SidebarSelection(library: library)

        library.load(channels: [
            Channel(name: "C", group: "sports", streamURL: URL(string: "https://s.example.com/c.m3u8")!),
            Channel(name: "D", group: "Movies", streamURL: URL(string: "https://s.example.com/d.m3u8")!),
        ])
        #expect(SidebarSelection(library: library) == .allChannels)  // a load resets to the first row
        before.keptAfterReload(groups: library.groups).apply(to: &library)
        #expect(SidebarSelection(library: library) == .group("sports"))
        #expect(library.rows.count == 1)
    }
}

/// A reload makes every channel anew; `counterpart(of:)` finds the new one for the old.
@Suite struct CatalogCounterpartTests {
    private func channel(
        _ name: String, group: String = "News", stream: String? = nil, identity: String? = nil
    ) -> Channel {
        Channel(
            name: name, group: group, streamURL: URL(string: stream ?? "https://stream.example.com/\(name).m3u8")!,
            favoriteIdentity: identity)
    }

    @Test func theSameEntryInANewLoadIsFoundDespiteItsNewID() throws {
        let old = channel("One")
        let catalog = ChannelCatalog(channels: [channel("Zero"), channel("One"), channel("Two")])
        let found = try #require(catalog.counterpart(of: old))
        #expect(found.id != old.id)
        #expect(found.name == "One")
        #expect(found.id == catalog.channels[1].id)
    }

    @Test func aChannelTheCatalogHoldsIsItsOwnCounterpart() {
        let catalog = ChannelCatalog(channels: [channel("One"), channel("Two")])
        #expect(catalog.counterpart(of: catalog.channels[1])?.id == catalog.channels[1].id)
    }

    @Test func anXtreamChannelFollowsItsStreamIDWhateverItsNameNowIs() {
        let old = channel("Old Name", stream: "http://p.example.com/live/u/p/7.m3u8", identity: "xtream|http://p.example.com|7")
        let renamed = channel("New Name", group: "Sports", stream: "http://p.example.com/live/u/p/7.m3u8", identity: "xtream|http://p.example.com|7")
        let catalog = ChannelCatalog(channels: [channel("Other"), renamed])
        #expect(catalog.counterpart(of: old)?.id == renamed.id)
    }

    @Test func aPlaylistEntryThatChangedGroupIsADifferentChannel() {
        // Without its own identity an M3U entry is known by host, name and group, as its favorite is.
        let old = channel("One", group: "News")
        let catalog = ChannelCatalog(channels: [channel("One", group: "Sports")])
        #expect(catalog.counterpart(of: old) == nil)
    }

    @Test func aChannelGoneFromTheCatalogHasNoCounterpart() {
        let catalog = ChannelCatalog(channels: [channel("Two")])
        #expect(catalog.counterpart(of: channel("One")) == nil)
        #expect(ChannelCatalog.empty.counterpart(of: channel("One")) == nil)
    }

    @Test func amongEntriesWithOneIdentityTheSameStreamWins() {
        // Two entries share host, name and group (the same identity) but play different paths.
        let old = channel("One", stream: "https://stream.example.com/b.m3u8")
        let first = channel("One", stream: "https://stream.example.com/a.m3u8")
        let second = channel("One", stream: "https://stream.example.com/b.m3u8")
        let catalog = ChannelCatalog(channels: [first, second])
        #expect(catalog.counterpart(of: old)?.id == second.id)
    }

    @Test func amongEntriesWithOneIdentityAndOtherStreamsTheFirstWins() {
        let old = channel("One", stream: "https://stream.example.com/old.m3u8")
        let first = channel("One", stream: "https://stream.example.com/a.m3u8")
        let catalog = ChannelCatalog(channels: [channel("Zero"), first, channel("One", stream: "https://stream.example.com/b.m3u8")])
        #expect(catalog.counterpart(of: old)?.id == first.id)
    }
}
