using System.Text;
using System.Text.Json;

namespace ToddTV.Services;

/// <summary>Persists the displayed group names the user has chosen to hide.</summary>
public sealed class HiddenGroupsStore
{
    private const string MutexName = "Local\\ToddTV.HiddenGroups.2026";
    private readonly string _path;
    private HashSet<string> _hiddenGroups;

    public HiddenGroupsStore(string? path = null)
    {
        _path = path ?? Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "ToddTV",
            "hidden-groups.json");
        _hiddenGroups = ReadFromDisk();
    }

    public void Reload() => _hiddenGroups = ReadFromDisk();

    public bool IsHidden(string groupName) => _hiddenGroups.Contains(groupName.Trim());

    /// <summary>
    /// Applies one hide or restore operation as a batch. The latest on-disk state is merged
    /// while holding the feature-specific mutex, so separate ToddTV instances do not lose
    /// one another's group changes.
    /// </summary>
    public bool TrySetHidden(IEnumerable<string> groupNames, bool hidden)
    {
        var requested = groupNames
            .Where(name => !string.IsNullOrWhiteSpace(name))
            .Select(name => name.Trim())
            .ToHashSet(StringComparer.OrdinalIgnoreCase);
        if (requested.Count == 0)
            return true;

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
            if (hidden)
                latest.UnionWith(requested);
            else
                latest.ExceptWith(requested);

            SaveAtomically(latest);
            _hiddenGroups = latest;
            return true;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException)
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
                return new HashSet<string>(StringComparer.OrdinalIgnoreCase);

            using var document = JsonDocument.Parse(File.ReadAllText(_path));
            if (document.RootElement.ValueKind != JsonValueKind.Object ||
                !document.RootElement.TryGetProperty("hiddenGroups", out var hiddenGroups) ||
                hiddenGroups.ValueKind != JsonValueKind.Array)
                return new HashSet<string>(StringComparer.OrdinalIgnoreCase);

            return hiddenGroups.EnumerateArray()
                .Where(value => value.ValueKind == JsonValueKind.String)
                .Select(value => value.GetString())
                .Where(value => !string.IsNullOrWhiteSpace(value))
                .Select(value => value!.Trim())
                .ToHashSet(StringComparer.OrdinalIgnoreCase);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException)
        {
            return new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        }
    }

    private void SaveAtomically(HashSet<string> hiddenGroups)
    {
        var directory = Path.GetDirectoryName(_path)!;
        Directory.CreateDirectory(directory);
        var temporaryPath = Path.Combine(directory, $"hidden-groups.{Guid.NewGuid():N}.tmp");
        try
        {
            var content = JsonSerializer.Serialize(new
            {
                hiddenGroups = hiddenGroups.OrderBy(value => value, StringComparer.OrdinalIgnoreCase).ToArray()
            });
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
}
