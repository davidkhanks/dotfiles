#!/usr/bin/env bash
# Boot the theme in QEMU/OVMF on a scratch ESP and screenshot it.
#
#   ./test.sh desktop                 at the profile's own resolution
#   ./test.sh laptop 3440x1440        the laptop theme on a different screen
#
# Writes out/screenshots/<profile>[@<screen>]-{1-default,2-keypress,3-open}.png:
# the menu as it appears (countdown running), after a key stops the countdown,
# and with the snapshots folder opened. The menu is mock-entries-<profile>.conf,
# not a real limine.conf; nothing touches /boot. Needs qemu-system-x86 and
# edk2-ovmf.
set -euo pipefail
cd "$(dirname "$0")"
source ./profiles.sh

profile=${1:?usage: $0 desktop|laptop [WIDTHxHEIGHT]}
screen=${2:-$(profile_resolution "$profile")}
[[ $screen == "$(profile_resolution "$profile")" ]] && tag=$profile || tag="$profile@$screen"
# Keys that open the snapshots folder in each mock menu.
case $profile in
  desktop) open_keys="down down down,ret,down" ;;
  laptop)  open_keys="down,ret,down" ;;
esac

./build.sh >/dev/null
esp=$(mktemp -d)
trap 'rm -rf "$esp"' EXIT
mkdir -p "$esp/EFI/BOOT" out/screenshots
cp /usr/share/limine/BOOTX64.EFI "$esp/EFI/BOOT/"
cp "out/$profile/davidkhanks-boot.png" "out/$profile/davidkhanks-boot.fnt" "$esp/"
{
  echo "timeout: 30"   # long enough to screenshot; the real file keeps its own
  theme_for "$profile" "out/$profile"
  echo
  cat "mock-entries-$profile.conf"
} >"$esp/limine.conf"

prefix="out/screenshots/$tag"
python3 qemu-shot.py --esp "$esp" --out "$prefix" --res "$screen" --wait 8 \
  --keys "down up,$open_keys" >/dev/null
mv "$prefix-0.png" "$prefix-1-default.png"
mv "$prefix-1.png" "$prefix-2-keypress.png"
last=$(ls "$prefix"-[0-9].png | sort -V | tail -n 1)
mv "$last" "$prefix-3-open.png"
rm -f "$prefix"-[0-9].png
ls "$prefix"-*.png
