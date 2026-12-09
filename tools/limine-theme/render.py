#!/usr/bin/env python3
"""Render the Limine wallpaper: background, rings, logo, key hints.

Limine draws only text, so the rest of the design is baked into this PNG.
Nothing in it has to line up with a text row: the logo sits above the menu,
and Limine centres the menu on the screen itself.

Everything is placed relative to the screen centre, in units of the 1920x1080
design scaled by the profile's `ui` factor, which matches the Limine font
scale (font scale 2 = ui 1.0, font scale 3 = ui 1.5). The wallpaper is shown
`centered` over a backdrop of the same colour, so if the firmware gives Limine
a different resolution, the picture is cropped or framed, never stretched,
and the logo stays centred above the menu.

Usage: render.py --profile desktop|laptop [--out PATH]
"""
import argparse
import pathlib
import subprocess
import tempfile

from PIL import Image, ImageDraw, ImageFont

HERE = pathlib.Path(__file__).resolve().parent
ASSETS = HERE / "assets"
FONT = "/usr/share/fonts/TTF/JetBrainsMonoNerdFont-Regular.ttf"

# Per machine: native panel size, and the UI scale that matches
# term_font_scale in theme.conf (see install.sh's PROFILES).
PROFILES = {
    "desktop": {"size": (3440, 1440), "ui": 1.0},   # ROG PG348Q, 21:9
    # Framework 13, 3:2, at two-thirds of its 2880x1920 panel. At full size
    # Limine runs short of firmware memory on the real laptop: the wallpaper
    # shows once, then text cells go black and a redraw wipes it. In QEMU the
    # full size needs over 192 MB, 1920x1280 under 160 MB (see README).
    "laptop": {"size": (1920, 1280), "ui": 1.0},
}

# ---------------------------------------------------------------- layout ----
# Design units (the 1920x1080 canvas), as offsets from the screen centre.
LAYOUT = {
    "background": "#0A1420",
    # Two faint rings behind the logo: centre offset, then (radius, colour).
    "rings_center": (0, -308),
    "rings": [(560, "#12253B"), (760, "#0F2034")],
    # Logo: top-left offset and size (the design's 296x257 at 812,104).
    "logo_offset": (-148, -436),
    "logo_size": (296, 257),
    # Key hints, measured from the BOTTOM edge: Limine puts its countdown on
    # the bottom text row, and the hints go under it.
    "hints_baseline_from_bottom": 28,
    "hints_size": 18,
    "hints_gap": 48,
    "hints_key": "#C9D6E3",
    "hints_word": "#7C93AE",
    "hints": [("↑ ↓", "select"), ("Enter", "boot"), ("E", "edit entry")],
}
# ---------------------------------------------------------------------------


def svg_to_image(svg, w, h):
    with tempfile.NamedTemporaryFile(suffix=".png") as tmp:
        subprocess.run(
            ["rsvg-convert", "-w", str(w), "-h", str(h), "--keep-aspect-ratio",
             str(svg), "-o", tmp.name],
            check=True,
        )
        return Image.open(tmp.name).convert("RGBA").copy()


def draw_rings(base, cx, cy, rings, ui):
    # Drawn at 4x and scaled down, so the hairline circles are anti-aliased.
    s = 4
    w, h = base.size
    for radius, colour in rings:
        mask = Image.new("L", (w * s, h * s), 0)
        d = ImageDraw.Draw(mask)
        r = radius * ui * s
        d.ellipse((cx * s - r, cy * s - r, cx * s + r, cy * s + r),
                  outline=255, width=max(1, round(ui * s)))
        mask = mask.resize((w, h), Image.LANCZOS)
        layer = Image.new("RGBA", (w, h), colour)
        layer.putalpha(mask)
        base.alpha_composite(layer)


def draw_hints(base, L, ui):
    font = ImageFont.truetype(FONT, round(L["hints_size"] * ui))
    d = ImageDraw.Draw(base)
    gap = L["hints_gap"] * ui
    baseline = base.height - L["hints_baseline_from_bottom"] * ui
    groups = []
    for key, word in L["hints"]:
        runs = [(key, L["hints_key"]), ("  " + word, L["hints_word"])]
        groups.append((runs, sum(d.textlength(t, font=font) for t, _ in runs)))
    total = sum(w for _, w in groups) + gap * (len(groups) - 1)
    x = (base.width - total) / 2
    for runs, width in groups:
        cx = x
        for text, colour in runs:
            d.text((cx, baseline), text, font=font, fill=colour, anchor="ls")
            cx += d.textlength(text, font=font)
        x += width + gap


def render(profile, out):
    L, P = LAYOUT, PROFILES[profile]
    w, h = P["size"]
    ui = P["ui"]
    cx, cy = w / 2, h / 2
    base = Image.new("RGBA", (w, h), L["background"])

    rx, ry = L["rings_center"]
    draw_rings(base, cx + rx * ui, cy + ry * ui, L["rings"], ui)

    lw, lh = (round(v * ui) for v in L["logo_size"])
    logo = svg_to_image(ASSETS / "logo-clean.svg", lw, lh)
    ox, oy = L["logo_offset"]
    lx = round(cx + ox * ui + (lw - logo.width) / 2)
    ly = round(cy + oy * ui + (lh - logo.height) / 2)
    base.alpha_composite(logo, (lx, ly))

    draw_hints(base, L, ui)

    out = pathlib.Path(out)
    out.parent.mkdir(parents=True, exist_ok=True)
    base.convert("RGB").save(out, optimize=True)
    print(f"wrote {out} ({w}x{h})")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--profile", choices=PROFILES, required=True)
    ap.add_argument("--out")
    args = ap.parse_args()
    render(args.profile, args.out or f"out/{args.profile}/davidkhanks-boot.png")


if __name__ == "__main__":
    main()
