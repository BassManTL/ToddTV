# Mac scripts

Every script works from any directory.

- `build.sh [Debug|Release]`: generates the Xcode project with XcodeGen and builds the app (default Debug) into `mac/.build/DerivedData/Build/Products/<config>/ToddTV.app`.
- `test.sh [swift test options]`: runs the ToddTVCore unit tests; no app launch, no network. Example: `test.sh --filter PlaylistParser`.
- `package.sh`: builds a universal (arm64 + x86_64) Release app, ad-hoc signs and verifies it, and zips it with `Start here.txt` and `xtream.example.json` to `mac/dist/ToddTV-mac.zip`. Prints the zip's path, size and SHA-256.
- `screenshot.sh <output.png> [seconds-to-wait]`: launches the Debug app (building it first if missing, or `$TODDTV_APP` if set), waits that many seconds (default 8) from the launch, saves a PNG of its window, and quits only that instance. It opens a window on your screen for a few seconds and needs Screen Recording permission for your terminal.
- `make-icon.swift [output folder]`: draws the app icon (a TV with a play button on the app's dark tile and teal accent) at every macOS size and writes `mac/ToddTV/Assets.xcassets/AppIcon.appiconset`. Run it with `swift mac/scripts/make-icon.swift` after changing the drawing.
- `install.sh`: builds the Release app for this Mac, ad-hoc signs it, copies it to `~/Applications/ToddTV.app` and registers it with Launch Services, so typing ToddTV in Spotlight opens it. Leaves your settings alone; quit ToddTV first.
