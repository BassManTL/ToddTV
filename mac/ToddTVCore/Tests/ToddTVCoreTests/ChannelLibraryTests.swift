import Foundation
import Testing
@testable import ToddTVCore

/// Loading a catalog, the filters and the count text.
@Suite struct ChannelLibraryFilterTests {
    @Test func beforeAnyCatalogTheCountAndTheNoResultsTextAreHidden() throws {
        let fixture = try LibraryFixture(nil)
        #expect(fixture.library.countText == "")
        #expect(!fixture.library.showsNoResults)
        #expect(fixture.library.groups == ["All groups"])
        #expect(fixture.library.rows.count == 0)
        #expect(fixture.library.selectedGroupIndex == 0)
        #expect(!fixture.library.favoriteButton.isEnabled)
    }

    @Test func aLoadedCatalogShowsEveryChannelUnderAllGroups() throws {
        let fixture = try LibraryFixture()
        #expect(fixture.names == ["BBC News", "CNN", "ESPN", "Sky Sports", "Cartoon Net", "Loose Channel"])
        #expect(fixture.library.countText == "6 channels")
        #expect(!fixture.library.showsNoResults)
    }

    @Test func theCountSaysOneChannelInTheSingular() throws {
        let fixture = try LibraryFixture()
        fixture.library.setSearchText("cnn")
        #expect(fixture.library.countText == "1 channel")
    }

    @Test func theCountIsZeroAndNoResultsShowWhenNothingMatches() throws {
        let fixture = try LibraryFixture()
        fixture.library.setSearchText("no such channel")
        #expect(fixture.library.countText == "0 channels")
        #expect(fixture.library.showsNoResults)
        #expect(ChannelLibrary.noResultsText == "No channels match these filters.")
    }

    @Test(arguments: [("en_US", "2,928 channels"), ("de_DE", "2.928 channels")])
    func theCountUsesTheLocalesDigitGrouping(identifier: String, expected: String) throws {
        let channels = (0..<2_928).map { LibraryFixture.channel("Channel \($0)") }
        let fixture = try LibraryFixture(channels, locale: Locale(identifier: identifier))
        #expect(fixture.library.countText == expected)
    }

    @Test func aGroupMatchesAnyOfAChannelsSemicolonSeparatedGroupsIgnoringCase() throws {
        let fixture = try LibraryFixture()
        let groups = fixture.library.groups
        fixture.library.selectGroup(at: try #require(groups.firstIndex(of: "UK")))
        #expect(fixture.names == ["BBC News", "Sky Sports"], "Sky Sports lists 'uk' in lower case after a space")
        fixture.library.selectGroup(at: try #require(groups.firstIndex(of: "Sports")))
        #expect(fixture.names == ["ESPN", "Sky Sports"])
        fixture.library.selectGroup(at: try #require(groups.firstIndex(of: "Kids")))
        #expect(fixture.names == ["Cartoon Net"])
        fixture.library.selectGroup(at: 0)
        #expect(fixture.names.count == 6, "a channel with no group shows only under All groups")
    }

    @Test func aGroupIsNotMatchedByPartOfAnotherGroupsName() throws {
        let fixture = try LibraryFixture([
            LibraryFixture.channel("A", group: "News"), LibraryFixture.channel("B", group: "Newsreels")])
        fixture.library.selectGroup(at: try #require(fixture.library.groups.firstIndex(of: "News")))
        #expect(fixture.names == ["A"])
    }

    @Test func aGroupIndexOutsideTheListIsIgnored() throws {
        let fixture = try LibraryFixture()
        fixture.library.selectGroup(at: 99)
        fixture.library.selectGroup(at: -1)
        #expect(fixture.library.selectedGroupIndex == 0)
        #expect(fixture.names.count == 6)
    }

    @Test func aGroupNamedAllGroupsSelectsEverythingLikeTheFirstRow() throws {
        let fixture = try LibraryFixture([
            LibraryFixture.channel("A", group: "All groups"), LibraryFixture.channel("B", group: "Other")])
        // "All groups" appears twice: the fixed first row, and the channel's own group.
        #expect(fixture.library.groups == ["All groups", "All groups", "Other"])
        fixture.library.selectGroup(at: 1)
        #expect(fixture.names == ["A", "B"])
    }

    @Test func theSearchMatchesTheNameIgnoringCase() throws {
        let fixture = try LibraryFixture()
        fixture.library.setSearchText("sPoRtS")
        #expect(fixture.names == ["ESPN", "Sky Sports"], "ESPN matches by its group, Sky Sports by both")
        fixture.library.setSearchText("bbc")
        #expect(fixture.names == ["BBC News"])
    }

    @Test func theSearchAlsoMatchesTheWholeGroupString() throws {
        let fixture = try LibraryFixture()
        fixture.library.setSearchText("News;US")
        #expect(fixture.names == ["CNN"], "the group text is searched as one string, `;` included")
        fixture.library.setSearchText("kid")
        #expect(fixture.names == ["Cartoon Net"])
    }

    @Test func theSearchIsTrimmedAndBlankMeansNoSearch() throws {
        let fixture = try LibraryFixture()
        fixture.library.setSearchText("  cnn \t")
        #expect(fixture.names == ["CNN"])
        fixture.library.setSearchText("   ")
        #expect(fixture.names.count == 6)
        #expect(fixture.library.searchText == "   ", "the box keeps what was typed")
    }

    @Test func theFiltersCombine() throws {
        let fixture = try LibraryFixture()
        fixture.library.selectGroup(at: try #require(fixture.library.groups.firstIndex(of: "US")))
        fixture.library.setSearchText("n")
        #expect(fixture.names == ["CNN", "ESPN"])
        fixture.library.setSearchText("espn")
        #expect(fixture.names == ["ESPN"])
        fixture.library.setSearchText("bbc")
        #expect(fixture.names == [])
        #expect(fixture.library.showsNoResults)
    }

    @Test func favoritesOnlyShowsTheFavoritesAndNothingForNoFavorites() throws {
        let fixture = try LibraryFixture()
        fixture.library.setFavoritesOnly(true)
        #expect(fixture.names == [])
        #expect(fixture.library.countText == "0 channels")
        fixture.library.setFavoritesOnly(false)

        fixture.select("CNN")
        #expect(fixture.library.toggleFavorite() == .added)
        fixture.library.setFavoritesOnly(true)
        #expect(fixture.names == ["CNN"])
        #expect(fixture.library.countText == "1 channel")
    }

    @Test func loadingACatalogResetsTheGroupTheSearchAndTheSelectionButNotFavoritesOnly() throws {
        let fixture = try LibraryFixture()
        fixture.select("CNN")
        fixture.library.setFavoritesOnly(true)
        fixture.library.selectGroup(at: 2)
        fixture.library.setSearchText("n")
        let revision = fixture.library.catalogRevision

        fixture.library.load(channels: [LibraryFixture.channel("Fresh", group: "New")])
        #expect(fixture.library.groups == ["All groups", "New"])
        #expect(fixture.library.selectedGroupIndex == 0)
        #expect(fixture.library.searchText == "")
        #expect(fixture.library.selectedChannel == nil)
        #expect(fixture.library.selectedRow == nil)
        #expect(fixture.library.favoritesOnly, "the checkbox keeps its setting")
        #expect(fixture.library.catalogRevision > revision)
        #expect(!fixture.library.favoriteButton.isEnabled)
        #expect(fixture.names == [], "favorites only is still on and Fresh is no favorite")
    }

    @Test func loadingACatalogReloadsTheFavoritesFromDisk() throws {
        let fixture = try LibraryFixture()
        fixture.library.setFavoritesOnly(true)
        #expect(fixture.names == [])

        // Another copy of the app saves a favorite; the next load picks it up.
        let other = FavoritesStore(fileURL: fixture.favoritesURL)
        #expect(other.setFavorite(fixture.channel("ESPN"), true))
        #expect(fixture.names == [], "nothing changes until a load")
        fixture.library.load(channels: LibraryFixture.sampleChannels)
        #expect(fixture.names == ["ESPN"])
    }

    @Test func aChangeOfFilterBumpsTheRowsAndAnUnchangedResultDoesNot() throws {
        let fixture = try LibraryFixture()
        let rows = fixture.library.rowsRevision
        let scroll = fixture.library.scrollResetRevision

        fixture.library.setSearchText("cnn")
        #expect(fixture.library.rowsRevision == rows + 1)
        #expect(fixture.library.scrollResetRevision == scroll + 1, "a new filter scrolls the list back to the top")

        fixture.library.setSearchText("cnn ")
        #expect(fixture.library.rowsRevision == rows + 1, "trimming leaves the same channels")
        #expect(fixture.library.scrollResetRevision == scroll + 1)

        fixture.library.setSearchText("cnn ")
        fixture.library.setFavoritesOnly(false)
        fixture.library.selectGroup(at: 0)
        #expect(fixture.library.rowsRevision == rows + 1, "setting what is already set does nothing")
    }

    @Test func theRowsSnapshotKeepsItsContentWhenTheLibraryMoves() throws {
        let fixture = try LibraryFixture()
        let before = fixture.library.rows
        fixture.library.setSearchText("cnn")
        #expect(before.count == 6)
        #expect(before[1].name == "CNN")
        #expect(fixture.library.rows.count == 1)
        #expect(fixture.library.rows[0].name == "CNN")
    }
}

/// Which channel to play, and when.
@Suite struct ChannelLibrarySelectionTests {
    @Test func selectingAChannelThePlayerIsNotOnPlaysIt() throws {
        let fixture = try LibraryFixture()
        let played = fixture.select("CNN")
        #expect(played?.name == "CNN")
        #expect(fixture.library.selectedChannel?.name == "CNN")
        #expect(fixture.library.selectedRow == 1)
    }

    @Test func selectingTheChannelThePlayerIsAlreadyOnPlaysNothing() throws {
        let fixture = try LibraryFixture()
        let cnn = fixture.channel("CNN")
        #expect(fixture.select("CNN", active: cnn) == nil)
        #expect(fixture.library.selectedChannel == cnn, "it is still selected")
    }

    @Test func selectingWhatIsAlreadySelectedChangesNothing() throws {
        let fixture = try LibraryFixture()
        fixture.select("CNN")
        #expect(fixture.select("CNN") == nil, "WPF raises no selection change; the click rule handles this")
    }

    @Test func clearingTheSelectionPlaysNothing() throws {
        let fixture = try LibraryFixture()
        fixture.select("CNN")
        #expect(fixture.library.select(nil) { _ in false } == nil)
        #expect(fixture.library.selectedChannel == nil)
        #expect(fixture.library.selectedRow == nil)
    }

    @Test func aChannelTheFiltersHideCannotBeSelected() throws {
        let fixture = try LibraryFixture()
        fixture.library.setSearchText("cnn")
        #expect(fixture.select("ESPN") == nil)
        #expect(fixture.library.selectedChannel == nil)
    }

    @Test func pressingTheSelectedRowAgainPlaysItUnlessThePlayerIsOnIt() throws {
        let fixture = try LibraryFixture()
        let cnn = fixture.channel("CNN")
        fixture.select("CNN", active: cnn)
        #expect(fixture.library.pressSelected(cnn) { _ in true } == nil, "still playing or connecting")
        #expect(fixture.library.pressSelected(cnn) { _ in false } == cnn, "an error or the end cleared the active channel")
    }

    @Test func pressingAnotherRowIsLeftToTheSelectionChange() throws {
        let fixture = try LibraryFixture()
        fixture.select("CNN")
        #expect(fixture.library.pressSelected(fixture.channel("ESPN")) { _ in false } == nil)
    }

    @Test func pressingWithNothingSelectedPlaysNothing() throws {
        let fixture = try LibraryFixture()
        #expect(fixture.library.pressSelected(fixture.channel("CNN")) { _ in false } == nil)
    }

    @Test func enterPlaysTheSelectedChannelUnlessThePlayerIsOnIt() throws {
        let fixture = try LibraryFixture()
        #expect(fixture.library.activateSelection { _ in false } == nil, "nothing is selected")
        let cnn = fixture.channel("CNN")
        fixture.select("CNN", active: cnn)
        #expect(fixture.library.activateSelection { $0 == cnn } == nil)
        #expect(fixture.library.activateSelection { _ in false } == cnn)
    }

    @Test func aFilterThatHidesTheSelectionDeselectsItWithoutPlayingAnything() throws {
        let fixture = try LibraryFixture()
        fixture.select("CNN")
        fixture.library.setSearchText("espn")
        #expect(fixture.library.selectedChannel == nil)
        #expect(fixture.library.selectedRow == nil)
        #expect(!fixture.library.favoriteButton.isEnabled)

        // Showing it again does not bring the selection back.
        fixture.library.setSearchText("")
        #expect(fixture.library.selectedChannel == nil)
    }

    @Test func aFilterThatKeepsTheSelectionMovesItsRow() throws {
        let fixture = try LibraryFixture()
        fixture.select("ESPN")
        #expect(fixture.library.selectedRow == 2)
        fixture.library.selectGroup(at: try #require(fixture.library.groups.firstIndex(of: "US")))
        #expect(fixture.names == ["CNN", "ESPN"])
        #expect(fixture.library.selectedChannel?.name == "ESPN")
        #expect(fixture.library.selectedRow == 1)
    }

    @Test func aCatalogLoadDoesNotKeepTheSelection() throws {
        let fixture = try LibraryFixture()
        fixture.select("CNN")
        fixture.library.load(channels: LibraryFixture.sampleChannels)
        #expect(fixture.library.selectedChannel == nil)
        #expect(fixture.library.selectedRow == nil)
    }

    @Test func aCatalogLoadThatKeepsTheSameChannelsStillDeselects() throws {
        // `ChannelList.SelectedIndex = -1` runs on every load, whatever the new channels are.
        let fixture = try LibraryFixture()
        fixture.select("CNN")
        fixture.library.load(ChannelCatalog(channels: LibraryFixture.sampleChannels, locale: LibraryFixture.english))
        #expect(fixture.library.selectedChannel == nil)
    }
}

/// The star button.
@Suite struct ChannelLibraryFavoriteTests {
    @Test func theButtonIsDisabledWithoutASelection() throws {
        let fixture = try LibraryFixture()
        let button = fixture.library.favoriteButton
        #expect(!button.isEnabled)
        #expect(button.symbol == "\u{2606}")
        #expect(button.actionLabel == "Add to favorites")
        #expect(fixture.library.toggleFavorite() == nil)
    }

    @Test func theButtonOffersToAddAChannelThatIsNoFavorite() throws {
        let fixture = try LibraryFixture()
        fixture.select("CNN")
        #expect(fixture.library.favoriteButton == FavoriteButtonState(isEnabled: true, isFavorite: false))
        #expect(fixture.library.favoriteButton.symbol == "\u{2606}")
        #expect(fixture.library.favoriteButton.actionLabel == "Add to favorites")
    }

    @Test func addingAFavoriteSavesItAndTurnsTheStarOn() throws {
        let fixture = try LibraryFixture()
        fixture.select("CNN")
        let outcome = fixture.library.toggleFavorite()
        #expect(outcome == .added)
        #expect(outcome?.statusText == "Added to favorites.")
        #expect(fixture.library.favoriteButton == FavoriteButtonState(isEnabled: true, isFavorite: true))
        #expect(fixture.library.favoriteButton.symbol == "\u{2605}")
        #expect(fixture.library.favoriteButton.actionLabel == "Remove from favorites")
        #expect(FavoritesStore(fileURL: fixture.favoritesURL).isFavorite(fixture.channel("CNN")))
    }

    @Test func removingAFavoriteSavesItAndKeepsTheSelection() throws {
        let fixture = try LibraryFixture()
        fixture.select("CNN")
        _ = fixture.library.toggleFavorite()
        let outcome = fixture.library.toggleFavorite()
        #expect(outcome == .removed)
        #expect(outcome?.statusText == "Removed from favorites.")
        #expect(fixture.library.selectedChannel?.name == "CNN")
        #expect(!fixture.library.favoriteButton.isFavorite)
        #expect(!FavoritesStore(fileURL: fixture.favoritesURL).isFavorite(fixture.channel("CNN")))
    }

    @Test func removingAFavoriteWhileFavoritesOnlyIsOnHidesAndDeselectsIt() throws {
        let fixture = try LibraryFixture()
        fixture.select("CNN")
        _ = fixture.library.toggleFavorite()
        fixture.select("ESPN")
        _ = fixture.library.toggleFavorite()
        fixture.library.setFavoritesOnly(true)
        #expect(fixture.names == ["CNN", "ESPN"])
        fixture.select("CNN")
        let scroll = fixture.library.scrollResetRevision
        let rows = fixture.library.rowsRevision

        #expect(fixture.library.toggleFavorite() == .removed)
        #expect(fixture.names == ["ESPN"])
        #expect(fixture.library.selectedChannel == nil)
        #expect(fixture.library.selectedRow == nil)
        #expect(!fixture.library.favoriteButton.isEnabled)
        #expect(fixture.library.rowsRevision == rows + 1, "the list reloads")
        #expect(fixture.library.scrollResetRevision == scroll, "but keeps its scroll position")
    }

    @Test func addingAFavoriteLeavesTheListAlone() throws {
        let fixture = try LibraryFixture()
        fixture.select("CNN")
        let rows = fixture.library.rowsRevision
        _ = fixture.library.toggleFavorite()
        #expect(fixture.library.rowsRevision == rows)
        #expect(fixture.names.count == 6)
    }

    @Test func aFavoriteThatCouldNotBeSavedChangesNothing() throws {
        // The favorites file's folder is a plain file, so nothing can be written there.
        let folder = try TemporaryDirectory()
        try folder.write("not a folder", to: "blocked")
        let store = FavoritesStore(fileURL: folder.file("blocked/favorites.json"))
        var library = ChannelLibrary(favorites: store, locale: LibraryFixture.english)
        library.load(channels: LibraryFixture.sampleChannels)
        let cnn = LibraryFixture.sampleChannels[1]
        _ = library.select(cnn) { _ in false }

        let outcome = library.toggleFavorite()
        #expect(outcome == .notSaved)
        #expect(outcome?.statusText == "Favorites could not be saved locally.")
        #expect(!library.favoriteButton.isFavorite)
        #expect(library.selectedChannel == cnn)
    }

    @Test func aFavoritesFileThatCannotBeReadIsAFailedToggle() throws {
        let folder = try TemporaryDirectory()
        let fileURL = folder.file("favorites.json")
        let saved = FavoritesStore(fileURL: fileURL)
        #expect(saved.setFavorite(LibraryFixture.sampleChannels[0], true))
        let before = try Data(contentsOf: fileURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: fileURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path) }

        var library = ChannelLibrary(favorites: FavoritesStore(fileURL: fileURL), locale: LibraryFixture.english)
        library.load(channels: LibraryFixture.sampleChannels)
        let cnn = LibraryFixture.sampleChannels[1]
        _ = library.select(cnn) { _ in false }

        let outcome = library.toggleFavorite()
        #expect(outcome == .notSaved)
        #expect(outcome?.statusText == "Favorites could not be saved locally.")
        #expect(!library.favoriteButton.isFavorite)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        #expect(try Data(contentsOf: fileURL) == before)
    }
}
