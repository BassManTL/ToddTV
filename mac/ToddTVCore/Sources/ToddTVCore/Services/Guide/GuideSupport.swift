import Foundation
import os

// Small concurrency helpers for the program guide. Nothing here is specific to guide data.

/// A thread-safe "please stop" flag for blocking work that runs on a dispatch queue (the XML
/// parser and the gunzip loop poll it).
final class GuideCancellationFlag: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: false)

    var isCancelled: Bool { state.withLock { $0 } }

    func cancel() {
        state.withLock { $0 = true }
    }
}

/// Runs synchronous, possibly long work on a background queue so it never occupies a thread of
/// the cooperative pool, and turns task cancellation into the work's `GuideCancellationFlag`.
/// Resumes only after the work has returned, so callers can safely delete files it was reading.
func runBlocking<T: Sendable>(
    _ work: @escaping @Sendable (GuideCancellationFlag) throws -> T
) async throws -> T {
    let flag = GuideCancellationFlag()
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, any Error>) in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result { try work(flag) })
            }
        }
    } onCancel: {
        flag.cancel()
    }
}

/// Resumes one continuation exactly once, with whichever of "value" or "cancelled" arrives first.
private final class GuideOneShot<T: Sendable>: Sendable {
    private enum State {
        case idle
        case waiting(CheckedContinuation<T, any Error>)
        case resolved(Result<T, any Error>)
        case consumed
    }

    private let state = OSAllocatedUnfairLock(initialState: State.idle)

    func install(_ continuation: CheckedContinuation<T, any Error>) {
        let early = state.withLock { state -> Result<T, any Error>? in
            switch state {
            case .resolved(let result):
                state = .consumed
                return result
            default:
                state = .waiting(continuation)
                return nil
            }
        }
        if let early { continuation.resume(with: early) }
    }

    func resolve(_ result: Result<T, any Error>) {
        let waiting = state.withLock { state -> CheckedContinuation<T, any Error>? in
            switch state {
            case .idle:
                state = .resolved(result)
                return nil
            case .waiting(let continuation):
                state = .consumed
                return continuation
            case .resolved, .consumed:
                return nil
            }
        }
        waiting?.resume(with: result)
    }
}

/// Port of `AwaitWithCancellationAsync`: waits for a task that other callers share, and stops
/// waiting (throwing `CancellationError`) when the *caller* is cancelled, without cancelling
/// the shared task itself.
func awaitCancellable<T: Sendable>(_ task: Task<T, Never>) async throws -> T {
    try Task.checkCancellation()
    let waiter = GuideOneShot<T>()
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, any Error>) in
            waiter.install(continuation)
            Task { waiter.resolve(.success(await task.value)) }
        }
    } onCancel: {
        waiter.resolve(.failure(CancellationError()))
    }
}

/// The C# service's `CancellationTokenSource _lifetime`. Every background task the service starts
/// is spawned through here, so `shutDown()` can cancel all of them from any thread.
final class GuideLifetime: Sendable {
    private struct State {
        var isShutDown = false
        var cancellers: [UUID: @Sendable () -> Void] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var isShutDown: Bool { state.withLock { $0.isShutDown } }

    /// Starts `work` on its own task. The task is cancelled by `shutDown()`, and forgotten when it
    /// finishes. After shutdown the task starts already cancelled.
    func spawn<T: Sendable>(
        priority: TaskPriority? = .utility,
        _ work: @escaping @Sendable () async -> T
    ) -> Task<T, Never> {
        let id = UUID()
        // The lock stays held until the canceller is registered, so a task that finishes at once
        // waits in `finish` until its registration exists and then removes it.
        return state.withLock { state in
            let task = Task.detached(priority: priority) { [self] in
                let result = await work()
                finish(id)
                return result
            }
            if state.isShutDown {
                task.cancel()
            } else {
                state.cancellers[id] = { task.cancel() }
            }
            return task
        }
    }

    func shutDown() {
        let cancellers = state.withLock { state -> [@Sendable () -> Void] in
            state.isShutDown = true
            defer { state.cancellers.removeAll() }
            return Array(state.cancellers.values)
        }
        for cancel in cancellers { cancel() }
    }

    private func finish(_ id: UUID) {
        state.withLock { $0.cancellers[id] = nil }
    }
}

/// Port of `SemaphoreSlim _xmlWorkers`: at most `permits` holders at once, served first come,
/// first served. A waiter that is cancelled leaves the queue and throws `CancellationError`.
actor GuideLoadLimiter {
    private var available: Int
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)] = []

    init(permits: Int) {
        available = permits
    }

    /// Runs `operation` while holding one permit.
    func withPermit<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
        try await acquire()
        do {
            let result = try await operation()
            release()
            return result
        } catch {
            release()
            throw error
        }
    }

    private func acquire() async throws {
        try Task.checkCancellation()
        if available > 0 {
            available -= 1
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                // Runs on the actor, so nothing can slip in between this check and the append.
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters.append((id, continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func release() {
        if waiters.isEmpty {
            available += 1
        } else {
            waiters.removeFirst().continuation.resume()
        }
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }
}

/// Why a guide load failed. Never leaves the service: every failure becomes an empty result,
/// like the C# `...Safely` methods.
enum GuideLoadError: Error, Sendable, Equatable {
    case badStatus(Int)
    case tooLarge
    case invalidData
    case io
}

/// The identity `OrderAndDeduplicate` groups by: start, stop and exact title.
private struct ProgramListingKey: Hashable {
    var start: Date
    var stop: Date
    var title: String

    init(_ listing: ProgramListing) {
        start = listing.start
        stop = listing.stop
        title = listing.title
    }
}

extension Sequence where Element == ProgramListing {
    /// Port of `OrderAndDeduplicate`: by start, then stop, then title (culture-aware, ignoring
    /// case), keeping the first of any entries with the same start, stop and exact title.
    func orderedAndDeduplicated() -> [ProgramListing] {
        let ordered = enumerated().sorted { lhs, rhs in
            let a = lhs.element, b = rhs.element
            if a.start != b.start { return a.start < b.start }
            if a.stop != b.stop { return a.stop < b.stop }
            let titles = a.title.compare(b.title, options: [.caseInsensitive], range: nil, locale: .current)
            if titles != .orderedSame { return titles == .orderedAscending }
            return lhs.offset < rhs.offset
        }

        var seen = Set<ProgramListingKey>()
        var result: [ProgramListing] = []
        for (_, listing) in ordered where seen.insert(ProgramListingKey(listing)).inserted {
            result.append(listing)
        }
        return result
    }
}
