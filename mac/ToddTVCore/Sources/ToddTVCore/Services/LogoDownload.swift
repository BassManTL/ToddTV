import CoreGraphics
import Foundation
import ImageIO

/// Fetches a channel logo and makes its thumbnail, within limits.
///
/// A catalog names its logos, so a logo address can point anywhere: at a huge file, or at a small file that
/// claims to be a huge picture, which would take a lot of memory to decode. The download stops past
/// `maximumBytes`, whether the size was announced or only seen as it arrives, and a picture wider or taller
/// than `maximumPixelSide` is not decoded. Windows has neither limit (WPF's `BitmapImage` reads any size).
public enum LogoDownload {
    /// The most bytes a logo may have: far more than a channel logo needs.
    public static let maximumBytes = 2 * 1024 * 1024
    /// The widest or tallest a logo may be, in pixels.
    public static let maximumPixelSide = 4096

    /// Why a logo was not used. The tile keeps its initials for any of them.
    public enum Failure: Error, Equatable, Sendable {
        /// The server answered with a status outside 2xx.
        case status(Int)
        /// The body is over the byte limit, announced or counted.
        case tooLarge
        /// The data is not a picture ImageIO can read.
        case notAnImage
        /// The picture is wider or taller than `maximumPixelSide`.
        case tooManyPixels
    }

    /// The body at `url`, read as it arrives and given up on past `maximumBytes`.
    ///
    /// Throws `Failure.status` for a non-2xx answer (its body is not read) and `Failure.tooLarge` for a body
    /// over the limit; otherwise whatever the session throws, such as `URLError.cancelled` when the caller's
    /// task is cancelled.
    public static func data(from url: URL, session: URLSession, maximumBytes: Int = maximumBytes) async throws -> Data {
        let (bytes, response) = try await session.bytes(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            bytes.task.cancel()
            throw Failure.status(http.statusCode)
        }
        if response.expectedContentLength > Int64(maximumBytes) {
            bytes.task.cancel()
            throw Failure.tooLarge
        }
        var data = Data()
        data.reserveCapacity(Int(min(max(response.expectedContentLength, 0), Int64(maximumBytes))))
        for try await byte in bytes {
            guard data.count < maximumBytes else {
                bytes.task.cancel()
                throw Failure.tooLarge
            }
            data.append(byte)
        }
        return data
    }

    /// A thumbnail of the picture in `data`, no side longer than `maxPixelSize`. The picture's size is read
    /// from its header first, and one over `maximumPixelSide` either way is refused before anything is decoded.
    public static func thumbnail(
        from data: Data, maxPixelSize: Int, maximumPixelSide: Int = maximumPixelSide
    ) throws(Failure) -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        else { throw .notAnImage }
        guard width <= maximumPixelSide, height <= maximumPixelSide else { throw .tooManyPixels }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw .notAnImage }
        return image
    }
}
