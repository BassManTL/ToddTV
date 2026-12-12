import Foundation
import os

/// What `StartupCatalog.load` produced.
public struct StartupCatalogResult: Sendable {
    /// The channels to show, or nil when nothing loaded (the library stays empty).
    public var channels: [Channel]?
    /// The final source status text, exactly as the Windows app would leave it on screen.
    public var status: String
    /// True when the load was cancelled. `status` is then the last text sent to `status:`.
    public var isCancelled: Bool
    /// True when an `xtream.json` was there for this load, whether or not it could be used. False means only
    /// the public list was tried, which is when the app invites the person to add their own provider.
    public var hasSourcesFile: Bool

    public init(channels: [Channel]?, status: String, isCancelled: Bool = false, hasSourcesFile: Bool = false) {
        self.channels = channels
        self.status = status
        self.isCancelled = isCancelled
        self.hasSourcesFile = hasSourcesFile
    }
}

/// The startup flow of the Windows window (`LoadStartupPlaylistAsync`, `LoadStartupDefaultAsync`
/// and `LoadPlaylistAsync` in `MainWindow.xaml.cs`), without the UI.
///
/// 1. If an `xtream.json` exists in the application support folder, it must be readable and valid, and
///    at least one of its sources must load. (The Windows app also looks beside `ToddTV.exe`; the Mac app
///    does not, see "Files" in `mac/PORTING.md`.)
/// 2. Otherwise, or when that fails, the public IPTV-org English playlist loads.
/// 3. If that fails too, the bundled demo playlist loads.
///
/// Every change of the status line is sent to the `status` callback in order, and the last one is
/// returned. Cancelling the calling task ends the load early.
///
/// The same flow runs again when the Settings window changes the sources (a "reload"). Then a catalog is
/// already on screen, so `load(fallbackToDefault: false, …)` leaves the public list out of step 2: a file
/// that cannot be used, or none of whose sources load, ends the load with no channels and the reason as
/// the status, and the caller keeps what it shows ("Previous playlist kept."). This goes beyond the Windows
/// app, which loads its catalog once.
public struct StartupCatalog: Sendable {
    private let applicationSupportDirectory: URL
    private let demoPlaylistURL: URL
    private let defaultPlaylistURL: URL
    private let session: URLSession

    /// - Parameters:
    ///   - applicationSupportDirectory: `~/Library/Application Support/ToddTV` (see
    ///     `defaultApplicationSupportDirectory()`), where `xtream.json` and `favorites.json` live.
    ///   - demoPlaylistURL: the bundled `public-starter.m3u`.
    public init(
        applicationSupportDirectory: URL, demoPlaylistURL: URL,
        session: URLSession = URLSession(configuration: .ephemeral)
    ) {
        self.init(
            applicationSupportDirectory: applicationSupportDirectory, demoPlaylistURL: demoPlaylistURL,
            defaultPlaylistURL: HTTPPlaylistSource.iptvOrgEnglishURL, session: session)
    }

    /// Tests point `defaultPlaylistURL` at a stubbed host instead of the real IPTV-org address.
    init(
        applicationSupportDirectory: URL, demoPlaylistURL: URL, defaultPlaylistURL: URL, session: URLSession
    ) {
        self.applicationSupportDirectory = applicationSupportDirectory
        self.demoPlaylistURL = demoPlaylistURL
        self.defaultPlaylistURL = defaultPlaylistURL
        self.session = session
    }

    /// `~/Library/Application Support/ToddTV`, the Mac home of `%LOCALAPPDATA%\ToddTV`.
    public static func defaultApplicationSupportDirectory() -> URL {
        URL.applicationSupportDirectory.appendingPathComponent("ToddTV", isDirectory: true)
    }

    // MARK: - Status text

    static let defaultLabel = "IPTV-org English"
    static let demoLabel = "Local demo"
    static let configuredLabel = "Configured playlists"
    static let xtreamLabel = "Xtream live TV"
    static let unusableFileReason = "Xtream account file could not be used."
    static let unloadableFileReason = "Xtream account file could not be loaded."

    static func loadingText(_ label: String) -> String { "Loading \(label)…" }
    static func couldNotLoadText(_ label: String) -> String { "Could not load \(label)." }

    /// Port of `XtreamCompletionLabel`.
    static func completionText(for accounts: XtreamAccountsSource) -> String {
        accounts.successfulAccountCount == accounts.accountCount
            ? accounts.accountCount == 1
                ? "Xtream live TV — 1 account loaded"
                : "Xtream live TV — \(accounts.accountCount) accounts loaded"
            : "Xtream live TV — \(accounts.successfulAccountCount) of \(accounts.accountCount) accounts loaded"
    }

    /// Port of `ConfiguredCompletionLabel`.
    static func completionText(for configured: ConfiguredPlaylistsSource) -> String {
        "Configured playlists — \(configured.successfulSourceCount) of \(configured.sourceCount) sources loaded"
    }

    /// The status for a failed Xtream load (`XtreamLoadException` in `LoadPlaylistAsync`).
    static func failureText(for reason: XtreamLoadFailure) -> String {
        switch reason {
        case .credentialsRejected: "Xtream sign-in was rejected."
        case .serverInvalid: "The Xtream server response was invalid."
        case .empty: "This Xtream account has no live channels."
        case .connection: "Could not connect to the Xtream service."
        }
    }

    // MARK: - Sources

    /// Port of `CreateXtreamSource`: one account loads directly (groups stay as the provider
    /// named them); several load together, each group prefixed with the account's label.
    func makeXtreamSource(_ profiles: [XtreamAccountProfile]) -> any PlaylistSource {
        profiles.count == 1
            ? XtreamCodesSource(credentials: profiles[0].credentials, session: session)
            : XtreamAccountsSource(profiles: profiles, session: session)
    }

    /// Port of `CreateConfiguredSource`.
    func makeConfiguredSource(_ configuration: PlaylistConfiguration) -> any PlaylistSource {
        configuration.playlistURLs.isEmpty
            ? makeXtreamSource(configuration.accounts)
            : ConfiguredPlaylistsSource(configuration: configuration, session: session)
    }

    /// Port of `ConfiguredLabel`.
    static func label(for source: any PlaylistSource) -> String {
        source is ConfiguredPlaylistsSource ? configuredLabel : xtreamLabel
    }

    private var iptvOrgSource: HTTPPlaylistSource {
        HTTPPlaylistSource(url: defaultPlaylistURL, session: session)
    }

    // MARK: - Flow

    /// Port of `LoadStartupPlaylistAsync`.
    ///
    /// - Parameter fallbackToDefault: false when a catalog is already showing (see the type's notes); a
    ///   configuration that fails then returns no channels instead of loading the public list. With no
    ///   `xtream.json` at all the public list still loads, which is what removing every source means.
    public func load(
        fallbackToDefault: Bool = true, status: @escaping @Sendable (String) -> Void
    ) async -> StartupCatalogResult {
        let accountFile = XtreamAccountProfiles.findFirstExistingFile(applicationSupportDirectory: applicationSupportDirectory)
        let relay = StatusRelay(status, hasSourcesFile: accountFile != nil)

        if let accountFile {
            guard let configuration = XtreamAccountProfiles.readConfigurationFile(accountFile) else {
                guard fallbackToDefault else {
                    relay.send(Self.unusableFileReason)
                    return relay.result(nil)
                }
                return await loadDefault(reason: Self.unusableFileReason, relay)
            }
            let source = makeConfiguredSource(configuration)
            switch await loadPlaylist(source, label: Self.label(for: source), relay) {
            case .loaded(let channels): return relay.result(channels)
            case .cancelled: return relay.cancelledResult()
            case .failed:
                // The failure's own text is the status: "Xtream sign-in was rejected." and the like.
                guard fallbackToDefault else { return relay.result(nil) }
                return await loadDefault(reason: Self.unloadableFileReason, relay)
            }
        }

        switch await loadPlaylist(iptvOrgSource, label: Self.defaultLabel, fallbackToDemo: true, relay) {
        case .loaded(let channels): return relay.result(channels)
        case .cancelled: return relay.cancelledResult()
        case .failed: return relay.result(nil)
        }
    }

    /// Port of `LoadStartupDefaultAsync`: the default catalog after a configuration problem. The
    /// reason stays in the status line, followed by what happened to the default.
    private func loadDefault(reason: String, _ relay: StatusRelay) async -> StartupCatalogResult {
        switch await loadPlaylist(iptvOrgSource, label: Self.defaultLabel, fallbackToDemo: true, relay) {
        case .cancelled:
            return relay.cancelledResult()
        case .loaded(let channels):
            relay.send("\(reason) Default channels loaded.")
            return relay.result(channels)
        case .failed:
            relay.send(reason)
            return relay.result(nil)
        }
    }

    private enum Outcome {
        case loaded([Channel])
        case failed
        case cancelled
    }

    /// Port of `LoadPlaylistAsync`. There is no earlier catalog at startup, so the "Previous
    /// playlist kept." wording never applies.
    private func loadPlaylist(
        _ source: any PlaylistSource, label: String, fallbackToDemo: Bool = false, _ relay: StatusRelay
    ) async -> Outcome {
        relay.send(Self.loadingText(label))
        do {
            let entries = try await source.load()
            if Task.isCancelled { return .cancelled }
            if entries.isEmpty { throw InvalidDataError() }
            if let configured = source as? ConfiguredPlaylistsSource {
                relay.send(Self.completionText(for: configured))
            } else if let accounts = source as? XtreamAccountsSource {
                relay.send(Self.completionText(for: accounts))
            } else {
                relay.send(label)
            }
            return .loaded(entries)
        } catch {
            if Task.isCancelled { return .cancelled }
            switch error {
            case is XtreamAccountsLoadError:
                relay.send("No Xtream accounts could be loaded.")
            case is ConfiguredPlaylistsLoadError:
                relay.send("No configured sources could be loaded.")
            case let failure as XtreamLoadError:
                relay.send(Self.failureText(for: failure.reason))
            default:
                // A network, file or data problem: the default catalog falls back to the demo.
                if fallbackToDemo {
                    return await loadPlaylist(
                        FilePlaylistSource(fileURL: demoPlaylistURL), label: Self.demoLabel, relay)
                }
                relay.send(Self.couldNotLoadText(label))
            }
            return .failed
        }
    }
}

/// Sends status texts to the caller's callback and remembers the last one.
private final class StatusRelay: Sendable {
    private let callback: @Sendable (String) -> Void
    private let hasSourcesFile: Bool
    private let last = OSAllocatedUnfairLock(initialState: "")

    init(_ callback: @escaping @Sendable (String) -> Void, hasSourcesFile: Bool) {
        self.callback = callback
        self.hasSourcesFile = hasSourcesFile
    }

    func send(_ text: String) {
        last.withLock { $0 = text }
        callback(text)
    }

    func result(_ channels: [Channel]?) -> StartupCatalogResult {
        StartupCatalogResult(channels: channels, status: last.withLock { $0 }, hasSourcesFile: hasSourcesFile)
    }

    func cancelledResult() -> StartupCatalogResult {
        StartupCatalogResult(
            channels: nil, status: last.withLock { $0 }, isCancelled: true, hasSourcesFile: hasSourcesFile)
    }
}
