import Foundation
import Testing
@testable import ToddTVCore

@Suite struct JSONValueTests {
    @Test func scalarsMatchTheWindowsTryScalar() throws {
        let json = try JSONValue.parse(#"{"id": 42, "name": "News", "flag": true, "blank": "  ", "nothing": null, "list": []}"#)
        #expect(json.scalar("id") == "42")
        #expect(json.scalar("name") == "News")
        #expect(json.scalar("flag") == "true")
        #expect(json.scalar("blank") == nil)
        #expect(json.scalar("nothing") == nil)
        #expect(json.scalar("list") == nil)
        #expect(json.scalar("missing") == nil)
    }

    @Test func booleansAndNumbersStayDistinct() throws {
        let json = try JSONValue.parse("[1, true, 0, false, 1.5]")
        #expect(json.arrayValue == [.number("1"), .bool(true), .number("0"), .bool(false), .number("1.5")])
    }

    /// `JsonElement.GetRawText()` keeps a number as written; `JSONValue.number` holds Foundation's normalised text.
    /// The difference is known and deliberate: nothing the port reads depends on the spelling of a number.
    @Test func numberTextIsNormalisedUnlikeGetRawText() throws {
        #expect(try JSONValue.parse("12345.0") == .number("12345"), "GetRawText would give \"12345.0\"")
        #expect(try JSONValue.parse("1.50") == .number("1.5"), "GetRawText would give \"1.50\"")
        #expect(try JSONValue.parse("1e3") == .number("1000"), "GetRawText would give \"1e3\"")
        #expect(try JSONValue.parse(#"{"id": 101.0}"#).scalar("id") == "101", "so an Xtream id sent as 101.0 reads as 101")
    }

    @Test func wholeNumbersKeepEveryDigit() throws {
        #expect(try JSONValue.parse("42") == .number("42"))
        #expect(try JSONValue.parse("123456789012345678") == .number("123456789012345678"))
        #expect(try JSONValue.parse("-7") == .number("-7"))
    }

    @Test func malformedJSONThrows() {
        #expect(throws: (any Error).self) { try JSONValue.parse("{not json") }
    }
}

@Suite struct TextHelperTests {
    @Test func splitAndTrimDropsEmptyParts() {
        #expect(" News ; ;Sports;".splitAndTrim(";") == ["News", "Sports"])
        #expect("".splitAndTrim(";").isEmpty)
    }

    @Test func blankChecks() {
        #expect(" \t\n".isBlank)
        #expect(!" a ".isBlank)
        #expect(Optional<String>.none.isNilOrBlank)
    }

    @Test func caseInsensitiveContains() {
        #expect("BBC News".containsIgnoringCase("news"))
        #expect("BBC News".containsIgnoringCase(""))
        #expect(!"BBC News".containsIgnoringCase("sport"))
    }
}

@Suite struct StubURLProtocolTests {
    @Test func servesRegisteredHostOnly() async throws {
        let host = StubURLProtocol.uniqueHost()
        StubURLProtocol.register(host: host) { request in
            (StubURLProtocol.ok(request), Data("hello".utf8))
        }
        let session = StubURLProtocol.makeSession()
        let (data, response) = try await session.data(from: URL(string: "https://\(host)/x")!)
        #expect(String(decoding: data, as: UTF8.self) == "hello")
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(StubURLProtocol.requests(host: host).count == 1)
        await #expect(throws: (any Error).self) {
            _ = try await session.data(from: URL(string: "https://\(StubURLProtocol.uniqueHost())/x")!)
        }
    }
}

@Suite struct TimeoutTests {
    @Test func returnsBeforeTheDeadline() async throws {
        let value = try await withTimeout(seconds: 5) { 42 }
        #expect(value == 42)
    }

    @Test func throwsTimeoutErrorPastTheDeadline() async {
        await #expect(throws: TimeoutError.self) {
            try await withTimeout(seconds: 0.05) {
                try await Task.sleep(nanoseconds: 5_000_000_000)
                return 1
            }
        }
    }
}
