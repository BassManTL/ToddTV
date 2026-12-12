import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import ToddTVCore

@Suite struct LogoDownloadTests {
    /// A PNG of one colour, `width` × `height` pixels.
    private func png(width: Int, height: Int) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.1, green: 0.8, blue: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func serve(_ body: Data, status: Int = 200, headers: [String: String] = [:]) -> (URL, URLSession) {
        let host = StubURLProtocol.uniqueHost()
        StubURLProtocol.register(host: host) { request in
            (StubURLProtocol.response(request, status: status, headers: headers), body)
        }
        return (URL(string: "https://\(host)/logo.png")!, StubURLProtocol.makeSession())
    }

    // MARK: - Download

    @Test func theLimitsAreTwoMebibytesAnd4096Pixels() {
        #expect(LogoDownload.maximumBytes == 2_097_152)
        #expect(LogoDownload.maximumPixelSide == 4096)
    }

    @Test func aSmallLogoDownloadsWhole() async throws {
        let body = try png(width: 40, height: 20)
        let (url, session) = serve(body, headers: ["Content-Length": String(body.count)])
        #expect(try await LogoDownload.data(from: url, session: session) == body)
    }

    @Test func anAnnouncedSizeOverTheLimitIsRefusedUnread() async throws {
        let (url, session) = serve(Data(repeating: 0, count: 10), headers: ["Content-Length": String(LogoDownload.maximumBytes + 1)])
        await #expect(throws: LogoDownload.Failure.tooLarge) { try await LogoDownload.data(from: url, session: session) }
    }

    @Test func aBodyWithoutALengthIsCountedAsItArrives() async throws {
        let limit = 64 * 1024
        let server = try await LocalUpstreamServer { request in
            .response(body: Data(repeating: 0x41, count: request.path == "/big.png" ? limit + 1 : limit), omitLength: true)
        }
        defer { server.stop() }
        let session = LoopbackTestClient.session()
        await #expect(throws: LogoDownload.Failure.tooLarge) {
            try await LogoDownload.data(from: server.url("/big.png"), session: session, maximumBytes: limit)
        }
        #expect(try await LogoDownload.data(from: server.url("/fits.png"), session: session, maximumBytes: limit).count == limit)
    }

    @Test func aBodyLongerThanItsAnnouncedLengthIsStillCut() async throws {
        // The announced length fits, but the server sends more than the limit before closing.
        let limit = 64 * 1024
        let server = try await LocalUpstreamServer { _ in
            .response(body: Data(repeating: 0x41, count: limit * 2), omitLength: true)
        }
        defer { server.stop() }
        await #expect(throws: LogoDownload.Failure.tooLarge) {
            try await LogoDownload.data(from: server.url("/logo.png"), session: LoopbackTestClient.session(), maximumBytes: limit)
        }
    }

    @Test(arguments: [404, 500, 302])
    func aStatusOutside2xxIsAFailure(status: Int) async throws {
        let (url, session) = serve(try png(width: 4, height: 4), status: status)
        await #expect(throws: LogoDownload.Failure.status(status)) { try await LogoDownload.data(from: url, session: session) }
    }

    // MARK: - Thumbnail

    @Test func aLogoIsShrunkToTheThumbnailSize() throws {
        let image = try LogoDownload.thumbnail(from: try png(width: 400, height: 200), maxPixelSize: 96)
        #expect(image.width == 96)
        #expect(image.height == 48)
    }

    @Test func aPictureAtTheLimitIsUsed() throws {
        let image = try LogoDownload.thumbnail(from: try png(width: 4096, height: 8), maxPixelSize: 96)
        #expect(image.width == 96)
    }

    @Test(arguments: [(4097, 8), (8, 4097), (5000, 5000)])
    func aPictureOverTheLimitIsNotDecoded(size: (Int, Int)) throws {
        let data = try png(width: size.0, height: size.1)
        #expect(throws: LogoDownload.Failure.tooManyPixels) { try LogoDownload.thumbnail(from: data, maxPixelSize: 96) }
    }

    @Test func dataThatIsNoPictureIsRefused() {
        #expect(throws: LogoDownload.Failure.notAnImage) {
            try LogoDownload.thumbnail(from: Data("<html>not found</html>".utf8), maxPixelSize: 96)
        }
        #expect(throws: LogoDownload.Failure.notAnImage) { try LogoDownload.thumbnail(from: Data(), maxPixelSize: 96) }
    }
}
