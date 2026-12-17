import Foundation

/// Port of `MpegTsTimingStatus` in `Services/MpegTsTiming.cs`.
public enum MpegTsTimingStatus: Sendable, Equatable {
    case applied
    case noChange
    case unsupported
    case malformed
}

/// Port of `MpegTsTimingResult`. `detail` is shown to the user in the A/V Sync status line,
/// so the strings match the C# character for character.
public struct MpegTsTimingResult: Sendable, Equatable {
    public let status: MpegTsTimingStatus
    public let audioTimestampCount: Int
    public let videoTimestampCount: Int
    public let detail: String

    public init(status: MpegTsTimingStatus, audioTimestampCount: Int, videoTimestampCount: Int, detail: String) {
        self.status = status
        self.audioTimestampCount = audioTimestampCount
        self.videoTimestampCount = videoTimestampCount
        self.detail = detail
    }
}

/// What `MpegTsTiming.applySignedOffset` returns in place of the C# `bool` + two `out` values.
public struct MpegTsTimingOutcome: Sendable, Equatable {
    /// `true` when timestamps were rewritten (the C# method returned `true`).
    public let applied: Bool
    /// The patched segment, or the original bytes unchanged when `applied` is `false`.
    public let data: Data
    public let result: MpegTsTimingResult

    public init(applied: Bool, data: Data, result: MpegTsTimingResult) {
        self.applied = applied
        self.data = data
        self.result = result
    }
}

/// Shifts the PES timestamps of one HLS `.ts` segment so audio or video plays later.
/// Port of `MpegTsTiming` (`Services/MpegTsTiming.cs`): same checks, same order, same `detail` strings.
///
/// A positive offset delays audio, a negative one delays video (by the same amount). The segment is
/// only rewritten when it is plain, unscrambled, continuous MPEG-TS with a single-packet PAT/PMT
/// for H.264 and AAC and at least one audio and one video timestamp. Anything else is left as it
/// came, with the reason in `result`.
public enum MpegTsTiming {
    private static let packetSize = 188
    /// The pilot range of the Windows app: ±2000 ms.
    public static let maximumOffsetMilliseconds = 2000
    private static let timestampModulus = 1 << 33

    public static func applySignedOffset(_ segment: Data, milliseconds offsetMilliseconds: Int) -> MpegTsTimingOutcome {
        func declined(_ status: MpegTsTimingStatus, _ detail: String) -> MpegTsTimingOutcome {
            MpegTsTimingOutcome(applied: false, data: segment, result: failed(status, detail))
        }

        if segment.isEmpty || segment.count % packetSize != 0 {
            return declined(.malformed, "Not an aligned MPEG-TS segment.")
        }
        if offsetMilliseconds < -maximumOffsetMilliseconds || offsetMilliseconds > maximumOffsetMilliseconds {
            return declined(.unsupported, "Requested offset is outside the pilot range.")
        }
        if offsetMilliseconds == 0 {
            return MpegTsTimingOutcome(
                applied: false,
                data: segment,
                result: MpegTsTimingResult(
                    status: .noChange, audioTimestampCount: 0, videoTimestampCount: 0,
                    detail: "No timing change requested."))
        }

        // `Data` slices keep their parent's indices; work on a zero-based copy.
        let bytes = [UInt8](segment)
        do throws(Failure) {
            let tables = try inspectTables(bytes)
            var changes: [TimestampChange] = []
            var continuity: [Int: Int] = [:]
            var audioTimestampCount = 0
            var videoTimestampCount = 0
            let delayAudio = offsetMilliseconds > 0
            let timestampDelta = abs(offsetMilliseconds) * 90

            for packetOffset in stride(from: 0, to: bytes.count, by: packetSize) {
                let packet = try readPacket(bytes, packetOffset, &continuity)
                if !packet.hasPayload || !packet.payloadUnitStart
                    || packet.payloadOffset + 6 > packetOffset + packetSize {
                    continue
                }

                let streamIdOffset = packet.payloadOffset + 3
                if bytes[packet.payloadOffset] != 0 || bytes[packet.payloadOffset + 1] != 0
                    || bytes[packet.payloadOffset + 2] != 1 {
                    continue
                }

                let streamId = bytes[streamIdOffset]
                let isAudio = tables.aacPids.contains(packet.pid) && streamId >= 0xC0 && streamId <= 0xDF
                let isVideo = tables.h264Pids.contains(packet.pid) && streamId >= 0xE0 && streamId <= 0xEF
                if !isAudio && !isVideo {
                    if tables.aacPids.contains(packet.pid) || tables.h264Pids.contains(packet.pid) {
                        throw Failure(.unsupported, "A supported PMT track used an unexpected PES stream id.")
                    }
                    continue
                }

                try collectPesTimestamps(
                    bytes, packet, isAudio: isAudio, isVideo: isVideo, timestampDelta: timestampDelta,
                    delayAudio: delayAudio, changes: &changes,
                    audioTimestampCount: &audioTimestampCount, videoTimestampCount: &videoTimestampCount)
            }

            if audioTimestampCount == 0 || videoTimestampCount == 0 {
                throw Failure(.unsupported, "The segment did not contain usable audio and video timestamps.")
            }

            var patched = bytes
            for change in changes {
                writeTimestamp(&patched, change.offset, change.value)
            }
            return MpegTsTimingOutcome(
                applied: true,
                data: Data(patched),
                result: MpegTsTimingResult(
                    status: .applied,
                    audioTimestampCount: audioTimestampCount,
                    videoTimestampCount: videoTimestampCount,
                    detail: delayAudio ? "Delayed audio timestamps." : "Delayed video timestamps."))
        } catch {
            return MpegTsTimingOutcome(applied: false, data: segment, result: error.result)
        }
    }

    // MARK: - Types

    private struct Failure: Error {
        let result: MpegTsTimingResult
        init(_ status: MpegTsTimingStatus, _ detail: String) {
            result = MpegTsTiming.failed(status, detail)
        }
    }

    private struct TsPacket {
        let packetOffset: Int
        let pid: Int
        let hasPayload: Bool
        let payloadUnitStart: Bool
        let payloadOffset: Int
    }

    private struct TimestampChange {
        let offset: Int
        let value: Int
    }

    private struct Tables {
        let h264Pids: Set<Int>
        let aacPids: Set<Int>
    }

    private static func failed(_ status: MpegTsTimingStatus, _ detail: String) -> MpegTsTimingResult {
        MpegTsTimingResult(status: status, audioTimestampCount: 0, videoTimestampCount: 0, detail: detail)
    }

    // MARK: - PAT / PMT

    private static func inspectTables(_ segment: [UInt8]) throws(Failure) -> Tables {
        var h264Pids = Set<Int>()
        var aacPids = Set<Int>()
        var pmtPids = Set<Int>()
        var continuity: [Int: Int] = [:]

        for packetOffset in stride(from: 0, to: segment.count, by: packetSize) {
            let packet = try readPacket(segment, packetOffset, &continuity)
            if !packet.hasPayload || !packet.payloadUnitStart || packet.payloadOffset >= packetOffset + packetSize {
                continue
            }

            if packet.pid == 0 {
                guard let section = psiSection(segment, packet, expectedTableId: 0x00) else { continue }
                let entriesOffset = section.offset + 8
                let entriesEnd = section.end - 4
                if entriesOffset > entriesEnd || (entriesEnd - entriesOffset) % 4 != 0 {
                    throw Failure(.malformed, "Malformed PAT.")
                }
                var cursor = entriesOffset
                while cursor < entriesEnd {
                    let programNumber = (Int(segment[cursor]) << 8) | Int(segment[cursor + 1])
                    if programNumber != 0 {
                        pmtPids.insert(((Int(segment[cursor + 2]) & 0x1F) << 8) | Int(segment[cursor + 3]))
                    }
                    cursor += 4
                }
            } else if pmtPids.contains(packet.pid) {
                guard let section = psiSection(segment, packet, expectedTableId: 0x02) else { continue }
                if section.offset + 12 > section.end - 4 {
                    throw Failure(.malformed, "Malformed PMT.")
                }
                let programInfoLength = ((Int(segment[section.offset + 10]) & 0x0F) << 8) | Int(segment[section.offset + 11])
                var cursor = section.offset + 12 + programInfoLength
                let streamsEnd = section.end - 4
                if cursor > streamsEnd {
                    throw Failure(.malformed, "Malformed PMT program information.")
                }
                while cursor < streamsEnd {
                    if cursor + 5 > streamsEnd {
                        throw Failure(.malformed, "Malformed PMT stream entry.")
                    }
                    let streamType = segment[cursor]
                    let elementaryPid = ((Int(segment[cursor + 1]) & 0x1F) << 8) | Int(segment[cursor + 2])
                    let esInfoLength = ((Int(segment[cursor + 3]) & 0x0F) << 8) | Int(segment[cursor + 4])
                    cursor += 5 + esInfoLength
                    if cursor > streamsEnd {
                        throw Failure(.malformed, "Malformed PMT elementary stream information.")
                    }
                    if streamType == 0x1B {
                        h264Pids.insert(elementaryPid)
                    } else if streamType == 0x0F || streamType == 0x11 {
                        aacPids.insert(elementaryPid)
                    }
                }
            }
        }

        if pmtPids.isEmpty || h264Pids.isEmpty || aacPids.isEmpty {
            throw Failure(.unsupported, "No single-packet PAT/PMT for H.264 and AAC was found.")
        }
        return Tables(h264Pids: h264Pids, aacPids: aacPids)
    }

    private static func psiSection(
        _ segment: [UInt8], _ packet: TsPacket, expectedTableId: UInt8
    ) -> (offset: Int, end: Int)? {
        let packetEnd = packet.packetOffset + packetSize
        let pointer = Int(segment[packet.payloadOffset])
        let sectionOffset = packet.payloadOffset + 1 + pointer
        if sectionOffset + 3 > packetEnd || segment[sectionOffset] != expectedTableId {
            return nil
        }
        if (segment[sectionOffset + 1] & 0xB0) != 0xB0 {
            return nil
        }
        let sectionLength = ((Int(segment[sectionOffset + 1]) & 0x0F) << 8) | Int(segment[sectionOffset + 2])
        if sectionLength < 4 || sectionLength > 1021 {
            return nil
        }
        let sectionEnd = sectionOffset + 3 + sectionLength
        guard sectionEnd <= packetEnd, hasValidPsiCrc(segment, sectionOffset, sectionEnd) else { return nil }
        return (sectionOffset, sectionEnd)
    }

    /// CRC-32/MPEG-2 over the whole section including its trailing CRC; a valid section leaves 0.
    private static func hasValidPsiCrc(_ data: [UInt8], _ offset: Int, _ end: Int) -> Bool {
        var crc: UInt32 = 0xFFFF_FFFF
        for cursor in offset..<end {
            crc ^= UInt32(data[cursor]) << 24
            for _ in 0..<8 {
                crc = (crc & 0x8000_0000) != 0 ? (crc << 1) ^ 0x04C1_1DB7 : crc << 1
            }
        }
        return crc == 0
    }

    // MARK: - Transport packets

    private static func readPacket(
        _ segment: [UInt8], _ packetOffset: Int, _ continuity: inout [Int: Int]
    ) throws(Failure) -> TsPacket {
        if segment[packetOffset] != 0x47 {
            throw Failure(.malformed, "MPEG-TS sync byte was missing.")
        }
        if (segment[packetOffset + 1] & 0x80) != 0 {
            throw Failure(.malformed, "Transport error indicator was set.")
        }
        if (segment[packetOffset + 3] & 0xC0) != 0 {
            throw Failure(.unsupported, "Scrambled MPEG-TS packets are unsupported.")
        }

        let pid = ((Int(segment[packetOffset + 1]) & 0x1F) << 8) | Int(segment[packetOffset + 2])
        let adaptationControl = (Int(segment[packetOffset + 3]) >> 4) & 0x03
        if adaptationControl == 0 {
            throw Failure(.malformed, "Reserved adaptation-field control value.")
        }
        let hasPayload = adaptationControl == 1 || adaptationControl == 3
        var payloadOffset = packetOffset + 4
        if adaptationControl == 2 || adaptationControl == 3 {
            let adaptationLength = Int(segment[payloadOffset])
            if adaptationLength > 183 || payloadOffset + 1 + adaptationLength > packetOffset + packetSize {
                throw Failure(.malformed, "Invalid adaptation field length.")
            }
            if adaptationLength > 0 && (segment[payloadOffset + 1] & 0x80) != 0 {
                throw Failure(.unsupported, "Discontinuous MPEG-TS segments are unsupported.")
            }
            payloadOffset += 1 + adaptationLength
        }

        if hasPayload && payloadOffset >= packetOffset + packetSize {
            throw Failure(.malformed, "Payload flag was set without payload bytes.")
        }

        if hasPayload && pid != 0x1FFF {
            let counter = Int(segment[packetOffset + 3]) & 0x0F
            if let previous = continuity[pid], counter != ((previous + 1) & 0x0F) {
                throw Failure(.unsupported, "A continuity-counter gap was found.")
            }
            continuity[pid] = counter
        }

        return TsPacket(
            packetOffset: packetOffset,
            pid: pid,
            hasPayload: hasPayload,
            payloadUnitStart: (segment[packetOffset + 1] & 0x40) != 0,
            payloadOffset: payloadOffset)
    }

    // MARK: - PES timestamps

    private static func collectPesTimestamps(
        _ segment: [UInt8],
        _ packet: TsPacket,
        isAudio: Bool,
        isVideo: Bool,
        timestampDelta: Int,
        delayAudio: Bool,
        changes: inout [TimestampChange],
        audioTimestampCount: inout Int,
        videoTimestampCount: inout Int
    ) throws(Failure) {
        let packetEnd = packet.packetOffset + packetSize
        if packet.payloadOffset + 9 > packetEnd || (segment[packet.payloadOffset + 6] & 0xC0) != 0x80 {
            throw Failure(.malformed, "Unsupported or truncated PES header.")
        }
        let flags = (Int(segment[packet.payloadOffset + 7]) >> 6) & 0x03
        let headerLength = Int(segment[packet.payloadOffset + 8])
        let optionalOffset = packet.payloadOffset + 9
        if optionalOffset + headerLength > packetEnd || flags == 1 {
            throw Failure(.malformed, "Invalid PES optional header.")
        }
        if flags == 0 {
            return
        }

        let requiredLength = flags == 3 ? 10 : 5
        if headerLength < requiredLength || optionalOffset + requiredLength > packetEnd {
            throw Failure(.malformed, "PES timestamp bytes were truncated.")
        }
        let expectedPtsPrefix: UInt8 = flags == 3 ? 0x30 : 0x20
        guard let pts = readTimestamp(segment, optionalOffset, expectedPrefix: expectedPtsPrefix) else {
            throw Failure(.malformed, "Invalid PTS marker bits.")
        }

        let shouldShift = (isAudio && delayAudio) || (isVideo && !delayAudio)
        if shouldShift {
            changes.append(TimestampChange(offset: optionalOffset, value: (pts + timestampDelta) % timestampModulus))
        }
        if isAudio { audioTimestampCount += 1 }
        if isVideo { videoTimestampCount += 1 }

        if flags == 3 {
            guard let dts = readTimestamp(segment, optionalOffset + 5, expectedPrefix: 0x10) else {
                throw Failure(.malformed, "Invalid DTS marker bits.")
            }
            if shouldShift {
                changes.append(
                    TimestampChange(offset: optionalOffset + 5, value: (dts + timestampDelta) % timestampModulus))
            }
        }
    }

    /// Reads a 33-bit PTS/DTS from its 5-byte encoding, or `nil` when the prefix or marker bits are wrong.
    private static func readTimestamp(_ data: [UInt8], _ offset: Int, expectedPrefix: UInt8) -> Int? {
        if (data[offset] & 0xF0) != expectedPrefix
            || (data[offset] & 1) == 0 || (data[offset + 2] & 1) == 0 || (data[offset + 4] & 1) == 0 {
            return nil
        }
        return ((Int(data[offset] >> 1) & 0x07) << 30)
            | (Int(data[offset + 1]) << 22)
            | ((Int(data[offset + 2] >> 1) & 0x7F) << 15)
            | (Int(data[offset + 3]) << 7)
            | (Int(data[offset + 4] >> 1) & 0x7F)
    }

    /// Writes `value` into the 5-byte timestamp at `offset`, keeping the 4-bit prefix and setting the marker bits.
    private static func writeTimestamp(_ data: inout [UInt8], _ offset: Int, _ value: Int) {
        data[offset] = UInt8(truncatingIfNeeded: Int(data[offset] & 0xF0) | (((value >> 30) & 0x07) << 1) | 1)
        data[offset + 1] = UInt8(truncatingIfNeeded: value >> 22)
        data[offset + 2] = UInt8(truncatingIfNeeded: (((value >> 15) & 0x7F) << 1) | 1)
        data[offset + 3] = UInt8(truncatingIfNeeded: value >> 7)
        data[offset + 4] = UInt8(truncatingIfNeeded: ((value & 0x7F) << 1) | 1)
    }
}
