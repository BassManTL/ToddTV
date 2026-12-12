import Foundation
import Testing
@testable import ToddTVCore

@Suite struct ProgramGuideServiceXMLTests {
    private let newsTitles = ["Morning Bulletin", "Midday News", "Weather & Traffic"]

    private func titles(_ listings: [ProgramListing]) -> [String] { listings.map(\.title) }

    // MARK: Loading

    @Test func loadsAChannelsListingsFromItsSource() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let replies = GuideReplies(body: try guideFixture("guide-sample.xml"))
        let source = stubbedSource(replies)
        let news = xmlTVChannel("News", id: "news.one", sources: [source.url])
        let service = h.service([news])

        let listings = try await service.listings(for: news)
        #expect(titles(listings) == newsTitles)
        #expect(requestCount(host: source.host) == 1)
    }

    @Test func oneRequestServesEveryChannelOfASource() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let source = stubbedSource(GuideReplies(body: try guideFixture("guide-sample.xml")))
        let news = xmlTVChannel("News", id: "news.one", sources: [source.url])
        let sports = xmlTVChannel("Sports", id: "sports.two", sources: [source.url])
        let movies = xmlTVChannel("Movies", id: "movies.three", sources: [source.url])
        let service = h.service([news, sports, movies])

        async let a = service.listings(for: news)
        async let b = service.listings(for: sports)
        async let c = service.listings(for: movies)
        let results = try await [a, b, c]
        #expect(titles(results[0]) == newsTitles)
        #expect(titles(results[1]) == ["Hockey Night", "Cup <Final> & Trophy", "Soiree du Hockey"])
        #expect(titles(results[2]) == ["Feature Presentation"])
        #expect(requestCount(host: source.host) == 1)
    }

    @Test func everyDeclaredSourceIsFetchedAndTheListingsMerged() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        func doc(_ body: String) -> Data { xmltvDocument(body) }
        let hour: TimeInterval = 3600
        let first = stubbedSource(GuideReplies(body: doc([
            programme(channel: "c", start: guideNow, stop: guideNow + hour, title: "Shared"),
            programme(channel: "c", start: guideNow + 2 * hour, stop: guideNow + 3 * hour, title: "Late"),
        ].joined())))
        let second = stubbedSource(GuideReplies(body: doc([
            programme(channel: "c", start: guideNow, stop: guideNow + hour, title: "Shared"),
            programme(channel: "c", start: guideNow + hour, stop: guideNow + 2 * hour, title: "Middle"),
        ].joined())))
        let channel = xmlTVChannel("C", id: "c", sources: [first.url, second.url])
        let service = h.service([channel])

        let listings = try await service.listings(for: channel)
        #expect(titles(listings) == ["Shared", "Middle", "Late"])
        #expect(requestCount(host: first.host) == 1)
        #expect(requestCount(host: second.host) == 1)
    }

    @Test("Plain and gzip bodies give the same listings, whatever the headers say", arguments: [
        ("guide-sample.xml", "application/xml"),
        ("guide-sample.xml", "application/gzip"),
        ("guide-sample.xml.gz", "text/plain"),
        ("guide-sample.xml.gz", "application/xml"),
        ("guide-sample-named.xml.gz", "application/octet-stream"),
    ])
    func bodiesAreRecognisedByTheirBytes(_ fixture: String, _ contentType: String) async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let source = stubbedSource(
            GuideReplies(body: try guideFixture(fixture), headers: ["Content-Type": contentType]), path: "epg.\(fixture)")
        let news = xmlTVChannel("News", id: "news.one", sources: [source.url])
        let service = h.service([news])

        #expect(titles(try await service.listings(for: news)) == newsTitles)
        #expect(h.directory.contents.isEmpty)
    }

    @Test func channelsWithoutAGuideOrWithAnUnknownSourceGetNothing() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let source = stubbedSource(GuideReplies(body: try guideFixture("guide-sample.xml")))
        let known = xmlTVChannel("News", id: "news.one", sources: [source.url])
        let service = h.service([known])

        let plain = Channel(name: "Plain", group: "Live", streamURL: URL(string: "https://stream.invalid/p.m3u8")!)
        #expect(try await service.listings(for: plain).isEmpty)

        let strangerURL = URL(string: "https://\(StubURLProtocol.uniqueHost())/other.xml")!
        let stranger = xmlTVChannel("Stranger", id: "news.one", sources: [strangerURL])
        #expect(try await service.listings(for: stranger).isEmpty)
        #expect(requestCount(host: strangerURL.host!) == 0)
    }

    @Test func aChannelsIdMustAppearInTheFile() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let source = stubbedSource(GuideReplies(body: try guideFixture("guide-sample.xml")))
        let missing = xmlTVChannel("Missing", id: "not.in.file", sources: [source.url])
        let service = h.service([missing])
        #expect(try await service.listings(for: missing).isEmpty)
    }

    // MARK: Failures

    @Test("Unsuccessful responses give empty listings", arguments: [404, 500, 403, 301, 302, 304, 399])
    func badStatusGivesNothing(_ status: Int) async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let replies = GuideReplies(body: try guideFixture("guide-sample.xml"), status: status,
                                   headers: ["Location": "https://elsewhere.invalid/guide.xml"])
        let source = stubbedSource(replies)
        let news = xmlTVChannel("News", id: "news.one", sources: [source.url])
        let service = h.service([news])

        #expect(try await service.listings(for: news).isEmpty)
        // A redirect is not followed.
        #expect(requestCount(host: source.host) == 1)
        #expect(h.directory.contents.isEmpty)
    }

    @Test("Unreadable bodies give empty listings", arguments: [
        Data(), Data([0x1f]), Data("<html><body>Not found</body></html>".utf8), Data("<tv><programme".utf8),
        Data([0x1f, 0x8b, 0x08, 0x00, 0x00]),  // gzip magic, then nothing usable
        Data("{\"json\": true}".utf8),
    ])
    func unreadableBodyGivesNothing(_ body: Data) async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let source = stubbedSource(GuideReplies(body: body))
        let news = xmlTVChannel("News", id: "news.one", sources: [source.url])
        let service = h.service([news])

        #expect(try await service.listings(for: news).isEmpty)
        #expect(h.directory.contents.isEmpty)
    }

    @Test func invalidUTF8GivesNothingAndIsRetried() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        var bad = try guideFixture("guide-sample.xml")
        // Corrupt the first title so the document is no longer valid UTF-8.
        let range = try #require(bad.range(of: Data("Morning Bulletin".utf8)))
        bad.replaceSubrange(range.lowerBound..<(range.lowerBound + 2), with: [0xFF, 0xFE])
        let replies = GuideReplies(body: bad)
        let source = stubbedSource(replies)
        let news = xmlTVChannel("News", id: "news.one", sources: [source.url])
        let service = h.service([news])

        #expect(try await service.listings(for: news).isEmpty)
        replies.set(body: try guideFixture("guide-sample.xml"))
        h.clock.advance(by: 121)
        #expect(titles(try await service.listings(for: news)) == newsTitles)
    }

    @Test func aGzipWithAWrongChecksumGivesNothing() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        var bad = try guideFixture("guide-sample.xml.gz")
        bad[bad.count - 6] ^= 0xFF
        let source = stubbedSource(GuideReplies(body: bad))
        let news = xmlTVChannel("News", id: "news.one", sources: [source.url])
        let service = h.service([news])
        #expect(try await service.listings(for: news).isEmpty)
    }

    // MARK: Size limits

    @Test func productionLimitsAreTheWindowsOnes() {
        let standard = ProgramGuideService.Configuration.standard
        #expect(standard.maxTransferBytes == 96 * 1024 * 1024)
        #expect(standard.maxXMLBytes == 192 * 1024 * 1024)
        #expect(standard.maxShortEPGBytes == 2 * 1024 * 1024)
        #expect(standard.requestTimeout == 20)
        #expect(standard.xtreamCacheDuration == 4 * 60)
        #expect(standard.xmlCacheDuration == 6 * 3600)
        #expect(standard.xmlFailureRetry == 2 * 60)
        #expect(standard.maxConcurrentXMLLoads == 2)
        #expect(standard.warmedChannelCount == 3)
    }

    @Test func aDeclaredLengthOverTheTransferLimitFailsBeforeTheBody() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let body = try guideFixture("guide-sample.xml")
        let replies = GuideReplies(body: body, headers: ["Content-Length": "1001"])
        let source = stubbedSource(replies)
        let news = xmlTVChannel("News", id: "news.one", sources: [source.url])
        let service = h.service([news]) { $0.maxTransferBytes = 1000 }

        #expect(try await service.listings(for: news).isEmpty)

        // A declared length exactly at the limit is allowed (the C# test is `> MaxTransferBytes`).
        replies.set(body: body, headers: ["Content-Length": "1000"])
        h.clock.advance(by: 121)
        #expect(titles(try await service.listings(for: news)) == newsTitles)
    }

    @Test func plainBodiesAreLimitedByTheXMLSize() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let body = try guideFixture("guide-sample.xml")
        let source = stubbedSource(GuideReplies(body: body))
        let news = xmlTVChannel("News", id: "news.one", sources: [source.url])
        let size = Int64(body.count)

        // Reaching the limit fails (the C# `LimitedReadStream` throws when asked to read at it).
        let tooSmall = h.service([news]) { $0.maxXMLBytes = size }
        #expect(try await tooSmall.listings(for: news).isEmpty)
        let justEnough = h.service([news]) { $0.maxXMLBytes = size + 1 }
        #expect(titles(try await justEnough.listings(for: news)) == newsTitles)
    }

    @Test func gzipBodiesAreLimitedTwice() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let compressed = try guideFixture("guide-sample.xml.gz")
        let plainSize = Int64(try guideFixture("guide-sample.xml").count)
        let source = stubbedSource(GuideReplies(body: compressed))
        let news = xmlTVChannel("News", id: "news.one", sources: [source.url])
        let compressedSize = Int64(compressed.count)

        // The compressed bytes count against the transfer limit...
        let transferLimited = h.service([news]) {
            $0.maxTransferBytes = compressedSize
            $0.maxXMLBytes = plainSize + 1
        }
        #expect(try await transferLimited.listings(for: news).isEmpty)
        // ...and the decompressed bytes against the XML limit.
        let xmlLimited = h.service([news]) {
            $0.maxTransferBytes = compressedSize + 1
            $0.maxXMLBytes = plainSize
        }
        #expect(try await xmlLimited.listings(for: news).isEmpty)
        let allowed = h.service([news]) {
            $0.maxTransferBytes = compressedSize + 1
            $0.maxXMLBytes = plainSize + 1
        }
        #expect(titles(try await allowed.listings(for: news)) == newsTitles)
        #expect(h.directory.contents.isEmpty)
    }

    // MARK: Caching

    @Test func failedLoadsAreRetriedAfterTwoMinutes() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let replies = GuideReplies(body: Data("down".utf8), status: 500)
        let source = stubbedSource(replies)
        let news = xmlTVChannel("News", id: "news.one", sources: [source.url])
        let service = h.service([news])

        #expect(try await service.listings(for: news).isEmpty)
        #expect(requestCount(host: source.host) == 1)

        replies.set(body: try guideFixture("guide-sample.xml"))
        h.clock.advance(by: 119)
        #expect(try await service.listings(for: news).isEmpty)
        #expect(requestCount(host: source.host) == 1)

        h.clock.advance(by: 2)
        #expect(titles(try await service.listings(for: news)) == newsTitles)
        #expect(requestCount(host: source.host) == 2)
    }

    @Test func aFailureRightAtTheRetryBoundaryIsRetried() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let source = stubbedSource(GuideReplies(body: Data(), status: 503))
        let news = xmlTVChannel("News", id: "news.one", sources: [source.url])
        let service = h.service([news])

        _ = try await service.listings(for: news)
        h.clock.advance(by: 120)
        _ = try await service.listings(for: news)
        #expect(requestCount(host: source.host) == 2)
    }

    @Test func successfulLoadsAreKeptForSixHours() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let source = stubbedSource(GuideReplies(body: try guideFixture("guide-sample.xml")))
        let news = xmlTVChannel("News", id: "news.one", sources: [source.url])
        let service = h.service([news])

        #expect(titles(try await service.listings(for: news)) == newsTitles)
        h.clock.advance(by: 6 * 3600 - 60)
        #expect(titles(try await service.listings(for: news)) == newsTitles)
        #expect(requestCount(host: source.host) == 1)

        h.clock.advance(by: 61)
        _ = try await service.listings(for: news)
        #expect(requestCount(host: source.host) == 2)
    }

    @Test func aRefreshedLoadReplacesTheOldListings() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let replies = GuideReplies(body: xmltvDocument(
            programme(channel: "c", start: guideNow, stop: guideNow + 3600, title: "Old")))
        let source = stubbedSource(replies)
        let channel = xmlTVChannel("C", id: "c", sources: [source.url])
        let service = h.service([channel])

        #expect(titles(try await service.listings(for: channel)) == ["Old"])
        replies.set(body: xmltvDocument(
            programme(channel: "c", start: guideNow, stop: guideNow + 3600, title: "New")))
        h.clock.advance(by: 6 * 3600 + 1)
        #expect(titles(try await service.listings(for: channel)) == ["New"])
    }

    // MARK: Background loading

    @Test func startingBackgroundLoadsFetchesEverySourceOnce() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let one = stubbedSource(GuideReplies(body: try guideFixture("guide-sample.xml")))
        let two = stubbedSource(GuideReplies(body: try guideFixture("guide-sample.xml")))
        let channels = [
            xmlTVChannel("News", id: "news.one", sources: [one.url, two.url]),
            xmlTVChannel("Sports", id: "sports.two", sources: [one.url]),
        ]
        let service = h.service(channels)

        service.startBackgroundLoads()
        service.startBackgroundLoads()
        #expect(await waitUntil { requestCount(host: one.host) == 1 && requestCount(host: two.host) == 1 })
        // Asking for listings now uses what was started; nothing is fetched again.
        #expect(titles(try await service.listings(for: channels[0])) == newsTitles + [])
        try await Task.sleep(for: .milliseconds(50))
        #expect(requestCount(host: one.host) == 1)
        #expect(requestCount(host: two.host) == 1)
    }

    // MARK: Shared and cancelled waits (controlled network)

    @Test func callersShareOneRunningLoad() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        let gate = GuideGateProtocol.gate(for: host)
        let url = URL(string: "https://\(host)/guide.xml")!
        let news = xmlTVChannel("News", id: "news.one", sources: [url])
        let sports = xmlTVChannel("Sports", id: "sports.two", sources: [url])
        let service = h.service([news, sports], session: GuideGateProtocol.makeSession())

        let a = Task { try await service.listings(for: news) }
        let b = Task { try await service.listings(for: sports) }
        #expect(await waitUntil { gate.pendingCount == 1 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(gate.startedCount == 1)

        gate.respond(body: try guideFixture("guide-sample.xml"))
        #expect(titles(try await a.value) == newsTitles)
        #expect(try await b.value.count == 3)
        #expect(gate.startedCount == 1)
    }

    @Test func cancellingACallerDoesNotCancelTheSharedLoad() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        let gate = GuideGateProtocol.gate(for: host)
        let news = xmlTVChannel("News", id: "news.one", sources: [URL(string: "https://\(host)/guide.xml")!])
        let service = h.service([news], session: GuideGateProtocol.makeSession())

        let first = Task { try await service.listings(for: news) }
        #expect(await waitUntil { gate.pendingCount == 1 })
        first.cancel()
        let outcome = await first.result
        #expect(throws: CancellationError.self) { try outcome.get() }
        // The request is still waiting for its answer.
        try await Task.sleep(for: .milliseconds(50))
        #expect(gate.pendingCount == 1)
        #expect(gate.stoppedCount == 0)

        let second = Task { try await service.listings(for: news) }
        try await Task.sleep(for: .milliseconds(20))
        gate.respond(body: try guideFixture("guide-sample.xml"))
        #expect(titles(try await second.value) == newsTitles)
        #expect(gate.startedCount == 1)
    }

    @Test func aCallerThatIsAlreadyCancelledThrowsAndStartsNothing() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let source = stubbedSource(GuideReplies(body: try guideFixture("guide-sample.xml")))
        let news = xmlTVChannel("News", id: "news.one", sources: [source.url])
        let service = h.service([news])

        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try await service.listings(for: news)
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func atMostTwoSourcesLoadAtOnce() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        let gate = GuideGateProtocol.gate(for: host)
        let urls = (1...4).map { URL(string: "https://\(host)/\($0).xml")! }
        let channel = xmlTVChannel("C", id: "c", sources: urls)
        let service = h.service([channel], session: GuideGateProtocol.makeSession())
        let doc = xmltvDocument(programme(channel: "c", start: guideNow, stop: guideNow + 3600, title: "Show"))

        service.startBackgroundLoads()
        #expect(await waitUntil { gate.startedCount == 2 })
        try await Task.sleep(for: .milliseconds(100))
        #expect(gate.startedCount == 2)

        gate.respond(body: doc)
        #expect(await waitUntil { gate.startedCount == 3 })
        gate.respond(body: doc)
        #expect(await waitUntil { gate.startedCount == 4 })
        gate.respond(body: doc)
        #expect(await waitUntil { gate.pendingCount == 1 })
        gate.respond(body: doc)

        #expect(try await service.listings(for: channel).count == 1)
        #expect(gate.peakConcurrency == 2)
        #expect(Set(gate.urls.map(\.lastPathComponent)) == ["1.xml", "2.xml", "3.xml", "4.xml"])
        #expect(gate.startedCount == 4)
    }

    @Test func aLoadThatRunsPastTheDeadlineFailsAndIsRetried() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        let gate = GuideGateProtocol.gate(for: host)
        let news = xmlTVChannel("News", id: "news.one", sources: [URL(string: "https://\(host)/guide.xml")!])
        let service = h.service([news], session: GuideGateProtocol.makeSession()) { $0.requestTimeout = 0.2 }

        let started = ContinuousClock.now
        #expect(try await service.listings(for: news).isEmpty)
        #expect(ContinuousClock.now - started < .seconds(5))
        // The timed-out request was cancelled, and the failure is cached for two minutes.
        #expect(await waitUntil { gate.stoppedCount == 1 })
        h.clock.advance(by: 119)
        #expect(try await service.listings(for: news).isEmpty)
        #expect(gate.startedCount == 1)

        h.clock.advance(by: 2)
        let retry = Task { try await service.listings(for: news) }
        #expect(await waitUntil { gate.startedCount == 2 })
        gate.respond(body: try guideFixture("guide-sample.xml"))
        #expect(titles(try await retry.value) == newsTitles)
    }

    // MARK: Shutting down

    @Test func shuttingDownCancelsLoadsInFlight() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        let gate = GuideGateProtocol.gate(for: host)
        let news = xmlTVChannel("News", id: "news.one", sources: [URL(string: "https://\(host)/guide.xml")!])
        let service = h.service([news], session: GuideGateProtocol.makeSession())

        let waiting = Task { try await service.listings(for: news) }
        #expect(await waitUntil { gate.pendingCount == 1 })
        service.shutDown()

        // The waiting caller gets an empty result, the request is cancelled, and nothing is left behind.
        #expect(try await waiting.value.isEmpty)
        #expect(await waitUntil { gate.stoppedCount == 1 })
        #expect(h.directory.contents.isEmpty)

        // Afterwards nothing starts.
        #expect(try await service.listings(for: news).isEmpty)
        service.startBackgroundLoads()
        try await Task.sleep(for: .milliseconds(50))
        #expect(gate.startedCount == 1)
        service.shutDown()
    }

    @Test func shuttingDownBeforeStartingLoadsNothing() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let source = stubbedSource(GuideReplies(body: try guideFixture("guide-sample.xml")))
        let news = xmlTVChannel("News", id: "news.one", sources: [source.url])
        let service = h.service([news])

        service.shutDown()
        service.startBackgroundLoads()
        #expect(try await service.listings(for: news).isEmpty)
        try await Task.sleep(for: .milliseconds(50))
        #expect(requestCount(host: source.host) == 0)
    }

    @Test func droppingTheServiceCancelsItsLoads() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        let gate = GuideGateProtocol.gate(for: host)
        let news = xmlTVChannel("News", id: "news.one", sources: [URL(string: "https://\(host)/guide.xml")!])
        do {
            // No `shutDown()`: letting go of the service is enough to stop its requests.
            let service = h.service([news], session: GuideGateProtocol.makeSession())
            service.startBackgroundLoads()
            #expect(await waitUntil { gate.pendingCount == 1 })
        }
        #expect(await waitUntil { gate.stoppedCount == 1 })
    }

    @Test func aCancelledQueuedLoadLeavesTheQueue() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        let gate = GuideGateProtocol.gate(for: host)
        let urls = (1...3).map { URL(string: "https://\(host)/\($0).xml")! }
        let channel = xmlTVChannel("C", id: "c", sources: urls)
        let service = h.service([channel], session: GuideGateProtocol.makeSession())

        service.startBackgroundLoads()
        #expect(await waitUntil { gate.startedCount == 2 })  // the third waits for a slot
        service.shutDown()
        #expect(await waitUntil { gate.stoppedCount == 2 })
        try await Task.sleep(for: .milliseconds(50))
        // The queued third load never started, even though both slots were freed.
        #expect(gate.startedCount == 2)
    }
}
