#!/usr/bin/env bash
# Install the theme onto this machine's ESP. Run it yourself, in a terminal:
# it uses sudo, and it edits the bootloader config.
#
#   ./install.sh --dry-run     show the limine.conf diff, change nothing
#   ./install.sh               install (backs up limine.conf first)
#   ./install.sh --uninstall   take the theme back out
#
# The profile (desktop or laptop: wallpaper size, resolution, font scale)
# comes from the hostname, see profiles.sh. PROFILE=laptop overrides it.
#
# What it changes:
#   * copies davidkhanks-boot.png and davidkhanks-boot.fnt to the ESP root
#   * puts theme.conf's block at the top of limine.conf, with each file's
#     BLAKE2 hash appended (a font or wallpaper whose hash does not match is
#     skipped rather than shown, so a stale hash fails safe)
#   * comments out any other copy of the theme's keys in the global section,
#     prefixed "#theme-off# ", so --uninstall can restore them exactly
# Boot entries are not touched. limine-entry-tool and limine-snapper-sync
# rewrite only entries, so the block survives kernel and snapshot updates.
# `omarchy refresh limine` replaces the whole file and would remove it.
set -euo pipefail
cd "$(dirname "$0")"

source ./profiles.sh
profile=${PROFILE:-$(profile_for_host "$(hostnamectl hostname 2>/dev/null || hostname)")} || {
  echo "no profile for this hostname; set PROFILE=desktop or PROFILE=laptop" >&2; exit 2; }
built="out/$profile"

mode=install
case ${1:-} in
  --dry-run)   mode=dry ;;
  --uninstall) mode=uninstall ;;
  '')          ;;
  *) echo "usage: $0 [--dry-run|--uninstall]" >&2; exit 2 ;;
esac

# ESP and SUDO can be overridden to test against a copy: ESP=/tmp/x SUDO= ./install.sh
SUDO=${SUDO-sudo}
esp=${ESP:-/boot}
if [[ -z ${ESP:-} && -r /etc/default/limine ]]; then
  v=$(sed -n 's/^ESP_PATH=["'\'']\?\([^"'\'']*\).*/\1/p' /etc/default/limine | tail -n 1)
  [[ -n $v ]] && esp=$v
fi
conf="$esp/limine.conf"

if [[ $mode != uninstall ]]; then
  for f in "$built/davidkhanks-boot.png" "$built/davidkhanks-boot.fnt"; do
    [[ -f $f ]] || { echo "$f missing: run ./build.sh first" >&2; exit 1; }
  done
fi

$SUDO test -f "$conf" || { echo "no $conf" >&2; exit 1; }
current=$(mktemp) new=$(mktemp) theme=$(mktemp)
trap 'rm -f "$current" "$new" "$theme"' EXIT
$SUDO cat "$conf" >"$current"
if [[ $mode == uninstall ]]; then
  cp theme.conf "$theme"     # only its markers and keys are used
else
  theme_for "$profile" "$built" >"$theme"
fi
echo "profile: $profile ($(profile_resolution "$profile"), font scale $(profile_font_scale "$profile"))"

MODE=$mode python3 - "$current" "$theme" >"$new" <<'EOF'
import os, re, sys
conf = open(sys.argv[1]).read().splitlines()
theme = open(sys.argv[2]).read().splitlines()
BEGIN, END = theme[0], theme[-1]
OFF = "#theme-off# "
# Limine accepts both spellings (interface_help_colour / _color), so they
# count as one key here; otherwise Omarchy's _color line would survive.
norm = lambda k: k.strip().lower().replace("colour", "color")
keys = {norm(l.split(":", 1)[0])
        for l in theme if l and not l.startswith("#") and ":" in l}

# Drop an existing block, wherever it is.
out, inside = [], False
for l in conf:
    if l == BEGIN: inside = True; continue
    if l == END: inside = False; continue
    if not inside: out.append(l)

# Global section = everything before the first menu entry.
first = next((i for i, l in enumerate(out) if l.startswith("/")), len(out))
head, body = out[:first], out[first:]
fixed = []
for l in head:
    if l.startswith(OFF):
        l = l[len(OFF):]                       # restore, then re-decide
    k = norm(l.split(":", 1)[0]) if ":" in l and not l.lstrip().startswith("#") else None
    if os.environ["MODE"] != "uninstall" and k in keys:
        l = OFF + l
    fixed.append(l)

if os.environ["MODE"] == "uninstall":
    result = fixed + body
else:
    result = theme + fixed + body
print("\n".join(result))
EOF

if cmp -s "$current" "$new"; then
  echo "limine.conf already matches; nothing to change."
else
  diff -u --label "$conf (now)" --label "$conf (new)" "$current" "$new" || true
fi
[[ $mode == dry ]] && exit 0

backup="$conf.pre-theme-$(date +%Y%m%d-%H%M%S)"
$SUDO cp -p "$conf" "$backup"
echo "backed up to $backup"

if [[ $mode == install ]]; then
  $SUDO install -m 0644 "$built/davidkhanks-boot.png" "$built/davidkhanks-boot.fnt" "$esp/"
else
  $SUDO rm -f "$esp/davidkhanks-boot.png" "$esp/davidkhanks-boot.fnt"
fi
$SUDO install -m 0644 "$new" "$conf"
echo "wrote $conf"

if command grep -qs '^ENABLE_ENROLL_LIMINE_CONFIG=yes' /etc/default/limine /etc/limine-entry-tool.conf; then
  echo "Config enrollment is ON: run 'sudo limine-enroll-config' now or Limine will refuse to boot."
fi
