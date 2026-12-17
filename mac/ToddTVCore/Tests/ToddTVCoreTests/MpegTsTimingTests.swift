import Foundation
import Testing
@testable import ToddTVCore

/// Every check in `MpegTsTiming.cs`, with the exact `Detail` strings the A/V Sync status line shows.
@Suite struct MpegTsTimingTests {
    typealias Builder = TsSegmentBuilder

    // MARK: Helpers

    private func decode(_ data: Data, _ offset: Int) -> Int {
        Builder.decodeTimestamp([UInt8](data), at: offset)
    }

    /// Asserts the parser declined: not applied, bytes returned untouched, the given status and detail.
    private func expectDeclined(
        _ data: Data,
        offset: Int = 100,
        _ status: MpegTsTimingStatus,
        _ detail: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let outcome = MpegTsTiming.applySignedOffset(data, milliseconds: offset)
        #expect(!outcome.applied, sourceLocation: sourceLocation)
        #expect(outcome.data == data, sourceLocation: sourceLocation)
        #expect(
            outcome.result == MpegTsTimingResult(
                status: status, audioTimestampCount: 0, videoTimestampCount: 0, detail: detail),
            sourceLocation: sourceLocation)
    }

    /// A standard segment after `edit` has changed its bytes.
    private func standard(
        videoPts: [Int] = [900_000, 903_600],
        audioPts: [Int] = [900_000, 902_000],
        edit: (inout StandardSegment) -> Void = { _ in }
    ) -> StandardSegment {
        var segment = StandardSegment(videoPts: videoPts, audioPts: audioPts)
        edit(&segment)
        return segment
    }

    // MARK: Applying an offset

    @Test func crcHelperMatchesAKnownPat() {
        // The textbook PAT: program 1 on PID 0x1000. Anchors the test builder to the real CRC-32/MPEG-2.
        let section: [UInt8] = [0x00, 0xB0, 0x0D, 0x00, 0x01, 0xC1, 0x00, 0x00, 0x00, 0x01, 0xF0, 0x00]
        #expect(Builder.crc32Mpeg2(section) == 0x2AB1_04B2)
        #expect(Builder.crc32Mpeg2(section + [0x2A, 0xB1, 0x04, 0xB2]) == 0)
    }

    @Test func positiveOffsetDelaysAudioOnly() {
        let source = standard()
        let outcome = MpegTsTiming.applySignedOffset(source.data, milliseconds: 100)

        #expect(outcome.applied)
        #expect(outcome.data.count == source.data.count)
        #expect(outcome.result == MpegTsTimingResult(
            status: .applied, audioTimestampCount: 2, videoTimestampCount: 2, detail: "Delayed audio timestamps."))
        // 100 ms is 9000 ticks of the 90 kHz clock.
        #expect(decode(outcome.data, source.audio[0].ptsOffset) == 909_000)
        #expect(decode(outcome.data, source.audio[1].ptsOffset) == 911_000)
        #expect(decode(outcome.data, source.video[0].ptsOffset) == 900_000)
        #expect(decode(outcome.data, source.video[0].dtsOffset) == 896_400)
        // Nothing but the audio PTS bytes changed.
        let allowed = Set(source.audio.flatMap { ($0.ptsOffset..<($0.ptsOffset + 5)) })
        let changed = Builder.changedOffsets([UInt8](source.data), [UInt8](outcome.data))
        #expect(!changed.isEmpty)
        #expect(Set(changed).isSubset(of: allowed))
    }

    @Test func negativeOffsetDelaysVideoPtsAndDts() {
        let source = standard()
        let outcome = MpegTsTiming.applySignedOffset(source.data, milliseconds: -250)

        #expect(outcome.applied)
        #expect(outcome.result == MpegTsTimingResult(
            status: .applied, audioTimestampCount: 2, videoTimestampCount: 2, detail: "Delayed video timestamps."))
        // 250 ms is 22500 ticks; both PTS and DTS of each video PES move.
        #expect(decode(outcome.data, source.video[0].ptsOffset) == 922_500)
        #expect(decode(outcome.data, source.video[0].dtsOffset) == 918_900)
        #expect(decode(outcome.data, source.video[1].ptsOffset) == 926_100)
        #expect(decode(outcome.data, source.video[1].dtsOffset) == 922_500)
        #expect(decode(outcome.data, source.audio[0].ptsOffset) == 900_000)
        #expect(decode(outcome.data, source.audio[1].ptsOffset) == 902_000)
        let allowed = Set(source.video.flatMap { Array($0.ptsOffset..<($0.ptsOffset + 5)) + Array($0.dtsOffset..<($0.dtsOffset + 5)) })
        let changed = Builder.changedOffsets([UInt8](source.data), [UInt8](outcome.data))
        #expect(Set(changed).isSubset(of: allowed))
    }

    @Test func positiveOffsetShiftsAudioDtsToo() {
        // Audio PES with PTS and DTS: both are rewritten, and the count still counts PES packets.
        var builder = Builder()
        builder.pat()
        builder.pmt()
        let video = builder.pes(pid: Builder.videoPid, streamId: 0xE0, pts: 1000, dts: 900)
        let audio = builder.pes(pid: Builder.audioPid, streamId: 0xC0, pts: 2000, dts: 1990)
        let outcome = MpegTsTiming.applySignedOffset(builder.data, milliseconds: 50)

        #expect(outcome.applied)
        #expect(outcome.result.audioTimestampCount == 1)
        #expect(outcome.result.videoTimestampCount == 1)
        #expect(decode(outcome.data, audio.ptsOffset) == 2000 + 4500)
        #expect(decode(outcome.data, audio.dtsOffset) == 1990 + 4500)
        #expect(decode(outcome.data, video.ptsOffset) == 1000)
    }

    @Test func ptsOnlyVideoIsShifted() {
        let source = StandardSegment(videoPts: [5000], audioPts: [5000], videoHasDts: false)
        let outcome = MpegTsTiming.applySignedOffset(source.data, milliseconds: -100)

        #expect(outcome.applied)
        #expect(decode(outcome.data, source.video[0].ptsOffset) == 14_000)
        #expect(outcome.result.videoTimestampCount == 1)
        let changed = Set(Builder.changedOffsets([UInt8](source.data), [UInt8](outcome.data)))
        #expect(changed.isSubset(of: Set(source.video[0].ptsOffset..<(source.video[0].ptsOffset + 5))))
    }

    @Test func timestampsWrapAtTwoToThe33() {
        let modulus = 1 << 33
        let source = StandardSegment(videoPts: [modulus - 100], audioPts: [modulus - 100, modulus - 4500, (1 << 32) + 10])
        let outcome = MpegTsTiming.applySignedOffset(source.data, milliseconds: 50)

        #expect(outcome.applied)
        // 50 ms = 4500 ticks. (2^33 - 100) + 4500 wraps to 4400; 2^33 - 4500 + 4500 wraps to exactly 0.
        #expect(decode(outcome.data, source.audio[0].ptsOffset) == 4400)
        #expect(decode(outcome.data, source.audio[1].ptsOffset) == 0)
        // Values between 2^32 and 2^33 are ordinary 33-bit timestamps and must not wrap early.
        #expect(decode(outcome.data, source.audio[2].ptsOffset) == (1 << 32) + 10 + 4500)
    }

    @Test func videoTimestampsWrapToo() {
        let modulus = 1 << 33
        let source = StandardSegment(videoPts: [modulus - 1], audioPts: [10])
        let outcome = MpegTsTiming.applySignedOffset(source.data, milliseconds: -1)

        #expect(outcome.applied)
        // The DTS (3600 earlier) is shifted by 90 ticks as well and does not wrap.
        #expect(decode(outcome.data, source.video[0].ptsOffset) == 89)
        #expect(decode(outcome.data, source.video[0].dtsOffset) == modulus - 1 - 3600 + 90)
    }

    @Test func markerBitsAndPrefixesSurviveTheRewrite() {
        let source = StandardSegment()
        let outcome = MpegTsTiming.applySignedOffset(source.data, milliseconds: -2000)
        let patched = [UInt8](outcome.data)

        for pes in source.video {
            #expect(patched[pes.ptsOffset] & 0xF1 == 0x31)   // '0011' prefix (PTS with DTS) + marker
            #expect(patched[pes.ptsOffset + 2] & 1 == 1)
            #expect(patched[pes.ptsOffset + 4] & 1 == 1)
            #expect(patched[pes.dtsOffset] & 0xF1 == 0x11)   // '0001' prefix (DTS) + marker
            #expect(patched[pes.dtsOffset + 2] & 1 == 1)
            #expect(patched[pes.dtsOffset + 4] & 1 == 1)
        }
    }

    @Test func offsetLimitsAreInclusive() {
        let source = standard()
        #expect(MpegTsTiming.applySignedOffset(source.data, milliseconds: 2000).applied)
        #expect(MpegTsTiming.applySignedOffset(source.data, milliseconds: -2000).applied)
        #expect(MpegTsTiming.maximumOffsetMilliseconds == 2000)
    }

    @Test func offsetsOutsideTheRangeAreUnsupported() {
        let source = standard()
        expectDeclined(source.data, offset: 2001, .unsupported, "Requested offset is outside the pilot range.")
        expectDeclined(source.data, offset: -2001, .unsupported, "Requested offset is outside the pilot range.")
        expectDeclined(source.data, offset: Int.max, .unsupported, "Requested offset is outside the pilot range.")
        expectDeclined(source.data, offset: Int.min, .unsupported, "Requested offset is outside the pilot range.")
    }

    @Test func zeroOffsetChangesNothing() {
        let source = standard()
        let outcome = MpegTsTiming.applySignedOffset(source.data, milliseconds: 0)
        #expect(!outcome.applied)
        #expect(outcome.data == source.data)
        #expect(outcome.result == MpegTsTimingResult(
            status: .noChange, audioTimestampCount: 0, videoTimestampCount: 0, detail: "No timing change requested."))
    }

    @Test func countsEveryPesPacketWithATimestamp() {
        let source = StandardSegment(videoPts: [1000, 2000, 3000], audioPts: [1000, 1500])
        let outcome = MpegTsTiming.applySignedOffset(source.data, milliseconds: 100)
        #expect(outcome.result.videoTimestampCount == 3)
        #expect(outcome.result.audioTimestampCount == 2)
    }

    @Test func aDataSliceWithANonZeroStartIndexWorks() {
        let source = standard()
        var padded = Data([0xAA, 0xBB, 0xCC])
        padded.append(source.data)
        let slice = padded.dropFirst(3)
        #expect(slice.startIndex == 3)

        let outcome = MpegTsTiming.applySignedOffset(slice, milliseconds: 100)
        #expect(outcome.applied)
        #expect(outcome.data == MpegTsTiming.applySignedOffset(source.data, milliseconds: 100).data)
    }

    // MARK: Packet-level checks

    @Test func emptyAndMisalignedSegmentsAreMalformed() {
        let source = standard()
        let detail = "Not an aligned MPEG-TS segment."
        expectDeclined(Data(), .malformed, detail)
        expectDeclined(Data(source.data.dropLast()), .malformed, detail)
        expectDeclined(source.data + Data([0x47]), .malformed, detail)
        expectDeclined(Data([0x47]), .malformed, detail)
        // The alignment check comes before the offset check.
        expectDeclined(Data(source.data.dropLast()), offset: 5000, .malformed, detail)
        expectDeclined(Data(), offset: 0, .malformed, detail)
    }

    @Test func missingSyncByteIsMalformed() {
        var source = standard()
        source.segment.bytes[188 * 3] = 0x46
        expectDeclined(source.data, .malformed, "MPEG-TS sync byte was missing.")
    }

    @Test func transportErrorIndicatorIsMalformed() {
        var source = standard()
        source.segment.bytes[188 * 2 + 1] |= 0x80
        expectDeclined(source.data, .malformed, "Transport error indicator was set.")
    }

    @Test(arguments: [UInt8(0x40), 0x80, 0xC0])
    func scrambledPacketsAreUnsupported(scrambling: UInt8) {
        var source = standard()
        source.segment.bytes[188 * 2 + 3] |= scrambling
        expectDeclined(source.data, .unsupported, "Scrambled MPEG-TS packets are unsupported.")
    }

    @Test func reservedAdaptationControlIsMalformed() {
        var source = standard()
        source.segment.bytes[188 * 2 + 3] &= 0x0F
        expectDeclined(source.data, .malformed, "Reserved adaptation-field control value.")
    }

    @Test func oversizedAdaptationFieldIsMalformed() {
        // Packet 2 is the first video PES, which has an adaptation field (stuffing). 183 is the largest legal length.
        var tooLong = standard()
        tooLong.segment.bytes[188 * 2 + 4] = 184
        expectDeclined(tooLong.data, .malformed, "Invalid adaptation field length.")

        // The same on an adaptation-field-only packet.
        var builder = Builder()
        builder.pat()
        builder.pmt()
        var packet = [UInt8](repeating: 0x00, count: 188)
        packet[0] = 0x47; packet[1] = 0x01; packet[2] = 0x02
        packet[3] = 0x20
        packet[4] = 184
        builder.bytes += packet
        expectDeclined(builder.data, .malformed, "Invalid adaptation field length.")
    }

    @Test func discontinuityIndicatorIsUnsupported() {
        var builder = Builder()
        builder.pat()
        builder.pmt()
        builder.pes(pid: Builder.videoPid, streamId: 0xE0, pts: 1000, dts: 900, adaptation: [0x80])
        builder.pes(pid: Builder.audioPid, streamId: 0xC0, pts: 1000)
        expectDeclined(builder.data, .unsupported, "Discontinuous MPEG-TS segments are unsupported.")
    }

    @Test func adaptationFlagsWithoutDiscontinuityAreFine() {
        // A PCR flag (0x10) and 6 PCR bytes before the PES payload: the payload offset must account for them.
        var builder = Builder()
        builder.pat()
        builder.pmt()
        let pcr: [UInt8] = [0x10, 0x00, 0x00, 0x00, 0x00, 0x7E, 0x00]
        let video = builder.pes(pid: Builder.videoPid, streamId: 0xE0, pts: 1000, dts: 900, adaptation: pcr)
        let audio = builder.pes(pid: Builder.audioPid, streamId: 0xC0, pts: 1000)
        let outcome = MpegTsTiming.applySignedOffset(builder.data, milliseconds: -100)

        #expect(outcome.applied)
        #expect(video.payloadOffset > video.packetOffset + 4 + pcr.count)
        #expect(decode(outcome.data, video.ptsOffset) == 1000 + 9000)
        #expect(decode(outcome.data, audio.ptsOffset) == 1000)
    }

    @Test func aZeroLengthAdaptationFieldIsAccepted() {
        // 9 + 10 header bytes + 164 of data fill 183 payload bytes, leaving one byte for the adaptation length (0).
        var builder = Builder()
        builder.pat()
        builder.pmt()
        let video = builder.pes(pid: Builder.videoPid, streamId: 0xE0, pts: 1000, dts: 900, esBytes: 164)
        let audio = builder.pes(pid: Builder.audioPid, streamId: 0xC0, pts: 1000)
        #expect(builder.bytes[video.packetOffset + 4] == 0)          // adaptation_field_length 0
        #expect((builder.bytes[video.packetOffset + 3] >> 4) & 0x3 == 3)
        let outcome = MpegTsTiming.applySignedOffset(builder.data, milliseconds: -20)
        #expect(outcome.applied)
        #expect(decode(outcome.data, video.ptsOffset) == 1000 + 1800)
        #expect(decode(outcome.data, audio.ptsOffset) == 1000)
    }

    @Test func payloadFlagWithoutPayloadBytesIsMalformed() {
        var builder = Builder()
        builder.pat()
        builder.pmt()
        var packet = [UInt8](repeating: 0xFF, count: 188)
        packet[0] = 0x47; packet[1] = 0x01; packet[2] = 0x00
        packet[3] = 0x30   // adaptation field and payload
        packet[4] = 183    // the adaptation field takes the whole packet
        packet[5] = 0x00
        builder.bytes += packet
        expectDeclined(builder.data, .malformed, "Payload flag was set without payload bytes.")
    }

    @Test func continuityCounterGapIsUnsupported() {
        var builder = Builder()
        builder.pat()
        builder.pmt()
        builder.pes(pid: Builder.videoPid, streamId: 0xE0, pts: 1000, dts: 900)
        builder.pes(pid: Builder.audioPid, streamId: 0xC0, pts: 1000)
        // Video counter is 0 so far; 2 skips 1.
        builder.appendPacket(pid: Builder.videoPid, payload: [1, 2, 3], counter: 2)
        expectDeclined(builder.data, .unsupported, "A continuity-counter gap was found.")
    }

    @Test func repeatedContinuityCounterIsAGap() {
        // The C# only accepts previous + 1 (mod 16); a duplicated packet is rejected like a gap.
        var builder = Builder()
        builder.pat()
        builder.pmt()
        builder.pes(pid: Builder.videoPid, streamId: 0xE0, pts: 1000, dts: 900)
        builder.pes(pid: Builder.audioPid, streamId: 0xC0, pts: 1000)
        builder.appendPacket(pid: Builder.videoPid, payload: [1, 2, 3], counter: 0)
        expectDeclined(builder.data, .unsupported, "A continuity-counter gap was found.")
    }

    @Test func continuityCounterWrapsFromFifteenToZero() {
        var builder = Builder()
        builder.pat()
        builder.pmt()
        for index in 0..<20 {
            builder.pes(pid: Builder.videoPid, streamId: 0xE0, pts: 1000 + index, dts: 900 + index)
        }
        builder.pes(pid: Builder.audioPid, streamId: 0xC0, pts: 1000)
        #expect(MpegTsTiming.applySignedOffset(builder.data, milliseconds: 100).applied)
    }

    @Test func continuityIsNotCheckedOnNullPacketsOrAdaptationOnlyPackets() {
        var source = standard()
        // Null packets (PID 0x1FFF) with arbitrary counters, and an adaptation-only packet on the video PID
        // whose counter does not advance.
        source.segment.appendPacket(pid: 0x1FFF, payload: [0xFF], counter: 7)
        source.segment.appendPacket(pid: 0x1FFF, payload: [0xFF], counter: 3)
        source.segment.appendPacket(pid: Builder.videoPid, payload: [], adaptation: [0x00], counter: 9)
        #expect(MpegTsTiming.applySignedOffset(source.data, milliseconds: 100).applied)
    }

    @Test func packetsThatAreNotPesStartsAreSkipped() {
        var source = standard()
        // A continuation packet (no payload-unit-start) and a PUSI packet that isn't a PES start code.
        source.segment.appendPacket(pid: Builder.videoPid, payloadUnitStart: false, payload: [0, 0, 1, 0xE0, 0, 0, 0x80, 0xC0, 10])
        source.segment.appendPacket(pid: Builder.videoPid, payloadUnitStart: true, payload: [0, 0, 2, 0xE0, 0, 0, 0x80, 0xC0, 10])
        source.segment.appendPacket(pid: Builder.videoPid, payloadUnitStart: true, payload: [1, 0, 1, 0xE0, 0, 0, 0x80, 0xC0, 10])
        let outcome = MpegTsTiming.applySignedOffset(source.data, milliseconds: 100)
        #expect(outcome.applied)
        #expect(outcome.result.videoTimestampCount == 2)
    }

    @Test func tooShortPayloadStartIsSkipped() {
        var source = standard()
        // Only 5 payload bytes: fewer than the 6 needed to see a PES header, so the packet is skipped.
        source.segment.appendPacket(pid: Builder.videoPid, payloadUnitStart: true, payload: [0, 0, 1, 0xE0, 0])
        #expect(MpegTsTiming.applySignedOffset(source.data, milliseconds: 100).applied)
    }

    // MARK: PAT and PMT

    @Test func missingPatAndPmtIsUnsupported() {
        var builder = Builder()
        builder.pes(pid: Builder.videoPid, streamId: 0xE0, pts: 1000, dts: 900)
        builder.pes(pid: Builder.audioPid, streamId: 0xC0, pts: 1000)
        expectDeclined(builder.data, .unsupported, "No single-packet PAT/PMT for H.264 and AAC was found.")
    }

    @Test func patWithoutPmtIsUnsupported() {
        var builder = Builder()
        builder.pat()
        builder.pes(pid: Builder.videoPid, streamId: 0xE0, pts: 1000, dts: 900)
        builder.pes(pid: Builder.audioPid, streamId: 0xC0, pts: 1000)
        expectDeclined(builder.data, .unsupported, "No single-packet PAT/PMT for H.264 and AAC was found.")
    }

    @Test func pmtOnAnUnannouncedPidIsIgnored() {
        var builder = Builder()
        builder.pat(programs: [(1, 0x1000)])
        builder.pmt(pid: 0x1001)
        builder.pes(pid: Builder.videoPid, streamId: 0xE0, pts: 1000, dts: 900)
        builder.pes(pid: Builder.audioPid, streamId: 0xC0, pts: 1000)
        expectDeclined(builder.data, .unsupported, "No single-packet PAT/PMT for H.264 and AAC was found.")
    }

    @Test func pmtBeforePatIsNotUsed() {
        // The PMT PID is only known once the PAT has been read, so order matters.
        var builder = Builder()
        builder.pmt()
        builder.pat()
        builder.pes(pid: Builder.videoPid, streamId: 0xE0, pts: 1000, dts: 900)
        builder.pes(pid: Builder.audioPid, streamId: 0xC0, pts: 1000)
        expectDeclined(builder.data, .unsupported, "No single-packet PAT/PMT for H.264 and AAC was found.")
    }

    @Test func programNumberZeroIsNotAPmt() {
        var builder = Builder()
        builder.pat(programs: [(0, 0x1000)])
        builder.pmt()
        builder.pes(pid: Builder.videoPid, streamId: 0xE0, pts: 1000, dts: 900)
        builder.pes(pid: Builder.audioPid, streamId: 0xC0, pts: 1000)
        expectDeclined(builder.data, .unsupported, "No single-packet PAT/PMT for H.264 and AAC was found.")
    }

    @Test func tablesWithABadCrcAreIgnored() {
        var badPat = Builder()
        badPat.pat(validCRC: false)
        badPat.pmt()
        badPat.pes(pid: Builder.videoPid, streamId: 0xE0, pts: 1000, dts: 900)
        badPat.pes(pid: Builder.audioPid, streamId: 0xC0, pts: 1000)
        expectDeclined(badPat.data, .unsupported, "No single-packet PAT/PMT for H.264 and AAC was found.")

        var badPmt = Builder()
        badPmt.pat()
        badPmt.pmt(validCRC: false)
        badPmt.pes(pid: Builder.videoPid, streamId: 0xE0, pts: 1000, dts: 900)
        badPmt.pes(pid: Builder.audioPid, streamId: 0xC0, pts: 1000)
        expectDeclined(badPmt.data, .unsupported, "No single-packet PAT/PMT for H.264 and AAC was found.")
    }

    @Test func tablesWithTheWrongTableIdOrFlagsAreIgnored() {
        // A PMT section sent as table id 0x03, and a PAT whose section_syntax_indicator is cleared.
        var wrongId = Builder()
        wrongId.pat()
        wrongId.psi(pid: Builder.pmtPid, tableId: 0x03, body: [0x00, 0x01, 0xC1, 0x00, 0x00, 0xE1, 0x00, 0xF0, 0x00])
        wrongId.pes(pid: Builder.videoPid, streamId: 0xE0, pts: 1000, dts: 900)
        wrongId.pes(pid: Builder.audioPid, streamId: 0xC0, pts: 1000)
        expectDeclined(wrongId.data, .unsupported, "No single-packet PAT/PMT for H.264 and AAC was found.")

        var noSyntaxBit = Builder()
        noSyntaxBit.pat()
        noSyntaxBit.pmt()
        // Clear the syntax-indicator bit of the PAT's section (byte after the pointer field and table id).
        noSyntaxBit.bytes[4 + 1 + 1] &= 0x7F
        noSyntaxBit.pes(pid: Builder.videoPid, streamId: 0xE0, pts: 1000, dts: 900)
        noSyntaxBit.pes(pid: Builder.audioPid, streamId: 0xC0, pts: 1000)
        expectDeclined(noSyntaxBit.data, .unsupported, "No single-packet PAT/PMT for H.264 and AAC was found.")
    }

    @Test func sectionThatDoesNotFitOnePacketIsIgnored() {
        // A PMT claiming a 1021-byte section can't fit one 188-byte packet: treated as "no PMT", not malformed.
        var builder = Builder()
        builder.pat()
        let packetIndex = builder.pmt()
        let base = packetIndex * 188
        builder.bytes[base + 4 + 1 + 1] = 0xB0 | 0x03
        builder.bytes[base + 4 + 1 + 2] = 0xFD
        builder.pes(pid: Builder.videoPid, streamId: 0xE0, pts: 1000, dts: 900)
        builder.pes(pid: Builder.audioPid, streamId: 0xC0, pts: 1000)
        expectDeclined(builder.data, .unsupported, "No single-packet PAT/PMT for H.264 and AAC was found.")
    }

    @Test func aPointerFieldPastThePacketAndAShortSectionLengthAreIgnored() {
        // Pointer field 200: the section would start beyond the packet, so there is no PAT to read.
        var pointer = Builder()
        pointer.pat()
        pointer.pmt()
        pointer.bytes[4] = 200
        pointer.pes(pid: Builder.videoPid, streamId: 0xE0, pts: 1000, dts: 900)
        pointer.pes(pid: Builder.audioPid, streamId: 0xC0, pts: 1000)
        expectDeclined(pointer.data, .unsupported, "No single-packet PAT/PMT for H.264 and AAC was found.")

        // section_length 3 is below the 4 bytes a CRC alone needs.
        var short = Builder()
        short.pat()
        short.pmt()
        short.bytes[188 + 7] = 3
        short.pes(pid: Builder.videoPid, streamId: 0xE0, pts: 1000, dts: 900)
        short.pes(pid: Builder.audioPid, streamId: 0xC0, pts: 1000)
        expectDeclined(short.data, .unsupported, "No single-packet PAT/PMT for H.264 and AAC was found.")
    }

    @Test func pmtMissingAudioOrVideoIsUnsupported() {
        for streams in [
            [(type: UInt8(0x1B), pid: Builder.videoPid, info: [UInt8]())],
            [(type: UInt8(0x0F), pid: Builder.audioPid, info: [UInt8]())],
            [(type: UInt8(0x24), pid: Builder.videoPid, info: [UInt8]()), (type: UInt8(0x0F), pid: Builder.audioPid, info: [UInt8]())],
            [(type: UInt8(0x1B), pid: Builder.videoPid, info: [UInt8]()), (type: UInt8(0x03), pid: Builder.audioPid, info: [UInt8]())],
            [(type: UInt8(0x1B), pid: Builder.videoPid, info: [UInt8]()), (type: UInt8(0x81), pid: Builder.audioPid, info: [UInt8]())],
        ] {
            var builder = Builder()
            builder.pat()
            builder.pmt(streams: streams)
            builder.pes(pid: Builder.videoPid, streamId: 0xE0, pts: 1000, dts: 900)
            builder.pes(pid: Builder.audioPid, streamId: 0xC0, pts: 1000)
            expectDeclined(builder.data, .unsupported, "No single-packet PAT/PMT for H.264 and AAC was found.")
        }
    }

    @Test func latmAacStreamType0x11CountsAsAudio() {
        var builder = Builder()
        builder.pat()
        builder.pmt(streams: [(0x1B, Builder.videoPid, []), (0x11, Builder.audioPid, [])])
        builder.pes(pid: Builder.videoPid, streamId: 0xE0, pts: 1000, dts: 900)
        let audio = builder.pes(pid: Builder.audioPid, streamId: 0xC0, pts: 1000)
        let outcome = MpegTsTiming.applySignedOffset(builder.data, milliseconds: 20)
        #expect(outcome.applied)
        #expect(decode(outcome.data, audio.ptsOffset) == 1000 + 1800)
    }

    @Test func otherStreamTypesAreLeftAlone() {
        // A subtitle PID and a data PID with PES of their own, next to normal H.264 and AAC.
        var builder = Builder()
        builder.pat()
        builder.pmt(streams: [
            (0x1B, Builder.videoPid, []), (0x0F, Builder.audioPid, [0x0A, 0x04, 0x65, 0x6E, 0x67, 0x00]),
            (0x06, 0x102, []), (0x15, 0x103, []),
        ])
        builder.pes(pid: Builder.videoPid, streamId: 0xE0, pts: 1000, dts: 900)
        builder.pes(pid: Builder.audioPid, streamId: 0xC0, pts: 1000)
        let subtitles = builder.pes(pid: 0x102, streamId: 0xBD, pts: 1000)
        let metadata = builder.pes(pid: 0x103, streamId: 0xBD, pts: 1000)
        let outcome = MpegTsTiming.applySignedOffset(builder.data, milliseconds: 100)

        #expect(outcome.applied)
        #expect(decode(outcome.data, subtitles.ptsOffset) == 1000)
        #expect(decode(outcome.data, metadata.ptsOffset) == 1000)
        #expect(outcome.result.audioTimestampCount == 1)
        #expect(outcome.result.videoTimestampCount == 1)
    }

    @Test func programInfoDescriptorsAreSkipped() {
        var builder = Builder()
        builder.pat()
        builder.pmt(programInfo: [0x05, 0x04, 0x48, 0x44, 0x4D, 0x56])
        builder.pes(pid: Builder.videoPid, streamId: 0xE0, pts: 1000, dts: 900)
        builder.pes(pid: Builder.audioPid, streamId: 0xC0, pts: 1000)
        #expect(MpegTsTiming.applySignedOffset(builder.data, milliseconds: 100).applied)
    }

    @Test func malformedPatIsReported() {
        // Entries of 5 bytes are not a multiple of four.
        var oddEntries = Builder()
        oddEntries.psi(pid: 0, tableId: 0x00, body: [0x00, 0x01, 0xC1, 0x00, 0x00, 0x00, 0x01, 0xF0, 0x00, 0x00])
        expectDeclined(oddEntries.data, .malformed, "Malformed PAT.")

        // A section that ends before the fixed PAT fields do.
        var tooShort = Builder()
        tooShort.psi(pid: 0, tableId: 0x00, body: [0x00])
        expectDeclined(tooShort.data, .malformed, "Malformed PAT.")
    }

    @Test func malformedPmtIsReported() {
        // Section too short to hold the fixed PMT fields.
        var short = Builder()
        short.pat()
        short.psi(pid: Builder.pmtPid, tableId: 0x02, body: [0x00, 0x01, 0xC1, 0x00, 0x00])
        expectDeclined(short.data, .malformed, "Malformed PMT.")

        // program_info_length points past the end of the section.
        var programInfo = Builder()
        programInfo.pat()
        programInfo.psi(
            pid: Builder.pmtPid, tableId: 0x02,
            body: [0x00, 0x01, 0xC1, 0x00, 0x00, 0xE1, 0x00, 0xF0, 0x20])
        expectDeclined(programInfo.data, .malformed, "Malformed PMT program information.")

        // A stream entry cut off after three bytes.
        var truncated = Builder()
        truncated.pat()
        truncated.psi(
            pid: Builder.pmtPid, tableId: 0x02,
            body: [0x00, 0x01, 0xC1, 0x00, 0x00, 0xE1, 0x00, 0xF0, 0x00, 0x1B, 0xE1, 0x00])
        expectDeclined(truncated.data, .malformed, "Malformed PMT stream entry.")

        // ES_info_length runs past the end of the section.
        var esInfo = Builder()
        esInfo.pat()
        esInfo.psi(
            pid: Builder.pmtPid, tableId: 0x02,
            body: [0x00, 0x01, 0xC1, 0x00, 0x00, 0xE1, 0x00, 0xF0, 0x00, 0x1B, 0xE1, 0x00, 0xF0, 0x10])
        expectDeclined(esInfo.data, .malformed, "Malformed PMT elementary stream information.")
    }

    @Test func emptyPmtStreamListLeavesNoTracks() {
        var builder = Builder()
        builder.pat()
        builder.pmt(streams: [])
        builder.pes(pid: Builder.videoPid, streamId: 0xE0, pts: 1000, dts: 900)
        expectDeclined(builder.data, .unsupported, "No single-packet PAT/PMT for H.264 and AAC was found.")
    }

    @Test func packetErrorsInTheTablePassAreReportedBeforeTrackChecks() {
        // The table pass reads every packet, so a bad sync byte after the PES data is still found first.
        var source = standard()
        source.segment.bytes[188 * (source.segment.packetCount - 1)] = 0x00
        expectDeclined(source.data, .malformed, "MPEG-TS sync byte was missing.")
    }

    // MARK: PES headers

    @Test func unexpectedStreamIdOnASupportedTrackIsUnsupported() {
        // Audio PID carrying a video stream id, a video PID carrying an audio one, and a private stream.
        for (pid, streamId) in [(Builder.audioPid, UInt8(0xE0)), (Builder.videoPid, 0xC0), (Builder.videoPid, 0xBD), (Builder.audioPid, 0xE1)] {
            var builder = Builder()
            builder.pat()
            builder.pmt()
            builder.pes(pid: Builder.videoPid, streamId: 0xE0, pts: 1000, dts: 900)
            builder.pes(pid: Builder.audioPid, streamId: 0xC0, pts: 1000)
            builder.pes(pid: pid, streamId: streamId, pts: 1000)
            expectDeclined(
                builder.data, .unsupported, "A supported PMT track used an unexpected PES stream id.")
        }
    }

    @Test func fullStreamIdRangesAreAccepted() {
        var builder = Builder()
        builder.pat()
        builder.pmt()
        for streamId in [UInt8(0xE0), 0xE7, 0xEF] {
            builder.pes(pid: Builder.videoPid, streamId: streamId, pts: 1000, dts: 900)
        }
        for streamId in [UInt8(0xC0), 0xD0, 0xDF] {
            builder.pes(pid: Builder.audioPid, streamId: streamId, pts: 1000)
        }
        let outcome = MpegTsTiming.applySignedOffset(builder.data, milliseconds: 10)
        #expect(outcome.result.videoTimestampCount == 3)
        #expect(outcome.result.audioTimestampCount == 3)
    }

    @Test func pesMarkerBitsMustBeTen() {
        var source = standard()
        source.segment.bytes[source.video[0].markerOffset] = 0x40
        expectDeclined(source.data, .malformed, "Unsupported or truncated PES header.")
    }

    @Test func pesHeaderCutOffByThePacketEndIsMalformed() {
        // A PES start with exactly 8 payload bytes: the optional-header length byte is missing.
        var builder = Builder()
        builder.pat()
        builder.pmt()
        builder.pes(pid: Builder.audioPid, streamId: 0xC0, pts: 1000)
        builder.pes(pid: Builder.videoPid, streamId: 0xE0, pts: 1000, dts: 900)
        builder.appendPacket(pid: Builder.videoPid, payloadUnitStart: true, payload: [0, 0, 1, 0xE0, 0, 0, 0x80, 0xC0])
        expectDeclined(builder.data, .malformed, "Unsupported or truncated PES header.")
    }

    @Test func forbiddenPtsDtsFlagValueIsMalformed() {
        var source = standard()
        source.segment.bytes[source.audio[0].flagsOffset] = 0x40
        expectDeclined(source.data, .malformed, "Invalid PES optional header.")
    }

    @Test func headerLengthPastThePacketEndIsMalformed() {
        var source = standard()
        source.segment.bytes[source.audio[0].headerLengthOffset] = 250
        expectDeclined(source.data, .malformed, "Invalid PES optional header.")
    }

    @Test func headerLengthShorterThanTheTimestampsIsMalformed() {
        // PTS+DTS flags need 10 header bytes; PTS only needs 5.
        var both = standard()
        both.segment.bytes[both.video[0].headerLengthOffset] = 9
        expectDeclined(both.data, .malformed, "PES timestamp bytes were truncated.")

        var ptsOnly = standard()
        ptsOnly.segment.bytes[ptsOnly.audio[0].headerLengthOffset] = 4
        expectDeclined(ptsOnly.data, .malformed, "PES timestamp bytes were truncated.")
    }

    @Test func badPtsMarkerBitsAreMalformed() {
        // Wrong prefix nibble, then each of the three marker bits cleared.
        var prefix = standard()
        prefix.segment.bytes[prefix.audio[0].ptsOffset] = (prefix.segment.bytes[prefix.audio[0].ptsOffset] & 0x0F) | 0x30
        expectDeclined(prefix.data, .malformed, "Invalid PTS marker bits.")

        for markerByte in [0, 2, 4] {
            var marker = standard()
            marker.segment.bytes[marker.audio[0].ptsOffset + markerByte] &= 0xFE
            expectDeclined(marker.data, .malformed, "Invalid PTS marker bits.")
        }

        // With a DTS present the PTS prefix must be 0011, not 0010.
        var withDts = standard()
        withDts.segment.bytes[withDts.video[0].ptsOffset] = (withDts.segment.bytes[withDts.video[0].ptsOffset] & 0x0F) | 0x20
        expectDeclined(withDts.data, .malformed, "Invalid PTS marker bits.")
    }

    @Test func badDtsMarkerBitsAreMalformed() {
        var prefix = standard()
        prefix.segment.bytes[prefix.video[0].dtsOffset] = (prefix.segment.bytes[prefix.video[0].dtsOffset] & 0x0F) | 0x30
        expectDeclined(prefix.data, .malformed, "Invalid DTS marker bits.")

        for markerByte in [0, 2, 4] {
            var marker = standard()
            marker.segment.bytes[marker.video[0].dtsOffset + markerByte] &= 0xFE
            expectDeclined(marker.data, .malformed, "Invalid DTS marker bits.")
        }
    }

    @Test func pesWithoutTimestampsIsSkippedButNotCounted() {
        var builder = Builder()
        builder.pat()
        builder.pmt()
        builder.pes(pid: Builder.videoPid, streamId: 0xE0, pts: 1000, dts: 900)
        builder.pes(pid: Builder.videoPid, streamId: 0xE0, pts: nil)
        builder.pes(pid: Builder.audioPid, streamId: 0xC0, pts: 1000)
        builder.pes(pid: Builder.audioPid, streamId: 0xC0, pts: nil)
        let outcome = MpegTsTiming.applySignedOffset(builder.data, milliseconds: 100)
        #expect(outcome.applied)
        #expect(outcome.result.videoTimestampCount == 1)
        #expect(outcome.result.audioTimestampCount == 1)
    }

    @Test func missingAudioOrVideoTimestampsIsUnsupported() {
        let detail = "The segment did not contain usable audio and video timestamps."

        var noAudio = Builder()
        noAudio.pat()
        noAudio.pmt()
        noAudio.pes(pid: Builder.videoPid, streamId: 0xE0, pts: 1000, dts: 900)
        expectDeclined(noAudio.data, .unsupported, detail)

        var noVideo = Builder()
        noVideo.pat()
        noVideo.pmt()
        noVideo.pes(pid: Builder.audioPid, streamId: 0xC0, pts: 1000)
        expectDeclined(noVideo.data, .unsupported, detail)

        var onlyTablesAndEmptyPes = Builder()
        onlyTablesAndEmptyPes.pat()
        onlyTablesAndEmptyPes.pmt()
        onlyTablesAndEmptyPes.pes(pid: Builder.videoPid, streamId: 0xE0, pts: nil)
        onlyTablesAndEmptyPes.pes(pid: Builder.audioPid, streamId: 0xC0, pts: nil)
        expectDeclined(onlyTablesAndEmptyPes.data, .unsupported, detail)

        // The same is true when the offset would shift the other stream.
        expectDeclined(noAudio.data, offset: -100, .unsupported, detail)
    }

    @Test func multiPacketPesChangesOnlyTheHeaderPacket() {
        var builder = Builder()
        builder.pat()
        builder.pmt()
        let video = builder.pes(pid: Builder.videoPid, streamId: 0xE0, pts: 1000, dts: 900, esBytes: 700)
        let audio = builder.pes(pid: Builder.audioPid, streamId: 0xC0, pts: 1000, esBytes: 300)
        #expect(builder.packetCount > 6)
        let outcome = MpegTsTiming.applySignedOffset(builder.data, milliseconds: -100)

        #expect(outcome.applied)
        #expect(outcome.result.videoTimestampCount == 1)
        let changed = Set(Builder.changedOffsets([UInt8](builder.data), [UInt8](outcome.data)))
        #expect(changed.isSubset(of: Set(video.ptsOffset..<(video.ptsOffset + 5)).union(video.dtsOffset..<(video.dtsOffset + 5))))
        #expect(decode(outcome.data, audio.ptsOffset) == 1000)
    }

    @Test func aFailureAfterSomeChangesLeavesTheOriginalUntouched() {
        // The first PES is fine and would be patched; a later one has bad marker bits. Nothing is patched.
        var source = standard()
        source.segment.bytes[source.audio[1].ptsOffset + 4] &= 0xFE
        expectDeclined(source.data, .malformed, "Invalid PTS marker bits.")
    }
}
