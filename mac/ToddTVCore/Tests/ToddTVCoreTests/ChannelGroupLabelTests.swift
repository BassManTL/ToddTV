import Testing
@testable import ToddTVCore

@Suite struct ChannelGroupLabelTests {
    @Test func aSingleGroupIsShownAsIs() {
        #expect(ChannelGroupLabel.text(for: "News") == "News")
    }

    @Test func severalGroupsAreJoinedWithADot() {
        #expect(ChannelGroupLabel.text(for: "Comedy;Animation") == "Comedy · Animation")
        #expect(ChannelGroupLabel.text(for: "News;Kids;Sports") == "News · Kids · Sports")
    }

    @Test func blanksAndEmptyPiecesAreDropped() {
        #expect(ChannelGroupLabel.text(for: " sports ;; uk ;") == "sports · uk")
    }

    @Test func noGroupReadsUngrouped() {
        #expect(ChannelGroupLabel.text(for: "") == "Ungrouped")
        #expect(ChannelGroupLabel.text(for: "  ") == "Ungrouped")
        #expect(ChannelGroupLabel.text(for: ";") == "Ungrouped")
    }
}

@Suite struct ChannelGroupDisplayTests {
    private let english = ["All groups", "eng -- Animation", "eng -- Comedy", "eng -- Movies", "eng -- Uncategorized"]

    @Test func oneSharedPrefixIsLeftOut() {
        let display = ChannelGroupDisplay(groups: english)
        #expect(display.droppedPrefix == "eng -- ")
        #expect(display.name(of: "eng -- Movies") == "Movies")
        #expect(display.name(of: "eng -- Uncategorized") == "Uncategorized")
        #expect(display.name(of: "All groups") == "All groups")
    }

    @Test func aRowsGroupsAreEachShortened() {
        let display = ChannelGroupDisplay(groups: english + ["eng -- Entertainment", "eng -- Family"])
        #expect(display.label(for: "eng -- Entertainment;eng -- Family") == "Entertainment · Family")
        #expect(display.label(for: " eng -- Movies ;; ") == "Movies")
        #expect(display.label(for: "") == "Ungrouped")
    }

    @Test func twoPrefixesKeepEveryNameWhole() {
        let display = ChannelGroupDisplay(groups: ["eng -- Movies", "fra -- Films", "fra -- Movies"])
        #expect(display == .whole)
        #expect(display.name(of: "eng -- Movies") == "eng -- Movies")
        #expect(display.label(for: "eng -- Movies;fra -- Films") == "eng -- Movies · fra -- Films")
    }

    @Test func groupsWithoutThePrefixShowAsTheyAre() {
        // An account's categories beside one playlist.
        let display = ChannelGroupDisplay(groups: ["News", "Sports", "Uncategorized", "eng -- Comedy"])
        #expect(display.droppedPrefix == "eng -- ")
        #expect(display.name(of: "News") == "News")
        #expect(display.name(of: "Uncategorized") == "Uncategorized")
        #expect(display.name(of: "eng -- Comedy") == "Comedy")
    }

    @Test func aShortNameThatIsAnotherGroupsNameKeepsItsPrefix() {
        let display = ChannelGroupDisplay(groups: ["News", "eng -- news", "eng -- Comedy"])
        #expect(display.name(of: "eng -- news") == "eng -- news")
        #expect(display.name(of: "eng -- Comedy") == "Comedy")
        #expect(display.label(for: "eng -- news;eng -- Comedy") == "eng -- news · Comedy")
    }

    @Test func aCatalogWithoutPrefixesShowsNamesWhole() {
        #expect(ChannelGroupDisplay(groups: ["All groups", "News", "Sports"]) == .whole)
        #expect(ChannelGroupDisplay(groups: []) == .whole)
        #expect(ChannelGroupDisplay.whole.label(for: "Comedy;Animation") == ChannelGroupLabel.text(for: "Comedy;Animation"))
    }

    @Test(arguments: [
        ("eng -- Movies", "eng -- "),
        ("My List -- Kids -- Cartoons", "My List -- "),
        (" -- Movies", nil),
        ("  -- Movies", nil),
        ("eng -- ", nil),
        ("eng--Movies", nil),
        ("Movies", nil),
        ("Label \u{2014} Group", nil),
    ] as [(String, String?)])
    func thePrefixIsTheTextBeforeTheFirstSeparator(group: String, prefix: String?) {
        #expect(ChannelGroupDisplay.prefix(of: group) == prefix)
    }

    @Test func aPrefixMatchesThePlaylistNameExactly() {
        // The same names as HTTPPlaylistSource gives them.
        let group = HTTPPlaylistSource.prefixGroups("Kids;", with: "eng")
        let display = ChannelGroupDisplay(groups: [group])
        #expect(display.name(of: group) == "Kids")
        let empty = HTTPPlaylistSource.prefixGroups("", with: "eng")
        #expect(ChannelGroupDisplay(groups: [empty, group]).name(of: empty) == "Uncategorized")
    }
}
