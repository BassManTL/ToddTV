import Foundation
@testable import ToddTVCore

/// A library over a scratch favorites file, with a few channels to filter.
final class LibraryFixture {
    static let english = Locale(identifier: "en_US")

    let folder: TemporaryDirectory
    var library: ChannelLibrary

    /// The favorites file this library uses; a second store on it sees what the library saved.
    var favoritesURL: URL { folder.file("favorites.json") }

    init(_ channels: [Channel]? = LibraryFixture.sampleChannels, locale: Locale = LibraryFixture.english) throws {
        folder = try TemporaryDirectory()
        library = ChannelLibrary(favorites: FavoritesStore(fileURL: folder.file("favorites.json")), locale: locale)
        if let channels { library.load(channels: channels) }
    }

    static func channel(_ name: String, group: String = "") -> Channel {
        Channel(name: name, group: group, streamURL: URL(string: "https://example.com/live/\(name.count).m3u8")!)
    }

    /// Channels with `;`-separated groups, a repeated group in another case, and one without a group.
    static let sampleChannels: [Channel] = [
        channel("BBC News", group: "News;UK"),
        channel("CNN", group: "News;US"),
        channel("ESPN", group: "Sports;US"),
        channel("Sky Sports", group: "sports; uk"),
        channel("Cartoon Net", group: "Kids"),
        channel("Loose Channel", group: ""),
    ]

    /// A sample channel by name.
    func channel(_ name: String) -> Channel {
        Self.sampleChannels.first { $0.name == name }!
    }

    /// The names of the channels in the list, in order.
    var names: [String] {
        let rows = library.rows
        return (0..<rows.count).map { rows[$0].name }
    }

    /// Selects a channel as the user would, with the player on nothing.
    @discardableResult
    func select(_ name: String, active: Channel? = nil) -> Channel? {
        library.select(channel(name)) { $0 == active }
    }
}
