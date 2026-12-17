# Porting ToddTV to macOS

The Mac app should behave like the Windows app, in a window made for the Mac (see "Window layout" below).
**The C# in the repo root is the spec.** Where this file doesn't say otherwise, port behaviour, limits, timeouts,
ordering and user-visible text exactly. Copy strings
character for character, including `…`, `—`, `·` and `×`. Read the whole C# file you are porting before writing
Swift.

## Layout

- `mac/ToddTVCore/`: a Swift package holding everything that isn't UI, with a `public` API. Test it with
  `scripts/test.sh` (no app launch, no network).
- `mac/ToddTV/`: the SwiftUI app. `Package.swift` defines the executable. Build it with `scripts/build.sh`.
- The app bundles `../Assets/public-starter.m3u` and `../xtream.example.json` from the Windows tree (shared, not
  copied).

## File map

| Windows | Mac |
|---|---|
| `Models/Channel.cs` | `ToddTVCore/.../Models/Channel.swift` (done in the scaffold) |
| `Services/PlaylistParser.cs` | `Services/PlaylistParser.swift` |
| `Services/PlaylistSources.cs` | `Services/PlaylistSources.swift` |
| `Services/XtreamCodesSource.cs` | `Services/XtreamCodesSource.swift` |
| `Services/XtreamAccountsSource.cs` | `Services/XtreamAccountsSource.swift` |
| `Services/XtreamAccountProfiles.cs` | `Services/XtreamAccountProfiles.swift` |
| `Services/FavoritesStore.cs` | `Services/FavoritesStore.swift` |
| The startup flow in `MainWindow.xaml.cs` (`LoadStartupPlaylistAsync`, `LoadStartupDefaultAsync`, `LoadPlaylistAsync`, the labels) | `Services/StartupCatalog.swift` |
| The keep-the-old-channels rule of `LoadPlaylistAsync` (reload when the sources change) | `Library/CatalogReload.swift`, `Presentation/SidebarSelectionReload.swift`, `LibraryModel.reload()` |
| (none: Windows has no settings screen) | `ToddTVCore/.../Settings/` (the editable sources file, validation, import, the sign-in check) and `ToddTV/Settings/` (the Settings window), see difference 8 |
| `Services/ProgramGuideService.cs` | `Services/Guide/` |
| Guide text in `MainWindow.xaml.cs` (`UpdateProgramGuideDisplay`) | `Services/Guide/ProgramGuideDisplay.swift` |
| `Services/MpegTsTiming.cs` | `Services/AudioSync/MpegTsTiming.swift` |
| `AdaptiveMediaSource.DownloadRequested` hook in `MainWindow.xaml.cs` | `Services/AudioSync/` (loopback HLS proxy, below) |
| `MainWindow.xaml`, `MainWindow.xaml.cs`, `App.xaml`, `NativeVideoHost.cs` | `mac/ToddTV/` (SwiftUI views, a player controller, an `AVPlayerLayer` view). The behaviour is ported; the layout is not copied, see "Window layout" |
| `Compatibility.cs`, `GlobalUsings.cs`, `IsExternalInit.cs` | Not needed: `TextHelpers.swift` covers them |

Shared helpers already in the scaffold: `JSONValue` (port of the `JsonElement` reads, `scalar(_:)` = `TryScalar`),
`String.isBlank` / `trimmed` / `splitAndTrim` / `containsIgnoringCase`, `withTimeout(seconds:)`, and for tests,
`StubURLProtocol`.

## Window layout

The window is not a copy of the WPF layout. It is the "mashup" design from the approved mockup: a black window with
hidden title bar and full-size content (the traffic lights stay), the live picture aspect-fit in the region to the
right of a floating glass panel, a control pill at the top right, and a now-playing card at the bottom of the
picture. Colours, sizes and copy are in `ToddTV/App/Theme.swift` and `ToddTVCore/.../Presentation/ShellLayout.swift`.

- **Floating panel** (`App/ContentView.swift`): the Library sidebar (200 pt: All Channels, Favorites, the source's
  groups, a status footer), then the channel column (300 pt: a Channels | Guide switch, search, the list, a
  footer). The sidebar toggle next to the traffic lights, or View, Hide Sidebar (⌃⌘S), hides the sidebar.
  The video region animates with it. The Guide segment widens the panel to the window and shows the TV Guide grid
  (next bullet).
- **TV Guide grid** (`Guide/`, `Schedule/` in Core): a three-hour window in 30-minute slots that pages with Earlier
  and Later, with a Now button that returns to the present. The rows are virtualized: a row's listings load (through
  `ProgramGuideService`, two requests at a time) only while it is visible, and a row that scrolls away before its
  turn costs the provider nothing. Selecting a show fills the detail strip under the grid: a small live preview of
  what is playing (labelled "Playing · <channel>" on a dark backing, so it is not taken for the selected show's
  channel), the show's channel, title, time and status, and a "Watch <channel>" button (also a double click or
  Return) that plays the channel and goes back to the channel list. The channel list shows "Now · <show>" under a
  channel's name, read without waiting from `ProgramGuideService.cachedListings(for:)`. ⌘F focuses the search field
  in both modes. The red now line runs down the ruler (with its time pill) and each row draws its own piece,
  breaking around any text it crosses. A block narrower than 44 pt shows no text; it still takes clicks, and
  VoiceOver still reads its show.
- **One sidebar selection** (`Presentation/SidebarSelection.swift`) maps onto `ChannelLibrary`'s group and
  favorites-only filters. Choosing All Channels, Favorites or a group sets both filters at once.
- **Channel list** (`Library/ChannelTable.swift`): an `NSTableView` with AppKit row views, not a SwiftUI `List`,
  so a 30,000-channel Xtream catalog scrolls at the display's refresh rate. A click plays; the arrow keys move
  the selection without playing; Return plays it. Logos load through `Library/LogoLoader.swift` (thumbnails,
  cached, cancelled when a row is reused); a channel with no logo shows its initials on a colour taken from its
  name (`Presentation/ChannelTileStyle.swift`). On a catalog of more than 5,000 channels the list follows the
  search field 150 ms after the last keystroke, because filtering 30,000 channels takes about 60 ms.
- **Control pill and now-playing card** (`Player/ControlPill.swift`, `Player/NowPlayingCard.swift`): A/V Sync, Resync,
  the favorite star (it acts on the selected channel) and full screen. The card shows the channel, a LIVE
  badge, "Now" with elapsed time and a progress bar, "Next", "Full schedule →" (only for a channel with a guide), and
  the volume. Its text comes from
  `Presentation/NowPlayingCard.swift`, which uses the same current/next rule as the Windows guide text.
- **Materials** (`Shared/Glass.swift`): Liquid Glass on macOS 26 and later (`glassEffect`, `GlassEffectContainer`),
  `.regularMaterial` with a hairline border on macOS 14 to 25. Both sit on a dark tint so grey 11 pt text keeps a
  4.5:1 contrast over a bright picture.
- **Debug launch options** (`App/DebugLaunch.swift`, Debug builds only): `ToddTVDebugPlaylist` and
  `ToddTVDebugSupportDirectory` load a test playlist and keep the app away from `~/Library/Application Support/ToddTV`;
  the others pick a state to show (sidebar, guide, search, a playing row, full screen, the materials of older macOS).
  `ToddTVDebugSelfTest` and `ToddTVDebugBenchmark` (`App/DebugTools.swift`) drive the window and time a big catalog.
  `ToddTVDebugScript` (`App/DebugScript.swift`) runs a script of clicks, typing and checks, which is how the
  Settings flow was tried end to end: add a playlist in the Settings window, see the channels reload, remove it,
  see the default list come back, and make a load fail. It also closes the main window or quits, and notes each
  `shutDown`. Set the options with
  `defaults write io.github.bassmantl.ToddTV <key> <value>`, because `open -n` passes no arguments, or start the
  executable inside the app directly with `-<key> <value>` arguments, which leaves nothing behind in the defaults.

## Platform mapping

- **HTTP.** .NET `HttpClient` becomes `URLSession`. Every networked type takes a `session: URLSession` in its
  initializer (default: a new `URLSession(configuration: .ephemeral)`), so tests can pass
  `StubURLProtocol.makeSession()`. .NET `HttpClient.Timeout` is a total deadline: use `withTimeout(seconds:)`.
  Where C# treats "timed out but not cancelled by the caller" as a connection failure, treat `TimeoutError` (and
  `URLError.timedOut`) the same way. Caller cancellation (`Task.isCancelled`) is rethrown as `CancellationError`.
- **No redirects** where C# sets `AllowAutoRedirect = false`. Use a task delegate whose
  `willPerformHTTPRedirection` returns `nil`.
- **JSON:** use `JSONValue`.
- **SHA-256:** CryptoKit, upper-case hex (same as `Convert.ToHexString`).
- **Folders.** `%LOCALAPPDATA%\ToddTV` is `~/Library/Application Support/ToddTV`. "Beside `ToddTV.exe`"
  (`AppContext.BaseDirectory`) has no Mac counterpart: the app does not look beside `ToddTV.app` (difference 3).
  Core functions take the folder as a parameter, and the app passes the real one.
- **Named mutex:** `flock` on `favorites.lock` beside `favorites.json`, with the same 2-second wait.
- **`File.Replace`:** write a temp file, then replace atomically.
- **`XmlReader`:** `XMLParser` (streaming). **`GZipStream`:** the Compression framework (raw deflate after the gzip
  header).

## Concurrency and style

- Swift 6 language mode with strict concurrency, and no warnings.
- Core types are `Sendable`: structs, final classes with immutable state, or actors. Nothing in Core is
  `@MainActor`. App state lives in `@MainActor @Observable` classes.
- Keep logic out of SwiftUI views. Anything with a rule in it (filters, labels, formatting, state transitions) goes
  in Core or in a plain type with tests.

## Tests

- Use Swift Testing (`import Testing`, `@Test`, `#expect`). Never touch the real network; use `StubURLProtocol`
  with a `uniqueHost()` per test.
- Put fixtures in `Tests/ToddTVCoreTests/Fixtures/` and load them through `Bundle.module`.
- Give every validation rule and every fallback branch in the C# a test.
- `scripts/test.sh` must pass with no warnings before you report done.

## Mac differences (decided)

1. **Playback uses AVPlayer.** It plays HLS and the files AVFoundation supports, but not raw MPEG-TS. So:
   - Xtream channels always play `live/<user>/<pass>/<id>.m3u8`, whatever `allowed_output_formats` says.
     `alternateStreamURL` is still set to the `.ts` URL when the account lists both `m3u8` and `ts` (as on
     Windows), but nothing plays it.
   - There is no "direct transport" fallback. When a stream has played for 5 s with audio and no picture, the
     encoding readout shows the audio-only notice, as Windows does when no fallback is available.
2. **Wording.** "unsupported by Windows" becomes "unsupported by macOS". The HLS user agent
   "ToddTV/1.0 (Windows Playback)" becomes "ToddTV/1.0 (Mac Playback)". A channel's own `#EXTVLCOPT` user agent
   and referrer still win (`AVURLAssetHTTPUserAgentKey`, plus the `AVURLAssetHTTPHeaderFieldsKey` option for
   Referer).
3. **Files.** The config is `~/Library/Application Support/ToddTV/xtream.json`, and only there. Windows also reads
   `xtream.json` beside `ToddTV.exe`; the Mac does not read beside `ToddTV.app`. A downloaded app that has not been
   moved runs from a randomised read-only copy (App Translocation), so a file next to it would not be found
   anyway, and the Settings window has one place to write. Favorites live in
   `~/Library/Application Support/ToddTV/favorites.json`, with the same JSON shape and the same hashes as Windows.
4. **A/V sync.** AVPlayer has no hook into HLS segment downloads, so when an offset is applied, the channel plays
   through a loopback HTTP proxy on `127.0.0.1`. The proxy rewrites playlists to point at itself and patches `.ts`
   segments with `MpegTsTiming`. At 0 ms the player connects directly. Windows learns a stream is a "candidate"
   when the first `.ts` segment downloads; the Mac learns it by probing the playlist once playback starts.
5. **Fullscreen** is native macOS full screen. As on Windows, the library is hidden while in full screen and the
   picture fills the screen. The control pill and the card hide after about 3 s without the mouse moving and come
   back when it moves. Esc or the button leaves full screen, even when nothing has keyboard focus (a window-level key
   monitor in `App/WindowHost.swift`).
6. **Title bar:** hidden title bar with full-size content, dark appearance forced, the traffic lights kept.
   Closing the main window quits the app, as closing the Windows window does (`Window_Closing`), even while the
   Settings window is open or has a sheet up (`App/WindowHost.swift`); ⌘Q with a Settings sheet open is still
   held, as on any Mac app. Quitting either way runs `AppModel.shutDown()` once.
7. **Window layout:** see "Window layout" above. The WPF layout is not ported.
8. **Settings window.** Windows has no settings screen: the user edits `xtream.json` by hand. The Mac app has ToddTV,
   Settings… (⌘,), with a Sources tab (`ToddTV/Settings/`, rules in `ToddTVCore/.../Settings/`) that adds, edits and
   removes accounts and playlists, checks an account's sign-in, and imports another `xtream.json` such as the
   Windows app's. It writes the same file in the same format, so the Windows app reads it.
   - **Passwords stay in `xtream.json`** (Kody's decision), as in Windows, saved readable by the user only. The
     Keychain would be safer, but the app is ad-hoc signed, so macOS would ask for the Keychain password again after
     every update. The same file keeps working on both systems.
   - **Changes apply at once.** Each save calls `AppModel.reloadSources()`, which loads the catalog again through
     `StartupCatalog` and swaps it in (`LibraryModel.reload()`). A load in flight is cancelled; the sidebar row
     (if that group still exists, else All Channels), the search text and what is playing are kept; the guide is
     handed the new channel list. A load makes every channel anew, so the channel playing and the show picked in
     the Guide follow their entries into the new catalog by favorite identity (`ChannelCatalog.counterpart(of:)`):
     the stream is not restarted, its row stays tinted, and the card keeps its Now and Next while the new guide is
     asked (Windows keeps the old channel object, which the new list no longer holds). A playing channel the new
     catalog lacks plays on with no guide. If the reload fails while channels are showing, they stay and the status gains
     "Previous playlist kept." (`CatalogReload.swift`; Windows `LoadPlaylistAsync` does the same, but not after a
     single-account failure, where the Mac adds it too). Unlike a first load, a reload does not swap in the public
     list when the user's own source fails: `StartupCatalog.load(fallbackToDefault: false)`. With no sources file it
     still loads the default list, which is how removing the last source brings it back.
   - **First run:** while no `xtream.json` exists the sidebar footer shows "Add your IPTV provider…", which opens
     the Settings window. Once there is a file, the footer shows the status line and a small gear.
   - **A server typed without a scheme** (`provider.example.com:8080`) is accepted in the account sheet and saved
     as `http://provider.example.com:8080` (`https://` for port 443), with "Will use http://…" under the field.
     Windows would refuse the short form in a file (`Uri.TryCreate` reads `host:port` as a scheme), so only the
     sheet is lenient: the file reader, `XtreamCredentials` and `encode` keep the strict rule
     (`SourcesValidation.swift`).
   - **A save writes the canonical file**, so it drops what the Settings window could not read (listed at the top
     of the tab) and members neither app reads, such as a `"notes"` on an account or a top-level `"_comment"`
     (`SourcesLoadResult.hasExtraFields`; not listed, since both apps ignore them). Either way, the first save
     copies the file to `xtream.json.bak` beside it first.
   - **A file the apps refuse but this window reads cleanly** (an account at the top level beside an `accounts`
     list, a blank or repeated `name`, an empty list, aliases that agree only once trimmed) is listed as "ToddTV
     can't use this file until it's saved here." (`SourcesProblem.unusableUntilSaved`), so the window never
     shows a clean file that the app won't load. The next change backs it up and saves the shape both apps read.

## Notes on behaviour that differs in small ways

- **A failed audio-sync segment is answered with a 302 to the original segment.** When the proxy cannot fetch or
  read a `.ts` segment, Windows completes the `AdaptiveMediaSource` deferral with no result, so the player
  downloads that segment itself and plays it unpatched. The Mac proxy redirects AVPlayer to the original segment
  to get the same result. A playlist that fails is still a 502, as on Windows.
- **Xtream short-guide requests are capped at 2 at a time** (`ProgramGuideService`, `maxConcurrentXtreamLoads`; the
  C# has no limit). The guide grid asks for every visible row at once, and providers limit or ban accounts that
  open many connections. The rest wait in order, and a request nobody is waiting for any more leaves the line.
  `ProgramGuideService.cachedListings(for:)` returns what was last loaded for a channel without starting a load,
  so a list row can show its "Now" line at once.
- **JSON numbers are read through Foundation, so their text is normalised** (`JSONValue.number`): `101.0` reads as
  `101`, `1.50` as `1.5`, `1e3` as `1000`. Windows keeps the characters as written (`GetRawText`). Whole numbers
  such as Xtream IDs keep every digit. The consequence: when a provider sends a `stream_id` as `101.0`, the Mac
  channel's favorite identity (`xtream|<server>|101`) differs from the Windows one (`xtream|<server>|101.0`), so a
  favorite saved on one system is not found on the other for that channel. IDs sent as `101` or `"101"` match.
- **Favorites that cannot be read are never overwritten.** If `favorites.json` exists but cannot be read, the Mac
  refuses the change and keeps the file. Windows treats it as empty and overwrites it.
- **Downloads are capped at 256 MiB.** M3U playlists, the default catalog and Xtream API answers, whether the size
  is announced or only seen while streaming. Windows has no cap. Over the cap, an M3U source counts as not loaded
  and an Xtream answer is a connection failure. The Mac never reads the body of a non-2xx answer.
- **A shared playlist prefix is left out of group names on screen** (`Presentation/ChannelGroupLabel.swift`,
  `ChannelGroupDisplay`). A playlist's groups are named "<playlist> -- <group>", as on Windows. When the catalog's
  groups carry only one such prefix, the sidebar, a row's second line and the list's footer leave it out: "eng --
  Movies" reads "Movies", "eng -- Entertainment;eng -- Family" reads "Entertainment · Family". With two prefixes or
  more, every name shows whole. A group without the prefix shows as it is, and so does a prefixed group whose short
  name is also another group's name. Filtering, counts, favorites and the saved file keep the full name. Windows
  shows the full name everywhere.
- **Channel logos are capped at 2 MiB and 4096 pixels a side** (`Services/LogoDownload.swift`). The download
  stops past 2 MiB, announced or counted as it arrives, and a picture whose header says it is wider or taller
  than 4096 pixels is never decoded. Either way the tile keeps its initials. Windows has neither limit.
- **Cookies.** Xtream API and guide requests (XMLTV included) never send or store cookies, like the fresh handler
  Windows makes for each call. M3U downloads keep the shared cookie store.
- **Guide dates.** For the dates in Xtream short-guide text, the Mac reads ISO, `M/d/yyyy` and `d MMM yyyy`
  (English month names), with an optional time and AM/PM and a required offset. It does not read day names,
  two-digit years, month-first named dates or month names without spaces, which .NET also accepts.
- **The A/V sync proxy is stricter than the Windows download hook:**
  - Loopback URLs carry opaque per-attempt ids, never the upstream URL.
  - Only the starting playlist and the references found in playlists the proxy served resolve, up to 512
    playlists and 8192 segments per attempt.
  - A non-http(s) reference in an upstream playlist becomes a loopback URL that always fails.
  - A playlist over 250,000 lines, or one whose rewritten text would pass 32 MiB, is a 502, and the probe does not
    treat it as a candidate.
  - Every asset forbids remote-to-local and local-to-remote references, and always carries the channel's
    User-Agent and Referer.

## Slices

Each slice owns its files. Don't edit files another slice owns. If you need a change to a shared file
(`Channel.swift`, `JSONValue.swift`, `TextHelpers.swift`, `Timeout.swift`, `Package.swift`, `project.yml`,
`StubURLProtocol.swift`), make the smallest change, and list it in your report so the lead can merge it cleanly.

1. **Sources** (`feature/mac-sources`): parser, sources, Xtream, config, favorites, startup flow.
2. **Guide** (`feature/mac-guide`): guide service and the now/next text.
3. **A/V sync engine** (`feature/mac-avsync`): `MpegTsTiming`, the playlist probe, the loopback proxy.
4. **Window and player** (`feature/mac-window`): the SwiftUI app, after 1–3 are merged.
5. **Packaging:** the zip, a Mac "Start here", and the README section.
6. **Settings window** (`feature/mac-settings`): the sources file, validation, import, sign-in check and the
   Sources tab. It was merged before anything opened it.
7. **Settings wiring** (`feature/mac-settings-wiring`): the Settings scene, `reloadSources()` and the catalog reload,
   the footer's add-provider button, the scheme-less server rule, and dropping the beside-the-app lookup.
