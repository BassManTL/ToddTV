#!/bin/bash
# Build the shareable Mac zip, the counterpart of the Windows ToddTV-win-x64.zip.
# Usage: scripts/package.sh        (works from any directory)
#
# Builds a universal (arm64 + x86_64) Release app, ad-hoc signs it, stages
# mac/dist/ToddTV/ (ToddTV.app, "Start here.txt", xtream.example.json) and zips it to
# mac/dist/ToddTV-mac.zip. Prints the zip's path, size and SHA-256. mac/dist/ is gitignored.
# The app is not notarized: "Start here.txt" explains the first open.
set -euo pipefail

mac_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
repo_dir="$(dirname "$mac_dir")"
cd "$mac_dir"

built_app="$mac_dir/.build/products/Release/ToddTV.app"
dist="$mac_dir/dist"
stage="$dist/ToddTV"
zip="$dist/ToddTV-mac.zip"

for source_file in "$mac_dir/Start here.txt" "$repo_dir/xtream.example.json"; do
  [ -f "$source_file" ] || { echo "Missing $source_file" >&2; exit 1; }
done

"$mac_dir/scripts/build.sh" Release universal

# Checks one ToddTV.app: both architectures present, and the ad-hoc signature intact.
check_app() {
  local app="$1" archs
  archs="$(lipo -archs "$app/Contents/MacOS/ToddTV")"
  echo "  lipo -archs: $archs"
  for arch in arm64 x86_64; do
    grep -qw "$arch" <<<"$archs" || { echo "The app binary has no $arch slice (found: $archs)" >&2; exit 1; }
  done
  codesign --verify --deep --strict --verbose=2 "$app"
}

echo "Verifying the built app..."
check_app "$built_app"

echo "Staging $stage..."
rm -rf "$stage" "$zip"
mkdir -p "$stage"
ditto "$built_app" "$stage/ToddTV.app"
cp "$mac_dir/Start here.txt" "$stage/Start here.txt"
cp "$repo_dir/xtream.example.json" "$stage/xtream.example.json"

echo "Zipping..."
# No resource forks or extended attributes (macOS adds com.apple.provenance to everything): they
# would be stored as ._ files that show up as clutter wherever the zip is opened without Finder.
ditto -c -k --keepParent --norsrc --noextattr "$stage" "$zip"

# Unpack the zip somewhere else and check what a user would get.
echo "Verifying the zip..."
check_dir="$(mktemp -d)"
trap 'rm -rf "$check_dir"' EXIT
ditto -x -k "$zip" "$check_dir"
for expected in "ToddTV/ToddTV.app" "ToddTV/Start here.txt" "ToddTV/xtream.example.json"; do
  [ -e "$check_dir/$expected" ] || { echo "The zip is missing $expected" >&2; exit 1; }
done
check_app "$check_dir/ToddTV/ToddTV.app"

echo
echo "Zip:    $zip"
echo "Size:   $(stat -f %z "$zip") bytes ($(du -h "$zip" | cut -f1))"
echo "SHA256: $(shasum -a 256 "$zip" | cut -d' ' -f1)"
