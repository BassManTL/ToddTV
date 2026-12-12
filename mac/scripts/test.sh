#!/bin/bash
# Run the ToddTVCore unit tests (no app launch, no network).
# Extra arguments go to `swift test`, e.g. scripts/test.sh --filter PlaylistParser
set -euo pipefail
cd "$(dirname "$0")/../ToddTVCore"
swift test "$@"
