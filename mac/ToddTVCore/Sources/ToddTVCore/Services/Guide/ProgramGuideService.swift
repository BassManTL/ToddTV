import Foundation

/// Owns one loaded catalog's background guide work. Port of `ProgramGuideService`.
///
/// Public XMLTV sources are fetched once per declared URL and filtered while streaming; Xtream
/// uses only its bounded short-EPG API. Loads never throw: a failure becomes an empty result that
/// is retried later (XMLTV after 2 minutes, Xtream after 4), so the only error `listings(for:)`
/// throws is `CancellationError`, when the caller is cancelled.
///
/// Mac addition, not in the C# service: Xtream providers limit or ban accounts that open many
/// connections, and the schedule grid asks for every visible row at once. So at most
/// `maxConcurrentXtreamLoads` (2) short-EPG requests run at a time and the rest wait in the order they
/// were requested. A caller that is cancelled stops waiting; a load that no caller is waiting for any
/// more, and that has not started, leaves the line and is forgotten, so scrolling past rows never
/// costs the provider a request. A load that others still wait for is never cancelled by one caller,
/// and a load that already started always finishes and is cached.
///
/// Create one per channel list, call `startBackgroundLoads()`, and call `shutDown()` (the C#
/// `Dispose`) when the list is replaced. Both are synchronous so a window can call them from
/// anywhere.
public actor ProgramGuideService {
    /// The limits and timings of the C# service. Production uses `standard`; tests shrink them.
    struct Configuration: Sendable {
        var maxTransferBytes: Int64 = 96 * 1024 * 1024
        var maxXMLBytes: Int64 = 192 * 1024 * 1024
        var maxShortEPGBytes: Int64 = 2 * 1024 * 1024
        var requestTimeout: TimeInterval = 20
        var xtreamCacheDuration: TimeInterval = 4 * 60
        var xmlCacheDuration: TimeInterval = 6 * 3600
        var xmlFailureRetry: TimeInterval = 2 * 60
        var maxConcurrentXMLLoads = 2
        /// Xtream short-EPG requests that may run at once, across all accounts.
        var maxConcurrentXtreamLoads = 2
        /// How many Xtream channels are fetched ahead of time (`Take(3)`).
        var warmedChannelCount = 3
        /// Where downloads and decompressed copies live while they are parsed.
        var temporaryDirectory = FileManager.default.temporaryDirectory
        /// The clock for cache expiry and the guide window.
        var now: @Sendable () -> Date = { Date() }

        static let standard = Configuration()
    }

    private struct XMLSourcePlan: Sendable {
        let url: URL
        var channelIDs: Set<String>
    }

    private struct XMLSourceCache: Sendable {
        let byChannel: [String: [ProgramListing]]
        /// `false` for a failed load, which is retried sooner.
        let loaded: Bool

        static let empty = XMLSourceCache(byChannel: [:], loaded: false)
    }

    private struct XMLCacheEntry {
        let id: UUID
        let task: Task<XMLSourceCache, Never>
        /// Far in the future while the load runs, then set when it finishes.
        var expiresAt: Date
    }

    private struct XtreamCacheEntry {
        let id: UUID
        let task: Task<[ProgramListing], Never>
        let ticket: GuideTicketQueue.Ticket
        /// Four minutes after the request. A load that has not finished is reused whatever the time.
        let expiresAt: Date
        /// Callers (and the warm-up) currently waiting for `task`.
        var waiters = 0
        var finished = false
    }

    private let session: URLSession
    private let configuration: Configuration
    private let lifetime = GuideLifetime()
    private let limiter: GuideLoadLimiter
    private let xtreamQueue: GuideTicketQueue
    private nonisolated let latest = GuideLatestListings()
    private let xmlPlans: [String: XMLSourcePlan]
    /// Plan keys in the order channels first declared them.
    private let xmlPlanOrder: [String]
    private let warmCandidates: [Channel]
    private var xmlCache: [String: XMLCacheEntry] = [:]
    private var xtreamCache: [XtreamRequestKey: XtreamCacheEntry] = [:]
    private var started = false

    /// - Parameter session: used for every request. The default is a new ephemeral session.
    public init(channels: [Channel], session: URLSession = URLSession(configuration: .ephemeral)) {
        self.init(channels: channels, session: session, configuration: .standard)
    }

    init(channels: [Channel], session: URLSession, configuration: Configuration) {
        self.session = session
        self.configuration = configuration
        limiter = GuideLoadLimiter(permits: configuration.maxConcurrentXMLLoads)
        xtreamQueue = GuideTicketQueue(permits: configuration.maxConcurrentXtreamLoads)

        var plans: [String: XMLSourcePlan] = [:]
        var order: [String] = []
        for channel in channels {
            guard case .xmlTV(let channelID, let sourceURLs)? = channel.guide else { continue }
            for url in sourceURLs {
                let key = url.absoluteString
                if plans[key] == nil {
                    plans[key] = XMLSourcePlan(url: url, channelIDs: [])
                    order.append(key)
                }
                plans[key]?.channelIDs.insert(channelID)
            }
        }
        xmlPlans = plans
        xmlPlanOrder = order
        warmCandidates = Array(channels.filter {
            if case .xtream? = $0.guide { return true }
            return false
        }.prefix(configuration.warmedChannelCount))
    }

    deinit {
        lifetime.shutDown()
    }

    /// Port of `StartBackgroundLoads`: begins fetching every declared XMLTV file and warms the first
    /// Xtream channels. Returns at once; safe to call more than once.
    public nonisolated func startBackgroundLoads() {
        Task { await beginBackgroundLoads() }
    }

    /// Port of `Dispose`: cancels every request and parse in flight. Nothing starts afterwards, and
    /// `listings(for:)` then returns an empty list. Safe to call more than once, from any thread.
    public nonisolated func shutDown() {
        lifetime.shutDown()
    }

    /// Port of `GetListingsAsync`: the channel's listings, ordered by start with duplicates
    /// removed. Waits for the shared load when one is running, so the first call for a channel can
    /// take as long as the 20 second request timeout; a failed load gives an empty list.
    /// - Throws: `CancellationError` when the calling task is cancelled. Cancelling a caller never
    ///   cancels the shared load.
    public func listings(for channel: Channel) async throws -> [ProgramListing] {
        beginBackgroundLoads()
        try Task.checkCancellation()
        guard !lifetime.isShutDown else { return [] }

        let result: [ProgramListing]
        switch channel.guide {
        case .xmlTV(let channelID, let sourceURLs)?:
            result = try await xmlListings(channelID: channelID, sourceURLs: sourceURLs)
        case .xtream(let endpoint, let streamID, _)?:
            result = try await xtreamListings(endpoint: endpoint, streamID: streamID)
        case nil:
            result = []
        }
        return result.orderedAndDeduplicated()
    }

    /// What this service last finished loading for `channel`, without waiting for anything, so a list
    /// row can show its "Now" line at once. Safe to call from any thread.
    ///
    /// - Returns: the listings, ordered by start with duplicates removed; an empty list for a channel
    ///   that has no guide or whose load came back empty; `nil` while the channel's first load (or one of
    ///   its XMLTV sources) has not finished. It never starts a load. The listings stay until a newer
    ///   load replaces them, so they can be older than the four-minute cache: call `listings(for:)` to
    ///   refresh them.
    public nonisolated func cachedListings(for channel: Channel) -> [ProgramListing]? {
        switch channel.guide {
        case nil:
            return []
        case .xtream(let endpoint, let streamID, _)?:
            return latest.xtream(XtreamRequestKey(endpoint: endpoint, streamID: streamID))
        case .xmlTV(let channelID, let sourceURLs)?:
            var listings: [ProgramListing] = []
            for url in sourceURLs {
                let key = url.absoluteString
                // `listings(for:)` skips a source this service was not told about; so does this.
                guard xmlPlans[key] != nil else { continue }
                guard let byChannel = latest.xml(source: key) else { return nil }
                if let sourceListings = byChannel[channelID] { listings.append(contentsOf: sourceListings) }
            }
            return listings.orderedAndDeduplicated()
        }
    }

    /// Xtream loads that have not finished: waiting in line or running. For tests.
    var unfinishedXtreamLoadCount: Int { xtreamCache.values.filter { !$0.finished }.count }

    /// How many callers wait for the channel's Xtream load right now, or `nil` when it has none. For tests.
    func xtreamWaiterCount(for channel: Channel) -> Int? {
        guard case .xtream(let endpoint, let streamID, _)? = channel.guide else { return nil }
        return xtreamCache[XtreamRequestKey(endpoint: endpoint, streamID: streamID)]?.waiters
    }

    // MARK: Starting

    func beginBackgroundLoads() {
        guard !started, !lifetime.isShutDown else { return }
        started = true

        for key in xmlPlanOrder {
            if let plan = xmlPlans[key] { _ = xmlTask(for: plan) }
        }
        _ = lifetime.spawn { [weak self] in await self?.warmXtream() }
    }

    /// Port of `WarmXtreamAsync`: the first few Xtream channels, one after another.
    private func warmXtream() async {
        for channel in warmCandidates {
            if Task.isCancelled { return }
            guard case .xtream(let endpoint, let streamID, _)? = channel.guide else { continue }
            do {
                _ = try await xtreamListings(endpoint: endpoint, streamID: streamID)
            } catch {
                return
            }
        }
    }

    // MARK: XMLTV

    private func xmlListings(channelID: String, sourceURLs: [URL]) async throws -> [ProgramListing] {
        var listings: [ProgramListing] = []
        for url in sourceURLs {
            try Task.checkCancellation()
            guard let plan = xmlPlans[url.absoluteString] else { continue }
            let cache = try await awaitCancellable(xmlTask(for: plan))
            if let sourceListings = cache.byChannel[channelID] { listings.append(contentsOf: sourceListings) }
        }
        return listings
    }

    /// Port of `GetXmlTask`: the shared load for one source, reused until it expires (6 hours after
    /// it succeeded, 2 minutes after it failed). A load that is still running never expires.
    private func xmlTask(for plan: XMLSourcePlan) -> Task<XMLSourceCache, Never> {
        let key = plan.url.absoluteString
        if let cached = xmlCache[key], cached.expiresAt > configuration.now() { return cached.task }

        let id = UUID()
        let session = session
        let configuration = configuration
        let limiter = limiter
        let task = lifetime.spawn { [weak self] in
            let result = await Self.loadXMLSource(
                plan: plan, session: session, limiter: limiter, configuration: configuration)
            await self?.xmlLoadFinished(key: key, id: id, result: result)
            return result
        }
        xmlCache[key] = XMLCacheEntry(id: id, task: task, expiresAt: .distantFuture)
        return task
    }

    private func xmlLoadFinished(key: String, id: UUID, result: XMLSourceCache) {
        guard var entry = xmlCache[key], entry.id == id else { return }
        entry.expiresAt = configuration.now().addingTimeInterval(
            result.loaded ? configuration.xmlCacheDuration : configuration.xmlFailureRetry)
        xmlCache[key] = entry
        latest.setXML(source: key, byChannel: result.byChannel)
    }

    /// Port of `LoadXmlSourceSafelyAsync` + `LoadXmlSourceAsync`. Waits for one of the two worker
    /// slots; the 20 second deadline starts once the load itself does.
    private static func loadXMLSource(
        plan: XMLSourcePlan, session: URLSession, limiter: GuideLoadLimiter, configuration: Configuration
    ) async -> XMLSourceCache {
        do {
            return try await limiter.withPermit {
                try await withTimeout(seconds: configuration.requestTimeout) {
                    try await downloadAndParse(plan: plan, session: session, configuration: configuration)
                }
            }
        } catch {
            // Cancelled, timed out, a bad response, or unreadable XML: a transient empty result.
            return .empty
        }
    }

    private static func downloadAndParse(
        plan: XMLSourcePlan, session: URLSession, configuration: Configuration
    ) async throws -> XMLSourceCache {
        let directory = configuration.temporaryDirectory
        let downloadURL = directory.appendingPathComponent("ToddTVGuide-\(UUID().uuidString).download")
        let limits = GuideDownloadLimits(
            maxContentLength: configuration.maxTransferBytes,
            maxPlainBytes: configuration.maxXMLBytes,
            maxGzipBytes: configuration.maxTransferBytes)
        let body = try await GuideDownload.fetch(
            session: session, url: plan.url, limits: limits, destination: downloadURL)
        guard case .file(let file, let isGzip) = body else { throw GuideLoadError.invalidData }
        defer { try? FileManager.default.removeItem(at: file) }

        let channelIDs = plan.channelIDs
        let maxXMLBytes = configuration.maxXMLBytes
        let now = configuration.now
        let byChannel = try await runBlocking { cancellation in
            // The decompressed copy exists as soon as decompressing starts, so it is removed even
            // when decompressing fails.
            let xmlFile = isGzip
                ? directory.appendingPathComponent("ToddTVGuide-\(UUID().uuidString).xml") : file
            defer { if isGzip { try? FileManager.default.removeItem(at: xmlFile) } }
            if isGzip {
                try GzipFile.decompress(
                    from: file, to: xmlFile, maxOutputBytes: maxXMLBytes, isCancelled: { cancellation.isCancelled })
            }
            return try XMLTVReader.read(
                file: xmlFile, neededChannelIDs: channelIDs, now: now(), isCancelled: { cancellation.isCancelled })
        }
        return XMLSourceCache(byChannel: byChannel, loaded: true)
    }

    // MARK: Xtream

    /// Port of the cache in `GetXtreamListingsAsync`: one request per (account, stream) every 4
    /// minutes, whether or not it succeeded. Waits for the shared load, and stops waiting, with
    /// `CancellationError`, when the caller is cancelled.
    private func xtreamListings(endpoint: XtreamProgramGuideEndpoint, streamID: String) async throws -> [ProgramListing] {
        let key = XtreamRequestKey(endpoint: endpoint, streamID: streamID)
        let (id, task) = joinXtreamLoad(for: key)
        defer { leaveXtreamLoad(key: key, id: id) }
        return try await awaitCancellable(task)
    }

    /// Finds the load for `key`, or takes the next place in line for a new one, and counts one more waiter.
    private func joinXtreamLoad(for key: XtreamRequestKey) -> (UUID, Task<[ProgramListing], Never>) {
        let now = configuration.now()
        if var entry = xtreamCache[key], !entry.finished || entry.expiresAt > now {
            entry.waiters += 1
            xtreamCache[key] = entry
            return (entry.id, entry.task)
        }

        let id = UUID()
        // The place in line is taken here, in the order loads are requested; the task may start later.
        let queue = xtreamQueue
        let ticket = queue.enqueue()
        let url = key.endpoint.requestURL(streamID: key.streamID)
        let session = session
        let configuration = configuration
        let task = lifetime.spawn { [weak self] in
            let loaded = await Self.loadXtream(
                queue: queue, ticket: ticket, url: url, session: session, configuration: configuration)
            await self?.xtreamLoadFinished(key: key, id: id, listings: loaded)
            return loaded ?? []
        }
        xtreamCache[key] = XtreamCacheEntry(
            id: id, task: task, ticket: ticket,
            expiresAt: now.addingTimeInterval(configuration.xtreamCacheDuration), waiters: 1)
        return (id, task)
    }

    /// One waiter is done (it got its answer or was cancelled). When it was the last, and the load is
    /// still in line, the load leaves the line and is forgotten: nobody wants it, and it must not be
    /// cached as an empty answer. A load that is running or done is left alone.
    private func leaveXtreamLoad(key: XtreamRequestKey, id: UUID) {
        guard var entry = xtreamCache[key], entry.id == id else { return }
        entry.waiters = max(entry.waiters - 1, 0)
        xtreamCache[key] = entry
        guard entry.waiters == 0, !entry.finished else { return }
        if xtreamQueue.abandonIfWaiting(entry.ticket) { xtreamCache[key] = nil }
    }

    /// `listings` is `nil` when the load was cancelled before it produced an answer.
    private func xtreamLoadFinished(key: XtreamRequestKey, id: UUID, listings: [ProgramListing]?) {
        guard var entry = xtreamCache[key], entry.id == id else { return }
        entry.finished = true
        xtreamCache[key] = entry
        if let listings { latest.setXtream(key, listings) }
    }

    /// Port of `LoadXtreamSourceSafelyAsync`. Waits for its turn first; the 20 second deadline starts
    /// once the request itself does. `nil` when the caller's task was cancelled.
    private static func loadXtream(
        queue: GuideTicketQueue, ticket: GuideTicketQueue.Ticket, url: URL, session: URLSession,
        configuration: Configuration
    ) async -> [ProgramListing]? {
        defer { queue.finish(ticket) }
        do {
            try await queue.acquire(ticket)
            return try await withTimeout(seconds: configuration.requestTimeout) {
                let limits = GuideDownloadLimits(
                    maxContentLength: configuration.maxShortEPGBytes,
                    maxPlainBytes: configuration.maxShortEPGBytes,
                    maxGzipBytes: nil)
                let body = try await GuideDownload.fetch(session: session, url: url, limits: limits, destination: nil)
                guard case .data(var data) = body else { throw GuideLoadError.invalidData }
                // `JsonDocument` skips a UTF-8 byte order mark; Foundation's parser does not.
                if data.starts(with: [0xEF, 0xBB, 0xBF]) { data.removeFirst(3) }
                return XtreamShortGuide.parse(try JSONValue.parse(data), now: configuration.now())
            }
        } catch {
            return Task.isCancelled ? nil : []
        }
    }
}
