import Foundation
import Observation
import ToddTVCore

/// The library's state: the catalog load, and a `ChannelLibrary` for the filters, selection and favorites. The
/// model adds what the Core type leaves out: loading the startup catalog, the source name and status line,
/// the numbers beside the sidebar's rows, and calling out to the player.
@MainActor
@Observable
final class LibraryModel {
    /// How the catalog load is going, for the dot beside the status line.
    enum LoadPhase {
        case loading
        case loaded
        case failed
    }

    // Hand-off points wired by AppModel.
    /// Is this channel the one the player is currently on? (`ReferenceEquals(channel, _activeChannel)`)
    @ObservationIgnored var isActiveChannel: (Channel) -> Bool = { _ in false }
    /// Start (or restart) playback of a channel (`StartPlayback`).
    @ObservationIgnored var onPlay: (Channel) -> Void = { _ in }
    /// A new catalog is on screen (`ReplaceProgramGuide(entries)`). After a reload its channels are new ones,
    /// even for the same entries: what holds a channel has to find it again (`ChannelCatalog.counterpart(of:)`).
    @ObservationIgnored var onCatalogLoaded: (ChannelCatalog) -> Void = { _ in }

    /// The line under the sidebar (`SourceStatus`).
    var sourceStatus = "Loading channels…"
    /// What the sidebar calls the catalog ("IPTV-org English"), once the status line has named it.
    private(set) var sourceName: String?
    private(set) var loadPhase = LoadPhase.loading
    /// The counts beside the sidebar's rows.
    private(set) var summary = SidebarSummary.empty
    /// How the catalog's group names read: a prefix every playlist group shares is left out
    /// (`ChannelGroupDisplay`). The full names are what everything else uses.
    private(set) var groupNames = ChannelGroupDisplay.whole
    private var searchDraft = ""
    private var searchTask: Task<Void, Never>?
    private static let bigCatalogChannelCount = 5_000
    private static let typingPause = Duration.milliseconds(150)

    private(set) var library: ChannelLibrary

    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var isShutDown = false
    @ObservationIgnored private var loadTask: Task<StartupCatalogResult, Never>?
    /// Counts the loads that have begun. A load whose number is no longer the latest has been replaced, and
    /// its result is dropped (`_playlistLoadGeneration`).
    @ObservationIgnored private var loadGeneration = 0
    /// A catalog is on screen (`_channels is not null`): a failed load keeps it.
    @ObservationIgnored private var hasCatalog = false
    /// The name the latest load's status lines gave the source, held back while an older catalog is on screen.
    @ObservationIgnored private var pendingSourceName: String?
    /// Whether an `xtream.json` existed at the latest finished load; nil until the first one finishes.
    private var hasSourcesFile: Bool?

    /// The sidebar's footer invites the person to add their provider while no `xtream.json` exists, so only the
    /// public list is loaded. Not before the first load has said.
    var invitesToAddProvider: Bool { hasSourcesFile == false }

    /// The first load has finished, whichever way: the footer shows its gear from then on.
    var hasLoadedOnce: Bool { hasSourcesFile != nil }

    /// The favorites file's store, shared with `library`, so a load can count the favorites in the catalog.
    @ObservationIgnored private let favoritesStore: FavoritesStore

    init() {
        let store = FavoritesStore(fileURL: Self.favoritesFileURL())
        favoritesStore = store
        library = ChannelLibrary(favorites: store)
    }

    private static func favoritesFileURL() -> URL {
        #if DEBUG
        if let directory = DebugLaunch.supportDirectory {
            return directory.appendingPathComponent("favorites.json")
        }
        #endif
        return FavoritesStore.defaultFileURL()
    }

    // MARK: - Loading

    /// The startup catalog load (`Window_Loaded` → `LoadStartupPlaylistAsync`). Runs once.
    func start() async {
        guard !hasStarted else { return }
        hasStarted = true
        await load()
    }

    /// The Settings window changed the sources: run the startup flow again. A load still in flight is cancelled
    /// and its result dropped. When it works, the new catalog replaces the old one and the player gets a fresh
    /// guide; what is playing keeps playing. When it fails, the channels on screen stay and the status says so.
    func reload() {
        hasStarted = true
        Task { await load() }
    }

    /// One catalog load, for the first start and every reload.
    private func load() async {
        loadTask?.cancel()
        loadGeneration += 1
        let generation = loadGeneration
        // With a catalog on screen the load must not swap in the public list when the person's sources fail.
        let hadCatalog = hasCatalog
        pendingSourceName = nil
        loadPhase = .loading

        let loader = Self.makeLoader()

        // The status callback runs wherever the load happens to be, and its texts have to reach the
        // screen in the order they were sent. A stream keeps that order and hands them to the main actor.
        let (statuses, sendStatus) = AsyncStream<String>.makeStream()
        let load = Task.detached(priority: .userInitiated) {
            await loader(!hadCatalog) { sendStatus.yield($0) }
        }
        loadTask = load
        let showStatuses = Task {
            for await text in statuses {
                // A replaced load may still have texts in the stream.
                guard generation == loadGeneration else { continue }
                sourceStatus = text
                // While an older catalog is on screen, "Loading Configured playlists…" must not rename it: the
                // name waits until the new catalog is shown.
                if let name = SourceStatus.sourceName(in: text) {
                    if hadCatalog { pendingSourceName = name } else { sourceName = name }
                }
            }
        }

        let result = await withTaskCancellationHandler { await load.value } onCancel: { load.cancel() }
        sendStatus.finish()
        await showStatuses.value
        let outcome = CatalogReload.outcome(
            for: result, isCurrent: generation == loadGeneration && !isShutDown, hasCatalog: hadCatalog)

        switch outcome {
        case .discard:
            return
        case .failed:
            finishLoad(result)
            loadPhase = .failed
        case .keep(let status):
            finishLoad(result)
            sourceStatus = status
            loadPhase = .loaded
        case .replace(let channels):
            finishLoad(result)
            await show(channels, generation: generation)
        }
    }

    private func finishLoad(_ result: StartupCatalogResult) {
        loadTask = nil
        hasSourcesFile = result.hasSourcesFile
    }

    /// Shows a freshly loaded catalog. What the person had picked stays picked where it still exists: the
    /// sidebar row, and what is typed in the search field.
    private func show(_ channels: [Channel], generation: Int) async {
        // Splitting and sorting the groups of a big catalog, hashing every channel's favorite identity, and
        // counting the groups is work for another thread; the main actor only receives the finished catalog.
        let (catalog, counts, groupNames) = await Task.detached(priority: .userInitiated) {
            let catalog = ChannelCatalog(channels: channels)
            return (catalog, SidebarSummary(catalog: catalog, favoritesCount: 0), ChannelGroupDisplay(groups: catalog.groups))
        }.value
        guard generation == loadGeneration, !isShutDown else { return }

        let selection = sidebarSelection
        let search = searchDraft
        library.load(catalog)
        sidebarSelection = selection.keptAfterReload(groups: library.groups)
        library.setSearchText(search)

        summary = counts
        self.groupNames = groupNames
        summary.favoritesCount = SidebarSummary.favoriteCount(in: catalog, favorites: favoritesStore)
        if let pendingSourceName { sourceName = pendingSourceName }
        hasCatalog = true
        loadPhase = .loaded
        onCatalogLoaded(catalog)
    }

    /// What loads the catalog: the real startup flow, or in a Debug build a playlist file named on the command
    /// line. Told whether the public list may stand in for sources that fail.
    private typealias Loader = @Sendable (Bool, @escaping @Sendable (String) -> Void) async -> StartupCatalogResult

    private static func makeLoader() -> Loader {
        #if DEBUG
        if let playlist = DebugLaunch.playlist {
            let debugLoader = DebugLaunch.loader(for: playlist)
            return { _, status in await debugLoader(status) }
        }
        #endif
        let startup = StartupCatalog(
            applicationSupportDirectory: SupportFiles.directory,
            demoPlaylistURL: Bundle.main.url(forResource: "public-starter", withExtension: "m3u")
                ?? Bundle.main.bundleURL.appendingPathComponent("public-starter.m3u"))
        return { fallbackToDefault, status in await startup.load(fallbackToDefault: fallbackToDefault, status: status) }
    }

    /// Cancel any catalog load in flight (`Window_Closing`).
    func shutDown() {
        isShutDown = true
        loadTask?.cancel()
        loadTask = nil
    }

    // MARK: - What the views edit

    /// What is in the search field. On a big catalog the list follows it `typingPause` after the last keystroke,
    /// not on every one, since filtering 30,000 channels takes about 60 ms (a few dropped frames per keystroke).
    /// A small catalog follows at once, and so does clearing the field.
    var searchText: String {
        get { searchDraft }
        set { type(newValue) }
    }

    /// Applies the typed search to the list now (Return or ↓ in the field).
    func applySearchNow() {
        searchTask?.cancel()
        searchTask = nil
        if library.searchText != searchDraft { library.setSearchText(searchDraft) }
    }

    private func type(_ text: String) {
        searchDraft = text
        searchTask?.cancel()
        searchTask = nil
        guard summary.allCount > Self.bigCatalogChannelCount, !text.isEmpty else { return applySearchNow() }
        searchTask = Task {
            try? await Task.sleep(for: Self.typingPause)
            guard !Task.isCancelled else { return }
            applySearchNow()
        }
    }

    /// The sidebar's one selection, kept in the library's group and favorites filters.
    var sidebarSelection: SidebarSelection {
        get { SidebarSelection(library: library) }
        set { newValue.apply(to: &library) }
    }

    /// The channel list's footer: "2,928 channels · All groups".
    var footerText: String {
        sidebarSelection.footerText(countText: library.countText, groupNames: groupNames)
    }

    // MARK: - Selection and playback

    /// The arrow keys moved the selection. Nothing plays until Return (or a click).
    func moveSelection(to channel: Channel?) {
        _ = library.select(channel, isActive: isActiveChannel)
    }

    /// A click on a row: select it and play it, unless the player is already on it. Clicking the selected row of
    /// a channel that failed or ended plays it again.
    func clickChannel(_ channel: Channel) {
        _ = library.select(channel, isActive: isActiveChannel)
        activateSelection()
    }

    /// Return or Enter in the channel list.
    func activateSelection() {
        if let channel = library.activateSelection(isActive: isActiveChannel) { onPlay(channel) }
    }

    /// Counts up whenever a favorite changes, so a view that shows a channel's favorite state looks again.
    private(set) var favoritesRevision = 0

    /// Whether `channel` is a favorite. Reading it in a view tracks `favoritesRevision`.
    func isFavorite(_ channel: Channel) -> Bool {
        _ = favoritesRevision
        return favoritesStore.isFavorite(channel)
    }

    /// Flips `channel`'s favorite (the playing channel for the star, or a row's channel for its context menu)
    /// and says what happened on the status line. Returns false when the favorites file could not be written.
    @discardableResult
    func toggleFavorite(of channel: Channel) -> Bool {
        let outcome = library.toggleFavorite(of: channel)
        sourceStatus = outcome.statusText
        switch outcome {
        case .added:
            summary.favoriteChanged(isFavorite: true)
            favoritesRevision += 1
            return true
        case .removed:
            summary.favoriteChanged(isFavorite: false)
            favoritesRevision += 1
            return true
        default:
            return false
        }
    }
}
