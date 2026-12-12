import Foundation

/// A parsed HTTP/1.x request line. Nothing else in the request matters to the proxy.
struct LoopbackRequest: Equatable {
    let method: String
    /// The path of the request target, without query or fragment.
    let path: String
}

/// The smallest HTTP/1.1 the proxy needs: read a request head, write a response.
enum LoopbackHTTP {
    /// A request head bigger than this is refused.
    static let maximumRequestHeadBytes = 16 * 1024
    private static let terminator = Data("\r\n\r\n".utf8)

    /// The bytes up to and including the first CRLFCRLF, or `nil` while it hasn't arrived.
    static func requestHead(in buffer: Data) -> Data? {
        guard let range = buffer.range(of: terminator) else { return nil }
        return buffer.subdata(in: buffer.startIndex..<range.upperBound)
    }

    /// Parses `GET /path?query HTTP/1.1`. `nil` when the request line is not that shape.
    static func parseRequestLine(_ head: Data) -> LoopbackRequest? {
        let text = String(decoding: head, as: UTF8.self)
        guard let line = text.split(separator: "\r\n", maxSplits: 1, omittingEmptySubsequences: false).first else {
            return nil
        }
        let parts = line.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3,
              !parts[0].isEmpty, parts[0].allSatisfy({ $0.isASCII && $0.isUppercase }),
              parts[2] == "HTTP/1.1" || parts[2] == "HTTP/1.0",
              parts[1].hasPrefix("/") else {
            return nil
        }
        let path = parts[1].prefix { $0 != "?" && $0 != "#" }
        return LoopbackRequest(method: String(parts[0]), path: String(path))
    }

    static func reason(for status: Int) -> String {
        switch status {
        case 200: "OK"
        case 302: "Found"
        case 400: "Bad Request"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 431: "Request Header Fields Too Large"
        case 502: "Bad Gateway"
        case 503: "Service Unavailable"
        default: "Status \(status)"
        }
    }

    /// A complete response. `Content-Length` is always that of `body`, also when `includeBody` is false (HEAD).
    static func response(
        status: Int,
        contentType: String,
        body: Data,
        includeBody: Bool = true,
        extraHeaders: [(String, String)] = []
    ) -> Data {
        var head = "HTTP/1.1 \(status) \(reason(for: status))\r\n"
        head += "Content-Type: \(contentType)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\n"
        for (name, value) in extraHeaders { head += "\(name): \(value)\r\n" }
        head += "Connection: close\r\n\r\n"
        var data = Data(head.utf8)
        if includeBody { data.append(body) }
        return data
    }

    static func errorResponse(status: Int, includeBody: Bool = true, extraHeaders: [(String, String)] = []) -> Data {
        response(
            status: status, contentType: "text/plain; charset=utf-8",
            body: Data(reason(for: status).utf8), includeBody: includeBody, extraHeaders: extraHeaders)
    }

    /// `302 Found` sending the client to `location`, or `nil` when `location` could not be put in a header
    /// safely: a CR or LF would end the header and let the rest of the text become headers of its own, and
    /// the other control characters have no place in a URL either. The caller answers 502 instead.
    static func redirectResponse(to location: String, includeBody: Bool = true) -> Data? {
        guard !location.isEmpty,
              location.unicodeScalars.allSatisfy({ $0.value > 0x1F && $0.value != 0x7F }) else { return nil }
        return errorResponse(status: 302, includeBody: includeBody, extraHeaders: [("Location", location)])
    }
}
