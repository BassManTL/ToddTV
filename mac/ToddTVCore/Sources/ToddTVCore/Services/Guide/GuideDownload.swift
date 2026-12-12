import Foundation
import os

/// What a guide download produced.
enum GuideDownloadBody: Sendable {
    /// The whole body, for the small Xtream responses.
    case data(Data)
    /// The body, streamed to a file the caller must delete. `isGzip` says the first two bytes were
    /// the gzip magic number.
    case file(URL, isGzip: Bool)
}

/// The size rules of one download. C# applies them in different places (response header, bytes
/// read from the network, bytes read after decompression); here they all apply to the bytes this
/// code sees, which `URLSession` has already passed through any `Content-Encoding` decoding.
struct GuideDownloadLimits: Sendable {
    /// A declared `Content-Length` above this fails before any body is read.
    var maxContentLength: Int64
    /// Body bytes of a non-gzip body. Like C#'s `LimitedReadStream`, reaching the limit fails.
    var maxPlainBytes: Int64
    /// Body bytes of a gzip body (the compressed size), or `nil` when gzip is not detected.
    var maxGzipBytes: Int64?
}

/// Streams one GET response with the guide's rules: no redirects, 2xx only, size limits enforced
/// while the bytes arrive, and bounded memory (the body goes straight to a file for big
/// responses). Cancelling the calling task cancels the transfer.
enum GuideDownload {
    /// - Parameter destination: the file to write the body to, or `nil` to keep it in memory.
    static func fetch(
        session: URLSession,
        url: URL,
        limits: GuideDownloadLimits,
        destination: URL?
    ) async throws -> GuideDownloadBody {
        try Task.checkCancellation()
        let delegate = try GuideDownloadDelegate(limits: limits, destination: destination)
        // Guide data is cached by the service, on its own schedule; never by URLSession's HTTP cache.
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        // Windows makes a new handler for every guide request, so no cookie outlives one. The Mac's session
        // is shared: short-guide calls of two accounts on one server must not share a session cookie.
        request.httpShouldHandleCookies = false
        let task = session.dataTask(with: request)
        task.delegate = delegate
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<GuideDownloadBody, any Error>) in
                delegate.install(continuation)
                task.resume()
            }
        } onCancel: {
            delegate.abort(CancellationError())
            task.cancel()
        }
    }
}

/// Collects one response. Every callback and `abort` goes through `state`, and `finish` resolves
/// the continuation exactly once; anything that arrives later is ignored.
private final class GuideDownloadDelegate: NSObject, URLSessionDataDelegate, Sendable {
    private struct State {
        var handle: FileHandle?
        var fileURL: URL?
        var memory = Data()
        var received: Int64 = 0
        var prefix: [UInt8] = []
        var isGzip = false
        var continuation: CheckedContinuation<GuideDownloadBody, any Error>?
        var early: Result<GuideDownloadBody, any Error>?
        var finished = false
    }

    private let limits: GuideDownloadLimits
    private let state: OSAllocatedUnfairLock<State>

    init(limits: GuideDownloadLimits, destination: URL?) throws {
        self.limits = limits
        var initial = State()
        if let destination {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
                throw GuideLoadError.io
            }
            initial.handle = try FileHandle(forWritingTo: destination)
            initial.fileURL = destination
        }
        state = OSAllocatedUnfairLock(initialState: initial)
        super.init()
    }

    func install(_ continuation: CheckedContinuation<GuideDownloadBody, any Error>) {
        let early = state.withLock { state -> Result<GuideDownloadBody, any Error>? in
            if let early = state.early {
                state.early = nil
                return early
            }
            state.continuation = continuation
            return nil
        }
        if let early { continuation.resume(with: early) }
    }

    func abort(_ error: any Error) {
        finish { _ in .failure(error) }
    }

    // MARK: URLSessionDataDelegate

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        // `EnsureSuccessStatusCode`: 200...299 only. With redirects off, a 3xx lands here too.
        guard let http = response as? HTTPURLResponse else {
            abort(GuideLoadError.invalidData)
            completionHandler(.cancel)
            return
        }
        guard (200..<300).contains(http.statusCode) else {
            abort(GuideLoadError.badStatus(http.statusCode))
            completionHandler(.cancel)
            return
        }
        if let header = http.value(forHTTPHeaderField: "Content-Length"),
           let declared = Int64(header.trimmed), declared > limits.maxContentLength {
            abort(GuideLoadError.tooLarge)
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let failure = state.withLock { state -> GuideLoadError? in
            guard !state.finished else { return nil }
            if limits.maxGzipBytes != nil, state.prefix.count < 2 {
                state.prefix.append(contentsOf: data.prefix(2 - state.prefix.count))
                if state.prefix.count == 2 { state.isGzip = state.prefix == [0x1f, 0x8b] }
            }
            state.received += Int64(data.count)
            let limit = state.isGzip ? (limits.maxGzipBytes ?? limits.maxPlainBytes) : limits.maxPlainBytes
            if state.received >= limit { return .tooLarge }
            if let handle = state.handle {
                do { try handle.write(contentsOf: data) } catch { return .io }
            } else {
                state.memory.append(data)
            }
            return nil
        }
        if let failure {
            abort(failure)
            dataTask.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        // `AllowAutoRedirect = false`: hand back the 3xx response itself, which then fails the status check.
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        finish { state in
            if let error { return .failure(error) }
            if let handle = state.handle, let url = state.fileURL {
                do { try handle.close() } catch { return .failure(GuideLoadError.io) }
                state.handle = nil
                return .success(.file(url, isGzip: state.isGzip))
            }
            return .success(.data(state.memory))
        }
    }

    /// Resolves the download once. A failure closes and deletes the file; a success hands it over.
    private func finish(_ makeResult: @Sendable (inout State) -> Result<GuideDownloadBody, any Error>) {
        let (continuation, result) = state.withLock { state -> (CheckedContinuation<GuideDownloadBody, any Error>?, Result<GuideDownloadBody, any Error>?) in
            guard !state.finished else { return (nil, nil) }
            state.finished = true
            let result = makeResult(&state)
            if case .failure = result {
                try? state.handle?.close()
                state.handle = nil
                if let url = state.fileURL { try? FileManager.default.removeItem(at: url) }
                state.memory = Data()
            }
            if let continuation = state.continuation {
                state.continuation = nil
                return (continuation, result)
            }
            state.early = result
            return (nil, nil)
        }
        if let continuation, let result { continuation.resume(with: result) }
    }
}
