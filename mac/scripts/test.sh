#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../ToddTVCore"
developer="$(xcode-select -p)"
frameworks="$developer/Library/Developer/Frameworks"
# Command Line Tools keeps Swift Testing outside the SDK's default search paths.
if [[ -d "$frameworks/Testing.framework" ]]; then
    set -- -Xswiftc "-F$frameworks" -Xlinker "-F$frameworks" \
        -Xlinker -rpath -Xlinker "$frameworks" \
        -Xlinker -rpath -Xlinker "$developer/Library/Developer/usr/lib" "$@"
fi
swift test --disable-xctest --enable-swift-testing "$@"
