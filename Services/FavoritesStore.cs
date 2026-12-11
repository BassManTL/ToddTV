using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using ToddTV.Models;

namespace ToddTV.Services;

public sealed class FavoritesStore
{
    private const string MutexName = "Local\\ToddTV.Favorites.2026";
    private readonly string _path;
    private HashSet<string> _favoriteHashes;

    public FavoritesStore(string? path = null)
    {
        _path = path ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "ToddTV", "favorites.json");
        _favoriteHashes = ReadFromDisk();
    }

    public void Reload() => _favoriteHashes = ReadFromDisk();

    public bool IsFavorite(Channel channel) => _favoriteHashes.Contains(Hash(IdentityFor(channel)));

    public bool TrySetFavorite(Channel channel, bool favorite)
    {
        var hash = Hash(IdentityFor(channel));
        using var mutex = new Mutex(false, MutexName);
        var hasMutex = false;
        try
        {
            try
            {
                hasMutex = mutex.WaitOne(TimeSpan.FromSeconds(2));
            }
            catch (AbandonedMutexException)
            {
                hasMutex = true;
            }

            if (!hasMutex)
                return false;

            var latest = ReadFromDisk();
            if (favorite)
                latest.Add(hash);
            else
                latest.Remove(hash);

            SaveAtomically(latest);
            _favoriteHashes = latest;
            return true;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or CryptographicException)
        {
            return false;
        }
        finally
        {
            if (hasMutex)
                mutex.ReleaseMutex();
        }
    }

    private HashSet<string> ReadFromDisk()
    {
        try
        {
            if (!File.Exists(_path))
                return new HashSet<string>(StringComparer.Ordinal);

            using var document = JsonDocument.Parse(File.ReadAllText(_path));
            if (document.RootElement.ValueKind != JsonValueKind.Object ||
                !document.RootElement.TryGetProperty("favorites", out var favorites) ||
                favorites.ValueKind != JsonValueKind.Array)
                return new HashSet<string>(StringComparer.Ordinal);

            return favorites.EnumerateArray()
                .Where(value => value.ValueKind == JsonValueKind.String)
                .Select(value => value.GetString())
                .Where(value => value is not null && IsHash(value))
                .Select(value => value!)
                .ToHashSet(StringComparer.Ordinal);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException)
        {
            return new HashSet<string>(StringComparer.Ordinal);
        }
    }

    private void SaveAtomically(HashSet<string> favoriteHashes)
    {
        var directory = Path.GetDirectoryName(_path)!;
        Directory.CreateDirectory(directory);
        var temporaryPath = Path.Combine(directory, $"favorites.{Guid.NewGuid():N}.tmp");
        try
        {
            var content = JsonSerializer.Serialize(new { favorites = favoriteHashes.OrderBy(value => value, StringComparer.Ordinal).ToArray() });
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

    internal static string IdentityFor(Channel channel)
    {
        if (!string.IsNullOrWhiteSpace(channel.FavoriteIdentity))
            return channel.FavoriteIdentity!;

        var uri = channel.StreamUri;
        var authority = uri.IdnHost.ToLowerInvariant() + (uri.IsDefaultPort ? string.Empty : $":{uri.Port}");
        return $"m3u|{authority}|{Normalize(channel.Name)}|{Normalize(channel.Group)}";
    }

    private static string Normalize(string value) => value.Normalize(NormalizationForm.FormKC).Trim().ToUpperInvariant();

    private static string Hash(string value)
    {
        using var sha256 = SHA256.Create();
        return Compatibility.ToHexString(sha256.ComputeHash(Encoding.UTF8.GetBytes(value)));
    }

    private static bool IsHash(string? value) => value is { Length: 64 } && value.All(character =>
        character is >= '0' and <= '9' or >= 'A' and <= 'F');

}
