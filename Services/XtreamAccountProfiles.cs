using System.Text.Json;

namespace ToddTV.Services;

/// <summary>One validated Xtream account and the safe label used in the library.</summary>
public sealed record XtreamAccountProfile(XtreamCredentials Credentials, string Label);

/// <summary>A validated startup/import configuration containing Xtream accounts and/or remote M3U catalogs.</summary>
public sealed record PlaylistConfiguration(
    IReadOnlyList<XtreamAccountProfile> Accounts,
    IReadOnlyList<Uri> PlaylistUris)
{
    public int SourceCount => Accounts.Count + PlaylistUris.Count;
}

/// <summary>
/// Parses the intentionally small startup/import configuration without involving WPF. It
/// never exposes file values in an error so callers can safely show a generic failure message.
/// </summary>
public static class XtreamAccountProfiles
{
    private static readonly string[] ServerAliases = { "serverUrl", "server", "url", "baseUrl", "host" };
    private static readonly string[] UsernameAliases = { "username", "user", "userName" };
    private static readonly string[] PasswordAliases = { "password", "pass" };

    public static bool TryReadFile(string path, out IReadOnlyList<XtreamAccountProfile> profiles)
    {
        profiles = Array.Empty<XtreamAccountProfile>();
        if (!TryReadConfigurationFile(path, out var configuration))
            return false;
        if (configuration.Accounts.Count == 0)
            return false;
        profiles = configuration.Accounts;
        return true;
    }

    public static bool TryReadConfigurationFile(string path, out PlaylistConfiguration configuration)
    {
        configuration = null!;
        try
        {
            using var document = JsonDocument.Parse(File.ReadAllText(path));
            return TryParseConfiguration(document.RootElement, out configuration);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException)
        {
            return false;
        }
    }

    public static bool TryParse(JsonElement root, out IReadOnlyList<XtreamAccountProfile> profiles)
    {
        profiles = Array.Empty<XtreamAccountProfile>();
        if (!TryParseConfiguration(root, out var configuration))
            return false;
        if (configuration.Accounts.Count == 0)
            return false;
        profiles = configuration.Accounts;
        return true;
    }

    public static bool TryParseConfiguration(JsonElement root, out PlaylistConfiguration configuration)
    {
        configuration = null!;
        if (root.ValueKind != JsonValueKind.Object)
            return false;

        var accountsProperties = root.EnumerateObject()
            .Where(property => string.Equals(property.Name, "accounts", StringComparison.OrdinalIgnoreCase))
            .ToArray();

        var playlistsProperties = root.EnumerateObject()
            .Where(property => string.Equals(property.Name, "playlists", StringComparison.OrdinalIgnoreCase))
            .ToArray();
        IReadOnlyList<Uri> playlists = Array.Empty<Uri>();
        if (playlistsProperties.Length > 1 ||
            (playlistsProperties.Length == 1 && !TryParsePlaylists(playlistsProperties[0].Value, out playlists)))
            return false;

        if (accountsProperties.Length == 0)
        {
            if (!root.EnumerateObject().Any(property => IsCredentialProperty(property.Name)))
            {
                if (playlists.Count == 0)
                    return false;
                configuration = new PlaylistConfiguration(Array.Empty<XtreamAccountProfile>(), playlists);
                return true;
            }
            if (!TryParseAccount(root, 1, out var profile))
                return false;
            configuration = new PlaylistConfiguration(new[] { profile }, playlists);
            return true;
        }

        if (accountsProperties.Length != 1 || accountsProperties[0].Value.ValueKind != JsonValueKind.Array ||
            root.EnumerateObject().Any(property => IsCredentialProperty(property.Name)))
            return false;

        var items = accountsProperties[0].Value.EnumerateArray().ToArray();
        if (items.Length == 0)
            return false;

        var parsed = new List<XtreamAccountProfile>(items.Length);
        for (var index = 0; index < items.Length; index++)
        {
            if (!TryParseAccount(items[index], index + 1, out var account))
                return false;
            parsed.Add(account);
        }

        configuration = new PlaylistConfiguration(parsed, playlists);
        return true;
    }

    public static string? FindFirstExistingFile(string localAppDataDirectory, string applicationDirectory)
    {
        var localCandidate = Path.Combine(localAppDataDirectory, "xtream.json");
        if (File.Exists(localCandidate))
            return localCandidate;

        var portableCandidate = Path.Combine(applicationDirectory, "xtream.json");
        return File.Exists(portableCandidate) ? portableCandidate : null;
    }

    private static bool TryParseAccount(JsonElement root, int accountNumber, out XtreamAccountProfile profile)
    {
        profile = null!;
        if (root.ValueKind != JsonValueKind.Object ||
            !TryReadOne(root, ServerAliases, out var server) ||
            !TryReadOne(root, UsernameAliases, out var username) ||
            !TryReadOne(root, PasswordAliases, out var password) ||
            !XtreamCredentials.TryCreate(server, username, password, out var credentials) || credentials is null ||
            !TryReadOptionalLabel(root, out var label))
            return false;

        profile = new XtreamAccountProfile(credentials, label ?? $"Account {accountNumber}");
        return true;
    }

    private static bool TryReadOptionalLabel(JsonElement root, out string? label)
    {
        label = null;
        var names = root.EnumerateObject()
            .Where(property => string.Equals(property.Name, "name", StringComparison.OrdinalIgnoreCase))
            .ToArray();
        if (names.Length == 0)
            return true;
        if (names.Length != 1 || names[0].Value.ValueKind != JsonValueKind.String)
            return false;

        var value = names[0].Value.GetString()?.Trim();
        if (string.IsNullOrWhiteSpace(value))
            return false;
        // Groups use semicolons as separators.  Do not let a profile label create groups.
        label = value!.Replace(';', ' ');
        return true;
    }

    private static bool TryParsePlaylists(JsonElement value, out IReadOnlyList<Uri> playlists)
    {
        playlists = Array.Empty<Uri>();
        if (value.ValueKind != JsonValueKind.Array)
            return false;

        var items = value.EnumerateArray().ToArray();
        if (items.Length == 0)
            return false;

        var parsed = new List<Uri>(items.Length);
        foreach (var item in items)
        {
            if (item.ValueKind != JsonValueKind.String ||
                !Uri.TryCreate(item.GetString(), UriKind.Absolute, out var uri) ||
                (uri.Scheme != Uri.UriSchemeHttp && uri.Scheme != Uri.UriSchemeHttps) ||
                string.IsNullOrWhiteSpace(uri.Host) || !string.IsNullOrEmpty(uri.UserInfo))
                return false;
            parsed.Add(uri);
        }

        playlists = parsed;
        return true;
    }

    private static bool TryReadOne(JsonElement root, string[] aliases, out string value)
    {
        value = string.Empty;
        var matches = new List<string>();
        foreach (var property in root.EnumerateObject())
        {
            if (!aliases.Contains(property.Name, StringComparer.OrdinalIgnoreCase))
                continue;
            if (property.Value.ValueKind != JsonValueKind.String || string.IsNullOrWhiteSpace(property.Value.GetString()))
                return false;
            matches.Add(property.Value.GetString()!);
        }

        if (matches.Count == 0 || matches.Distinct(StringComparer.Ordinal).Skip(1).Any())
            return false;
        value = matches[0];
        return true;
    }

    private static bool IsCredentialProperty(string name) =>
        ServerAliases.Contains(name, StringComparer.OrdinalIgnoreCase) ||
        UsernameAliases.Contains(name, StringComparer.OrdinalIgnoreCase) ||
        PasswordAliases.Contains(name, StringComparer.OrdinalIgnoreCase);
}
