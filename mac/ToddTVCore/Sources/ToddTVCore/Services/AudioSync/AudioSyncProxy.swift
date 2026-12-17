import Foundation
import Network

/// A loopback HTTP proxy that lets the Mac app do what Windows does with
/// `AdaptiveMediaSource.DownloadRequested`: hand AVPlayer HLS `.ts` segments whose PES timestamps were
/// shifted by `MpegTsTiming`.
///
/// AVPlayer is given `AudioSyncPlayback.url`. The proxy fetches the real playlists, rewrites them so
/// `.ts` segments (and the playlists that lead to them) come back through it, and patches each segment.
/// Everything else in a playlist points straight at the upstream server again.
///
/// Safety:
/// - The listener is bound to 127.0.0.1 (never all interfaces) and drops any peer that is not loopback.
/// - Every path starts with a random 192-bit token that belongs to one playback attempt. A request without
///   a live token is a 404, so another local program or a web page can't use the proxy as an open relay.
/// - The rest of the path is an opaque id the attempt issued for one upstream resource: the starting
///   playlist, or a reference found in a playlist the proxy served. A token can't reach anything else (an
///   unknown id is a 404), and a loopback URL holds no part of an upstream URL or its credentials.
/// - Only a handful of attempts stay valid at once; starting a new attempt for the same stream, ending one
///   or stopping the proxy revokes the old tokens.
/// - Only http and https upstream URLs are ever fetched, and a served playlist names nothing else: a `file:`
///   or other reference in an upstream playlist becomes a loopback URL that always fails.
public actor AudioSyncProxy {
    /// Segment outcomes, for the A/V Sync status line. One consumer should iterate this.
    public nonisolated let events: AsyncStream<AudioSyncEvent>

    private nonisolated let eventSink: AsyncStream<AudioSyncEvent>.Continuation
    private nonisolated let session: URLSession
    private nonisolated let limits: AudioSyncLimits

    /// Attempts that may still use the proxy. Older ones are dropped beyond this many.
    static let maximumLiveAttempts = 4
    /// Connections served at once; more are closed on arrival.
    static let maximumConnections = 64
    private struct Attempt: Sendable {
        let id: Int
        let token: String
        let upstream: URL
        let offsetMilliseconds: Int
        let headers: [String: String]
        /// Names the attempt's resources (`AudioSyncResourceNamer`).
        let namer: AudioSyncResourceNamer
    }

    private struct LiveConnection {
        let task: Task<Void, Never>
        var attemptID: Int?
    }

    private var listener: NWListener?
    private var port: UInt16?
    private var startTask: Task<UInt16, Error>?
    /// Bumped by `stop()` so a start that was in flight notices it was cancelled.
    private var generation = 0
    /// The newest `playbackURL` call still running for each upstream, by ticket. A call takes its ticket
    /// before it first suspends, so an older call that resumes later finds it was superseded instead of
    /// revoking the newer call's attempt. Entries leave when their call returns, and on `stop()`.
    private var latestStarts: [URL: UInt64] = [:]
    private var nextStartTicket: UInt64 = 0
    /// For tests: awaited in `playbackURL` right after the listener is up, before the call checks whether
    /// it was superseded, so a test can choose the order in which overlapping calls resume. Never set in
    /// the app, where that point has no suspension once the proxy runs.
    private var resumeHook: (@Sendable () async -> Void)?

    private var attempts: [String: Attempt] = [:]
    /// What each live attempt may fetch, by token. Kept apart from `Attempt`, which requests copy.
    private var resourceTables: [String: AudioSyncResourceTable] = [:]
    private var attemptOrder: [String] = []
    private var nextAttemptID = 1
    private var connections: [UUID: LiveConnection] = [:]

    public init(session: URLSession = URLSession(configuration: .ephemeral)) {
        self.init(session: session, limits: .standard)
    }

    init(session: URLSession, limits: AudioSyncLimits) {
        self.session = session
        self.limits = limits
        let (stream, continuation) = AsyncStream.makeStream(of: AudioSyncEvent.self, bufferingPolicy: .bufferingNewest(256))
        events = stream
        eventSink = continuation
    }

    deinit {
        listener?.cancel()
        eventSink.finish()
    }

    // MARK: - Public API

    /// Binds 127.0.0.1 on a free port and starts accepting connections. Does nothing when already running.
    /// `playbackURL` starts the proxy itself, so calling this first is optional.
    public func start() async throws {
        _ = try await ensureRunning()
    }

    /// Closes the listener and every connection, and revokes every token.
    public func stop() {
        generation += 1
        latestStarts.removeAll()
        startTask?.cancel()
        startTask = nil
        listener?.cancel()
        listener = nil
        port = nil
        for connection in connections.values { connection.task.cancel() }
        connections.removeAll()
        attempts.removeAll()
        resourceTables.removeAll()
        attemptOrder.removeAll()
    }

    /// Prepares one playback attempt and returns the URL to give AVPlayer.
    ///
    /// - Parameters:
    ///   - upstream: the channel's HLS playlist URL (http or https).
    ///   - offsetMilliseconds: the signed offset, as for `MpegTsTiming.applySignedOffset`. At 0 the proxy only
    ///     relays; the app normally plays such a stream directly instead.
    ///   - headers: sent with every upstream request (User-Agent, Referer, ...).
    ///
    /// Earlier attempts for the same `upstream` are revoked, as are the oldest ones beyond a small limit.
    /// A call that is overtaken while it waits for the listener (a newer call for the same `upstream`, or
    /// `stop()`) throws `CancellationError` and changes nothing, whichever call resumes first.
    public func playbackURL(
        for upstream: URL,
        offsetMilliseconds: Int,
        headers: [String: String]
    ) async throws -> AudioSyncPlayback {
        guard upstream.isHTTPOrHTTPS else { throw AudioSyncProxyError.unsupportedURL }
        // Take a place in line before the first suspension.
        nextStartTicket += 1
        let ticket = nextStartTicket
        let startedIn = generation
        latestStarts[upstream] = ticket
        defer { if latestStarts[upstream] == ticket { latestStarts[upstream] = nil } }

        _ = try await ensureRunning()
        if let resumeHook { await resumeHook() }
        guard generation == startedIn, latestStarts[upstream] == ticket else { throw CancellationError() }
        guard let port else { throw AudioSyncProxyError.notRunning }

        for stale in attempts.values where stale.upstream == upstream {
            revoke(stale)
        }
        let attempt = Attempt(
            id: nextAttemptID, token: Self.makeToken(), upstream: upstream,
            offsetMilliseconds: offsetMilliseconds, headers: headers, namer: AudioSyncResourceNamer())
        nextAttemptID += 1
        let root = AudioSyncProxiedResource(upstream: upstream, kind: .playlist)
        let rootID = attempt.namer.id(for: root)
        attempts[attempt.token] = attempt
        resourceTables[attempt.token] = AudioSyncResourceTable(
            root: root, rootID: rootID, capacity: limits.resourceCapacity)
        attemptOrder.append(attempt.token)
        while attemptOrder.count > Self.maximumLiveAttempts, let oldest = attempts[attemptOrder[0]] {
            revoke(oldest)
        }

        let path = AudioSyncRoute.path(token: attempt.token, kind: .playlist, resourceID: rootID)
        guard let url = URL(string: "http://127.0.0.1:\(port)\(path)") else { throw AudioSyncProxyError.notRunning }
        return AudioSyncPlayback(url: url, attempt: attempt.id)
    }

    /// Revokes an attempt (the player stopped or moved on) and drops its requests that are still running.
    public func endAttempt(_ attempt: Int) {
        if let found = attempts.values.first(where: { $0.id == attempt }) {
            revoke(found)
        }
    }

    func setResumeHook(_ hook: (@Sendable () async -> Void)?) {
        resumeHook = hook
    }

    /// How many `playbackURL` calls are waiting to make their attempt. For tests.
    var pendingStartCount: Int { latestStarts.count }

    // MARK: - Attempts

    private func revoke(_ attempt: Attempt) {
        attempts[attempt.token] = nil
        resourceTables[attempt.token] = nil
        attemptOrder.removeAll { $0 == attempt.token }
        for (id, connection) in connections where connection.attemptID == attempt.id {
            connection.task.cancel()
            connections[id] = nil
        }
    }

    /// 192 random bits, base64url.
    static func makeToken() -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<24).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return Data(bytes).base64URLEncodedString()
    }

    /// The attempt and upstream resource a request names, when its token is live and the attempt issued
    /// that id for that kind. Ties the connection to the attempt, so revoking the attempt drops it.
    private func claim(
        _ route: AudioSyncRoute.Parsed, connection id: UUID
    ) -> (attempt: Attempt, upstream: URL, port: UInt16)? {
        guard let attempt = attempts[route.token], let port,
              let resource = resourceTables[route.token]?.resource(for: route.resourceID, kind: route.kind)
        else { return nil }
        resourceTables[route.token]?.touch(route.resourceID)
        connections[id]?.attemptID = attempt.id
        return (attempt, resource.upstream, port)
    }

    /// Records the resources a served playlist names, so their ids resolve. False when the attempt ended.
    private func issue(_ resources: [(resource: AudioSyncProxiedResource, id: String)], for attempt: Attempt) -> Bool {
        guard isLive(attempt), var table = resourceTables.removeValue(forKey: attempt.token) else { return false }
        for (resource, id) in resources { table.issue(resource, id: id) }
        resourceTables[attempt.token] = table
        return true
    }

    /// The upstream resource behind a loopback URL this proxy handed out, while its attempt is live. For
    /// tests and diagnostics; requests go through `claim`.
    func resource(at url: URL) -> AudioSyncProxiedResource? {
        guard let route = AudioSyncRoute.parse(path: url.path), attempts[route.token] != nil else { return nil }
        return resourceTables[route.token]?.resource(for: route.resourceID, kind: route.kind)
    }

    private func isLive(_ attempt: Attempt) -> Bool {
        attempts[attempt.token]?.id == attempt.id
    }

    // MARK: - Listener

    private func ensureRunning() async throws -> UInt16 {
        if let port { return port }
        if let startTask { return try await startTask.value }
        let task = Task { try await self.bindListener() }
        startTask = task
        // `stop()` may have replaced it with a newer start by the time this one ends.
        defer { if startTask == task { startTask = nil } }
        return try await task.value
    }

    private func bindListener() async throws -> UInt16 {
        let startedAt = generation
        let parameters = NWParameters.tcp
        // The loopback address only, on any free port: never reachable from another machine.
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters)

        let ready = OneShot<UInt16>()
        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                ready.complete(.success(listener.port?.rawValue ?? 0))
            case .failed(let error):
                ready.complete(.failure(error))
                listener.cancel()
                Task { await self?.listenerEnded(listener) }
            case .cancelled:
                ready.complete(.failure(CancellationError()))
                Task { await self?.listenerEnded(listener) }
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else {
                connection.cancel()
                return
            }
            Task { await self.accept(connection) }
        }
        listener.start(queue: DispatchQueue(label: "ToddTVCore.AudioSyncProxy.listener"))

        let boundPort: UInt16
        do {
            boundPort = try await withTaskCancellationHandler {
                try await ready.wait()
            } onCancel: {
                listener.cancel()
            }
        } catch {
            listener.cancel()
            throw error
        }
        guard boundPort != 0, generation == startedAt else {
            listener.cancel()
            throw generation == startedAt ? AudioSyncProxyError.notRunning : CancellationError()
        }
        self.listener = listener
        port = boundPort
        return boundPort
    }

    private func listenerEnded(_ ended: NWListener) {
        guard listener === ended else { return }
        listener = nil
        port = nil
        for connection in connections.values { connection.task.cancel() }
        connections.removeAll()
        attempts.removeAll()
        resourceTables.removeAll()
        attemptOrder.removeAll()
    }

    // MARK: - Connections

    private func accept(_ raw: NWConnection) {
        let connection = LoopbackConnection(raw)
        guard listener != nil, connection.peerIsLoopback, connections.count < Self.maximumConnections else {
            connection.cancel()
            return
        }
        let id = UUID()
        connection.start()
        // Detached: the work must not queue behind this actor, which only keeps the bookkeeping.
        let task = Task.detached { [self] in
            await serve(connection, id: id)
            await finished(id)
        }
        connections[id] = LiveConnection(task: task, attemptID: nil)
    }

    private func finished(_ id: UUID) {
        connections[id] = nil
    }

    private nonisolated func serve(_ connection: LoopbackConnection, id: UUID) async {
        defer { connection.cancel() }

        let request: LoopbackRequest
        switch await readRequest(from: connection) {
        case .request(let parsed):
            request = parsed
        case .tooLarge:
            await reply(connection, LoopbackHTTP.errorResponse(status: 431))
            return
        case .malformed:
            await reply(connection, LoopbackHTTP.errorResponse(status: 400))
            return
        case .gone:
            return
        }

        let isHead = request.method == "HEAD"
        guard request.method == "GET" || isHead else {
            await reply(connection, LoopbackHTTP.errorResponse(status: 405, extraHeaders: [("Allow", "GET, HEAD")]))
            return
        }
        guard let route = AudioSyncRoute.parse(path: request.path),
              let (attempt, upstream, port) = await claim(route, connection: id) else {
            await reply(connection, LoopbackHTTP.errorResponse(status: 404, includeBody: !isHead))
            return
        }

        let response: Data?
        switch route.kind {
        case .playlist:
            response = await playlistResponse(for: upstream, attempt: attempt, port: port, includeBody: !isHead)
        case .segment:
            response = await segmentResponse(for: upstream, attempt: attempt, includeBody: !isHead, emitsEvent: !isHead)
        }
        // `nil`: the attempt ended while the request ran, so nobody is waiting for an answer.
        if let response { await reply(connection, response) }
    }

    private enum ReadOutcome {
        case request(LoopbackRequest)
        case tooLarge
        case malformed
        case gone
    }

    private nonisolated func readRequest(from connection: LoopbackConnection) async -> ReadOutcome {
        do {
            return try await withTimeout(seconds: limits.requestHeadTimeoutSeconds) {
                var buffer = Data()
                while true {
                    if let head = LoopbackHTTP.requestHead(in: buffer) {
                        if head.count > LoopbackHTTP.maximumRequestHeadBytes { return .tooLarge }
                        if let request = LoopbackHTTP.parseRequestLine(head) { return ReadOutcome.request(request) }
                        return .malformed
                    }
                    if buffer.count > LoopbackHTTP.maximumRequestHeadBytes { return .tooLarge }
                    guard let chunk = try await connection.receive(maximumLength: 4096) else { return .gone }
                    buffer.append(chunk)
                }
            }
        } catch {
            return .gone
        }
    }

    private nonisolated func reply(_ connection: LoopbackConnection, _ data: Data) async {
        _ = try? await withTimeout(seconds: limits.responseWriteTimeoutSeconds) {
            try await connection.sendAndFinish(data)
        }
    }

    // MARK: - Playlists

    private nonisolated func playlistResponse(
        for upstream: URL, attempt: Attempt, port: UInt16, includeBody: Bool
    ) async -> Data? {
        do {
            let fetched = try await AudioSyncDownloader.fetch(
                upstream, headers: attempt.headers, session: session, resource: .playlist,
                maximumBytes: limits.maximumPlaylistBytes, timeoutSeconds: limits.playlistTimeoutSeconds)
            guard let text = HLSPlaylistText.decode(fetched.data) else { throw AudioSyncDownloadError.notAPlaylist }
            guard await isLive(attempt) else { return nil }

            // Every reference that comes back through the proxy gets an id; they resolve once issued below.
            var issued: [(resource: AudioSyncProxiedResource, id: String)] = []
            let token = attempt.token
            let namer = attempt.namer
            let rewriter = AudioSyncPlaylistRewriter(
                proxyURL: { target, kind in
                    let resource = AudioSyncProxiedResource(upstream: target, kind: kind)
                    let id = namer.id(for: resource)
                    issued.append((resource, id))
                    return "http://127.0.0.1:\(port)\(AudioSyncRoute.path(token: token, kind: kind, resourceID: id))"
                },
                blockedURL: "http://127.0.0.1:\(port)\(AudioSyncRoute.blockedPath)",
                maximumLines: limits.maximumPlaylistLines,
                maximumBytes: limits.maximumRewrittenPlaylistBytes)
            let body = Data(try rewriter.rewrite(text, baseURL: fetched.finalURL).utf8)
            guard await issue(issued, for: attempt) else { return nil }
            return LoopbackHTTP.response(
                status: 200, contentType: "application/vnd.apple.mpegurl", body: body, includeBody: includeBody)
        } catch is CancellationError {
            return nil
        } catch {
            return LoopbackHTTP.errorResponse(status: 502, includeBody: includeBody)
        }
    }

    // MARK: - Segments

    private nonisolated func segmentResponse(
        for upstream: URL, attempt: Attempt, includeBody: Bool, emitsEvent: Bool
    ) async -> Data? {
        func emit(_ kind: AudioSyncEvent.Kind) async {
            guard emitsEvent, attempt.offsetMilliseconds != 0, await isLive(attempt) else { return }
            eventSink.yield(AudioSyncEvent(attempt: attempt.id, offsetMilliseconds: attempt.offsetMilliseconds, kind: kind))
        }

        do {
            let original = try await AudioSyncDownloader.fetch(
                upstream, headers: attempt.headers, session: session, resource: .segment,
                maximumBytes: limits.maximumSegmentBytes, timeoutSeconds: limits.segmentTimeoutSeconds).data
            guard await isLive(attempt) else { return nil }

            // At 0 ms Windows doesn't hook the download at all: relay the bytes and say nothing.
            guard attempt.offsetMilliseconds != 0 else {
                return LoopbackHTTP.response(status: 200, contentType: "video/mp2t", body: original, includeBody: includeBody)
            }

            // Serve the patched bytes, or the original ones when the parser declines, exactly as Windows does.
            let outcome = MpegTsTiming.applySignedOffset(original, milliseconds: attempt.offsetMilliseconds)
            await emit(outcome.applied ? .patched : .unsupported(detail: outcome.result.detail))
            return LoopbackHTTP.response(status: 200, contentType: "video/mp2t", body: outcome.data, includeBody: includeBody)
        } catch is CancellationError {
            return nil
        } catch {
            await emit(.failed)
            // Windows completes the deferral without a result when a segment can't be fetched or read, so
            // `AdaptiveMediaSource` downloads that segment itself and plays it unpatched. A redirect to the
            // original segment lets AVPlayer do the same. (A playlist that fails stays a 502: Windows fails it
            // too.) A URL that can't go in a header safely gets a 502 instead.
            return LoopbackHTTP.redirectResponse(to: upstream.absoluteString, includeBody: includeBody)
                ?? LoopbackHTTP.errorResponse(status: 502, includeBody: includeBody)
        }
    }
}
