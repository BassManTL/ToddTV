#!/bin/bash
# Launch the Mac app, screenshot its window, and quit it again.
# Usage: scripts/screenshot.sh <output.png> [seconds-to-wait]   (default 8)
#
# Launches a new instance with `open -n`, waits until <seconds-to-wait> seconds have passed since
# the launch (time for the playlist to load and the window to settle), captures that instance's
# window, then terminates only that instance. The app is $TODDTV_APP if set, otherwise the Debug
# build from scripts/build.sh (built first if it is missing).
#
# Opens a window on your screen for a few seconds. It shows whatever your own xtream.json loads.
# The terminal running this needs Screen Recording permission, or screencapture fails.
set -euo pipefail

if [ $# -lt 1 ] || [ $# -gt 2 ]; then
  echo "Usage: $0 <output.png> [seconds-to-wait]" >&2
  exit 2
fi
wait_seconds="${2:-8}"
case "$wait_seconds" in
  '' | *[!0-9]*) echo "seconds-to-wait must be a whole number, got: $wait_seconds" >&2; exit 2 ;;
esac
window_timeout=30   # how long to wait for the window to appear before giving up

mac_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
mkdir -p "$(dirname "$1")"
output="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"

if [ -n "${TODDTV_APP:-}" ]; then
  app="$TODDTV_APP"
  [ -d "$app" ] || { echo "TODDTV_APP is not a folder: $app" >&2; exit 1; }
else
  app="$mac_dir/.build/DerivedData/Build/Products/Debug/ToddTV.app"
  if [ ! -d "$app" ]; then
    echo "No Debug build yet; building it first..."
    "$mac_dir/scripts/build.sh" Debug
  fi
fi
app="$(cd "$app" && pwd -P)"
executable="$app/Contents/MacOS/ToddTV"
[ -x "$executable" ] || { echo "Not a ToddTV app (no $executable)" >&2; exit 1; }

# The PIDs of running instances of this exact executable, one per line.
instance_pids() {
  local pid command
  ps -axo pid=,command= | while read -r pid command; do
    if [ "$command" = "$executable" ]; then echo "$pid"; fi
  done || true
}

work_dir="$(mktemp -d)"
pid=""
quit_instance() {
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    kill -TERM "$pid" 2>/dev/null || true
    for _ in $(seq 1 50); do
      kill -0 "$pid" 2>/dev/null || break
      sleep 0.1
    done
    kill -0 "$pid" 2>/dev/null && kill -KILL "$pid" 2>/dev/null
  fi
  rm -rf "$work_dir"
  return 0
}
trap quit_instance EXIT
trap 'exit 130' INT TERM

# A tiny Swift program: print the ID of the on-screen layer-0 window owned by a PID.
cat > "$work_dir/find-window.swift" <<'SWIFT'
import CoreGraphics
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 3, let pid = Int32(arguments[1]), let timeout = Double(arguments[2]) else {
    FileHandle.standardError.write(Data("usage: find-window <pid> <timeout-seconds>\n".utf8))
    exit(2)
}
let deadline = Date().addingTimeInterval(timeout)
repeat {
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    for window in windows {
        guard (window[kCGWindowOwnerPID as String] as? Int32) == pid,
              (window[kCGWindowLayer as String] as? Int) == 0,
              let number = window[kCGWindowNumber as String] as? Int,
              let boundsInfo = window[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: boundsInfo as CFDictionary),
              bounds.width >= 200, bounds.height >= 200
        else { continue }
        print(number)
        exit(0)
    }
    Thread.sleep(forTimeInterval: 0.25)
} while Date() < deadline
exit(1)
SWIFT

before="$(instance_pids)"
started=$SECONDS
open -n "$app"

# `open` doesn't report the new process, so it is the one PID that wasn't running before.
new_pids=""
for _ in $(seq 1 100); do
  new_pids="$(LC_ALL=C comm -13 <(LC_ALL=C sort <<<"$before") <(instance_pids | LC_ALL=C sort))"
  [ -n "$new_pids" ] && break
  sleep 0.1
done
if [ -z "$new_pids" ]; then
  echo "ToddTV did not start: no new process for $executable" >&2
  exit 1
fi
if [ "$(wc -l <<<"$new_pids")" -ne 1 ]; then
  echo "More than one new ToddTV process appeared (another launch at the same time?); not touching any: $(tr '\n' ' ' <<<"$new_pids")" >&2
  exit 1
fi
pid="$new_pids"
echo "Launched ToddTV (pid $pid)"

window_id=""
if ! window_id="$(swift "$work_dir/find-window.swift" "$pid" "$window_timeout")" || [ -z "$window_id" ]; then
  if ! kill -0 "$pid" 2>/dev/null; then
    echo "ToddTV (pid $pid) quit before showing a window" >&2
  else
    echo "ToddTV (pid $pid) showed no window within ${window_timeout}s" >&2
  fi
  exit 1
fi

# Give the app the rest of the wait, counted from the launch, to load its catalog.
remaining=$((wait_seconds - (SECONDS - started)))
[ "$remaining" -gt 0 ] && sleep "$remaining"
kill -0 "$pid" 2>/dev/null || { echo "ToddTV (pid $pid) quit while waiting" >&2; exit 1; }

rm -f "$output"
if ! screencapture -x -o -l "$window_id" "$output" || [ ! -s "$output" ]; then
  echo "screencapture did not write $output (window $window_id). Does this terminal have Screen Recording permission?" >&2
  exit 1
fi
echo "Screenshot: $output"
