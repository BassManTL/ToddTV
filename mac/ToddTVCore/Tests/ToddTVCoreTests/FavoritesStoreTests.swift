import Darwin
import Foundation
import Testing
@testable import ToddTVCore

@Suite struct FavoriteIdentityTests {
    private func channel(
        _ name: String, group: String = "Group", url: String = "https://example.com/live/1.m3u8", identity: String? = nil
    ) -> Channel {
        Channel(name: name, group: group, streamURL: URL(string: url)!, favoriteIdentity: identity)
    }

    @Test func anM3UChannelIsKnownByHostNameAndGroup() {
        #expect(FavoritesStore.identity(for: channel("News One", group: "News")) == "m3u|example.com|NEWS ONE|NEWS")
    }

    @Test func theAddressPathAndQueryAreNotPartOfTheIdentity() {
        let a = channel("A", url: "https://example.com/live/1.m3u8?token=abc")
        let b = channel("A", url: "https://example.com/other/2.ts")
        #expect(FavoritesStore.identity(for: a) == FavoritesStore.identity(for: b))
    }

    @Test(arguments: [
        ("https://Example.COM/x", "example.com"),
        ("https://example.com:443/x", "example.com"),
        ("http://example.com:80/x", "example.com"),
        ("http://example.com/x", "example.com"),
        ("http://example.com:443/x", "example.com:443"),
        ("https://example.com:80/x", "example.com:80"),
        ("https://example.com:8080/x", "example.com:8080"),
        ("http://192.168.1.5:8000/x", "192.168.1.5:8000"),
        ("http://[::1]:8000/x", "::1:8000"),
    ])
    func theHostIsLowerCaseAndThePortAppearsOnlyWhenItIsNotTheDefault(url: String, authority: String) {
        #expect(FavoritesStore.identity(for: channel("A", group: "G", url: url)) == "m3u|\(authority)|A|G")
    }

    @Test func nameAndGroupAreNormalizedTrimmedAndUpperCased() {
        let plain = FavoritesStore.identity(for: channel("film caf\u{E9}", group: "stra\u{DF}e"))
        #expect(plain == "m3u|example.com|FILM CAF\u{C9}|STRA\u{DF}E", "\u{DF} has no one-letter capital, as in .NET")
        // Compatibility forms (ligature, full-width letters) fold to the plain letters first.
        let compat = FavoritesStore.identity(for: channel("\u{FB01}lm \u{FF23}\u{FF41}f\u{E9}", group: "  stra\u{DF}e \t"))
        #expect(compat == "m3u|example.com|FILM CAF\u{C9}|STRA\u{DF}E")
    }

    @Test func upperCasingFollowsDotNetInvariantRules() {
        #expect(InvariantText.uppercased("stra\u{DF}e") == "STRA\u{DF}E")
        #expect(InvariantText.uppercased("\u{131}stanbul") == "\u{131}STANBUL", "dotless i stays")
        #expect(InvariantText.uppercased("i\u{307}") == "I\u{307}")
        #expect(InvariantText.uppercased("\u{149}") == "\u{149}", "no single-letter capital: unchanged")
        #expect(InvariantText.uppercased("\u{1FB3}") == "\u{1FBC}", "Greek with iota subscript maps to one letter")
        #expect(InvariantText.uppercased("\u{3C3}\u{3C2}") == "\u{3A3}\u{3A3}")
        #expect(InvariantText.uppercased("\u{1C6}") == "\u{1C4}")
        #expect(InvariantText.uppercased("\u{430}\u{431}") == "\u{410}\u{411}")
        #expect(InvariantText.uppercased("abc XYZ 123") == "ABC XYZ 123")
    }

    @Test func ignoringCaseComparesLikeOrdinalIgnoreCase() {
        #expect(InvariantText.equalsIgnoringCase("serverUrl", "SERVERURL"))
        #expect(!InvariantText.equalsIgnoringCase("serverUrl", "server"))
    }

    @Test func aStoredIdentityWinsUnlessItIsBlank() {
        #expect(FavoritesStore.identity(for: channel("A", identity: "xtream|https://h|7")) == "xtream|https://h|7")
        #expect(FavoritesStore.identity(for: channel("A", group: "G", identity: "")) == "m3u|example.com|A|G")
        #expect(FavoritesStore.identity(for: channel("A", group: "G", identity: "   ")) == "m3u|example.com|A|G")
    }

    @Test func hashesMatchSHA256InUpperCaseHexAndTheWindowsValues() {
        #expect(FavoritesStore.hash("abc") == "BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD")
        // Reference values computed outside this code base from the same identity strings.
        #expect(FavoritesStore.hash("m3u|example.com|NEWS ONE|NEWS") ==
            "F3071421068512D5A77862D84899413039B897819BE5F51CD7EC1A7171451E5E")
        #expect(FavoritesStore.hash("m3u|example.com:8080|NEWS ONE|NEWS") ==
            "A9A69ED0A37EE6AC114FF8FB445F1B719D64AB930B8B9A9F9C9A3E1621799BAC")
        #expect(FavoritesStore.hash("xtream|https://host.example.com:8443|101") ==
            "814015C08C9A9DA24B3A5459154CD5849D2239AF2952464281D0937F462267AC")
        #expect(FavoritesStore.hash("m3u|example.com|FILM CAF\u{C9}|STRA\u{DF}E") ==
            "A33EA4D816220DF792457218D33B69CC7D46799B0E5B8B9E0D1E8189F99703AC")
    }
}

@Suite struct FavoritesStoreTests {
    private let news = Channel(name: "News One", group: "News", streamURL: URL(string: "https://example.com/live/1.m3u8")!)
    private let sports = Channel(name: "Sports", group: "Sports", streamURL: URL(string: "https://example.com/live/2.m3u8")!)
    private let newsHash = "F3071421068512D5A77862D84899413039B897819BE5F51CD7EC1A7171451E5E"

    private func makeStore(_ folder: TemporaryDirectory, lockWait: Double = 2) -> FavoritesStore {
        FavoritesStore(fileURL: folder.file("favorites.json"), lockWaitSeconds: lockWait)
    }

    private func fileText(_ folder: TemporaryDirectory) throws -> String {
        String(decoding: try Data(contentsOf: folder.file("favorites.json")), as: UTF8.self)
    }

    @Test func startsEmptyWhenThereIsNoFile() throws {
        let folder = try TemporaryDirectory()
        let store = makeStore(folder)
        #expect(!store.isFavorite(news))
    }

    @Test func settingAndClearingARoundTripsThroughTheFile() throws {
        let folder = try TemporaryDirectory()
        let store = makeStore(folder)

        #expect(store.setFavorite(news, true))
        #expect(store.isFavorite(news))
        #expect(!store.isFavorite(sports))
        #expect(try fileText(folder) == #"{"favorites":["\#(newsHash)"]}"#)
        #expect(FavoritesStore(fileURL: folder.file("favorites.json")).isFavorite(news), "a new store reads it back")

        #expect(store.setFavorite(news, false))
        #expect(!store.isFavorite(news))
        #expect(try fileText(folder) == #"{"favorites":[]}"#)
    }

    @Test func settingTwiceIsHarmlessAndClearingAnUnknownChannelToo() throws {
        let folder = try TemporaryDirectory()
        let store = makeStore(folder)
        #expect(store.setFavorite(news, true))
        #expect(store.setFavorite(news, true))
        #expect(store.setFavorite(sports, false))
        #expect(try fileText(folder) == #"{"favorites":["\#(newsHash)"]}"#)
    }

    @Test func hashesAreWrittenSortedWithNoPlainNames() throws {
        let folder = try TemporaryDirectory()
        let store = makeStore(folder)
        #expect(store.setFavorite(sports, true))
        #expect(store.setFavorite(news, true))
        let text = try fileText(folder)
        let root = try JSONValue.parse(text)
        let listed = root["favorites"]?.arrayValue?.compactMap { $0.stringValue }
        let hashes = try #require(listed)
        #expect(hashes.count == 2)
        #expect(hashes == hashes.sorted())
        #expect(!text.contains("News") && !text.contains("example.com"))
        #expect(hashes.allSatisfy { $0.count == 64 && $0 == $0.uppercased() })
    }

    @Test func theSameChannelFromAnotherPlaylistAddressSharesTheFavorite() throws {
        let folder = try TemporaryDirectory()
        let store = makeStore(folder)
        #expect(store.setFavorite(news, true))
        let sameServerNameAndGroup = Channel(
            name: "  news one ", group: "NEWS", streamURL: URL(string: "https://EXAMPLE.com:443/other/path.ts")!)
        #expect(store.isFavorite(sameServerNameAndGroup))
        #expect(!store.isFavorite(Channel(name: "News One", group: "News", streamURL: URL(string: "https://elsewhere.example.com/1.m3u8")!)))
    }

    @Test func aStoredIdentityIsWhatCounts() throws {
        let folder = try TemporaryDirectory()
        let store = makeStore(folder)
        let xtream = Channel(
            name: "A", group: "G", streamURL: URL(string: "https://h.example.com/live/u/p/7.m3u8")!,
            favoriteIdentity: "xtream|https://h.example.com|7")
        #expect(store.setFavorite(xtream, true))
        var renamed = xtream
        renamed.name = "Renamed"
        renamed.group = "Elsewhere"
        #expect(store.isFavorite(renamed))
    }

    @Test func reloadPicksUpChangesMadeByAnotherInstance() throws {
        let folder = try TemporaryDirectory()
        let first = makeStore(folder)
        let second = makeStore(folder)
        #expect(second.setFavorite(news, true))
        #expect(!first.isFavorite(news), "not until it reloads")
        first.reload()
        #expect(first.isFavorite(news))
    }

    @Test func aChangeMergesWithWhatAnotherInstanceSavedMeanwhile() throws {
        let folder = try TemporaryDirectory()
        let first = makeStore(folder)
        let second = makeStore(folder)
        #expect(first.setFavorite(news, true))
        #expect(second.setFavorite(sports, true), "second never saw the first change")
        first.reload()
        #expect(first.isFavorite(news) && first.isFavorite(sports))
        #expect(second.isFavorite(news) && second.isFavorite(sports))
    }

    @Test func createsTheFolderOnFirstSave() throws {
        let folder = try TemporaryDirectory()
        let store = FavoritesStore(fileURL: folder.file("nested/deeper/favorites.json"))
        #expect(store.setFavorite(news, true))
        #expect(FileManager.default.fileExists(atPath: folder.file("nested/deeper/favorites.json").path))
    }

    @Test func leavesNoTemporaryFilesBehind() throws {
        let folder = try TemporaryDirectory()
        let store = makeStore(folder)
        #expect(store.setFavorite(news, true))
        #expect(store.setFavorite(sports, true))
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.url.path).sorted()
        #expect(names == ["favorites.json", "favorites.lock"])
    }

    // MARK: - Reading

    @Test(arguments: ["", "not json", "[]", "{}", #"{"favorites":{}}"#, #"{"favorites":"x"}"#, #"{"favorites":null}"#, "null"])
    func anUnusableFileIsAnEmptyList(content: String) throws {
        let folder = try TemporaryDirectory()
        try folder.write(content, to: "favorites.json")
        let store = makeStore(folder)
        #expect(!store.isFavorite(news))
        #expect(store.setFavorite(news, true), "and it is replaced on the next save")
        #expect(try fileText(folder) == #"{"favorites":["\#(newsHash)"]}"#)
    }

    @Test func onlyUpperCaseHexHashesOfTheRightLengthAreKept() throws {
        let folder = try TemporaryDirectory()
        let lower = newsHash.lowercased()
        let short = String(newsHash.dropLast())
        let long = newsHash + "0"
        let nonHex = String(newsHash.dropLast()) + "G"
        try folder.write(
            #"{"favorites":["\#(lower)","\#(short)","\#(long)","\#(nonHex)",7,null,{"x":1},"\#(newsHash)"]}"#, to: "favorites.json")
        let store = makeStore(folder)
        #expect(store.isFavorite(news))
        // Saving drops everything that was not a hash.
        #expect(store.setFavorite(sports, true))
        let saved = try JSONValue.parse(fileText(folder))["favorites"]?.arrayValue?.compactMap(\.stringValue) ?? []
        #expect(saved.count == 2)
        #expect(saved.contains(newsHash))
        #expect(!saved.contains(lower))
    }

    @Test func readsAFileWithAByteOrderMark() throws {
        let folder = try TemporaryDirectory()
        try folder.write(Data([0xEF, 0xBB, 0xBF]) + Data(#"{"favorites":["\#(newsHash)"]}"#.utf8), to: "favorites.json")
        #expect(makeStore(folder).isFavorite(news))
    }

    @Test func aFileWrittenByWindowsLooksTheSame() throws {
        let folder = try TemporaryDirectory()
        // The exact bytes `JsonSerializer.Serialize(new { favorites = ... })` writes, no byte order mark.
        try folder.write(Data(#"{"favorites":["\#(newsHash)"]}"#.utf8), to: "favorites.json")
        #expect(makeStore(folder).isFavorite(news))
    }

    // MARK: - Failure

    @Test func givesUpWhenTheLockCannotBeTakenInTime() throws {
        let folder = try TemporaryDirectory()
        let store = makeStore(folder, lockWait: 0.3)
        #expect(store.setFavorite(news, true))

        // Another process holds the lock: a second open file description conflicts even in one process.
        let descriptor = open(folder.file("favorites.lock").path, O_RDWR)
        try #require(descriptor >= 0)
        defer { close(descriptor) }
        try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)

        let started = ContinuousClock.now
        #expect(!store.setFavorite(sports, true))
        #expect(ContinuousClock.now - started >= .milliseconds(250), "it waited for the lock first")
        #expect(!store.isFavorite(sports), "nothing changed")
        #expect(try fileText(folder) == #"{"favorites":["\#(newsHash)"]}"#)

        flock(descriptor, LOCK_UN)
        #expect(store.setFavorite(sports, true), "works again once the lock is free")
    }

    @Test func waitsForALockThatIsReleasedInTime() throws {
        let folder = try TemporaryDirectory()
        let store = makeStore(folder, lockWait: 2)
        #expect(store.setFavorite(news, true))
        let descriptor = open(folder.file("favorites.lock").path, O_RDWR)
        try #require(descriptor >= 0)
        try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        // The caller blocks in flock polling. Release independently of the shared test executor.
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: 0.2)
            flock(descriptor, LOCK_UN)
            close(descriptor)
        }
        #expect(store.setFavorite(sports, true))
        #expect(store.isFavorite(sports))
    }

    @Test func reportsFailureWhenTheFileCannotBeWritten() throws {
        let folder = try TemporaryDirectory()
        let store = makeStore(folder)
        #expect(store.setFavorite(news, true))
        // A folder where the favorites file should be: the replace cannot succeed.
        try FileManager.default.removeItem(at: folder.file("favorites.json"))
        try FileManager.default.createDirectory(at: folder.file("favorites.json/inner"), withIntermediateDirectories: true)
        #expect(!store.setFavorite(sports, true))
        #expect(!store.isFavorite(sports), "the in-memory list only changes when the save worked")
    }

    /// Windows reads an unreadable file as an empty list and then saves that list plus the one change over
    /// it. On the Mac the change is abandoned: the folder is writable, so the replace itself would work.
    @Test func aFileThatCannotBeReadIsNeverReplaced() throws {
        let folder = try TemporaryDirectory()
        let store = makeStore(folder)
        #expect(store.setFavorite(news, true))
        let before = try fileText(folder)
        let path = folder.file("favorites.json").path
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path) }
        try #require((try? Data(contentsOf: folder.file("favorites.json"))) == nil, "the file is unreadable")

        #expect(!store.setFavorite(sports, true))
        #expect(!store.isFavorite(sports), "nothing changed in memory")
        #expect(store.isFavorite(news))
        // A store started while the file is unreadable shows no favorites, and still can't save over them.
        let later = makeStore(folder)
        #expect(!later.isFavorite(news))
        #expect(!later.setFavorite(sports, true))

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        #expect(try fileText(folder) == before, "the file is exactly as it was")
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.url.path).sorted()
        #expect(names == ["favorites.json", "favorites.lock"], "no temporary file is left")
        #expect(store.setFavorite(sports, true), "works again once the file can be read")
        #expect(makeStore(folder).isFavorite(news))
    }

    @Test func aReadOnlyFolderIsAFailureNotACrash() throws {
        let folder = try TemporaryDirectory()
        let store = makeStore(folder)
        #expect(store.setFavorite(news, true))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.url.path) }
        #expect(!store.setFavorite(sports, true))
        #expect(store.isFavorite(news))
        #expect(!store.isFavorite(sports))
    }

    @Test func theDefaultFileLivesInApplicationSupport() {
        let url = FavoritesStore.defaultFileURL()
        #expect(url.path.hasSuffix("/Library/Application Support/ToddTV/favorites.json"))
        #expect(StartupCatalog.defaultApplicationSupportDirectory().path.hasSuffix("/Library/Application Support/ToddTV"))
    }
}
