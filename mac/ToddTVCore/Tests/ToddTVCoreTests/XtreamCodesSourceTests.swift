import Foundation
import Testing
@testable import ToddTVCore

@Suite struct XtreamCredentialsTests {
    @Test(arguments: [
        ("https://Host.Example.com:8443", "https://host.example.com:8443/", "https://host.example.com:8443"),
        ("http://h.example.com:80/", "http://h.example.com/", "http://h.example.com"),
        ("https://h.example.com:443", "https://h.example.com/", "https://h.example.com"),
        ("http://h.example.com:443", "http://h.example.com:443/", "http://h.example.com:443"),
        ("https://h.example.com/base/", "https://h.example.com/base/", "https://h.example.com/base"),
        ("https://h.example.com/base//", "https://h.example.com/base/", "https://h.example.com/base"),
        ("https://h.example.com/player_api.php", "https://h.example.com/", "https://h.example.com"),
        ("https://h.example.com/base/PLAYER_API.PHP", "https://h.example.com/base/", "https://h.example.com/base"),
        ("  https://h.example.com  ", "https://h.example.com/", "https://h.example.com"),
        ("https://h.example.com/a b/", "https://h.example.com/a%20b/", "https://h.example.com/a%20b"),
        ("http://[::1]:8080/x", "http://[::1]:8080/x/", "http://[::1]:8080/x"),
    ])
    func normalizesTheServerAddress(input: String, base: String, identity: String) throws {
        let credentials = try #require(XtreamCredentials.make(serverURL: input, username: "u", password: "p"))
        #expect(credentials.serverURL.absoluteString == base)
        #expect(credentials.serverIdentity == identity)
    }

    @Test(arguments: [
        "", "   ", "ftp://h.example.com/", "h.example.com", "/just/a/path", "https://", "mailto:a@b.example.com",
        "https://user@h.example.com", "https://user:pw@h.example.com", "https://h.example.com/?x=1",
        "https://h.example.com/#frag", "https://h.example.com:99999", "http://",
    ])
    func refusesAddressesThatAreNotPlainServers(server: String) {
        #expect(XtreamCredentials.make(serverURL: server, username: "u", password: "p") == nil)
    }

    @Test func allThreeValuesAreRequired() {
        #expect(XtreamCredentials.make(serverURL: nil, username: "u", password: "p") == nil)
        #expect(XtreamCredentials.make(serverURL: "https://h.example.com", username: nil, password: "p") == nil)
        #expect(XtreamCredentials.make(serverURL: "https://h.example.com", username: "u", password: nil) == nil)
        #expect(XtreamCredentials.make(serverURL: "https://h.example.com", username: "  ", password: "p") == nil)
        #expect(XtreamCredentials.make(serverURL: "https://h.example.com", username: "u", password: " \t") == nil)
    }

    @Test func theUserNameIsTrimmedAndThePasswordIsKeptExactly() throws {
        let credentials = try #require(XtreamCredentials.make(serverURL: "https://h.example.com", username: " user ", password: " pw "))
        #expect(credentials.username == "user")
        #expect(credentials.password == " pw ")
    }

    @Test func neverPrintsTheValues() throws {
        let credentials = try #require(XtreamCredentials.make(serverURL: "https://h.example.com", username: "someone", password: "hunter2"))
        for text in [String(describing: credentials), String(reflecting: credentials), "\(credentials)"] {
            #expect(!text.contains("hunter2"))
            #expect(!text.contains("someone"))
        }
    }
}

@Suite struct XtreamCodesSourceTests {
    private func load(
        host: String, base: String = "", credentials: XtreamCredentials? = nil
    ) async throws -> [Channel] {
        try await XtreamCodesSource(
            credentials: credentials ?? XtreamStub.credentials(host: host, base: base),
            session: StubURLProtocol.makeSession()).load()
    }

    private func failure(
        host: String, sourceCredentials: XtreamCredentials? = nil
    ) async -> XtreamLoadFailure? {
        do {
            _ = try await load(host: host, credentials: sourceCredentials)
            return nil
        } catch let error as XtreamLoadError {
            return error.reason
        } catch {
            Issue.record("Unexpected error: \(error)")
            return nil
        }
    }

    // MARK: - Happy path

    @Test func loadsTheFixtureAccount() async throws {
        let host = StubURLProtocol.uniqueHost()
        try XtreamStub.register(host: host)
        let channels = try await load(host: host)

        #expect(channels.map(\.name) == ["News One", "Sports Two", "Live channel 103", "Movies Three", "Blank category"])
        #expect(channels.map(\.group) == ["News", "Sports; Live", "Uncategorized", "Movies", "Uncategorized"])
        #expect(channels.map(\.streamURL.absoluteString) == [
            "https://\(host)/live/user/pass/101.m3u8", "https://\(host)/live/user/pass/102.m3u8",
            "https://\(host)/live/user/pass/103.m3u8", "https://\(host)/live/user/pass/104.m3u8",
            "https://\(host)/live/user/pass/105.m3u8",
        ])
        #expect(channels[0].alternateStreamURL?.absoluteString == "https://\(host)/live/user/pass/101.ts")
        #expect(channels[0].favoriteIdentity == "xtream|https://\(host)|101")
        #expect(channels[3].favoriteIdentity == "xtream|https://\(host)|104")
        #expect(channels.allSatisfy { $0.logo == nil && $0.userAgent == nil && $0.referrer == nil })
    }

    @Test func eachChannelCarriesItsGuideRoute() async throws {
        let host = StubURLProtocol.uniqueHost()
        try XtreamStub.register(host: host)
        let channels = try await load(host: host)

        guard case .xtream(let endpoint, let streamID, let channelID)? = channels[0].guide else {
            Issue.record("Expected an Xtream guide route")
            return
        }
        #expect(streamID == "101")
        #expect(channelID == "news.one")
        #expect(endpoint.requestURL(streamID: streamID).absoluteString ==
            "https://\(host)/player_api.php?username=user&password=pass&action=get_short_epg&stream_id=101&limit=6")
        guard case .xtream(let secondEndpoint, _, let blankChannelID)? = channels[1].guide else {
            Issue.record("Expected an Xtream guide route")
            return
        }
        #expect(blankChannelID == nil, "a blank epg_channel_id is no id")
        #expect(secondEndpoint == endpoint, "one endpoint per account")
    }

    @Test func callsTheServerInOrderWithEscapedCredentials() async throws {
        let host = StubURLProtocol.uniqueHost()
        try XtreamStub.register(host: host)
        let credentials = try #require(XtreamCredentials.make(
            serverURL: "https://\(host)/base/player_api.php", username: "u s/er", password: "p&ss=1"))
        let channels = try await load(host: host, credentials: credentials)

        let urls = StubURLProtocol.requests(host: host).compactMap { $0.url?.absoluteString }
        let query = "username=u%20s%2Fer&password=p%26ss%3D1"
        #expect(urls == [
            "https://\(host)/base/player_api.php?\(query)",
            "https://\(host)/base/player_api.php?\(query)&action=get_live_categories",
            "https://\(host)/base/player_api.php?\(query)&action=get_live_streams",
        ])
        #expect(channels[0].streamURL.absoluteString == "https://\(host)/base/live/u%20s%2Fer/p%26ss%3D1/101.m3u8")
        #expect(channels[0].favoriteIdentity == "xtream|https://\(host)/base|101")
    }

    @Test func requestsAreGETsWithoutCredentialsInHeaders() async throws {
        let host = StubURLProtocol.uniqueHost()
        try XtreamStub.register(host: host)
        _ = try await load(host: host)
        for request in StubURLProtocol.requests(host: host) {
            #expect(request.httpMethod == "GET")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        }
    }

    // MARK: - Output formats

    @Test(arguments: [
        (#"["m3u8","ts"]"#, true),
        (#"["TS"," M3U8 "]"#, true),
        (#"[1,null,"ts",{},"m3u8"]"#, true),
        (#"["m3u8"]"#, false),
        (#"["ts"]"#, false),
        (#"["rtmp"]"#, false),
        (#"[]"#, false),
        (#""m3u8,ts""#, false),
        (#"null"#, false),
    ])
    func playsHLSAndOffersTSOnlyWhenBothAreListed(formats: String, offersTS: Bool) async throws {
        let host = StubURLProtocol.uniqueHost()
        try XtreamStub.register(
            host: host,
            account: .json(#"{"user_info":{"auth":1,"allowed_output_formats":\#(formats)}}"#),
            streams: .json(#"[{"name":"A","stream_id":7}]"#))
        let channel = try #require(try await load(host: host).first)
        #expect(channel.streamURL.pathExtension == "m3u8", "the Mac always plays HLS")
        #expect(channel.alternateStreamURL?.pathExtension == (offersTS ? "ts" : nil))
    }

    @Test func aMissingFormatListMeansHLSWithNoAlternate() async throws {
        let host = StubURLProtocol.uniqueHost()
        try XtreamStub.register(
            host: host, account: .json(#"{"user_info":{"auth":true}}"#), streams: .json(#"[{"name":"A","stream_id":7}]"#))
        let channel = try #require(try await load(host: host).first)
        #expect(channel.streamURL.absoluteString == "https://\(host)/live/user/pass/7.m3u8")
        #expect(channel.alternateStreamURL == nil)
    }

    // MARK: - Account checks

    @Test(arguments: ["true", "1", "2", "0.5", #""1""#, #""true""#, #"" YES ""#, #""Active""#, #""enabled""#])
    func acceptsTheAuthValuesServersSend(auth: String) async throws {
        let host = StubURLProtocol.uniqueHost()
        try XtreamStub.register(
            host: host, account: .json(#"{"user_info":{"auth":\#(auth)}}"#), streams: .json(#"[{"stream_id":1}]"#))
        #expect(try await load(host: host).count == 1)
    }

    @Test(arguments: ["false", "0", "0.0", #""0""#, #""no""#, #""""#, #""disabled""#, "null", "{}", "[]"])
    func rejectsTheOtherAuthValues(auth: String) async throws {
        let host = StubURLProtocol.uniqueHost()
        try XtreamStub.register(host: host, account: .json(#"{"user_info":{"auth":\#(auth)}}"#))
        #expect(await failure(host: host) == .credentialsRejected)
        #expect(XtreamStub.actions(host: host) == [nil], "no further calls after a rejected sign-in")
    }

    @Test(arguments: ["banned", "Disabled", "EXPIRED", " inactive ", "suspended", "Not Active", "trial expired"])
    func rejectsKnownInactiveStatuses(status: String) async throws {
        let host = StubURLProtocol.uniqueHost()
        try XtreamStub.register(host: host, account: .json(#"{"user_info":{"auth":1,"status":"\#(status)"}}"#))
        #expect(await failure(host: host) == .credentialsRejected)
    }

    @Test(arguments: [#""Active""#, #""Trial""#, #""""#, "1", "null", "true", "{}", #""unknown""#])
    func otherStatusesDoNotMatter(status: String) async throws {
        let host = StubURLProtocol.uniqueHost()
        try XtreamStub.register(
            host: host, account: .json(#"{"user_info":{"auth":1,"status":\#(status)}}"#), streams: .json(#"[{"stream_id":1}]"#))
        #expect(try await load(host: host).count == 1)
    }

    @Test(arguments: [
        #"[]"#, #""text""#, "{}", #"{"user_info":[]}"#, #"{"user_info":"x"}"#, #"{"user_info":{}}"#,
        #"{"user_info":{"status":"Active"}}"#, #"{"server_info":{}}"#,
    ])
    func anAccountReplyWithoutUserInfoAuthIsNotXtream(body: String) async throws {
        let host = StubURLProtocol.uniqueHost()
        try XtreamStub.register(host: host, account: .json(body))
        #expect(await failure(host: host) == .serverInvalid)
    }

    @Test(arguments: ["", "<html><body>Welcome</body></html>", "{not json", "null"])
    func anUnreadableAccountReplyIsInvalid(body: String) async throws {
        let host = StubURLProtocol.uniqueHost()
        try XtreamStub.register(host: host, account: .json(body))
        #expect(await failure(host: host) == .serverInvalid)
    }

    // MARK: - HTTP failures

    @Test(arguments: [401, 403])
    func aRejectedStatusIsARejectedSignIn(status: Int) async throws {
        let host = StubURLProtocol.uniqueHost()
        try XtreamStub.register(host: host, account: .status(status))
        #expect(await failure(host: host) == .credentialsRejected)
    }

    @Test(arguments: [301, 302, 307, 400, 404, 429, 500, 503])
    func otherStatusesOnTheAccountCallAreConnectionFailures(status: Int) async throws {
        let host = StubURLProtocol.uniqueHost()
        try XtreamStub.register(host: host, account: .status(status))
        #expect(await failure(host: host) == .connection)
    }

    @Test(arguments: [401, 403])
    func aRejectedStatusOnTheStreamListIsARejectedSignIn(status: Int) async throws {
        let host = StubURLProtocol.uniqueHost()
        try XtreamStub.register(host: host, streams: .status(status))
        #expect(await failure(host: host) == .credentialsRejected)
    }

    @Test(arguments: [302, 404, 500])
    func otherStatusesOnTheStreamListAreConnectionFailures(status: Int) async throws {
        let host = StubURLProtocol.uniqueHost()
        try XtreamStub.register(host: host, streams: .status(status))
        #expect(await failure(host: host) == .connection)
    }

    @Test func anUnreachableServerIsAConnectionFailure() async {
        #expect(await failure(host: StubURLProtocol.uniqueHost()) == .connection)
    }

    // MARK: - Streams

    @Test(arguments: ["{}", #""text""#, "null", "<html></html>", "", "{broken"])
    func aStreamListThatIsNotAnArrayIsInvalid(body: String) async throws {
        let host = StubURLProtocol.uniqueHost()
        try XtreamStub.register(host: host, streams: .json(body))
        #expect(await failure(host: host) == .serverInvalid)
    }

    @Test(arguments: ["[]", #"[{"name":"No id"}]"#, "[1, 2, null]", #"[{"stream_id":"  "},{"stream_id":null}]"#])
    func noUsableStreamsIsEmpty(body: String) async throws {
        let host = StubURLProtocol.uniqueHost()
        try XtreamStub.register(host: host, streams: .json(body))
        #expect(await failure(host: host) == .empty)
    }

    @Test func idsAndNamesMayBeAnyScalar() async throws {
        let host = StubURLProtocol.uniqueHost()
        try XtreamStub.register(host: host, streams: .json("""
        [{"stream_id": 12, "name": 42}, {"stream_id": "13", "name": "  "}, {"stream_id": "x y", "name": "Spaced"}]
        """))
        let channels = try await load(host: host)
        #expect(channels.map(\.name) == ["42", "Live channel 13", "Spaced"])
        #expect(channels.map { String($0.streamURL.absoluteString.split(separator: "/").last!) } == ["12.m3u8", "13.m3u8", "x%20y.m3u8"])
    }

    // MARK: - Categories

    @Test(arguments: [
        XtreamReply.status(401), .status(403), .status(404), .status(500), .status(302),
        .json("{broken"), .json("{}"), .json("null"), .json(""),
    ])
    func missingOrBrokenCategoriesFallBackToUncategorized(categories: XtreamReply) async throws {
        let host = StubURLProtocol.uniqueHost()
        try XtreamStub.register(host: host, categories: categories)
        let channels = try await load(host: host)
        #expect(channels.count == 5)
        #expect(channels.allSatisfy { $0.group == "Uncategorized" })
    }

    @Test func categoryIDsMatchIgnoringCaseAndLaterOnesWin() async throws {
        let host = StubURLProtocol.uniqueHost()
        try XtreamStub.register(
            host: host,
            categories: .json("""
            [{"category_id":"AbC","category_name":"First"},{"category_id":"abc","category_name":"Second"},
             {"category_id":"x","category_name":"X"}, {"category_id":"x","category_name":"  "}]
            """),
            streams: .json(#"[{"stream_id":1,"category_id":"ABC"},{"stream_id":2,"category_id":"x"},{"stream_id":3}]"#))
        #expect(try await load(host: host).map(\.group) == ["Second", "X", "Uncategorized"])
    }

    // MARK: - Redirects, timeouts and cancellation

    @Test func apiRedirectsAreNotFollowed() async throws {
        let target = StubURLProtocol.uniqueHost()
        ScriptedURLProtocol.register(host: target) { _ in
            .response(body: Data(XtreamStub.account.utf8))
        }
        let host = StubURLProtocol.uniqueHost()
        ScriptedURLProtocol.register(host: host) { _ in
            .redirect(to: URL(string: "https://\(target)/player_api.php")!)
        }
        let source = XtreamCodesSource(
            credentials: XtreamStub.credentials(host: host), session: ScriptedURLProtocol.makeSession())
        await #expect(throws: XtreamLoadError(.connection)) { try await source.load() }
        #expect(ScriptedURLProtocol.requests(host: target).isEmpty, "the redirect target was never contacted")
    }

    @Test func aRedirectedCategoryCallIsIgnoredNotFollowed() async throws {
        let target = StubURLProtocol.uniqueHost()
        ScriptedURLProtocol.register(host: target) { _ in .response(body: Data(#"[{"category_id":"1","category_name":"Hidden"}]"#.utf8)) }
        let host = StubURLProtocol.uniqueHost()
        ScriptedURLProtocol.register(host: host) { request in
            switch XtreamStub.queryValue("action", in: request) {
            case nil: .response(body: Data(XtreamStub.account.utf8))
            case "get_live_categories": .redirect(to: URL(string: "https://\(target)/cats")!)
            default: .response(body: Data(#"[{"stream_id":1,"category_id":"1"}]"#.utf8))
            }
        }
        let channels = try await XtreamCodesSource(
            credentials: XtreamStub.credentials(host: host), session: ScriptedURLProtocol.makeSession()).load()
        #expect(channels.map(\.group) == ["Uncategorized"])
        #expect(ScriptedURLProtocol.requests(host: target).isEmpty)
    }

    // MARK: - Byte budget

    /// Answers each API call from `bodies` (by action), announcing `lengths` where given.
    private func budgetSource(
        bodies: [String?: String], status: [String?: Int] = [:], lengths: [String?: Int] = [:], maximumBytes: Int
    ) -> XtreamCodesSource {
        let host = StubURLProtocol.uniqueHost()
        StubURLProtocol.register(host: host) { request in
            let action = XtreamStub.queryValue("action", in: request)
            let headers = lengths[action].map { ["Content-Length": "\($0)"] } ?? [:]
            return (StubURLProtocol.response(request, status: status[action] ?? 200, headers: headers),
                    Data((bodies[action] ?? "[]").utf8))
        }
        return XtreamCodesSource(
            credentials: XtreamStub.credentials(host: host), session: StubURLProtocol.makeSession(),
            timeoutSeconds: 25, maximumBytes: maximumBytes)
    }

    @Test func aStreamListOverTheBudgetIsAConnectionFailure() async throws {
        let streams = #"[{"name":"A","stream_id":1}]"# + String(repeating: " ", count: 2000)
        let source = budgetSource(bodies: [nil: XtreamStub.account, "get_live_streams": streams], maximumBytes: 1000)
        await #expect(throws: XtreamLoadError(.connection)) { try await source.load() }
    }

    @Test func anAnnouncedLengthOverTheBudgetIsAConnectionFailure() async throws {
        let source = budgetSource(
            bodies: [nil: XtreamStub.account, "get_live_streams": #"[{"stream_id":1}]"#],
            lengths: ["get_live_streams": SourceHTTP.maximumBodyBytes + 1],
            maximumBytes: SourceHTTP.maximumBodyBytes)
        await #expect(throws: XtreamLoadError(.connection)) { try await source.load() }
    }

    @Test func oversizedCategoriesAreSkippedLikeAnyCategoryFailure() async throws {
        let source = budgetSource(
            bodies: [nil: XtreamStub.account, "get_live_categories": "[]" + String(repeating: " ", count: 2000),
                     "get_live_streams": #"[{"name":"A","stream_id":1,"category_id":"1"}]"#],
            maximumBytes: 1000)
        #expect(try await source.load().map(\.group) == ["Uncategorized"])
    }

    /// A rejected sign-in stays a rejected sign-in, however long the answer claims to be.
    @Test func aRejectionWithAnOversizedBodyIsStillARejection() async throws {
        let source = budgetSource(
            bodies: [nil: String(repeating: "x", count: 2000)], status: [nil: 401], lengths: [nil: 2000],
            maximumBytes: 1000)
        await #expect(throws: XtreamLoadError(.credentialsRejected)) { try await source.load() }
    }

    private func scriptedSource(
        host: String, hanging hungAction: String??, timeout: Double = 0.2
    ) -> XtreamCodesSource {
        ScriptedURLProtocol.register(host: host) { request in
            let action = XtreamStub.queryValue("action", in: request)
            if let hungAction, hungAction == action { return .hang }
            switch action {
            case nil: return .response(body: Data(XtreamStub.account.utf8))
            case "get_live_categories": return .response(body: Data(#"[{"category_id":"1","category_name":"News"}]"#.utf8))
            default: return .response(body: Data(#"[{"stream_id":1,"category_id":"1"}]"#.utf8))
            }
        }
        return XtreamCodesSource(
            credentials: XtreamStub.credentials(host: host), session: ScriptedURLProtocol.makeSession(), timeoutSeconds: timeout)
    }

    @Test func aTimedOutAccountCallIsAConnectionFailure() async throws {
        let source = scriptedSource(host: StubURLProtocol.uniqueHost(), hanging: .some(nil))
        await #expect(throws: XtreamLoadError(.connection)) { try await source.load() }
    }

    @Test func aTimedOutStreamListIsAConnectionFailure() async throws {
        let source = scriptedSource(host: StubURLProtocol.uniqueHost(), hanging: "get_live_streams")
        await #expect(throws: XtreamLoadError(.connection)) { try await source.load() }
    }

    @Test func aTimedOutCategoryCallJustMeansNoCategories() async throws {
        let source = scriptedSource(host: StubURLProtocol.uniqueHost(), hanging: "get_live_categories")
        #expect(try await source.load().map(\.group) == ["Uncategorized"])
    }

    @Test func allThreeCallsWorkUnderTheTimeout() async throws {
        let source = scriptedSource(host: StubURLProtocol.uniqueHost(), hanging: nil)
        #expect(try await source.load().map(\.group) == ["News"])
    }

    @Test func cancellingTheCallerIsNotAConnectionFailure() async throws {
        let host = StubURLProtocol.uniqueHost()
        ScriptedURLProtocol.register(host: host) { _ in .hang }
        let source = XtreamCodesSource(credentials: XtreamStub.credentials(host: host), session: ScriptedURLProtocol.makeSession())
        let task = Task { try await source.load() }
        try await Task.sleep(nanoseconds: 100_000_000)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func cancellingDuringTheCategoryCallIsNotSwallowed() async throws {
        let host = StubURLProtocol.uniqueHost()
        ScriptedURLProtocol.register(host: host) { request in
            XtreamStub.queryValue("action", in: request) == nil ? .response(body: Data(XtreamStub.account.utf8)) : .hang
        }
        let source = XtreamCodesSource(credentials: XtreamStub.credentials(host: host), session: ScriptedURLProtocol.makeSession())
        let task = Task { try await source.load() }
        try await Task.sleep(nanoseconds: 150_000_000)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

extension XtreamReply: CustomTestStringConvertible {
    var testDescription: String { "HTTP \(status) \(body.prefix(12))" }
}
