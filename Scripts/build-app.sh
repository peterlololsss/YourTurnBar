#!/bin/bash
# Builds dist/YourTurnBar.app.
#   YOURTURNBAR_SIGN_IDENTITY  name or SHA-1 of a code signing identity that is already in the keychain.
#                           Without it the app is signed ad hoc, and macOS may ask for permissions again.
#   YOURTURNBAR_SCRATCH_PATH   build folder, default .build
set -euo pipefail
cd "$(dirname "$0")/.."
identity="${YOURTURNBAR_SIGN_IDENTITY:--}"
scratch="${YOURTURNBAR_SCRATCH_PATH:-.build}"

swift build -c release --product YourTurnBar --scratch-path "$scratch"
bin="$(swift build -c release --scratch-path "$scratch" --show-bin-path)/YourTurnBar"
app="dist/YourTurnBar.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$bin" "$app/Contents/MacOS/YourTurnBar"
install -m 644 Info.plist "$app/Contents/Info.plist"
install -m 644 Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
# The debug symbols name the folders of the Mac that built it.
strip -S "$app/Contents/MacOS/YourTurnBar"
codesign --force --sign "$identity" "$app"
if [ "$identity" != "-" ]; then
    # Permissions stay with the team, not with this one certificate, which expires after a year.
    team="$(codesign -dv "$app" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
    if [[ "$team" =~ ^[A-Z0-9]{10}$ ]]; then
        id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' Info.plist)"
        codesign --force --sign "$identity" -r="designated => identifier \"$id\" and anchor apple generic and certificate leaf[subject.OU] = \"$team\"" "$app"
    fi
fi
codesign --verify --strict "$app"
if [ "$identity" = "-" ]; then
    printf 'Built %s (ad hoc signature)\n' "$app"
else
    printf 'Built %s (signed with the given identity)\n' "$app"
fi
