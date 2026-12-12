import Foundation
import Testing
@testable import ToddTVCore

@Suite struct ProgramGuideGzipTests {
    private func decompress(
        _ data: Data, maxOutputBytes: Int64 = .max, isCancelled: @escaping () -> Bool = { false }
    ) throws -> Data {
        let directory = try GuideTempDirectory()
        defer { directory.remove() }
        let input = try directory.file("in.gz", data)
        let output = directory.url.appendingPathComponent("out")
        try GzipFile.decompress(from: input, to: output, maxOutputBytes: maxOutputBytes, isCancelled: isCancelled)
        return try Data(contentsOf: output)
    }

    private func randomData(_ count: Int, seed: UInt64) -> Data {
        var generator = SplitMix64(seed: seed)
        return Data((0..<count).map { _ in UInt8(truncatingIfNeeded: generator.next()) })
    }

    // MARK: Reading

    @Test func readsASingleMember() throws {
        let text = Data("<tv>hello</tv>".utf8)
        #expect(try decompress(gzipped(text)) == text)
    }

    @Test func readsFilesMadeByTheGzipTool() throws {
        let expected = try guideFixture("guide-sample.xml")
        #expect(try decompress(try guideFixture("guide-sample.xml.gz")) == expected)
        // `gzip` without `-n` also stores the file name and a timestamp in the header.
        #expect(try decompress(try guideFixture("guide-sample-named.xml.gz")) == expected)
    }

    @Test func readsDataLargerThanOneChunkInAndOut() throws {
        let compressible = Data(String(repeating: "<programme>line of guide text</programme>\n", count: 40_000).utf8)
        #expect(compressible.count > 1_000_000)
        #expect(try decompress(gzipped(compressible)) == compressible)

        let incompressible = randomData(300_000, seed: 7)
        let compressed = gzipped(incompressible, level: 1)
        #expect(compressed.count > 200_000)  // several 64 KiB input chunks
        #expect(try decompress(compressed) == incompressible)
    }

    @Test func readsConcatenatedMembersAsOneStream() throws {
        let parts = ["<tv>", "<a/>", "</tv>"].map { Data($0.utf8) }
        let combined = parts.map { gzipped($0) }.reduce(Data(), +)
        #expect(try decompress(combined) == Data("<tv><a/></tv>".utf8))
    }

    @Test func memberBoundariesMayFallAnywhereInAnInputChunk() throws {
        let parts = (0..<8_000).map { Data("member \($0) of the guide\n".utf8) }
        let combined = parts.map { gzipped($0) }.reduce(Data(), +)
        #expect(combined.count > 3 * 64 * 1024)
        #expect(try decompress(combined) == parts.reduce(Data(), +))
    }

    // MARK: Damaged input

    @Test func bytesAfterTheLastMemberAreIgnored() throws {
        let text = Data("hello".utf8)
        let member = gzipped(text)
        #expect(try decompress(member + Data([1, 2, 3, 4, 5])) == text)
        #expect(try decompress(member + Data(repeating: 0, count: 100)) == text)
        #expect(try decompress(member + Data([0x1f])) == text)
        #expect(try decompress(member + Data(String(repeating: "x", count: 200_000).utf8)) == text)
    }

    @Test func aTruncatedStreamYieldsWhatWasDecoded() throws {
        let original = randomData(100_000, seed: 3)
        let compressed = gzipped(original, level: 1)
        let result = try decompress(compressed.prefix(compressed.count / 2))
        #expect(!result.isEmpty && result.count < original.count)
        #expect(original.starts(with: result))
        // Losing only the 8-byte trailer loses nothing.
        #expect(try decompress(compressed.dropLast(3)) == original)
    }

    @Test func aBadHeaderOrTrailerThrows() throws {
        let member = gzipped(Data("hello world".utf8))
        var badCRC = member
        badCRC[badCRC.count - 6] ^= 0xFF
        var badLength = member
        badLength[badLength.count - 1] ^= 0x01
        var badMethod = member
        badMethod[2] = 7
        for damaged in [badCRC, badLength, badMethod] {
            #expect(throws: GuideLoadError.invalidData) { try decompress(damaged) }
        }
    }

    @Test func aSecondMemberWithABadHeaderThrows() throws {
        let member = gzipped(Data("hello".utf8))
        let badSecond = Data([0x1f, 0x8b, 0x09, 0, 0, 0, 0, 0, 0, 0])
        #expect(throws: GuideLoadError.invalidData) { try decompress(member + badSecond) }
    }

    @Test func nonGzipInputThrows() throws {
        #expect(throws: GuideLoadError.invalidData) { try decompress(Data("<tv/>".utf8)) }
        #expect(throws: GuideLoadError.invalidData) { try decompress(Data()) }
    }

    // MARK: Limits and cancellation

    @Test func outputAtOrOverTheLimitFails() throws {
        let compressed = gzipped(Data(repeating: 0x41, count: 1000))
        #expect(try decompress(compressed, maxOutputBytes: 1001).count == 1000)
        // Reaching the limit fails, like the C# `LimitedReadStream`.
        #expect(throws: GuideLoadError.tooLarge) { try decompress(compressed, maxOutputBytes: 1000) }
        #expect(throws: GuideLoadError.tooLarge) { try decompress(compressed, maxOutputBytes: 10) }
    }

    @Test func aBombIsStoppedLongBeforeItFinishes() throws {
        // 64 MiB of zeros compresses to about 64 KiB. The limit stops the output at a few chunks.
        let bomb = gzipped(Data(count: 64 * 1024 * 1024), level: 9)
        #expect(bomb.count < 200_000)
        let directory = try GuideTempDirectory()
        defer { directory.remove() }
        let input = try directory.file("bomb.gz", bomb)
        let output = directory.url.appendingPathComponent("out")
        #expect(throws: GuideLoadError.tooLarge) {
            try GzipFile.decompress(from: input, to: output, maxOutputBytes: 1_000_000, isCancelled: { false })
        }
        let size = try FileManager.default.attributesOfItem(atPath: output.path)[.size] as? Int ?? 0
        #expect(size < 1_200_000)
    }

    @Test func cancellationStopsTheLoop() throws {
        #expect(throws: CancellationError.self) {
            try decompress(gzipped(Data("hello".utf8)), isCancelled: { true })
        }
    }
}

/// A small deterministic generator, so "random" test data is the same on every run.
private struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
