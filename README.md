# ToddTV

**[Download ToddTV for Windows](https://github.com/BassManTL/ToddTV/releases/latest/download/ToddTV-win-x64.zip)**

ToddTV is a dark Windows IPTV player built in C# with WPF and Windows-native Media Foundation playback. At startup it automatically loads an Xtream account file when present; otherwise it opens the public [IPTV-org English playlist](https://iptv-org.github.io/iptv/languages/eng.m3u). If the default catalog is unavailable, ToddTV opens its bundled demo playlist. For Xtream streams that start with audio and no video, ToddTV tries the provider's direct stream when offered. Guide data loads in the background and the banner shows the current and upcoming programs when listings are available.

Remote M3U catalog groups start with the playlist filename. For example, `eng.m3u` produces groups like `eng -- News`.

## Run the portable build

Extract the complete `ToddTV-win-x64.zip` archive and open `ToddTV.exe` inside the `ToddTV` folder. The app targets .NET Framework 4.8 and uses Windows-native playback; keep the complete folder together when copying it to another Windows x64 PC.

Search by channel name or filter by group. Drag the divider between Groups and Channels to resize those lists. Click a channel once, or move to it with the keyboard, to start it. Selecting another channel stops the current stream and starts the new one. Press Enter to retry the selected channel after playback ends or fails. Press Escape to leave fullscreen.

Select a channel and click its star. An outline star (☆) adds it to favorites, and a filled star (★) removes it. **Favorites only** combines with search and group filters. Favorites survive restarts and appear when you load a matching playlist. ToddTV stores only opaque identifiers for favorites. For ordinary M3U playlists, entries with the same server, name, and group share a favorite.

## Configure channel sources

ToddTV loads its sources from `xtream.json` at startup. The file can contain Xtream live-TV accounts, remote M3U URLs, or both. Restart ToddTV after editing it. Xtream server addresses can include a port, base path, or `player_api.php` endpoint. Use HTTPS when your provider offers it.

The repository includes [`xtream.example.json`](xtream.example.json), a safe playlists-only template using the public IPTV-org English playlist. Copy it to `xtream.json` beside `ToddTV.exe` or to `%LOCALAPPDATA%\ToddTV\xtream.json`, then add your own private account values if needed. Keep the resulting `xtream.json` private; it is ignored by Git. The packaged [`Start here.txt`](Start%20here.txt) repeats these setup instructions.

  For more than one account, use this format. `name` is optional; ToddTV uses `Account 1`, `Account 2`, and so on when it is omitted. Named accounts prefix the channel groups in the combined library, which keeps similarly named provider groups distinct.

  ```json
  {
    "accounts": [
      {"name":"First","serverUrl":"https://first.example.com:8443","username":"first-user","password":"first-password"},
      {"name":"Second","serverUrl":"https://second.example.com:8443","username":"second-user","password":"second-password"}
    ]
  }
  ```

  Add a `playlists` array of absolute HTTP(S) M3U URLs to load remote catalogs alongside accounts, or use it by itself. URLs must not include username/password information. Each source loads independently, so a reachable catalog can still appear when another configured source fails.

  ```json
  {
    "accounts": [
      {"name":"Provider","serverUrl":"https://provider.example.com:8443","username":"YOUR_USERNAME","password":"YOUR_PASSWORD"}
    ],
    "playlists": [
      "https://iptv-org.github.io/iptv/languages/eng.m3u"
    ]
  }
  ```

  For a playlists-only file, use this format.

  ```json
  {"playlists":["https://iptv-org.github.io/iptv/languages/eng.m3u"]}
  ```

  Valid JSON scopes are one legacy top-level Xtream account with an optional `playlists` array, an `accounts` array with an optional `playlists` array, or a non-empty `playlists` array by itself. Arrays must be non-empty and contain only their expected item type.

  To load this file automatically at startup, save it as `xtream.json` in `%LOCALAPPDATA%\ToddTV\` or beside `ToddTV.exe`. The local-app-data file takes precedence when both exist. ToddTV checks only those two exact paths; it does not search for account files or write credentials. If a discovered file is invalid or none of its configured sources can load, ToddTV safely falls back to the normal public/demo startup catalog.

  For a single account, the flat format also works.

  ```json
  {"serverUrl":"https://example.com:8443","username":"YOUR_USERNAME","password":"YOUR_PASSWORD"}
  ```

  Common server/URL and user aliases are recognized, but conflicting or malformed fields are rejected. Keep account JSON files private.
The startup fallback uses IPTV-org English and switches to the bundled demo if that catalog is unavailable. [IPTV-org playlists](https://github.com/iptv-org/iptv/blob/master/PLAYLISTS.md)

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

Use a Mac with Xcode 16 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
mac/scripts/build.sh      # builds mac/.build/DerivedData/Build/Products/Debug/ToddTV.app
mac/scripts/test.sh       # runs the ToddTVCore unit tests
mac/scripts/package.sh    # builds the universal ZIP at mac/dist/ToddTV-mac.zip
```

[`mac/scripts/README.md`](mac/scripts/README.md) lists every script and its options. The Xcode project is generated from `mac/project.yml`; it is not committed.
