#!/usr/bin/env python3
"""Writes the two diagrams in assets/, each for light and dark mode. No dependencies."""
from pathlib import Path

ASSETS = Path(__file__).resolve().parent.parent / "assets"
FONT = "-apple-system, 'SF Pro Text', 'Helvetica Neue', Arial, sans-serif"
LIGHT = dict(
    page="#F5F6F8", box="#FFFFFF", line="#D5D7DD", ink="#1B1C1F", soft="#5A5D65", accent="#0B5CD5", warn="#964700",
    Do=("#DCEFE9", "#146B5A"), Mu=("#E4EDFF", "#1657AA"), Ge=("#EEE7FC", "#5B3DAB"), Du=("#FBE7DF", "#A8482A"))
DARK = dict(
    page="#17181B", box="#1F2023", line="#3A3C41", ink="#ECEDEF", soft="#A9ACB4", accent="#82B4FF", warn="#FFB573",
    Do=("#1A3934", "#7BDAC4"), Mu=("#232F53", "#99BDFF"), Ge=("#35284F", "#D7BBFF"), Du=("#462B27", "#FFB39B"))


def box(c, x, y, w, h, stroke="line", width=1.5):
    return f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="14" fill="{c["box"]}" stroke="{c[stroke]}" stroke-width="{width}"/>'


def text(c, x, y, words, size=20, color="ink", weight=400, anchor="start"):
    return (f'<text x="{x}" y="{y}" font-size="{size}" font-weight="{weight}" fill="{c[color]}" '
            f'text-anchor="{anchor}">{words}</text>')


def mark(c, x, y, name, size=40):
    fill, ink = c[name]
    return (f'<rect x="{x}" y="{y}" width="{size}" height="{size}" rx="{size * .28:.0f}" fill="{fill}"/>'
            f'<text x="{x + size / 2}" y="{y + size * .66:.1f}" font-size="{size * .42:.0f}" font-weight="600" fill="{ink}" '
            f'text-anchor="middle">{name}</text>')


def page(c, height, label, parts):
    return "\n".join([
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 960 {height}" font-family="{FONT}" role="img" aria-label="{label}">',
        f'<rect x="1" y="1" width="958" height="{height - 2}" rx="18" fill="{c["page"]}" stroke="{c["line"]}" stroke-width="2"/>',
        *parts, "</svg>", ""])


def before_after(c):
    parts = [text(c, 32, 50, "Without: four places to check", 23, weight=600), text(c, 548, 50, "With: one list", 23, weight=600)]
    agents = [("Do", "ChatGPT Dot"), ("Mu", "Meta Muse"), ("Ge", "Google Gemini"), ("Du", "Claude Duet")]
    for i, (name, title) in enumerate(agents):
        y = 76 + i * 70
        parts += [box(c, 32, y, 400, 58), mark(c, 42, y + 9, name), text(c, 98, y + 37, title, 21, weight=600),
                  text(c, 412, y + 38, "?", 25, "soft", 600, "end")]
    parts.append(f'<path d="M462 209 H 516 M505 198 L 517 209 L 505 220" fill="none" stroke="{c["accent"]}" stroke-width="3" '
                 'stroke-linecap="round" stroke-linejoin="round"/>')
    parts.append(box(c, 548, 76, 380, 268))
    rows = [("Mu", "Move a file?", "Approval", "warn"), ("Do", "Which draft to send?", "Choice", "soft"),
            ("Ge", "Review at 3 PM?", "Question", "soft")]
    for i, (name, words, kind, color) in enumerate(rows):
        y = 92 + i * 84
        if i:
            parts.append(f'<path d="M568 {y - 8} H 908" stroke="{c["line"]}" stroke-width="1.5"/>')
        parts += [mark(c, 568, y + 12, name, 44), text(c, 628, y + 30, words, 21, weight=600), text(c, 628, y + 56, kind, 18, color, 600)]
    return page(c, 372, "Without YourTurnBar: four places to check. With YourTurnBar: one list.", parts)


def how_it_works(c):
    parts = [text(c, 32, 50, "YourTurnBar works through the apps on your Mac", 23, weight=600)]
    agents = [("Do", "ChatGPT Dot"), ("Mu", "Meta Muse"), ("Ge", "Google Gemini"), ("Du", "Claude Duet")]
    for i, (name, title) in enumerate(agents):
        y = 76 + i * 70
        parts += [box(c, 32, y, 262, 58), mark(c, 42, y + 9, name), text(c, 98, y + 37, title, 20, weight=600),
                  f'<path d="M294 {y + 29} C 330 {y + 29}, 330 210, 364 210" fill="none" stroke="{c["accent"]}" stroke-width="2.5"/>']
    parts += [box(c, 364, 154, 190, 112, "accent", 2.5), text(c, 459, 203, "macOS", 21, weight=600, anchor="middle"),
              text(c, 459, 232, "permission", 21, weight=600, anchor="middle"),
              f'<path d="M554 210 H 598" stroke="{c["accent"]}" stroke-width="2.5"/>', box(c, 598, 76, 330, 268),
              text(c, 624, 118, "YourTurnBar", 23, weight=600)]
    for i, words in enumerate(["Reads each agent", "Sorts what waits for you", "Shows one panel", "Checks, then presses once"]):
        parts += [text(c, 624, 164 + i * 46, str(i + 1), 21, "accent", 600), text(c, 650, 164 + i * 46, words, 21)]
    return page(c, 372, "YourTurnBar reads the four agents' apps through a macOS permission, all on your Mac.", parts)


for theme, colors in (("light", LIGHT), ("dark", DARK)):
    (ASSETS / f"before-after-{theme}.svg").write_text(before_after(colors))
    (ASSETS / f"how-it-works-{theme}.svg").write_text(how_it_works(colors))
