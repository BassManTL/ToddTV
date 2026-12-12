import Foundation
import os
import Testing
@testable import ToddTVCore

@Suite struct ProgramGuideXMLTVReaderTests {
    private func read(
        _ data: Data,
        needed: Set<String>,
        now: Date = guideNow,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) throws -> [String: [ProgramListing]] {
        let directory = try GuideTempDirectory()
        defer { directory.remove() }
        let file = try directory.file("guide.xml", data)
        return try XMLTVReader.read(file: file, neededChannelIDs: needed, now: now, isCancelled: isCancelled)
    }

    private func read(_ xml: String, needed: Set<String> = ["a"]) throws -> [ProgramListing] {
        try read(Data(xml.utf8), needed: needed)["a"] ?? []
    }

    private func at(_ hour: Int, _ minute: Int = 0) -> Date {
        // 2025-01-15 at hour:minute UTC.
        Date(timeIntervalSince1970: 1_736_899_200 + TimeInterval(hour * 3600 + minute * 60))
    }

    // MARK: The fixture

    @Test func keepsOnlyTheWantedChannelsInsideTheWindow() throws {
        let result = try read(try guideFixture("guide-sample.xml"), needed: ["news.one"])
        #expect(Set(result.keys) == ["news.one"])
        let news = try #require(result["news.one"])
        #expect(news.map(\.title) == ["Morning Bulletin", "Midday News", "Weather & Traffic"])
        #expect(news[0].start == at(10) && news[0].stop == at(11, 30))
        #expect(news[2].start == at(12, 30) && news[2].stop == at(13))
    }

    @Test func readsEveryOffsetFormAndEveryTitleStyle() throws {
        let result = try read(try guideFixture("guide-sample.xml"), needed: ["sports.two", "movies.three"])
        let sports = try #require(result["sports.two"])
        // -0500 offset; no offset at all (UTC); "+01:00" with a colon.
        #expect(sports.map(\.title) == ["Hockey Night", "Cup <Final> & Trophy", "Soiree du Hockey"])
        #expect(sports[0].start == at(12, 30))
        #expect(sports[1].start == at(13))
        #expect(sports[2].start == at(13))
        // A programme with no title and one with an unreadable start are skipped.
        #expect(try #require(result["movies.three"]).map(\.title) == ["Feature Presentation"])
    }

    @Test func channelsWithoutListingsAreStillPresent() throws {
        let result = try read(try guideFixture("guide-sample.xml"), needed: ["news.one", "nobody"])
        #expect(result["nobody"] == [])
    }

    // MARK: Times

    @Test func everyTimeFormMeansTheSameInstant() throws {
        func entry(_ title: String, start: String) -> String {
            "<programme start=\"\(start)\" stop=\"20250115140000 +0000\" channel=\"a\"><title>\(title)</title></programme>"
        }
        let listings = try read("<tv>" + [
            entry("None", start: "20250115120000"),
            entry("Utc", start: "20250115120000 +0000"),
            entry("Zulu", start: "20250115120000 Z"),
            entry("PlusOne", start: "20250115130000 +0100"),
            entry("PlusOneColon", start: "20250115130000 +01:00"),
            entry("MinusFiveGlued", start: "20250115070000-0500"),
            entry("Padded", start: "  20250115070000   -05:00  "),
        ].joined() + "</tv>")
        #expect(listings.count == 7)
        #expect(listings.allSatisfy { $0.start == at(12) && $0.stop == at(14) })
    }

    @Test func listingsWithBadTimesAreSkipped() throws {
        func entry(_ title: String, _ attributes: String) -> String {
            "<programme \(attributes) channel=\"a\"><title>\(title)</title></programme>"
        }
        let valid = "start=\"20250115120000\" stop=\"20250115130000\""
        let listings = try read("<tv>" + [
            entry("Good", valid),
            entry("NoStart", "stop=\"20250115130000\""),
            entry("NoStop", "start=\"20250115120000\""),
            entry("BadStart", "start=\"tomorrow\" stop=\"20250115130000\""),
            entry("BadStop", "start=\"20250115120000\" stop=\"20250115250000\""),
            entry("BadOffset", "start=\"20250115120000 +2500\" stop=\"20250115130000\""),
            entry("ShortStart", "start=\"2025011512\" stop=\"20250115130000\""),
            entry("StopBeforeStart", "start=\"20250115130000\" stop=\"20250115120000\""),
            entry("StopEqualsStart", "start=\"20250115120000\" stop=\"20250115120000\""),
        ].joined() + "</tv>")
        #expect(listings.map(\.title) == ["Good"])
    }

    @Test func theWindowIsTwelveHoursBackAndFortyEightAhead() throws {
        func entry(_ title: String, start: Date, stop: Date) -> String {
            programme(channel: "a", start: start, stop: stop, title: title)
        }
        let past = guideNow.addingTimeInterval(-12 * 3600)
        let future = guideNow.addingTimeInterval(48 * 3600)
        let listings = try read("<tv>" + [
            entry("EndsAtWindowStart", start: past.addingTimeInterval(-3600), stop: past),
            entry("EndsJustInside", start: past.addingTimeInterval(-3600), stop: past.addingTimeInterval(1)),
            entry("StartsAtWindowEnd", start: future, stop: future.addingTimeInterval(3600)),
            entry("StartsJustInside", start: future.addingTimeInterval(-1), stop: future.addingTimeInterval(3600)),
        ].joined() + "</tv>")
        #expect(listings.map(\.title) == ["EndsJustInside", "StartsJustInside"])
    }

    // MARK: Titles

    @Test func theFirstNonEmptyTitleWins() throws {
        let listings = try read(xmltvDocument([
            programme(channel: "a", start: at(10), stop: at(11), titleMarkup: "<title>First</title><title>Second</title>"),
            programme(channel: "a", start: at(11), stop: at(12), titleMarkup: "<title>   </title><title>Real</title><title>Later</title>"),
            programme(channel: "a", start: at(12), stop: at(13), titleMarkup: "<title/><title></title><title>Third</title>"),
        ].joined()).asString)
        // The C# skips the node after an empty title and would report "Later" for the second one;
        // here an empty title just lets the next one be used.
        #expect(listings.map(\.title) == ["First", "Real", "Third"])
    }

    @Test func programmesWithoutAUsableTitleAreSkipped() throws {
        let listings = try read(xmltvDocument([
            programme(channel: "a", start: at(10), stop: at(11)),
            programme(channel: "a", start: at(11), stop: at(12), titleMarkup: "<title>  </title>"),
            programme(channel: "a", start: at(12), stop: at(13), titleMarkup: "<desc>Description only</desc>"),
            programme(channel: "a", start: at(13), stop: at(14), titleMarkup: "<title><![CDATA[   ]]></title>"),
        ].joined()).asString)
        #expect(listings.isEmpty)
    }

    @Test func titlesAreTrimmedAndDecoded() throws {
        let listings = try read(xmltvDocument([
            programme(channel: "a", start: at(10), stop: at(11), titleMarkup: "<title>\n   Spaced   Out \n</title>"),
            programme(channel: "a", start: at(11), stop: at(12), title: "Fish &amp; Chips &lt;Live&gt; &#169; &#x1F600;"),
            programme(channel: "a", start: at(12), stop: at(13), titleMarkup: "<title><![CDATA[Raw <b> & text]]></title>"),
            programme(channel: "a", start: at(13), stop: at(14), titleMarkup: "<title>Mixed <![CDATA[CDATA]]> text</title>"),
            programme(channel: "a", start: at(14), stop: at(15), title: "Caf\u{E9} \u{65E5}\u{672C}\u{8A9E}"),
        ].joined()).asString)
        #expect(listings.map(\.title) == [
            "Spaced   Out", "Fish & Chips <Live> \u{A9} \u{1F600}", "Raw <b> & text", "Mixed CDATA text", "Caf\u{E9} \u{65E5}\u{672C}\u{8A9E}",
        ])
    }

    @Test func aTitleWithMarkupInsideKeepsItsText() throws {
        // The C# `ReadElementContentAsString` throws here and loses the whole file. Here the text is kept.
        let listings = try read(xmltvDocument([
            programme(channel: "a", start: at(10), stop: at(11), titleMarkup: "<title>Foo <b>bar</b> baz</title>"),
            programme(channel: "a", start: at(11), stop: at(12), title: "After"),
        ].joined()).asString)
        #expect(listings.map(\.title) == ["Foo bar baz", "After"])
    }

    @Test func aTitleCanBeNestedAndElementNamesIgnoreCase() throws {
        let listings = try read("""
        <TV><PROGRAMME start="20250115100000" stop="20250115110000" channel="a"><Wrapper><TITLE>Deep</TITLE></Wrapper></PROGRAMME></TV>
        """)
        #expect(listings.map(\.title) == ["Deep"])
    }

    @Test func prefixedAndDefaultNamespaceElementsMatchByLocalName() throws {
        let listings = try read("""
        <t:tv xmlns:t="urn:x"><t:programme start="20250115100000" stop="20250115110000" channel="a"><t:title>Prefixed</t:title></t:programme></t:tv>
        """)
        #expect(listings.map(\.title) == ["Prefixed"])
        let defaulted = try read("""
        <tv xmlns="urn:x"><programme start="20250115100000" stop="20250115110000" channel="a"><title>Default</title></programme></tv>
        """)
        #expect(defaulted.map(\.title) == ["Default"])
    }

    // MARK: Channels

    @Test func channelIdsMatchExactlyAndProgrammesNeedAChannel() throws {
        let result = try read(xmltvDocument([
            programme(channel: "A", start: at(10), stop: at(11), title: "UpperCaseChannel"),
            programme(channel: "a", start: at(11), stop: at(12), title: "Match"),
            programme(channel: "a ", start: at(12), stop: at(13), title: "TrailingSpace"),
            "<programme start=\"20250115130000\" stop=\"20250115140000\"><title>NoChannel</title></programme>",
        ].joined()), needed: ["a"])
        #expect(try #require(result["a"]).map(\.title) == ["Match"])
    }

    @Test func listingsAreOrderedAndDeduplicatedPerChannel() throws {
        let listings = try read(xmltvDocument([
            programme(channel: "a", start: at(14), stop: at(15), title: "Late"),
            programme(channel: "a", start: at(10), stop: at(11), title: "Dup"),
            programme(channel: "a", start: at(10), stop: at(11), title: "Dup"),
            programme(channel: "a", start: at(10), stop: at(11), title: "Early Tie"),
        ].joined()).asString)
        #expect(listings.map(\.title) == ["Dup", "Early Tie", "Late"])
    }

    // MARK: Bad documents

    @Test func malformedXMLThrows() throws {
        for xml in ["", "   ", "not xml", "<tv><programme>", "<tv></tv><tv></tv>", "<tv><a></b></tv>", "<tv>&undeclared;</tv>"] {
            #expect(throws: GuideLoadError.invalidData, "\(xml.debugDescription)") {
                try read(Data(xml.utf8), needed: ["a"])
            }
        }
    }

    @Test func invalidUTF8Throws() throws {
        var data = Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?><tv><programme start=\"20250115100000\" stop=\"20250115110000\" channel=\"a\"><title>Bad ".utf8)
        data.append(contentsOf: [0xFF, 0xFE])
        data.append(Data("</title></programme></tv>".utf8))
        #expect(throws: GuideLoadError.invalidData) { try read(data, needed: ["a"]) }

        // The same bytes with no declaration are read as UTF-8 and fail the same way.
        var undeclared = Data("<tv><programme start=\"20250115100000\" stop=\"20250115110000\" channel=\"a\"><title>Bad ".utf8)
        undeclared.append(contentsOf: [0xC3])
        undeclared.append(Data("</title></programme></tv>".utf8))
        #expect(throws: GuideLoadError.invalidData) { try read(undeclared, needed: ["a"]) }
    }

    @Test func declaredEncodingsAndByteOrderMarksAreHonoured() throws {
        let body = "<tv><programme start=\"20250115100000\" stop=\"20250115110000\" channel=\"a\"><title>Caf\u{E9}</title></programme></tv>"
        let latin1 = Data("<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?>".utf8) + (body.data(using: .isoLatin1) ?? Data())
        #expect(try read(latin1, needed: ["a"])["a"]?.map(\.title) == ["Caf\u{E9}"])

        let withBOM = Data([0xEF, 0xBB, 0xBF]) + Data(body.utf8)
        #expect(try read(withBOM, needed: ["a"])["a"]?.map(\.title) == ["Caf\u{E9}"])

        let utf16 = Data([0xFF, 0xFE]) + (body.data(using: .utf16LittleEndian) ?? Data())
        #expect(try read(utf16, needed: ["a"])["a"]?.map(\.title) == ["Caf\u{E9}"])
    }

    @Test func aDoctypeNeverTriggersAFetch() throws {
        // The fixture declares `SYSTEM "xmltv.dtd"`; reading it must not try to load that file.
        let directory = try GuideTempDirectory()
        defer { directory.remove() }
        try directory.file("xmltv.dtd", Data("<!ENTITY secret \"LEAKED\">".utf8))
        let xml = "<!DOCTYPE tv SYSTEM \"xmltv.dtd\"><tv><programme start=\"20250115100000\" stop=\"20250115110000\" channel=\"a\"><title>&secret;</title></programme></tv>"
        let file = try directory.file("guide.xml", Data(xml.utf8))
        // Whether an undefined entity is an error or empty is the parser's business; it is never "LEAKED".
        let result = try? XMLTVReader.read(file: file, neededChannelIDs: ["a"], now: guideNow, isCancelled: { false })
        #expect(result?["a"]?.first?.title != "LEAKED")
    }

    // MARK: Cancellation

    @Test func cancellationStopsAHugeDocument() throws {
        let body = (0..<3000).map {
            programme(channel: "a", start: at(10), stop: at(11), title: "Show \($0)")
        }.joined()
        let data = xmltvDocument(body)
        #expect(throws: CancellationError.self) {
            try read(data, needed: ["a"], isCancelled: { true })
        }
        // Without cancellation the same document reads in full.
        #expect(try read(data, needed: ["a"])["a"]?.count == 3000)
    }

    /// Calls `isCancelled` hands out: false for the first `falseCalls`, true after.
    private final class CancelAfter: Sendable {
        private let calls = OSAllocatedUnfairLock(initialState: 0)
        private let falseCalls: Int
        init(_ falseCalls: Int) { self.falseCalls = falseCalls }
        var count: Int { calls.withLock { $0 } }
        func check() -> Bool { calls.withLock { $0 += 1; return $0 > falseCalls } }
    }

    /// A document of four elements whose bulk is in one place: element counting never reaches a check.
    private static let bulkyDocuments: [(String, String)] = {
        let bulk = String(repeating: "x", count: 4 * 1024 * 1024)
        func around(_ inner: String) -> String {
            "<tv><programme start=\"20250115100000\" stop=\"20250115110000\" channel=\"a\">\(inner)</programme></tv>"
        }
        return [
            ("text", around("<title>\(bulk)</title>")),
            ("CDATA", around("<title><![CDATA[\(bulk)]]></title>")),
            ("comment", around("<title>Show</title><!--\(bulk)-->")),
        ]
    }()

    @Test("Cancellation stops a document of few elements", arguments: bulkyDocuments)
    func cancellationStopsADocumentOfFewElements(_ document: (kind: String, xml: String)) throws {
        let data = Data(document.xml.utf8)
        // Without cancellation the document reads (and its bulk is past the first read).
        #expect(try read(data, needed: ["a"])["a"]?.count == 1, "\(document.kind)")
        #expect(data.count > XMLTVReader.readChunkBytes * 8)

        // Cancelled once parsing has started: stopped at the next read, long before the end.
        let flag = CancelAfter(2)
        #expect(throws: CancellationError.self, "\(document.kind)") {
            try read(data, needed: ["a"], isCancelled: flag.check)
        }
        #expect(flag.count <= 4, "\(document.kind): \(flag.count) checks")
    }

    @Test func aReadCancelledBeforeItStartsParsesNothing() throws {
        let data = xmltvDocument(programme(channel: "a", start: at(10), stop: at(11), title: "Show"))
        let flag = CancelAfter(0)
        #expect(throws: CancellationError.self) { try read(data, needed: ["a"], isCancelled: flag.check) }
        #expect(flag.count == 1)
    }

    @Test func cancellationAfterTheLastReadStillDiscardsTheResult() throws {
        let data = xmltvDocument(programme(channel: "a", start: at(10), stop: at(11), title: "Show"))
        // Count the checks a whole read makes, then cancel only at the last of them.
        let counter = CancelAfter(.max)
        #expect(try read(data, needed: ["a"], isCancelled: counter.check)["a"]?.count == 1)
        let flag = CancelAfter(counter.count - 1)
        #expect(throws: CancellationError.self) { try read(data, needed: ["a"], isCancelled: flag.check) }
        #expect(flag.count == counter.count)
    }

    @Test func theParserIsFedInBoundedReads() throws {
        let directory = try GuideTempDirectory()
        defer { directory.remove() }
        let file = try directory.file("guide.xml", Data(repeating: 0x20, count: XMLTVReader.readChunkBytes * 3))
        guard let stream = XMLTVReader.CancellableInputStream(
            url: file, chunkBytes: XMLTVReader.readChunkBytes, isCancelled: { false }) else {
            Issue.record("No stream")
            return
        }
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: XMLTVReader.readChunkBytes * 4)
        #expect(stream.read(&buffer, maxLength: buffer.count) == XMLTVReader.readChunkBytes)
    }
}

private extension Data {
    var asString: String { String(decoding: self, as: UTF8.self) }
}
