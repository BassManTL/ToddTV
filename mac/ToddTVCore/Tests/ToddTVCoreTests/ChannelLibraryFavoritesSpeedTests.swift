import Foundation
import Testing
@testable import ToddTVCore

/// Favorites only runs on every keystroke, group change and toggle. A favorite hash is a SHA-256 of a
/// channel's identity, so it is worked out once when the catalog is built; a filter pass only looks it up.
@Suite struct ChannelLibraryFavoritesSpeedTests {
    /// M3U-style channels: no `favoriteIdentity`, so the identity comes from host, name and group.
    private static func makeChannels(_ count: Int) -> [Channel] {
        (0..<count).map { number in
            Channel(
                name: "Channel \(number)", group: "Group \(number % 300);Mixed \(number % 7)",
                streamURL: URL(string: "http://host\(number % 40).example.com:8080/live/\(number).m3u8")!)
        }
    }

    @Test func theCatalogKeepsEachChannelsFavoriteHashInChannelOrder() {
        let channels = LibraryFixture.sampleChannels + [
            Channel(name: "Xtream One", group: "X", streamURL: URL(string: "https://x.example.com/1.m3u8")!,
                    favoriteIdentity: "xtream|https://host.example.com:8443|101"),
        ]
        let catalog = ChannelCatalog(channels: channels, locale: LibraryFixture.english)
        #expect(catalog.favoriteHashes.count == channels.count)
        for (channel, hash) in zip(catalog.channels, catalog.favoriteHashes) {
            #expect(hash == FavoritesStore.hash(FavoritesStore.identity(for: channel)))
            #expect(hash == FavoritesStore.favoriteHash(for: channel))
        }
        // The same value Windows stores (see `hashesMatchSHA256InUpperCaseHexAndTheWindowsValues`).
        #expect(catalog.favoriteHashes.last == FavoritesStore.hash("xtream|https://host.example.com:8443|101"))
        #expect(ChannelCatalog.empty.favoriteHashes.isEmpty)
    }

    @Test func containsHashAgreesWithIsFavorite() throws {
        let folder = try TemporaryDirectory()
        let store = FavoritesStore(fileURL: folder.file("favorites.json"))
        let saved = LibraryFixture.channel("Saved", group: "G")
        let other = LibraryFixture.channel("Other", group: "G")
        #expect(store.setFavorite(saved, true))

        #expect(store.contains(hash: FavoritesStore.favoriteHash(for: saved)))
        #expect(!store.contains(hash: FavoritesStore.favoriteHash(for: other)))
        #expect(!store.contains(hash: ""))
        #expect(!store.contains(hash: FavoritesStore.favoriteHash(for: saved).lowercased()), "hashes are upper-case hex")
        #expect(store.isFavorite(saved))
        #expect(!store.isFavorite(other))

        #expect(store.setFavorite(saved, false))
        #expect(!store.contains(hash: FavoritesStore.favoriteHash(for: saved)))
    }

    @Test func togglingAFavoriteStillUpdatesTheFavoritesOnlyList() throws {
        let fixture = try LibraryFixture()
        fixture.library.setFavoritesOnly(true)
        #expect(fixture.names == [])

        fixture.library.setFavoritesOnly(false)
        fixture.select("ESPN")
        #expect(fixture.library.toggleFavorite() == .added)
        fixture.library.setFavoritesOnly(true)
        #expect(fixture.names == ["ESPN"])

        // The search narrows within the favorites, in either order of typing and ticking.
        fixture.library.setSearchText("sky")
        #expect(fixture.names == [])
        fixture.library.setSearchText("US")
        #expect(fixture.names == ["ESPN"], "found through its group, \"Sports;US\"")
        fixture.library.setFavoritesOnly(false)
        #expect(fixture.names == ["CNN", "ESPN"])

        fixture.select("ESPN")
        #expect(fixture.library.toggleFavorite() == .removed)
        fixture.library.setFavoritesOnly(true)
        #expect(fixture.names == [])
    }

    @Test func favoritesOnlyKeystrokesDoNotRehashEveryChannel() throws {
        let channels = Self.makeChannels(30_000)
        let fixture = try LibraryFixture(nil)
        let other = FavoritesStore(fileURL: fixture.favoritesURL)
        for number in stride(from: 0, to: 30_000, by: 1_000) { #expect(other.setFavorite(channels[number], true)) }
        fixture.library.load(ChannelCatalog(channels: channels, locale: LibraryFixture.english))

        // Every group string starts with "Group", so these keystrokes pass the search for all 30,000
        // channels by their group and the favorites test decides each one. Hashing every channel on every
        // keystroke took about 170 ms a key in a debug build (60 ms optimised); a lookup takes a few ms.
        let started = ContinuousClock.now
        fixture.library.setFavoritesOnly(true)
        #expect(fixture.library.visibleCount == 30)
        let text = "Group"
        let typed = text.indices.map { String(text[...$0]) }
        let keystrokes = Array(repeating: typed + typed.dropLast().reversed() + [""], count: 3).flatMap { $0 }
        for entry in keystrokes {
            fixture.library.setSearchText(entry)
            #expect(fixture.library.visibleCount == 30, "\(entry.debugDescription)")
        }
        #expect(keystrokes.count == 30)
        #expect(ContinuousClock.now - started < .seconds(2.5), "30 keystrokes with Favorites only on, over 30,000 channels")

        // A search that must look at names finds the one favorite it names.
        fixture.library.setSearchText("Channel 12000")
        #expect(fixture.library.visibleCount == 1)
        #expect(fixture.library.rows[0].name == "Channel 12000")
    }

    @Test func buildingAThirtyThousandChannelCatalogIsQuick() {
        let channels = Self.makeChannels(30_000)
        let started = ContinuousClock.now
        let catalog = ChannelCatalog(channels: channels, locale: LibraryFixture.english)
        #expect(catalog.favoriteHashes.count == 30_000)
        #expect(ContinuousClock.now - started < .seconds(5), "hashing 30,000 identities once")
    }
}
