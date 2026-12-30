#!/bin/bash
# Makes the pictures in assets/ again: hero-*.png, demo-*.gif, social-preview.png and the diagrams.
# The panel is rendered off screen by the UI tests with invented data. No agent's app is touched.
# Needs rsvg-convert, magick and ffmpeg (brew install librsvg imagemagick ffmpeg).
#   YOURTURNBAR_SCREENS_DIR  use pictures that were rendered before instead of rendering again
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

screens="${YOURTURNBAR_SCREENS_DIR:-}"
if [ -z "$screens" ]; then
    screens="$work/screens"
    YOURTURNBAR_SCREENS="$screens" swift test --filter "ScreenTests|StoryTests"
fi

font="-apple-system, 'SF Pro Text', 'Helvetica Neue', Arial, sans-serif"

./Scripts/make-diagrams.py

# The menu bar icon as StatusIcon.swift shows it while somebody waits.
symbol() { # color, file
    swift - "$1" "$2" <<'SWIFT'
import AppKit
let arguments = CommandLine.arguments, hex = Int(arguments[1].dropFirst(), radix: 16)!
let color = NSColor(
    srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
let style = NSImage.SymbolConfiguration(pointSize: 60, weight: .regular).applying(.init(paletteColors: [color]))
let image = NSImage(systemSymbolName: "hand.raised.fill", accessibilityDescription: nil)!.withSymbolConfiguration(style)!
let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: 120, pixelsHigh: 120, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
let size = image.size, scale = 116 / max(size.width, size.height)
image.draw(in: NSRect(
    x: 60 - size.width * scale / 2, y: 60 - size.height * scale / 2, width: size.width * scale, height: size.height * scale))
NSGraphicsContext.current?.flushGraphics()
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: arguments[2]))
SWIFT
}

# The renderer leaves 32 px around the 800 px wide panel. Cut that off and round the corners again.
panel() { # theme
    local source="$screens/home-four-items-$1.png" height
    height="$(magick identify -format '%h' "$source")"
    magick "$source" -crop "800x$((height - 64))+32+32" +repage \
        \( +clone -alpha transparent -fill white -draw "roundrectangle 0,0 799,$((height - 65)) 26,26" \) \
        -compose DstIn -composite "$work/panel-$1.png"
    magick identify -format '%h' "$work/panel-$1.png"
}

hero() { # theme, two wallpaper colors, menu bar color, its opacity, menu bar text color, text color
    local height
    height="$(panel "$1")"
    symbol "$6" "$work/hand-$1.png"
    cat > "$work/hero-$1.svg" <<SVG
<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="1640" height="$((height + 210))" font-family="$font">
  <defs>
    <linearGradient id="wall" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="$2"/><stop offset="1" stop-color="$3"/></linearGradient>
    <filter id="shadow" x="-20%" y="-20%" width="140%" height="140%"><feDropShadow dx="0" dy="18" stdDeviation="26" flood-color="#000" flood-opacity=".32"/></filter>
    <clipPath id="frame"><rect width="1640" height="$((height + 210))" rx="28"/></clipPath>
  </defs>
  <g clip-path="url(#frame)">
    <rect width="1640" height="$((height + 210))" fill="url(#wall)"/>
    <rect width="1640" height="60" fill="$4" fill-opacity="$5"/>
    <g fill="$6" font-size="26">
      <text x="44" y="39" font-weight="700">Finder</text>
      <text x="160" y="39">File</text>
      <text x="238" y="39">Edit</text>
      <text x="320" y="39">View</text>
      <text x="1596" y="39" text-anchor="end">Tue 9:41 AM</text>
    </g>
    <rect x="1170" y="7" width="104" height="46" rx="12" fill="$6" fill-opacity=".16"/>
    <image x="1186" y="13" width="34" height="34" xlink:href="hand-$1.png"/>
    <text x="1238" y="39" font-size="26" font-weight="600" fill="$6">3</text>
    <rect x="800" y="84" width="800" height="$height" rx="26" fill="#000" fill-opacity=".5" filter="url(#shadow)"/>
    <image x="800" y="84" width="800" height="$height" xlink:href="panel-$1.png"/>
    <g fill="$7">
      <text x="80" y="$((height / 2 - 10))" font-size="62" font-weight="700"><tspan x="80">Three agents</tspan><tspan x="80" dy="76">are waiting.</tspan></text>
      <text x="80" y="$((height / 2 + 146))" font-size="33" fill-opacity=".82"><tspan x="80">Muse needs a yes. Dot needs</tspan><tspan x="80" dy="46">a choice. Gemini has a question.</tspan><tspan x="80" dy="46">Answer all three right here.</tspan></text>
    </g>
  </g>
</svg>
SVG
    (cd "$work" && rsvg-convert "hero-$1.svg" -o "hero-$1.png")
    magick "$work/hero-$1.png" -strip -define png:compression-level=9 "assets/hero-$1.png"
}

hero light '#C9D6E8' '#EEE3D6' '#FFFFFF' '.55' '#1B1C1F' '#1B1C1F'
hero dark '#1F2A3D' '#3A2C33' '#000000' '.35' '#F4F5F7' '#F4F5F7'

# The demo as a short film. Every line is one picture: seconds, state, and where the pointer is.
# The places belong to the panels that StoryTests renders. Look at the result after a change to the panel.
film() { # theme, background
    local list="$work/film-$1.txt" number=0 seconds state x y file
    cat > "$work/pointer.svg" <<'SVG'
<svg xmlns="http://www.w3.org/2000/svg" width="44" height="60" viewBox="0 0 22 30"><path d="M2 2 V22 L7 17.5 L10.5 25.5 L14 24 L10.5 16.2 H17.5 Z" fill="#000" stroke="#FFF" stroke-width="1.6" stroke-linejoin="round"/></svg>
SVG
    rsvg-convert "$work/pointer.svg" -o "$work/pointer.png"
    : > "$list"
    while read -r seconds state x y; do
        number=$((number + 1))
        file="$work/film-$1-$number.png"
        magick -size 864x1250 "xc:$2" "$screens/$state-$1.png" -gravity northwest -composite "$file"
        # The renderer's own background differs from ours around the panel.
        magick "$file" -fuzz 1% -fill "$2" -draw "color 2,2 floodfill" "$file"
        [ -z "$x" ] || magick "$file" "$work/pointer.png" -gravity northwest -geometry "+$x+$y" -composite "$file"
        printf "file '%s'\nduration %s\n" "$file" "$seconds" >> "$list"
    done <<'LIST'
1.6 story-1-three 560 700
0.7 story-1-three 330 478
0.9 story-2-allowed 330 478
0.6 story-2-allowed 180 246
0.9 story-3-chosen 180 246
0.6 story-3-chosen 176 262
0.8 story-4-open 176 262
0.3 story-5-typing-1
0.3 story-5-typing-2
0.5 story-5-typing-3
0.6 story-5-typing-3 752 358
1.4 story-6-sent 752 358
0.5 story-6-sent 74 78
2.4 story-7-done
LIST
    printf "file '%s'\n" "$file" >> "$list"
    ffmpeg -v error -y -f concat -safe 0 -i "$list" -filter_complex \
        "fps=10,split[a][b];[a]palettegen=max_colors=128:stats_mode=full[p];[b][p]paletteuse=dither=none:diff_mode=rectangle" \
        "assets/demo-$1.gif"
}
film light '#DDE3EC'
film dark '#23262D'

cp assets/icon.svg "$work/icon.svg"
cat > "$work/social.svg" <<SVG
<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="1280" height="640" font-family="$font">
  <defs>
    <linearGradient id="wall" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#1F2A3D"/><stop offset="1" stop-color="#3A2C33"/></linearGradient>
  </defs>
  <rect width="1280" height="640" fill="url(#wall)"/>
  <image x="62" y="86" width="132" height="132" xlink:href="icon.svg"/>
  <text x="80" y="290" font-size="64" font-weight="700" fill="#FFFFFF">YourTurnBar</text>
  <text font-size="37" font-weight="600" fill="#FFFFFF"><tspan x="80" y="354">See which AI agent needs you,</tspan><tspan x="80" dy="48">and answer it.</tspan></text>
  <text font-size="25" fill="#C9CDD6"><tspan x="80" y="462">For ChatGPT Dot, Meta Muse,</tspan><tspan x="80" dy="36">Google Gemini and Claude Duet</tspan><tspan x="80" dy="36">on the Mac. Open source.</tspan></text>
  <image x="690" y="56" width="540" height="$(( $(magick identify -format '%h' "$work/panel-dark.png") * 540 / 800 ))" xlink:href="panel-dark.png"/>
</svg>
SVG
(cd "$work" && rsvg-convert social.svg -o social.png)
magick "$work/social.png" -strip -define png:compression-level=9 assets/social-preview.png
ls -l assets/*.png assets/*.gif | awk '{print $5, $9}'
