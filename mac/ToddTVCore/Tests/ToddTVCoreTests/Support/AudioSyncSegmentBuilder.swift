import Foundation

/// Builds small synthetic MPEG-TS segments for the A/V sync tests, so no binary fixture is needed.
/// Every packet is 188 bytes. Helpers return byte offsets so tests can corrupt one field and check
/// exactly which bytes the patcher changed.
struct TsSegmentBuilder {
    static let pmtPid = 0x1000
    static let videoPid = 0x100
    static let audioPid = 0x101

    /// Where a PES packet landed in `bytes`.
    struct PES {
        let packetIndex: Int
        /// Offset of the first PES byte (the 00 00 01 start code).
        let payloadOffset: Int
        var packetOffset: Int { packetIndex * 188 }
        var streamIdOffset: Int { payloadOffset + 3 }
        var markerOffset: Int { payloadOffset + 6 }
        var flagsOffset: Int { payloadOffset + 7 }
        var headerLengthOffset: Int { payloadOffset + 8 }
        /// First byte of the PTS (or of whatever follows the 9 fixed header bytes).
        var ptsOffset: Int { payloadOffset + 9 }
        var dtsOffset: Int { payloadOffset + 14 }
    }

    var bytes: [UInt8] = []
    private var counters: [Int: Int] = [:]

    var packetCount: Int { bytes.count / 188 }
    var data: Data { Data(bytes) }

    // MARK: PSI

    /// A PAT announcing `programs` (program number, PMT PID).
    @discardableResult
    mutating func pat(programs: [(number: Int, pid: Int)] = [(1, pmtPid)], validCRC: Bool = true) -> Int {
        var body: [UInt8] = [0x00, 0x01, 0xC1, 0x00, 0x00]
        for program in programs {
            body += [UInt8(program.number >> 8), UInt8(program.number & 0xFF),
                     0xE0 | UInt8((program.pid >> 8) & 0x1F), UInt8(program.pid & 0xFF)]
        }
        return psi(pid: 0, tableId: 0x00, body: body, validCRC: validCRC)
    }

    /// A PMT for `streams`, each (stream type, elementary PID, ES info bytes).
    @discardableResult
    mutating func pmt(
        pid: Int = pmtPid,
        streams: [(type: UInt8, pid: Int, info: [UInt8])] = [(0x1B, videoPid, []), (0x0F, audioPid, [])],
        programInfo: [UInt8] = [],
        validCRC: Bool = true
    ) -> Int {
        var body: [UInt8] = [0x00, 0x01, 0xC1, 0x00, 0x00, 0xE1, 0x00,
                             0xF0 | UInt8((programInfo.count >> 8) & 0x0F), UInt8(programInfo.count & 0xFF)]
        body += programInfo
        for stream in streams {
            body += [stream.type, 0xE0 | UInt8((stream.pid >> 8) & 0x1F), UInt8(stream.pid & 0xFF),
                     0xF0 | UInt8((stream.info.count >> 8) & 0x0F), UInt8(stream.info.count & 0xFF)]
            body += stream.info
        }
        return psi(pid: pid, tableId: 0x02, body: body, validCRC: validCRC)
    }

    /// One PSI packet: pointer field 0, the section, then 0xFF stuffing. `body` is everything
    /// between the 3-byte section header and the CRC. Returns the packet index.
    @discardableResult
    mutating func psi(pid: Int, tableId: UInt8, body: [UInt8], validCRC: Bool = true) -> Int {
        let length = body.count + 4
        var section: [UInt8] = [tableId, 0xB0 | UInt8((length >> 8) & 0x0F), UInt8(length & 0xFF)] + body
        let crc = Self.crc32Mpeg2(section)
        let crcBytes: [UInt8] = [UInt8(crc >> 24), UInt8((crc >> 16) & 0xFF), UInt8((crc >> 8) & 0xFF), UInt8(crc & 0xFF)]
        section += validCRC ? crcBytes : crcBytes.map { ~$0 }
        let payload = [0x00] + section
        return appendPacket(pid: pid, payloadUnitStart: true, payload: payload + [UInt8](repeating: 0xFF, count: 184 - payload.count))
    }

    // MARK: PES

    /// A PES packet (or several, when `esBytes` doesn't fit one) with PTS and optional DTS.
    /// `pts == nil` writes a header with no timestamps. `adaptation` is the adaptation-field content after
    /// its length byte (flags first); stuffing is added as needed.
    @discardableResult
    mutating func pes(
        pid: Int,
        streamId: UInt8,
        pts: Int?,
        dts: Int? = nil,
        esBytes: Int = 40,
        adaptation: [UInt8]? = nil
    ) -> PES {
        var optional: [UInt8] = []
        var flags: UInt8 = 0x00
        if let pts {
            if let dts {
                flags = 0xC0
                optional = Self.encodeTimestamp(prefix: 0x3, value: pts) + Self.encodeTimestamp(prefix: 0x1, value: dts)
            } else {
                flags = 0x80
                optional = Self.encodeTimestamp(prefix: 0x2, value: pts)
            }
        }
        let header: [UInt8] = [0x00, 0x00, 0x01, streamId, 0x00, 0x00, 0x80, flags, UInt8(optional.count)]
        var remaining = header + optional + (0..<esBytes).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) }

        let firstIndex = packetCount
        var first = true
        var payloadOffset = 0
        while !remaining.isEmpty {
            let adaptationForPacket = first ? adaptation : nil
            let room = 184 - (adaptationForPacket.map { $0.count + 1 } ?? 0)
            let chunk = Array(remaining.prefix(room))
            remaining.removeFirst(chunk.count)
            let index = appendPacket(pid: pid, payloadUnitStart: first, payload: chunk, adaptation: adaptationForPacket)
            if first { payloadOffset = payloadStart(ofPacket: index) }
            first = false
        }
        return PES(packetIndex: firstIndex, payloadOffset: payloadOffset)
    }

    // MARK: Packets

    /// Appends one 188-byte packet and returns its index. Pads with adaptation-field stuffing when the
    /// payload is short. `counter` overrides the automatic continuity counter.
    @discardableResult
    mutating func appendPacket(
        pid: Int,
        payloadUnitStart: Bool = false,
        payload: [UInt8],
        adaptation: [UInt8]? = nil,
        counter: Int? = nil
    ) -> Int {
        var adaptationContent = adaptation
        let used = payload.count + (adaptationContent.map { $0.count + 1 } ?? 0)
        let room = 184 - used
        precondition(room >= 0, "payload too large for one packet")
        if room > 0 {
            if adaptationContent == nil {
                adaptationContent = room == 1 ? [] : [0x00] + [UInt8](repeating: 0xFF, count: room - 2)
            } else {
                adaptationContent! += [UInt8](repeating: 0xFF, count: room)
            }
        }
        let hasPayload = !payload.isEmpty
        let control: UInt8 = adaptationContent == nil ? 0x1 : (hasPayload ? 0x3 : 0x2)
        let nextCounter = counters[pid, default: 0]
        let continuityCounter = counter ?? nextCounter
        if hasPayload { counters[pid] = (continuityCounter + 1) & 0x0F }

        var packet: [UInt8] = [
            0x47,
            (payloadUnitStart ? 0x40 : 0x00) | UInt8((pid >> 8) & 0x1F),
            UInt8(pid & 0xFF),
            (control << 4) | UInt8(continuityCounter & 0x0F),
        ]
        if let adaptationContent {
            packet.append(UInt8(adaptationContent.count))
            packet += adaptationContent
        }
        packet += payload
        precondition(packet.count == 188, "packet is \(packet.count) bytes")
        bytes += packet
        return packetCount - 1
    }

    /// Where the payload starts inside packet `index` (after the header and any adaptation field).
    func payloadStart(ofPacket index: Int) -> Int {
        let base = index * 188
        let control = (bytes[base + 3] >> 4) & 0x3
        return control >= 2 ? base + 4 + 1 + Int(bytes[base + 4]) : base + 4
    }

    // MARK: Timestamps and CRC

    static func encodeTimestamp(prefix: UInt8, value: Int) -> [UInt8] {
        [
            (prefix << 4) | UInt8(((value >> 30) & 0x07) << 1) | 1,
            UInt8((value >> 22) & 0xFF),
            UInt8((((value >> 15) & 0x7F) << 1) | 1),
            UInt8((value >> 7) & 0xFF),
            UInt8(((value & 0x7F) << 1) | 1),
        ]
    }

    static func decodeTimestamp(_ data: [UInt8], at offset: Int) -> Int {
        let high = (Int(data[offset]) >> 1) & 0x07
        let upper = Int(data[offset + 1])
        let middle = (Int(data[offset + 2]) >> 1) & 0x7F
        let lower = Int(data[offset + 3])
        let last = (Int(data[offset + 4]) >> 1) & 0x7F
        return (high << 30) | (upper << 22) | (middle << 15) | (lower << 7) | last
    }

    /// CRC-32/MPEG-2 (polynomial 0x04C11DB7, init 0xFFFFFFFF, no reflection, no final XOR).
    static func crc32Mpeg2(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            crc ^= UInt32(byte) << 24
            for _ in 0..<8 {
                crc = crc & 0x8000_0000 != 0 ? (crc << 1) ^ 0x04C1_1DB7 : crc << 1
            }
        }
        return crc
    }

    /// Offsets where `a` and `b` differ.
    static func changedOffsets(_ a: [UInt8], _ b: [UInt8]) -> [Int] {
        precondition(a.count == b.count)
        return a.indices.filter { a[$0] != b[$0] }
    }
}

/// What a typical segment looks like: PAT, PMT, then video and audio PES packets in turn.
struct StandardSegment {
    var segment = TsSegmentBuilder()
    var video: [TsSegmentBuilder.PES] = []
    var audio: [TsSegmentBuilder.PES] = []

    /// - Parameters:
    ///   - videoPts: one video PES (stream id 0xE0, PTS + DTS) per value, DTS = PTS - 3600.
    ///   - audioPts: one audio PES (stream id 0xC0, PTS only) per value.
    init(videoPts: [Int] = [900_000, 903_600], audioPts: [Int] = [900_000, 902_000], videoHasDts: Bool = true) {
        segment.pat()
        segment.pmt()
        for index in 0..<max(videoPts.count, audioPts.count) {
            if index < videoPts.count {
                video.append(segment.pes(
                    pid: TsSegmentBuilder.videoPid, streamId: 0xE0, pts: videoPts[index],
                    dts: videoHasDts ? videoPts[index] - 3600 : nil))
            }
            if index < audioPts.count {
                audio.append(segment.pes(pid: TsSegmentBuilder.audioPid, streamId: 0xC0, pts: audioPts[index]))
            }
        }
    }

    var data: Data { segment.data }
}
