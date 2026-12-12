import Foundation
import Testing
@testable import ToddTVCore

@Suite struct ProgramGuideOrderingTests {
    private func listing(_ title: String, _ start: Double, _ stop: Double) -> ProgramListing {
        ProgramListing(
            title: title, start: Date(timeIntervalSince1970: start), stop: Date(timeIntervalSince1970: stop))
    }

    private func titles(_ listings: [ProgramListing]) -> [String] { listings.map(\.title) }

    @Test func ordersByStartThenStopThenTitle() {
        let result = [
            listing("late", 300, 400),
            listing("b", 100, 200),
            listing("a", 100, 250),
            listing("c", 100, 200),
            listing("early", 50, 60),
        ].orderedAndDeduplicated()
        #expect(titles(result) == ["early", "b", "c", "a", "late"])
    }

    @Test func titlesCompareIgnoringCase() {
        let result = [
            listing("banana", 100, 200),
            listing("Apple", 100, 200),
            listing("cherry", 100, 200),
            listing("Date", 100, 200),
        ].orderedAndDeduplicated()
        // Ordinal order would put the capitals first.
        #expect(titles(result) == ["Apple", "banana", "cherry", "Date"])
    }

    @Test func onlyExactDuplicatesAreDropped() {
        let result = [
            listing("Show", 100, 200),
            listing("Show", 100, 200),
            listing("show", 100, 200),
            listing("Show", 100, 201),
            listing("Show", 101, 200),
            listing("Show ", 100, 200),
        ].orderedAndDeduplicated()
        #expect(result.count == 5)
        #expect(result.filter { $0.title == "Show" }.count == 3)
    }

    @Test func titlesThatDifferOnlyByCaseKeepTheirListedOrder() {
        let result = [
            listing("dup", 100, 200),
            listing("DUP", 100, 200),
            listing("Dup", 100, 200),
        ].orderedAndDeduplicated()
        // Equal when case is ignored, so the sort is stable and keeps them as listed.
        #expect(titles(result) == ["dup", "DUP", "Dup"])
    }

    @Test func emptyInputGivesEmptyOutput() {
        #expect([ProgramListing]().orderedAndDeduplicated().isEmpty)
    }
}
