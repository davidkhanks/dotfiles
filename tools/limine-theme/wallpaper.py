#!/usr/bin/env python3
"""Render a desktop wallpaper in the boot theme's style: the same background
and rings, with the logo in the middle of the screen and no key hints.

Sizes are relative to the screen height, so any resolution gets the same
composition. Defaults to the ultrawide and the Framework 13's panel.

With --logo, an OS logo goes under the main one, flat in the colour of the
logo's name, so each OS's copy can be told apart. The main logo stays where
it is, so the variants line up when you switch between them.

With --palette red, the red logo is used and the background, rings and OS
logo are recoloured to match; output files get a -red suffix.

Usage: wallpaper.py [WxH ...] [--logo OS] [--palette blue|red] [--out-dir DIR]
       OS: omarchy, cachyos, windows 11, windows 10, apple
"""
import argparse
import pathlib
import re

from PIL import Image, ImageDraw, ImageFont

from render import ASSETS, LAYOUT, draw_rings, svg_to_image

# As fractions of the screen height. The boot screen's rings are 560 and 760
# around a 257-high logo on a 1080 canvas; keep those proportions to the logo.
LOGO_HEIGHT = 0.30
LOGO_ASPECT = 296 / 257

# OS logos are glyphs from fonts already on an Omarchy machine, so no logo
# files live in this repo. Each fits a box OS_BOX high (and up to 1.6x that
# wide), its top OS_GAP below the main logo; both are fractions of the height.
# Colour schemes. blue is the boot theme's own (render.py's LAYOUT). red uses
# the red logo, and its background and rings are the blue ones with the hue
# turned from the blue logo's dark tone (#2376BA, 207 deg) to the red logo's
# (#C1121F, 356 deg), lightness and saturation kept, so it is equally dark.
# os_colour is each logo's "davidkhanks" text colour.
PALETTES = {
    "blue": {"logo": "logo-clean.svg", "background": LAYOUT["background"],
             "rings": LAYOUT["rings"], "os_colour": "#89D5F5"},
    "red": {"logo": "logo-red.svg", "background": "#200A0A",
            "rings": [(560, "#3B1212"), (760, "#34100F")],
            "os_colour": "#FF5A5F"},
}
OS_BOX = 0.075
OS_GAP = 0.06
NERD = "/usr/share/fonts/TTF/JetBrainsMonoNerdFont-Regular.ttf"
OMARCHY = "/usr/share/omarchy/default/fonts/omarchy/omarchy.ttf"
OS_LOGOS = {
    # name: (font, Nerd Fonts glyph name, or a codepoint)
    "omarchy": (OMARCHY, 0xE900),
    "cachyos": (NERD, "linux-cachyos"),
    "windows11": (NERD, "dev-windows11"),
    "windows10": (NERD, "md-microsoft_windows"),
    "apple": (NERD, "fa-apple"),
}
ALIASES = {"macos": "apple", "mac": "apple", "cachy": "cachyos",
           "win11": "windows11", "win10": "windows10"}


def os_key(words):
    key = re.sub(r"[\s_-]+", "", " ".join(words).lower())
    key = ALIASES.get(key, key)
    if key not in OS_LOGOS:
        raise SystemExit(f"unknown --logo {' '.join(words)!r}; "
                         f"choose from: {', '.join(OS_LOGOS)}")
    return key


def os_glyph(key, box_w, box_h, colour):
    """The OS logo as an RGBA image fitted inside box_w x box_h."""
    path, glyph = OS_LOGOS[key]
    if isinstance(glyph, str):
        from fontTools.ttLib import TTFont
        by_name = {v: k for k, v in TTFont(path).getBestCmap().items()}
        glyph = by_name[glyph]
    ch = chr(glyph)
    # Measure the ink at a reference size, then scale to fit the box.
    x0, y0, x1, y1 = ImageFont.truetype(path, 1000).getbbox(ch)
    size = int(1000 * min(box_w / (x1 - x0), box_h / (y1 - y0)))
    font = ImageFont.truetype(path, size)
    x0, y0, x1, y1 = font.getbbox(ch)
    mask = Image.new("L", (x1 - x0, y1 - y0), 0)
    ImageDraw.Draw(mask).text((-x0, -y0), ch, font=font, fill=255)
    img = Image.new("RGBA", mask.size, colour)
    img.putalpha(mask)
    return img


def render(w, h, out, os_logo=None, palette="blue"):
    pal = PALETTES[palette]
    base = Image.new("RGBA", (w, h), pal["background"])
    cx, cy = w / 2, h / 2

    lh = round(h * LOGO_HEIGHT)
    lw = round(lh * LOGO_ASPECT)
    ui = lh / LAYOUT["logo_size"][1]   # boot-screen units per pixel here
    draw_rings(base, cx, cy, pal["rings"], ui)

    logo = svg_to_image(ASSETS / pal["logo"], lw, lh)
    base.alpha_composite(logo, (round(cx - logo.width / 2),
                                round(cy - logo.height / 2)))

    if os_logo:
        box = h * OS_BOX
        mark = os_glyph(os_logo, box * 1.6, box, pal["os_colour"])
        top = cy + logo.height / 2 + h * OS_GAP
        base.alpha_composite(mark, (round(cx - mark.width / 2),
                                    round(top + (box - mark.height) / 2)))

    out.parent.mkdir(parents=True, exist_ok=True)
    base.convert("RGB").save(out, optimize=True)
    print(f"wrote {out}")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("sizes", nargs="*")
    ap.add_argument("--logo", nargs="+", metavar="OS",
                    help="add an OS logo: " + ", ".join(OS_LOGOS))
    ap.add_argument("--palette", choices=PALETTES, default="blue")
    ap.add_argument("--out-dir", default="out/wallpaper")
    args = ap.parse_args()
    # "--logo windows 11 3440x1440" lets --logo swallow the size; hand it back.
    sizes = list(args.sizes)
    words = []
    for word in args.logo or []:
        (sizes if re.fullmatch(r"\d+x\d+", word) else words).append(word)
    os_logo = os_key(words) if args.logo else None
    suffix = f"-{os_logo}" if os_logo else ""
    if args.palette != "blue":
        suffix += f"-{args.palette}"
    for size in sizes or ["3440x1440", "2880x1920"]:
        w, h = (int(v) for v in size.split("x"))
        out = pathlib.Path(args.out_dir) / f"davidkhanks-{w}x{h}{suffix}.png"
        render(w, h, out, os_logo, args.palette)


if __name__ == "__main__":
    main()
