using System.Globalization;
using System.IO.Compression;
using System.Net;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Xml;
using ToddTV.Models;

namespace ToddTV.Services;

public sealed record ProgramListing(string Title, DateTimeOffset StartUtc, DateTimeOffset StopUtc);

/// <summary>
/// Owns one loaded catalog's background guide work. Public XMLTV sources are fetched once
/// per declared URL and filtered while streaming; Xtream uses only its bounded short-EPG API.
/// </summary>
public sealed class ProgramGuideService : IDisposable
{
    private const long MaxTransferBytes = 96L * 1024 * 1024;
    private const long MaxXmlBytes = 192L * 1024 * 1024;
    private const long MaxShortEpgBytes = 2L * 1024 * 1024;
    private static readonly TimeSpan RequestTimeout = TimeSpan.FromSeconds(20);
    private static readonly TimeSpan XtreamCacheDuration = TimeSpan.FromMinutes(4);
    private static readonly TimeSpan XmlCacheDuration = TimeSpan.FromHours(6);
    private static readonly TimeSpan XmlFailureRetry = TimeSpan.FromMinutes(2);
    private static readonly UTF8Encoding StrictUtf8 = new(false, true);
    private static readonly Regex ExplicitOffset = new("(?:Z|[+-]\\d{2}:?\\d{2})$", RegexOptions.Compiled | RegexOptions.IgnoreCase);

    private readonly CancellationTokenSource _lifetime = new();
    private readonly SemaphoreSlim _xmlWorkers = new(2, 2);
    private readonly Dictionary<string, XmlSourcePlan> _xmlPlans = new(StringComparer.Ordinal);
    private readonly Dictionary<string, XmlCacheEntry> _xmlCache = new(StringComparer.Ordinal);
    private readonly Dictionary<XtreamRequestKey, XtreamCacheEntry> _xtreamCache = new();
    private readonly object _xtreamGate = new();
    private readonly object _xmlGate = new();
    private readonly IReadOnlyList<Channel> _warmCandidates;
    private bool _started;

    public ProgramGuideService(IReadOnlyList<Channel> channels)
    {
        foreach (var channel in channels)
        {
            if (channel.Guide is not XmlTvProgramGuideRoute route)
                continue;

            foreach (var sourceUri in route.SourceUris)
            {
                var key = sourceUri.AbsoluteUri;
                if (!_xmlPlans.TryGetValue(key, out var plan))
                {
                    plan = new XmlSourcePlan(sourceUri);
                    _xmlPlans.Add(key, plan);
                }
                plan.ChannelIds.Add(route.ChannelId);
            }
        }

        _warmCandidates = channels.Where(channel => channel.Guide is XtreamProgramGuideRoute).Take(3).ToArray();
    }

    public void StartBackgroundLoads()
    {
        if (_started)
            return;
        _started = true;

        foreach (var plan in _xmlPlans.Values)
            _ = GetXmlTask(plan.Uri);

        _ = Task.Run(() => WarmXtreamAsync(_lifetime.Token));
    }

    public async Task<IReadOnlyList<ProgramListing>> GetListingsAsync(Channel channel, CancellationToken cancellationToken)
    {
        StartBackgroundLoads();
        cancellationToken.ThrowIfCancellationRequested();

        IReadOnlyList<ProgramListing> result;
        if (channel.Guide is XmlTvProgramGuideRoute xmlRoute)
            result = await GetXmlListingsAsync(xmlRoute, cancellationToken);
        else if (channel.Guide is XtreamProgramGuideRoute xtreamRoute)
            result = await GetXtreamListingsAsync(xtreamRoute, cancellationToken);
        else
            result = Array.Empty<ProgramListing>();

        return OrderAndDeduplicate(result);
    }

    private async Task<IReadOnlyList<ProgramListing>> GetXmlListingsAsync(
        XmlTvProgramGuideRoute route, CancellationToken cancellationToken)
    {
        var listings = new List<ProgramListing>();
        foreach (var sourceUri in route.SourceUris)
        {
            cancellationToken.ThrowIfCancellationRequested();
            var task = GetXmlTask(sourceUri);
            if (task is null)
                continue;

            var cache = await AwaitWithCancellationAsync(task, cancellationToken).ConfigureAwait(false);
            if (cache.ByChannel.TryGetValue(route.ChannelId, out var sourceListings))
                listings.AddRange(sourceListings);
        }
        return listings;
    }

    private async Task<IReadOnlyList<ProgramListing>> GetXtreamListingsAsync(
        XtreamProgramGuideRoute route, CancellationToken cancellationToken)
    {
        Task<IReadOnlyList<ProgramListing>> task;
        var key = new XtreamRequestKey(route.Endpoint, route.StreamId);
        lock (_xtreamGate)
        {
            if (!_xtreamCache.TryGetValue(key, out var entry) || entry.ExpiresUtc <= DateTimeOffset.UtcNow)
            {
                entry = new XtreamCacheEntry(
                    LoadXtreamSourceSafelyAsync(route.Endpoint.CreateRequestUri(route.StreamId), _lifetime.Token),
                    DateTimeOffset.UtcNow.Add(XtreamCacheDuration));
                _xtreamCache[key] = entry;
            }
            task = entry.Task;
        }
        return await AwaitWithCancellationAsync(task, cancellationToken).ConfigureAwait(false);
    }

    private Task<XmlSourceCache>? GetXmlTask(Uri sourceUri)
    {
        var key = sourceUri.AbsoluteUri;
        if (!_xmlPlans.TryGetValue(key, out var plan))
            return null;

        lock (_xmlGate)
        {
            if (_xmlCache.TryGetValue(key, out var cached) && cached.ExpiresUtc > DateTimeOffset.UtcNow)
                return cached.Task;

            var entry = new XmlCacheEntry();
            entry.Task = Task.Run(async () =>
            {
                var result = await LoadXmlSourceSafelyAsync(plan, _lifetime.Token).ConfigureAwait(false);
                entry.ExpiresUtc = DateTimeOffset.UtcNow.Add(result.Loaded ? XmlCacheDuration : XmlFailureRetry);
                return result;
            });
            _xmlCache[key] = entry;
            return entry.Task;
        }
    }

    private async Task WarmXtreamAsync(CancellationToken cancellationToken)
    {
        foreach (var channel in _warmCandidates)
        {
            if (cancellationToken.IsCancellationRequested)
                return;
            try
            {
                if (channel.Guide is XtreamProgramGuideRoute route)
                    _ = await GetXtreamListingsAsync(route, cancellationToken);
            }
            catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
            {
                return;
            }
        }
    }

    private async Task<XmlSourceCache> LoadXmlSourceSafelyAsync(XmlSourcePlan plan, CancellationToken cancellationToken)
    {
        try
        {
            await _xmlWorkers.WaitAsync(cancellationToken).ConfigureAwait(false);
            try
            {
                return await LoadXmlSourceAsync(plan, cancellationToken).ConfigureAwait(false);
            }
            finally
            {
                _xmlWorkers.Release();
            }
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            return XmlSourceCache.Empty;
        }
        catch (OperationCanceledException)
        {
            // A linked request timeout is a transient empty result, not a catalog failure.
            return XmlSourceCache.Empty;
        }
        catch (Exception ex) when (ex is HttpRequestException or IOException or InvalidDataException or XmlException or UnauthorizedAccessException)
        {
            return XmlSourceCache.Empty;
        }
    }

    private static async Task<XmlSourceCache> LoadXmlSourceAsync(XmlSourcePlan plan, CancellationToken cancellationToken)
    {
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeout.CancelAfter(RequestTimeout);
        using var handler = new HttpClientHandler
        {
            AllowAutoRedirect = false,
            AutomaticDecompression = DecompressionMethods.GZip | DecompressionMethods.Deflate
        };
        using var http = new HttpClient(handler) { Timeout = Timeout.InfiniteTimeSpan };
        using var response = await http.GetAsync(plan.Uri, HttpCompletionOption.ResponseHeadersRead, timeout.Token).ConfigureAwait(false);
        response.EnsureSuccessStatusCode();
        if (response.Content.Headers.ContentLength is > MaxTransferBytes)
            throw new InvalidDataException("Guide response is too large.");

        using var network = await response.Content.ReadAsStreamAsync().ConfigureAwait(false);
        using var cancellable = new CancellationReadStream(network, timeout.Token, leaveOpen: true);
        var prefix = await ReadPrefixAsync(cancellable, timeout.Token).ConfigureAwait(false);
        Stream payload = new PrefixReadStream(cancellable, prefix, leaveOpen: true);
        if (prefix.Length >= 2 && prefix[0] == 0x1f && prefix[1] == 0x8b)
            payload = new GZipStream(new LimitedReadStream(payload, MaxTransferBytes, leaveOpen: false), CompressionMode.Decompress);

        using (payload)
        using (var xml = new LimitedReadStream(payload, MaxXmlBytes, leaveOpen: true))
        {
            return await ParseXmlTvAsync(xml, plan.ChannelIds, timeout.Token).ConfigureAwait(false);
        }
    }

    private static async Task<XmlSourceCache> ParseXmlTvAsync(
        Stream stream, HashSet<string> neededChannelIds, CancellationToken cancellationToken)
    {
        var settings = new XmlReaderSettings
        {
            Async = true,
            DtdProcessing = DtdProcessing.Ignore,
            XmlResolver = null,
            IgnoreComments = true,
            IgnoreWhitespace = true
        };
        var byChannel = neededChannelIds.ToDictionary(
            channelId => channelId,
            _ => new List<ProgramListing>(),
            StringComparer.Ordinal);
        var now = DateTimeOffset.UtcNow;
        var earliest = now.AddHours(-12);
        var latest = now.AddHours(48);

        using var reader = XmlReader.Create(stream, settings);
        while (await reader.ReadAsync().ConfigureAwait(false))
        {
            cancellationToken.ThrowIfCancellationRequested();
            if (reader.NodeType != XmlNodeType.Element || !reader.LocalName.Equals("programme", StringComparison.OrdinalIgnoreCase))
                continue;

            var channelId = reader.GetAttribute("channel");
            if (channelId is null || !byChannel.TryGetValue(channelId, out var channelListings) ||
                !TryParseXmlTvTime(reader.GetAttribute("start"), out var startUtc) ||
                !TryParseXmlTvTime(reader.GetAttribute("stop"), out var stopUtc) ||
                stopUtc <= startUtc || stopUtc <= earliest || startUtc >= latest)
                continue;

            string? title = null;
            using (var subtree = reader.ReadSubtree())
            {
                while (await subtree.ReadAsync().ConfigureAwait(false))
                {
                    cancellationToken.ThrowIfCancellationRequested();
                    if (subtree.NodeType == XmlNodeType.Element && subtree.LocalName.Equals("title", StringComparison.OrdinalIgnoreCase))
                    {
                        title = (await subtree.ReadElementContentAsStringAsync().ConfigureAwait(false)).Trim();
                        if (title.Length > 0)
                            break;
                    }
                }
            }

            if (!string.IsNullOrWhiteSpace(title))
                channelListings.Add(new ProgramListing(title!, startUtc, stopUtc));
        }

        return new XmlSourceCache(byChannel.ToDictionary(
            pair => pair.Key,
            pair => (IReadOnlyList<ProgramListing>)OrderAndDeduplicate(pair.Value),
            StringComparer.Ordinal), Loaded: true);
    }

    private static bool TryParseXmlTvTime(string? value, out DateTimeOffset result)
    {
        result = default;
        if (string.IsNullOrWhiteSpace(value))
            return false;

        var text = value!.Trim();
        if (text.Length < 14 || !text.Take(14).All(char.IsDigit))
            return false;
        var timestamp = text.Substring(0, 14);
        var suffix = text.Substring(14).Trim();
        if (suffix.Length == 0 || suffix.Equals("Z", StringComparison.OrdinalIgnoreCase))
            return DateTimeOffset.TryParseExact(
                timestamp,
                "yyyyMMddHHmmss",
                CultureInfo.InvariantCulture,
                DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal,
                out result);

        if (suffix.Length == 5 && (suffix[0] == '+' || suffix[0] == '-') && suffix.Skip(1).All(char.IsDigit))
            suffix = suffix.Insert(3, ":");
        if (suffix.Length != 6 || (suffix[0] != '+' && suffix[0] != '-'))
            return false;
        return DateTimeOffset.TryParseExact(
            timestamp + " " + suffix,
            "yyyyMMddHHmmss zzz",
            CultureInfo.InvariantCulture,
            DateTimeStyles.None,
            out result);
    }

    private static async Task<IReadOnlyList<ProgramListing>> LoadXtreamSourceSafelyAsync(
        Uri uri, CancellationToken cancellationToken)
    {
        try
        {
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
            timeout.CancelAfter(RequestTimeout);
            using var handler = new HttpClientHandler
            {
                AllowAutoRedirect = false,
                AutomaticDecompression = DecompressionMethods.GZip | DecompressionMethods.Deflate
            };
            using var http = new HttpClient(handler) { Timeout = Timeout.InfiniteTimeSpan };
            using var response = await http.GetAsync(uri, HttpCompletionOption.ResponseHeadersRead, timeout.Token).ConfigureAwait(false);
            response.EnsureSuccessStatusCode();
            if (response.Content.Headers.ContentLength is > MaxShortEpgBytes)
                throw new InvalidDataException("Short guide response is too large.");

            using var network = await response.Content.ReadAsStreamAsync().ConfigureAwait(false);
            using var cancellable = new CancellationReadStream(network, timeout.Token, leaveOpen: true);
            using var limited = new LimitedReadStream(cancellable, MaxShortEpgBytes, leaveOpen: true);
            using var document = await JsonDocument.ParseAsync(limited, cancellationToken: timeout.Token).ConfigureAwait(false);
            return ParseXtream(document.RootElement);
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            return Array.Empty<ProgramListing>();
        }
        catch (Exception ex) when (ex is HttpRequestException or IOException or InvalidDataException or JsonException or OperationCanceledException)
        {
            return Array.Empty<ProgramListing>();
        }
    }

    private static IReadOnlyList<ProgramListing> ParseXtream(JsonElement root)
    {
        if (root.ValueKind != JsonValueKind.Object || !root.TryGetProperty("epg_listings", out var listings) ||
            listings.ValueKind != JsonValueKind.Array)
            return Array.Empty<ProgramListing>();

        var now = DateTimeOffset.UtcNow;
        var earliest = now.AddHours(-12);
        var latest = now.AddHours(48);
        var result = new List<ProgramListing>();
        foreach (var item in listings.EnumerateArray())
        {
            if (item.ValueKind != JsonValueKind.Object ||
                !TryReadTime(item, "start_timestamp", "start", out var startUtc) ||
                !TryReadTime(item, "stop_timestamp", "end", out var stopUtc) ||
                stopUtc <= startUtc || stopUtc <= earliest || startUtc >= latest ||
                !TryScalar(item, "title", out var rawTitle))
                continue;

            var title = DecodeTitle(rawTitle).Trim();
            if (title.Length > 0)
                result.Add(new ProgramListing(title, startUtc, stopUtc));
        }
        return OrderAndDeduplicate(result);
    }

    private static bool TryReadTime(
        JsonElement item, string unixProperty, string fallbackProperty, out DateTimeOffset result)
    {
        result = default;
        if (item.TryGetProperty(unixProperty, out var unix))
        {
            var parsed = unix.ValueKind == JsonValueKind.Number && unix.TryGetInt64(out var number)
                ? number
                : unix.ValueKind == JsonValueKind.String && long.TryParse(unix.GetString(), NumberStyles.Integer, CultureInfo.InvariantCulture, out number)
                    ? number
                    : long.MinValue;
            if (parsed != long.MinValue)
            {
                try
                {
                    result = DateTimeOffset.FromUnixTimeSeconds(parsed);
                    return true;
                }
                catch (ArgumentOutOfRangeException)
                {
                }
            }
        }

        if (!TryScalar(item, fallbackProperty, out var fallback) || !ExplicitOffset.IsMatch(fallback))
            return false;
        return DateTimeOffset.TryParse(
            fallback,
            CultureInfo.InvariantCulture,
            DateTimeStyles.AllowWhiteSpaces,
            out result);
    }

    private static string DecodeTitle(string value)
    {
        var compact = new string(value.Where(character => !char.IsWhiteSpace(character)).ToArray());
        if (compact.Length < 4 || compact.Any(character => !char.IsLetterOrDigit(character) && character is not '+' and not '/' and not '=' and not '-' and not '_'))
            return value;

        var normalized = compact.Replace('-', '+').Replace('_', '/');
        normalized = normalized.PadRight(normalized.Length + (4 - normalized.Length % 4) % 4, '=');
        try
        {
            var bytes = Convert.FromBase64String(normalized);
            var decoded = StrictUtf8.GetString(bytes);
            if (decoded.Length == 0 || decoded.Any(character => char.IsControl(character) && character is not '\t' and not '\r' and not '\n'))
                return value;

            var roundTrip = Convert.ToBase64String(bytes).TrimEnd('=');
            if (!roundTrip.Equals(normalized.TrimEnd('='), StringComparison.Ordinal))
                return value;
            return decoded;
        }
        catch (Exception ex) when (ex is FormatException or DecoderFallbackException)
        {
            return value;
        }
    }

    private static bool TryScalar(JsonElement item, string propertyName, out string value)
    {
        value = string.Empty;
        if (!item.TryGetProperty(propertyName, out var property))
            return false;
        value = property.ValueKind switch
        {
            JsonValueKind.String => property.GetString() ?? string.Empty,
            JsonValueKind.Number => property.GetRawText(),
            _ => string.Empty
        };
        return value.Length > 0;
    }

    private static IReadOnlyList<ProgramListing> OrderAndDeduplicate(IEnumerable<ProgramListing> listings) => listings
        .OrderBy(listing => listing.StartUtc)
        .ThenBy(listing => listing.StopUtc)
        .ThenBy(listing => listing.Title, StringComparer.CurrentCultureIgnoreCase)
        .GroupBy(listing => $"{listing.StartUtc.UtcTicks}|{listing.StopUtc.UtcTicks}|{listing.Title}", StringComparer.Ordinal)
        .Select(group => group.First())
        .ToArray();

    private static async Task<byte[]> ReadPrefixAsync(Stream stream, CancellationToken cancellationToken)
    {
        var prefix = new byte[2];
        var count = 0;
        while (count < prefix.Length)
        {
            var read = await stream.ReadAsync(prefix, count, prefix.Length - count, cancellationToken).ConfigureAwait(false);
            if (read == 0)
                break;
            count += read;
        }
        return count == prefix.Length ? prefix : prefix.Take(count).ToArray();
    }

    private static async Task<T> AwaitWithCancellationAsync<T>(Task<T> task, CancellationToken cancellationToken)
    {
        if (task.IsCompleted)
            return await task.ConfigureAwait(false);
        var canceled = new TaskCompletionSource<bool>();
        using (cancellationToken.Register(() => canceled.TrySetResult(true)))
        {
            if (task != await Task.WhenAny(task, canceled.Task).ConfigureAwait(false))
                throw new OperationCanceledException(cancellationToken);
        }
        return await task.ConfigureAwait(false);
    }

    public void Dispose()
    {
        _lifetime.Cancel();
        _lifetime.Dispose();
    }

    private sealed class XmlSourcePlan(Uri uri)
    {
        public Uri Uri { get; } = uri;
        public HashSet<string> ChannelIds { get; } = new(StringComparer.Ordinal);
    }

    private sealed record XmlSourceCache(IReadOnlyDictionary<string, IReadOnlyList<ProgramListing>> ByChannel, bool Loaded)
    {
        public static XmlSourceCache Empty { get; } = new(
            new Dictionary<string, IReadOnlyList<ProgramListing>>(StringComparer.Ordinal), Loaded: false);
    }

    private sealed class XmlCacheEntry
    {
        public Task<XmlSourceCache> Task { get; set; } = System.Threading.Tasks.Task.FromResult(XmlSourceCache.Empty);
        public DateTimeOffset ExpiresUtc { get; set; } = DateTimeOffset.MaxValue;
    }

    private sealed record XtreamCacheEntry(Task<IReadOnlyList<ProgramListing>> Task, DateTimeOffset ExpiresUtc);
    private sealed record XtreamRequestKey(XtreamProgramGuideEndpoint Endpoint, string StreamId);

    private abstract class DelegatingReadStream(Stream inner, bool leaveOpen) : Stream
    {
        protected Stream Inner { get; } = inner;
        public override bool CanRead => Inner.CanRead;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        public override void Flush() => Inner.Flush();
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
        protected override void Dispose(bool disposing)
        {
            if (disposing && !leaveOpen)
                Inner.Dispose();
            base.Dispose(disposing);
        }
    }

    private sealed class CancellationReadStream(Stream inner, CancellationToken cancellationToken, bool leaveOpen)
        : DelegatingReadStream(inner, leaveOpen)
    {
        public override int Read(byte[] buffer, int offset, int count)
        {
            cancellationToken.ThrowIfCancellationRequested();
            return Inner.Read(buffer, offset, count);
        }

        public override Task<int> ReadAsync(byte[] buffer, int offset, int count, CancellationToken ignored) =>
            Inner.ReadAsync(buffer, offset, count, cancellationToken);
    }

    private sealed class LimitedReadStream(Stream inner, long limit, bool leaveOpen) : DelegatingReadStream(inner, leaveOpen)
    {
        private long _read;

        public override int Read(byte[] buffer, int offset, int count)
        {
            EnsureRemaining();
            var allowed = (int)Math.Min(count, limit - _read);
            var result = Inner.Read(buffer, offset, allowed);
            _read += result;
            return result;
        }

        public override async Task<int> ReadAsync(byte[] buffer, int offset, int count, CancellationToken cancellationToken)
        {
            EnsureRemaining();
            var allowed = (int)Math.Min(count, limit - _read);
            var result = await Inner.ReadAsync(buffer, offset, allowed, cancellationToken);
            _read += result;
            return result;
        }

        private void EnsureRemaining()
        {
            if (_read >= limit)
                throw new InvalidDataException("Guide response exceeds its size limit.");
        }
    }

    private sealed class PrefixReadStream(Stream inner, byte[] prefix, bool leaveOpen) : DelegatingReadStream(inner, leaveOpen)
    {
        private int _offset;

        public override int Read(byte[] buffer, int offset, int count)
        {
            var copied = CopyPrefix(buffer, offset, count);
            return copied > 0 ? copied : Inner.Read(buffer, offset, count);
        }

        public override Task<int> ReadAsync(byte[] buffer, int offset, int count, CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            var copied = CopyPrefix(buffer, offset, count);
            return copied > 0 ? Task.FromResult(copied) : Inner.ReadAsync(buffer, offset, count, cancellationToken);
        }

        private int CopyPrefix(byte[] buffer, int offset, int count)
        {
            var copied = Math.Min(count, prefix.Length - _offset);
            if (copied <= 0)
                return 0;
            Array.Copy(prefix, _offset, buffer, offset, copied);
            _offset += copied;
            return copied;
        }
    }
}
