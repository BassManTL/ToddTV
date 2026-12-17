import Foundation
import Testing
@testable import ToddTVCore

@Suite struct ProgramGuideServiceXtreamTests {
    private let fixtureTitles = ["Midday News", "Evening News", "Weather Outlook"]

    private func titles(_ listings: [ProgramListing]) -> [String] { listings.map(\.title) }

    /// The `stream_id` of each request the host saw, in order.
    private func streamIDs(host: String) -> [String] {
        StubURLProtocol.requests(host: host).compactMap { request in
            URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "stream_id" }?.value
        }
    }

    // MARK: Loading

    @Test func loadsTheShortGuideForAStream() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        GuideReplies(body: try guideFixture("guide-xtream-short-epg.json")).serve(host: host)
        let channel = xtreamChannel("News", endpoint: xtreamEndpoint(host: host), streamID: "42")
        let service = h.service([channel])

        let listings = try await service.listings(for: channel)
        #expect(titles(listings) == fixtureTitles)

        let request = try #require(StubURLProtocol.requests(host: host).first)
        let query = Dictionary(
            uniqueKeysWithValues: (URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .map { ($0.name, $0.value ?? "") })
        #expect(request.url?.path == "/player_api.php")
        #expect(query["action"] == "get_short_epg")
        #expect(query["stream_id"] == "42")
        #expect(query["limit"] == "6")
        #expect(query["username"] == "u" && query["password"] == "p")
    }

    @Test func listingsAreOrderedAndDeduplicated() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        let hour: TimeInterval = 3600
        GuideReplies(body: shortEPG([
            epgItem(title: "Late", start: guideNow + hour, stop: guideNow + 2 * hour),
            epgItem(title: "Dup", start: guideNow, stop: guideNow + hour),
            epgItem(title: "Dup", start: guideNow, stop: guideNow + hour),
            epgItem(title: "Early", start: guideNow - hour, stop: guideNow),
        ])).serve(host: host)
        let channel = xtreamChannel("C", endpoint: xtreamEndpoint(host: host), streamID: "1")
        let service = h.service([channel])

        #expect(titles(try await service.listings(for: channel)) == ["Early", "Dup", "Late"])
    }

    @Test func aByteOrderMarkBeforeTheJSONIsSkipped() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        GuideReplies(body: Data([0xEF, 0xBB, 0xBF]) + (try guideFixture("guide-xtream-short-epg.json"))).serve(host: host)
        let channel = xtreamChannel("News", endpoint: xtreamEndpoint(host: host), streamID: "42")
        let service = h.service([channel])
        #expect(titles(try await service.listings(for: channel)) == fixtureTitles)
    }

    @Test("Bad responses give empty listings", arguments: [
        (200, "not json"), (200, ""), (200, "[]"), (200, "{\"epg_listings\": \"none\"}"),
        (404, "{\"epg_listings\": []}"), (500, "Server Error"), (302, "{}"),
    ])
    func badResponsesGiveNothing(_ status: Int, _ body: String) async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        GuideReplies(body: Data(body.utf8), status: status).serve(host: host)
        let channel = xtreamChannel("News", endpoint: xtreamEndpoint(host: host), streamID: "42")
        let service = h.service([channel])

        #expect(try await service.listings(for: channel).isEmpty)
        #expect(requestCount(host: host) == 1)
    }

    // MARK: Limits

    @Test func theShortGuideIsLimited() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let body = try guideFixture("guide-xtream-short-epg.json")
        let size = Int64(body.count)
        let host = StubURLProtocol.uniqueHost()
        let replies = GuideReplies(body: body)
        replies.serve(host: host)
        let channel = xtreamChannel("News", endpoint: xtreamEndpoint(host: host), streamID: "42")

        // A body that reaches the limit fails; one byte more room and it loads.
        let tooSmall = h.service([channel]) { $0.maxShortEPGBytes = size }
        #expect(try await tooSmall.listings(for: channel).isEmpty)
        let enough = h.service([channel]) { $0.maxShortEPGBytes = size + 1 }
        #expect(titles(try await enough.listings(for: channel)) == fixtureTitles)

        // A declared length over the limit fails before the body is read.
        replies.set(body: body, headers: ["Content-Length": "\(size + 5)"])
        let declared = h.service([channel]) { $0.maxShortEPGBytes = size + 4 }
        #expect(try await declared.listings(for: channel).isEmpty)
    }

    // MARK: Caching

    @Test func answersAreCachedForFourMinutes() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        GuideReplies(body: try guideFixture("guide-xtream-short-epg.json")).serve(host: host)
        let channel = xtreamChannel("News", endpoint: xtreamEndpoint(host: host), streamID: "42")
        let service = h.service([channel])

        _ = try await service.listings(for: channel)
        h.clock.advance(by: 239)
        #expect(titles(try await service.listings(for: channel)) == fixtureTitles)
        #expect(requestCount(host: host) == 1)

        h.clock.advance(by: 1)  // four minutes after the request
        _ = try await service.listings(for: channel)
        #expect(requestCount(host: host) == 2)
    }

    @Test func failuresAreCachedForFourMinutesToo() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        let replies = GuideReplies(body: Data("oops".utf8), status: 500)
        replies.serve(host: host)
        let channel = xtreamChannel("News", endpoint: xtreamEndpoint(host: host), streamID: "42")
        let service = h.service([channel])

        #expect(try await service.listings(for: channel).isEmpty)
        replies.set(body: try guideFixture("guide-xtream-short-epg.json"))
        h.clock.advance(by: 60)
        #expect(try await service.listings(for: channel).isEmpty)
        #expect(requestCount(host: host) == 1)

        h.clock.advance(by: 180)
        #expect(titles(try await service.listings(for: channel)) == fixtureTitles)
        #expect(requestCount(host: host) == 2)
    }

    @Test func eachStreamAndEachEndpointHasItsOwnCacheEntry() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        GuideReplies(body: try guideFixture("guide-xtream-short-epg.json")).serve(host: host)
        let endpoint = xtreamEndpoint(host: host)
        let otherEndpoint = xtreamEndpoint(host: host)  // same URL, different account object
        let first = xtreamChannel("One", endpoint: endpoint, streamID: "1")
        let firstAgain = xtreamChannel("One again", endpoint: endpoint, streamID: "1")
        let second = xtreamChannel("Two", endpoint: endpoint, streamID: "2")
        let otherAccount = xtreamChannel("Other", endpoint: otherEndpoint, streamID: "1")
        let service = h.service([first, firstAgain, second, otherAccount]) { $0.warmedChannelCount = 0 }

        for channel in [first, firstAgain, second, otherAccount, first, second, otherAccount] {
            _ = try await service.listings(for: channel)
        }
        #expect(streamIDs(host: host) == ["1", "2", "1"])
    }

    @Test func concurrentCallersShareOneRequest() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        let gate = GuideGateProtocol.gate(for: host)
        let channel = xtreamChannel("News", endpoint: xtreamEndpoint(host: host), streamID: "42")
        let service = h.service([channel], session: GuideGateProtocol.makeSession()) { $0.warmedChannelCount = 0 }

        let a = Task { try await service.listings(for: channel) }
        let b = Task { try await service.listings(for: channel) }
        #expect(await waitUntil { gate.pendingCount == 1 })
        try await Task.sleep(for: .milliseconds(50))
        gate.respond(body: try guideFixture("guide-xtream-short-epg.json"))
        #expect(titles(try await a.value) == fixtureTitles)
        #expect(titles(try await b.value) == fixtureTitles)
        #expect(gate.startedCount == 1)
    }

    // MARK: Warming

    @Test func startingBackgroundLoadsWarmsTheFirstThreeXtreamChannels() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        GuideReplies(body: try guideFixture("guide-xtream-short-epg.json")).serve(host: host)
        let endpoint = xtreamEndpoint(host: host)
        let plain = Channel(name: "Plain", group: "Live", streamURL: URL(string: "https://stream.invalid/p.m3u8")!)
        let xml = xmlTVChannel("XML", id: "x", sources: [URL(string: "https://\(StubURLProtocol.uniqueHost())/g.xml")!])
        let channels = [plain, xtreamChannel("One", endpoint: endpoint, streamID: "1"), xml]
            + (2...5).map { xtreamChannel("Ch \($0)", endpoint: endpoint, streamID: "\($0)") }
        let service = h.service(channels)

        service.startBackgroundLoads()
        #expect(await waitUntil { requestCount(host: host) == 3 })
        try await Task.sleep(for: .milliseconds(80))
        // The first three Xtream channels (not counting the others), one after another.
        #expect(streamIDs(host: host) == ["1", "2", "3"])

        // Asking for a warmed channel does not fetch again; an unwarmed one does.
        _ = try await service.listings(for: channels[1])
        #expect(requestCount(host: host) == 3)
        _ = try await service.listings(for: channels[6])
        #expect(streamIDs(host: host) == ["1", "2", "3", "5"])
    }

    @Test func warmingRunsWhenListingsAreRequestedFirst() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        GuideReplies(body: try guideFixture("guide-xtream-short-epg.json")).serve(host: host)
        let endpoint = xtreamEndpoint(host: host)
        let channels = (1...4).map { xtreamChannel("Ch \($0)", endpoint: endpoint, streamID: "\($0)") }
        let service = h.service(channels)

        _ = try await service.listings(for: channels[3])
        #expect(await waitUntil { Set(streamIDs(host: host)) == ["1", "2", "3", "4"] })
        try await Task.sleep(for: .milliseconds(50))
        #expect(requestCount(host: host) == 4)
    }

    // MARK: Time limit and shutdown

    @Test func aSlowAnswerFailsAtTheDeadline() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        let gate = GuideGateProtocol.gate(for: host)
        let channel = xtreamChannel("News", endpoint: xtreamEndpoint(host: host), streamID: "42")
        let service = h.service([channel], session: GuideGateProtocol.makeSession()) {
            $0.requestTimeout = 0.2
            $0.warmedChannelCount = 0
        }

        #expect(try await service.listings(for: channel).isEmpty)
        #expect(await waitUntil { gate.stoppedCount == 1 })
    }

    @Test func shuttingDownCancelsTheRequests() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        let gate = GuideGateProtocol.gate(for: host)
        let channel = xtreamChannel("News", endpoint: xtreamEndpoint(host: host), streamID: "42")
        let service = h.service([channel], session: GuideGateProtocol.makeSession()) { $0.warmedChannelCount = 0 }

        let waiting = Task { try await service.listings(for: channel) }
        #expect(await waitUntil { gate.pendingCount == 1 })
        service.shutDown()
        #expect(try await waiting.value.isEmpty)
        #expect(await waitUntil { gate.stoppedCount == 1 })
        #expect(try await service.listings(for: channel).isEmpty)
        #expect(gate.startedCount == 1)
    }

    @Test func shuttingDownStopsWarming() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        let gate = GuideGateProtocol.gate(for: host)
        let endpoint = xtreamEndpoint(host: host)
        let channels = (1...3).map { xtreamChannel("Ch \($0)", endpoint: endpoint, streamID: "\($0)") }
        let service = h.service(channels, session: GuideGateProtocol.makeSession())

        service.startBackgroundLoads()
        #expect(await waitUntil { gate.startedCount == 1 })
        service.shutDown()
        #expect(await waitUntil { gate.stoppedCount == 1 })
        try await Task.sleep(for: .milliseconds(80))
        // The warm-up does not go on to the second channel.
        #expect(gate.startedCount == 1)
    }

    // MARK: Mixed catalogs

    @Test func xmlAndXtreamChannelsLoadSideBySide() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let xmlSource = stubbedSource(GuideReplies(body: try guideFixture("guide-sample.xml")))
        let host = StubURLProtocol.uniqueHost()
        GuideReplies(body: try guideFixture("guide-xtream-short-epg.json")).serve(host: host)
        let xml = xmlTVChannel("News", id: "news.one", sources: [xmlSource.url])
        let xtream = xtreamChannel("Xtream", endpoint: xtreamEndpoint(host: host), streamID: "42")
        let service = h.service([xml, xtream])

        service.startBackgroundLoads()
        #expect(await waitUntil { requestCount(host: xmlSource.host) == 1 && requestCount(host: host) == 1 })
        #expect(try await service.listings(for: xml).count == 3)
        #expect(titles(try await service.listings(for: xtream)) == fixtureTitles)
        #expect(requestCount(host: xmlSource.host) == 1)
        #expect(requestCount(host: host) == 1)
    }
}
