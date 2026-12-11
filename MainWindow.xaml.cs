using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Windows.Automation;
using System.Windows.Data;
using System.Windows.Interop;
using Windows.Media.Core;
using Windows.Media.Playback;
using Windows.Media.Streaming.Adaptive;
using Windows.Web.Http;
using ToddTV.Models;
using ToddTV.Services;

namespace ToddTV;

public partial class MainWindow : Window
{
    private const string AllGroups = "All groups";
    private const int DwmUseImmersiveDarkMode = 20;

    private ICollectionView? _channels;
    private readonly FavoritesStore _favorites = new();
    private CancellationTokenSource? _playlistLoad;
    private MediaPlayer? _player;
    private MediaSource? _mediaSource;
    private MediaPlaybackItem? _playbackItem;
    private AdaptiveMediaSource? _adaptiveMediaSource;
    private Windows.Web.Http.HttpClient? _adaptiveHttpClient;
    private CancellationTokenSource? _encodingDelay;
    private CancellationTokenSource? _transportTimeout;
    private bool _videoNoticeMatured;
    private Channel? _activeChannel;
    private bool _muted;
    private long _playbackVersion;
    private long _attemptVersion;
    private PlaybackAttemptKind _activeAttemptKind;
    private bool _fallbackAttempted;
    private bool _directVideoConfirmed;
    private long _playlistLoadGeneration;
    private WindowState _previousWindowState;
    private bool _fullscreen;
    private bool _suppressChannelAutoplay;
    private ProgramGuideService? _programGuide;
    private CancellationTokenSource? _guideSelection;
    private IReadOnlyList<ProgramListing> _activeGuideListings = Array.Empty<ProgramListing>();
    private DateTimeOffset _lastGuideFetchUtc;
    private readonly System.Windows.Threading.DispatcherTimer _guideClock;

    public MainWindow()
    {
        InitializeComponent();
        _guideClock = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromSeconds(30) };
        _guideClock.Tick += GuideClock_Tick;
        Groups.ItemsSource = new[] { AllGroups };
        Groups.SelectedIndex = 0;
    }

    protected override void OnSourceInitialized(EventArgs e)
    {
        base.OnSourceInitialized(e);
        ApplyDarkTitleBar(this);
    }

    private static void ApplyDarkTitleBar(Window window)
    {
        var enabled = 1;
        _ = DwmSetWindowAttribute(new WindowInteropHelper(window).Handle, DwmUseImmersiveDarkMode, ref enabled, sizeof(int));
    }

    private async void Window_Loaded(object sender, RoutedEventArgs e)
    {
        Loaded -= Window_Loaded;
        InitializePlayer();
        var localDirectory = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "ToddTV");
        await LoadStartupPlaylistAsync(localDirectory, AppContext.BaseDirectory);
    }

    private void InitializePlayer()
    {
        Video.EnsureComposition();
    }

    private async Task LoadStartupPlaylistAsync(string localAppDataDirectory, string applicationDirectory)
    {
        var accountFile = XtreamAccountProfiles.FindFirstExistingFile(localAppDataDirectory, applicationDirectory);
        if (accountFile is not null)
        {
            if (!XtreamAccountProfiles.TryReadConfigurationFile(accountFile, out var configuration))
            {
                await LoadStartupDefaultAsync("Xtream account file could not be used.");
                return;
            }

            var source = CreateConfiguredSource(configuration);
            var result = await LoadPlaylistAsync(source, ConfiguredLabel(source));
            if (result.Loaded || result.Canceled || result.Generation != Interlocked.Read(ref _playlistLoadGeneration))
                return;

            await LoadStartupDefaultAsync("Xtream account file could not be loaded.");
            return;
        }

        await LoadPlaylistAsync(new HttpPlaylistSource(new Uri(HttpPlaylistSource.IptvOrgEnglishUrl)), "IPTV-org English", fallbackToDemo: true);
    }

    private async Task LoadStartupDefaultAsync(string reason)
    {
        var result = await LoadPlaylistAsync(new HttpPlaylistSource(new Uri(HttpPlaylistSource.IptvOrgEnglishUrl)), "IPTV-org English", fallbackToDemo: true);
        if (result.Canceled || result.Generation != Interlocked.Read(ref _playlistLoadGeneration))
            return;
        if (result.Loaded)
            SourceStatus.Text = $"{reason} Default channels loaded.";
        else
            SourceStatus.Text = reason;
    }

    private async Task<PlaylistLoadResult> LoadPlaylistAsync(IPlaylistSource source, string label, bool fallbackToDemo = false)
    {
        _playlistLoad?.Cancel();
        using var request = new CancellationTokenSource();
        _playlistLoad = request;
        var generation = Interlocked.Increment(ref _playlistLoadGeneration);
        SourceStatus.Text = $"Loading {label}…";

        try
        {
            var entries = await source.LoadAsync(request.Token);
            if (request.IsCancellationRequested)
                return PlaylistLoadResult.CanceledBy(generation);
            if (entries.Count == 0)
                throw new InvalidDataException();

            _favorites.Reload();
            _suppressChannelAutoplay = true;
            try
            {
                _channels = CollectionViewSource.GetDefaultView(entries);
                _channels.Filter = MatchesFilters;
                ChannelList.ItemsSource = _channels;

                Groups.ItemsSource = entries.SelectMany(channel => ChannelGroups(channel.Group))
                    .Distinct(StringComparer.OrdinalIgnoreCase)
                    .OrderBy(group => group, StringComparer.CurrentCultureIgnoreCase)
                    .Prepend(AllGroups)
                    .ToArray();
                Groups.SelectedIndex = 0;
                SearchBox.Clear();
                RefreshChannels();
                ChannelList.SelectedIndex = -1;
                UpdateFavoriteButton();
            }
            finally
            {
                _suppressChannelAutoplay = false;
            }
            ReplaceProgramGuide(entries);
            SourceStatus.Text = source switch
            {
                ConfiguredPlaylistsSource configured => ConfiguredCompletionLabel(configured),
                XtreamAccountsSource accounts => XtreamCompletionLabel(accounts),
                _ => label
            };
            return PlaylistLoadResult.LoadedAt(generation);
        }
        catch (OperationCanceledException) when (request.IsCancellationRequested)
        {
            return PlaylistLoadResult.CanceledBy(generation);
        }
        catch (XtreamAccountsLoadException)
        {
            if (request.IsCancellationRequested)
                return PlaylistLoadResult.CanceledBy(generation);
            if (!request.IsCancellationRequested)
                SourceStatus.Text = _channels is null
                    ? "No Xtream accounts could be loaded."
                    : "No Xtream accounts could be loaded. Previous playlist kept.";
            return PlaylistLoadResult.FailedAt(generation);
        }
        catch (ConfiguredPlaylistsLoadException)
        {
            if (request.IsCancellationRequested)
                return PlaylistLoadResult.CanceledBy(generation);
            SourceStatus.Text = _channels is null
                ? "No configured sources could be loaded."
                : "No configured sources could be loaded. Previous playlist kept.";
            return PlaylistLoadResult.FailedAt(generation);
        }
        catch (XtreamLoadException ex)
        {
            if (request.IsCancellationRequested)
                return PlaylistLoadResult.CanceledBy(generation);
            if (!request.IsCancellationRequested)
                SourceStatus.Text = ex.Reason switch
                {
                    XtreamLoadFailure.CredentialsRejected => "Xtream sign-in was rejected.",
                    XtreamLoadFailure.ServerInvalid => "The Xtream server response was invalid.",
                    XtreamLoadFailure.Empty => "This Xtream account has no live channels.",
                    _ => "Could not connect to the Xtream service."
                };
            return PlaylistLoadResult.FailedAt(generation);
        }
        catch (Exception ex) when (ex is HttpRequestException or IOException or OperationCanceledException
                                   or UnauthorizedAccessException or InvalidDataException)
        {
            if (request.IsCancellationRequested)
                return PlaylistLoadResult.CanceledBy(generation);

            if (fallbackToDemo)
                return await LoadPlaylistAsync(DemoPlaylist(), "Local demo");
            else
                SourceStatus.Text = _channels is null ? $"Could not load {label}." : $"Could not load {label}. Previous playlist kept.";
            return PlaylistLoadResult.FailedAt(generation);
        }
        finally
        {
            if (_playlistLoad == request)
                _playlistLoad = null;
        }
    }

    private static FilePlaylistSource DemoPlaylist() =>
        new(Path.Combine(AppContext.BaseDirectory, "Assets", "public-starter.m3u"));

    private static IPlaylistSource CreateXtreamSource(IReadOnlyList<XtreamAccountProfile> profiles) =>
        profiles.Count == 1 ? new XtreamCodesSource(profiles[0].Credentials) : new XtreamAccountsSource(profiles);

    private static IPlaylistSource CreateConfiguredSource(PlaylistConfiguration configuration) =>
        configuration.PlaylistUris.Count == 0
            ? CreateXtreamSource(configuration.Accounts)
            : new ConfiguredPlaylistsSource(configuration);

    private static string ConfiguredLabel(IPlaylistSource source) => source is ConfiguredPlaylistsSource
        ? "Configured playlists"
        : "Xtream live TV";

    private static string XtreamCompletionLabel(XtreamAccountsSource accounts) =>
        accounts.SuccessfulAccountCount == accounts.AccountCount
            ? accounts.AccountCount == 1
                ? "Xtream live TV — 1 account loaded"
                : $"Xtream live TV — {accounts.AccountCount} accounts loaded"
            : $"Xtream live TV — {accounts.SuccessfulAccountCount} of {accounts.AccountCount} accounts loaded";

    private static string ConfiguredCompletionLabel(ConfiguredPlaylistsSource configured) =>
        $"Configured playlists — {configured.SuccessfulSourceCount} of {configured.SourceCount} sources loaded";

    private readonly record struct PlaylistLoadResult(bool Loaded, bool Canceled, long Generation)
    {
        public static PlaylistLoadResult LoadedAt(long generation) => new(true, false, generation);
        public static PlaylistLoadResult FailedAt(long generation) => new(false, false, generation);
        public static PlaylistLoadResult CanceledBy(long generation) => new(false, true, generation);
    }

    private static string[] ChannelGroups(string value) =>
        Compatibility.SplitAndTrim(value, ';');

    private bool MatchesFilters(object item)
    {
        if (item is not Channel channel)
            return false;

        var group = Groups.SelectedItem as string ?? AllGroups;
        var search = SearchBox.Text.Trim();
        return (group == AllGroups || ChannelGroups(channel.Group).Contains(group, StringComparer.OrdinalIgnoreCase))
            && (!FavoritesOnly.IsChecked.GetValueOrDefault() || _favorites.IsFavorite(channel))
            && (Compatibility.Contains(channel.Name, search, StringComparison.OrdinalIgnoreCase) ||
                Compatibility.Contains(channel.Group, search, StringComparison.OrdinalIgnoreCase));
    }

    private void Filters_Changed(object sender, RoutedEventArgs e) => RefreshChannels();

    private void RefreshChannels()
    {
        if (_channels is null)
            return;

        var wasSuppressed = _suppressChannelAutoplay;
        _suppressChannelAutoplay = true;
        try
        {
            _channels.Refresh();
            var count = ((CollectionView)_channels).Count;
            ChannelCount.Text = count == 1 ? "1 channel" : $"{count:N0} channels";
            NoResults.Visibility = count == 0 ? Visibility.Visible : Visibility.Collapsed;
            UpdateFavoriteButton();
        }
        finally
        {
            _suppressChannelAutoplay = wasSuppressed;
        }
    }

    private void ChannelList_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        UpdateFavoriteButton();
        if (!_suppressChannelAutoplay && ChannelList.SelectedItem is Channel channel && !ReferenceEquals(channel, _activeChannel))
            StartPlayback(channel);
    }

    private void UpdateFavoriteButton()
    {
        if (FavoriteButton is null)
            return;

        var channel = ChannelList.SelectedItem as Channel;
        var isFavorite = channel is not null && _favorites.IsFavorite(channel);
        var action = isFavorite ? "Remove from favorites" : "Add to favorites";
        FavoriteButton.IsEnabled = channel is not null;
        FavoriteButton.Content = isFavorite ? "★" : "☆";
        FavoriteButton.SetResourceReference(Control.ForegroundProperty, isFavorite ? "Teal" : "Text");
        FavoriteButton.ToolTip = action;
        AutomationProperties.SetName(FavoriteButton, action);
    }

    private void Favorite_Click(object sender, RoutedEventArgs e)
    {
        if (ChannelList.SelectedItem is not Channel channel)
            return;

        var makeFavorite = !_favorites.IsFavorite(channel);
        if (!_favorites.TrySetFavorite(channel, makeFavorite))
        {
            SourceStatus.Text = "Favorites could not be saved locally.";
            return;
        }

        SourceStatus.Text = makeFavorite ? "Added to favorites." : "Removed from favorites.";
        RefreshChannels();
        if (!makeFavorite && FavoritesOnly.IsChecked == true)
            ChannelList.SelectedItem = null;
        UpdateFavoriteButton();
    }

    private void ChannelList_PreviewMouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        if (e.OriginalSource is DependencyObject element &&
            ItemsControl.ContainerFromElement(ChannelList, element) is ListBoxItem { Content: Channel channel } &&
            ReferenceEquals(ChannelList.SelectedItem, channel) && !ReferenceEquals(channel, _activeChannel))
            StartPlayback(channel);
    }

    private void ChannelList_KeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter && ChannelList.SelectedItem is Channel channel && !ReferenceEquals(channel, _activeChannel))
        {
            StartPlayback(channel);
            e.Handled = true;
        }
    }

    private async void StartPlayback(Channel channel)
    {
        StopPlayback();
        var version = Interlocked.Increment(ref _playbackVersion);
        _activeChannel = channel;
        _fallbackAttempted = false;
        _directVideoConfirmed = false;
        _activeAttemptKind = PlaybackAttemptKind.Primary;
        CurrentTitle.Text = channel.Name;
        PlaybackStatus.Visibility = Visibility.Collapsed;
        IdlePanel.Visibility = Visibility.Collapsed;
        LoadingPanel.Visibility = Visibility.Visible;
        PlaybackErrorPanel.Visibility = Visibility.Collapsed;
        _ = RefreshProgramGuideAsync(channel, version);
        await StartPlaybackAttemptAsync(channel, channel.StreamUri, version, PlaybackAttemptKind.Primary);
    }

    private void ReplaceProgramGuide(IReadOnlyList<Channel> channels)
    {
        CancelProgramGuideSelection();
        var previous = _programGuide;
        _programGuide = new ProgramGuideService(channels);
        previous?.Dispose();
        _programGuide.StartBackgroundLoads();
    }

    private async Task RefreshProgramGuideAsync(Channel channel, long playbackVersion)
    {
        var service = _programGuide;
        if (service is null || channel.Guide is null || !IsCurrentSelection(playbackVersion, channel))
        {
            ClearProgramGuideDisplay();
            return;
        }

        var request = new CancellationTokenSource();
        var previous = _guideSelection;
        _guideSelection = request;
        previous?.Cancel();
        previous?.Dispose();
        try
        {
            var listings = await service.GetListingsAsync(channel, request.Token);
            if (request.IsCancellationRequested || !ReferenceEquals(service, _programGuide) ||
                !IsCurrentSelection(playbackVersion, channel))
                return;

            _activeGuideListings = listings;
            _lastGuideFetchUtc = DateTimeOffset.UtcNow;
            UpdateProgramGuideDisplay();
            // Keep retry/refresh ticks alive while this guide-backed channel is active;
            // transient failures remain hidden and can recover without a reselect.
            _guideClock.Start();
        }
        catch (OperationCanceledException) when (request.IsCancellationRequested)
        {
        }
        catch (Exception ex) when (ex is HttpRequestException or IOException or InvalidDataException)
        {
            if (ReferenceEquals(request, _guideSelection) && IsCurrentSelection(playbackVersion, channel))
                ClearProgramGuideDisplay();
        }
        finally
        {
            if (ReferenceEquals(request, _guideSelection))
                _guideSelection = null;
            request.Dispose();
        }
    }

    private void GuideClock_Tick(object? sender, EventArgs e)
    {
        UpdateProgramGuideDisplay();
        if (_guideSelection is null && _activeChannel is not null &&
            DateTimeOffset.UtcNow - _lastGuideFetchUtc >= TimeSpan.FromMinutes(4))
            _ = RefreshProgramGuideAsync(_activeChannel, Interlocked.Read(ref _playbackVersion));
    }

    private void UpdateProgramGuideDisplay()
    {
        if (_activeChannel is null || _activeGuideListings.Count == 0)
        {
            ClearProgramGuideDisplay();
            return;
        }

        var now = DateTimeOffset.UtcNow;
        var current = _activeGuideListings
            .Where(listing => listing.StartUtc <= now && listing.StopUtc > now)
            .OrderByDescending(listing => listing.StartUtc)
            .FirstOrDefault();
        var next = _activeGuideListings
            .Where(listing => listing.StartUtc > now)
            .OrderBy(listing => listing.StartUtc)
            .FirstOrDefault();

        if (current is null && next is null)
        {
            ClearProgramGuideDisplay();
            return;
        }

        NowProgram.Text = current is null ? string.Empty : $"Now: {current.Title}";
        NowProgram.ToolTip = current?.Title;
        NowProgramRow.Visibility = current is null ? Visibility.Collapsed : Visibility.Visible;
        NowProgramElapsed.Text = string.Empty;
        if (current is not null)
        {
            var elapsedMinutes = (long)(now - current.StartUtc).TotalMinutes;
            NowProgramElapsed.Text = elapsedMinutes < 60
                ? $"{elapsedMinutes}m elapsed"
                : $"{elapsedMinutes / 60}h {elapsedMinutes % 60:00}m elapsed";
        }
        NextProgram.Text = next is null
            ? string.Empty
            : $"Next {next.StartUtc.ToLocalTime():t}: {next.Title}";
        NextProgram.ToolTip = next?.Title;
        NextProgram.Visibility = next is null ? Visibility.Collapsed : Visibility.Visible;
        Grid.SetColumnSpan(NowProgramRow, next is null ? 2 : 1);
        Grid.SetColumn(NextProgram, current is null ? 0 : 1);
        Grid.SetColumnSpan(NextProgram, current is null ? 2 : 1);
        Grid.SetColumnSpan(CurrentTitle, 1);
        ProgramGuidePanel.Visibility = Visibility.Visible;
    }

    private void CancelProgramGuideSelection()
    {
        var request = _guideSelection;
        _guideSelection = null;
        request?.Cancel();
        request?.Dispose();
        _guideClock.Stop();
        _activeGuideListings = Array.Empty<ProgramListing>();
        _lastGuideFetchUtc = default;
        ClearProgramGuideDisplay();
    }

    private void ClearProgramGuideDisplay()
    {
        NowProgram.Text = string.Empty;
        NowProgram.ToolTip = null;
        NowProgramElapsed.Text = string.Empty;
        NowProgramRow.Visibility = Visibility.Collapsed;
        NextProgram.Text = string.Empty;
        NextProgram.ToolTip = null;
        NextProgram.Visibility = Visibility.Collapsed;
        ProgramGuidePanel.Visibility = Visibility.Collapsed;
        Grid.SetColumnSpan(CurrentTitle, 2);
    }

    private async Task StartPlaybackAttemptAsync(
        Channel channel, Uri streamUri, long version, PlaybackAttemptKind kind)
    {
        var attemptVersion = Interlocked.Increment(ref _attemptVersion);
        _activeAttemptKind = kind;
        try
        {
            var sourceAttempt = await CreateMediaSourceAsync(channel, streamUri);
            if (!IsCurrentAttempt(version, attemptVersion, channel))
            {
                sourceAttempt.Dispose();
                return;
            }

            _mediaSource = sourceAttempt.Source;
            _adaptiveMediaSource = sourceAttempt.AdaptiveSource;
            _adaptiveHttpClient = sourceAttempt.HttpClient;
            var playbackItem = new MediaPlaybackItem(sourceAttempt.Source);
            _playbackItem = playbackItem;
            var player = new MediaPlayer
            {
                AutoPlay = false,
                Volume = VolumeSlider.Value / 100.0,
                IsMuted = _muted
            };
            _player = player;
            player.MediaOpened += (_, _) => UpdatePlayback(version, attemptVersion, () =>
            {
                ShowVideoWhenAvailable(player);
                ConfirmDirectVideoIfAvailable(player, attemptVersion);
                if (kind != PlaybackAttemptKind.DirectFallback || _directVideoConfirmed)
                {
                    PlaybackStatus.Visibility = Visibility.Collapsed;
                    LoadingPanel.Visibility = Visibility.Collapsed;
                }
                UpdateEncodingReadout(player, playbackItem, delayedVideoNotice: false);
                UpdateEncodingDelay(version, attemptVersion, player, playbackItem);
            });
            player.MediaFailed += (_, args) => UpdatePlayback(version, attemptVersion, () =>
                HandleAttemptFailure(channel, version, attemptVersion, kind));
            player.MediaEnded += (_, _) => UpdatePlayback(version, attemptVersion, () =>
                HandleAttemptEnded(channel, version, attemptVersion, kind));
            player.PlaybackSession.NaturalVideoSizeChanged += (_, _) => UpdatePlayback(version, attemptVersion, () =>
            {
                ShowVideoWhenAvailable(player);
                ConfirmDirectVideoIfAvailable(player, attemptVersion);
                UpdateEncodingReadout(player, playbackItem, delayedVideoNotice: false);
            });
            player.PlaybackSession.PlaybackStateChanged += (_, _) => UpdatePlayback(version, attemptVersion, () =>
            {
                ShowVideoWhenAvailable(player);
                ConfirmDirectVideoIfAvailable(player, attemptVersion);
                UpdateEncodingDelay(version, attemptVersion, player, playbackItem);
            });
            playbackItem.AudioTracksChanged += (_, _) => UpdatePlayback(version, attemptVersion, () =>
            {
                UpdateEncodingReadout(player, playbackItem, delayedVideoNotice: false);
                UpdateEncodingDelay(version, attemptVersion, player, playbackItem);
            });
            playbackItem.VideoTracksChanged += (_, _) =>
                UpdatePlayback(version, attemptVersion, () => UpdateEncodingReadout(player, playbackItem, delayedVideoNotice: false));
            playbackItem.AudioTracks.SelectedIndexChanged += (_, _) =>
                UpdatePlayback(version, attemptVersion, () => UpdateEncodingReadout(player, playbackItem, delayedVideoNotice: false));
            playbackItem.VideoTracks.SelectedIndexChanged += (_, _) =>
                UpdatePlayback(version, attemptVersion, () => UpdateEncodingReadout(player, playbackItem, delayedVideoNotice: false));

            Video.AttachPlayer(player);
            player.Source = playbackItem;
            player.Play();
            if (kind == PlaybackAttemptKind.DirectFallback)
                StartTransportTimeout(channel, version, attemptVersion);
        }
        catch (Exception)
        {
            if (!IsCurrentAttempt(version, attemptVersion, channel))
                return;
            if (kind == PlaybackAttemptKind.DirectFallback)
                await RestorePrimaryTransportAsync(channel, version, attemptVersion);
            else
                ShowPlaybackError(channel.Name);
        }
    }

    private async Task<MediaSourceAttempt> CreateMediaSourceAsync(Channel channel, Uri streamUri)
    {
        if (!IsHlsUri(streamUri))
            return new MediaSourceAttempt(MediaSource.CreateFromUri(streamUri), null, null);

        var client = new Windows.Web.Http.HttpClient();
        AdaptiveMediaSource? adaptiveSource = null;
        MediaSource? source = null;
        try
        {
            client.DefaultRequestHeaders.UserAgent.ParseAdd("ToddTV/1.0 (Windows Playback)");
            if (!string.IsNullOrWhiteSpace(channel.UserAgent))
            {
                client.DefaultRequestHeaders.UserAgent.Clear();
                client.DefaultRequestHeaders.UserAgent.ParseAdd(channel.UserAgent);
            }
            if (!string.IsNullOrWhiteSpace(channel.Referrer) && Uri.TryCreate(channel.Referrer, UriKind.Absolute, out var referrer))
                client.DefaultRequestHeaders.Referer = referrer;

            var result = await AdaptiveMediaSource.CreateFromUriAsync(streamUri, client);
            adaptiveSource = result.MediaSource;
            if (result.Status != AdaptiveMediaSourceCreationStatus.Success || adaptiveSource is null)
                throw new InvalidOperationException($"Windows adaptive media could not open this HLS stream ({result.Status}).");

            source = MediaSource.CreateFromAdaptiveMediaSource(adaptiveSource);
            return new MediaSourceAttempt(source, adaptiveSource, client);
        }
        catch
        {
            source?.Dispose();
            adaptiveSource?.Dispose();
            client.Dispose();
            throw;
        }
    }

    private static bool IsHlsUri(Uri uri) =>
        uri.AbsolutePath.EndsWith(".m3u8", StringComparison.OrdinalIgnoreCase);

    private bool IsCurrentAttempt(long version, long attemptVersion, Channel channel) =>
        version == Interlocked.Read(ref _playbackVersion) &&
        attemptVersion == Interlocked.Read(ref _attemptVersion) &&
        ReferenceEquals(_activeChannel, channel);

    private void UpdatePlayback(long version, long attemptVersion, Action update)
    {
        _ = Dispatcher.BeginInvoke(() =>
        {
            if (_activeChannel is not null && version == _playbackVersion && attemptVersion == _attemptVersion)
                update();
        });
    }

    private void ShowVideoWhenAvailable(MediaPlayer player)
    {
        if (ReferenceEquals(player, _player) &&
            player.PlaybackSession.NaturalVideoWidth > 0 &&
            player.PlaybackSession.NaturalVideoHeight > 0 &&
            player.PlaybackSession.PlaybackState == MediaPlaybackState.Playing)
            Video.SetPresentationVisible(true);
    }

    private void ConfirmDirectVideoIfAvailable(MediaPlayer player, long attemptVersion)
    {
        if (_activeAttemptKind != PlaybackAttemptKind.DirectFallback ||
            attemptVersion != Interlocked.Read(ref _attemptVersion) ||
            !ReferenceEquals(player, _player) ||
            player.PlaybackSession.PlaybackState != MediaPlaybackState.Playing ||
            player.PlaybackSession.NaturalVideoWidth == 0 ||
            player.PlaybackSession.NaturalVideoHeight == 0)
            return;

        _directVideoConfirmed = true;
        CancelTransportTimeout();
        LoadingPanel.Visibility = Visibility.Collapsed;
        PlaybackStatus.Visibility = Visibility.Collapsed;
    }

    private void UpdateEncodingDelay(
        long version, long attemptVersion, MediaPlayer player, MediaPlaybackItem playbackItem)
    {
        CancelEncodingDelay();
        if (!ReferenceEquals(player, _player) || player.PlaybackSession.PlaybackState != MediaPlaybackState.Playing)
            return;

        var request = new CancellationTokenSource();
        _encodingDelay = request;
        _ = ShowDelayedVideoNoticeAsync(version, attemptVersion, player, playbackItem, request);
    }

    private async Task ShowDelayedVideoNoticeAsync(
        long version, long attemptVersion, MediaPlayer player, MediaPlaybackItem playbackItem, CancellationTokenSource request)
    {
        try
        {
            await Task.Delay(TimeSpan.FromSeconds(5), request.Token);
            await Dispatcher.InvokeAsync(() =>
            {
                if (!request.IsCancellationRequested &&
                    version == Interlocked.Read(ref _playbackVersion) &&
                    attemptVersion == Interlocked.Read(ref _attemptVersion) &&
                    ReferenceEquals(player, _player) &&
                    ReferenceEquals(playbackItem, _playbackItem) &&
                    player.PlaybackSession.PlaybackState == MediaPlaybackState.Playing)
                {
                    if (ShouldTryDirectTransport(player, playbackItem))
                        _ = TryDirectTransportAsync(_activeChannel!, version, attemptVersion);
                    else if (_activeAttemptKind != PlaybackAttemptKind.DirectFallback)
                        UpdateEncodingReadout(player, playbackItem, delayedVideoNotice: true);
                }
            });
        }
        catch (OperationCanceledException) when (request.IsCancellationRequested)
        {
        }
        finally
        {
            if (ReferenceEquals(_encodingDelay, request))
                _encodingDelay = null;
            request.Dispose();
        }
    }

    private bool ShouldTryDirectTransport(MediaPlayer player, MediaPlaybackItem playbackItem) =>
        _activeAttemptKind == PlaybackAttemptKind.Primary &&
        !_fallbackAttempted &&
        _activeChannel?.AlternateStreamUri is not null &&
        SelectedOrFirstAudioTrack(playbackItem) is not null &&
        player.PlaybackSession.NaturalVideoWidth == 0 &&
        player.PlaybackSession.NaturalVideoHeight == 0;

    private async Task TryDirectTransportAsync(Channel channel, long version, long attemptVersion)
    {
        if (!IsCurrentAttempt(version, attemptVersion, channel) ||
            _activeAttemptKind != PlaybackAttemptKind.Primary ||
            _fallbackAttempted ||
            channel.AlternateStreamUri is null)
            return;

        _fallbackAttempted = true;
        _activeAttemptKind = PlaybackAttemptKind.DirectFallback;
        ReleasePlaybackResources();
        if (!IsCurrentSelection(version, channel))
            return;

        ClearEncodingReadout();
        Video.SetPresentationVisible(false);
        IdlePanel.Visibility = Visibility.Collapsed;
        PlaybackErrorPanel.Visibility = Visibility.Collapsed;
        LoadingPanel.Visibility = Visibility.Visible;
        PlaybackStatus.Text = "Trying direct transport for video…";
        PlaybackStatus.Visibility = Visibility.Visible;

        await Task.Delay(TimeSpan.FromMilliseconds(250));
        if (!IsCurrentSelection(version, channel))
            return;
        await StartPlaybackAttemptAsync(channel, channel.AlternateStreamUri, version, PlaybackAttemptKind.DirectFallback);
    }

    private async Task RestorePrimaryTransportAsync(Channel channel, long version, long attemptVersion)
    {
        if (!IsCurrentAttempt(version, attemptVersion, channel) ||
            _activeAttemptKind != PlaybackAttemptKind.DirectFallback ||
            _directVideoConfirmed)
            return;

        _activeAttemptKind = PlaybackAttemptKind.RestoredPrimary;
        ReleasePlaybackResources();
        if (!IsCurrentSelection(version, channel))
            return;

        ClearEncodingReadout();
        Video.SetPresentationVisible(false);
        IdlePanel.Visibility = Visibility.Collapsed;
        PlaybackErrorPanel.Visibility = Visibility.Collapsed;
        LoadingPanel.Visibility = Visibility.Visible;
        PlaybackStatus.Text = "Direct transport had no video; restoring audio…";
        PlaybackStatus.Visibility = Visibility.Visible;

        await Task.Delay(TimeSpan.FromMilliseconds(250));
        if (!IsCurrentSelection(version, channel))
            return;
        await StartPlaybackAttemptAsync(channel, channel.StreamUri, version, PlaybackAttemptKind.RestoredPrimary);
    }

    private bool IsCurrentSelection(long version, Channel channel) =>
        version == Interlocked.Read(ref _playbackVersion) && ReferenceEquals(_activeChannel, channel);

    private void StartTransportTimeout(Channel channel, long version, long attemptVersion)
    {
        CancelTransportTimeout();
        var request = new CancellationTokenSource();
        _transportTimeout = request;
        _ = HandleTransportTimeoutAsync(channel, version, attemptVersion, request);
    }

    private async Task HandleTransportTimeoutAsync(
        Channel channel, long version, long attemptVersion, CancellationTokenSource request)
    {
        try
        {
            await Task.Delay(TimeSpan.FromSeconds(12), request.Token);
            await Dispatcher.InvokeAsync(() =>
            {
                if (!request.IsCancellationRequested &&
                    IsCurrentAttempt(version, attemptVersion, channel) &&
                    _activeAttemptKind == PlaybackAttemptKind.DirectFallback &&
                    !_directVideoConfirmed)
                    _ = RestorePrimaryTransportAsync(channel, version, attemptVersion);
            });
        }
        catch (OperationCanceledException) when (request.IsCancellationRequested)
        {
        }
        finally
        {
            if (ReferenceEquals(_transportTimeout, request))
                _transportTimeout = null;
            request.Dispose();
        }
    }

    private void HandleAttemptFailure(
        Channel channel, long version, long attemptVersion, PlaybackAttemptKind kind)
    {
        if (kind == PlaybackAttemptKind.DirectFallback && !_directVideoConfirmed)
            _ = RestorePrimaryTransportAsync(channel, version, attemptVersion);
        else
            ShowPlaybackError(channel.Name);
    }

    private void HandleAttemptEnded(
        Channel channel, long version, long attemptVersion, PlaybackAttemptKind kind)
    {
        if (kind == PlaybackAttemptKind.DirectFallback && !_directVideoConfirmed)
            _ = RestorePrimaryTransportAsync(channel, version, attemptVersion);
        else
            SetIdle("Playback ended.");
    }

    private void UpdateEncodingReadout(MediaPlayer player, MediaPlaybackItem playbackItem, bool delayedVideoNotice)
    {
        if (!ReferenceEquals(player, _player) || !ReferenceEquals(playbackItem, _playbackItem))
            return;

        var videoTrack = SelectedOrFirstVideoTrack(playbackItem);
        var audioTrack = SelectedOrFirstAudioTrack(playbackItem);
        var videoProperties = TryGetVideoProperties(videoTrack);
        var audioProperties = TryGetAudioProperties(audioTrack);
        var naturalWidth = player.PlaybackSession.NaturalVideoWidth;
        var naturalHeight = player.PlaybackSession.NaturalVideoHeight;
        var hasVideoOutput = naturalWidth > 0 && naturalHeight > 0;
        if (hasVideoOutput)
            _videoNoticeMatured = false;
        else if (delayedVideoNotice)
            _videoNoticeMatured = true;
        var width = hasVideoOutput ? naturalWidth : videoProperties?.Width ?? 0;
        var height = hasVideoOutput ? naturalHeight : videoProperties?.Height ?? 0;
        var video = DescribeVideo(videoProperties, width, height);
        var audio = DescribeAudio(audioProperties);

        string text;
        if (hasVideoOutput)
        {
            text = JoinEncoding(video, audio);
        }
        else if (!_videoNoticeMatured)
        {
            text = JoinEncoding(video, audio);
        }
        else if (audioTrack is not null || audioProperties is not null)
        {
            var audioDescription = audio ?? "Audio playing";
            if (IsUnsupportedVideoTrack(videoTrack))
                text = $"{audioDescription} · {video ?? "Video"} unsupported by Windows";
            else if (videoTrack is not null)
                text = $"{audioDescription} · {video ?? "Video track"}; no video output reported";
            else
                text = $"{audioDescription} · no video track reported";
        }
        else
        {
            text = "Encoding unreported · no video output reported";
        }

        EncodingInfo.Text = text;
        EncodingInfo.ToolTip = text;
        EncodingInfo.Visibility = string.IsNullOrWhiteSpace(text) ? Visibility.Collapsed : Visibility.Visible;
    }

    private static Windows.Media.Core.VideoTrack? SelectedOrFirstVideoTrack(MediaPlaybackItem item)
    {
        try
        {
            var tracks = item.VideoTracks;
            if (tracks.Count == 0)
                return null;
            var selected = tracks.SelectedIndex;
            return selected >= 0 && selected < tracks.Count ? tracks[selected] : tracks[0];
        }
        catch (Exception)
        {
            return null;
        }
    }

    private static Windows.Media.Core.AudioTrack? SelectedOrFirstAudioTrack(MediaPlaybackItem item)
    {
        try
        {
            var tracks = item.AudioTracks;
            if (tracks.Count == 0)
                return null;
            var selected = tracks.SelectedIndex;
            return selected >= 0 && selected < tracks.Count ? tracks[selected] : tracks[0];
        }
        catch (Exception)
        {
            return null;
        }
    }

    private static Windows.Media.MediaProperties.VideoEncodingProperties? TryGetVideoProperties(Windows.Media.Core.VideoTrack? track)
    {
        try { return track?.GetEncodingProperties(); }
        catch (Exception) { return null; }
    }

    private static Windows.Media.MediaProperties.AudioEncodingProperties? TryGetAudioProperties(Windows.Media.Core.AudioTrack? track)
    {
        try { return track?.GetEncodingProperties(); }
        catch (Exception) { return null; }
    }

    private static string? DescribeVideo(Windows.Media.MediaProperties.VideoEncodingProperties? properties, uint width, uint height)
    {
        if (properties is null && (width == 0 || height == 0))
            return null;
        var codec = NormalizeSubtype(properties?.Subtype, video: true) ?? "Video";
        return width > 0 && height > 0 ? $"{codec} {width}×{height}" : codec;
    }

    private static string? DescribeAudio(Windows.Media.MediaProperties.AudioEncodingProperties? properties)
    {
        if (properties is null)
            return null;
        var codec = NormalizeSubtype(properties.Subtype, video: false) ?? "Audio";
        return properties.SampleRate >= 1000
            ? $"{codec} {properties.SampleRate / 1000.0:0.#} kHz"
            : codec;
    }

    private static string? NormalizeSubtype(string? subtype, bool video)
    {
        if (string.IsNullOrWhiteSpace(subtype))
            return null;
        var value = subtype!.Trim().ToUpperInvariant();
        var key = value.Replace("-", string.Empty).Replace("_", string.Empty).Replace(".", string.Empty).Replace(" ", string.Empty);
        return key switch
        {
            "H264" or "H264ES" or "AVC1" or "AVC1ES" => "H.264",
            "H265" or "H265ES" or "HEVC" or "HEVCES" or "HEV1" or "HEV1ES" or "HVC1" or "HVC1ES" => "HEVC",
            "MPEG2" or "MPG2" => "MPEG-2",
            "VP80" or "VP8" => "VP8",
            "VP90" or "VP9" => "VP9",
            "AV01" => "AV1",
            "AAC" or "ADTS" => "AAC",
            "MP3" => "MP3",
            "AC3" => "Dolby AC-3",
            "EAC3" => "Dolby E-AC-3",
            "OPUS" => "Opus",
            "FLAC" => "FLAC",
            "PCM" => "PCM",
            _ when value.Length <= 12 => value,
            _ => video ? "Video" : "Audio"
        };
    }

    private static string JoinEncoding(string? video, string? audio) =>
        video is not null && audio is not null ? $"{video} · {audio}" : video ?? audio ?? string.Empty;

    private static bool IsUnsupportedVideoTrack(Windows.Media.Core.VideoTrack? track)
    {
        try
        {
            return track?.SupportInfo.DecoderStatus is
                MediaDecoderStatus.UnsupportedSubtype or MediaDecoderStatus.UnsupportedEncoderProperties;
        }
        catch (Exception)
        {
            return false;
        }
    }

    private void ClearEncodingReadout()
    {
        EncodingInfo.Text = string.Empty;
        EncodingInfo.ToolTip = null;
        EncodingInfo.Visibility = Visibility.Collapsed;
    }

    private void CancelEncodingDelay()
    {
        var request = _encodingDelay;
        _encodingDelay = null;
        request?.Cancel();
    }

    private void CancelTransportTimeout()
    {
        var request = _transportTimeout;
        _transportTimeout = null;
        request?.Cancel();
    }

    private void ReleasePlaybackResources()
    {
        Interlocked.Increment(ref _attemptVersion);
        CancelEncodingDelay();
        CancelTransportTimeout();
        _videoNoticeMatured = false;
        ClearEncodingReadout();
        Video.SetPresentationVisible(false);
        var player = _player;
        _player = null;
        if (player is not null)
        {
            player.Pause();
            player.Source = null;
        }
        Video.DetachPlayer();
        player?.Dispose();
        _playbackItem = null;
        _mediaSource?.Dispose();
        _mediaSource = null;
        _adaptiveMediaSource?.Dispose();
        _adaptiveMediaSource = null;
        _adaptiveHttpClient?.Dispose();
        _adaptiveHttpClient = null;
    }

    private void StopPlayback()
    {
        Interlocked.Increment(ref _playbackVersion);
        _activeChannel = null;
        CancelProgramGuideSelection();
        _activeAttemptKind = PlaybackAttemptKind.None;
        _fallbackAttempted = false;
        _directVideoConfirmed = false;
        ReleasePlaybackResources();
    }

    private void SetIdle(string status)
    {
        StopPlayback();
        IdlePanel.Visibility = Visibility.Visible;
        LoadingPanel.Visibility = Visibility.Collapsed;
        PlaybackErrorPanel.Visibility = Visibility.Collapsed;
        CurrentTitle.Text = "Player";
        PlaybackStatus.Text = status;
        PlaybackStatus.Visibility = Visibility.Visible;
    }

    private void ShowPlaybackError(string channelName)
    {
        StopPlayback();
        IdlePanel.Visibility = Visibility.Collapsed;
        LoadingPanel.Visibility = Visibility.Collapsed;
        PlaybackErrorChannel.Text = channelName;
        PlaybackErrorPanel.Visibility = Visibility.Visible;
        CurrentTitle.Text = "Playback error";
        PlaybackStatus.Visibility = Visibility.Collapsed;
    }

    private void Mute_Click(object sender, RoutedEventArgs e)
    {
        if (_player is null)
        {
            _muted = !_muted;
        }
        else
        {
            _player.IsMuted = !_player.IsMuted;
            _muted = _player.IsMuted;
        }
        MuteButton.Content = _muted ? "Unmute" : "Mute";
    }

    private void VolumeSlider_ValueChanged(object sender, RoutedPropertyChangedEventArgs<double> e)
    {
        if (_player is not null)
            _player.Volume = e.NewValue / 100.0;
    }

    private void Fullscreen_Click(object sender, RoutedEventArgs e) => ToggleFullscreen();

    private void Window_KeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Escape && _fullscreen)
        {
            ToggleFullscreen();
            e.Handled = true;
        }
    }

    private void ToggleFullscreen()
    {
        if (!_fullscreen)
            _previousWindowState = WindowState;

        _fullscreen = !_fullscreen;
        var chrome = _fullscreen ? Visibility.Collapsed : Visibility.Visible;
        Library.Visibility = chrome;
        LibraryColumn.Width = _fullscreen ? new GridLength(0) : new GridLength(316);
        GutterColumn.Width = _fullscreen ? new GridLength(0) : new GridLength(16);
        Root.Margin = _fullscreen ? new Thickness(0) : new Thickness(22);
        WindowStyle = _fullscreen ? WindowStyle.None : WindowStyle.SingleBorderWindow;
        WindowState = _fullscreen ? WindowState.Maximized : _previousWindowState;
        FullscreenButton.Content = _fullscreen ? "Exit fullscreen" : "Fullscreen";
        FullscreenButton.Focus();
    }

    private void Window_Closing(object? sender, CancelEventArgs e)
    {
        _playlistLoad?.Cancel();
        _programGuide?.Dispose();
        _programGuide = null;
        StopPlayback();
        Video.Dispose();
    }

    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(IntPtr window, int attribute, ref int value, int size);

    private enum PlaybackAttemptKind
    {
        None,
        Primary,
        DirectFallback,
        RestoredPrimary
    }

    private sealed class MediaSourceAttempt(
        MediaSource source,
        AdaptiveMediaSource? adaptiveSource,
        Windows.Web.Http.HttpClient? httpClient) : IDisposable
    {
        public MediaSource Source { get; } = source;
        public AdaptiveMediaSource? AdaptiveSource { get; } = adaptiveSource;
        public Windows.Web.Http.HttpClient? HttpClient { get; } = httpClient;

        public void Dispose()
        {
            Source.Dispose();
            AdaptiveSource?.Dispose();
            HttpClient?.Dispose();
        }
    }
}
