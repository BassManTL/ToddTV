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
