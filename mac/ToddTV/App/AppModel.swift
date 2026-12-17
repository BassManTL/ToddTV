import AppKit
import Observation
import SwiftUI
import ToddTVCore

/// Ties the library (the floating panel) to the player (the picture and the card), and holds what the window
/// itself does: the sidebar, the channel list or the guide, full screen and the controls that hide there. Port of
/// the glue in `MainWindow.xaml.cs`: the library decides what to play, the player plays it, and a newly loaded
/// catalog gives the player a fresh program guide.
@MainActor
@Observable
final class AppModel {
    let library: LibraryModel
    let player: PlayerController
    /// The guide grid: the window of time it shows, the clock and the selected show.
    let guide = GuideModel()

    /// The Library / groups column of the panel.
    private(set) var showsSidebar = true
    /// The channel list, or the TV guide.
    private(set) var mode = LibraryMode.channels
    /// True while the window is in native full screen (the panel and card controls hide, the picture fills it).
    private(set) var isFullscreen = false
    /// The pill and the card. Always true in a window; in full screen they hide when the pointer is still.
    private(set) var isChromeVisible = true
    /// The pointer is on the pill or the card, which keeps them up.
    var isPointerOverChrome = false
    /// A short message under the pill ("Added to favorites."), shown where the status line is out of sight.
    private(set) var toast: String?
    /// Set to ask the channel column to focus its search field, which clears it when it does.
    var pendingSearchFocus = false
    /// Counts up to ask the channel list to take the keyboard.
    private(set) var listFocusRequest = 0

    @ObservationIgnored private var lastActivity = Date()
    @ObservationIgnored private var isShutDown = false
    @ObservationIgnored private var chromeTimer: Task<Void, Never>?
    @ObservationIgnored private var toastTimer: Task<Void, Never>?

    init() {
        let player = PlayerController()
        let library = LibraryModel()
        self.player = player
        self.library = library
        library.isActiveChannel = { [unowned player] channel in player.activeChannel == channel }
        library.onPlay = { [unowned player] channel in player.play(channel) }
        library.onCatalogLoaded = { [unowned self] catalog in self.catalogLoaded(catalog) }
        #if DEBUG
        showsSidebar = !DebugLaunch.hidesSidebar
        mode = DebugLaunch.startsInGuide ? .guide : .channels
        #endif
    }

    /// Runs once when the window appears: the startup catalog load.
    func start() async {
        guide.startClock()
        await library.start()
        #if DEBUG
        applyDebugStateAfterLoad()
        #endif
    }

    /// The Settings window saved new sources: load the catalog again. What is playing keeps playing.
    func reloadSources() {
        library.reload()
    }

    /// A catalog is on screen, the first or a reloaded one. A reload makes every channel anew (new ids), so what
    /// held one of the old channels follows it into the new catalog: the channel playing goes on playing as its
    /// new self (its row is tinted, a click on it does not restart it, the card keeps its guide), and the guide's
    /// selected show stays selected. What the new catalog lacks keeps playing, or is unselected.
    private func catalogLoaded(_ catalog: ChannelCatalog) {
        let playing = player.activeChannel.flatMap(catalog.counterpart(of:))
        player.catalogLoaded(catalog.channels, playing: playing)
        guide.catalogReloaded(service: player.programGuide) { catalog.counterpart(of: $0) }
    }

    /// App quitting (⌘Q, or the main window closing): cancel loads, stop playback, stop the guide and proxy.
    /// Runs once; a second call does nothing.
    func shutDown() {
        guard !isShutDown else { return }
        isShutDown = true
        #if DEBUG
        DebugScript.noteShutDown()
        #endif
        guide.stopClock()
        library.shutDown()
        player.shutDown()
        chromeTimer?.cancel()
        toastTimer?.cancel()
    }

    // MARK: - Sidebar and guide

    func toggleSidebar() {
        guard !isFullscreen else { return }
        withAnimation(Theme.Layout.panelAnimation) { showsSidebar.toggle() }
    }

    func setMode(_ newMode: LibraryMode) {
        guard newMode != mode else { return }
        if newMode == .guide { prepareGuide() }
        withAnimation(Theme.Layout.panelAnimation) { mode = newMode }
    }

    /// "Full schedule →".
    func showGuide() {
        setMode(.guide)
    }

    /// The Guide is about to open: the clock is brought up to date, and when a channel is playing the grid
    /// scrolls to its row and selects the show it has on now.
    private func prepareGuide() {
        guide.opened()
        guard let channel = player.activeChannel else { return }
        showEverythingIfHidden(channel)
        guide.reveal(channel, service: player.programGuide)
    }

    /// A show was chosen to watch (the button, a double click, Return): its channel plays and the channel list
    /// comes back, with that channel's row selected.
    func watch(_ channel: Channel, _ listing: ProgramListing) {
        showEverythingIfHidden(channel)
        library.clickChannel(channel)
        setMode(.channels)
    }

    /// The channel has to be one of the rows (the list selects it, and the grid scrolls to it). If the search or
    /// the sidebar hides it, they go back to showing everything.
    private func showEverythingIfHidden(_ channel: Channel) {
        let rows = library.library.rows
        for row in 0..<rows.count where rows[row].id == channel.id { return }
        library.searchText = ""
        library.applySearchNow()
        library.sidebarSelection = .allChannels
    }

    // MARK: - Keyboard

    /// ⌘F: the search field of the channel list, or of the guide. They are the same search.
    func focusSearch() {
        guard !isFullscreen else { return }
        pendingSearchFocus = true
    }

    /// From the search field down into the list: the first row is selected if nothing is, so the arrow keys go on
    /// from there.
    func focusList() {
        library.applySearchNow()
        let rows = library.library.rows
        if library.library.selectedRow == nil, rows.count > 0 { library.moveSelection(to: rows[0]) }
        listFocusRequest += 1
    }

    // MARK: - Favorites

    /// The star: the channel that is playing, or nothing when none is.
    func toggleFavoriteOfPlayingChannel() {
        guard let channel = player.activeChannel else { return }
        toggleFavorite(of: channel)
    }

    /// A row's context menu: that row's channel, which need not be playing.
    func toggleFavorite(of channel: Channel) {
        library.toggleFavorite(of: channel)
        showToast(library.sourceStatus)
    }

    private func showToast(_ text: String) {
        toast = text
        toastTimer?.cancel()
        toastTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    // MARK: - Full screen

    /// The window entered or left full screen.
    func fullscreenChanged(_ isFullscreen: Bool) {
        guard isFullscreen != self.isFullscreen else { return }
        // AppKit already animates this transition. Avoid animating the window layout twice.
        self.isFullscreen = isFullscreen
        chromeTimer?.cancel()
        if isFullscreen {
            isChromeVisible = true
            scheduleChromeCheck()
        } else {
            withAnimation(.easeInOut(duration: 0.2)) { isChromeVisible = true }
        }
    }

    /// The pointer moved or a key was pressed in the window: the pill and card come back, and hide again after
    /// `FullscreenChrome.idleDelay` of stillness.
    func noteActivity() {
        guard isFullscreen else { return }
        lastActivity = Date()
        if !isChromeVisible { withAnimation(.easeInOut(duration: 0.2)) { isChromeVisible = true } }
        scheduleChromeCheck()
    }

    private func scheduleChromeCheck() {
        chromeTimer?.cancel()
        chromeTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(FullscreenChrome.idleDelay))
            guard !Task.isCancelled else { return }
            self?.hideChromeIfIdle()
        }
    }

    private func hideChromeIfIdle() {
        guard isFullscreen else { return }
        #if DEBUG
        if DebugLaunch.keepsFullscreenChrome { return }
        #endif
        let visible = FullscreenChrome.isVisible(
            isFullscreen: true, secondsSinceActivity: Date().timeIntervalSince(lastActivity),
            isPointerOverChrome: isPointerOverChrome, isPopoverOpen: player.isAudioSyncPopoverPresented)
        if visible {
            // Resting on the controls, or a popover is open: look again later.
            scheduleChromeCheck()
        } else {
            withAnimation(.easeInOut(duration: 0.25)) { isChromeVisible = false }
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }

    // MARK: - Debug

    #if DEBUG
    /// The Debug launch options that need a loaded catalog: a search, a sidebar row, a channel to play.
    private func applyDebugStateAfterLoad() {
        if let search = DebugLaunch.searchText { library.searchText = search }
        if let selection = DebugLaunch.selection {
            library.sidebarSelection = selection == "favorites" ? .favorites : .group(selection)
        }
        if let row = DebugLaunch.playRow {
            let rows = library.library.rows
            if rows.count > row { library.clickChannel(rows[row]) }
        }
        if DebugLaunch.favoritesPlayingChannel { toggleFavoriteOfPlayingChannel() }
        applyDebugGuideState()
        if DebugLaunch.runsBenchmark { Benchmark.run(model: self) }
        if DebugLaunch.runsGuideBenchmark { GuideBenchmark.run(model: self) }
        if DebugLaunch.runsSelfTest { SelfTest.run(model: self) }
        if DebugLaunch.runsGuideSelfTest { GuideSelfTest.run(model: self) }
        if let script = DebugLaunch.script { DebugScript.run(file: script, model: self) }
    }

    /// The guide's launch options: a window paged Earlier or Later, and a show selected.
    private func applyDebugGuideState() {
        for _ in 0..<max(DebugLaunch.guidePages, 0) { guide.later() }
        for _ in 0..<max(-DebugLaunch.guidePages, 0) { guide.earlier() }
        switch DebugLaunch.guideSelect {
        case .playing?:
            if let channel = player.activeChannel { guide.reveal(channel, service: player.programGuide) }
        case .row(let row)?:
            let rows = library.library.rows
            if rows.count > row { guide.reveal(rows[row], service: player.programGuide) }
        case nil:
            break
        }
    }
    #endif
}

/// Full screen for the key window (the toggle the pill's button and the menu use).
@MainActor
enum FullscreenControl {
    static func toggle() {
        (NSApp.keyWindow ?? NSApp.mainWindow)?.toggleFullScreen(nil)
    }
}
