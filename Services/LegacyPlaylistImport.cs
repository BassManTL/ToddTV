namespace ToddTV.Services;

/// <summary>Converts the already-validated legacy configuration without changing its source file.</summary>
public static class LegacyPlaylistImport
{
    public static IReadOnlyList<ManagedPlaylistEntry> CreateEntries(PlaylistConfiguration configuration)
    {
        var result = new List<ManagedPlaylistEntry>();
        var unprefixedXtream = configuration.Accounts.Count == 1 && configuration.PlaylistUris.Count == 0;
        foreach (var account in configuration.Accounts)
        {
            result.Add(new ManagedPlaylistEntry(
                Guid.NewGuid(), account.Label, account.Label,
                unprefixedXtream ? ManagedPlaylistPresentation.LegacyXtreamUnprefixed : ManagedPlaylistPresentation.Prefixed,
                true, result.Count,
                new ManagedPlaylistConnection(ManagedPlaylistKind.Xtream, account.Credentials.ServerUri.AbsoluteUri,
                    account.Credentials.Username, account.Credentials.Password)));
        }

        foreach (var uri in configuration.PlaylistUris)
        {
            // Preserve HttpPlaylistSource's URL-derived presentation at load time without
            // copying a potentially private URL basename into plaintext metadata.
            result.Add(new ManagedPlaylistEntry(
                Guid.NewGuid(), uri.Host, uri.Host, ManagedPlaylistPresentation.LegacyM3uAuto,
                true, result.Count, new ManagedPlaylistConnection(ManagedPlaylistKind.RemoteM3U, uri.AbsoluteUri)));
        }
        return result;
    }
}
