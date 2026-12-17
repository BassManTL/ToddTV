import Foundation
import Testing
@testable import ToddTVCore

@Suite struct XtreamAccountsSourceTests {
    private func registerSimple(host: String, streams: String = #"[{"name":"A","stream_id":1,"category_id":"1"}]"#) throws {
        try XtreamStub.register(
            host: host,
            categories: .json(#"[{"category_id":"1","category_name":"Sports; Live"}]"#),
            streams: .json(streams))
    }

    @Test func prefixesGroupsWithTheAccountLabelAndKeepsAccountOrder() async throws {
        let first = StubURLProtocol.uniqueHost()
        let second = StubURLProtocol.uniqueHost()
        try registerSimple(host: first, streams: #"[{"name":"A","stream_id":1,"category_id":"1"},{"name":"B","stream_id":2}]"#)
        try registerSimple(host: second, streams: #"[{"name":"C","stream_id":3,"category_id":"1"}]"#)

        let source = XtreamAccountsSource(
            profiles: [
                XtreamStub.profile(host: first, label: "First"),
                XtreamStub.profile(host: second, label: " Second ; Two "),
            ],
            session: StubURLProtocol.makeSession())
        let channels = try await source.load()

        #expect(channels.map(\.name) == ["A", "B", "C"])
        // The provider's own `;` becomes a space, so a group never splits into two.
        #expect(channels.map(\.group) == [
            "First — Sports  Live", "First — Uncategorized", "Second   Two — Sports  Live",
        ])
        #expect(source.accountCount == 2)
        #expect(source.successfulAccountCount == 2)
    }

    @Test func aFailingAccountDoesNotHideTheOthers() async throws {
        let good = StubURLProtocol.uniqueHost()
        let rejected = StubURLProtocol.uniqueHost()
        let empty = StubURLProtocol.uniqueHost()
        let down = StubURLProtocol.uniqueHost()
        try registerSimple(host: good)
        try XtreamStub.register(host: rejected, account: .status(401))
        try XtreamStub.register(host: empty, streams: .json("[]"))
        // `down` has no handler: unreachable.

        let source = XtreamAccountsSource(
            profiles: [rejected, empty, good, down].enumerated().map { XtreamStub.profile(host: $0.element, label: "Account \($0.offset + 1)") },
            session: StubURLProtocol.makeSession())
        let channels = try await source.load()
        #expect(channels.map(\.group) == ["Account 3 — Sports  Live"])
        #expect(source.accountCount == 4)
        #expect(source.successfulAccountCount == 1)
    }

    @Test func throwsWhenNoAccountLoads() async throws {
        let rejected = StubURLProtocol.uniqueHost()
        try XtreamStub.register(host: rejected, account: .status(403))
        let source = XtreamAccountsSource(
            profiles: [XtreamStub.profile(host: rejected), XtreamStub.profile(host: StubURLProtocol.uniqueHost())],
            session: StubURLProtocol.makeSession())
        await #expect(throws: XtreamAccountsLoadError(accountCount: 2)) { try await source.load() }
        #expect(source.successfulAccountCount == 0)
    }

    @Test func anEmptyListThrowsWithZeroAccounts() async throws {
        let source = XtreamAccountsSource(profiles: [], session: StubURLProtocol.makeSession())
        await #expect(throws: XtreamAccountsLoadError(accountCount: 0)) { try await source.load() }
    }

    @Test func aSlowFirstAccountStillComesFirst() async throws {
        let slow = StubURLProtocol.uniqueHost()
        let fast = StubURLProtocol.uniqueHost()
        for (host, name, delay) in [(slow, "Slow", 0.15), (fast, "Fast", 0.0)] {
            ScriptedURLProtocol.register(host: host) { request in
                let body: Data
                switch XtreamStub.queryValue("action", in: request) {
                case nil: body = Data(XtreamStub.account.utf8)
                case "get_live_categories": body = Data("[]".utf8)
                default: body = Data(#"[{"name":"\#(name)","stream_id":1}]"#.utf8)
                }
                return .after(delay, .response(body: body))
            }
        }
        let source = XtreamAccountsSource(
            profiles: [XtreamStub.profile(host: slow, label: "One"), XtreamStub.profile(host: fast, label: "Two")],
            session: ScriptedURLProtocol.makeSession())
        #expect(try await source.load().map(\.name) == ["Slow", "Fast"])
    }

    @Test func atMostFourAccountsLoadAtOnce() async throws {
        let host = StubURLProtocol.uniqueHost()
        ScriptedURLProtocol.register(host: host) { request in
            let body: String
            switch XtreamStub.queryValue("action", in: request) {
            case nil: body = XtreamStub.account
            case "get_live_categories": body = "[]"
            default: body = #"[{"name":"A","stream_id":1}]"#
            }
            return .after(0.04, .response(body: Data(body.utf8)))
        }
        let profiles = (1...9).map { number in
            XtreamAccountProfile(
                credentials: XtreamCredentials.make(serverURL: "https://\(host)", username: "user\(number)", password: "pass")!,
                label: "Account \(number)")
        }
        let source = XtreamAccountsSource(profiles: profiles, session: ScriptedURLProtocol.makeSession())
        let channels = try await source.load()
        #expect(channels.count == 9)
        #expect(source.successfulAccountCount == 9)
        #expect(ScriptedURLProtocol.peakInFlight(host: host) <= 4)
        #expect(ScriptedURLProtocol.peakInFlight(host: host) >= 2, "accounts do load together")
    }

    @Test func cancellingTheCallerStopsTheLoad() async throws {
        let host = StubURLProtocol.uniqueHost()
        ScriptedURLProtocol.register(host: host) { _ in .hang }
        let source = XtreamAccountsSource(profiles: [XtreamStub.profile(host: host)], session: ScriptedURLProtocol.makeSession())
        let task = Task { try await source.load() }
        try await Task.sleep(nanoseconds: 100_000_000)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
