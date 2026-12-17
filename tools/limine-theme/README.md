# Limine boot theme

A themed Limine boot menu: the davidkhanks logo above the menu, light-blue
entries, and key hints. The design canvas is private; this folder builds it.

Limine draws only text, so the theme has two layers:

| Layer | Holds | Built by |
|---|---|---|
| Wallpaper PNG | background, rings, logo, key hints | `render.py` |
| Limine | entry names, selection bar, countdown | `theme.conf` + the font from `build-font.py` |

Two profiles, picked by hostname in `profiles.sh`:

| Profile | Machine | Wallpaper / `interface_resolution` | Font scale |
|---|---|---|---|
| `desktop` | omarchy (ROG PG348Q, 21:9) | 3440x1440 | 2x2 (16x48 cells) |
| `laptop` | panther (Framework 13, 3:2) | 1920x1280 | 2x2 (16x48 cells) |

The wallpaper is drawn relative to the screen centre and shown `centered` over
a matching backdrop. So if the firmware can't give Limine the native mode, the
picture is cropped or framed rather than stretched. `./test.sh laptop 3440x1440`
shows the laptop theme on the ultrawide: the sides fill with the backdrop, and
only the key hints at the bottom are cut off.

```bash
./build.sh                    # out/<profile>/davidkhanks-boot.{png,fnt}
./test.sh desktop             # QEMU screenshots in out/screenshots/
./test.sh laptop [3440x1440]   # QEMU_MEM=160 to test a tight-memory machine
./install.sh --dry-run        # on the target machine
./install.sh                  # in a terminal: sudo, backs up limine.conf first
./install.sh --uninstall
./wallpaper.py [WxH ...]      # matching desktop wallpaper, logo centred
./wallpaper.py --logo windows 11   # plus an OS logo under it (omarchy,
                                   # cachyos, windows 11/10, apple)
./wallpaper.py --palette red  # red logo, red-tinted background; -red suffix
```

The OS logos are glyphs from JetBrains Mono Nerd Font and Omarchy's own icon
font, both already installed on Omarchy, so no logo files are kept here.

`wallpaper.py` reuses the boot wallpaper's colours and rings for a desktop
background (default sizes 3440x1440 and 2880x1920, into `out/wallpaper/`).
Copy one into `~/.config/omarchy/backgrounds/<theme>/` and pick it with
`omarchy theme bg set <path>`.

`test.sh` and `qemu-shot.py` boot a scratch ESP directory as a virtual FAT
drive, so they need no root and never touch `/boot`.

## Limits of Limine 12.9, found by testing

- **No per-entry icons.** Entries are text. The only images are the wallpaper
  and the font. The design's row icons were dropped because Limine re-centres
  the menu whenever a folder opens, so icons baked into the wallpaper drift
  out of line.
- **The selection bar is reverse video.** It is always the unselected text
  colour, with the text drawn in `term_background`'s colour. That's why it's a
  light-blue bar with navy text over light-blue entries.
- **The bar only covers the text.** Limine trims trailing spaces from titles.
  A DEL character is kept and not drawn, but it shifts the menu's centring
  and doesn't widen the bar.
- **The countdown is on the bottom text row.** `term_margin` would raise it,
  but it also shifts the menu left by the same amount, so the margin stays at
  0 and the key hints sit under the countdown.
- **Big screen modes need a lot of firmware memory.** With a wallpaper,
  Limine keeps several full-screen buffers. At the laptop's native 2880x1920
  the real Framework ran short: the wallpaper showed once, text cells were
  black, and moving the selection wiped the screen. QEMU reproduces it by
  starving the VM: 2880x1920 loses the wallpaper at 192 MB, 1920x1280 still
  works at 160 MB (`QEMU_MEM=160 ./test.sh laptop`). So the laptop runs at
  1920x1280, which the panel scales up. The desktop's 3440x1440 is nearly as
  big, so watch for the same symptom there.
- **Font cells are 8 dots wide.** That's fixed by Limine. The font is
  JetBrains Mono rendered 1-bit in an 8x24 cell and scaled up by the profile.

## Assets

- `assets/logo-clean.svg`: the clean davidkhanks logo, with its C2PA
  provenance metadata stripped.
- `assets/logo-red.svg`: the red version, made from `logo-clean.svg` by
  swapping its two colours (#89D5F5 to #FF5A5F, #2376BA to #C1121F), which
  is the only difference from the original red file apart from its metadata.
