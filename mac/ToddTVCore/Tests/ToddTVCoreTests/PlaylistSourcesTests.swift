import Foundation
import Testing
@testable import ToddTVCore

// MARK: - FilePlaylistSource

@Suite struct FilePlaylistSourceTests {
    @Test func loadsAPlaylistFile() async throws {
        let folder = try TemporaryDirectory()
        let file = try folder.write(
            "#EXTM3U\n#EXTINF:-1 group-title=\"G\",A\nhttps://x.example.com/a.m3u8\nrelative.m3u8\n", to: "list.m3u")
        let channels = try await FilePlaylistSource(fileURL: file).load()
        // The relative entry resolves against the file's own address, so it is not an http(s) channel.
        #expect(channels.map(\.name) == ["A"])
        #expect(channels.map(\.group) == ["G"])
    }

    @Test func refusesAnHLSMediaPlaylist() async throws {
        let folder = try TemporaryDirectory()
        let file = try folder.write(SourcesFixtures.data("sources-hls-media.m3u8"), to: "stream.m3u8")
        await #expect(throws: InvalidDataError("Local HLS media playlists are not channel catalogs.")) {
            try await FilePlaylistSource(fileURL: file).load()
        }
    }

    @Test func refusesAnHTMLFile() async throws {
        let folder = try TemporaryDirectory()
        let file = try folder.write("<!DOCTYPE html><html></html>", to: "page.m3u")
        await #expect(throws: InvalidDataError("The response was not a playlist.")) {
            try await FilePlaylistSource(fileURL: file).load()
        }
    }

    @Test func aMissingFileThrows() async throws {
        let folder = try TemporaryDirectory()
        await #expect(throws: (any Error).self) {
            try await FilePlaylistSource(fileURL: folder.file("missing.m3u")).load()
        }
    }

    @Test func byteOrderMarksAreDroppedAndUTF16Reads() async throws {
        let folder = try TemporaryDirectory()
        let text = "#EXTINF:-1,Caf\u{E9}\nhttps://x.example.com/a.m3u8\n"
        let utf8 = try folder.write(Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8), to: "utf8.m3u")
        let utf16 = try folder.write(
            Data([0xFF, 0xFE]) + text.data(using: .utf16LittleEndian)!, to: "utf16.m3u")
        let utf16BigEndian = try folder.write(
            Data([0xFE, 0xFF]) + text.data(using: .utf16BigEndian)!, to: "utf16be.m3u")
        for file in [utf8, utf16, utf16BigEndian] {
            let channels = try await FilePlaylistSource(fileURL: file).load()
            #expect(channels.map(\.name) == ["Caf\u{E9}"], "\(file.lastPathComponent)")
        }
    }

    @Test func invalidBytesBecomeReplacementCharactersInsteadOfFailing() async throws {
        let folder = try TemporaryDirectory()
        let bytes = Data("#EXTINF:-1,Bad ".utf8) + Data([0xFF]) + Data("\nhttps://x.example.com/a.m3u8\n".utf8)
        let channels = try await FilePlaylistSource(fileURL: folder.write(bytes, to: "bad.m3u")).load()
        #expect(channels.map(\.name) == ["Bad \u{FFFD}"])
    }

    @Test func theBundledDemoPlaylistParses() async throws {
        let demo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Assets/public-starter.m3u")
        try #require(FileManager.default.fileExists(atPath: demo.path), "Assets/public-starter.m3u not found")
        let channels = try await FilePlaylistSource(fileURL: demo).load()
        #expect(channels.count >= 5)
        #expect(channels.allSatisfy { ["http", "https"].contains($0.streamURL.scheme) })
    }
}

// MARK: - HTTPPlaylistSource

@Suite struct HTTPPlaylistSourceTests {
    /// One stubbed playlist address, with `path` after a unique host.
    private func serve(
        _ body: Data, path: String, status: Int = 200, headers: [String: String] = [:]
    ) -> (url: URL, host: String, session: URLSession) {
        let host = StubURLProtocol.uniqueHost()
        StubURLProtocol.register(host: host) { request in
            (StubURLProtocol.response(request, status: status, headers: headers), body)
        }
        return (URL(string: "https://\(host)\(path)")!, host, StubURLProtocol.makeSession())
    }

    private let catalog = Data("""
    #EXTM3U
    #EXTINF:-1 group-title="News;Sports",A
    https://x.example.com/a.m3u8
    #EXTINF:-1,B
    https://x.example.com/b.m3u8
    #EXTINF:-1 group-title=" ; ",C
    https://x.example.com/c.m3u8
    """.utf8)

    @Test func prefixesEveryGroupWithTheFileName() async throws {
        let (url, _, session) = serve(catalog, path: "/languages/eng.m3u")
        let channels = try await HTTPPlaylistSource(url: url, session: session).load()
        #expect(channels.map(\.group) == [
            "eng -- News;eng -- Sports", "eng -- Uncategorized", "eng -- Uncategorized",
        ])
        // The favorite identity is taken from the group as the playlist wrote it, before the prefix,
        // and uses the stream's host (not the playlist's).
        #expect(channels[0].favoriteIdentity == "m3u|x.example.com|A|NEWS;SPORTS")
        #expect(channels[1].favoriteIdentity == "m3u|x.example.com|B|UNCATEGORIZED")
    }

    @Test func otherAddressesKeepTheirGroupsAndHaveNoStoredIdentity() async throws {
        let (url, _, session) = serve(catalog, path: "/get.php?type=m3u")
        let channels = try await HTTPPlaylistSource(url: url, session: session).load()
        #expect(channels.map(\.group) == ["News;Sports", "Uncategorized", " ; "])
        #expect(channels.allSatisfy { $0.favoriteIdentity == nil })
    }

    @Test(arguments: [
        ("https://h.example.com/a/eng.m3u", "eng"),
        ("https://h.example.com/Daily%20News.M3U8", "Daily News"),
        ("https://h.example.com/a;b.m3u", "a b"),
        ("https://h.example.com/archive.tar.m3u", "archive.tar"),
        ("https://h.example.com/%20%20.m3u8", nil),
        ("https://h.example.com/.m3u", nil),
        ("https://h.example.com/list.txt", nil),
        ("https://h.example.com/list", nil),
        ("https://h.example.com/x.m3u/", nil),
        ("https://h.example.com/", nil),
        ("https://h.example.com", nil),
        ("https://h.example.com/get?name=a.m3u", nil),
        ("https://h.example.com/x.m3u9", nil),
    ] as [(String, String?)])
    func playlistNameFollowsThePathOfTheAddress(address: String, expected: String?) throws {
        #expect(HTTPPlaylistSource.playlistName(of: try #require(URL(string: address))) == expected)
    }

    @Test func prefixingHandlesEmptyAndBlankGroups() {
        #expect(HTTPPlaylistSource.prefixGroups("A;B", with: "n") == "n -- A;n -- B")
        #expect(HTTPPlaylistSource.prefixGroups(" A ; ; B ", with: "n") == "n -- A;n -- B")
        #expect(HTTPPlaylistSource.prefixGroups("", with: "n") == "n -- Uncategorized")
        #expect(HTTPPlaylistSource.prefixGroups(" ; ", with: "n") == "n -- Uncategorized")
    }

    @Test func theNameComesFromTheRequestedAddressBeforeTheFinalOne() async throws {
        let host = StubURLProtocol.uniqueHost()
        ScriptedURLProtocol.register(host: host) { request in
            switch request.url?.path {
            case "/first.m3u": .redirect(to: URL(string: "https://\(host)/second.m3u")!)
            default: .response(body: Data("#EXTINF:-1,A\nhttps://x.example.com/a.m3u8".utf8))
            }
        }
        let source = HTTPPlaylistSource(url: URL(string: "https://\(host)/first.m3u")!, session: ScriptedURLProtocol.makeSession())
        #expect(try await source.load().map(\.group) == ["first -- Uncategorized"])
    }

    @Test func theFinalAddressAfterRedirectsNamesTheListAndResolvesRelativeEntries() async throws {
        let host = StubURLProtocol.uniqueHost()
        ScriptedURLProtocol.register(host: host) { request in
            switch request.url?.path {
            case "/get": .redirect(to: URL(string: "https://\(host)/lists/final.m3u")!)
            default: .response(body: Data("#EXTM3U\n#EXTINF:-1 group-title=\"G\",A\nstreams/a.m3u8".utf8))
            }
        }
        let source = HTTPPlaylistSource(url: URL(string: "https://\(host)/get?id=7")!, session: ScriptedURLProtocol.makeSession())
        let channels = try await source.load()
        #expect(channels.map(\.group) == ["final -- G"])
        #expect(channels.map(\.streamURL.absoluteString) == ["https://\(host)/lists/streams/a.m3u8"])
        #expect(ScriptedURLProtocol.requests(host: host).count == 2, "the redirect was followed")
    }

    @Test func anHLSManifestIsOneDirectStreamNamedAfterTheHost() async throws {
        let manifest = try SourcesFixtures.data("sources-hls-master.m3u8")
        let (url, host, session) = serve(manifest, path: "/live/index.m3u8")
        let channels = try await HTTPPlaylistSource(url: url, session: session).load()
        #expect(channels.count == 1)
        #expect(channels[0].name == host)
        #expect(channels[0].group == "Direct stream")
        #expect(channels[0].streamURL == url)
    }

    @Test func aDirectStreamUsesTheFinalAddress() async throws {
        let host = StubURLProtocol.uniqueHost()
        let manifest = try SourcesFixtures.data("sources-hls-media.m3u8")
        ScriptedURLProtocol.register(host: host) { request in
            request.url?.path == "/short"
                ? .redirect(to: URL(string: "https://\(host)/long/path/index.m3u8")!)
                : .response(body: manifest)
        }
        let channels = try await HTTPPlaylistSource(
            url: URL(string: "https://\(host)/short")!, session: ScriptedURLProtocol.makeSession()).load()
        #expect(channels.map(\.streamURL.absoluteString) == ["https://\(host)/long/path/index.m3u8"])
    }

    @Test func anHTMLPageIsNotAPlaylist() async throws {
        let (url, _, session) = serve(Data("<html><body>Login</body></html>".utf8), path: "/list.m3u")
        await #expect(throws: InvalidDataError("The response was not a playlist.")) {
            try await HTTPPlaylistSource(url: url, session: session).load()
        }
    }

    @Test(arguments: [301, 400, 401, 403, 404, 500, 503])
    func anErrorStatusThrows(status: Int) async throws {
        let (url, _, session) = serve(catalog, path: "/list.m3u", status: status)
        await #expect(throws: SourceHTTP.StatusError(statusCode: status)) {
            try await HTTPPlaylistSource(url: url, session: session).load()
        }
    }

    // MARK: Byte budget

    @Test func aBodyOverTheBudgetFailsAndOneAtTheBudgetLoads() async throws {
        let exact = catalog + Data(repeating: 0x20, count: 1000 - catalog.count)
        let (url, _, session) = serve(exact, path: "/list.m3u")
        let atBudget = HTTPPlaylistSource(url: url, session: session, timeoutSeconds: 25, maximumBytes: 1000)
        #expect(try await atBudget.load().count == 3)

        let over = serve(exact + Data(" ".utf8), path: "/list.m3u")
        let overBudget = HTTPPlaylistSource(url: over.url, session: over.session, timeoutSeconds: 25, maximumBytes: 1000)
        await #expect(throws: SourceHTTP.TooLargeError()) { try await overBudget.load() }
    }

    @Test func anAnnouncedLengthOverTheBudgetFailsBeforeTheBody() async throws {
        let (url, _, session) = serve(catalog, path: "/list.m3u", headers: ["Content-Length": "1001"])
        let source = HTTPPlaylistSource(url: url, session: session, timeoutSeconds: 25, maximumBytes: 1000)
        await #expect(throws: SourceHTTP.TooLargeError()) { try await source.load() }
    }

    @Test func theRealBudgetIs256MiB() async throws {
        #expect(SourceHTTP.maximumBodyBytes == 256 * 1024 * 1024)
        let announced = "\(SourceHTTP.maximumBodyBytes + 1)"
        let (url, _, session) = serve(catalog, path: "/list.m3u", headers: ["Content-Length": announced])
        await #expect(throws: SourceHTTP.TooLargeError()) { try await HTTPPlaylistSource(url: url, session: session).load() }
    }

    /// The status still decides first: an error answer fails with its status, however long its body.
    @Test func anErrorStatusWinsOverAnOversizedBody() async throws {
        let (url, _, session) = serve(
            Data(repeating: 0x41, count: 5000), path: "/list.m3u", status: 404, headers: ["Content-Length": "5000"])
        let source = HTTPPlaylistSource(url: url, session: session, timeoutSeconds: 25, maximumBytes: 1000)
        await #expect(throws: SourceHTTP.StatusError(statusCode: 404)) { try await source.load() }
    }

    /// A real server and a body without `Content-Length`: the bytes are counted as they arrive.
    @Test func aStreamedBodyWithoutALengthIsCountedAsItArrives() async throws {
        let body = catalog + Data(repeating: 0x20, count: 3 * 1024 * 1024)
        let server = try await LocalUpstreamServer { _ in .response(body: body, omitLength: true) }
        defer { server.stop() }
        let session = LoopbackTestClient.session()
        let tooSmall = HTTPPlaylistSource(
            url: server.url("/list.m3u"), session: session, timeoutSeconds: 25, maximumBytes: 64 * 1024)
        await #expect(throws: SourceHTTP.TooLargeError()) { try await tooSmall.load() }
        let enough = HTTPPlaylistSource(
            url: server.url("/list.m3u"), session: session, timeoutSeconds: 25, maximumBytes: body.count)
        #expect(try await enough.load().count == 3)
    }

    @Test func aPlaylistWithNoChannelsIsAnEmptyList() async throws {
        let (url, _, session) = serve(Data("#EXTM3U\n".utf8), path: "/list.m3u")
        #expect(try await HTTPPlaylistSource(url: url, session: session).load().isEmpty)
    }

    @Test func aNetworkFailureThrows() async throws {
        let session = StubURLProtocol.makeSession()
        let url = URL(string: "https://\(StubURLProtocol.uniqueHost())/list.m3u")!
        await #expect(throws: URLError.self) {
            try await HTTPPlaylistSource(url: url, session: session).load()
        }
    }

    @Test func aRequestThatNeverAnswersTimesOut() async throws {
        let host = StubURLProtocol.uniqueHost()
        ScriptedURLProtocol.register(host: host) { _ in .hang }
        let source = HTTPPlaylistSource(
            url: URL(string: "https://\(host)/list.m3u")!, session: ScriptedURLProtocol.makeSession(), timeoutSeconds: 0.2)
        await #expect(throws: TimeoutError.self) { try await source.load() }
    }

    @Test func cancellingTheCallerThrowsCancellationError() async throws {
        let host = StubURLProtocol.uniqueHost()
        ScriptedURLProtocol.register(host: host) { _ in .hang }
        let source = HTTPPlaylistSource(url: URL(string: "https://\(host)/list.m3u")!, session: ScriptedURLProtocol.makeSession())
        let task = Task { try await source.load() }
        try await Task.sleep(nanoseconds: 100_000_000)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func theCharsetInContentTypeDecidesTheText() async throws {
        let latin1 = "#EXTINF:-1,Caf\u{E9}\nhttps://x.example.com/a.m3u8".data(using: .isoLatin1)!
        let (url, _, session) = serve(latin1, path: "/list.m3u", headers: ["Content-Type": "text/plain; charset=ISO-8859-1"])
        #expect(try await HTTPPlaylistSource(url: url, session: session).load().map(\.name) == ["Caf\u{E9}"])
    }

    @Test func withoutACharsetTheTextIsUTF8AndABOMIsDropped() async throws {
        let body = Data([0xEF, 0xBB, 0xBF]) + Data("#EXTINF:-1,Caf\u{E9}\nhttps://x.example.com/a.m3u8".utf8)
        let (url, _, session) = serve(body, path: "/list.m3u", headers: ["Content-Type": "audio/x-mpegurl"])
        #expect(try await HTTPPlaylistSource(url: url, session: session).load().map(\.name) == ["Caf\u{E9}"])
    }

    @Test func anUnknownCharsetFallsBackToUTF8() async throws {
        let (url, _, session) = serve(
            Data("#EXTINF:-1,A\nhttps://x.example.com/a.m3u8".utf8), path: "/list.m3u",
            headers: ["Content-Type": "text/plain; charset=made-up-9"])
        #expect(try await HTTPPlaylistSource(url: url, session: session).load().map(\.name) == ["A"])
    }

    @Test func theDefaultCatalogIsTheIPTVOrgEnglishList() {
        #expect(HTTPPlaylistSource.iptvOrgEnglishURL.absoluteString == "https://iptv-org.github.io/iptv/languages/eng.m3u")
    }
}

// MARK: - ConfiguredPlaylistsSource

@Suite struct ConfiguredPlaylistsSourceTests {
    private func playlist(host: String, path: String = "/list.m3u", body: Data = singleChannelPlaylist()) -> URL {
        StubURLProtocol.register(host: host) { request in (StubURLProtocol.ok(request), body) }
        return URL(string: "https://\(host)\(path)")!
    }

    @Test func loadsAccountsFirstThenPlaylistsEachInOrder() async throws {
        let accountHost = StubURLProtocol.uniqueHost()
        try XtreamStub.register(host: accountHost, streams: .json(#"[{"name":"X One","stream_id":1}]"#))
        let first = playlist(host: StubURLProtocol.uniqueHost(), path: "/first.m3u", body: singleChannelPlaylist(name: "P1"))
        let second = playlist(host: StubURLProtocol.uniqueHost(), path: "/second.m3u", body: singleChannelPlaylist(name: "P2"))
        let source = ConfiguredPlaylistsSource(
            configuration: PlaylistConfiguration(
                accounts: [XtreamStub.profile(host: accountHost, label: "Provider")], playlistURLs: [first, second]),
            session: StubURLProtocol.makeSession())

        let channels = try await source.load()
        #expect(channels.map(\.name) == ["X One", "P1", "P2"])
        // Accounts are prefixed with their label, playlists with their file name.
        #expect(channels.map(\.group) == ["Provider — Uncategorized", "first -- Group", "second -- Group"])
        #expect(source.sourceCount == 3)
        #expect(source.successfulSourceCount == 3)
    }

    @Test func aFailingSourceDoesNotHideTheOthers() async throws {
        let rejected = StubURLProtocol.uniqueHost()
        try XtreamStub.register(host: rejected, account: .status(401))
        let broken = StubURLProtocol.uniqueHost()
        StubURLProtocol.register(host: broken) { request in (StubURLProtocol.response(request, status: 500), Data()) }
        let empty = playlist(host: StubURLProtocol.uniqueHost(), body: Data("#EXTM3U\n".utf8))
        let html = playlist(host: StubURLProtocol.uniqueHost(), body: Data("<html></html>".utf8))
        let good = playlist(host: StubURLProtocol.uniqueHost(), path: "/good.m3u")

        let source = ConfiguredPlaylistsSource(
            configuration: PlaylistConfiguration(
                accounts: [XtreamStub.profile(host: rejected)],
                playlistURLs: [URL(string: "https://\(broken)/list.m3u")!, empty, html, good]),
            session: StubURLProtocol.makeSession())

        let channels = try await source.load()
        #expect(channels.count == 1)
        #expect(source.sourceCount == 5)
        #expect(source.successfulSourceCount == 1, "an empty catalog does not count as loaded")
    }

    @Test func throwsWhenNothingLoads() async throws {
        let broken = StubURLProtocol.uniqueHost()
        StubURLProtocol.register(host: broken) { request in (StubURLProtocol.response(request, status: 503), Data()) }
        let source = ConfiguredPlaylistsSource(
            configuration: PlaylistConfiguration(
                accounts: [], playlistURLs: [URL(string: "https://\(broken)/a.m3u")!, URL(string: "https://\(broken)/b.m3u")!]),
            session: StubURLProtocol.makeSession())
        await #expect(throws: ConfiguredPlaylistsLoadError(sourceCount: 2)) { try await source.load() }
        #expect(source.successfulSourceCount == 0)
    }

    @Test func anEmptyConfigurationThrowsWithZeroSources() async throws {
        let source = ConfiguredPlaylistsSource(
            configuration: PlaylistConfiguration(accounts: [], playlistURLs: []), session: StubURLProtocol.makeSession())
        await #expect(throws: ConfiguredPlaylistsLoadError(sourceCount: 0)) { try await source.load() }
    }

    @Test func atMostFourLoadsRunAtOnce() async throws {
        let host = StubURLProtocol.uniqueHost()
        ScriptedURLProtocol.register(host: host) { request in
            .after(0.05, .response(body: singleChannelPlaylist(name: request.url?.lastPathComponent ?? "x")))
        }
        let urls = (1...10).map { URL(string: "https://\(host)/list\($0).m3u")! }
        let source = ConfiguredPlaylistsSource(
            configuration: PlaylistConfiguration(accounts: [], playlistURLs: urls), session: ScriptedURLProtocol.makeSession())
        let channels = try await source.load()
        #expect(channels.count == 10)
        #expect(source.successfulSourceCount == 10)
        #expect(ScriptedURLProtocol.peakInFlight(host: host) <= 4)
        #expect(ScriptedURLProtocol.peakInFlight(host: host) >= 2, "loads do overlap")
    }

    @Test func cancellingTheCallerStopsTheLoad() async throws {
        let host = StubURLProtocol.uniqueHost()
        ScriptedURLProtocol.register(host: host) { _ in .hang }
        let source = ConfiguredPlaylistsSource(
            configuration: PlaylistConfiguration(accounts: [], playlistURLs: [URL(string: "https://\(host)/a.m3u")!]),
            session: ScriptedURLProtocol.makeSession())
        let task = Task { try await source.load() }
        try await Task.sleep(nanoseconds: 100_000_000)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

// MARK: - Shared helpers

@Suite struct LimitedConcurrencyTests {
    private actor Counter {
        private(set) var open = 0
        private(set) var peak = 0
        func enter() { open += 1; peak = max(peak, open) }
        func leave() { open -= 1 }
    }

    @Test func runsAtMostLimitJobsAndKeepsJobOrder() async throws {
        let counter = Counter()
        let results = try await LimitedConcurrency.run(count: 12, limit: 4) { index in
            await counter.enter()
            // Later jobs finish first, so order comes from the index, not from completion.
            try await Task.sleep(nanoseconds: UInt64(12 - index) * 3_000_000)
            await counter.leave()
            return index * 10
        }
        #expect(results == (0..<12).map { $0 * 10 })
        #expect(await counter.peak <= 4)
        #expect(await counter.peak >= 2)
    }

    @Test func noJobsIsNoResults() async throws {
        #expect(try await LimitedConcurrency.run(count: 0, limit: 4) { $0 }.isEmpty)
    }

    @Test func aThrownErrorEndsTheRun() async throws {
        await #expect(throws: CancellationError.self) {
            _ = try await LimitedConcurrency.run(count: 6, limit: 2) { index -> Int in
                if index == 1 { throw CancellationError() }
                try await Task.sleep(nanoseconds: 50_000_000)
                return index
            }
        }
    }
}

@Suite struct SourceTextTests {
    @Test func decodesByteOrderMarksAndDefaultsToUTF8() {
        let text = "A\u{E9}\u{1F600}"
        #expect(SourceText.decode(Data(text.utf8)) == text)
        #expect(SourceText.decode(Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8)) == text)
        #expect(SourceText.decode(Data([0xFF, 0xFE]) + text.data(using: .utf16LittleEndian)!) == text)
        #expect(SourceText.decode(Data([0xFE, 0xFF]) + text.data(using: .utf16BigEndian)!) == text)
        #expect(SourceText.decode(Data([0xFF, 0xFE, 0, 0]) + text.data(using: .utf32LittleEndian)!) == text)
        #expect(SourceText.decode(Data([0, 0, 0xFE, 0xFF]) + text.data(using: .utf32BigEndian)!) == text)
        #expect(SourceText.decode(Data()) == "")
    }

    @Test func aDeclaredCharsetWinsOverGuessing() {
        let latin1 = "Caf\u{E9}".data(using: .isoLatin1)!
        #expect(SourceText.decode(latin1, declared: .isoLatin1) == "Caf\u{E9}")
        #expect(SourceText.decode(latin1) == "Caf\u{FFFD}")
        #expect(SourceText.decode(Data([0xEF, 0xBB, 0xBF]) + Data("ok".utf8), declared: .utf8) == "ok")
    }
}
