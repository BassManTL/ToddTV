#!/bin/bash
# Play the first channel in a local M3U catalog without touching saved settings.
set -euo pipefail
if [[ $# != 1 || ! -f "$1" ]]; then
  echo "Usage: $0 /path/to/channels.m3u" >&2
  exit 2
fi
catalog="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
cd "$(dirname "$0")/.."
scripts/build.sh Debug
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
printf 'verify-video\n' > "$temp/check.txt"
.build/products/Debug/ToddTV.app/Contents/MacOS/ToddTV \
    -ToddTVDebugSupportDirectory "$temp" -ToddTVDebugPlaylist "$catalog" \
    -ToddTVDebugPlay 0 -ToddTVDebugScript "$temp/check.txt" \
    -ToddTVDebugOutput "$temp/report" || { cat "$temp/report" >&2; exit 1; }
cat "$temp/report"
grep -q '^PASS  video ' "$temp/report"
