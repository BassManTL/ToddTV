namespace ToddTV.Services;

internal enum MpegTsTimingStatus
{
    Applied,
    NoChange,
    Unsupported,
    Malformed
}

internal readonly record struct MpegTsTimingResult(
    MpegTsTimingStatus Status,
    int AudioTimestampCount,
    int VideoTimestampCount,
    string Detail);

internal static class MpegTsTiming
{
    private const int PacketSize = 188;
    private const int MaximumOffsetMilliseconds = 2000;
    private const long TimestampModulus = 1L << 33;

    public static bool TryApplySignedOffset(
        byte[] segment,
        int offsetMilliseconds,
        out byte[] patchedSegment,
        out MpegTsTimingResult result)
    {
        patchedSegment = segment;
        if (segment is null || segment.Length == 0 || segment.Length % PacketSize != 0)
        {
            result = Failed(MpegTsTimingStatus.Malformed, "Not an aligned MPEG-TS segment.");
            return false;
        }

        if (offsetMilliseconds < -MaximumOffsetMilliseconds || offsetMilliseconds > MaximumOffsetMilliseconds)
        {
            result = Failed(MpegTsTimingStatus.Unsupported, "Requested offset is outside the pilot range.");
            return false;
        }

        if (offsetMilliseconds == 0)
        {
            result = new MpegTsTimingResult(MpegTsTimingStatus.NoChange, 0, 0, "No timing change requested.");
            return false;
        }

        if (!TryInspectTables(segment, out var h264Pids, out var aacPids, out var tableFailure))
        {
            result = tableFailure;
            return false;
        }

        var changes = new List<TimestampChange>();
        var continuity = new Dictionary<int, int>();
        var audioTimestampCount = 0;
        var videoTimestampCount = 0;
        var delayAudio = offsetMilliseconds > 0;
        var timestampDelta = Math.Abs((long)offsetMilliseconds) * 90L;

        for (var packetOffset = 0; packetOffset < segment.Length; packetOffset += PacketSize)
        {
            if (!TryReadPacket(segment, packetOffset, continuity, out var packet, out var failure))
            {
                result = failure;
                return false;
            }

            if (!packet.HasPayload || !packet.PayloadUnitStart || packet.PayloadOffset + 6 > packetOffset + PacketSize)
                continue;

            var streamIdOffset = packet.PayloadOffset + 3;
            if (segment[packet.PayloadOffset] != 0 || segment[packet.PayloadOffset + 1] != 0 || segment[packet.PayloadOffset + 2] != 1)
                continue;

            var streamId = segment[streamIdOffset];
            var isAudio = aacPids.Contains(packet.Pid) && streamId >= 0xC0 && streamId <= 0xDF;
            var isVideo = h264Pids.Contains(packet.Pid) && streamId >= 0xE0 && streamId <= 0xEF;
            if (!isAudio && !isVideo)
            {
                if (aacPids.Contains(packet.Pid) || h264Pids.Contains(packet.Pid))
                {
                    result = Failed(MpegTsTimingStatus.Unsupported, "A supported PMT track used an unexpected PES stream id.");
                    return false;
                }
                continue;
            }

            if (!TryCollectPesTimestamps(segment, packet, isAudio, isVideo, timestampDelta, delayAudio,
                    changes, ref audioTimestampCount, ref videoTimestampCount, out failure))
            {
                result = failure;
                return false;
            }
        }

        if (audioTimestampCount == 0 || videoTimestampCount == 0)
        {
            result = Failed(MpegTsTimingStatus.Unsupported, "The segment did not contain usable audio and video timestamps.");
            return false;
        }

        patchedSegment = (byte[])segment.Clone();
        foreach (var change in changes)
            WriteTimestamp(patchedSegment, change.Offset, change.Value);

        result = new MpegTsTimingResult(
            MpegTsTimingStatus.Applied,
            audioTimestampCount,
            videoTimestampCount,
            delayAudio ? "Delayed audio timestamps." : "Delayed video timestamps.");
        return true;
    }

    private static bool TryInspectTables(
        byte[] segment,
        out HashSet<int> h264Pids,
        out HashSet<int> aacPids,
        out MpegTsTimingResult failure)
    {
        h264Pids = new HashSet<int>();
        aacPids = new HashSet<int>();
        var pmtPids = new HashSet<int>();
        var continuity = new Dictionary<int, int>();

        for (var packetOffset = 0; packetOffset < segment.Length; packetOffset += PacketSize)
        {
            if (!TryReadPacket(segment, packetOffset, continuity, out var packet, out failure))
                return false;
            if (!packet.HasPayload || !packet.PayloadUnitStart || packet.PayloadOffset >= packetOffset + PacketSize)
                continue;

            if (packet.Pid == 0)
            {
                if (!TryGetPsiSection(segment, packet, 0x00, out var sectionOffset, out var sectionEnd))
                    continue;
                var entriesOffset = sectionOffset + 8;
                var entriesEnd = sectionEnd - 4;
                if (entriesOffset > entriesEnd || (entriesEnd - entriesOffset) % 4 != 0)
                {
                    failure = Failed(MpegTsTimingStatus.Malformed, "Malformed PAT.");
                    return false;
                }
                for (var cursor = entriesOffset; cursor < entriesEnd; cursor += 4)
                {
                    var programNumber = (segment[cursor] << 8) | segment[cursor + 1];
                    if (programNumber != 0)
                        pmtPids.Add(((segment[cursor + 2] & 0x1F) << 8) | segment[cursor + 3]);
                }
            }
            else if (pmtPids.Contains(packet.Pid))
            {
                if (!TryGetPsiSection(segment, packet, 0x02, out var sectionOffset, out var sectionEnd))
                    continue;
                if (sectionOffset + 12 > sectionEnd - 4)
                {
                    failure = Failed(MpegTsTimingStatus.Malformed, "Malformed PMT.");
                    return false;
                }
                var programInfoLength = ((segment[sectionOffset + 10] & 0x0F) << 8) | segment[sectionOffset + 11];
                var cursor = sectionOffset + 12 + programInfoLength;
                var streamsEnd = sectionEnd - 4;
                if (cursor > streamsEnd)
                {
                    failure = Failed(MpegTsTimingStatus.Malformed, "Malformed PMT program information.");
                    return false;
                }
                while (cursor < streamsEnd)
                {
                    if (cursor + 5 > streamsEnd)
                    {
                        failure = Failed(MpegTsTimingStatus.Malformed, "Malformed PMT stream entry.");
                        return false;
                    }
                    var streamType = segment[cursor];
                    var elementaryPid = ((segment[cursor + 1] & 0x1F) << 8) | segment[cursor + 2];
                    var esInfoLength = ((segment[cursor + 3] & 0x0F) << 8) | segment[cursor + 4];
                    cursor += 5 + esInfoLength;
                    if (cursor > streamsEnd)
                    {
                        failure = Failed(MpegTsTimingStatus.Malformed, "Malformed PMT elementary stream information.");
                        return false;
                    }
                    if (streamType == 0x1B)
                        h264Pids.Add(elementaryPid);
                    else if (streamType is 0x0F or 0x11)
                        aacPids.Add(elementaryPid);
                }
            }
        }

        if (pmtPids.Count == 0 || h264Pids.Count == 0 || aacPids.Count == 0)
        {
            failure = Failed(MpegTsTimingStatus.Unsupported, "No single-packet PAT/PMT for H.264 and AAC was found.");
            return false;
        }

        failure = default;
        return true;
    }

    private static bool TryGetPsiSection(
        byte[] segment,
        TsPacket packet,
        byte expectedTableId,
        out int sectionOffset,
        out int sectionEnd)
    {
        sectionOffset = 0;
        sectionEnd = 0;
        var packetEnd = packet.PacketOffset + PacketSize;
        var pointer = segment[packet.PayloadOffset];
        sectionOffset = packet.PayloadOffset + 1 + pointer;
        if (sectionOffset + 3 > packetEnd || segment[sectionOffset] != expectedTableId)
            return false;
        if ((segment[sectionOffset + 1] & 0xB0) != 0xB0)
            return false;
        var sectionLength = ((segment[sectionOffset + 1] & 0x0F) << 8) | segment[sectionOffset + 2];
        if (sectionLength < 4 || sectionLength > 1021)
            return false;
        sectionEnd = sectionOffset + 3 + sectionLength;
        return sectionEnd <= packetEnd && HasValidPsiCrc(segment, sectionOffset, sectionEnd);
    }

    private static bool HasValidPsiCrc(byte[] data, int offset, int end)
    {
        uint crc = 0xFFFFFFFF;
        for (var cursor = offset; cursor < end; cursor++)
        {
            crc ^= (uint)data[cursor] << 24;
            for (var bit = 0; bit < 8; bit++)
                crc = (crc & 0x80000000) != 0 ? (crc << 1) ^ 0x04C11DB7 : crc << 1;
        }
        return crc == 0;
    }

    private static bool TryReadPacket(
        byte[] segment,
        int packetOffset,
        Dictionary<int, int> continuity,
        out TsPacket packet,
        out MpegTsTimingResult failure)
    {
        packet = default;
        if (segment[packetOffset] != 0x47)
        {
            failure = Failed(MpegTsTimingStatus.Malformed, "MPEG-TS sync byte was missing.");
            return false;
        }
        if ((segment[packetOffset + 1] & 0x80) != 0)
        {
            failure = Failed(MpegTsTimingStatus.Malformed, "Transport error indicator was set.");
            return false;
        }
        if ((segment[packetOffset + 3] & 0xC0) != 0)
        {
            failure = Failed(MpegTsTimingStatus.Unsupported, "Scrambled MPEG-TS packets are unsupported.");
            return false;
        }

        var pid = ((segment[packetOffset + 1] & 0x1F) << 8) | segment[packetOffset + 2];
        var adaptationControl = (segment[packetOffset + 3] >> 4) & 0x03;
        if (adaptationControl == 0)
        {
            failure = Failed(MpegTsTimingStatus.Malformed, "Reserved adaptation-field control value.");
            return false;
        }
        var hasPayload = adaptationControl is 1 or 3;
        var payloadOffset = packetOffset + 4;
        if (adaptationControl is 2 or 3)
        {
            var adaptationLength = segment[payloadOffset];
            if (adaptationLength > 183 || payloadOffset + 1 + adaptationLength > packetOffset + PacketSize)
            {
                failure = Failed(MpegTsTimingStatus.Malformed, "Invalid adaptation field length.");
                return false;
            }
            if (adaptationLength > 0 && (segment[payloadOffset + 1] & 0x80) != 0)
            {
                failure = Failed(MpegTsTimingStatus.Unsupported, "Discontinuous MPEG-TS segments are unsupported.");
                return false;
            }
            payloadOffset += 1 + adaptationLength;
        }

        if (hasPayload && payloadOffset >= packetOffset + PacketSize)
        {
            failure = Failed(MpegTsTimingStatus.Malformed, "Payload flag was set without payload bytes.");
            return false;
        }

        if (hasPayload && pid != 0x1FFF)
        {
            var counter = segment[packetOffset + 3] & 0x0F;
            if (continuity.TryGetValue(pid, out var previous) && counter != ((previous + 1) & 0x0F))
            {
                failure = Failed(MpegTsTimingStatus.Unsupported, "A continuity-counter gap was found.");
                return false;
            }
            continuity[pid] = counter;
        }

        packet = new TsPacket(
            packetOffset,
            pid,
            hasPayload,
            (segment[packetOffset + 1] & 0x40) != 0,
            payloadOffset);
        failure = default;
        return true;
    }

    private static bool TryCollectPesTimestamps(
        byte[] segment,
        TsPacket packet,
        bool isAudio,
        bool isVideo,
        long timestampDelta,
        bool delayAudio,
        List<TimestampChange> changes,
        ref int audioTimestampCount,
        ref int videoTimestampCount,
        out MpegTsTimingResult failure)
    {
        var packetEnd = packet.PacketOffset + PacketSize;
        if (packet.PayloadOffset + 9 > packetEnd || (segment[packet.PayloadOffset + 6] & 0xC0) != 0x80)
        {
            failure = Failed(MpegTsTimingStatus.Malformed, "Unsupported or truncated PES header.");
            return false;
        }
        var flags = (segment[packet.PayloadOffset + 7] >> 6) & 0x03;
        var headerLength = segment[packet.PayloadOffset + 8];
        var optionalOffset = packet.PayloadOffset + 9;
        if (optionalOffset + headerLength > packetEnd || flags == 1)
        {
            failure = Failed(MpegTsTimingStatus.Malformed, "Invalid PES optional header.");
            return false;
        }
        if (flags == 0)
        {
            failure = default;
            return true;
        }

        var requiredLength = flags == 3 ? 10 : 5;
        if (headerLength < requiredLength || optionalOffset + requiredLength > packetEnd)
        {
            failure = Failed(MpegTsTimingStatus.Malformed, "PES timestamp bytes were truncated.");
            return false;
        }
        var expectedPtsPrefix = flags == 3 ? 0x30 : 0x20;
        if (!TryReadTimestamp(segment, optionalOffset, expectedPtsPrefix, out var pts))
        {
            failure = Failed(MpegTsTimingStatus.Malformed, "Invalid PTS marker bits.");
            return false;
        }

        var shouldShift = (isAudio && delayAudio) || (isVideo && !delayAudio);
        if (shouldShift)
            changes.Add(new TimestampChange(optionalOffset, (pts + timestampDelta) % TimestampModulus));
        if (isAudio)
            audioTimestampCount++;
        if (isVideo)
            videoTimestampCount++;

        if (flags == 3)
        {
            if (!TryReadTimestamp(segment, optionalOffset + 5, 0x10, out var dts))
            {
                failure = Failed(MpegTsTimingStatus.Malformed, "Invalid DTS marker bits.");
                return false;
            }
            if (shouldShift)
                changes.Add(new TimestampChange(optionalOffset + 5, (dts + timestampDelta) % TimestampModulus));
        }

        failure = default;
        return true;
    }

    private static bool TryReadTimestamp(byte[] data, int offset, int expectedPrefix, out long value)
    {
        value = 0;
        if ((data[offset] & 0xF0) != expectedPrefix ||
            (data[offset] & 1) == 0 || (data[offset + 2] & 1) == 0 || (data[offset + 4] & 1) == 0)
            return false;
        value = ((long)(data[offset] >> 1 & 0x07) << 30) |
                ((long)data[offset + 1] << 22) |
                ((long)(data[offset + 2] >> 1 & 0x7F) << 15) |
                ((long)data[offset + 3] << 7) |
                (long)(data[offset + 4] >> 1 & 0x7F);
        return true;
    }

    private static void WriteTimestamp(byte[] data, int offset, long value)
    {
        data[offset] = (byte)((long)(data[offset] & 0xF0) | (((value >> 30) & 0x07) << 1) | 1L);
        data[offset + 1] = (byte)(value >> 22);
        data[offset + 2] = (byte)((((value >> 15) & 0x7F) << 1) | 1);
        data[offset + 3] = (byte)(value >> 7);
        data[offset + 4] = (byte)(((value & 0x7F) << 1) | 1);
    }

    private static MpegTsTimingResult Failed(MpegTsTimingStatus status, string detail) =>
        new(status, 0, 0, detail);

    private readonly record struct TsPacket(
        int PacketOffset,
        int Pid,
        bool HasPayload,
        bool PayloadUnitStart,
        int PayloadOffset);

    private readonly record struct TimestampChange(int Offset, long Value);
}
