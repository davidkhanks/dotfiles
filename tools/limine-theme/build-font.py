#!/usr/bin/env python3
"""Build Limine's menu font from JetBrains Mono.

Limine wants a raw bitmap font: 256 code page 437 glyphs, 8 dots wide, one
byte per row, rows top to bottom. Width 8 is fixed (CONFIG.md: "any other
width is refused"), height is free. Here every glyph sits in an 8x24 cell, and
the theme draws it at term_font_scale 2x2, so each character is a 16x48 cell
on screen: the 48 px row pitch the wallpaper's icons are laid out on.

JetBrains Mono's advance is 0.6 em, so 8 dots wide means a ~13 px font. At
scale 2 that reads like the design's 26 px text, a little pixelated.
FreeType's monochrome renderer (fontmode "1") keeps hinting, which is what
makes a 13 px font legible as 1-bit.

Box-drawing and block characters are drawn by hand to fill the whole cell, so
Limine's tree lines join up from one row to the next.

Usage: build-font.py [--font PATH] [--out PATH] [--preview PNG]
"""
import argparse
import pathlib

from PIL import Image, ImageDraw, ImageFont

W, H = 8, 24          # glyph cell, in font dots
FONT_PX = 13          # JetBrains Mono size whose advance is ~8 dots
BASELINE = 16         # baseline row inside the 24-row cell (text centred)

DEFAULT_FONT = "/usr/share/fonts/TTF/JetBrainsMonoNerdFont-Regular.ttf"

# CP437 0x00-0x1F and 0x7F are control codes to Python's cp437 codec, but in
# a font they are glyphs. Standard mapping (IBM PC character set).
CP437_LOW = (
    "\u0000☺☻♥♦♣♠•◘○◙♂♀♪♫☼"
    "►◄↕‼¶§▬↨↑↓→←∟↔▲▼"
)


def cp437_char(i):
    if i < 0x20:
        return CP437_LOW[i]
    if i == 0x7F:
        return "⌂"
    return bytes([i]).decode("cp437")


# Box drawing, hand-drawn. Each entry: (up, down, left, right) line weights,
# 1 = single, 2 = double, 0 = none.
BOX = {
    "│": (1, 1, 0, 0), "┤": (1, 1, 1, 0), "╡": (1, 1, 2, 0), "╢": (2, 2, 1, 0),
    "╖": (0, 2, 1, 0), "╕": (0, 1, 2, 0), "╣": (2, 2, 2, 0), "║": (2, 2, 0, 0),
    "╗": (0, 2, 2, 0), "╝": (2, 0, 2, 0), "╜": (2, 0, 1, 0), "╛": (1, 0, 2, 0),
    "┐": (0, 1, 1, 0), "└": (1, 0, 0, 1), "┴": (1, 0, 1, 1), "┬": (0, 1, 1, 1),
    "├": (1, 1, 0, 1), "─": (0, 0, 1, 1), "┼": (1, 1, 1, 1), "╞": (1, 1, 0, 2),
    "╟": (2, 2, 0, 1), "╚": (2, 0, 0, 2), "╔": (0, 2, 0, 2), "╩": (2, 0, 2, 2),
    "╦": (0, 2, 2, 2), "╠": (2, 2, 0, 2), "═": (0, 0, 2, 2), "╬": (2, 2, 2, 2),
    "╧": (1, 0, 2, 2), "╨": (2, 0, 1, 1), "╤": (0, 1, 2, 2), "╥": (0, 2, 1, 1),
    "╙": (2, 0, 0, 1), "╘": (1, 0, 0, 2), "╒": (0, 1, 0, 2), "╓": (0, 2, 0, 1),
    "╫": (2, 2, 1, 1), "╪": (1, 1, 2, 2), "┘": (1, 0, 1, 0), "┌": (0, 1, 0, 1),
}


def draw_box(img, spec):
    up, down, left, right = spec
    px = img.load()
    cx, cy = 3, H // 2  # centre column / row
    def vline(x, y0, y1):
        for y in range(y0, y1):
            px[x, y] = 1
    def hline(y, x0, x1):
        for x in range(x0, x1):
            px[x, y] = 1
    # Single lines run through the centre; double lines are two strokes
    # either side of it.
    for weight, (x_or_y, a, b, vert) in (
        (up, (cx, 0, cy + 1, True)), (down, (cx, cy, H, True)),
        (left, (cy, 0, cx + 1, False)), (right, (cy, cx, W, False)),
    ):
        if weight == 0:
            continue
        offs = (0,) if weight == 1 else (-1, 1)
        for o in offs:
            if vert:
                vline(x_or_y + o, a, b)
            else:
                hline(x_or_y + o, a, b)


def draw_block(img, ch):
    px = img.load()
    for y in range(H):
        for x in range(W):
            on = {
                "█": True,
                "▄": y >= H // 2,
                "▀": y < H // 2,
                "▌": x < W // 2,
                "▐": x >= W // 2,
                "░": (x + y) % 4 == 0,
                "▒": (x + y) % 2 == 0,
                "▓": (x + y) % 4 != 0,
            }[ch]
            if on:
                px[x, y] = 1


def render_glyph(ch, font):
    img = Image.new("1", (W, H), 0)
    if ch in BOX:
        draw_box(img, BOX[ch])
        return img
    if ch in "█▄▀▌▐░▒▓":
        draw_block(img, ch)
        return img
    if ch in ("\u0000", " "):
        return img
    d = ImageDraw.Draw(img)
    d.fontmode = "1"   # FreeType monochrome rendering, hinted
    # anchor "ls": x at the left of the advance, y on the baseline.
    d.text((0, BASELINE), ch, font=font, fill=1, anchor="ls")
    return img


def glyph_bytes(img):
    px = img.load()
    out = bytearray()
    for y in range(H):
        b = 0
        for x in range(W):
            if px[x, y]:
                b |= 0x80 >> x
        out.append(b)
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--font", default=DEFAULT_FONT)
    ap.add_argument("--out", default="out/davidkhanks-boot.fnt")
    ap.add_argument("--preview", help="also write a PNG sheet of all glyphs")
    args = ap.parse_args()

    font = ImageFont.truetype(args.font, FONT_PX)
    data = bytearray()
    glyphs = []
    for i in range(256):
        g = render_glyph(cp437_char(i), font)
        glyphs.append(g)
        data += glyph_bytes(g)

    assert len(data) == 256 * H
    out = pathlib.Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_bytes(data)
    print(f"wrote {out} ({len(data)} bytes, {W}x{H})")

    if args.preview:
        scale = 3
        sheet = Image.new("L", (16 * W * scale, 16 * H * scale), 20)
        for i, g in enumerate(glyphs):
            gx, gy = (i % 16) * W * scale, (i // 16) * H * scale
            big = g.convert("L").point(lambda v: 230 if v else 20)
            sheet.paste(big.resize((W * scale, H * scale), Image.NEAREST), (gx, gy))
        sheet.save(args.preview)
        print(f"wrote {args.preview}")


if __name__ == "__main__":
    main()
