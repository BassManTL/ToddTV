using ToddTV.Models;

namespace ToddTV.Services;

public interface IPlaylistSource
{
    Task<IReadOnlyList<Channel>> LoadAsync(CancellationToken cancellationToken = default);
}

public sealed class ConfiguredPlaylistsLoadException(int sourceCount) : Exception
{
    public int SourceCount { get; } = sourceCount;
}

/// <summary>
/// Loads every source in a configuration independently.  A failed provider or M3U catalog
/// does not prevent successfully loaded sources from appearing in the shared library.
/// </summary>
public sealed class ConfiguredPlaylistsSource(PlaylistConfiguration configuration) : IPlaylistSource
{
    private readonly IReadOnlyList<IPlaylistSource> _sources = configuration.Accounts
        .Select(profile => (IPlaylistSource)new XtreamAccountSource(profile))
        .Concat(configuration.PlaylistUris.Select(uri => (IPlaylistSource)new HttpPlaylistSource(uri)))
        .ToArray();

    public int SourceCount => _sources.Count;
    public int SuccessfulSourceCount { get; private set; }

    public async Task<IReadOnlyList<Channel>> LoadAsync(CancellationToken cancellationToken = default)
    {
        if (_sources.Count == 0)
            throw new ConfiguredPlaylistsLoadException(0);

        using var workers = new SemaphoreSlim(Math.Min(4, _sources.Count));
        var loads = _sources.Select(source => LoadOneAsync(source, workers, cancellationToken)).ToArray();
        var results = await Task.WhenAll(loads);
        cancellationToken.ThrowIfCancellationRequested();

        var successful = results.Where(result => result is not null).ToArray();
        SuccessfulSourceCount = successful.Length;
        if (successful.Length == 0)
            throw new ConfiguredPlaylistsLoadException(_sources.Count);

        return successful.SelectMany(result => result!).ToArray();
    }

    private static async Task<IReadOnlyList<Channel>?> LoadOneAsync(
        IPlaylistSource source, SemaphoreSlim workers, CancellationToken cancellationToken)
    {
        try
        {
            await workers.WaitAsync(cancellationToken);
            try
            {
                var channels = await source.LoadAsync(cancellationToken);
                return channels.Count > 0 ? channels : null;
            }
            finally
            {
                workers.Release();
            }
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            throw;
        }
        catch (XtreamLoadException)
        {
            return null;
        }
        catch (Exception ex) when (ex is HttpRequestException or IOException or InvalidDataException or OperationCanceledException)
        {
            return null;
        }
    }
}

public sealed class FilePlaylistSource(string path) : IPlaylistSource
{
    public async Task<IReadOnlyList<Channel>> LoadAsync(CancellationToken cancellationToken = default)
    {
        var content = await Compatibility.ReadAllTextAsync(path, cancellationToken);
        if (PlaylistParser.IsHlsManifest(content)) throw new InvalidDataException("Local HLS media playlists are not channel catalogs.");
        return PlaylistParser.Parse(content, new Uri(Path.GetFullPath(path)));
    }
}

public sealed class HttpPlaylistSource : IPlaylistSource
{
    internal const string IptvOrgEnglishUrl = "https://iptv-org.github.io/iptv/languages/eng.m3u";
    private readonly Uri _uri;
    private readonly string? _groupPrefix;
    private readonly bool _rejectHlsManifest;

    public HttpPlaylistSource(Uri uri, string? groupPrefix = null, bool rejectHlsManifest = false)
    {
        _uri = uri;
        _groupPrefix = groupPrefix;
        _rejectHlsManifest = rejectHlsManifest;
    }

    public async Task<IReadOnlyList<Channel>> LoadAsync(CancellationToken cancellationToken = default)
    {
        using var http = new HttpClient { Timeout = TimeSpan.FromSeconds(25) };
        using var response = await http.GetAsync(_uri, cancellationToken);
        response.EnsureSuccessStatusCode();
        var content = await Compatibility.ReadHttpContentAsStringAsync(response.Content, cancellationToken);
        var effectiveUri = response.RequestMessage?.RequestUri ?? _uri;
        if (PlaylistParser.IsHlsManifest(content))
        {
            if (_rejectHlsManifest)
                throw new InvalidDataException("This address is one HLS stream, not a channel playlist.");
            return new[] { new Channel(effectiveUri.Host, "Direct stream", effectiveUri) };
        }

        var channels = PlaylistParser.Parse(content, effectiveUri);
        var groupPrefix = _groupPrefix ?? GetPlaylistName(_uri) ?? GetPlaylistName(effectiveUri);
        if (groupPrefix is null)
            return channels;

        return channels.Select(channel => channel with
        {
            Group = PrefixGroups(channel.Group, groupPrefix),
            FavoriteIdentity = FavoritesStore.IdentityFor(channel)
        }).ToArray();
    }

    private static string? GetPlaylistName(Uri address)
    {
        var path = address.AbsolutePath;
        var fileName = Uri.UnescapeDataString(path.Substring(path.LastIndexOf('/') + 1));
        var extension = Path.GetExtension(fileName);
        if (!string.Equals(extension, ".m3u", StringComparison.OrdinalIgnoreCase) &&
            !string.Equals(extension, ".m3u8", StringComparison.OrdinalIgnoreCase))
            return null;

        var name = fileName.Substring(0, fileName.Length - extension.Length).Replace(';', ' ').Trim();
        return name.Length == 0 ? null : name;
    }

    private static string PrefixGroups(string group, string name)
    {
        var groups = Compatibility.SplitAndTrim(group, ';');
        return groups.Length == 0
            ? $"{name} -- Uncategorized"
            : string.Join(";", groups.Select(item => $"{name} -- {item}"));
    }
}
