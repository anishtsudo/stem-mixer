#!/bin/bash
# Builds "Stem Mixer.app". Usage: ./build.sh [folder], which defaults to the Desktop.
set -euo pipefail
cd "$(dirname "$0")"
dest="${1:-$HOME/Desktop}"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

app="$tmp/Stem Mixer.app"
code="$app/Contents/Resources/app"
mkdir -p "$app/Contents/MacOS" "$code/static"
cp -X mac/Info.plist "$app/Contents/"
cp -X server.py requirements.txt mac/launch.sh "$code/"
cp -X static/index.html "$code/static/"

swiftc -O -swift-version 5 -target arm64-apple-macosx14.0 mac/main.swift -o "$app/Contents/MacOS/StemMixer" &
main=$!
swiftc -swift-version 5 mac/make_icon.swift -o "$tmp/make_icon"
"$tmp/make_icon" "$tmp/AppIcon.iconset"
iconutil -c icns "$tmp/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
wait $main

codesign --force --sign - "$app"
rm -rf "$dest/Stem Mixer.app"
cp -R "$app" "$dest/"
echo "Built $dest/Stem Mixer.app"
