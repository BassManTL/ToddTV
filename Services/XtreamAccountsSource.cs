using ToddTV.Models;

namespace ToddTV.Services;

public sealed class XtreamAccountsLoadException(int accountCount) : Exception
{
    public int AccountCount { get; } = accountCount;
}

/// <summary>Loads independent Xtream profiles as one atomic playlist result.</summary>
public sealed class XtreamAccountsSource(IReadOnlyList<XtreamAccountProfile> profiles) : IPlaylistSource
{
    private readonly IReadOnlyList<XtreamAccountProfile> _profiles = profiles;

    public int AccountCount => _profiles.Count;
    public int SuccessfulAccountCount { get; private set; }

    public async Task<IReadOnlyList<Channel>> LoadAsync(CancellationToken cancellationToken = default)
    {
        if (_profiles.Count == 0)
            throw new XtreamAccountsLoadException(0);

        // Each profile has its own request state.  Starting this small, user-supplied list
        // together avoids one slow provider blocking the others; cancellation remains shared.
        using var workers = new SemaphoreSlim(Math.Min(4, _profiles.Count));
        var loads = _profiles.Select(profile => LoadOneAsync(profile, workers, cancellationToken)).ToArray();
        var results = await Task.WhenAll(loads);
        cancellationToken.ThrowIfCancellationRequested();

        var successful = results.Where(result => result.Channels is not null).ToArray();
        SuccessfulAccountCount = successful.Length;
        if (successful.Length == 0)
            throw new XtreamAccountsLoadException(_profiles.Count);

        return successful.SelectMany(result => result.Channels!).ToArray();
    }

    private static async Task<AccountLoadResult> LoadOneAsync(
        XtreamAccountProfile profile, SemaphoreSlim workers, CancellationToken cancellationToken)
    {
        try
        {
            await workers.WaitAsync(cancellationToken);
            IReadOnlyList<Channel> entries;
            try
            {
                entries = await new XtreamAccountSource(profile).LoadAsync(cancellationToken);
            }
            finally
            {
                workers.Release();
            }
            return new AccountLoadResult(entries);
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            throw;
        }
        catch (XtreamLoadException)
        {
            return new AccountLoadResult(null);
        }
        catch (Exception ex) when (ex is HttpRequestException or IOException or InvalidDataException)
        {
            return new AccountLoadResult(null);
        }
    }

    private sealed record AccountLoadResult(IReadOnlyList<Channel>? Channels);
}

/// <summary>Loads one Xtream profile while retaining its profile prefix in group names.</summary>
internal sealed class XtreamAccountSource(XtreamAccountProfile profile) : IPlaylistSource
{
    public async Task<IReadOnlyList<Channel>> LoadAsync(CancellationToken cancellationToken = default)
    {
        var entries = await new XtreamCodesSource(profile.Credentials).LoadAsync(cancellationToken);
        var prefix = profile.Label.Replace(';', ' ').Trim();
        return entries.Select(channel => channel with
        {
            Group = $"{prefix} — {channel.Group.Replace(';', ' ')}"
        }).ToArray();
    }
}
