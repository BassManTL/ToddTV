#!/bin/bash
# Generate the Xcode project and build the Mac app.
# Usage: scripts/build.sh [Debug|Release]   (default Debug)
# The app lands in mac/.build/DerivedData/Build/Products/<config>/ToddTV.app
set -euo pipefail
cd "$(dirname "$0")/.."
config="${1:-Debug}"
command -v xcodegen >/dev/null || { echo "xcodegen is required: brew install xcodegen" >&2; exit 1; }
xcodegen --quiet
xcodebuild build \
  -project ToddTV.xcodeproj -scheme ToddTV -configuration "$config" \
  -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath .build/DerivedData \
  -quiet
echo "Built: $(pwd)/.build/DerivedData/Build/Products/$config/ToddTV.app"
