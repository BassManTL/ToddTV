using System.Text.RegularExpressions;
using ToddTV.Models;

namespace ToddTV.Services;

public static class PlaylistParser
{
    private static readonly Regex Attributes = new(
        "(?<key>[A-Za-z0-9_-]+)\\s*=\\s*(?:\"(?<value>[^\"]*)\"|'(?<value>[^']*)')",
        RegexOptions.Compiled);

    public static IReadOnlyList<Channel> Parse(string content, Uri? baseUri = null)
    {
        if (Compatibility.Contains(content, "<html", StringComparison.OrdinalIgnoreCase) || Compatibility.Contains(content, "<!doctype html", StringComparison.OrdinalIgnoreCase)) throw new InvalidDataException("The response was not a playlist.");
        var relativeAllowed = Compatibility.Contains(content, "#EXTM3U", StringComparison.OrdinalIgnoreCase) || Compatibility.Contains(content, "#EXTINF:", StringComparison.OrdinalIgnoreCase);
        var guideUris = DeclaredGuideUris(content);
        var result = new List<Channel>(); string? name = null, logo = null, userAgent = null, referrer = null, guideId = null; var group = "Uncategorized";
        foreach (var raw in content.Replace("\r", "").Split('\n'))
        {
            var line = raw.Trim(); if (line.Length == 0) continue;
            if (line.StartsWith("#EXTINF:", StringComparison.OrdinalIgnoreCase)) { var comma = TitleComma(line); name = comma < 0 ? null : line.Substring(comma + 1).Trim(); var attrs = comma < 0 ? line : line.Substring(0, comma); group = Attribute(attrs, "group-title") ?? "Uncategorized"; logo = Attribute(attrs, "tvg-logo"); guideId = Attribute(attrs, "tvg-id"); continue; }
            if (line.StartsWith("#EXTVLCOPT:http-user-agent=", StringComparison.OrdinalIgnoreCase)) { userAgent = Header(line); continue; }
            if (line.StartsWith("#EXTVLCOPT:http-referrer=", StringComparison.OrdinalIgnoreCase)) { referrer = Header(line); continue; }
            if (line.StartsWith("#", StringComparison.Ordinal)) continue;
            Uri? uri = Uri.TryCreate(line, UriKind.Absolute, out var absolute) ? absolute : relativeAllowed && Uri.TryCreate(baseUri, line, out var resolved) ? resolved : null;
            if (uri is not null && (uri.Scheme == Uri.UriSchemeHttp || uri.Scheme == Uri.UriSchemeHttps))
            {
                var guide = !string.IsNullOrWhiteSpace(guideId) && guideUris.Count > 0
                    ? new XmlTvProgramGuideRoute(guideId!.Trim(), guideUris)
                    : null;
                result.Add(new(name ?? Friendly(uri), group, uri, logo, userAgent, referrer, Guide: guide));
            }
            name = null; logo = null; userAgent = null; referrer = null; guideId = null; group = "Uncategorized";
        }
        return result;
    }

    public static bool IsHlsManifest(string text) => Compatibility.Contains(text, "#EXT-X-STREAM-INF", StringComparison.OrdinalIgnoreCase) || Compatibility.Contains(text, "#EXT-X-TARGETDURATION", StringComparison.OrdinalIgnoreCase);
    private static string? Attribute(string text, string key) => Attributes.Matches(text).Cast<Match>().FirstOrDefault(m => m.Groups["key"].Value.Equals(key, StringComparison.OrdinalIgnoreCase))?.Groups["value"].Value;
    private static IReadOnlyList<Uri> DeclaredGuideUris(string content)
    {
        var result = new List<Uri>();
        foreach (var raw in content.Replace("\r", "").Split('\n'))
        {
            var line = raw.Trim();
            if (!line.StartsWith("#EXTM3U", StringComparison.OrdinalIgnoreCase))
                continue;

            foreach (Match match in Attributes.Matches(line))
            {
                var key = match.Groups["key"].Value;
                if (!key.Equals("x-tvg-url", StringComparison.OrdinalIgnoreCase) &&
                    !key.Equals("url-tvg", StringComparison.OrdinalIgnoreCase))
                    continue;

                foreach (var candidate in match.Groups["value"].Value.Split(','))
                {
                    if (Uri.TryCreate(candidate.Trim(), UriKind.Absolute, out var uri) && uri is not null &&
                        (uri.Scheme == Uri.UriSchemeHttp || uri.Scheme == Uri.UriSchemeHttps) &&
                        !result.Any(existing => existing.Equals(uri)))
                        result.Add(uri);
                }
            }
        }
        return result;
    }
    private static int TitleComma(string text) { var quoted = false; for (var i = 0; i < text.Length; i++) { if (text[i] == '\"') quoted = !quoted; else if (text[i] == ',' && !quoted) return i; } return -1; }
    private static string Friendly(Uri uri) => uri.Segments.LastOrDefault()?.Trim('/') is { Length: > 0 } segment ? Uri.UnescapeDataString(segment) : uri.Host;
    private static string? Header(string line) { var value = line.Substring(line.IndexOf('=') + 1).Trim(); return value.IndexOfAny(new[] { '\r', '\n' }) >= 0 ? null : value; }
}
