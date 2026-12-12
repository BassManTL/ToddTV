import Foundation
import Testing
@testable import ToddTVCore

@Suite struct StartupCatalogTests {
    private static let loadingDefault = "Loading IPTV-org English…"
    private static let defaultLoaded = "IPTV-org English"
    private static let loadingDemo = "Loading Local demo…"
    private static let demoLoaded = "Local demo"
    private static let demoFailed = "Could not load Local demo."

    /// A stubbed machine: an empty support folder, a demo file, and a default catalog host.
    private struct Scene {
        let support: TemporaryDirectory
        let assets: TemporaryDirectory
        let demo: URL
        let defaultHost = StubURLProtocol.uniqueHost()
        let log = StatusLog()

        init(demo: String? = "#EXTM3U\n#EXTINF:-1 group-title=\"Demo\",Demo One\nhttps://demo.example.com/1.m3u8\n") throws {
            support = try TemporaryDirectory()
            assets = try TemporaryDirectory()
            self.demo = assets.file("Assets/public-starter.m3u")
            if let demo { try assets.write(demo, to: "Assets/public-starter.m3u") }
        }

        var defaultURL: URL { URL(string: "https://\(defaultHost)/iptv/languages/eng.m3u")! }

        func serveDefault(status: Int = 200, body: Data = singleChannelPlaylist(name: "IPTV One", group: "English")) {
            StubURLProtocol.register(host: defaultHost) { request in (StubURLProtocol.response(request, status: status), body) }
        }

        func writeConfig(_ json: String) throws {
            try support.write(json, to: "xtream.json")
        }

        func run(session: URLSession = StubURLProtocol.makeSession()) async -> StartupCatalogResult {
            let log = log
            return await catalog(session: session).load { log.append($0) }
        }

        func catalog(session: URLSession) -> StartupCatalog {
            StartupCatalog(
                applicationSupportDirectory: support.url, demoPlaylistURL: demo,
                defaultPlaylistURL: defaultURL, session: session)
        }
    }

    private func accountJSON(host: String, name: String? = nil) -> String {
        let label = name.map { #""name":"\#($0)","# } ?? ""
        return #"{\#(label)"serverUrl":"https://\#(host)","username":"u","password":"p"}"#
    }

    private func serveXtream(host: String, streams: String = #"[{"name":"One","stream_id":1,"category_id":"1"}]"#) throws {
        try XtreamStub.register(
            host: host, categories: .json(#"[{"category_id":"1","category_name":"News"}]"#), streams: .json(streams))
    }

    // MARK: - No configuration file

    @Test func loadsTheDefaultCatalog() async throws {
        let scene = try Scene()
        scene.serveDefault()
        let result = await scene.run()
        #expect(result.channels?.map(\.name) == ["IPTV One"])
        #expect(result.status == Self.defaultLoaded)
        #expect(!result.isCancelled)
        #expect(scene.log.all == [Self.loadingDefault, Self.defaultLoaded])
    }

    @Test(arguments: [500, 404, 403])
    func fallsBackToTheDemoWhenTheDefaultCatalogIsDown(status: Int) async throws {
        let scene = try Scene()
        scene.serveDefault(status: status)
        let result = await scene.run()
        #expect(result.channels?.map(\.name) == ["Demo One"])
        #expect(result.status == Self.demoLoaded)
        #expect(scene.log.all == [Self.loadingDefault, Self.loadingDemo, Self.demoLoaded])
    }

    @Test func fallsBackToTheDemoWhenTheDefaultHostIsUnreachable() async throws {
        let scene = try Scene()
        let result = await scene.run()
        #expect(result.channels?.map(\.name) == ["Demo One"])
        #expect(scene.log.all == [Self.loadingDefault, Self.loadingDemo, Self.demoLoaded])
    }

    @Test(arguments: [
        "<html><body>Captive portal</body></html>",
        "#EXTM3U\n# no channels in here\n",
        "#EXTM3U\n#EXTINF:-1,Only rtmp\nrtmp://x.example.com/live\n",
    ])
    func aDefaultCatalogWithNoUsableChannelsFallsBackToTheDemo(body: String) async throws {
        let scene = try Scene()
        scene.serveDefault(body: Data(body.utf8))
        let result = await scene.run()
        #expect(result.channels?.map(\.name) == ["Demo One"])
        #expect(scene.log.all == [Self.loadingDefault, Self.loadingDemo, Self.demoLoaded])
    }

    @Test func aDefaultAddressThatIsOneHLSStreamLoadsAsOneChannel() async throws {
        let scene = try Scene()
        scene.serveDefault(body: try SourcesFixtures.data("sources-hls-master.m3u8"))
        let result = await scene.run()
        #expect(result.channels?.map(\.group) == ["Direct stream"])
        #expect(result.status == Self.defaultLoaded)
    }

    @Test func endsEmptyWhenEvenTheDemoIsMissing() async throws {
        let scene = try Scene(demo: nil)
        scene.serveDefault(status: 500)
        let result = await scene.run()
        #expect(result.channels == nil)
        #expect(result.status == Self.demoFailed)
        #expect(scene.log.all == [Self.loadingDefault, Self.loadingDemo, Self.demoFailed])
    }

    @Test func aDemoThatIsNotACatalogFailsToo() async throws {
        let scene = try Scene(demo: "#EXTM3U\n#EXT-X-TARGETDURATION:6\nseg.ts\n")
        let result = await scene.run()
        #expect(result.channels == nil)
        #expect(result.status == Self.demoFailed)
    }

    // MARK: - A configuration file that cannot be used

    @Test(arguments: ["{", "[]", "{}", #"{"accounts":[]}"#, #"{"serverUrl":"https://x.example.com","username":"u"}"#])
    func anInvalidFileKeepsItsReasonNextToTheDefaultCatalog(json: String) async throws {
        let scene = try Scene()
        scene.serveDefault()
        try scene.writeConfig(json)
        let result = await scene.run()
        #expect(result.channels?.map(\.name) == ["IPTV One"])
        #expect(result.status == "Xtream account file could not be used. Default channels loaded.")
        #expect(scene.log.all == [
            Self.loadingDefault, Self.defaultLoaded, "Xtream account file could not be used. Default channels loaded.",
        ])
    }

    @Test func anInvalidFileWithTheDefaultDownLoadsTheDemo() async throws {
        let scene = try Scene()
        scene.serveDefault(status: 503)
        try scene.writeConfig("{")
        let result = await scene.run()
        #expect(result.channels?.map(\.name) == ["Demo One"])
        #expect(scene.log.all == [
            Self.loadingDefault, Self.loadingDemo, Self.demoLoaded, "Xtream account file could not be used. Default channels loaded.",
        ])
    }

    @Test func anInvalidFileWithNothingAvailableShowsOnlyTheReason() async throws {
        let scene = try Scene(demo: nil)
        scene.serveDefault(status: 503)
        try scene.writeConfig("{")
        let result = await scene.run()
        #expect(result.channels == nil)
        #expect(result.status == "Xtream account file could not be used.")
        #expect(scene.log.all == [
            Self.loadingDefault, Self.loadingDemo, Self.demoFailed, "Xtream account file could not be used.",
        ])
    }

    // MARK: - A working configuration

    @Test func oneAccountLoadsWithTheProvidersGroupsAndNoPrefix() async throws {
        let scene = try Scene()
        let host = StubURLProtocol.uniqueHost()
        try serveXtream(host: host)
        try scene.writeConfig(accountJSON(host: host, name: "Home"))
        let result = await scene.run()
        #expect(result.channels?.map(\.group) == ["News"])
        #expect(result.status == "Xtream live TV")
        #expect(scene.log.all == ["Loading Xtream live TV…", "Xtream live TV"])
    }

    @Test func anAccountsArrayWithOneAccountBehavesLikeOne() async throws {
        let scene = try Scene()
        let host = StubURLProtocol.uniqueHost()
        try serveXtream(host: host)
        try scene.writeConfig(#"{"accounts":[\#(accountJSON(host: host))]}"#)
        let result = await scene.run()
        #expect(result.channels?.map(\.group) == ["News"])
        #expect(result.status == "Xtream live TV")
    }

    @Test func severalAccountsCountThemselves() async throws {
        let scene = try Scene()
        let first = StubURLProtocol.uniqueHost()
        let second = StubURLProtocol.uniqueHost()
        try serveXtream(host: first)
        try serveXtream(host: second)
        try scene.writeConfig(#"{"accounts":[\#(accountJSON(host: first, name: "A")),\#(accountJSON(host: second))]}"#)
        let result = await scene.run()
        #expect(result.channels?.map(\.group) == ["A — News", "Account 2 — News"])
        #expect(result.status == "Xtream live TV — 2 accounts loaded")
        #expect(scene.log.all == ["Loading Xtream live TV…", "Xtream live TV — 2 accounts loaded"])
    }

    @Test func someAccountsFailingIsStillALoad() async throws {
        let scene = try Scene()
        let good = StubURLProtocol.uniqueHost()
        let rejected = StubURLProtocol.uniqueHost()
        try serveXtream(host: good)
        try XtreamStub.register(host: rejected, account: .status(401))
        try scene.writeConfig(#"{"accounts":[\#(accountJSON(host: rejected)),\#(accountJSON(host: good))]}"#)
        let result = await scene.run()
        #expect(result.channels?.count == 1)
        #expect(result.status == "Xtream live TV — 1 of 2 accounts loaded")
    }

    @Test func playlistsAndAccountsLoadAsConfiguredPlaylists() async throws {
        let scene = try Scene()
        let account = StubURLProtocol.uniqueHost()
        let playlist = StubURLProtocol.uniqueHost()
        let broken = StubURLProtocol.uniqueHost()
        try serveXtream(host: account)
        StubURLProtocol.register(host: playlist) { request in (StubURLProtocol.ok(request), singleChannelPlaylist(name: "P")) }
        StubURLProtocol.register(host: broken) { request in (StubURLProtocol.response(request, status: 500), Data()) }
        try scene.writeConfig("""
        {"accounts":[\(accountJSON(host: account, name: "Acct"))],
         "playlists":["https://\(playlist)/mine.m3u","https://\(broken)/x.m3u"]}
        """)
        let result = await scene.run()
        #expect(result.channels?.map(\.group) == ["Acct — News", "mine -- Group"])
        #expect(result.status == "Configured playlists — 2 of 3 sources loaded")
        #expect(scene.log.all == ["Loading Configured playlists…", "Configured playlists — 2 of 3 sources loaded"])
    }

    @Test func aPlaylistsOnlyFileWorksToo() async throws {
        let scene = try Scene()
        let playlist = StubURLProtocol.uniqueHost()
        StubURLProtocol.register(host: playlist) { request in (StubURLProtocol.ok(request), singleChannelPlaylist(name: "P")) }
        try scene.writeConfig(#"{"playlists":["https://\#(playlist)/list.m3u"]}"#)
        let result = await scene.run()
        #expect(result.channels?.count == 1)
        #expect(result.status == "Configured playlists — 1 of 1 sources loaded")
    }

    @Test func aFileBesideTheDemoPlaylistIsNeverRead() async throws {
        // The Windows app also looks beside its executable. The Mac app reads Application Support only, since
        // App Translocation hides a file beside a downloaded app.
        let scene = try Scene()
        let beside = StubURLProtocol.uniqueHost()
        try serveXtream(host: beside)
        scene.serveDefault()
        try scene.assets.write(accountJSON(host: beside), to: "xtream.json")
        let result = await scene.run()
        #expect(result.channels?.map(\.name) == ["IPTV One"])
        #expect(result.status == Self.defaultLoaded)
    }

    // MARK: - A configuration that loads nothing

    @Test(arguments: [
        (XtreamReply.status(401), XtreamReply?.none, "Xtream sign-in was rejected."),
        (XtreamReply.json(#"{"user_info":{"auth":0}}"#), nil, "Xtream sign-in was rejected."),
        (XtreamReply.json("<html>"), nil, "The Xtream server response was invalid."),
        (XtreamReply.json(#"{"user_info":{"auth":1}}"#), XtreamReply.json("[]"), "This Xtream account has no live channels."),
        (XtreamReply.json(#"{"user_info":{"auth":1}}"#), XtreamReply.json("{}"), "The Xtream server response was invalid."),
        (XtreamReply.status(500), nil, "Could not connect to the Xtream service."),
        (XtreamReply.status(302), nil, "Could not connect to the Xtream service."),
    ])
    func oneAccountThatFailsShowsWhyThenLoadsTheDefaultCatalog(
        account: XtreamReply, streams: XtreamReply?, message: String
    ) async throws {
        let scene = try Scene()
        scene.serveDefault()
        let host = StubURLProtocol.uniqueHost()
        try XtreamStub.register(host: host, account: account, streams: streams)
        try scene.writeConfig(accountJSON(host: host))
        let result = await scene.run()
        #expect(result.channels?.map(\.name) == ["IPTV One"])
        #expect(result.status == "Xtream account file could not be loaded. Default channels loaded.")
        #expect(scene.log.all == [
            "Loading Xtream live TV…", message, Self.loadingDefault, Self.defaultLoaded,
            "Xtream account file could not be loaded. Default channels loaded.",
        ])
    }

    // MARK: - Oversized answers

    /// An answer that announces more than the 256 MiB budget, without sending it.
    private static let oversizedLength = ["Content-Length": "\(SourceHTTP.maximumBodyBytes + 1)"]

    @Test func anOversizedDefaultCatalogFallsBackToTheDemo() async throws {
        let scene = try Scene()
        StubURLProtocol.register(host: scene.defaultHost) { request in
            (StubURLProtocol.response(request, status: 200, headers: Self.oversizedLength), singleChannelPlaylist())
        }
        let result = await scene.run()
        #expect(result.channels?.map(\.name) == ["Demo One"])
        #expect(scene.log.all == [Self.loadingDefault, Self.loadingDemo, Self.demoLoaded])
    }

    @Test func anOversizedConfiguredPlaylistCountsAsAFailedSource() async throws {
        let scene = try Scene()
        let account = StubURLProtocol.uniqueHost()
        let huge = StubURLProtocol.uniqueHost()
        try serveXtream(host: account)
        StubURLProtocol.register(host: huge) { request in
            (StubURLProtocol.response(request, status: 200, headers: Self.oversizedLength), singleChannelPlaylist(name: "P"))
        }
        try scene.writeConfig(#"{"accounts":[\#(accountJSON(host: account))],"playlists":["https://\#(huge)/big.m3u"]}"#)
        let result = await scene.run()
        #expect(result.channels?.count == 1)
        #expect(result.status == "Configured playlists — 1 of 2 sources loaded")
    }

    @Test func anOversizedXtreamAnswerIsAConnectionFailureThenTheDefaultCatalog() async throws {
        let scene = try Scene()
        scene.serveDefault()
        let host = StubURLProtocol.uniqueHost()
        StubURLProtocol.register(host: host) { request in
            let isAccountCall = XtreamStub.queryValue("action", in: request) == nil
            return (StubURLProtocol.response(request, status: 200, headers: isAccountCall ? [:] : Self.oversizedLength),
                    Data((isAccountCall ? XtreamStub.account : "[]").utf8))
        }
        try scene.writeConfig(accountJSON(host: host))
        let result = await scene.run()
        #expect(scene.log.all.dropFirst().first == "Could not connect to the Xtream service.")
        #expect(result.channels?.map(\.name) == ["IPTV One"])
        #expect(result.status == "Xtream account file could not be loaded. Default channels loaded.")
    }

    @Test func anUnreachableAccountServerIsAConnectionFailure() async throws {
        let scene = try Scene()
        scene.serveDefault()
        try scene.writeConfig(accountJSON(host: StubURLProtocol.uniqueHost()))
        let result = await scene.run()
        #expect(scene.log.all.dropFirst().first == "Could not connect to the Xtream service.")
        #expect(result.channels?.map(\.name) == ["IPTV One"])
    }

    @Test func severalAccountsThatAllFailShowTheAccountsMessage() async throws {
        let scene = try Scene()
        scene.serveDefault()
        let first = StubURLProtocol.uniqueHost()
        let second = StubURLProtocol.uniqueHost()
        try XtreamStub.register(host: first, account: .status(401))
        try XtreamStub.register(host: second, account: .status(500))
        try scene.writeConfig(#"{"accounts":[\#(accountJSON(host: first)),\#(accountJSON(host: second))]}"#)
        let result = await scene.run()
        #expect(scene.log.all == [
            "Loading Xtream live TV…", "No Xtream accounts could be loaded.", Self.loadingDefault, Self.defaultLoaded,
            "Xtream account file could not be loaded. Default channels loaded.",
        ])
        #expect(result.channels?.map(\.name) == ["IPTV One"])
    }

    @Test func configuredSourcesThatAllFailShowTheSourcesMessage() async throws {
        let scene = try Scene()
        scene.serveDefault()
        let broken = StubURLProtocol.uniqueHost()
        StubURLProtocol.register(host: broken) { request in (StubURLProtocol.response(request, status: 500), Data()) }
        try scene.writeConfig(#"{"playlists":["https://\#(broken)/a.m3u","https://\#(broken)/b.m3u"]}"#)
        let result = await scene.run()
        #expect(scene.log.all == [
            "Loading Configured playlists…", "No configured sources could be loaded.", Self.loadingDefault, Self.defaultLoaded,
            "Xtream account file could not be loaded. Default channels loaded.",
        ])
        #expect(result.channels?.map(\.name) == ["IPTV One"])
    }

    @Test func aFailedConfigurationFallsThroughToTheDemoAndEndsEmptyWhenThatFailsToo() async throws {
        let scene = try Scene()
        scene.serveDefault(status: 500)
        try scene.writeConfig(accountJSON(host: StubURLProtocol.uniqueHost()))
        let withDemo = await scene.run()
        #expect(withDemo.channels?.map(\.name) == ["Demo One"])
        #expect(scene.log.all == [
            "Loading Xtream live TV…", "Could not connect to the Xtream service.", Self.loadingDefault, Self.loadingDemo,
            Self.demoLoaded, "Xtream account file could not be loaded. Default channels loaded.",
        ])

        let bare = try Scene(demo: nil)
        bare.serveDefault(status: 500)
        try bare.writeConfig(accountJSON(host: StubURLProtocol.uniqueHost()))
        let none = await bare.run()
        #expect(none.channels == nil)
        #expect(none.status == "Xtream account file could not be loaded.")
        #expect(bare.log.all.suffix(3) == [Self.loadingDemo, Self.demoFailed, "Xtream account file could not be loaded."])
    }

    @Test func theLastStatusSentIsTheResultStatus() async throws {
        let scene = try Scene()
        scene.serveDefault()
        try scene.writeConfig("{")
        let result = await scene.run()
        #expect(scene.log.all.last == result.status)
    }

    // MARK: - Loading again while a catalog is showing (the Settings window changed the sources)

    @Test func aReloadWithNoFileLoadsThePublicListAgain() async throws {
        let scene = try Scene()
        scene.serveDefault()
        let log = scene.log
        let result = await scene.catalog(session: StubURLProtocol.makeSession())
            .load(fallbackToDefault: false) { log.append($0) }
        #expect(result.channels?.map(\.name) == ["IPTV One"])
        #expect(result.status == Self.defaultLoaded)
        #expect(!result.hasSourcesFile)
    }

    @Test func aReloadWithNoFileStillFallsBackToTheDemo() async throws {
        // Removing every source brings the public list back; with the list down, the demo.
        let scene = try Scene()
        scene.serveDefault(status: 500)
        let log = scene.log
        let result = await scene.catalog(session: StubURLProtocol.makeSession())
            .load(fallbackToDefault: false) { log.append($0) }
        #expect(result.channels?.map(\.name) == ["Demo One"])
        #expect(result.status == Self.demoLoaded)
    }

    @Test func aReloadThatWorksReplacesTheCatalog() async throws {
        let scene = try Scene()
        scene.serveDefault()
        let host = StubURLProtocol.uniqueHost()
        try serveXtream(host: host, streams: #"[{"name":"Mine","stream_id":1}]"#)
        try scene.writeConfig(accountJSON(host: host))
        let log = scene.log
        let result = await scene.catalog(session: StubURLProtocol.makeSession())
            .load(fallbackToDefault: false) { log.append($0) }
        #expect(result.channels?.map(\.name) == ["Mine"])
        #expect(result.status == "Xtream live TV")
        #expect(result.hasSourcesFile)
    }

    @Test(arguments: [
        (XtreamReply.status(401), "Xtream sign-in was rejected."),
        (XtreamReply.json("<html>"), "The Xtream server response was invalid."),
        (XtreamReply.status(500), "Could not connect to the Xtream service."),
    ])
    func aReloadWhoseAccountFailsEndsWithItsOwnTextAndNeverLoadsThePublicList(
        account: XtreamReply, message: String
    ) async throws {
        let scene = try Scene()
        scene.serveDefault()
        let host = StubURLProtocol.uniqueHost()
        try XtreamStub.register(host: host, account: account)
        try scene.writeConfig(accountJSON(host: host))
        let log = scene.log
        let result = await scene.catalog(session: StubURLProtocol.makeSession())
            .load(fallbackToDefault: false) { log.append($0) }
        #expect(result.channels == nil)
        #expect(!result.isCancelled)
        #expect(result.hasSourcesFile)
        #expect(result.status == message)
        #expect(log.all == ["Loading Xtream live TV…", message])
    }

    @Test func aReloadWhoseSourcesAllFailEndsWithTheSourcesText() async throws {
        let scene = try Scene()
        scene.serveDefault()
        let broken = StubURLProtocol.uniqueHost()
        StubURLProtocol.register(host: broken) { request in (StubURLProtocol.response(request, status: 500), Data()) }
        try scene.writeConfig(#"{"playlists":["https://\#(broken)/a.m3u","https://\#(broken)/b.m3u"]}"#)
        let log = scene.log
        let result = await scene.catalog(session: StubURLProtocol.makeSession())
            .load(fallbackToDefault: false) { log.append($0) }
        #expect(result.channels == nil)
        #expect(log.all == ["Loading Configured playlists…", "No configured sources could be loaded."])
    }

    @Test func aReloadOfAFileThatCannotBeReadEndsWithTheReason() async throws {
        let scene = try Scene()
        scene.serveDefault()
        try scene.writeConfig("{")
        let log = scene.log
        let result = await scene.catalog(session: StubURLProtocol.makeSession())
            .load(fallbackToDefault: false) { log.append($0) }
        #expect(result.channels == nil)
        #expect(result.status == "Xtream account file could not be used.")
        #expect(log.all == ["Xtream account file could not be used."])
        #expect(result.hasSourcesFile)
    }

    @Test func theResultSaysWhetherAFileWasThere() async throws {
        let none = try Scene()
        none.serveDefault()
        #expect(await none.run().hasSourcesFile == false)

        let working = try Scene()
        let host = StubURLProtocol.uniqueHost()
        try serveXtream(host: host)
        try working.writeConfig(accountJSON(host: host))
        #expect(await working.run().hasSourcesFile)

        // A file that fails still counts as a file: the person has sources, they just do not work.
        let unusable = try Scene()
        unusable.serveDefault()
        try unusable.writeConfig("{")
        let fallback = await unusable.run()
        #expect(fallback.channels?.map(\.name) == ["IPTV One"])
        #expect(fallback.hasSourcesFile)
    }

    // MARK: - Cancellation

    @Test func cancellingTheDefaultLoadEndsItWithoutFallingBackToTheDemo() async throws {
        let scene = try Scene()
        ScriptedURLProtocol.register(host: scene.defaultHost) { _ in .hang }
        let log = scene.log
        let catalog = scene.catalog(session: ScriptedURLProtocol.makeSession())
        let task = Task { await catalog.load { log.append($0) } }
        try await Task.sleep(nanoseconds: 150_000_000)
        task.cancel()
        let result = await task.value
        #expect(result.isCancelled)
        #expect(result.channels == nil)
        #expect(result.status == Self.loadingDefault)
        #expect(log.all == [Self.loadingDefault])
    }

    @Test func cancellingAConfiguredLoadEndsItWithoutLoadingTheDefaultCatalog() async throws {
        let scene = try Scene()
        scene.serveDefault()
        let host = StubURLProtocol.uniqueHost()
        ScriptedURLProtocol.register(host: host) { _ in .hang }
        try scene.writeConfig(accountJSON(host: host))
        let log = scene.log
        let catalog = scene.catalog(session: ScriptedURLProtocol.makeSession())
        let task = Task { await catalog.load { log.append($0) } }
        try await Task.sleep(nanoseconds: 150_000_000)
        task.cancel()
        let result = await task.value
        #expect(result.isCancelled)
        #expect(result.channels == nil)
        #expect(log.all == ["Loading Xtream live TV…"])
    }

    // MARK: - Texts

    @Test func completionTextsReadLikeTheWindowsWindow() {
        let configuration = PlaylistConfiguration(accounts: [], playlistURLs: [])
        #expect(StartupCatalog.completionText(for: ConfiguredPlaylistsSource(configuration: configuration))
            == "Configured playlists — 0 of 0 sources loaded")
        let one = XtreamAccountsSource(profiles: [XtreamStub.profile(host: "a.test")])
        #expect(StartupCatalog.completionText(for: one) == "Xtream live TV — 0 of 1 accounts loaded")
    }

    @Test func failureTextsCoverEveryReason() {
        #expect(StartupCatalog.failureText(for: .credentialsRejected) == "Xtream sign-in was rejected.")
        #expect(StartupCatalog.failureText(for: .serverInvalid) == "The Xtream server response was invalid.")
        #expect(StartupCatalog.failureText(for: .empty) == "This Xtream account has no live channels.")
        #expect(StartupCatalog.failureText(for: .connection) == "Could not connect to the Xtream service.")
    }

    @Test func theRealDefaultsPointAtTheRightPlaces() {
        let catalog = StartupCatalog(
            applicationSupportDirectory: URL(fileURLWithPath: "/tmp/support"),
            demoPlaylistURL: URL(fileURLWithPath: "/tmp/app/demo.m3u"))
        _ = catalog  // the public initializer, as the app calls it
        #expect(StartupCatalog.defaultApplicationSupportDirectory().lastPathComponent == "ToddTV")
    }
}
