# ToddTV

**[Download ToddTV for Windows](https://github.com/BassManTL/ToddTV/releases/latest/download/ToddTV-win-x64.zip)** · **[Download ToddTV for Mac](https://github.com/BassManTL/ToddTV/releases/download/mac-v0.1.0/ToddTV-mac.zip)**

ToddTV is a dark Windows IPTV player built in C# with WPF and Windows-native Media Foundation playback. Set up M3U and Xtream sources in Playlists settings. A fresh copy opens the public IPTV-org English playlist and can fall back to a bundled starter playlist. For Xtream streams that start with audio and no video, ToddTV tries the provider's direct stream when offered. Guide data loads in the background and the banner shows current and upcoming programs. [IPTV-org English playlist](https://iptv-org.github.io/iptv/languages/eng.m3u)

New managed sources use their initial display name as the group prefix. Imported sources keep their existing group names. For example, a legacy `eng.m3u` playlist retains groups like `eng -- News`.

## Run the portable build

Extract the complete `ToddTV-win-x64.zip` archive and open `ToddTV.exe` inside the `ToddTV` folder. The app targets .NET Framework 4.8 and uses Windows-native playback; keep the complete folder together when copying it to another Windows x64 PC.

Search by channel name or filter by group. Drag the divider between Groups and Channels to resize those lists. Click a channel once, or move to it with the keyboard, to start it. Selecting another channel stops the current stream and starts the new one. Press Enter to retry the selected channel after playback ends or fails. Press Escape to leave fullscreen.

Select a channel and click its star. An outline star (☆) adds it to favorites, and a filled star (★) removes it. **Favorites only** combines with search and group filters. Favorites survive restarts and appear when you load a matching playlist. ToddTV stores only opaque identifiers for favorites. For ordinary M3U playlists, entries with the same server, name, and group share a favorite.

## Playlists settings

1. Open **Settings** and click **Add playlist**.
2. Choose **Remote M3U URL**, **Local M3U file**, or **Xtream Codes**. Paste the URL, browse to the file, or enter the Xtream server address, username, and password. A display name is optional.
3. Click **Test**, then **Save** when ToddTV finds channels. The source becomes available without restarting.

Use **Edit** to update a source, **Enable / disable** to control whether it appears in the library, and **Refresh selected** or **Refresh all** to reload channel lists. ToddTV loads all enabled sources together. [Start here.txt](Start%20here.txt)

### Import an existing setup

If you already use `xtream.json`, open **Settings**, review the detected sources, and choose **Import existing setup**. ToddTV looks in `%LOCALAPPDATA%\ToddTV` first and beside `ToddTV.exe` second. Imported Xtream accounts and M3U URLs appear in Settings. The original file remains available as a backup.

Once you save a managed setup, ToddTV uses `%LOCALAPPDATA%\ToddTV\playlists.json` at startup. Windows encrypts its connection details for your Windows account. Keep both configuration files private. The portable ZIP opens with the public English setup on a fresh Windows profile.

## Build from source

Use the supplied .NET SDK on Windows x64. The tested build targets .NET Framework 4.8 and uses the Windows-native `win-x64` runtime identifier.

```powershell
dotnet build .\ToddTV.csproj -c Release -r win-x64
dotnet publish .\ToddTV.csproj -c Release -r win-x64
```

The publish command places the portable app in the `bin\Release\net48\win-x64\publish\` folder. Windows .NET Framework 4.8 is required; no VLC runtime or bundled .NET framework is included.

## Mac version

The `mac` folder holds a native Mac port of ToddTV, written in Swift with SwiftUI. It has the same features as the Windows app (groups and channels, search, favorites, the program guide, audio sync, and the encoding readout) in a layout made for the Mac: a black window with the picture beside a floating glass panel that holds the library (All Channels, Favorites and the groups) and the channel list, a control pill at the top right, and a now-playing card at the bottom. The Guide tab shows a TV Guide grid of the next three hours (Earlier, Later and Now move the window), with a detail strip and a Watch button for the selected show, and the channel list shows what is on now under each channel's name. The sidebar button next to the window buttons (or View, Hide Sidebar) hides the library column. It plays through Apple's AVPlayer and requires macOS 14 or later; macOS 26 and later get Liquid Glass. The porting notes are in [`mac/PORTING.md`](mac/PORTING.md).

### Run the Mac build

Extract `ToddTV-mac.zip`, move the `ToddTV` folder (or just `ToddTV.app`) where you like, and open `ToddTV.app`. The app is ad-hoc signed but not notarized, so macOS blocks it the first time. [`mac/Start here.txt`](mac/Start%20here.txt) has the first-open steps for macOS 14 and for macOS 15 and later. The ZIP also includes `xtream.example.json` and the same setup instructions as the Windows build.

Until you add your own sources, ToddTV shows the free IPTV-org English list. To add your IPTV provider, click "Add your IPTV provider…" at the bottom of the library (or choose ToddTV, Settings…, then Sources) and add your Xtream account or an M3U playlist address, or use Import xtream.json… to bring in the file from the Windows app. The channels reload as soon as you add or remove a source.

ToddTV keeps your sources in `xtream.json` in `~/Library/Application Support/ToddTV/`, in the same format as the Windows file (see [Configure channel sources](#configure-channel-sources)), so a file works on both. The Mac app does not read an `xtream.json` beside `ToddTV.app`. If you edit the file by hand, close the Settings window first and restart ToddTV afterwards. Favorites are saved to `~/Library/Application Support/ToddTV/favorites.json`, in the same format as the Windows file.

### Differences from Windows

- Xtream channels always play through the provider's HLS stream (`.m3u8`). Apple's player cannot play raw `.ts` streams, so the Mac app has no direct-stream retry. When a stream has audio and no video, the readout beside Volume says so.
- The Mac app has a Settings window (ToddTV, Settings…, or ⌘,) where you add and remove accounts and playlists instead of editing `xtream.json` by hand. Your password is stored in that file, as in the Windows app, and it is readable only by your Mac user account. The Keychain would ask for its password again after every update, because the app is not signed with a developer certificate. In the account form you can type a server such as `provider.example.com:8080`; the Mac app saves it as `http://provider.example.com:8080`.
- Audio sync works through a small local proxy on `127.0.0.1`. When an offset is set, the channel plays through the proxy, which shifts the audio timing in the stream. At 0 ms the player connects to the stream directly. Only this app uses the proxy, and it does not accept connections from other computers.

### Build the Mac app from source

Install Apple’s Command Line Tools with `xcode-select --install`. The build uses Swift 6, Swift Package Manager, and the macOS SDK.

```sh
mac/scripts/build.sh      # builds mac/.build/products/Debug/ToddTV.app
mac/scripts/test.sh       # runs the ToddTVCore unit tests
mac/scripts/package.sh    # builds the universal ZIP at mac/dist/ToddTV-mac.zip
```

[`mac/scripts/README.md`](mac/scripts/README.md) lists every script and its options.
