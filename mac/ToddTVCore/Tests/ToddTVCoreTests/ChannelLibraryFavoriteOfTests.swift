import Foundation
import Testing
@testable import ToddTVCore

/// Favoriting a channel other than the selected one: the star of the window's control pill acts on the channel
/// that is playing (which the arrow keys may have left behind), and a row's context menu on that row's channel.
@Suite struct ChannelLibraryFavoriteOfTests {
    @Test func aChannelOtherThanTheSelectedOneCanBeFavorited() throws {
        let fixture = try LibraryFixture()
        fixture.select("CNN")
        let espn = fixture.channel("ESPN")
        let store = FavoritesStore(fileURL: fixture.favoritesURL)

        #expect(fixture.library.toggleFavorite(of: espn) == .added)
        #expect(FavoritesStore(fileURL: fixture.favoritesURL).isFavorite(espn))
        #expect(!store.isFavorite(fixture.channel("CNN")), "the selected channel is untouched")
        #expect(!fixture.library.favoriteButton.isFavorite, "the selected channel's button is untouched")
        #expect(fixture.library.selectedChannel == fixture.channel("CNN"))

        #expect(fixture.library.toggleFavorite(of: espn) == .removed)
        #expect(!FavoritesStore(fileURL: fixture.favoritesURL).isFavorite(espn))
    }

    @Test func theSelectedChannelsToggleStillWorksAndSharesTheOutcomes() throws {
        let fixture = try LibraryFixture()
        #expect(fixture.library.toggleFavorite() == nil, "nothing selected")
        fixture.select("CNN")
        #expect(fixture.library.toggleFavorite() == .added)
        #expect(fixture.library.favoriteButton.isFavorite)
        #expect(fixture.library.toggleFavorite() == .removed)
    }

    @Test func removingTheLastFavoriteWhileFavoritesOnlyShowsHidesIt() throws {
        let fixture = try LibraryFixture()
        let espn = fixture.channel("ESPN")
        _ = fixture.library.toggleFavorite(of: espn)
        fixture.library.setFavoritesOnly(true)
        #expect(fixture.names == ["ESPN"])
        _ = fixture.library.toggleFavorite(of: espn)
        #expect(fixture.names == [])
    }

    @Test func aFavoriteAddedWhileFavoritesOnlyShowsIsNotListedUntilItIsInTheFilter() throws {
        let fixture = try LibraryFixture()
        fixture.library.setFavoritesOnly(true)
        #expect(fixture.names == [])
        _ = fixture.library.toggleFavorite(of: fixture.channel("CNN"))
        #expect(fixture.names == ["CNN"], "the list refreshes when a favorite is added")
    }

    @Test func aFavoritesFileThatCannotBeWrittenChangesNothing() throws {
        let fixture = try LibraryFixture()
        // A folder where the file should be, so the save fails.
        try FileManager.default.createDirectory(at: fixture.favoritesURL, withIntermediateDirectories: true)
        #expect(fixture.library.toggleFavorite(of: fixture.channel("CNN")) == .notSaved)
    }
}
