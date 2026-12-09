#!/usr/bin/env bash
# Build the theme files: the bitmap font (shared) and one wallpaper per
# profile, into out/<profile>/. Needs python-pillow, librsvg (rsvg-convert)
# and JetBrains Mono, all of which Omarchy ships.
set -euo pipefail
cd "$(dirname "$0")"
for profile in desktop laptop; do
  python3 build-font.py --out "out/$profile/davidkhanks-boot.fnt" >/dev/null
  python3 render.py --profile "$profile"
done
