# ToddTV feature spec

## 1. Playlist setup and management

Add **Settings → Playlists** to ToddTV. Users should be able to set up and manage multiple sources from one place. Keep the main player focused on choosing and watching channels. Use ToddTV’s dark theme and standard Windows mouse, keyboard, and file-picker behavior.

### Add a playlist

1. Click **Add playlist** and choose **M3U playlist** or **Xtream Codes**.
2. For M3U, paste an HTTP(S) URL or use **Browse** to pick a local `.m3u` or `.m3u8` playlist file. For Xtream, enter the server address, username, and masked password. Both forms allow an optional display name.
3. Click **Test**. ToddTV checks the playlist or retrieves the live channel catalog in the background. It reports the channels found or an actionable error, such as a rejected login, missing file, or unreachable server. Keep the form editable on failure. Testing uses catalog requests and leaves the current stream playing.
4. Click **Save** after a successful test. Add the channels to the existing catalog without a restart. For an unnamed remote M3U or Xtream source, use the server hostname as the display name. For a local file, use its filename stem. Allow two accounts on the same server and distinguish them by display name.

Cancel at any point to discard the draft. If the fields change after a successful test, require a new test before saving. Show progress and offer cancellation while network or parsing work runs.

### Manage playlists

| Action | Behavior |
| --- | --- |
| Refresh | Refresh a single source or all enabled sources. Show the latest result and the last successful refresh. Keep a working catalog available when a refresh fails. |
| Edit | Rename a source without interrupting playback. Retest changes to its connection details before applying them. |
| Disable or enable | Temporarily remove a source’s channels from browsing and keep its settings. Load every enabled source together at startup. |
| Reorder | Move sources up or down. Order their group sections accordingly and preserve the familiar source prefixes. |
| Remove | Confirm removal by display name. Keep other sources and local preferences intact. |

List each source’s name, type, enabled state, and refresh status. Use generic error details and omit credentials, signed playlist URLs, and full stream URLs from diagnostics. Keep source identities stable across edits so favorites, hidden groups, and future guide mappings can survive a rename. Preserve the existing playback session during catalog changes and apply the updated catalog the next time the viewer chooses a channel.

### Existing JSON and portable startup

- Continue to discover existing `xtream.json` files using ToddTV’s current precedence. Show the active file’s sources in Settings and offer **Import existing setup** when the user wants to manage them in the app. Review their names and types before importing, keep the original file intact, and avoid importing the same source twice. After an import, the managed list supplies the active sources and the JSON remains available as a backup.
- Store managed settings per Windows user. Use Windows credential protection for passwords and URLs carrying access tokens. Keep samples and the portable ZIP public-only.
- Open the free English catalog on a fresh copy with no setup. Preserve ToddTV’s local starter fallback when the remote catalog is unavailable.
- Build on the existing playlist parser, Xtream catalog loading, and Windows playback. Keep the portable app installer-free and reuse its existing runtime dependencies.

### Acceptance checks

- With a clean Windows profile, open the public English channels and add a second public playlist entirely in Settings.
- Add two fixture Xtream accounts on the same server. Confirm that both appear together after saving and after restarting.
- Cancel a draft and restart. Confirm that no source or credentials from the draft are saved.
- Test a bad address, rejected login, missing file, and cancellation. When someone supplies a single HLS video manifest as a playlist, explain that the form expects a list of channels. Confirm that current playback and other sources remain available and errors contain no secrets.
- Refresh one of two sources while the other plays. Refresh all with one failing source. Keep catalog entries available from successful loads and show per-source status.
- Import an existing JSON with both source types. Verify that the original file stays intact and that a repeated import produces no duplicates.
- Disable, re-enable, rename, and reorder a source. Verify that those changes survive restart and that favorites and hidden groups still follow the intended channels and groups.

## 2. Browsing and TV guide

- Add a **Guide** view with channel rows and programs aligned to time. Show a current-time marker, selected program details, and a **Now** action to return to the live time. Selecting a program cell updates its details. Choosing **Watch live** or double-clicking a current program tunes the channel. Browsing other programs leaves the current stream playing.
- Use existing group, favorites, and channel-search filters in the guide. Add program-title search once schedule data is available for the displayed channels.
- Keep ToddTV’s Now, Elapsed, and Next banner. Open the full guide on demand so the guide can use the window without reducing everyday picture area.
- Reuse the current background guide loader. Start with schedules already available through XMLTV or Xtream. Distinguish a loading row from a row with no listings. Keep browsing responsive as listings arrive and avoid issuing a request for every channel at once.
- Extend browsing with recent channels and optional favorite ordering once playlist identities are stable. Use Windows-style shortcuts and the existing Groups context menu for organization.

Acceptance checks include moving across the timeline with keyboard and mouse, using **Now** from another hour, and opening a guide that mixes scheduled and unscheduled channels. Program times should display in the local timezone. Only explicit watch actions should change the stream.

## 3. Provider-dependent features to evaluate later

| Feature | What ToddTV would need |
| --- | --- |
| Catch-up | Identify eligible channels and provider playback windows. Offer past-program playback only for verified sources. Separate it from recording or buffering live TV locally. |
| Multiview | Respect provider connection limits and demonstrate that two streams can run on the Windows playback stack within the package and resource budget. Some accounts allow just one stream. |
| Recording | Decide how to store, schedule, and recover a recording. Validate disk usage, connection limits, and behavior when Windows sleeps before adding controls. |
| VOD, series, and additional source types | Establish demand independently. The first playlist-manager version covers M3U and Xtream live TV, the formats ToddTV already supports. |

## Reference observations

On the Shield, TiviMate 5.3.3 opened playlist setup from Settings. The first screen chose the source type. M3U offered URL entry, paste, and a local file. Xtream used separate server address, username, and password fields with TV and VOD choices. Playlist settings exposed refresh-all and reordering. The guide showed program details, a live-time marker, and favorites across all playlists or within a single source. The inspection stopped at blank setup forms, so post-submit behavior in this spec is a proposed ToddTV workflow.

The publisher also lists catch-up, recording, search, and multiview. Those capabilities informed the future scope. [TiviMate’s Google Play listing](https://play.google.com/store/apps/details?id=ar.tvplayer.tv&hl=en-US)
