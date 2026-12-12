import AppKit
import Foundation
import Observation
import ToddTVCore

/// The Settings window's Sources tab: the accounts and playlists in `xtream.json`.
///
/// Every change is saved at once, as Mac settings are, and `onSourcesChanged` runs once the
/// changes stop for a moment so the app can reload its channels. The rules (reading, validating,
/// writing, importing) live in ToddTVCore; this class holds the window's state around them.
@MainActor
@Observable
final class SourcesSettingsModel {
    /// `~/Library/Application Support/ToddTV/xtream.json`, the file the app loads (a Debug run may name
    /// another folder, see `SupportFiles`).
    static var defaultFileURL: URL { SupportFiles.sourcesFile }

    let fileURL: URL

    private(set) var settings = SourcesSettings()
    /// What the last read of the file left out. Shown until the window reads the file again.
    private(set) var loadProblems: [SourcesProblem] = []
    /// Where the file was copied before the first save dropped what `loadProblems` lists.
    private(set) var backupURL: URL?
    /// Why the last save failed; nil after a save works.
    private(set) var saveError: String?
    /// A save has worked since the window last read the file.
    private(set) var hasSaved = false

    // Presentation: sheets, the removal question and the import result. They live here, not in
    // the views, so a caller can open the window on a given state.
    var accountEditor: AccountEditorModel?
    var playlistEditor: PlaylistEditorModel?
    var pendingRemoval: PendingRemoval?
    var isChoosingImportFile = false
    var importSummary: SourcesImportSummary?

    @ObservationIgnored private let onSourcesChanged: @MainActor () -> Void
    @ObservationIgnored private let changeDelay: Duration
    @ObservationIgnored private let signInCheck: XtreamSignInCheck
    @ObservationIgnored private var changeTask: Task<Void, Never>?
    /// The file on disk holds something `settings` doesn't, and hasn't been backed up yet.
    @ObservationIgnored private var fileNeedsBackup = false

    /// - Parameters:
    ///   - fileURL: the `xtream.json` to edit. Tests and DEBUG runs can point this elsewhere.
    ///   - signInCheck: what "Check Sign-In" uses (a stubbed session in a test harness).
    ///   - changeDelay: how long the changes must stop before `onSourcesChanged` runs.
    ///   - onSourcesChanged: called on the main actor after saves, debounced.
    init(
        fileURL: URL = SourcesSettingsModel.defaultFileURL,
        signInCheck: XtreamSignInCheck = XtreamSignInCheck(),
        changeDelay: Duration = .seconds(1),
        onSourcesChanged: @escaping @MainActor () -> Void = {}
    ) {
        self.fileURL = fileURL
        self.signInCheck = signInCheck
        self.changeDelay = changeDelay
        self.onSourcesChanged = onSourcesChanged
    }

    // MARK: - The file

    /// Reads the file again, dropping unsaved presentation state. Called when the window opens, so
    /// a hand edit made while it was closed is what the window shows and saves over.
    func load() {
        let result = SourcesSettingsFile.load(from: fileURL)
        settings = result.settings
        loadProblems = result.problems
        fileNeedsBackup = result.isLossy
        backupURL = nil
        saveError = nil
        hasSaved = false
    }

    /// The file's location for display, with `~` for the home folder.
    var displayPath: String { (fileURL.path as NSString).abbreviatingWithTildeInPath }

    /// Selects the file in Finder. With no file yet, opens the nearest folder on its path that exists.
    func showInFinder() {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
            return
        }
        var folder = fileURL.deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: folder.path), folder.pathComponents.count > 1 {
            folder.deleteLastPathComponent()
        }
        NSWorkspace.shared.open(folder)
    }

    // MARK: - Accounts

    func addAccount() {
        accountEditor = AccountEditorModel(
            account: SourcesSettings.Account(), position: settings.accounts.count, isNew: true,
            settings: settings, signInCheck: signInCheck)
    }

    func editAccount(_ id: SourcesSettings.Account.ID) {
        guard let position = settings.accounts.firstIndex(where: { $0.id == id }) else { return }
        accountEditor = AccountEditorModel(
            account: settings.accounts[position], position: position, isNew: false,
            settings: settings, signInCheck: signInCheck)
    }

    /// Stores an account from the editor: replaces the one with its id, or adds it at the end.
    func commit(_ account: SourcesSettings.Account) {
        if let position = settings.accounts.firstIndex(where: { $0.id == account.id }) {
            guard settings.accounts[position] != account else { return }
            settings.accounts[position] = account
        } else {
            settings.accounts.append(account)
        }
        save()
    }

    // MARK: - Playlists

    func addPlaylist() {
        playlistEditor = PlaylistEditorModel(playlist: SourcesSettings.Playlist(), isNew: true, settings: settings)
    }

    func editPlaylist(_ id: SourcesSettings.Playlist.ID) {
        guard let playlist = settings.playlists.first(where: { $0.id == id }) else { return }
        playlistEditor = PlaylistEditorModel(playlist: playlist, isNew: false, settings: settings)
    }

    func commit(_ playlist: SourcesSettings.Playlist) {
        if let position = settings.playlists.firstIndex(where: { $0.id == playlist.id }) {
            guard settings.playlists[position] != playlist else { return }
            settings.playlists[position] = playlist
        } else {
            settings.playlists.append(playlist)
        }
        save()
    }

    // MARK: - Removing

    /// What the "Remove …?" question is about.
    struct PendingRemoval: Identifiable, Equatable {
        enum Kind: Equatable {
            case account
            case playlist
        }

        let kind: Kind
        let id: UUID
        /// The account's label or the playlist's address, for the question.
        let title: String
    }

    func requestRemoval(ofAccount id: SourcesSettings.Account.ID) {
        guard let label = settings.label(forAccount: id) else { return }
        pendingRemoval = PendingRemoval(kind: .account, id: id, title: label)
    }

    func requestRemoval(ofPlaylist id: SourcesSettings.Playlist.ID) {
        guard let playlist = settings.playlists.first(where: { $0.id == id }) else { return }
        pendingRemoval = PendingRemoval(kind: .playlist, id: id, title: playlist.url)
    }

    func confirmRemoval(_ removal: PendingRemoval) {
        pendingRemoval = nil
        switch removal.kind {
        case .account: settings.accounts.removeAll { $0.id == removal.id }
        case .playlist: settings.playlists.removeAll { $0.id == removal.id }
        }
        save()
    }

    // MARK: - Import

    /// Imports another `xtream.json` (from the open panel or a drop) and shows the summary.
    func importFile(at url: URL) {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        let summary = settings.importFile(at: url)
        if summary.addedCount > 0 { save() }
        importSummary = summary
    }

    /// Imports the first `.json` file among dropped items. False when there is none.
    func importDropped(_ urls: [URL]) -> Bool {
        guard let file = urls.first(where: { $0.isFileURL && $0.pathExtension.lowercased() == "json" }) else { return false }
        importFile(at: file)
        return true
    }

    // MARK: - Saving

    /// Writes `settings` to the file, backing up a file whose load lost something first, then
    /// tells the app (debounced).
    private func save() {
        do {
            if fileNeedsBackup, FileManager.default.fileExists(atPath: fileURL.path) {
                backupURL = try SourcesSettingsFile.backUp(fileURL)
            }
            fileNeedsBackup = false
            try SourcesSettingsFile.save(settings, to: fileURL)
            saveError = nil
            hasSaved = true
        } catch {
            saveError = "Your changes couldn't be saved to \(fileURL.lastPathComponent). \(error.localizedDescription)"
            return
        }
        scheduleSourcesChanged()
    }

    private func scheduleSourcesChanged() {
        changeTask?.cancel()
        let callback = onSourcesChanged
        let delay = changeDelay
        // Holds the callback, not the model, so a change made just before the window closes still
        // reaches the app.
        changeTask = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            callback()
        }
    }
}
