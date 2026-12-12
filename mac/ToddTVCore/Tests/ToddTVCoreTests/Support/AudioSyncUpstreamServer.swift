import Foundation
import Network
@testable import ToddTVCore

/// A real HTTP/1.1 server on 127.0.0.1, for the few tests that need the genuine URLSession stack
/// (real redirects, close-delimited bodies, a server that goes quiet) rather than `StubURLProtocol`.
final class LocalUpstreamServer: @unchecked Sendable {
    struct Request: Sendable {
        let path: String
        let headers: [String: String]
    }

    enum Reply: Sendable {
        /// `announcedLength` overrides `Content-Length`; `.some(nil)`-style omission is `omitLength: true`
        /// (the body then ends when the connection closes).
        case response(status: Int = 200, headers: [String: String] = [:], body: Data, announcedLength: Int? = nil, omitLength: Bool = false)
        case redirect(String)
        /// Accept the request and never answer.
        case stall
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "ToddTVCoreTests.LocalUpstreamServer")
    private let lock = NSLock()
    private var held: [NWConnection] = []
    private var seen: [Request] = []
    private let handler: @Sendable (Request) -> Reply
    private(set) var port: UInt16 = 0

    init(handler: @escaping @Sendable (Request) -> Reply) async throws {
        self.handler = handler
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
        let ready = OneShot<UInt16>()
        listener.stateUpdateHandler = { [listener] state in
            switch state {
            case .ready: ready.complete(.success(listener.port?.rawValue ?? 0))
            case .failed(let error): ready.complete(.failure(error))
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: queue)
        port = try await ready.wait()
    }

    func url(_ path: String) -> URL { URL(string: "http://127.0.0.1:\(port)\(path)")! }

    var requests: [Request] { lock.withLock { seen } }

    func stop() {
        listener.cancel()
        let connections = lock.withLock { () -> [NWConnection] in
            defer { held.removeAll() }
            return held
        }
        for connection in connections { connection.cancel() }
    }

    private func accept(_ connection: NWConnection) {
        lock.withLock { held.append(connection) }
        connection.start(queue: queue)
        readHead(connection, buffer: Data())
    }

    private func readHead(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [self] data, _, isComplete, error in
            var buffer = buffer
            if let data { buffer.append(data) }
            guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if error == nil, !isComplete { readHead(connection, buffer: buffer) } else { connection.cancel() }
                return
            }
            respond(to: String(decoding: buffer[..<end.lowerBound], as: UTF8.self), on: connection)
        }
    }

    private func respond(to head: String, on connection: NWConnection) {
        let lines = head.components(separatedBy: "\r\n")
        let path = lines[0].split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                headers[String(line[..<colon]).lowercased()] = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        let request = Request(path: path, headers: headers)
        lock.withLock { seen.append(request) }

        switch handler(request) {
        case .stall:
            return
        case .redirect(let location):
            send(connection, "HTTP/1.1 302 Found\r\nLocation: \(location)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", Data())
        case let .response(status, extra, body, announced, omitLength):
            var head = "HTTP/1.1 \(status) Status\r\n"
            for (name, value) in extra { head += "\(name): \(value)\r\n" }
            if !omitLength { head += "Content-Length: \(announced ?? body.count)\r\n" }
            head += "Connection: close\r\n\r\n"
            send(connection, head, body)
        }
    }

    private func send(_ connection: NWConnection, _ head: String, _ body: Data) {
        connection.send(content: Data(head.utf8) + body, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
