#!/usr/bin/env python3
"""Render a desktop wallpaper in the boot theme's style: the same background
and rings, with the logo in the middle of the screen and no key hints.

Sizes are relative to the screen height, so any resolution gets the same
composition. Defaults to the ultrawide and the Framework 13's panel.

Usage: wallpaper.py [WxH ...] [--out-dir DIR]
"""
import argparse
import pathlib

from PIL import Image

from render import ASSETS, LAYOUT, draw_rings, svg_to_image

# As fractions of the screen height. The boot screen's rings are 560 and 760
# around a 257-high logo on a 1080 canvas; keep those proportions to the logo.
LOGO_HEIGHT = 0.30
LOGO_ASPECT = 296 / 257


def render(w, h, out):
    base = Image.new("RGBA", (w, h), LAYOUT["background"])
    cx, cy = w / 2, h / 2

    lh = round(h * LOGO_HEIGHT)
    lw = round(lh * LOGO_ASPECT)
    ui = lh / LAYOUT["logo_size"][1]   # boot-screen units per pixel here
    draw_rings(base, cx, cy, LAYOUT["rings"], ui)

    logo = svg_to_image(ASSETS / "logo-clean.svg", lw, lh)
    base.alpha_composite(logo, (round(cx - logo.width / 2),
                                round(cy - logo.height / 2)))

    out.parent.mkdir(parents=True, exist_ok=True)
    base.convert("RGB").save(out, optimize=True)
    print(f"wrote {out}")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("sizes", nargs="*", default=["3440x1440", "2880x1920"])
    ap.add_argument("--out-dir", default="out/wallpaper")
    args = ap.parse_args()
    for size in args.sizes:
        w, h = (int(v) for v in size.split("x"))
        render(w, h, pathlib.Path(args.out_dir) / f"davidkhanks-{w}x{h}.png")


if __name__ == "__main__":
    main()
