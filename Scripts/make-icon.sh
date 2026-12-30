#!/bin/bash
# Makes Resources/AppIcon.icns again from assets/icon.svg. Needed only after a change of the drawing.
# Uses only tools that are part of macOS. sips reads SVG on recent versions of macOS (tried on 27.3).
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
set="$work/AppIcon.iconset"
mkdir "$set"

for size in 16 32 128 256 512; do
    sips -s format png --resampleHeightWidth "$size" "$size" assets/icon.svg --out "$set/icon_${size}x${size}.png" > /dev/null
    sips -s format png --resampleHeightWidth "$((size * 2))" "$((size * 2))" assets/icon.svg --out "$set/icon_${size}x${size}@2x.png" > /dev/null
done
mkdir -p Resources
iconutil --convert icns --output Resources/AppIcon.icns "$set"
echo "Made Resources/AppIcon.icns"
