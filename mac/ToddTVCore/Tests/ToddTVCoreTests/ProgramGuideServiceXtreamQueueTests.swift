import Foundation
import Testing
@testable import ToddTVCore

/// Xtream providers limit or ban accounts that open many connections, and the schedule grid asks for
/// every visible row at once. The service runs at most two short-EPG requests at a time.
@Suite struct ProgramGuideServiceXtreamQueueTests {
    private let hour: TimeInterval = 3600

    private func body(_ title: String = "Show") -> Data {
        shortEPG([epgItem(title: title, start: guideNow, stop: guideNow + hour)])
    }

    private func streamIDs(_ urls: [URL]) -> [String] {
        urls.compactMap { url in
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "stream_id" }?.value
        }
    }

    private func channels(_ count: Int, host: String) -> [Channel] {
        let endpoint = xtreamEndpoint(host: host)
        return (0..<count).map { xtreamChannel("Ch \($0)", endpoint: endpoint, streamID: "\($0)") }
    }

    /// Polls an async condition (an actor property, say) until it holds.
    private func eventually(
        timeout: Duration = .seconds(5), _ condition: @Sendable () async -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !(await condition()) {
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }

    /// Asks for each channel's listings in order, waiting until the service has taken its place in line
    /// before asking for the next, so the request order is the order of `channels`.
    private func requestInOrder(
        _ channels: [Channel], from service: ProgramGuideService
    ) async -> [Task<[ProgramListing], any Error>] {
        var tasks: [Task<[ProgramListing], any Error>] = []
        for (index, channel) in channels.enumerated() {
            tasks.append(Task { try await service.listings(for: channel) })
            #expect(await eventually { await service.xtreamWaiterCount(for: channel) != nil }, "channel \(index) in line")
        }
        return tasks
    }

    // MARK: At most two at a time, in order

    @Test func neverMoreThanTwoRequestsRunAtOnce() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        let gate = GuideGateProtocol.gate(for: host)
        let all = channels(8, host: host)
        let service = h.service(all, session: GuideGateProtocol.makeSession()) { $0.warmedChannelCount = 0 }

        let tasks = await requestInOrder(all, from: service)
        #expect(await waitUntil { gate.startedCount == 2 })
        try await Task.sleep(for: .milliseconds(100))
        #expect(gate.startedCount == 2, "the other six wait")

        // Answer one request at a time; each answer lets one more start.
        for answered in 1...8 {
            #expect(await waitUntil { gate.pendingCount >= 1 })
            gate.respond(body: body())
            try await Task.sleep(for: .milliseconds(10))
            #expect(gate.pendingCount <= 2, "after \(answered) answers")
        }
        for task in tasks { #expect(try await task.value.map(\.title) == ["Show"]) }
        #expect(gate.startedCount == 8)
        #expect(gate.peakConcurrency == 2)
    }

    @Test func requestsStartInTheOrderTheyWereMade() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        let gate = GuideGateProtocol.gate(for: host)
        let all = channels(7, host: host)
        let service = h.service(all, session: GuideGateProtocol.makeSession()) { $0.warmedChannelCount = 0 }

        let tasks = await requestInOrder(all, from: service)
        // Two requests start together, so which of them reaches the network first is not defined; but
        // whatever has started is always the first so many in the order of asking: 0 and 1, then 2, then 3...
        for answered in 0..<all.count {
            let expectedStarted = min(answered + 2, all.count)
            #expect(await waitUntil { gate.startedCount == expectedStarted }, "after \(answered) answers")
            #expect(Set(streamIDs(gate.urls)) == Set((0..<expectedStarted).map(String.init)), "after \(answered) answers")
            #expect(await waitUntil { gate.pendingCount >= 1 })
            gate.respond(body: body())
        }
        for task in tasks { _ = try await task.value }
        #expect(gate.startedCount == all.count)
        #expect(gate.peakConcurrency <= 2)
    }

    @Test func theLimitIsSharedByEveryAccount() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let hostA = StubURLProtocol.uniqueHost()
        let hostB = StubURLProtocol.uniqueHost()
        let gateA = GuideGateProtocol.gate(for: hostA)
        let gateB = GuideGateProtocol.gate(for: hostB)
        let all = channels(2, host: hostA) + channels(2, host: hostB)
        let service = h.service(all, session: GuideGateProtocol.makeSession()) { $0.warmedChannelCount = 0 }

        let tasks = await requestInOrder(all, from: service)
        #expect(await waitUntil { gateA.startedCount + gateB.startedCount == 2 })
        try await Task.sleep(for: .milliseconds(80))
        #expect(gateA.startedCount == 2 && gateB.startedCount == 0, "A's two come first, B waits")

        for _ in all {
            #expect(await waitUntil { gateA.pendingCount + gateB.pendingCount >= 1 })
            if !gateA.respond(body: body()) { gateB.respond(body: body()) }
            try await Task.sleep(for: .milliseconds(10))
        }
        for task in tasks { _ = try await task.value }
        #expect(gateB.startedCount == 2)
    }

    @Test func aStalledRequestFreesItsPlaceAtTheDeadline() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        let gate = GuideGateProtocol.gate(for: host)
        let all = channels(3, host: host)
        let service = h.service(all, session: GuideGateProtocol.makeSession()) {
            $0.warmedChannelCount = 0
            $0.requestTimeout = 1
        }

        let tasks = await requestInOrder(all, from: service)
        #expect(await waitUntil { gate.startedCount == 2 })
        // Neither of the first two is answered: both fail at the deadline, which lets the third start.
        #expect(await waitUntil { gate.startedCount == 3 })
        #expect(try await tasks[0].value.isEmpty)
        #expect(try await tasks[1].value.isEmpty)
        #expect(await waitUntil { gate.pendingCount == 1 })
        gate.respond(body: body("Third"))
        #expect(try await tasks[2].value.map(\.title) == ["Third"])
    }

    @Test func theDeadlineStartsWhenTheRequestDoesNotWhenItIsQueued() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        let gate = GuideGateProtocol.gate(for: host)
        let all = channels(3, host: host)
        let service = h.service(all, session: GuideGateProtocol.makeSession()) {
            $0.warmedChannelCount = 0
            $0.requestTimeout = 1
        }

        let tasks = await requestInOrder(all, from: service)
        // The third request waits about 1 s behind two that never answer. If its own 1 s began when it was
        // queued it would already be over when it starts; it gets a full 1 s instead.
        #expect(await waitUntil { gate.startedCount == 3 })
        #expect(await waitUntil { gate.pendingCount == 1 })
        gate.respond(body: body("Late"))
        #expect(try await tasks[2].value.map(\.title) == ["Late"])
    }

    @Test func warmingGoesThroughTheSameLine() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        let gate = GuideGateProtocol.gate(for: host)
        let all = channels(6, host: host)
        let service = h.service(all, session: GuideGateProtocol.makeSession())

        service.startBackgroundLoads()
        #expect(await waitUntil { gate.startedCount == 1 })
        // Someone else asks for three more while the warm-up is in flight.
        let tasks = await requestInOrder(Array(all[3...]), from: service)
        #expect(await waitUntil { gate.startedCount == 2 })
        try await Task.sleep(for: .milliseconds(80))
        #expect(gate.startedCount == 2)

        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if gate.pendingCount > 0 {
                gate.respond(body: body())
            } else if gate.startedCount == 6 {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        for task in tasks { _ = try await task.value }
        #expect(gate.peakConcurrency <= 2)
        #expect(Set(streamIDs(gate.urls)) == ["0", "1", "2", "3", "4", "5"])
    }

    // MARK: Cancelling callers

    @Test func aCancelledCallerLeavesTheLineAndCostsNoRequest() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        let gate = GuideGateProtocol.gate(for: host)
        let all = channels(4, host: host)
        let service = h.service(all, session: GuideGateProtocol.makeSession()) { $0.warmedChannelCount = 0 }

        let tasks = await requestInOrder(all, from: service)
        #expect(await waitUntil { gate.startedCount == 2 })
        #expect(await service.unfinishedXtreamLoadCount == 4)

        // Channel 2 is still in line; its caller scrolls away.
        tasks[2].cancel()
        await #expect(throws: CancellationError.self) { try await tasks[2].value }
        #expect(await eventually { await service.unfinishedXtreamLoadCount == 3 }, "its place was given up")

        gate.respond(body: body())
        gate.respond(body: body())
        #expect(await waitUntil { gate.startedCount == 3 })
        gate.respond(body: body())
        _ = try await tasks[0].value
        _ = try await tasks[1].value
        _ = try await tasks[3].value
        try await Task.sleep(for: .milliseconds(50))
        #expect(Set(streamIDs(gate.urls)) == ["0", "1", "3"], "channel 2 was never requested")
        #expect(streamIDs(gate.urls).last == "3", "and 3 took the place that 2 gave up")

        // Asking for channel 2 later starts a real request: the abandoned load was not cached as empty.
        let again = Task { try await service.listings(for: all[2]) }
        #expect(await waitUntil { gate.startedCount == 4 })
        gate.respond(body: body("Back"))
        #expect(try await again.value.map(\.title) == ["Back"])
    }

    @Test func cancellingOneOfTwoCallersKeepsTheLoadTheOtherWaitsFor() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        let gate = GuideGateProtocol.gate(for: host)
        let all = channels(3, host: host)
        let service = h.service(all, session: GuideGateProtocol.makeSession()) { $0.warmedChannelCount = 0 }

        let tasks = await requestInOrder(all, from: service)
        #expect(await waitUntil { gate.startedCount == 2 })
        // A second caller joins channel 2's load, then the first one is cancelled.
        let second = Task { try await service.listings(for: all[2]) }
        #expect(await eventually { await service.xtreamWaiterCount(for: all[2]) == 2 })
        tasks[2].cancel()
        await #expect(throws: CancellationError.self) { try await tasks[2].value }
        #expect(await eventually { await service.xtreamWaiterCount(for: all[2]) == 1 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(await service.unfinishedXtreamLoadCount == 3, "still in line for the caller that remains")

        gate.respond(body: body())
        gate.respond(body: body())
        #expect(await waitUntil { gate.startedCount == 3 })
        gate.respond(body: body("Shared"))
        #expect(try await second.value.map(\.title) == ["Shared"])
        _ = try await tasks[0].value
        _ = try await tasks[1].value
        #expect(streamIDs(gate.urls).count == 3 && streamIDs(gate.urls).last == "2", "one request served both callers")
    }

    @Test func aRequestThatAlreadyStartedFinishesAndIsCachedWhenItsCallerLeaves() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        let gate = GuideGateProtocol.gate(for: host)
        let all = channels(1, host: host)
        let service = h.service(all, session: GuideGateProtocol.makeSession()) { $0.warmedChannelCount = 0 }

        let caller = Task { try await service.listings(for: all[0]) }
        #expect(await waitUntil { gate.pendingCount == 1 })
        caller.cancel()
        await #expect(throws: CancellationError.self) { try await caller.value }
        #expect(gate.stoppedCount == 0, "the request itself was not cancelled")

        gate.respond(body: body("Kept"))
        #expect(await waitUntil { service.cachedListings(for: all[0]) != nil })
        #expect(service.cachedListings(for: all[0])?.map(\.title) == ["Kept"])
        // The next caller is served from the four-minute cache.
        #expect(try await service.listings(for: all[0]).map(\.title) == ["Kept"])
        #expect(gate.startedCount == 1)
    }

    @Test func shuttingDownEmptiesTheLine() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        let gate = GuideGateProtocol.gate(for: host)
        let all = channels(5, host: host)
        let service = h.service(all, session: GuideGateProtocol.makeSession()) { $0.warmedChannelCount = 0 }

        let tasks = await requestInOrder(all, from: service)
        #expect(await waitUntil { gate.startedCount == 2 })
        service.shutDown()
        for task in tasks { #expect(try await task.value.isEmpty) }
        #expect(await waitUntil { gate.stoppedCount == 2 })
        try await Task.sleep(for: .milliseconds(80))
        #expect(gate.startedCount == 2, "the three that were waiting never start")
    }

    // MARK: Cache

    @Test func theFourMinuteCacheStillAppliesWithTheLine() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        GuideReplies(body: body()).serve(host: host)
        let all = channels(6, host: host)
        let service = h.service(all) { $0.warmedChannelCount = 0 }

        for channel in all { _ = try await service.listings(for: channel) }
        h.clock.advance(by: 239)
        for channel in all { _ = try await service.listings(for: channel) }
        #expect(requestCount(host: host) == 6)

        h.clock.advance(by: 1)
        for channel in all { _ = try await service.listings(for: channel) }
        #expect(requestCount(host: host) == 12)
    }

    // MARK: Cached listings

    @Test func cachedListingsAreNilUntilALoadFinishesAndNeverWait() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        let gate = GuideGateProtocol.gate(for: host)
        let all = channels(1, host: host)
        let service = h.service(all, session: GuideGateProtocol.makeSession()) { $0.warmedChannelCount = 0 }

        #expect(service.cachedListings(for: all[0]) == nil)
        let loading = Task { try await service.listings(for: all[0]) }
        #expect(await waitUntil { gate.pendingCount == 1 })
        #expect(service.cachedListings(for: all[0]) == nil, "the request is in flight")
        #expect(gate.startedCount == 1, "asking the cache does not start another")

        gate.respond(body: shortEPG([
            epgItem(title: "Later", start: guideNow + hour, stop: guideNow + 2 * hour),
            epgItem(title: "Now", start: guideNow, stop: guideNow + hour),
        ]))
        let loaded = try await loading.value
        #expect(loaded.map(\.title) == ["Now", "Later"])
        #expect(service.cachedListings(for: all[0]) == loaded, "ordered like listings(for:)")
    }

    @Test func cachedListingsNeverStartALoad() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        GuideReplies(body: body()).serve(host: host)
        let all = channels(3, host: host)
        let service = h.service(all)

        for channel in all { #expect(service.cachedListings(for: channel) == nil) }
        try await Task.sleep(for: .milliseconds(80))
        #expect(requestCount(host: host) == 0)
    }

    @Test func aChannelWithoutAGuideHasEmptyCachedListings() throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let plain = Channel(name: "Plain", group: "Live", streamURL: URL(string: "https://stream.invalid/p.m3u8")!)
        let service = h.service([plain])
        #expect(service.cachedListings(for: plain) == [])
    }

    @Test func aFailedLoadLeavesEmptyCachedListings() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        GuideReplies(body: Data("oops".utf8), status: 500).serve(host: host)
        let all = channels(1, host: host)
        let service = h.service(all) { $0.warmedChannelCount = 0 }

        #expect(service.cachedListings(for: all[0]) == nil)
        #expect(try await service.listings(for: all[0]).isEmpty)
        #expect(service.cachedListings(for: all[0]) == [], "loaded, and nothing came back")
    }

    @Test func cachedListingsOutliveTheCacheUntilANewerLoadReplacesThem() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        let replies = GuideReplies(body: body("Old"))
        replies.serve(host: host)
        let all = channels(1, host: host)
        let service = h.service(all) { $0.warmedChannelCount = 0 }

        _ = try await service.listings(for: all[0])
        h.clock.advance(by: 3600)
        #expect(service.cachedListings(for: all[0])?.map(\.title) == ["Old"], "a row keeps its subtitle meanwhile")

        replies.set(body: shortEPG([epgItem(title: "New", start: guideNow + 3600, stop: guideNow + 7200)]))
        #expect(try await service.listings(for: all[0]).map(\.title) == ["New"])
        #expect(service.cachedListings(for: all[0])?.map(\.title) == ["New"])
    }

    @Test func cachedListingsAreKeptPerStreamAndPerAccount() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let host = StubURLProtocol.uniqueHost()
        StubURLProtocol.register(host: host) { request in
            let id = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "stream_id" }?.value ?? ""
            return (StubURLProtocol.ok(request), shortEPG([epgItem(title: "Show \(id)", start: guideNow, stop: guideNow + 3600)]))
        }
        let endpoint = xtreamEndpoint(host: host)
        let one = xtreamChannel("One", endpoint: endpoint, streamID: "1")
        let two = xtreamChannel("Two", endpoint: endpoint, streamID: "2")
        let otherAccount = xtreamChannel("Other", endpoint: xtreamEndpoint(host: host), streamID: "1")
        let service = h.service([one, two, otherAccount]) { $0.warmedChannelCount = 0 }

        _ = try await service.listings(for: one)
        #expect(service.cachedListings(for: one)?.map(\.title) == ["Show 1"])
        #expect(service.cachedListings(for: two) == nil)
        #expect(service.cachedListings(for: otherAccount) == nil, "another account's stream 1")
        _ = try await service.listings(for: two)
        #expect(service.cachedListings(for: two)?.map(\.title) == ["Show 2"])
    }

    // MARK: XMLTV channels

    @Test func xmlTVChannelsHaveCachedListingsOnceTheirSourcesLoaded() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let hostA = StubURLProtocol.uniqueHost()
        let hostB = StubURLProtocol.uniqueHost()
        let gateA = GuideGateProtocol.gate(for: hostA)
        let gateB = GuideGateProtocol.gate(for: hostB)
        let channel = xmlTVChannel(
            "News", id: "news",
            sources: [URL(string: "https://\(hostA)/a.xml")!, URL(string: "https://\(hostB)/b.xml")!])
        let service = h.service([channel], session: GuideGateProtocol.makeSession())

        func xml(_ title: String, offset: TimeInterval) -> Data {
            xmltvDocument(programme(
                channel: "news", start: guideNow + offset, stop: guideNow + offset + 1800, title: title))
        }

        #expect(service.cachedListings(for: channel) == nil)
        service.startBackgroundLoads()
        #expect(await waitUntil { gateA.pendingCount == 1 && gateB.pendingCount == 1 })

        gateA.respond(body: xml("From A", offset: 1800))
        try await Task.sleep(for: .milliseconds(150))
        #expect(service.cachedListings(for: channel) == nil, "one source is still loading")

        gateB.respond(body: xml("From B", offset: 0))
        #expect(await waitUntil { service.cachedListings(for: channel) != nil })
        #expect(service.cachedListings(for: channel)?.map(\.title) == ["From B", "From A"])
        #expect(try await service.listings(for: channel).map(\.title) == ["From B", "From A"])
    }

    @Test func anXMLTVChannelThatTheSourceDoesNotListHasEmptyCachedListings() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let source = stubbedSource(GuideReplies(body: try guideFixture("guide-sample.xml")))
        let stranger = xmlTVChannel("Stranger", id: "nobody.knows", sources: [source.url])
        let service = h.service([stranger])

        service.startBackgroundLoads()
        #expect(await waitUntil { service.cachedListings(for: stranger) != nil })
        #expect(service.cachedListings(for: stranger) == [])
    }

    @Test func aFailedXMLTVSourceLeavesEmptyCachedListings() async throws {
        let h = try GuideHarness()
        defer { h.cleanup() }
        let source = stubbedSource(GuideReplies(body: Data("nope".utf8), status: 404))
        let channel = xmlTVChannel("News", id: "news.one", sources: [source.url])
        let service = h.service([channel])

        #expect(try await service.listings(for: channel).isEmpty)
        #expect(service.cachedListings(for: channel) == [])
    }
}

/// The first-come, first-served line behind the limit.
@Suite struct GuideTicketQueueTests {
    @Test func permitsAreHeldInTheOrderPlacesWereTaken() async throws {
        let queue = GuideTicketQueue(permits: 2)
        let tickets = (0..<4).map { _ in queue.enqueue() }
        try await queue.acquire(tickets[0])
        try await queue.acquire(tickets[1])
        #expect(queue.waitingCount == 2)

        let third = Task { try await queue.acquire(tickets[2]); return 2 }
        let fourth = Task { try await queue.acquire(tickets[3]); return 3 }
        try await Task.sleep(for: .milliseconds(50))

        queue.finish(tickets[0])
        #expect(try await third.value == 2)
        #expect(queue.waitingCount == 1, "the fourth is still waiting")
        queue.finish(tickets[1])
        #expect(try await fourth.value == 3)
        queue.finish(tickets[2])
        queue.finish(tickets[3])
        #expect(queue.waitingCount == 0)
    }

    @Test func aTicketThatLeavesTheLineIsSkipped() async throws {
        let queue = GuideTicketQueue(permits: 1)
        let first = queue.enqueue()
        let second = queue.enqueue()
        let third = queue.enqueue()
        try await queue.acquire(first)

        #expect(queue.abandonIfWaiting(second))
        await #expect(throws: CancellationError.self) { try await queue.acquire(second) }
        queue.finish(second)

        let waiting = Task { try await queue.acquire(third); return true }
        try await Task.sleep(for: .milliseconds(30))
        queue.finish(first)
        #expect(try await waiting.value)
        queue.finish(third)
    }

    @Test func aTicketThatIsRunningCannotBeAbandoned() async throws {
        let queue = GuideTicketQueue(permits: 1)
        let ticket = queue.enqueue()
        try await queue.acquire(ticket)
        #expect(!queue.abandonIfWaiting(ticket))
        queue.finish(ticket)
        #expect(!queue.abandonIfWaiting(ticket), "and not once it is finished")
    }

    @Test func cancellingTheWaitingTaskLeavesTheLine() async throws {
        let queue = GuideTicketQueue(permits: 1)
        let first = queue.enqueue()
        let second = queue.enqueue()
        let third = queue.enqueue()
        try await queue.acquire(first)

        let waiting = Task { try await queue.acquire(second) }
        let behind = Task { try await queue.acquire(third); return true }
        try await Task.sleep(for: .milliseconds(30))
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
        #expect(queue.waitingCount == 1)
        queue.finish(second)

        queue.finish(first)
        #expect(try await behind.value, "the permit skips the cancelled one")
        queue.finish(third)
    }

    @Test func aTaskThatIsAlreadyCancelledDoesNotWait() async throws {
        let queue = GuideTicketQueue(permits: 1)
        let first = queue.enqueue()
        let second = queue.enqueue()
        try await queue.acquire(first)
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            try await queue.acquire(second)
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        queue.finish(second)
        queue.finish(first)
        // The permit is free again.
        let next = queue.enqueue()
        try await queue.acquire(next)
        queue.finish(next)
    }

    @Test func aFreePermitGoesToTheFirstPlaceNotTheLatest() async throws {
        let queue = GuideTicketQueue(permits: 1)
        let first = queue.enqueue()
        try await queue.acquire(first)
        let second = queue.enqueue()
        queue.finish(first)
        // `second` was in line before `third` asked, so the freed permit is already `second`'s.
        let third = queue.enqueue()
        #expect(queue.waitingCount == 1)
        try await queue.acquire(second)
        queue.finish(second)
        try await queue.acquire(third)
        queue.finish(third)
    }
}
