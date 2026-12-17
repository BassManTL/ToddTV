#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
config="${1:-Debug}"
case "$config" in
  Debug) mode=debug ;;
  Release) mode=release ;;
  *) echo "Usage: $0 [Debug|Release] [universal]" >&2; exit 2 ;;
esac

app=".build/products/$config/ToddTV.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
build_slice() {
  swift build -c "$mode" --product ToddTV "$@" >&2 || return 1
  swift build -c "$mode" --show-bin-path "$@"
}
if [[ ${2:-} == universal ]]; then
  arm="$(build_slice --arch arm64)"
  intel="$(build_slice --arch x86_64)"
  lipo -create "$arm/ToddTV" "$intel/ToddTV" -output "$contents/MacOS/ToddTV"
else
  bin="$(build_slice)"
  cp "$bin/ToddTV" "$contents/MacOS/"
fi

cp Info.plist "$contents/"
cp ../Assets/public-starter.m3u ../xtream.example.json "$contents/Resources/"
icons=".build/products/$config/ToddTV.iconset"
mkdir -p "$icons"
cp ToddTV/Assets.xcassets/AppIcon.appiconset/*.png "$icons/"
iconutil -c icns "$icons" -o "$contents/Resources/ToddTV.icns"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "Built $PWD/$app"
