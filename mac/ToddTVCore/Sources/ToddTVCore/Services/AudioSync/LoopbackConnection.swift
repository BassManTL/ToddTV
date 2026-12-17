import Foundation
import Network

/// One accepted TCP connection, with `async` read and write on top of Network.framework.
final class LoopbackConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "ToddTVCore.AudioSyncProxy.connection")

    init(_ connection: NWConnection) {
        self.connection = connection
    }

    /// Whether the peer is on the loopback interface. Only 127.0.0.1 is bound, so this is a second lock.
    var peerIsLoopback: Bool {
        guard case let .hostPort(host, _) = connection.endpoint else { return false }
        switch host {
        case .ipv4(let address): return address.isLoopback
        case .ipv6(let address):
            if address.isLoopback { return true }
            if let mapped = address.asIPv4 { return mapped.isLoopback }
            return false
        case .name(let name, _): return name == "localhost"
        @unknown default: return false
        }
    }

    func start() {
        connection.start(queue: queue)
    }

    /// The next bytes from the peer; `nil` once the peer has closed.
    func receive(maximumLength: Int) async throws -> Data? {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: maximumLength) { data, _, isComplete, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else if let data, !data.isEmpty {
                        continuation.resume(returning: data)
                    } else if isComplete {
                        continuation.resume(returning: nil)
                    } else {
                        continuation.resume(returning: Data())
                    }
                }
            }
        } onCancel: {
            connection.cancel()
        }
    }

    /// Sends `data` as the last thing on the connection (the response says `Connection: close`).
    func sendAndFinish(_ data: Data) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                connection.send(content: data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                })
            }
        } onCancel: {
            connection.cancel()
        }
    }

    func cancel() {
        connection.cancel()
    }
}
