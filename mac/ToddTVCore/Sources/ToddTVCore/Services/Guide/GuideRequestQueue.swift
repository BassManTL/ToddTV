import Foundation
import os

// Support for the Xtream short-guide requests: a first-come, first-served limit on how many run at once,
// and a place to read what has already been loaded without waiting. Nothing here is specific to a provider.

/// At most `permits` holders at once, served strictly in the order their places were taken.
///
/// `GuideLoadLimiter` puts a caller in line when the caller reaches it, so the order follows whichever task
/// happens to start first. Here a place is taken synchronously with `enqueue()`, in the order the loads were
/// requested, and the holder later waits for its turn with `acquire(_:)`.
///
/// A holder that nobody wants any more leaves the line with `abandonIfWaiting(_:)`, without disturbing
/// the others. Whoever took a place must call `finish(_:)` exactly once, whatever happened.
final class GuideTicketQueue: Sendable {
    struct Ticket: Hashable, Sendable {
        fileprivate let id: UInt64
    }

    private enum Phase {
        /// In line, and no task is suspended on it yet.
        case waiting
        /// In line, with a task suspended until it is told.
        case suspended(CheckedContinuation<Void, any Error>)
        /// Holds a permit.
        case granted
        /// Left the line; `acquire` throws `CancellationError`.
        case abandoned
    }

    private struct State {
        var available: Int
        var nextID: UInt64 = 0
        /// Ids in `waiting` or `suspended`, in the order the places were taken.
        var line: [UInt64] = []
        var phases: [UInt64: Phase] = [:]
    }

    private let state: OSAllocatedUnfairLock<State>

    init(permits: Int) {
        state = OSAllocatedUnfairLock(initialState: State(available: max(permits, 1)))
    }

    /// Takes the next place in line. It holds a permit at once when one is free and nobody is ahead.
    func enqueue() -> Ticket {
        state.withLock { state in
            let id = state.nextID
            state.nextID += 1
            // A free permit means an empty line: a permit that frees up goes to the first in line.
            if state.available > 0 {
                state.available -= 1
                state.phases[id] = .granted
            } else {
                state.line.append(id)
                state.phases[id] = .waiting
            }
            return Ticket(id: id)
        }
    }

    /// Waits until the ticket holds a permit.
    /// - Throws: `CancellationError` when the calling task is cancelled, or the ticket was abandoned.
    func acquire(_ ticket: Ticket) async throws {
        try Task.checkCancellation()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let early: Result<Void, any Error>? = state.withLock { state in
                    switch state.phases[ticket.id] {
                    case .granted?:
                        return .success(())
                    case .waiting?:
                        state.phases[ticket.id] = .suspended(continuation)
                        return nil
                    default:
                        return .failure(CancellationError())
                    }
                }
                if let early { continuation.resume(with: early) }
            }
        } onCancel: {
            abandonIfWaiting(ticket)
        }
    }

    /// Leaves the line when the ticket has not been served yet. Returns `false`, and changes nothing, when
    /// it already holds a permit (its load is running) or is gone.
    @discardableResult
    func abandonIfWaiting(_ ticket: Ticket) -> Bool {
        let (left, continuation) = state.withLock { state -> (Bool, CheckedContinuation<Void, any Error>?) in
            switch state.phases[ticket.id] {
            case .waiting?:
                state.line.removeAll { $0 == ticket.id }
                state.phases[ticket.id] = .abandoned
                return (true, nil)
            case .suspended(let continuation)?:
                state.line.removeAll { $0 == ticket.id }
                state.phases[ticket.id] = .abandoned
                return (true, continuation)
            default:
                return (false, nil)
            }
        }
        continuation?.resume(throwing: CancellationError())
        return left
    }

    /// Gives the ticket up: its permit goes to the next in line, or its place in line is dropped.
    func finish(_ ticket: Ticket) {
        let (next, leaving) = state.withLock { state -> (CheckedContinuation<Void, any Error>?, CheckedContinuation<Void, any Error>?) in
            switch state.phases.removeValue(forKey: ticket.id) {
            case .granted?:
                return (Self.passPermit(&state), nil)
            case .waiting?:
                state.line.removeAll { $0 == ticket.id }
                return (nil, nil)
            case .suspended(let continuation)?:
                state.line.removeAll { $0 == ticket.id }
                return (nil, continuation)
            case .abandoned?, nil:
                return (nil, nil)
            }
        }
        next?.resume()
        leaving?.resume(throwing: CancellationError())
    }

    /// Hands a freed permit to the first in line (returning its continuation to resume, if it is suspended),
    /// or keeps it available.
    private static func passPermit(_ state: inout State) -> CheckedContinuation<Void, any Error>? {
        while !state.line.isEmpty {
            let id = state.line.removeFirst()
            switch state.phases[id] {
            case .waiting?:
                state.phases[id] = .granted
                return nil
            case .suspended(let continuation)?:
                state.phases[id] = .granted
                return continuation
            default:
                continue
            }
        }
        state.available += 1
        return nil
    }

    /// Places in line that hold no permit yet. For tests.
    var waitingCount: Int { state.withLock { $0.line.count } }
}

/// One Xtream short-guide request: the account and the stream.
struct XtreamRequestKey: Hashable, Sendable {
    let endpoint: XtreamProgramGuideEndpoint
    let streamID: String
}

/// What the service last finished loading, readable at any time without waiting for a load. A list row asks
/// here for its subtitle. Entries stay until a newer load replaces them, so they can be older than the
/// service's four-minute cache.
final class GuideLatestListings: Sendable {
    private struct State {
        var xtream: [XtreamRequestKey: [ProgramListing]] = [:]
        /// By XMLTV source URL, then channel id.
        var xml: [String: [String: [ProgramListing]]] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func setXtream(_ key: XtreamRequestKey, _ listings: [ProgramListing]) {
        state.withLock { $0.xtream[key] = listings }
    }

    func xtream(_ key: XtreamRequestKey) -> [ProgramListing]? {
        state.withLock { $0.xtream[key] }
    }

    func setXML(source: String, byChannel: [String: [ProgramListing]]) {
        state.withLock { $0.xml[source] = byChannel }
    }

    func xml(source: String) -> [String: [ProgramListing]]? {
        state.withLock { $0.xml[source] }
    }
}
