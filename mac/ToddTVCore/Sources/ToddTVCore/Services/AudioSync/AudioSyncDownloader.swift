import Foundation

/// Downloads one playlist or segment with a total deadline and a byte cap, the way
/// `DownloadAdaptiveSegmentAsync` does: check the status, check `Content-Length`, then count bytes as
/// they arrive and stop as soon as the cap is passed.
enum AudioSyncDownloader {
    struct Fetched: Sendable {
        let data: Data
        /// The URL the bytes came from after any redirects; relative URIs resolve against it.
        let finalURL: URL
    }

    static func fetch(
        _ url: URL,
        headers: [String: String],
        session: URLSession,
        resource: AudioSyncResource,
        maximumBytes: Int,
        timeoutSeconds: Double
    ) async throws -> Fetched {
        guard url.isHTTPOrHTTPS else { throw AudioSyncDownloadError.requestFailed(resource: resource) }
        let request = makeRequest(url, headers: headers, timeoutSeconds: timeoutSeconds)
        do {
            return try await withTimeout(seconds: timeoutSeconds) {
                try await download(request, session: session, resource: resource, maximumBytes: maximumBytes)
            }
        } catch {
            // The caller stopped waiting: say so, rather than reporting the URLSession cancellation as a failure.
            if Task.isCancelled { throw CancellationError() }
            // URLSession's own idle timer and our total deadline are both ten seconds; either one is "timed out".
            if let urlError = error as? URLError, urlError.code == .timedOut { throw TimeoutError() }
            throw error
        }
    }

    /// The channel's headers on top of a Mac user agent; a header the channel set wins, in any letter case.
    static func makeRequest(_ url: URL, headers: [String: String], timeoutSeconds: Double) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeoutSeconds
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpMethod = "GET"
        if !headers.keys.contains(where: { $0.caseInsensitiveCompare("User-Agent") == .orderedSame }) {
            request.setValue(AudioSyncDefaults.userAgent, forHTTPHeaderField: "User-Agent")
        }
        for (name, value) in headers where !name.isEmpty {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }

    private static func download(
        _ request: URLRequest,
        session: URLSession,
        resource: AudioSyncResource,
        maximumBytes: Int
    ) async throws -> Fetched {
        let collector = Collector(resource: resource, maximumBytes: maximumBytes)
        let task = session.dataTask(with: request)
        // Per-task delegate: receives the response and each chunk without replacing the session's own delegate.
        task.delegate = collector
        return try await withTaskCancellationHandler {
            try await collector.result(starting: task)
        } onCancel: {
            task.cancel()
        }
    }

    /// Gathers the body of one task, and ends it early when the status or size is unacceptable.
    private final class Collector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let resource: AudioSyncResource
        private let maximumBytes: Int
        private let lock = NSLock()
        private var data = Data()
        private var finalURL: URL?
        private let outcome = OneShot<Fetched>()

        init(resource: AudioSyncResource, maximumBytes: Int) {
            self.resource = resource
            self.maximumBytes = maximumBytes
        }

        func result(starting task: URLSessionDataTask) async throws -> Fetched {
            try Task.checkCancellation()
            return try await outcome.wait { task.resume() }
        }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
        ) {
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                outcome.complete(.failure(AudioSyncDownloadError.requestFailed(resource: resource)))
                completionHandler(.cancel)
                return
            }
            if http.expectedContentLength > Int64(maximumBytes) {
                outcome.complete(.failure(AudioSyncDownloadError.tooLarge(resource: resource)))
                completionHandler(.cancel)
                return
            }
            lock.withLock { finalURL = http.url ?? dataTask.originalRequest?.url }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
            guard !outcome.isComplete else { return }
            let overflow = lock.withLock { () -> Bool in
                if data.count + chunk.count > maximumBytes { return true }
                data.append(chunk)
                return false
            }
            if overflow {
                outcome.complete(.failure(AudioSyncDownloadError.tooLarge(resource: resource)))
                dataTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let (body, url) = lock.withLock { (data, finalURL ?? task.currentRequest?.url ?? task.originalRequest?.url) }
            if let error {
                outcome.complete(.failure(error))
            } else if let url {
                outcome.complete(.success(Fetched(data: body, finalURL: url)))
            } else {
                outcome.complete(.failure(AudioSyncDownloadError.requestFailed(resource: resource)))
            }
        }
    }
}
