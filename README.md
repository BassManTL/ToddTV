# ToddTV

**[Download ToddTV for Windows](https://github.com/BassManTL/ToddTV/releases/latest/download/ToddTV-win-x64.zip)** · **[Download ToddTV for Mac](https://github.com/BassManTL/ToddTV/releases/download/mac-v0.1.0/ToddTV-mac.zip)**

ToddTV is a lightweight IPTV player for Windows and macOS. Watch live TV from an M3U playlist or Xtream Codes account, search by channel or group, and save favorites. Both apps show current and upcoming programs when your provider supplies guide data. You can also adjust audio sync and view stream encoding details.

To try ToddTV without an account, open the app and select a channel. Both versions start with the [public IPTV-org English playlist](https://iptv-org.github.io/iptv/languages/eng.m3u) and include a starter playlist as a fallback.

## Get started

| | [Windows](#windows) | [Mac](#mac) |
| --- | --- | --- |
| Requirements | Windows x64 with .NET Framework 4.8 | macOS 14 or later on Apple Silicon or Intel |
| Installation | Extract the whole ZIP and run `ToddTV.exe`. Keep the folder together when moving it. | Unzip and drag `ToddTV.app` to Applications. See the [first-open instructions](mac/Start%20here.txt). |
| Sources | M3U URLs, local M3U files, Xtream Codes | M3U URLs, Xtream Codes |
| Program guide | Current and upcoming shows in the banner | Now-playing card, channel listings and a three-hour guide grid |
| Xtream playback | Tries the direct stream if HLS starts with audio but no video and the provider offers a fallback | Requires HLS (`.m3u8`). Raw `.ts` streams are unsupported. |

When adding a provider, enter the full `https://` address if available. Keep files containing account details private.

## Windows

The portable Windows app uses Media Foundation for playback. See the [Windows setup guide](Start%20here.txt) for a quick walkthrough.

Search by channel name or filter by group. Drag the divider between Groups and Channels to resize those lists. Click a channel once, or move to it with the keyboard, to start it. Selecting another channel stops the current stream and starts the new one. Press Enter to retry the selected channel after playback ends or fails. Press Escape to leave fullscreen.

Select a channel and click its star. An outline star (☆) adds it to favorites, and a filled star (★) removes it. **Favorites only** combines with search and group filters. Favorites survive restarts and appear when you load a matching playlist. ToddTV stores only opaque identifiers for favorites. For ordinary M3U playlists, entries with the same server, name, and group share a favorite.

### Add a playlist or account

1. Open **Settings** and click **Add playlist**.
2. Choose **Remote M3U URL**, **Local M3U file**, or **Xtream Codes**. Paste the URL, browse to the file, or enter the Xtream server address, username, and password. A display name is optional.
3. Click **Test**, then **Save** when ToddTV finds channels. The source becomes available without restarting.

Use **Edit** to update a source, **Enable / disable** to control whether it appears in the library, and **Refresh selected** or **Refresh all** to reload channel lists. ToddTV loads all enabled sources together.

New managed sources use their initial display name as the group prefix. Imported sources keep their existing group names. For example, a legacy `eng.m3u` playlist retains groups like `eng -- News`.

### Import an existing setup

If you already use `xtream.json`, open **Settings**, review the detected sources, and choose **Import existing setup**. ToddTV looks in `%LOCALAPPDATA%\ToddTV` first and beside `ToddTV.exe` second. Imported Xtream accounts and M3U URLs appear in Settings. The original file remains available as a backup.

Once you save a managed setup, ToddTV uses `%LOCALAPPDATA%\ToddTV\playlists.json` at startup. Windows encrypts its connection details for your Windows account. Keep both configuration files private. The portable ZIP opens with the public English setup on a fresh Windows profile.

## Mac

The Mac app uses Apple’s AVPlayer. The download is ad-hoc signed and hasn’t been notarized by Apple. If macOS blocks the first launch, follow the [Mac setup guide](mac/Start%20here.txt) only if you trust the download.

### Watch TV and browse the guide

- Choose a channel to start playback. Right-click a channel to add it to **Favorites**.
- Open **Guide** to browse three hours at a time. Use **Earlier**, **Later**, or **Now** to move through the schedule. Select a show for details, then click **Watch** to tune to that channel.
- Press **Control-Command-S** to toggle the sidebar or **Escape** to leave full screen.

### Add a playlist or account

1. Choose **ToddTV → Settings → Sources** or click **Add your IPTV provider…** in the library.
2. Click **+** under **IPTV Accounts** for Xtream Codes or **Playlists** for an M3U URL.
3. For Xtream, enter your server, username and password, then click **Check Sign-In**. A server entered without a scheme generally defaults to unencrypted HTTP.
4. Click **Add**. ToddTV reloads the channel list automatically.

### Import an existing setup

Choose **Import xtream.json…** in Sources to bring over Xtream accounts and playlist URLs from a Windows `xtream.json` file. The encrypted Windows `playlists.json` file is specific to your Windows account.

ToddTV stores sources in `~/Library/Application Support/ToddTV/xtream.json` and favorites in `favorites.json` in the same folder. The sources file contains plaintext passwords and is saved with owner-only permissions. If you edit it manually, close Settings first and restart ToddTV afterward.

When you set a nonzero audio offset, ToddTV routes the stream through a local proxy on `127.0.0.1` to adjust audio timing. At 0 ms, AVPlayer connects directly.

## Build from source

### Windows (C# and WPF)

Install the .NET SDK on Windows x64. The tested build targets .NET Framework 4.8 and uses the Windows-native `win-x64` runtime identifier.

```powershell
dotnet build .\ToddTV.csproj -c Release -r win-x64
dotnet publish .\ToddTV.csproj -c Release -r win-x64
```

The publish command places the portable app in the `bin\Release\net48\win-x64\publish\` folder. Windows .NET Framework 4.8 is required; no VLC runtime or bundled .NET framework is included.

### Mac (Swift and SwiftUI)

Install Apple’s Command Line Tools with `xcode-select --install`. The build uses Swift 6, Swift Package Manager, and the macOS SDK.

```sh
mac/scripts/build.sh      # builds mac/.build/products/Debug/ToddTV.app
mac/scripts/test.sh       # runs the ToddTVCore unit tests
mac/scripts/package.sh    # builds the universal ZIP at mac/dist/ToddTV-mac.zip
```

[`mac/scripts/README.md`](mac/scripts/README.md) lists every script and its options.

See the [Mac porting notes](mac/PORTING.md) for implementation details and platform differences.
