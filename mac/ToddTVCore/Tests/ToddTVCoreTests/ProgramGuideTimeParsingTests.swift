import Foundation
import Testing
@testable import ToddTVCore

@Suite struct ProgramGuideTimeParsingTests {
    // MARK: XMLTV times

    @Test("XMLTV times parse like .NET", arguments: GuideGolden.xmltvTimes)
    func xmltvTimeMatchesDotNet(_ testCase: GuideTimeCase) {
        let parsed = GuideTimeParsing.parseXMLTV(testCase.input)
        #expect(parsed?.timeIntervalSince1970 == testCase.expected)
    }

    @Test func missingAndBlankXMLTVTimesAreRejected() {
        #expect(GuideTimeParsing.parseXMLTV(nil) == nil)
        #expect(GuideTimeParsing.parseXMLTV("") == nil)
        #expect(GuideTimeParsing.parseXMLTV("   ") == nil)
    }

    // MARK: Xtream text times

    @Test("Xtream text times match .NET", arguments: GuideGolden.textTimes)
    func textTimeMatchesDotNet(_ testCase: GuideTimeCase) throws {
        let parsed = GuideTimeParsing.endsWithExplicitOffset(testCase.input)
            ? GuideTimeParsing.parseText(testCase.input) : nil
        if let expected = testCase.expected {
            let seconds = try #require(parsed).timeIntervalSince1970
            #expect(abs(seconds - expected) < 1e-6)
        } else {
            #expect(parsed == nil)
        }
    }

    @Test(".NET's other date shapes with an offset match .NET", arguments: GuideGolden.otherTextTimes)
    func otherTextShapesMatchDotNet(_ testCase: GuideTimeCase) throws {
        #expect(GuideTimeParsing.endsWithExplicitOffset(testCase.input))
        let seconds = try #require(GuideTimeParsing.parseText(testCase.input)).timeIntervalSince1970
        #expect(seconds == testCase.expected)
    }

    /// Variations on the golden shapes. The values are what .NET 10's `DateTimeOffset.TryParse` (invariant
    /// culture, `AllowWhiteSpaces`) answered for each input, `nil` where it rejected it.
    @Test("Variations on those shapes match .NET", arguments: [
        // Month names: full or three letters, any letter case.
        ("15 January 2025 12:00:00 +0100", 1736938800.0),
        ("15 JAN 2025 12:00 +01:00", 1736938800.0),
        ("5 may 2025 00:00:00Z", 1746403200.0),
        ("15  Jan  2025  12:00 +01:00", 1736938800.0),
        ("15 Jan 2025 1:00 PM +01:00", 1736942400.0),
        ("15 Janu 2025 12:00:00 +0100", nil),
        ("15 Sept 2025 12:00 +01:00", nil),
        ("15 Jan 2025T12:00 +01:00", nil),
        // Month first with slashes, as in the invariant culture.
        ("01/15/2025 12:00:00 +00:00", 1736942400.0),
        ("15/1/2025 12:00:00 +00:00", nil),
        ("1/15/2025T12:00 +00:00", nil),
        // 12-hour clock.
        ("2025-01-15 12:00:00 AM +00:00", 1736899200.0),
        ("2025-01-15 12:30 AM +00:00", 1736901000.0),
        ("2025-01-15 0:30 AM +00:00", 1736901000.0),
        ("2025-01-15 0:00 PM +00:00", 1736942400.0),
        ("2025-01-15 11:59:59 pm +00:00", 1736985599.0),
        ("2025-01-15 13:00:00 PM +00:00", 1736946000.0),
        ("2025-01-15 23:00 PM +00:00", 1736982000.0),
        ("2025-01-15 1:00 PM+01:00", 1736942400.0),
        ("2025-01-15 1:00PM +01:00", 1736942400.0),
        ("2025-01-15 12:00:00.5 PM +00:00", 1736942400.5),
        ("2025-01-15 13:00 AM +00:00", nil),
        ("2025-01-15 24:00 PM +00:00", nil),
        ("2025-01-15T1:00 PM+01:00", nil),
        ("2025-01-15 1:00 P +01:00", nil),
        ("2025-01-15 1:00 A.M. +01:00", nil),
        ("2025-01-15 1:00:00 PMX +00:00", nil),
        // A date alone is midnight.
        ("2025-01-15 +01:00", 1736895600.0),
        ("1/15/2025 +01:00", 1736895600.0),
        ("1/15/2025Z", 1736899200.0),
        ("15 Jan 2025 +01:00", 1736895600.0),
        ("2025-01-15T+01:00", nil),
        ("2025-02-30Z", nil),
    ] as [(String, Double?)])
    func variationsMatchDotNet(_ pair: (String, Double?)) {
        #expect(GuideTimeParsing.parseText(pair.0)?.timeIntervalSince1970 == pair.1, "\(pair.0)")
    }

    /// .NET reads these too; the port leaves them out (a guide entry without a usable time is skipped, as when
    /// .NET rejects one). Day names would need a weekday check (.NET rejects `Mon, 15 Jan 2025`, a Wednesday),
    /// and two-digit years a century rule.
    @Test("Shapes .NET reads that the port does not", arguments: [
        "Wed, 15 Jan 2025 12:00:00 +0000", "15 Jan 25 12:00:00 +0100", "1/15/25 12:00:00 +00:00",
        "15Jan2025 12:00:00 +0100", "Jan 15 2025 12:00:00 +0100",
    ])
    func shapesLeftOut(_ text: String) {
        #expect(GuideTimeParsing.parseText(text) == nil)
    }

    @Test func explicitOffsetCheckMatchesTheRegex() {
        #expect(GuideTimeParsing.endsWithExplicitOffset("2025-01-15T12:00:00Z"))
        #expect(GuideTimeParsing.endsWithExplicitOffset("2025-01-15T12:00:00z"))
        #expect(GuideTimeParsing.endsWithExplicitOffset("2025-01-15 12:00:00 +0100"))
        #expect(GuideTimeParsing.endsWithExplicitOffset("2025-01-15 12:00:00-05:30"))
        #expect(GuideTimeParsing.endsWithExplicitOffset("x +0100\n"))
        #expect(!GuideTimeParsing.endsWithExplicitOffset("2025-01-15 12:00:00"))
        #expect(!GuideTimeParsing.endsWithExplicitOffset("2025-01-15"))
        #expect(!GuideTimeParsing.endsWithExplicitOffset("2025-01-15T12:00:00Z "))
        #expect(!GuideTimeParsing.endsWithExplicitOffset("12:00 GMT"))
        #expect(!GuideTimeParsing.endsWithExplicitOffset(""))
    }

    // MARK: Unix seconds

    @Test("Integer strings follow long.TryParse(Integer)", arguments: [
        ("1736942400", Int64(1_736_942_400)), (" 1736942400 ", 1_736_942_400), ("+5", 5), ("-5", -5),
        ("\t7\n", 7), ("0", 0),
    ])
    func integerStrings(_ pair: (String, Int64)) {
        #expect(GuideTimeParsing.parseInteger(pair.0) == pair.1)
    }

    @Test("Non-integers are rejected", arguments: ["", " ", "1.5", "1e9", "12 34", "--1", "0x10", "٣", "9223372036854775808"])
    func nonIntegers(_ text: String) {
        #expect(GuideTimeParsing.parseInteger(text) == nil)
    }
}
