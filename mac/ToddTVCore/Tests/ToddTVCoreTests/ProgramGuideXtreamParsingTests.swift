import Foundation
import Testing
@testable import ToddTVCore

@Suite struct ProgramGuideXtreamParsingTests {
    private func parse(_ json: String, now: Date = guideNow) throws -> [ProgramListing] {
        XtreamShortGuide.parse(try JSONValue.parse(json), now: now)
    }

    private func item(
        title: String = "\"Show\"", start: String, stop: String
    ) -> String {
        "{\"title\": \(title), \(start), \(stop)}"
    }

    // MARK: Titles

    @Test("Titles decode like .NET DecodeTitle", arguments: GuideGolden.titles)
    func titleMatchesDotNet(_ testCase: GuideTitleCase) {
        #expect(XtreamShortGuide.decodeTitle(testCase.input) == testCase.expected)
    }

    // MARK: Whole responses

    @Test func parsesTheRealisticFixture() throws {
        let data = try guideFixture("guide-xtream-short-epg.json")
        let listings = XtreamShortGuide.parse(try JSONValue.parse(data), now: guideNow)
        #expect(listings.map(\.title) == ["Midday News", "Evening News", "Weather Outlook"])
        #expect(listings[0].start == Date(timeIntervalSince1970: 1_736_940_600))
        #expect(listings[0].stop == Date(timeIntervalSince1970: 1_736_944_200))
        // The third has no Unix times; its ISO text carries an offset, so it is used.
        #expect(listings[2].start == Date(timeIntervalSince1970: 1_736_946_000))
        #expect(listings[2].stop == Date(timeIntervalSince1970: 1_736_946_900))
    }

    @Test func rootAndListingsMustHaveTheRightShape() throws {
        #expect(try parse("[]").isEmpty)
        #expect(try parse("\"text\"").isEmpty)
        #expect(try parse("{}").isEmpty)
        #expect(try parse("{\"epg_listings\": {}}").isEmpty)
        #expect(try parse("{\"epg_listings\": null}").isEmpty)
        #expect(try parse("{\"epg_listings\": []}").isEmpty)
    }

    @Test func nonObjectItemsAreSkipped() throws {
        let valid = item(start: "\"start_timestamp\": 1736942000", stop: "\"stop_timestamp\": 1736943000")
        let listings = try parse("{\"epg_listings\": [1, null, \"x\", [], \(valid)]}")
        #expect(listings.map(\.title) == ["Show"])
    }

    // MARK: Times

    @Test func unixTimesMayBeNumbersOrIntegerStrings() throws {
        let listings = try parse("""
        {"epg_listings": [
          \(item(title: "\"A\"", start: "\"start_timestamp\": 1736942000", stop: "\"stop_timestamp\": 1736943000")),
          \(item(title: "\"B\"", start: "\"start_timestamp\": \"1736943000\"", stop: "\"stop_timestamp\": \" +1736944000 \"")),
          \(item(title: "\"C\"", start: "\"start_timestamp\": 1736944000", stop: "\"stop_timestamp\": \"1736945000\""))
        ]}
        """)
        #expect(listings.map(\.title) == ["A", "B", "C"])
        #expect(listings[1].stop == Date(timeIntervalSince1970: 1_736_944_000))
    }

    @Test func unusableUnixTimesFallBackToTextWithAnOffset() throws {
        let listings = try parse("""
        {"epg_listings": [
          {"title": "Text", "start_timestamp": "soon", "start": "2025-01-15T11:00:00Z",
           "stop_timestamp": 1.5, "end": "2025-01-15 13:00:00 +01:00"},
          {"title": "Boolean", "start_timestamp": true, "start": "2025-01-15T11:00:00Z",
           "stop_timestamp": null, "end": "2025-01-15T13:00:00+0000"},
          {"title": "OutOfRange", "start_timestamp": 99999999999999, "start": "2025-01-15T11:00:00Z",
           "stop_timestamp": -99999999999999, "end": "2025-01-15T13:00:00Z"}
        ]}
        """)
        #expect(Set(listings.map(\.title)) == ["Text", "Boolean", "OutOfRange"])
        let text = try #require(listings.first { $0.title == "Text" })
        #expect(text.start == Date(timeIntervalSince1970: 1_736_938_800))
        #expect(text.stop == Date(timeIntervalSince1970: 1_736_942_400))
    }

    @Test func windowsFallbackDateShapesAreRead() throws {
        // Shapes .NET's DateTimeOffset.TryParse reads beyond ISO 8601, each with an explicit offset.
        let listings = try parse("""
        {"epg_listings": [
          {"title": "Named", "start": "15 Jan 2025 11:00:00 +0100", "end": "15 Jan 2025 13:00:00 +0100"},
          {"title": "Slashed", "start": "1/15/2025 10:00:00 AM +00:00", "end": "1/15/2025 12:00:00 PM +00:00"},
          {"title": "TwelveHour", "start": "2025-01-15 11:00:00 AM +0100", "end": "2025-01-15 1:00:00 PM +01:00"}
        ]}
        """)
        #expect(listings.map(\.title).sorted() == ["Named", "Slashed", "TwelveHour"])
        let named = try #require(listings.first { $0.title == "Named" })
        #expect(named.start == Date(timeIntervalSince1970: 1_736_935_200))
        #expect(named.stop == Date(timeIntervalSince1970: 1_736_942_400))
        let slashed = try #require(listings.first { $0.title == "Slashed" })
        #expect(slashed.start == Date(timeIntervalSince1970: 1_736_935_200))
        #expect(slashed.stop == Date(timeIntervalSince1970: 1_736_942_400))
        let twelveHour = try #require(listings.first { $0.title == "TwelveHour" })
        #expect(twelveHour.start == Date(timeIntervalSince1970: 1_736_935_200))
        #expect(twelveHour.stop == Date(timeIntervalSince1970: 1_736_942_400))
    }

    @Test func textTimesWithoutAnOffsetAreRejected() throws {
        // Servers usually send "yyyy-MM-dd HH:mm:ss" in their own time zone, which is ambiguous.
        let listings = try parse("""
        {"epg_listings": [
          {"title": "Local", "start": "2025-01-15 11:00:00", "end": "2025-01-15 13:00:00"},
          {"title": "HalfLocal", "start_timestamp": 1736942000, "end": "2025-01-15 13:00:00"}
        ]}
        """)
        #expect(listings.isEmpty)
    }

    @Test func emptyAndBackwardsListingsAreDropped() throws {
        let now = Int64(guideNow.timeIntervalSince1970)
        func entry(_ title: String, _ start: Int64, _ stop: Int64) -> String {
            "{\"title\": \"\(title)\", \"start_timestamp\": \(start), \"stop_timestamp\": \(stop)}"
        }
        let listings = try parse("""
        {"epg_listings": [
          \(entry("ZeroLength", now, now)),
          \(entry("Backwards", now + 100, now)),
          \(entry("OneSecond", now, now + 1))
        ]}
        """)
        #expect(listings.map(\.title) == ["OneSecond"])
    }

    @Test func windowEdgesAreExclusive() throws {
        let now = Int64(guideNow.timeIntervalSince1970)
        func entry(_ title: String, _ start: Int64, _ stop: Int64) -> String {
            "{\"title\": \"\(title)\", \"start_timestamp\": \(start), \"stop_timestamp\": \(stop)}"
        }
        let listings = try parse("""
        {"epg_listings": [
          \(entry("StopsAtWindowStart", now - 50_000, now - 43_200)),
          \(entry("StopsJustAfterWindowStart", now - 50_000, now - 43_199)),
          \(entry("StartsAtWindowEnd", now + 172_800, now + 180_000)),
          \(entry("StartsJustBeforeWindowEnd", now + 172_799, now + 180_000))
        ]}
        """)
        #expect(listings.map(\.title) == ["StopsJustAfterWindowStart", "StartsJustBeforeWindowEnd"])
    }

    // MARK: Titles inside responses

    @Test func titleMustBeANonEmptyStringOrNumber() throws {
        let times = "\"start_timestamp\": 1736942000, \"stop_timestamp\": 1736943000"
        let listings = try parse("""
        {"epg_listings": [
          {"title": 12345, \(times)},
          {"title": true, \(times)},
          {"title": null, \(times)},
          {"title": "", \(times)},
          {"title": "   ", \(times)},
          {"title": {"a": 1}, \(times)},
          {\(times)}
        ]}
        """)
        #expect(listings.map(\.title) == ["12345"])
    }

    @Test func titlesAreTrimmedAndBase64IsDecoded() throws {
        let times = "\"start_timestamp\": 1736942000, \"stop_timestamp\": 1736943000"
        let listings = try parse("""
        {"epg_listings": [
          {"title": "  Padded  ", \(times)},
          {"title": " VGhlIE5ld3M= ", "start_timestamp": 1736943000, "stop_timestamp": 1736944000}
        ]}
        """)
        #expect(listings.map(\.title) == ["Padded", "The News"])
    }

    // MARK: Order

    @Test func resultsAreOrderedAndDeduplicated() throws {
        let listings = try parse("""
        {"epg_listings": [
          {"title": "Late", "start_timestamp": 1736945000, "stop_timestamp": 1736946000},
          {"title": "Dup", "start_timestamp": 1736942000, "stop_timestamp": 1736943000},
          {"title": "Dup", "start_timestamp": 1736942000, "stop_timestamp": 1736943000},
          {"title": "dup", "start_timestamp": 1736942000, "stop_timestamp": 1736943000},
          {"title": "Early", "start_timestamp": 1736941000, "stop_timestamp": 1736942000}
        ]}
        """)
        // "dup" differs from "Dup" by case, so it is kept (the key is exact), and sorts with it.
        #expect(listings.map(\.title) == ["Early", "Dup", "dup", "Late"])
    }
}
