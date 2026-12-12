import Foundation
import Testing
@testable import ToddTVCore

@Suite struct SidebarSelectionTests {
    private func fixture() throws -> LibraryFixture { try LibraryFixture() }

    // MARK: Mapping onto the library's filters

    @Test func aFreshLibraryIsAllChannels() throws {
        #expect(SidebarSelection(library: try fixture().library) == .allChannels)
    }

    @Test func favoritesShowsOnlyFavoritesOverEveryGroup() throws {
        let fixture = try fixture()
        fixture.library.selectGroup(at: fixture.library.groups.firstIndex(of: "News")!)
        SidebarSelection.favorites.apply(to: &fixture.library)

        #expect(fixture.library.favoritesOnly)
        #expect(fixture.library.selectedGroupIndex == 0)
        #expect(SidebarSelection(library: fixture.library) == .favorites)
    }

    @Test func aGroupTurnsFavoritesOff() throws {
        let fixture = try fixture()
        SidebarSelection.favorites.apply(to: &fixture.library)
        SidebarSelection.group("Kids").apply(to: &fixture.library)

        #expect(!fixture.library.favoritesOnly)
        #expect(fixture.library.groups[fixture.library.selectedGroupIndex] == "Kids")
        #expect(fixture.names == ["Cartoon Net"])
        #expect(SidebarSelection(library: fixture.library) == .group("Kids"))
    }

    @Test func allChannelsClearsTheGroupAndFavorites() throws {
        let fixture = try fixture()
        SidebarSelection.group("News").apply(to: &fixture.library)
        SidebarSelection.favorites.apply(to: &fixture.library)
        SidebarSelection.allChannels.apply(to: &fixture.library)

        #expect(!fixture.library.favoritesOnly)
        #expect(fixture.library.selectedGroupIndex == 0)
        #expect(fixture.library.visibleCount == LibraryFixture.sampleChannels.count)
    }

    @Test func favoritesListsTheFavoriteChannels() throws {
        let fixture = try fixture()
        fixture.select("CNN")
        #expect(fixture.library.toggleFavorite() == .added)
        SidebarSelection.favorites.apply(to: &fixture.library)
        #expect(fixture.names == ["CNN"])
    }

    @Test func aGroupTheCatalogLacksChangesNothing() throws {
        let fixture = try fixture()
        SidebarSelection.group("News").apply(to: &fixture.library)
        SidebarSelection.group("Nope").apply(to: &fixture.library)
        #expect(SidebarSelection(library: fixture.library) == .group("News"))
    }

    @Test func theSearchTextSurvivesAChangeOfSelection() throws {
        let fixture = try fixture()
        fixture.library.setSearchText("sports")
        SidebarSelection.group("US").apply(to: &fixture.library)
        #expect(fixture.library.searchText == "sports")
        #expect(fixture.names == ["ESPN"])
    }

    @Test func aLoadedCatalogKeepsFavoritesButForgetsTheGroup() throws {
        let fixture = try fixture()
        SidebarSelection.favorites.apply(to: &fixture.library)
        fixture.library.load(channels: LibraryFixture.sampleChannels)
        // `load` selects "All groups" and leaves "Favorites only" as it was.
        #expect(SidebarSelection(library: fixture.library) == .favorites)
    }

    // MARK: Footer

    @Test func theFooterNamesTheSelection() {
        #expect(SidebarSelection.allChannels.footerText(countText: "2,928 channels") == "2,928 channels · All groups")
        #expect(SidebarSelection.favorites.footerText(countText: "12 channels") == "12 channels · Favorites")
        #expect(SidebarSelection.group("News").footerText(countText: "1 channel") == "1 channel · News")
        let english = ChannelGroupDisplay(groups: ["eng -- News", "eng -- Kids"])
        #expect(SidebarSelection.group("eng -- News").footerText(countText: "1 channel", groupNames: english) == "1 channel · News")
        #expect(SidebarSelection.allChannels.footerText(countText: "3 channels", groupNames: english) == "3 channels · All groups")
    }

    @Test func theFooterIsEmptyBeforeACatalogLoads() {
        #expect(SidebarSelection.allChannels.footerText(countText: "") == "")
    }

    // MARK: Counts

    @Test func groupCountsFollowTheGroupListAndCountEachChannelOncePerGroup() {
        let catalog = ChannelCatalog(channels: LibraryFixture.sampleChannels, locale: LibraryFixture.english)
        #expect(catalog.groups == ["All groups", "Kids", "News", "Sports", "UK", "US"])
        // BBC News: News+UK. CNN: News+US. ESPN: Sports+US. Sky Sports: "sports; uk". Cartoon Net: Kids. One has no group.
        #expect(catalog.groupChannelCounts() == [6, 1, 2, 2, 2, 2])
    }

    @Test func aGroupRepeatedInOneChannelCountsOnce() {
        let catalog = ChannelCatalog(
            channels: [LibraryFixture.channel("A", group: "News;news; NEWS"), LibraryFixture.channel("B", group: "News")],
            locale: LibraryFixture.english)
        #expect(catalog.groupChannelCounts() == [2, 2])
    }

    @Test func eachGroupCountMatchesWhatTheFilterShows() throws {
        let fixture = try fixture()
        let catalog = ChannelCatalog(channels: LibraryFixture.sampleChannels, locale: LibraryFixture.english)
        let counts = catalog.groupChannelCounts()
        for (index, name) in catalog.groups.enumerated() {
            fixture.library.selectGroup(at: index)
            #expect(fixture.library.visibleCount == counts[index], "\(name)")
        }
    }

    @Test func theSummaryListsGroupsWithoutAllGroups() {
        let catalog = ChannelCatalog(channels: LibraryFixture.sampleChannels, locale: LibraryFixture.english)
        let summary = SidebarSummary(catalog: catalog, favoritesCount: 3)
        #expect(summary.allCount == 6)
        #expect(summary.favoritesCount == 3)
        #expect(summary.groups.map(\.name) == ["Kids", "News", "Sports", "UK", "US"])
        #expect(summary.groups.map(\.count) == [1, 2, 2, 2, 2])
    }

    @Test func theFavoritesCountFollowsToggles() {
        var summary = SidebarSummary(allCount: 6, favoritesCount: 0, groups: [])
        summary.favoriteChanged(isFavorite: true)
        summary.favoriteChanged(isFavorite: true)
        #expect(summary.favoritesCount == 2)
        summary.favoriteChanged(isFavorite: false)
        summary.favoriteChanged(isFavorite: false)
        summary.favoriteChanged(isFavorite: false)
        #expect(summary.favoritesCount == 0, "it never goes below zero")
    }

    @Test func favoriteCountCountsTheCatalogsChannelsThatAreSaved() throws {
        let fixture = try LibraryFixture(nil)
        let catalog = ChannelCatalog(channels: LibraryFixture.sampleChannels)
        let store = FavoritesStore(fileURL: fixture.favoritesURL)
        #expect(SidebarSummary.favoriteCount(in: catalog, favorites: store) == 0)

        #expect(store.setFavorite(LibraryFixture.channel("CNN", group: "News;US"), true))
        #expect(store.setFavorite(LibraryFixture.channel("ESPN", group: "Sports;US"), true))
        // A favorite for a channel that is not in this catalog does not count.
        #expect(store.setFavorite(LibraryFixture.channel("Elsewhere", group: "Other"), true))
        #expect(SidebarSummary.favoriteCount(in: catalog, favorites: store) == 2)
        #expect(SidebarSummary.favoriteCount(in: ChannelCatalog(channels: []), favorites: store) == 0)
    }
}
