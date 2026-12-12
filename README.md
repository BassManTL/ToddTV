# ToddTV

**[Download ToddTV for Windows](https://github.com/BassManTL/ToddTV/releases/latest/download/ToddTV-win-x64.zip)**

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
