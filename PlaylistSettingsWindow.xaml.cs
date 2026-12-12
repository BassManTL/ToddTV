using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Runtime.CompilerServices;
using System.Windows.Interop;
using Microsoft.Win32;
using ToddTV.Models;
using ToddTV.Services;

namespace ToddTV;

public partial class PlaylistSettingsWindow : Window
{
    private readonly ManagedPlaylistStore _store;
    private readonly string? _legacyPath;
    private readonly Func<ManagedPlaylistSnapshot, IReadOnlyDictionary<Guid, IReadOnlyList<Channel>>, Task> _applyAsync;
    private readonly ObservableCollection<SourceRow> _rows = new();
    private ManagedPlaylistSnapshot _snapshot = ManagedPlaylistSnapshot.Empty;
    private string? _expectedRevision;
    private ManagedPlaylistEntry? _editing;
    private ManagedPlaylistEntry? _testedEntry;
    private IReadOnlyList<Channel>? _testedChannels;
    private CancellationTokenSource? _testCancellation;
    private int _testGeneration;
    private bool _suppressChanges;
    private bool _managedWasMissing;

    public PlaylistSettingsWindow(
        ManagedPlaylistStore store,
        string? legacyPath,
        Func<ManagedPlaylistSnapshot, IReadOnlyDictionary<Guid, IReadOnlyList<Channel>>, Task> applyAsync)
    {
        InitializeComponent();
        _store = store;
        _legacyPath = legacyPath;
        _applyAsync = applyAsync;
        SourcesList.ItemsSource = _rows;
        LoadSnapshot();
        ShowLegacyPreview();
    }

    protected override void OnSourceInitialized(EventArgs e)
    {
        base.OnSourceInitialized(e);
        MainWindow.ApplyDarkTitleBar(this);
    }

    protected override void OnClosed(EventArgs e)
    {
        _testCancellation?.Cancel();
        base.OnClosed(e);
    }

    private void LoadSnapshot()
    {
        var read = _store.Read();
        _managedWasMissing = read.State == ManagedPlaylistReadState.Missing;
        if (read.State == ManagedPlaylistReadState.Unreadable)
        {
            PageStatus.Text = "Managed playlists could not be read. The file was kept unchanged; fix or move it before saving settings.";
            SetMutationsEnabled(false);
            return;
        }

        _snapshot = read.Snapshot ?? ManagedPlaylistSnapshot.Empty;
        _expectedRevision = read.Snapshot?.Revision;
        SetMutationsEnabled(true);
        RefreshRows();
    }

    private void ShowLegacyPreview()
    {
        if (_legacyPath is null || !XtreamAccountProfiles.TryReadConfigurationFile(_legacyPath, out var configuration))
            return;
        LegacyTitle.Text = $"Existing setup detected — {configuration.SourceCount} source{(configuration.SourceCount == 1 ? string.Empty : "s")}";
        var preview = configuration.Accounts.Select(account => $"{account.Label} (Xtream Codes)")
            .Concat(configuration.PlaylistUris.Select(uri => $"{uri.Host} (Remote M3U)"));
        LegacyPreview.Text = string.Join("  •  ", preview);
        LegacyPanel.Visibility = Visibility.Visible;
    }

    private void SetMutationsEnabled(bool enabled)
    {
        foreach (var button in FindVisualChildren<Button>(this))
            button.IsEnabled = enabled;
    }

    private void RefreshRows()
    {
        var statuses = _rows.ToDictionary(row => row.Id, row => row.Status);
        _rows.Clear();
        foreach (var entry in _snapshot.Sources.OrderBy(source => source.Order))
            _rows.Add(new SourceRow(entry, statuses.TryGetValue(entry.Id, out var status) ? status : "Not refreshed in this session"));
    }

    private async void ImportExisting_Click(object sender, RoutedEventArgs e)
    {
        if (!TryLegacyEntries(out var imported))
        {
            PageStatus.Text = "The detected setup could not be imported.";
            return;
        }
        var existing = _snapshot.Sources.Select(source => ManagedPlaylistStore.DedupeKey(source.Connection)).ToHashSet(StringComparer.Ordinal);
        var additions = imported.Where(source => existing.Add(ManagedPlaylistStore.DedupeKey(source.Connection))).ToArray();
        if (additions.Length == 0)
        {
            PageStatus.Text = "All detected sources are already managed.";
            return;
        }
        if (!DarkConfirmationWindow.Confirm(this, "Import existing setup",
                $"Import {additions.Length} source{(additions.Length == 1 ? string.Empty : "s")}? The existing JSON file will remain unchanged.", "Import"))
            return;

        var next = _snapshot.Sources.Concat(additions).Select((source, index) => source with { Order = index }).ToArray();
        if (!TrySaveSnapshot(next))
            return;
        LegacyPanel.Visibility = Visibility.Collapsed;
        PageStatus.Text = $"Imported {additions.Length} existing source{(additions.Length == 1 ? string.Empty : "s")}. Original JSON kept.";
        await ApplyAsync();
    }

    private bool TryLegacyEntries(out IReadOnlyList<ManagedPlaylistEntry> entries)
    {
        entries = Array.Empty<ManagedPlaylistEntry>();
        if (_legacyPath is null || !XtreamAccountProfiles.TryReadConfigurationFile(_legacyPath, out var configuration))
            return false;
        entries = LegacyPlaylistImport.CreateEntries(configuration);
        return true;
    }

    private void Add_Click(object sender, RoutedEventArgs e)
    {
        OpenEditor(null);
    }

    private void Edit_Click(object sender, RoutedEventArgs e)
    {
        if (SourcesList.SelectedItem is SourceRow row)
            OpenEditor(_snapshot.Sources.Single(source => source.Id == row.Id));
    }

    private void OpenEditor(ManagedPlaylistEntry? entry)
    {
        _testCancellation?.Cancel();
        _suppressChanges = true;
        try
        {
            _editing = entry;
            _testedEntry = null;
            _testedChannels = null;
            EditorTitle.Text = entry is null ? "Add playlist" : "Edit playlist";
            NameBox.Text = entry?.Name ?? string.Empty;
            var kind = entry?.Connection.Kind ?? ManagedPlaylistKind.RemoteM3U;
            TypeBox.SelectedIndex = kind switch
            {
                ManagedPlaylistKind.RemoteM3U => 0,
                ManagedPlaylistKind.LocalM3U => 1,
                _ => 2
            };
            LocationBox.Text = kind is ManagedPlaylistKind.RemoteM3U or ManagedPlaylistKind.LocalM3U ? entry?.Connection.Location ?? string.Empty : string.Empty;
            ServerBox.Text = kind == ManagedPlaylistKind.Xtream ? entry?.Connection.Location ?? string.Empty : string.Empty;
            UsernameBox.Text = kind == ManagedPlaylistKind.Xtream ? entry?.Connection.Username ?? string.Empty : string.Empty;
            PasswordBox.Password = kind == ManagedPlaylistKind.Xtream ? entry?.Connection.Password ?? string.Empty : string.Empty;
            UpdateTypePanels();
            TestStatus.Text = entry is null ? "Test the connection before saving." : "Rename only, or test any connection changes before saving.";
            SaveButton.IsEnabled = entry is not null;
            EditorPanel.Visibility = Visibility.Visible;
        }
        finally
        {
            _suppressChanges = false;
        }
    }

    private void ConnectionField_Changed(object sender, RoutedEventArgs e)
    {
        UpdateTypePanels();
        if (_suppressChanges)
            return;
        InvalidateTest();
        if (_editing is not null && TryBuildConnection(out var connection) &&
            ManagedPlaylistStore.DedupeKey(connection) == ManagedPlaylistStore.DedupeKey(_editing.Connection) &&
            ConnectionEquals(connection, _editing.Connection))
        {
            SaveButton.IsEnabled = true;
            TestStatus.Text = "Connection unchanged; a display-name-only edit can be saved without another test.";
        }
    }

    private void NameField_Changed(object sender, TextChangedEventArgs e)
    {
        if (_suppressChanges)
            return;
        if (_editing is not null && TryBuildConnection(out var connection) && ConnectionEquals(connection, _editing.Connection))
            SaveButton.IsEnabled = true;
    }

    private void UpdateTypePanels()
    {
        if (TypeBox.SelectedItem is not ComboBoxItem item)
            return;
        var kind = item.Tag?.ToString();
        var xtream = kind == nameof(ManagedPlaylistKind.Xtream);
        XtreamPanel.Visibility = xtream ? Visibility.Visible : Visibility.Collapsed;
        LocationPanel.Visibility = xtream ? Visibility.Collapsed : Visibility.Visible;
        var local = kind == nameof(ManagedPlaylistKind.LocalM3U);
        LocationLabel.Text = local ? "Playlist file" : "Playlist URL";
        BrowseButton.Visibility = local ? Visibility.Visible : Visibility.Collapsed;
    }

    private void Browse_Click(object sender, RoutedEventArgs e)
    {
        var dialog = new OpenFileDialog { Filter = "M3U playlists (*.m3u;*.m3u8)|*.m3u;*.m3u8|All files (*.*)|*.*", CheckFileExists = true };
        if (dialog.ShowDialog(this) == true)
            LocationBox.Text = dialog.FileName;
    }

    private async void Test_Click(object sender, RoutedEventArgs e)
    {
        if (!TryBuildDraft(out var draft, out var error))
        {
            TestStatus.Text = error;
            return;
        }
        var duplicate = _snapshot.Sources.FirstOrDefault(source => source.Id != draft.Id &&
            string.Equals(ManagedPlaylistStore.DedupeKey(source.Connection), ManagedPlaylistStore.DedupeKey(draft.Connection), StringComparison.Ordinal));
        if (duplicate is not null)
        {
            TestStatus.Text = "That connection is already in the playlist list.";
            return;
        }

        _testCancellation?.Cancel();
        var cancellation = new CancellationTokenSource();
        _testCancellation = cancellation;
        var generation = ++_testGeneration;
        SetTesting(true);
        TestStatus.Text = "Testing channel catalog…";
        try
        {
            var channels = await ManagedPlaylistsSource.LoadEntryAsync(draft, cancellation.Token);
            if (generation != _testGeneration || cancellation.IsCancellationRequested)
                return;
            if (channels.Count == 0)
                throw new InvalidDataException();
            _testedEntry = draft;
            _testedChannels = channels;
            SaveButton.IsEnabled = true;
            TestStatus.Text = $"Test succeeded — {channels.Count:N0} channel{(channels.Count == 1 ? string.Empty : "s")} found.";
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested)
        {
            if (generation == _testGeneration)
                TestStatus.Text = "Test canceled. Nothing was saved.";
        }
        catch (Exception ex) when (ex is XtreamLoadException or HttpRequestException or IOException or UnauthorizedAccessException or InvalidDataException or OperationCanceledException)
        {
            if (generation == _testGeneration)
                TestStatus.Text = SafeTestError(ex, draft.Connection.Kind);
        }
        finally
        {
            if (generation == _testGeneration)
                SetTesting(false);
        }
    }

    private void CancelTest_Click(object sender, RoutedEventArgs e) => _testCancellation?.Cancel();

    private async void Save_Click(object sender, RoutedEventArgs e)
    {
        if (!TryBuildDraft(out var draft, out var error))
        {
            TestStatus.Text = error;
            return;
        }
        var connectionChanged = _editing is null || !ConnectionEquals(draft.Connection, _editing.Connection);
        if (connectionChanged && (_testedEntry is null || _testedChannels is null || !ConnectionEquals(draft.Connection, _testedEntry.Connection)))
        {
            TestStatus.Text = "Test this connection again before saving.";
            SaveButton.IsEnabled = false;
            return;
        }
        var duplicate = _snapshot.Sources.FirstOrDefault(source => source.Id != draft.Id &&
            string.Equals(ManagedPlaylistStore.DedupeKey(source.Connection), ManagedPlaylistStore.DedupeKey(draft.Connection), StringComparison.Ordinal));
        if (duplicate is not null)
        {
            TestStatus.Text = "That connection is already in the playlist list.";
            return;
        }

        IEnumerable<ManagedPlaylistEntry> retained = _snapshot.Sources.Where(source => source.Id != draft.Id);
        if (_managedWasMissing && LegacyPanel.Visibility == Visibility.Visible && TryLegacyEntries(out var legacyEntries))
        {
            if (!DarkConfirmationWindow.Confirm(this, "Keep existing playlists",
                    $"ToddTV detected {legacyEntries.Count} existing source{(legacyEntries.Count == 1 ? string.Empty : "s")}. Import them with this playlist? The original JSON file will remain unchanged.",
                    "Import and save"))
                return;
            var draftKey = ManagedPlaylistStore.DedupeKey(draft.Connection);
            var retainedKeys = retained.Select(source => ManagedPlaylistStore.DedupeKey(source.Connection)).ToHashSet(StringComparer.Ordinal);
            retained = retained.Concat(legacyEntries.Where(source =>
                ManagedPlaylistStore.DedupeKey(source.Connection) != draftKey && retainedKeys.Add(ManagedPlaylistStore.DedupeKey(source.Connection))));
        }
        var next = retained.Append(draft)
            .OrderBy(source => source.Order).Select((source, index) => source with { Order = index }).ToArray();
        if (!TrySaveSnapshot(next))
            return;
        var preload = _testedChannels is null
            ? new Dictionary<Guid, IReadOnlyList<Channel>>()
            : new Dictionary<Guid, IReadOnlyList<Channel>> { [draft.Id] = _testedChannels };
        EditorPanel.Visibility = Visibility.Collapsed;
        LegacyPanel.Visibility = Visibility.Collapsed;
        if (!connectionChanged)
        {
            PageStatus.Text = $"Saved {draft.Name}. Existing group identity and playback were kept.";
            return;
        }
        PageStatus.Text = $"Saved {draft.Name}. Updating channels…";
        await ApplySnapshotAsync(preload);
        PageStatus.Text = $"Saved {draft.Name}. Channels updated.";
    }

    private void Discard_Click(object sender, RoutedEventArgs e)
    {
        _testCancellation?.Cancel();
        EditorPanel.Visibility = Visibility.Collapsed;
        PageStatus.Text = "Draft discarded. Nothing was saved.";
    }

    private async void Toggle_Click(object sender, RoutedEventArgs e)
    {
        if (SourcesList.SelectedItem is not SourceRow row)
            return;
        var next = _snapshot.Sources.Select(source => source.Id == row.Id ? source with { Enabled = !source.Enabled } : source).ToArray();
        if (TrySaveSnapshot(next))
            await ApplyAsync();
    }

    private async void Remove_Click(object sender, RoutedEventArgs e)
    {
        if (SourcesList.SelectedItem is not SourceRow row ||
            !DarkConfirmationWindow.Confirm(this, "Remove playlist", $"Remove “{row.Name}”?", "Remove"))
            return;
        if (TrySaveSnapshot(_snapshot.Sources.Where(source => source.Id != row.Id).ToArray()))
            await ApplyAsync();
    }

    private async void MoveUp_Click(object sender, RoutedEventArgs e) => await MoveSelectedAsync(-1);
    private async void MoveDown_Click(object sender, RoutedEventArgs e) => await MoveSelectedAsync(1);

    private async Task MoveSelectedAsync(int delta)
    {
        if (SourcesList.SelectedItem is not SourceRow row)
            return;
        var ordered = _snapshot.Sources.OrderBy(source => source.Order).ToList();
        var index = ordered.FindIndex(source => source.Id == row.Id);
        var target = index + delta;
        if (index < 0 || target < 0 || target >= ordered.Count)
            return;
        (ordered[index], ordered[target]) = (ordered[target], ordered[index]);
        if (TrySaveSnapshot(ordered.Select((source, order) => source with { Order = order }).ToArray()))
            await ApplyAsync();
    }

    private async void RefreshSelected_Click(object sender, RoutedEventArgs e)
    {
        if (SourcesList.SelectedItem is not SourceRow row)
            return;
        var entry = _snapshot.Sources.Single(source => source.Id == row.Id);
        var revision = _snapshot.Revision;
        var cancellation = new CancellationTokenSource();
        _testCancellation?.Cancel();
        _testCancellation = cancellation;
        row.Status = "Refreshing…";
        try
        {
            var channels = await ManagedPlaylistsSource.LoadEntryAsync(entry, cancellation.Token);
            var latest = _store.Read();
            if (_snapshot.Revision != revision || latest.State != ManagedPlaylistReadState.Loaded || latest.Snapshot?.Revision != revision ||
                !_snapshot.Sources.Any(source => source.Id == entry.Id && ConnectionEquals(source.Connection, entry.Connection)))
            {
                row.Status = "Refresh result ignored because settings changed";
                return;
            }
            row.Status = $"Refreshed — {channels.Count:N0} channels";
            await ApplySnapshotAsync(new Dictionary<Guid, IReadOnlyList<Channel>> { [entry.Id] = channels });
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested) { row.Status = "Refresh canceled; current channels kept"; }
        catch (Exception) { row.Status = "Refresh failed; current channels kept"; }
    }

    private async void RefreshAll_Click(object sender, RoutedEventArgs e)
    {
        PageStatus.Text = "Refreshing enabled sources…";
        await ApplyAsync();
        foreach (var row in _rows.Where(row => row.Entry.Enabled))
            row.Status = "Refresh finished; working catalog retained";
        PageStatus.Text = "Refresh complete. Working sources are available; failed sources kept their settings.";
    }

    private async Task ApplyAsync() => await ApplySnapshotAsync(new Dictionary<Guid, IReadOnlyList<Channel>>());

    private async Task ApplySnapshotAsync(IReadOnlyDictionary<Guid, IReadOnlyList<Channel>> preloaded)
    {
        var snapshot = _snapshot;
        SetMutationsEnabled(false);
        try
        {
            await _applyAsync(snapshot, preloaded);
        }
        finally
        {
            if (_store.Read().State != ManagedPlaylistReadState.Unreadable)
                SetMutationsEnabled(true);
        }
    }

    private bool TrySaveSnapshot(IReadOnlyList<ManagedPlaylistEntry> sources)
    {
        try
        {
            _snapshot = _store.Save(new ManagedPlaylistSnapshot(_snapshot.Revision, sources), _expectedRevision);
            _expectedRevision = _snapshot.Revision;
            _managedWasMissing = false;
            RefreshRows();
            return true;
        }
        catch (ManagedPlaylistConflictException)
        {
            PageStatus.Text = "Playlist settings changed in another window. The latest list was reloaded; review your change and try again.";
            LoadSnapshot();
            return false;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidDataException or System.Security.Cryptography.CryptographicException)
        {
            PageStatus.Text = "Playlist settings could not be saved. The existing file was kept unchanged.";
            return false;
        }
    }

    private bool TryBuildDraft(out ManagedPlaylistEntry draft, out string error)
    {
        draft = null!;
        if (!TryBuildConnection(out var connection))
        {
            error = "Enter a valid connection. URLs must use HTTP or HTTPS, local files must use a full path, and all Xtream fields are required.";
            return false;
        }
        var name = NameBox.Text.Replace(';', ' ').Trim();
        if (name.Length == 0)
            name = DefaultName(connection);
        if (name.Length == 0)
        {
            error = "Enter a display name.";
            return false;
        }
        draft = new ManagedPlaylistEntry(_editing?.Id ?? Guid.NewGuid(), name, _editing?.GroupPrefix ?? name,
            _editing?.Presentation ?? ManagedPlaylistPresentation.Prefixed, _editing?.Enabled ?? true,
            _editing?.Order ?? _snapshot.Sources.Count, connection);
        error = string.Empty;
        return true;
    }

    private bool TryBuildConnection(out ManagedPlaylistConnection connection)
    {
        connection = null!;
        if (TypeBox.SelectedItem is not ComboBoxItem item || !Enum.TryParse(item.Tag?.ToString(), out ManagedPlaylistKind kind))
            return false;
        if (kind == ManagedPlaylistKind.Xtream)
        {
            if (!XtreamCredentials.TryCreate(ServerBox.Text, UsernameBox.Text, PasswordBox.Password, out var credentials) || credentials is null)
                return false;
            connection = new ManagedPlaylistConnection(kind, credentials.ServerUri.AbsoluteUri, credentials.Username, credentials.Password);
            return true;
        }
        var value = LocationBox.Text.Trim();
        if (kind == ManagedPlaylistKind.RemoteM3U)
        {
            if (!Uri.TryCreate(value, UriKind.Absolute, out var uri) || uri.Scheme is not ("http" or "https") || !string.IsNullOrEmpty(uri.UserInfo))
                return false;
            connection = new ManagedPlaylistConnection(kind, uri.AbsoluteUri);
            return true;
        }
        if (!System.IO.Path.IsPathRooted(value))
            return false;
        connection = new ManagedPlaylistConnection(kind, System.IO.Path.GetFullPath(value));
        return true;
    }

    private void InvalidateTest()
    {
        _testCancellation?.Cancel();
        _testGeneration++;
        _testedEntry = null;
        _testedChannels = null;
        SaveButton.IsEnabled = false;
        TestStatus.Text = "Connection changed. Test again before saving.";
    }

    private void SetTesting(bool testing)
    {
        TestButton.IsEnabled = !testing;
        CancelTestButton.IsEnabled = testing;
        TestProgress.Visibility = testing ? Visibility.Visible : Visibility.Collapsed;
    }

    private static bool ConnectionEquals(ManagedPlaylistConnection left, ManagedPlaylistConnection right) =>
        left.Kind == right.Kind && string.Equals(left.Location, right.Location, StringComparison.Ordinal) &&
        string.Equals(left.Username, right.Username, StringComparison.Ordinal) && string.Equals(left.Password, right.Password, StringComparison.Ordinal);

    private static string DefaultName(ManagedPlaylistConnection connection)
    {
        if (connection.Kind == ManagedPlaylistKind.LocalM3U)
            return System.IO.Path.GetFileNameWithoutExtension(connection.Location);
        if (connection.Kind == ManagedPlaylistKind.RemoteM3U && Uri.TryCreate(connection.Location, UriKind.Absolute, out var uri))
            return uri.Host;
        if (connection.Kind == ManagedPlaylistKind.Xtream && Uri.TryCreate(connection.Location, UriKind.Absolute, out var server))
            return server.Host;
        return string.Empty;
    }

    private static string DefaultM3uName(Uri uri)
    {
        return uri.Host;
    }

    private static string SafeTestError(Exception exception, ManagedPlaylistKind kind)
    {
        if (exception is InvalidDataException && kind is ManagedPlaylistKind.RemoteM3U or ManagedPlaylistKind.LocalM3U)
            return "This is not a usable channel playlist. A single HLS media stream is not accepted here.";
        if (exception is FileNotFoundException or DirectoryNotFoundException)
            return "The playlist file was not found.";
        if (exception is UnauthorizedAccessException)
            return "ToddTV cannot read that playlist file.";
        if (exception is XtreamLoadException xtream)
            return xtream.Reason switch
            {
                XtreamLoadFailure.CredentialsRejected => "The Xtream sign-in was rejected.",
                XtreamLoadFailure.ServerInvalid => "The Xtream server returned an unsupported response.",
                XtreamLoadFailure.Empty => "The account contains no live channels.",
                _ => "The Xtream server could not be reached."
            };
        return kind == ManagedPlaylistKind.LocalM3U ? "The playlist file could not be read." : "The service could not be reached.";
    }

    private static IEnumerable<T> FindVisualChildren<T>(DependencyObject root) where T : DependencyObject
    {
        for (var index = 0; index < System.Windows.Media.VisualTreeHelper.GetChildrenCount(root); index++)
        {
            var child = System.Windows.Media.VisualTreeHelper.GetChild(root, index);
            if (child is T typed)
                yield return typed;
            foreach (var nested in FindVisualChildren<T>(child))
                yield return nested;
        }
    }

    private sealed class SourceRow : INotifyPropertyChanged
    {
        private string _status;
        public SourceRow(ManagedPlaylistEntry entry, string status) { Entry = entry; _status = status; }
        public ManagedPlaylistEntry Entry { get; }
        public Guid Id => Entry.Id;
        public string Name => Entry.Name;
        public string TypeAndState => $"{Entry.Connection.Kind switch { ManagedPlaylistKind.RemoteM3U => "Remote M3U", ManagedPlaylistKind.LocalM3U => "Local M3U", _ => "Xtream Codes" }} — {(Entry.Enabled ? "Enabled" : "Disabled")}";
        public string Status { get => _status; set { _status = value; PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(Status))); } }
        public event PropertyChangedEventHandler? PropertyChanged;
    }
}
