using System.Text.Json;
using ToddTV.Models;

namespace ToddTV.Services;

public sealed class XtreamCredentials
{
    private XtreamCredentials(Uri serverUri, string username, string password)
    {
        ServerUri = serverUri;
        Username = username;
        Password = password;
    }

    public Uri ServerUri { get; }
    public string Username { get; }
    public string Password { get; }

    public static bool TryCreate(string? serverUrl, string? username, string? password, out XtreamCredentials? credentials)
    {
        credentials = null;
        if (string.IsNullOrWhiteSpace(serverUrl) || string.IsNullOrWhiteSpace(username) || string.IsNullOrWhiteSpace(password))
            return false;
        if (!Uri.TryCreate(serverUrl!.Trim(), UriKind.Absolute, out var uri) || uri is null)
            return false;
        if (uri.Scheme is not ("http" or "https") ||
            string.IsNullOrWhiteSpace(uri.Host) || !string.IsNullOrEmpty(uri.UserInfo) || !string.IsNullOrEmpty(uri.Query) ||
            !string.IsNullOrEmpty(uri.Fragment))
            return false;

        var path = uri.AbsolutePath.TrimEnd('/');
        if (path.EndsWith("/player_api.php", StringComparison.OrdinalIgnoreCase))
            path = path.Substring(0, path.Length - "/player_api.php".Length);
        else if (path.Equals("player_api.php", StringComparison.OrdinalIgnoreCase))
            path = string.Empty;

        var baseAddress = uri.GetComponents(UriComponents.SchemeAndServer, UriFormat.UriEscaped) +
                          (string.IsNullOrEmpty(path) ? "/" : path + "/");
        if (!Uri.TryCreate(baseAddress, UriKind.Absolute, out var normalized))
            return false;

        credentials = new XtreamCredentials(normalized!, username!.Trim(), password!);
        return true;
    }
}

public enum XtreamLoadFailure
{
    Connection,
    CredentialsRejected,
    ServerInvalid,
    Empty
}

public sealed class XtreamLoadException(XtreamLoadFailure reason) : Exception
{
    public XtreamLoadFailure Reason { get; } = reason;
}

public sealed class XtreamCodesSource(XtreamCredentials credentials) : IPlaylistSource
{
    private const string Uncategorized = "Uncategorized";
    private readonly XtreamCredentials _credentials = credentials;
    private readonly XtreamProgramGuideEndpoint _guideEndpoint = new(
        credentials.ServerUri, credentials.Username, credentials.Password);

    public async Task<IReadOnlyList<Channel>> LoadAsync(CancellationToken cancellationToken = default)
    {
        JsonDocument account;
        try
        {
            account = await GetJsonAsync(null, cancellationToken);
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            throw;
        }
        catch (OperationCanceledException)
        {
            throw new XtreamLoadException(XtreamLoadFailure.Connection);
        }
        catch (HttpRequestException)
        {
            throw new XtreamLoadException(XtreamLoadFailure.Connection);
        }
        catch (JsonException)
        {
            throw new XtreamLoadException(XtreamLoadFailure.ServerInvalid);
        }

        OutputSelection output;
        using (account)
        {
            ValidateAccount(account.RootElement);
            output = SelectOutput(account.RootElement);
        }

        Dictionary<string, string> categories;
        try
        {
            categories = await LoadCategoriesAsync(cancellationToken);
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            throw;
        }
        catch (OperationCanceledException)
        {
            categories = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        }
        catch (Exception ex) when (ex is HttpRequestException or JsonException or InvalidDataException)
        {
            // Some providers omit or restrict categories. A valid stream list is still useful.
            categories = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        }

        JsonDocument streams;
        try
        {
            streams = await GetJsonAsync("get_live_streams", cancellationToken);
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            throw;
        }
        catch (OperationCanceledException)
        {
            throw new XtreamLoadException(XtreamLoadFailure.Connection);
        }
        catch (HttpRequestException)
        {
            throw new XtreamLoadException(XtreamLoadFailure.Connection);
        }
        catch (JsonException)
        {
            throw new XtreamLoadException(XtreamLoadFailure.ServerInvalid);
        }

        using (streams)
        {
            if (streams.RootElement.ValueKind != JsonValueKind.Array)
                throw new XtreamLoadException(XtreamLoadFailure.ServerInvalid);

            var channels = new List<Channel>();
            foreach (var stream in streams.RootElement.EnumerateArray())
            {
                if (stream.ValueKind != JsonValueKind.Object || !TryScalar(stream, "stream_id", out var streamId))
                    continue;

                var name = TryScalar(stream, "name", out var streamName) ? streamName : $"Live channel {streamId}";
                var group = TryScalar(stream, "category_id", out var categoryId) && categories.TryGetValue(categoryId, out var categoryName)
                    ? categoryName
                    : Uncategorized;
                var guideChannelId = TryScalar(stream, "epg_channel_id", out var epgChannelId) ? epgChannelId : null;
                channels.Add(new Channel(
                    name,
                    group,
                    PlaybackUri(streamId, output.PrimaryFormat),
                    FavoriteIdentity: FavoriteIdentity(streamId),
                    AlternateStreamUri: output.OfferDirectTsFallback ? PlaybackUri(streamId, "ts") : null,
                    Guide: new XtreamProgramGuideRoute(_guideEndpoint, streamId, guideChannelId)));
            }

            if (channels.Count == 0)
                throw new XtreamLoadException(XtreamLoadFailure.Empty);
            return channels;
        }
    }

    private async Task<Dictionary<string, string>> LoadCategoriesAsync(CancellationToken cancellationToken)
    {
        using var document = await GetJsonAsync("get_live_categories", cancellationToken);
        if (document.RootElement.ValueKind != JsonValueKind.Array)
            throw new InvalidDataException();

        var categories = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var category in document.RootElement.EnumerateArray())
        {
            if (category.ValueKind == JsonValueKind.Object && TryScalar(category, "category_id", out var id) &&
                TryScalar(category, "category_name", out var name) && !string.IsNullOrWhiteSpace(name))
                categories[id] = name;
        }
        return categories;
    }

    private async Task<JsonDocument> GetJsonAsync(string? action, CancellationToken cancellationToken)
    {
        using var handler = new HttpClientHandler { AllowAutoRedirect = false };
        using var http = new HttpClient(handler) { Timeout = TimeSpan.FromSeconds(25) };
        using var response = await http.GetAsync(ApiUri(action), cancellationToken);
        if (action != "get_live_categories" &&
            response.StatusCode is System.Net.HttpStatusCode.Unauthorized or System.Net.HttpStatusCode.Forbidden)
            throw new XtreamLoadException(XtreamLoadFailure.CredentialsRejected);
        response.EnsureSuccessStatusCode();
        var json = await Compatibility.ReadHttpContentAsStringAsync(response.Content, cancellationToken);
        return JsonDocument.Parse(json);
    }

    private Uri ApiUri(string? action)
    {
        var query = $"username={Uri.EscapeDataString(_credentials.Username)}&password={Uri.EscapeDataString(_credentials.Password)}";
        if (!string.IsNullOrEmpty(action))
            query += $"&action={Uri.EscapeDataString(action)}";
        return new Uri(_credentials.ServerUri, $"player_api.php?{query}");
    }

    private Uri PlaybackUri(string streamId, string format) => new(
        _credentials.ServerUri,
        $"live/{Uri.EscapeDataString(_credentials.Username)}/{Uri.EscapeDataString(_credentials.Password)}/{Uri.EscapeDataString(streamId)}.{format}");

    private string FavoriteIdentity(string streamId)
    {
        var server = _credentials.ServerUri.GetComponents(UriComponents.SchemeAndServer, UriFormat.UriEscaped) +
                     _credentials.ServerUri.AbsolutePath.TrimEnd('/');
        return $"xtream|{server}|{streamId}";
    }

    private static void ValidateAccount(JsonElement root)
    {
        if (root.ValueKind != JsonValueKind.Object || !root.TryGetProperty("user_info", out var userInfo) ||
            userInfo.ValueKind != JsonValueKind.Object || !userInfo.TryGetProperty("auth", out var auth))
            throw new XtreamLoadException(XtreamLoadFailure.ServerInvalid);

        if (!IsAuthenticated(auth) || (userInfo.TryGetProperty("status", out var status) && IsKnownInactive(status)))
            throw new XtreamLoadException(XtreamLoadFailure.CredentialsRejected);
    }

    private static bool IsAuthenticated(JsonElement value) => value.ValueKind switch
    {
        JsonValueKind.True => true,
        JsonValueKind.False => false,
        JsonValueKind.Number when value.TryGetInt64(out var integer) => integer != 0,
        JsonValueKind.Number when value.TryGetDouble(out var number) => number != 0,
        JsonValueKind.String => value.GetString()?.Trim().ToLowerInvariant() is "1" or "true" or "yes" or "active" or "enabled",
        _ => false
    };

    private static bool IsKnownInactive(JsonElement value)
    {
        if (!TryScalar(value, out var status))
            return false;
        return status.Trim().ToLowerInvariant() is "banned" or "disabled" or "expired" or "inactive" or "suspended" or "not active" or "trial expired";
    }

    private static OutputSelection SelectOutput(JsonElement account)
    {
        if (account.ValueKind == JsonValueKind.Object && account.TryGetProperty("user_info", out var userInfo) &&
            userInfo.ValueKind == JsonValueKind.Object && userInfo.TryGetProperty("allowed_output_formats", out var formats) &&
            formats.ValueKind == JsonValueKind.Array)
        {
            var values = formats.EnumerateArray()
                .Where(item => item.ValueKind == JsonValueKind.String)
                .Select(item => item.GetString()?.Trim())
                .Where(item => !string.IsNullOrWhiteSpace(item))
                .Select(item => item!)
                .ToArray();
            var hasHls = values.Contains("m3u8", StringComparer.OrdinalIgnoreCase);
            if (hasHls)
            {
                var hasTs = values.Contains("ts", StringComparer.OrdinalIgnoreCase);
                return new OutputSelection("m3u8", hasTs);
            }
        }

        // Existing behavior uses direct TS when the provider omits or does not clearly
        // advertise HLS. There is no alternate URI in that case because TS is primary.
        return new OutputSelection("ts", false);
    }

    private readonly record struct OutputSelection(string PrimaryFormat, bool OfferDirectTsFallback);

    private static bool TryScalar(JsonElement objectValue, string propertyName, out string value)
    {
        value = string.Empty;
        return objectValue.ValueKind == JsonValueKind.Object && objectValue.TryGetProperty(propertyName, out var property) &&
               TryScalar(property, out value);
    }

    private static bool TryScalar(JsonElement valueElement, out string value)
    {
        value = valueElement.ValueKind switch
        {
            JsonValueKind.String => valueElement.GetString() ?? string.Empty,
            JsonValueKind.Number => valueElement.GetRawText(),
            JsonValueKind.True => "true",
            JsonValueKind.False => "false",
            _ => string.Empty
        };
        return !string.IsNullOrWhiteSpace(value);
    }
}
