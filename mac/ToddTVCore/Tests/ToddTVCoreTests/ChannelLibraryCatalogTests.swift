import Foundation
import Testing
@testable import ToddTVCore

@Suite struct ChannelLibraryCatalogTests {
    private func catalog(_ groups: [String], locale: Locale = LibraryFixture.english) -> ChannelCatalog {
        ChannelCatalog(channels: groups.map { LibraryFixture.channel("c", group: $0) }, locale: locale)
    }

    @Test func theGroupListStartsWithAllGroupsThenEachGroupOnce() {
        let catalog = ChannelCatalog(channels: LibraryFixture.sampleChannels, locale: LibraryFixture.english)
        #expect(catalog.groups == ["All groups", "Kids", "News", "Sports", "UK", "US"])
    }

    @Test func aGroupKeepsTheSpellingItFirstAppearedWith() {
        // "sports" and "uk" repeat "Sports" and "UK" in other case; the first spelling names the row.
        #expect(catalog(["sports;Uk", "Sports;UK", "SPORTS"]).groups == ["All groups", "sports", "Uk"])
    }

    @Test func groupsAreSortedIgnoringCase() {
        #expect(catalog(["banana", "Cherry", "apple", "Banana2"]).groups == ["All groups", "apple", "banana", "Banana2", "Cherry"])
    }

    @Test func theSortFollowsTheLocale() {
        let groups = ["Zebra", "\u{C4}rlig", "Apple"]
        #expect(catalog(groups, locale: Locale(identifier: "en_US")).groups == ["All groups", "Apple", "\u{C4}rlig", "Zebra"])
        #expect(catalog(groups, locale: Locale(identifier: "sv_SE")).groups == ["All groups", "Apple", "Zebra", "\u{C4}rlig"])
    }

    @Test func groupPartsAreTrimmedAndEmptyPartsAreDropped() {
        #expect(catalog(["  News ;; ; Sport  ;", "", "   "]).groups == ["All groups", "News", "Sport"])
    }

    @Test func aCatalogWithoutGroupsHasOnlyAllGroups() {
        #expect(catalog(["", ";"]).groups == ["All groups"])
        #expect(ChannelCatalog.empty.groups == ["All groups"])
    }

    @Test func groupsThatDifferOnlyInCaseAreTheSameGroup() {
        #expect(catalog(["Kids", "KIDS", "kids"]).groups == ["All groups", "Kids"])
    }

    @Test func aThirtyThousandChannelCatalogIsIndexedAndFilteredQuickly() throws {
        let channels = (0..<30_000).map {
            LibraryFixture.channel("Channel \($0)", group: "Group \($0 % 300);Mixed \($0 % 7)")
        }
        let fixture = try LibraryFixture(nil)

        let started = ContinuousClock.now
        let catalog = ChannelCatalog(channels: channels, locale: LibraryFixture.english)
        fixture.library.load(catalog)
        #expect(fixture.library.visibleCount == 30_000)
        #expect(fixture.library.countText == "30,000 channels")
        #expect(catalog.groups.count == 1 + 300 + 7)

        fixture.library.setSearchText("channel 29")
        #expect(fixture.library.visibleCount == 1_111, "Channel 29, 290-299, 2900-2999 and 29000-29999")
        fixture.library.setSearchText("")
        fixture.library.selectGroup(at: catalog.groups.firstIndex(of: "Mixed 3")!)
        #expect(fixture.library.visibleCount == 4_286)
        #expect(ContinuousClock.now - started < .seconds(10))
    }
}
