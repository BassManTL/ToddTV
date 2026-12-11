namespace ToddTV.Models;
public sealed record Channel(string Name, string Group, Uri StreamUri, string? Logo = null, string? UserAgent = null,
    string? Referrer = null, string? FavoriteIdentity = null, Uri? AlternateStreamUri = null,
    ProgramGuideRoute? Guide = null)
{
    // ListBox automation can fall back to an item's ToString(). Keep stream URLs,
    // including authenticated Xtream playback URLs, out of that accessible name.
    public override string ToString() => Name;
}

public abstract record ProgramGuideRoute;

public sealed record XmlTvProgramGuideRoute(string ChannelId, IReadOnlyList<Uri> SourceUris) : ProgramGuideRoute;

public sealed record XtreamProgramGuideRoute(XtreamProgramGuideEndpoint Endpoint, string StreamId, string? ChannelId) : ProgramGuideRoute;

/// <summary>Keeps one authenticated short-guide base route per account, never in display text.</summary>
public sealed class XtreamProgramGuideEndpoint
{
    private readonly Uri _baseUri;

    public XtreamProgramGuideEndpoint(Uri serverUri, string username, string password)
    {
        var query = $"username={Uri.EscapeDataString(username)}" +
                    $"&password={Uri.EscapeDataString(password)}" +
                    "&action=get_short_epg";
        _baseUri = new Uri(serverUri, $"player_api.php?{query}");
    }

    public Uri CreateRequestUri(string streamId, int limit = 6) =>
        new(_baseUri.AbsoluteUri + $"&stream_id={Uri.EscapeDataString(streamId)}&limit={limit}");

    public override string ToString() => "Xtream short guide endpoint";
}
