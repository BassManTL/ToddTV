import Foundation
import Testing
@testable import ToddTVCore

/// The segment download rules of `DownloadAdaptiveSegmentAsync`: status, `Content-Length`, a byte cap
/// counted while streaming, and a total deadline.
@Suite struct AudioSyncDownloaderTests {
    private func fetch(
        _ url: URL, session: URLSession, resource: AudioSyncResource = .segment, maximumBytes: Int = 1000, timeout: Double = 5
    ) async throws -> Data {
        try await AudioSyncDownloader.fetch(
            url, headers: [:], session: session, resource: resource, maximumBytes: maximumBytes, timeoutSeconds: timeout).data
    }

    private func stub(status: Int = 200, headers: [String: String] = [:], body: Data) -> (URL, URLSession) {
        let host = StubURLProtocol.uniqueHost()
        StubURLProtocol.register(host: host) { request in
            (StubURLProtocol.response(request, status: status, headers: headers), body)
        }
        return (URL(string: "https://\(host)/seg.ts")!, StubURLProtocol.makeSession())
    }

    @Test func returnsTheBodyAndTheFinalUrl() async throws {
        let (url, session) = stub(body: Data("hello".utf8))
        let fetched = try await AudioSyncDownloader.fetch(
            url, headers: [:], session: session, resource: .segment, maximumBytes: 1000, timeoutSeconds: 5)
        #expect(fetched.data == Data("hello".utf8))
        #expect(fetched.finalURL == url)
    }

    @Test func bodyExactlyAtTheCapIsAccepted() async throws {
        let (url, session) = stub(body: Data(repeating: 1, count: 1000))
        #expect(try await fetch(url, session: session).count == 1000)
    }

    @Test func bodyOneByteOverTheCapIsRejectedWhileCounting() async {
        // No Content-Length is announced by the stub's tiny header set, so only counting can catch this.
        let (url, session) = stub(body: Data(repeating: 1, count: 1001))
        await #expect(throws: AudioSyncDownloadError.tooLarge(resource: .segment)) {
            _ = try await fetch(url, session: session)
        }
    }

    @Test func announcedContentLengthOverTheCapIsRejectedUpFront() async {
        let (url, session) = stub(headers: ["Content-Length": "1001"], body: Data("tiny".utf8))
        await #expect(throws: AudioSyncDownloadError.tooLarge(resource: .segment)) {
            _ = try await fetch(url, session: session)
        }
    }

    @Test func aStreamWithoutContentLengthStopsAtTheCap() async throws {
        let url = URL(string: "https://stream.test/?chunks=50&size=100")!
        await #expect(throws: AudioSyncDownloadError.tooLarge(resource: .segment)) {
            _ = try await fetch(url, session: ChunkedURLProtocol.makeSession(), maximumBytes: 1000)
        }
        // The same stream under the cap comes through whole.
        let ok = try await fetch(
            URL(string: "https://stream.test/?chunks=10&size=100")!, session: ChunkedURLProtocol.makeSession(), maximumBytes: 1000)
        #expect(ok.count == 1000)
    }

    @Test func theWindowsLimitsAreKept() {
        #expect(AudioSyncLimits.standard.maximumSegmentBytes == 33_554_432)
        #expect(AudioSyncLimits.standard.segmentTimeoutSeconds == 10)
    }

    @Test(arguments: [301, 403, 404, 500, 503])
    func nonSuccessStatusesFail(status: Int) async {
        let (url, session) = stub(status: status, body: Data("x".utf8))
        await #expect(throws: AudioSyncDownloadError.requestFailed(resource: .segment)) {
            _ = try await fetch(url, session: session)
        }
    }

    @Test func nonHttpUrlsFailWithoutTouchingTheSession() async {
        for text in ["file:///etc/hosts", "ftp://example.com/a", "data:text/plain,hi"] {
            await #expect(throws: AudioSyncDownloadError.requestFailed(resource: .segment)) {
                _ = try await fetch(URL(string: text)!, session: HangingURLProtocol.makeSession())
            }
        }
    }

    @Test func aStalledServerHitsTheDeadline() async {
        let started = Date()
        await #expect(throws: TimeoutError.self) {
            _ = try await fetch(URL(string: "https://slow.test/seg.ts")!, session: HangingURLProtocol.makeSession(), timeout: 0.3)
        }
        #expect(Date().timeIntervalSince(started) < 5)
    }

    @Test func cancellingTheCallerStopsTheDownloadWithACancellationError() async {
        let task = Task {
            try await fetch(URL(string: "https://slow.test/seg.ts")!, session: HangingURLProtocol.makeSession(), timeout: 30)
        }
        try? await Task.sleep(nanoseconds: 150_000_000)
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test func errorMessagesMatchTheWindowsExceptions() {
        #expect(AudioSyncDownloadError.requestFailed(resource: .segment).errorDescription == "Media segment request failed.")
        #expect(AudioSyncDownloadError.tooLarge(resource: .segment).errorDescription == "Media segment exceeds the pilot size limit.")
    }

    @Test func requestsCarryTheChannelHeadersAndAFreshCachePolicy() {
        let request = AudioSyncDownloader.makeRequest(
            URL(string: "https://x.test/a.ts")!, headers: ["Referer": "https://r.test/", "X-Token": "abc"], timeoutSeconds: 10)
        #expect(request.value(forHTTPHeaderField: "Referer") == "https://r.test/")
        #expect(request.value(forHTTPHeaderField: "X-Token") == "abc")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "ToddTV/1.0 (Mac Playback)")
        #expect(request.cachePolicy == .reloadIgnoringLocalCacheData)
        #expect(request.httpMethod == "GET")
    }
}
