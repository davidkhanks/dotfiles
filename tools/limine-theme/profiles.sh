# Sourced by install.sh and test.sh. One line per machine profile:
#   resolution | term_font_scale
# The resolution is the panel's native one; render.py's PROFILES must agree
# (its `ui` = font scale / 2).
profile_resolution() { case $1 in desktop) echo 3440x1440 ;; laptop) echo 1920x1280 ;; esac; }
profile_font_scale() { case $1 in desktop) echo 2x2 ;; laptop) echo 2x2 ;; esac; }
# Which profile a hostname gets.
profile_for_host() { case $1 in omarchy) echo desktop ;; panther) echo laptop ;; *) return 1 ;; esac; }

# theme.conf with every @...@ filled in for <profile>, reading the built files
# from <dir>.
theme_for() {
  local profile=$1 dir=$2
  sed -e "s/@WALLPAPER_B2SUM@/$(b2sum "$dir/davidkhanks-boot.png" | cut -d' ' -f1)/" \
      -e "s/@FONT_B2SUM@/$(b2sum "$dir/davidkhanks-boot.fnt" | cut -d' ' -f1)/" \
      -e "s/@RESOLUTION@/$(profile_resolution "$profile")/" \
      -e "s/@FONT_SCALE@/$(profile_font_scale "$profile")/" \
      theme.conf
}
