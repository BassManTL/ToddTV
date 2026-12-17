import Foundation

/// Port of `ParseXmlTvAsync`: streams one XMLTV file and keeps only the programmes that are for a
/// wanted channel, inside the guide window, with a usable title. Memory holds the matching
/// listings, never the document.
enum XMLTVReader {
    /// Programmes that ended more than this long ago are dropped.
    static let pastWindow: TimeInterval = 12 * 3600
    /// Programmes that start more than this far ahead are dropped.
    static let futureWindow: TimeInterval = 48 * 3600

    /// The most the parser is given per read. `isCancelled` is checked before each one, so a cancelled
    /// read stops within this many bytes, whatever the document holds (long text, CDATA, comments).
    static let readChunkBytes = 64 * 1024

    /// Blocking: call it from `runBlocking`.
    /// - Returns: every wanted channel id with its ordered, de-duplicated listings (possibly none).
    /// - Throws: `GuideLoadError.invalidData` when the XML is not well formed or not valid UTF-8
    ///   (or declares another encoding it cannot decode), and `CancellationError` when `isCancelled`
    ///   turns true: it is checked before parsing, before every read of the file, every 512 elements,
    ///   and before the result is returned.
    static func read(
        file: URL,
        neededChannelIDs: Set<String>,
        now: Date,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws -> [String: [ProgramListing]] {
        if isCancelled() { throw CancellationError() }
        guard let stream = CancellableInputStream(url: file, chunkBytes: readChunkBytes, isCancelled: isCancelled)
        else { throw GuideLoadError.io }
        let parser = XMLParser(stream: stream)
        // Local names without prefixes, like `XmlReader.LocalName`.
        parser.shouldProcessNamespaces = true
        // `DtdProcessing.Ignore` and `XmlResolver = null`: never fetch a DTD or external entity.
        parser.shouldResolveExternalEntities = false

        let handler = Handler(
            needed: neededChannelIDs,
            earliest: now.addingTimeInterval(-pastWindow),
            latest: now.addingTimeInterval(futureWindow),
            isCancelled: isCancelled)
        parser.delegate = handler
        let completed = parser.parse()
        if handler.wasCancelled || stream.wasCancelled || isCancelled() { throw CancellationError() }
        guard completed else { throw GuideLoadError.invalidData }
        return handler.byChannel.mapValues { $0.orderedAndDeduplicated() }
    }

    /// A file stream for `XMLParser` that hands out at most `chunkBytes` per read and fails the read once
    /// `isCancelled` turns true, which ends the parse.
    final class CancellableInputStream: InputStream {
        private let base: InputStream
        private let chunkBytes: Int
        private let isCancelled: @Sendable () -> Bool
        private(set) var wasCancelled = false

        init?(url: URL, chunkBytes: Int, isCancelled: @escaping @Sendable () -> Bool) {
            guard let base = InputStream(url: url) else { return nil }
            self.base = base
            self.chunkBytes = chunkBytes
            self.isCancelled = isCancelled
            super.init(data: Data())
        }

        override func open() { base.open() }
        override func close() { base.close() }
        override var streamStatus: Stream.Status { wasCancelled ? .error : base.streamStatus }
        override var streamError: Error? { wasCancelled ? CancellationError() : base.streamError }
        override var hasBytesAvailable: Bool { !wasCancelled && base.hasBytesAvailable }

        override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength length: Int) -> Int {
            if wasCancelled || isCancelled() {
                wasCancelled = true
                return -1
            }
            return base.read(buffer, maxLength: min(length, chunkBytes))
        }

        override func getBuffer(
            _ buffer: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>, length: UnsafeMutablePointer<Int>
        ) -> Bool { false }

        override func property(forKey key: Stream.PropertyKey) -> Any? { base.property(forKey: key) }
        override func setProperty(_ property: Any?, forKey key: Stream.PropertyKey) -> Bool {
            base.setProperty(property, forKey: key)
        }
        override func schedule(in aRunLoop: RunLoop, forMode mode: RunLoop.Mode) {}
        override func remove(from aRunLoop: RunLoop, forMode mode: RunLoop.Mode) {}
    }

    private final class Handler: NSObject, XMLParserDelegate {
        let needed: Set<String>
        let earliest: Date
        let latest: Date
        let isCancelled: @Sendable () -> Bool
        private(set) var byChannel: [String: [ProgramListing]]
        private(set) var wasCancelled = false

        private var elementCount = 0
        /// The wanted programme being read, or `nil` outside one.
        private var programme: (channel: String, start: Date, stop: Date)?
        /// Element nesting inside the programme; the programme element itself is level 1.
        private var level = 0
        /// The level of the `<title>` being collected, or `nil` when none is.
        private var titleLevel: Int?
        private var titleText = ""
        private var title: String?

        init(needed: Set<String>, earliest: Date, latest: Date, isCancelled: @escaping @Sendable () -> Bool) {
            self.needed = needed
            self.earliest = earliest
            self.latest = latest
            self.isCancelled = isCancelled
            byChannel = Dictionary(uniqueKeysWithValues: needed.map { ($0, [ProgramListing]()) })
        }

        /// `string.Equals(name, OrdinalIgnoreCase)`; the length test keeps the common case cheap.
        private static func isName(_ element: String, _ name: String) -> Bool {
            element.utf8.count == name.utf8.count && element.caseInsensitiveCompare(name) == .orderedSame
        }

        func parser(
            _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
            qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
        ) {
            elementCount += 1
            if elementCount % 512 == 0, isCancelled() {
                wasCancelled = true
                parser.abortParsing()
                return
            }

            if programme != nil {
                level += 1
                if title == nil, titleLevel == nil, Self.isName(elementName, "title") {
                    titleLevel = level
                    titleText = ""
                }
                return
            }

            guard Self.isName(elementName, "programme"),
                  let channel = attributeDict["channel"], needed.contains(channel),
                  let start = GuideTimeParsing.parseXMLTV(attributeDict["start"]),
                  let stop = GuideTimeParsing.parseXMLTV(attributeDict["stop"]),
                  stop > start, stop > earliest, start < latest
            else { return }
            programme = (channel, start, stop)
            level = 1
            titleLevel = nil
            title = nil
        }

        func parser(
            _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            guard let current = programme else { return }
            if titleLevel == level {
                // The first non-empty title wins; an empty one lets a later title be used.
                let text = titleText.trimmed
                if !text.isEmpty { title = text }
                titleLevel = nil
                titleText = ""
            }
            level -= 1
            if level == 0 {
                if let title { byChannel[current.channel, default: []].append(ProgramListing(title: title, start: current.start, stop: current.stop)) }
                programme = nil
                title = nil
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if titleLevel != nil { titleText += string }
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            if titleLevel != nil { titleText += String(decoding: CDATABlock, as: UTF8.self) }
        }
    }
}
