import Foundation

/// The paths the proxy serves: `/<token>/p/<id>.m3u8` for playlists and `/<token>/s/<id>.ts` for segments.
/// The token says which attempt is asking; the id is an opaque name the attempt issued for one upstream
/// resource (`AudioSyncResourceTable`), so the path never holds any part of the upstream URL. The extensions
/// only help AVPlayer recognise what it is loading.
enum AudioSyncRoute {
    enum Kind: String, Sendable {
        case playlist = "p"
        case segment = "s"

        var pathExtension: String {
            switch self {
            case .playlist: "m3u8"
            case .segment: "ts"
            }
        }
    }

    struct Parsed: Equatable {
        let token: String
        let kind: Kind
        let resourceID: String
    }

    /// The longest resource id a path may carry. Issued ids are 15 characters.
    static let maximumResourceIDLength = 64

    /// What a playlist reference that isn't http(s) is replaced with: a path no attempt ever serves (a 404).
    static let blockedPath = "/blocked"

    static func path(token: String, kind: Kind, resourceID: String) -> String {
        "/\(token)/\(kind.rawValue)/\(resourceID).\(kind.pathExtension)"
    }

    /// `nil` for anything that is not exactly one of the shapes above. Token and id are base64url text.
    static func parse(path: String) -> Parsed? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0].isEmpty, isBase64URL(parts[1]),
              let kind = Kind(rawValue: String(parts[2])) else {
            return nil
        }
        let suffix = "." + kind.pathExtension
        let last = parts[3]
        guard last.hasSuffix(suffix) else { return nil }
        let id = last.dropLast(suffix.count)
        guard id.count <= maximumResourceIDLength, isBase64URL(id) else { return nil }
        return Parsed(token: String(parts[1]), kind: kind, resourceID: String(id))
    }

    private static func isBase64URL(_ text: Substring) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy {
            ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D || $0 == 0x5F
        }
    }
}

/// Rewrites an upstream HLS playlist so AVPlayer asks the proxy for what must be patched and goes
/// straight to the upstream server for everything else.
///
/// - Variant playlists (the line after `#EXT-X-STREAM-INF`) and the `URI` of `#EXT-X-MEDIA` and
///   `#EXT-X-I-FRAME-STREAM-INF` go through the proxy as playlists.
/// - In a media playlist, a segment whose path ends in `.ts` goes through the proxy as a segment, unless the
///   playlist uses `#EXT-X-BYTERANGE`.
/// - Every other reference (other segment types, `#EXT-X-KEY`, `#EXT-X-MAP`, `#EXT-X-SESSION-KEY`, ...)
///   becomes an absolute upstream URL, because a relative one would now resolve against 127.0.0.1.
/// - A reference that isn't http(s) once resolved (`file:`, `data:`, `skd:`, any other scheme, an http URL
///   without a host, or text that isn't a URL at all) becomes `blockedURL`, a URL that always fails. A remote
///   playlist never hands the player a local file, and the playlist keeps its shape: segment numbering,
///   tags and the other references are untouched, and the player treats that one reference as missing.
struct AudioSyncPlaylistRewriter {
    /// Builds the proxy URL (scheme, host, port, path) for an upstream resource, issuing its id.
    let proxyURL: (_ upstream: URL, _ kind: AudioSyncRoute.Kind) -> String
    /// Replaces every reference that isn't http(s).
    let blockedURL: String
    /// Most lines the playlist may have (`AudioSyncLimits.maximumPlaylistLines`).
    var maximumLines = AudioSyncLimits.standard.maximumPlaylistLines
    /// Most UTF-8 bytes the rewritten playlist may take (`AudioSyncLimits.maximumRewrittenPlaylistBytes`).
    var maximumBytes = AudioSyncLimits.standard.maximumRewrittenPlaylistBytes

    private static let tooLarge = AudioSyncDownloadError.tooLarge(resource: .playlist)

    /// The rewritten playlist, built a line at a time. Throws `AudioSyncDownloadError.tooLarge(.playlist)`,
    /// without building the rest, as soon as either limit is passed.
    func rewrite(_ text: String, baseURL: URL) throws -> String {
        guard let lines = HLSPlaylistText.lines(text, atMost: maximumLines) else { throw Self.tooLarge }
        let usesByteRange = lines.contains { HLSPlaylistText.tagName(of: $0) == "#EXT-X-BYTERANGE" }
        var expectsVariant = false
        var output = Output(maximumBytes: maximumBytes)

        for line in lines {
            let trimmed = line.trimmed
            if trimmed.isEmpty {
                try output.appendLine(line)
            } else if let tag = HLSPlaylistText.tagName(of: trimmed) {
                if tag == "#EXTINF" {
                    // The rest of the line is a duration and a free-text title, not attributes.
                    try output.appendLine(line)
                    continue
                }
                if tag == "#EXT-X-STREAM-INF" { expectsVariant = true }
                let proxiedAsPlaylist = tag == "#EXT-X-MEDIA" || tag == "#EXT-X-I-FRAME-STREAM-INF"
                try appendAttributes(
                    of: trimmed, baseURL: baseURL, proxyKind: proxiedAsPlaylist ? .playlist : nil, to: &output)
            } else if trimmed.hasPrefix("#") {
                try output.appendLine(line)
            } else if expectsVariant {
                expectsVariant = false
                try output.appendLine(rewriteReference(trimmed, baseURL: baseURL) { _ in .playlist })
            } else {
                try output.appendLine(rewriteReference(trimmed, baseURL: baseURL) { url in
                    !usesByteRange && url.pathEndsInTransportStream ? .segment : nil
                })
            }
        }
        return output.text
    }

    /// The text written so far and its size, which never passes `maximumBytes`.
    private struct Output {
        let maximumBytes: Int
        private(set) var text = ""
        private var byteCount = 0

        init(maximumBytes: Int) {
            self.maximumBytes = maximumBytes
        }

        mutating func append(_ piece: some StringProtocol) throws {
            byteCount += piece.utf8.count
            guard byteCount <= maximumBytes else { throw AudioSyncPlaylistRewriter.tooLarge }
            text += piece
        }

        mutating func appendLine(_ line: String) throws {
            try append(line)
            try append("\n")
        }
    }

    /// Attribute names that hold a URI: `URI`, `SERVER-URI` of `#EXT-X-CONTENT-STEERING`, and the
    /// `X-ASSET-URI` / `X-ASSET-LIST` of an interstitial `#EXT-X-DATERANGE`, which AVPlayer loads itself.
    private static let uriAttributes: Set<String> = ["URI", "SERVER-URI", "X-ASSET-URI", "X-ASSET-LIST"]

    /// Writes the tag line with its URI attributes rewritten, front to back, so a line with many of them
    /// costs one pass and stops at the byte limit.
    private func appendAttributes(
        of line: String, baseURL: URL, proxyKind: AudioSyncRoute.Kind?, to output: inout Output
    ) throws {
        var written = line.startIndex
        for attribute in HLSPlaylistText.attributes(of: line) where Self.uriAttributes.contains(attribute.name) {
            let replacement = rewriteReference(attribute.value, baseURL: baseURL) { _ in
                attribute.name == "URI" ? proxyKind : nil
            }
            guard replacement != attribute.value else { continue }
            try output.append(line[written..<attribute.valueRange.lowerBound])
            try output.append(replacement)
            written = attribute.valueRange.upperBound
        }
        try output.append(line[written...])
        try output.append("\n")
    }

    private func rewriteReference(
        _ reference: String,
        baseURL: URL,
        proxyKind: (URL) -> AudioSyncRoute.Kind?
    ) -> String {
        guard let resolved = HLSPlaylistText.resolve(reference, against: baseURL), resolved.isHTTPOrHTTPS else {
            return blockedURL
        }
        if let kind = proxyKind(resolved) {
            return proxyURL(resolved, kind)
        }
        // Absolute references stay exactly as written; relative ones are made absolute.
        return HLSPlaylistText.isAbsolute(reference) ? reference : resolved.absoluteString
    }
}
