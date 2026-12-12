using ToddTV.Models;

namespace ToddTV.Services;

public sealed class ManagedPlaylistsLoadException(int sourceCount) : Exception
{
    public int SourceCount { get; } = sourceCount;
}

/// <summary>Loads enabled managed sources independently and can reuse a just-tested catalog.</summary>
public sealed class ManagedPlaylistsSource(
    ManagedPlaylistSnapshot snapshot,
    IReadOnlyDictionary<Guid, IReadOnlyList<Channel>>? preloaded = null,
    IReadOnlyDictionary<Guid, IReadOnlyList<Channel>>? fallback = null) : IPlaylistSource
{
    private readonly ManagedPlaylistEntry[] _entries = snapshot.Sources.Where(source => source.Enabled).OrderBy(source => source.Order).ToArray();
    private readonly IReadOnlyDictionary<Guid, IReadOnlyList<Channel>> _preloaded = preloaded ??
        new Dictionary<Guid, IReadOnlyList<Channel>>();
    private readonly IReadOnlyDictionary<Guid, IReadOnlyList<Channel>> _fallback = fallback ??
        new Dictionary<Guid, IReadOnlyList<Channel>>();

    public IReadOnlyDictionary<Guid, IReadOnlyList<Channel>> Catalogs { get; private set; } =
        new Dictionary<Guid, IReadOnlyList<Channel>>();

    public int SourceCount => _entries.Length;
    public int SuccessfulSourceCount { get; private set; }

    public async Task<IReadOnlyList<Channel>> LoadAsync(CancellationToken cancellationToken = default)
    {
        if (_entries.Length == 0)
            throw new ManagedPlaylistsLoadException(0);

        using var workers = new SemaphoreSlim(Math.Min(4, _entries.Length));
        var loads = _entries.Select(entry => LoadOneAsync(entry, workers, cancellationToken)).ToArray();
        var results = await Task.WhenAll(loads);
        cancellationToken.ThrowIfCancellationRequested();
        var successful = results.Where(result => result.Channels is not null).ToArray();
        SuccessfulSourceCount = successful.Length;
        if (successful.Length == 0)
            throw new ManagedPlaylistsLoadException(_entries.Length);
        Catalogs = successful.ToDictionary(result => result.Id, result => result.Channels!);
        return successful.SelectMany(result => result.Channels!).ToArray();
    }

    public static async Task<IReadOnlyList<Channel>> LoadEntryAsync(ManagedPlaylistEntry entry, CancellationToken cancellationToken)
    {
        IPlaylistSource source = entry.Connection.Kind switch
        {
            ManagedPlaylistKind.RemoteM3U => new HttpPlaylistSource(
                new Uri(entry.Connection.Location),
                entry.Presentation == ManagedPlaylistPresentation.LegacyM3uAuto ? null : entry.GroupPrefix,
                rejectHlsManifest: true),
            ManagedPlaylistKind.LocalM3U => new FilePlaylistSource(entry.Connection.Location),
            ManagedPlaylistKind.Xtream when XtreamCredentials.TryCreate(
                entry.Connection.Location, entry.Connection.Username, entry.Connection.Password, out var credentials) && credentials is not null
                => entry.Presentation == ManagedPlaylistPresentation.LegacyXtreamUnprefixed
                    ? new XtreamCodesSource(credentials)
                    : new XtreamAccountSource(new XtreamAccountProfile(credentials, entry.GroupPrefix)),
            _ => throw new InvalidDataException()
        };

        var channels = await source.LoadAsync(cancellationToken);
        if (entry.Connection.Kind == ManagedPlaylistKind.LocalM3U && entry.Presentation != ManagedPlaylistPresentation.LegacyM3uAuto)
            channels = PrefixM3u(channels, entry.GroupPrefix);
        return channels;
    }

    private async Task<SourceLoadResult> LoadOneAsync(
        ManagedPlaylistEntry entry, SemaphoreSlim workers, CancellationToken cancellationToken)
    {
        if (_preloaded.TryGetValue(entry.Id, out var cached) && cached.Count > 0)
            return new SourceLoadResult(entry.Id, cached);
        try
        {
            await workers.WaitAsync(cancellationToken);
            try
            {
                var channels = await LoadEntryAsync(entry, cancellationToken);
                if (channels.Count > 0)
                    return new SourceLoadResult(entry.Id, channels);
                return new SourceLoadResult(entry.Id,
                    _fallback.TryGetValue(entry.Id, out var previous) && previous.Count > 0 ? previous : null);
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
        catch (Exception ex) when (ex is XtreamLoadException or HttpRequestException or IOException or InvalidDataException or UnauthorizedAccessException or OperationCanceledException)
        {
            return new SourceLoadResult(entry.Id,
                _fallback.TryGetValue(entry.Id, out var previous) && previous.Count > 0 ? previous : null);
        }
    }

    private static IReadOnlyList<Channel> PrefixM3u(IReadOnlyList<Channel> channels, string name) => channels.Select(channel => channel with
    {
        FavoriteIdentity = FavoritesStore.IdentityFor(channel),
        Group = PrefixGroups(channel.Group, name)
    }).ToArray();

    private static string PrefixGroups(string group, string name)
    {
        var groups = Compatibility.SplitAndTrim(group, ';');
        return groups.Length == 0
            ? $"{name} -- Uncategorized"
            : string.Join(";", groups.Select(item => $"{name} -- {item}"));
    }

    private sealed record SourceLoadResult(Guid Id, IReadOnlyList<Channel>? Channels);
}
