#!/bin/bash
# Install ToddTV on this Mac so it opens from Spotlight, Launchpad and the Applications folder.
# Usage: scripts/install.sh        (works from any directory)
#
# Builds the Release app for this Mac, ad-hoc signs it, copies it to ~/Applications/ToddTV.app
# (your own Applications folder; no admin password) and registers it with Launch Services, so
# typing "ToddTV" in Spotlight finds it. Your sources and favorites in
# ~/Library/Application Support/ToddTV are not touched. Quit ToddTV before running it.
set -euo pipefail

mac_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$mac_dir"

target_dir="$HOME/Applications"
target="$target_dir/ToddTV.app"
built_app="$mac_dir/.build/products/Release/ToddTV.app"
lsregister="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

if pgrep -f "$target/Contents/MacOS/ToddTV" >/dev/null; then
  echo "ToddTV is running from $target. Quit it (Command-Q), then run this again." >&2
  exit 1
fi

"$mac_dir/scripts/build.sh" Release

echo "Installing to $target..."
mkdir -p "$target_dir"
rm -rf "$target"
ditto "$built_app" "$target"
"$lsregister" -f "$target"
mdimport "$target" 2>/dev/null || true

echo "Installed: $target"
echo "Open it from Spotlight (type ToddTV), Launchpad, or: open \"$target\""
