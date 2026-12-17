import Foundation
import zlib

/// Streams a gzip file to a plain file in fixed-size chunks, so a 192 MiB guide never sits in
/// memory. Port of the `GZipStream` use in `LoadXmlSourceAsync`, with .NET's behaviour:
/// concatenated members are read as one stream, bytes after the last member that do not start
/// another member are ignored, a truncated stream yields what was decoded so far, and a bad
/// header, CRC or length is an error.
///
/// This uses zlib directly rather than the Compression framework because Compression's raw
/// deflate decoder swallows the whole input chunk when it reaches the end of a stream. That
/// leaves no way to find the next member or to check the CRC and length trailer.
enum GzipFile {
    private static let chunkSize = 64 * 1024

    /// - Parameter maxOutputBytes: like C#'s `LimitedReadStream(MaxXmlBytes)`, producing this many
    ///   bytes or more fails with `GuideLoadError.tooLarge`.
    static func decompress(
        from input: URL,
        to output: URL,
        maxOutputBytes: Int64,
        isCancelled: () -> Bool
    ) throws {
        let reader = try FileHandle(forReadingFrom: input)
        defer { try? reader.close() }
        guard FileManager.default.createFile(atPath: output.path, contents: nil) else { throw GuideLoadError.io }
        let writer = try FileHandle(forWritingTo: output)
        defer { try? writer.close() }

        var stream = z_stream()
        // 15 + 16: a gzip wrapper (header, CRC32 and length trailer) around a 32 KiB window.
        guard inflateInit2_(&stream, 15 + 16, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw GuideLoadError.invalidData
        }
        defer { inflateEnd(&stream) }

        let inputBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        let outputBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer {
            inputBuffer.deallocate()
            outputBuffer.deallocate()
        }

        var start = 0  // unread bytes are inputBuffer[start..<end]
        var end = 0
        var reachedEnd = false
        var insideMember = false
        var members = 0
        var written: Int64 = 0

        /// Moves the unread bytes to the front and reads more, until at least `minimum` bytes are
        /// available or the file ends.
        func fill(atLeast minimum: Int) throws {
            if start > 0 {
                inputBuffer.update(from: inputBuffer + start, count: end - start)
                end -= start
                start = 0
            }
            while end - start < minimum && end < chunkSize && !reachedEnd {
                guard let data = try reader.read(upToCount: chunkSize - end), !data.isEmpty else {
                    reachedEnd = true
                    break
                }
                data.copyBytes(to: inputBuffer + end, count: data.count)
                end += data.count
            }
        }

        while true {
            if isCancelled() { throw CancellationError() }

            if !insideMember {
                // A member starts with the gzip magic number. After the first, anything else is
                // trailing bytes to ignore, as .NET does.
                try fill(atLeast: 2)
                guard end - start >= 2, inputBuffer[start] == 0x1f, inputBuffer[start + 1] == 0x8b else {
                    if members == 0 { throw GuideLoadError.invalidData }
                    return
                }
                if members > 0, inflateReset(&stream) != Z_OK { throw GuideLoadError.invalidData }
                insideMember = true
            } else if start == end {
                try fill(atLeast: 1)
                // The input ended inside a member. .NET returns what it decoded; the caller's XML
                // parse then fails unless the document happened to be complete.
                if start == end { return }
            }

            stream.next_in = inputBuffer + start
            stream.avail_in = uInt(end - start)
            stream.next_out = outputBuffer
            stream.avail_out = uInt(chunkSize)
            let status = inflate(&stream, Z_NO_FLUSH)
            start = end - Int(stream.avail_in)
            let produced = chunkSize - Int(stream.avail_out)

            if produced > 0 {
                written += Int64(produced)
                if written >= maxOutputBytes { throw GuideLoadError.tooLarge }
                try writer.write(contentsOf: Data(bytes: outputBuffer, count: produced))
            }

            switch status {
            case Z_OK, Z_BUF_ERROR:
                continue
            case Z_STREAM_END:
                insideMember = false
                members += 1
            default:
                throw GuideLoadError.invalidData
            }
        }
    }
}
