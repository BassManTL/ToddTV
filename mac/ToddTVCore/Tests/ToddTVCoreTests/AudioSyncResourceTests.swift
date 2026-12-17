import Foundation
import Testing
@testable import ToddTVCore

@Suite struct AudioSyncResourceTests {
    private func resource(_ path: String, _ kind: AudioSyncRoute.Kind = .segment) -> AudioSyncProxiedResource {
        AudioSyncProxiedResource(upstream: URL(string: "https://cdn.example.com\(path)")!, kind: kind)
    }

    private func table(
        playlists: Int = 4, segments: Int = 4, root: AudioSyncProxiedResource? = nil
    ) -> AudioSyncResourceTable {
        AudioSyncResourceTable(
            root: root ?? resource("/index.m3u8", .playlist), rootID: "root",
            capacity: .init(playlists: playlists, segments: segments))
    }

    // MARK: Ids

    @Test func idsAreShortOpaqueAndStableWithinAnAttempt() {
        let namer = AudioSyncResourceNamer()
        let segment = resource("/live/user/secret/1.ts?token=abc")
        let id = namer.id(for: segment)
        #expect(id.count == 15)
        #expect(id.utf8.allSatisfy { $0.isBase64URL })
        #expect(namer.id(for: segment) == id, "the same resource is named the same way on every reload")
        #expect(namer.id(for: resource("/live/user/secret/2.ts?token=abc")) != id)
        #expect(namer.id(for: AudioSyncProxiedResource(upstream: segment.upstream, kind: .playlist)) != id,
                "a kind is part of the name")
        #expect(AudioSyncResourceNamer().id(for: segment) != id, "another attempt names it differently")
    }

    // MARK: Lookups

    @Test func onlyIssuedIdsResolveAndOnlyForTheirKind() {
        var table = table()
        let segment = resource("/a.ts")
        table.issue(segment, id: "seg")
        #expect(table.resource(for: "seg", kind: .segment) == segment)
        #expect(table.resource(for: "seg", kind: .playlist) == nil)
        #expect(table.resource(for: "other", kind: .segment) == nil)
        #expect(table.resource(for: "root", kind: .playlist) == resource("/index.m3u8", .playlist))
        #expect(table.resource(for: "root", kind: .segment) == nil)
    }

    @Test func issuingTheSameIdTwiceHoldsItOnce() {
        var table = table()
        table.issue(resource("/a.ts"), id: "a")
        table.issue(resource("/a.ts"), id: "a")
        #expect(table.count(of: .segment) == 1)
    }

    // MARK: Bounds

    @Test func theLeastRecentlyIssuedGoFirst() {
        var table = table(segments: 3)
        for name in ["a", "b", "c"] { table.issue(resource("/\(name).ts"), id: name) }
        table.issue(resource("/a.ts"), id: "a")          // a live playlist names `a` again
        table.issue(resource("/d.ts"), id: "d")
        #expect(table.count(of: .segment) == 3)
        #expect(table.resource(for: "b", kind: .segment) == nil, "b was the least recently issued")
        for name in ["a", "c", "d"] { #expect(table.resource(for: name, kind: .segment) != nil, "\(name)") }
    }

    @Test func aRequestedIdIsKeptOverOneNobodyAskedFor() {
        var table = table(segments: 2)
        table.issue(resource("/a.ts"), id: "a")
        table.issue(resource("/b.ts"), id: "b")
        table.touch("a")
        table.issue(resource("/c.ts"), id: "c")
        #expect(table.resource(for: "a", kind: .segment) != nil)
        #expect(table.resource(for: "b", kind: .segment) == nil)
        table.touch("gone")                               // unknown ids are ignored
        #expect(table.count(of: .segment) == 2)
    }

    @Test func segmentsNeverPushOutPlaylists() {
        var table = table(playlists: 2, segments: 2)
        table.issue(resource("/v1.m3u8", .playlist), id: "v1")
        table.issue(resource("/v2.m3u8", .playlist), id: "v2")
        for index in 0..<50 { table.issue(resource("/\(index).ts"), id: "s\(index)") }
        #expect(table.resource(for: "v1", kind: .playlist) != nil)
        #expect(table.resource(for: "v2", kind: .playlist) != nil)
        #expect(table.count(of: .playlist) == 2)
        #expect(table.count(of: .segment) == 2)
        #expect(table.resource(for: "s49", kind: .segment) != nil)
        #expect(table.resource(for: "s47", kind: .segment) == nil)
    }

    @Test func theStartingPlaylistIsNeverDropped() {
        var table = table(playlists: 1)
        for index in 0..<10 { table.issue(resource("/\(index).m3u8", .playlist), id: "p\(index)") }
        table.issue(resource("/index.m3u8", .playlist), id: "root")   // a master naming itself again
        #expect(table.resource(for: "root", kind: .playlist) != nil)
        #expect(table.count(of: .playlist) == 1)
    }

    /// A live playlist reloaded for hours: the window slides, every reload names the window again.
    @Test func aSlidingWindowStaysWithinTheCapacityAndItsBookkeepingStaysSmall() {
        var table = table(segments: 30)
        let window = 10
        var windowAlwaysHeld = true
        for newest in window..<5000 {
            for index in (newest - window + 1)...newest {
                table.issue(resource("/\(index).ts"), id: "s\(index)")
            }
            for index in (newest - window + 1)...newest where table.resource(for: "s\(index)", kind: .segment) == nil {
                windowAlwaysHeld = false
            }
        }
        #expect(windowAlwaysHeld)
        #expect(table.count(of: .segment) == 30)
        #expect(table.queueLength(of: .segment) <= 2 * 30 + 64 + 1)
    }

    @Test func standardCapacitiesCoverLongEventsAndManyRenditions() {
        let capacity = AudioSyncLimits.standard.resourceCapacity
        #expect(capacity.segments == 8192)
        #expect(capacity.playlists == 512)
    }
}

private extension UInt8 {
    var isBase64URL: Bool {
        (self >= 0x41 && self <= 0x5A) || (self >= 0x61 && self <= 0x7A) || (self >= 0x30 && self <= 0x39)
            || self == 0x2D || self == 0x5F
    }
}
