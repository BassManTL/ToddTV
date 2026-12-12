import CryptoKit
import Foundation

/// One upstream resource a playback attempt handed AVPlayer through the proxy.
struct AudioSyncProxiedResource: Sendable, Equatable {
    let upstream: URL
    let kind: AudioSyncRoute.Kind
}

/// The opaque IDs of one attempt's resources. An ID is a keyed hash of the resource, so the same URL
/// always gets the same ID within the attempt (a live playlist reloaded every few seconds names the same
/// segments the same way), while nothing about the URL can be read back from it, and another attempt's key
/// gives other IDs.
struct AudioSyncResourceNamer: Sendable {
    private let key: SymmetricKey

    init() {
        key = SymmetricKey(size: .bits256)
    }

    /// 11 bytes of HMAC-SHA256: 15 base64url characters.
    func id(for resource: AudioSyncProxiedResource) -> String {
        let message = Data("\(resource.kind.rawValue)\n\(resource.upstream.absoluteString)".utf8)
        let code = HMAC<SHA256>.authenticationCode(for: message, using: key)
        return Data(code.prefix(11)).base64URLEncodedString()
    }
}

/// What one attempt may fetch: a map from resource ID to upstream URL and kind. Only IDs issued here (the
/// starting playlist, and what the rewriter found in the playlists it served) resolve; anything else is a 404.
///
/// Bounded: past `capacity` playlists or segments, the least recently issued or requested ones of that kind
/// are dropped. A live sliding window, its variant and rendition playlists, and a long event or film all fit
/// well inside the default capacities; the starting playlist is never dropped.
struct AudioSyncResourceTable: Sendable {
    struct Capacity: Sendable, Equatable {
        var playlists: Int
        var segments: Int

        func limit(for kind: AudioSyncRoute.Kind) -> Int {
            switch kind {
            case .playlist: playlists
            case .segment: segments
            }
        }
    }

    private struct Entry: Sendable {
        let resource: AudioSyncProxiedResource
        var stamp: Int
    }

    /// IDs in the order they were last used, oldest first. A refreshed ID appears again later with a newer
    /// stamp; its older copies are skipped when they reach the front.
    private struct Queue: Sendable {
        var items: [(id: String, stamp: Int)] = []
        var head = 0

        var pending: Int { items.count - head }

        mutating func append(_ id: String, _ stamp: Int) { items.append((id, stamp)) }

        mutating func popFirst() -> (id: String, stamp: Int)? {
            guard head < items.count else { return nil }
            defer { head += 1 }
            return items[head]
        }

        /// Drops the copies that no longer match their entry, keeping the order of the rest.
        mutating func compact(keeping isCurrent: (String, Int) -> Bool) {
            items = items[head...].filter { isCurrent($0.id, $0.stamp) }
            head = 0
        }
    }

    let capacity: Capacity
    let rootID: String
    private let root: AudioSyncProxiedResource
    private var entries: [String: Entry] = [:]
    private var counts: [AudioSyncRoute.Kind: Int] = [:]
    private var queues: [AudioSyncRoute.Kind: Queue] = [:]
    private var clock = 0

    init(root: AudioSyncProxiedResource, rootID: String, capacity: Capacity) {
        self.root = root
        self.rootID = rootID
        self.capacity = capacity
    }

    /// The resource behind `id`, when it was issued for `kind` and is still held.
    func resource(for id: String, kind: AudioSyncRoute.Kind) -> AudioSyncProxiedResource? {
        let found = id == rootID ? root : entries[id]?.resource
        return found?.kind == kind ? found : nil
    }

    /// How many resources of `kind` are held, the starting playlist not included.
    func count(of kind: AudioSyncRoute.Kind) -> Int { counts[kind] ?? 0 }

    /// Queue slots in use for `kind`, stale copies included: what the bookkeeping costs.
    func queueLength(of kind: AudioSyncRoute.Kind) -> Int { queues[kind]?.pending ?? 0 }

    /// Adds `resource` under `id`, or marks it used again when it is already there.
    mutating func issue(_ resource: AudioSyncProxiedResource, id: String) {
        guard id != rootID else { return }
        clock += 1
        if entries[id] != nil {
            entries[id]?.stamp = clock
        } else {
            entries[id] = Entry(resource: resource, stamp: clock)
            counts[resource.kind, default: 0] += 1
        }
        queues[resource.kind, default: Queue()].append(id, clock)
        evict(resource.kind)
    }

    /// Marks `id` used, so it is among the last to be dropped.
    mutating func touch(_ id: String) {
        guard let entry = entries[id] else { return }
        issue(entry.resource, id: id)
    }

    private mutating func evict(_ kind: AudioSyncRoute.Kind) {
        // Taken out of the dictionary while it changes, so its storage is never copied.
        var queue = queues.removeValue(forKey: kind) ?? Queue()
        defer { queues[kind] = queue }
        while count(of: kind) > capacity.limit(for: kind), let oldest = queue.popFirst() {
            guard entries[oldest.id]?.stamp == oldest.stamp else { continue }
            entries[oldest.id] = nil
            counts[kind, default: 0] -= 1
        }
        // Refreshed IDs leave stale copies behind; keep the queue within a small multiple of what it tracks.
        if queue.pending > 2 * count(of: kind) + 64 {
            queue.compact { entries[$0]?.stamp == $1 }
        }
    }
}
