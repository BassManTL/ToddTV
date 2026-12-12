using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace ToddTV.Services;

public enum ManagedPlaylistKind
{
    RemoteM3U,
    LocalM3U,
    Xtream
}

public enum ManagedPlaylistPresentation
{
    Prefixed,
    LegacyM3uAuto,
    LegacyXtreamUnprefixed
}

public sealed record ManagedPlaylistConnection(
    ManagedPlaylistKind Kind,
    string Location,
    string? Username = null,
    string? Password = null)
{
    public override string ToString() => $"{Kind} connection";
}

public sealed record ManagedPlaylistEntry(
    Guid Id,
    string Name,
    string GroupPrefix,
    ManagedPlaylistPresentation Presentation,
    bool Enabled,
    int Order,
    ManagedPlaylistConnection Connection)
{
    public override string ToString() => $"{Name} ({Connection.Kind})";
}

public sealed record ManagedPlaylistSnapshot(
    string Revision,
    IReadOnlyList<ManagedPlaylistEntry> Sources)
{
    public static ManagedPlaylistSnapshot Empty { get; } = new(Guid.NewGuid().ToString("N"), Array.Empty<ManagedPlaylistEntry>());
}

public enum ManagedPlaylistReadState
{
    Missing,
    Loaded,
    Unreadable
}

public sealed record ManagedPlaylistReadResult(ManagedPlaylistReadState State, ManagedPlaylistSnapshot? Snapshot);

public sealed class ManagedPlaylistConflictException : Exception;

/// <summary>
/// Stores safe source metadata in JSON and protects every connection value (including local
/// paths and M3U URLs) with Windows DPAPI for the current user.
/// </summary>
public sealed class ManagedPlaylistStore
{
    private const string MutexName = "Local\\ToddTV.Playlists.2026";
    private static readonly byte[] Entropy = Encoding.UTF8.GetBytes("ToddTV managed playlists v1");
    private readonly string _path;

    public ManagedPlaylistStore(string? path = null)
    {
        _path = path ?? System.IO.Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "ToddTV", "playlists.json");
    }

    public string Path => _path;

    public ManagedPlaylistReadResult Read()
    {
        if (!File.Exists(_path))
            return new ManagedPlaylistReadResult(ManagedPlaylistReadState.Missing, null);

        try
        {
            using var document = JsonDocument.Parse(File.ReadAllText(_path));
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object ||
                !root.TryGetProperty("version", out var version) || version.GetInt32() != 1 ||
                !root.TryGetProperty("revision", out var revisionValue) || revisionValue.ValueKind != JsonValueKind.String ||
                !root.TryGetProperty("sources", out var sourcesValue) || sourcesValue.ValueKind != JsonValueKind.Array)
                return Unreadable();

            var revision = revisionValue.GetString();
            if (string.IsNullOrWhiteSpace(revision))
                return Unreadable();

            var sources = new List<ManagedPlaylistEntry>();
            foreach (var value in sourcesValue.EnumerateArray())
            {
                if (value.ValueKind != JsonValueKind.Object ||
                    !value.TryGetProperty("id", out var idValue) || !Guid.TryParse(idValue.GetString(), out var id) ||
                    !value.TryGetProperty("name", out var nameValue) || nameValue.ValueKind != JsonValueKind.String ||
                    !value.TryGetProperty("presentation", out var presentationValue) || presentationValue.ValueKind != JsonValueKind.String ||
                    !Enum.TryParse(presentationValue.GetString(), ignoreCase: false, out ManagedPlaylistPresentation presentation) ||
                    !value.TryGetProperty("enabled", out var enabledValue) || enabledValue.ValueKind is not (JsonValueKind.True or JsonValueKind.False) ||
                    !value.TryGetProperty("order", out var orderValue) || !orderValue.TryGetInt32(out var order) ||
                    !value.TryGetProperty("type", out var typeValue) || typeValue.ValueKind != JsonValueKind.String ||
                    !Enum.TryParse(typeValue.GetString(), ignoreCase: false, out ManagedPlaylistKind kind) ||
                    !value.TryGetProperty("protected", out var protectedValue) || protectedValue.ValueKind != JsonValueKind.String)
                    return Unreadable();

                var name = NormalizeName(nameValue.GetString());
                if (name is null || sources.Any(source => source.Id == id))
                    return Unreadable();

                var secret = Unprotect(protectedValue.GetString()!, kind);
                var prefix = NormalizeName(secret.GroupPrefix);
                if (prefix is null || !IsValid(secret.Connection) || !IsValidPresentation(kind, presentation))
                    return Unreadable();
                sources.Add(new ManagedPlaylistEntry(id, name, prefix, presentation, enabledValue.GetBoolean(), order, secret.Connection));
            }

            return new ManagedPlaylistReadResult(
                ManagedPlaylistReadState.Loaded,
                new ManagedPlaylistSnapshot(revision!, sources.OrderBy(source => source.Order).ToArray()));
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or FormatException or
                                   CryptographicException or InvalidOperationException)
        {
            return Unreadable();
        }
    }

    public ManagedPlaylistSnapshot Save(ManagedPlaylistSnapshot snapshot, string? expectedRevision)
    {
        using var mutex = new Mutex(false, MutexName);
        var held = false;
        try
        {
            try
            {
                held = mutex.WaitOne(TimeSpan.FromSeconds(5));
            }
            catch (AbandonedMutexException)
            {
                held = true;
            }
            if (!held)
                throw new IOException("The playlist settings file is busy.");

            var current = Read();
            if (current.State == ManagedPlaylistReadState.Unreadable)
                throw new InvalidDataException("The playlist settings file cannot be read.");
            var currentRevision = current.Snapshot?.Revision;
            if (!string.Equals(currentRevision, expectedRevision, StringComparison.Ordinal))
                throw new ManagedPlaylistConflictException();

            var normalized = snapshot.Sources
                .OrderBy(source => source.Order)
                .Select((source, index) => source with
                {
                    Name = NormalizeName(source.Name) ?? throw new InvalidDataException("A playlist name is required."),
                    GroupPrefix = NormalizeName(source.GroupPrefix) ?? throw new InvalidDataException("A playlist group prefix is required."),
                    Order = index
                })
                .ToArray();
            if (normalized.Select(source => source.Id).Distinct().Count() != normalized.Length ||
                normalized.Any(source => !IsValid(source.Connection) || !IsValidPresentation(source.Connection.Kind, source.Presentation)))
                throw new InvalidDataException("Playlist settings are invalid.");

            var next = new ManagedPlaylistSnapshot(Guid.NewGuid().ToString("N"), normalized);
            WriteAtomically(next);
            return next;
        }
        finally
        {
            if (held)
                mutex.ReleaseMutex();
        }
    }

    public static string DedupeKey(ManagedPlaylistConnection connection)
    {
        if (connection.Kind == ManagedPlaylistKind.Xtream &&
            XtreamCredentials.TryCreate(connection.Location, connection.Username, connection.Password, out var credentials) && credentials is not null)
        {
            return "x|" + NormalizeServer(credentials.ServerUri) + "|" + credentials.Username.Trim();
        }

        if (connection.Kind == ManagedPlaylistKind.RemoteM3U && Uri.TryCreate(connection.Location, UriKind.Absolute, out var uri))
        {
            var builder = new UriBuilder(uri) { Scheme = uri.Scheme.ToLowerInvariant(), Host = uri.IdnHost.ToLowerInvariant() };
            if ((builder.Scheme == "http" && builder.Port == 80) || (builder.Scheme == "https" && builder.Port == 443))
                builder.Port = -1;
            return "u|" + builder.Uri.AbsoluteUri;
        }

        return "f|" + System.IO.Path.GetFullPath(connection.Location).TrimEnd(System.IO.Path.DirectorySeparatorChar).ToUpperInvariant();
    }

    private void WriteAtomically(ManagedPlaylistSnapshot snapshot)
    {
        var directory = System.IO.Path.GetDirectoryName(_path)!;
        Directory.CreateDirectory(directory);
        var temporaryPath = System.IO.Path.Combine(directory, $"playlists.{Guid.NewGuid():N}.tmp");
        try
        {
            var sources = snapshot.Sources.Select(source => new
            {
                id = source.Id,
                name = source.Name,
                presentation = source.Presentation.ToString(),
                enabled = source.Enabled,
                order = source.Order,
                type = source.Connection.Kind.ToString(),
                @protected = Protect(source)
            }).ToArray();
            var content = JsonSerializer.Serialize(new { version = 1, revision = snapshot.Revision, sources });
            File.WriteAllText(temporaryPath, content, new UTF8Encoding(encoderShouldEmitUTF8Identifier: false));
            if (File.Exists(_path))
                File.Replace(temporaryPath, _path, destinationBackupFileName: null);
            else
                File.Move(temporaryPath, _path);
        }
        finally
        {
            if (File.Exists(temporaryPath))
                File.Delete(temporaryPath);
        }
    }

    private static string Protect(ManagedPlaylistEntry source)
    {
        var json = JsonSerializer.Serialize(new SecretDto
        {
            Location = source.Connection.Location,
            Username = source.Connection.Username,
            Password = source.Connection.Password,
            GroupPrefix = source.GroupPrefix
        });
        return Convert.ToBase64String(ProtectedData.Protect(Encoding.UTF8.GetBytes(json), Entropy, DataProtectionScope.CurrentUser));
    }

    private static UnprotectedSource Unprotect(string value, ManagedPlaylistKind kind)
    {
        var clear = ProtectedData.Unprotect(Convert.FromBase64String(value), Entropy, DataProtectionScope.CurrentUser);
        var secret = JsonSerializer.Deserialize<SecretDto>(clear) ?? throw new InvalidDataException();
        return new UnprotectedSource(
            new ManagedPlaylistConnection(kind, secret.Location ?? string.Empty, secret.Username, secret.Password),
            secret.GroupPrefix ?? string.Empty);
    }

    private static bool IsValid(ManagedPlaylistConnection connection) => connection.Kind switch
    {
        ManagedPlaylistKind.RemoteM3U => Uri.TryCreate(connection.Location, UriKind.Absolute, out var uri) &&
                                         uri.Scheme is "http" or "https" && string.IsNullOrEmpty(uri.UserInfo),
        ManagedPlaylistKind.LocalM3U => !string.IsNullOrWhiteSpace(connection.Location) && System.IO.Path.IsPathRooted(connection.Location),
        ManagedPlaylistKind.Xtream => XtreamCredentials.TryCreate(connection.Location, connection.Username, connection.Password, out _),
        _ => false
    };

    private static bool IsValidPresentation(ManagedPlaylistKind kind, ManagedPlaylistPresentation presentation) => presentation switch
    {
        ManagedPlaylistPresentation.Prefixed => true,
        ManagedPlaylistPresentation.LegacyM3uAuto => kind == ManagedPlaylistKind.RemoteM3U,
        ManagedPlaylistPresentation.LegacyXtreamUnprefixed => kind == ManagedPlaylistKind.Xtream,
        _ => false
    };

    private static string? NormalizeName(string? name)
    {
        var value = name?.Replace(';', ' ').Trim();
        return string.IsNullOrWhiteSpace(value) ? null : value;
    }

    private static ManagedPlaylistReadResult Unreadable() => new(ManagedPlaylistReadState.Unreadable, null);

    private static string NormalizeServer(Uri uri)
    {
        var authority = uri.GetComponents(UriComponents.SchemeAndServer, UriFormat.UriEscaped).ToLowerInvariant();
        return authority + uri.GetComponents(UriComponents.Path, UriFormat.UriEscaped).TrimEnd('/') + "/";
    }

    private sealed class SecretDto
    {
        public string? Location { get; set; }
        public string? Username { get; set; }
        public string? Password { get; set; }
        public string? GroupPrefix { get; set; }
    }

    private sealed record UnprotectedSource(ManagedPlaylistConnection Connection, string GroupPrefix);
}
