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

command -v xcodegen >/dev/null || { echo "xcodegen is required: brew install xcodegen" >&2; exit 1; }

target_dir="$HOME/Applications"
target="$target_dir/ToddTV.app"
derived="$mac_dir/.build/install"
built_app="$derived/Build/Products/Release/ToddTV.app"
lsregister="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

if pgrep -f "$target/Contents/MacOS/ToddTV" >/dev/null; then
  echo "ToddTV is running from $target. Quit it (Command-Q), then run this again." >&2
  exit 1
fi

echo "Generating the Xcode project..."
xcodegen --quiet

echo "Building the Release app..."
rm -rf "$built_app"
xcodebuild build \
  -project ToddTV.xcodeproj -scheme ToddTV -configuration Release \
  -derivedDataPath "$derived" -quiet
[ -d "$built_app" ] || { echo "Build finished but $built_app is missing" >&2; exit 1; }

echo "Signing (ad hoc)..."
codesign --force --deep --sign - "$built_app"
codesign --verify --deep --strict "$built_app"

echo "Installing to $target..."
mkdir -p "$target_dir"
rm -rf "$target"
ditto "$built_app" "$target"
"$lsregister" -f "$target"
mdimport "$target" 2>/dev/null || true

echo "Installed: $target"
echo "Open it from Spotlight (type ToddTV), Launchpad, or: open \"$target\""
