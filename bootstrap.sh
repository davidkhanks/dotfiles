#!/usr/bin/env bash
#
# bootstrap.sh -- bring a fresh Omarchy machine up to this dotfiles setup.
#
# Safe to re-run: every step checks the current state before changing anything,
# and reports what it did. Re-running on a configured machine changes nothing.
#
#   ./bootstrap.sh              run everything
#   ./bootstrap.sh --dry-run    show what would change, touch nothing
#   ./bootstrap.sh --nvim-sync  also install/sync Neovim plugins (slow)
#   ./bootstrap.sh --restore-host  push hosts/<hostname>/ files back to /etc
#   ./bootstrap.sh --reconfigure   re-ask which modules to run on this machine
#
# On first run it asks which modules apply to this machine and remembers the
# answers in bootstrap.conf (git-ignored, so each machine keeps its own).
#   ./bootstrap.sh --help
#
# NOT covered (deliberately -- machine-specific and destructive to get wrong):
#   * Limine boot entries for other OSes. Partition GUIDs differ per machine.
#     Use `limine-scan` interactively, then set `timeout: no` in
#     /boot/limine.conf if you want the menu to wait for input.
#   * Anything needing a PIN (YubiKey PIV/FIDO2). Public keys are read freely;
#     private operations stay interactive by design.

set -euo pipefail

# Omarchy's CLI needs OMARCHY_PATH, and an interactive shell picks it up from
# ~/.bashrc. A non-interactive `ssh host ./bootstrap.sh` does NOT read .bashrc,
# so every `omarchy` call fails with "OMARCHY_PATH is not set" -- which is how
# a remote run silently skipped all the plugin and bar steps while still
# exiting 0. Source it here so the script does not depend on the caller's
# shell having done it.
if [[ -z ${OMARCHY_PATH:-} && -r /usr/share/omarchy/default/bash/env-bootstrap ]]; then
  source /usr/share/omarchy/default/bash/env-bootstrap
fi

# ── Configuration ───────────────────────────────────────────────────────────
DOTFILES_REPO="${DOTFILES_REPO:-https://github.com/davidkhanks/dotfiles.git}"
DOTFILES_DIR="${DOTFILES_DIR:-$HOME/dotfiles}"

# Stow packages, in the order they should be applied.
STOW_PACKAGES=(bash bin clamav claude-desktop fish foot hypr nautilus nvim omarchy slack ssh starship tmux tuxedo)

# Pacman packages this setup depends on.
#   stow             -- symlink farm manager for the dotfiles
#   libfido2         -- REQUIRED for OpenSSH hardware-key support; without it
#                       ssh-sk-helper fails with "libfido2.so.1 => not found"
#   yubikey-manager  -- ykman, for inspecting/managing the YubiKey
#   yubico-piv-tool  -- provides libykcs11.so, the PKCS#11 module ssh uses
#   pcsclite         -- PC/SC daemon; PIV/CCID access needs it running
#   age              -- decrypts the work-repo manifest (secrets/*.age)
#   age-plugin-yubikey -- lets age use the YubiKey PIV retired-slot identities
#   sops             -- decrypts the secrets kept *inside* the work repos, as
#                       opposed to the manifest above: `age` decides which
#                       repos to clone, `sops` reads what is in them. Their
#                       Makefiles shell out to it (`make view` and friends),
#                       so without it those targets fail with "command not
#                       found". Uses the age backend, which is why it is
#                       grouped here and not with the other work tools.
#   git/starship/tmux/fzf/neovim -- shipped by Omarchy's base install, so this
#                       is a no-op there (--needed). Listed because their stowed
#                       configs are applied on EVERY machine, including
#                       non-Omarchy ones where nothing else would pull them in.
#   tree-sitter-cli  -- nvim-treesitter's `main` branch compiles every parser
#                       with it. Without it the nvim config loads but no parser
#                       installs, so there is no highlighting and nothing says
#                       why beyond a one-off install error.
#   dnsmasq          -- bin/.local/bin/net-share (System > Network Mode) uses
#                       NetworkManager's shared mode, which spawns a private
#                       dnsmasq to hand the router an address. Without the
#                       binary the share fails with only "ip-config-
#                       unavailable" in the journal. Do NOT enable
#                       dnsmasq.service; NM runs its own instance. Core rather
#                       than a module because bin is stowed on every machine.
PACKAGES_CORE=(stow git starship tmux fzf neovim tree-sitter-cli dnsmasq)
#   lxqt-openssh-askpass -- Wayland-native GUI PIN prompt for the hotplug
#                           reload; gcr-ssh-askpass refuses to run standalone
#   wl-clipboard     -- wl-copy, how bin/.local/bin/otp delivers a one-time
#                       code. NOT pulled in by the omarchy package: on panther
#                       it was explicitly installed, so a fresh machine can
#                       easily lack it and otp then has nowhere to put a code.
#   libnotify        -- notify-send, otp's only output channel. It arrives as a
#                       dependency of assorted desktop apps, which is luck, not
#                       a guarantee. Without it otp's status and errors are
#                       silent -- the one failure mode worth spending a package
#                       to avoid, since a keybind has no terminal to print to.
#   zbar             -- zbarimg, which otp-add uses to read a 2FA setup QR code
#                       from a screenshot. Without it the wizard still works
#                       from a pasted setup key; only the QR option fails.
PACKAGES_YUBIKEY=(libfido2 yubikey-manager yubico-piv-tool pcsclite lxqt-openssh-askpass
                  wl-clipboard libnotify zbar)
PACKAGES_AGE=(age age-plugin-yubikey sops)  # age-based secret tooling
#   aws-cli-v2 -- the AWS CLI. Explicitly v2, not the `aws-cli` package, which
#                 is v1; they conflict and v2 provides the same `aws` binary.
#                 140 MB installed, which is why it is gated rather than core.
# Tied to work_setup because that is where AWS appears in this repo -- the
# per-project container homes seed themselves from ~/.aws. Move it to
# PACKAGES_CORE if a machine needs the CLI without the work environment.
#   bind-tools -- provides dig, which the work SSM setup script checks for
#                 before it will run. It resolves a hostname to the EC2
#                 instance behind it, so the whole proxy depends on it.
PACKAGES_WORK=(aws-cli-v2 bind-tools)
#   gamescope      -- micro-compositor. Under Hyprland it is close to required:
#                     it decouples the game's render resolution from the
#                     desktop's, so a fractionally scaled output (this laptop
#                     drives a 1.25 scale) stops resampling the game, and it can
#                     cap framerate to the panel.
#   mangohud       -- performance overlay. gamescope's --mangoapp uses it.
#   lib32-mangohud -- the same for 32-bit Proton prefixes; without it the
#                     overlay silently no-ops in older titles.
#   steam          -- listed so a rebuild restores it; already present here.
# Needs [multilib] for the lib32-* packages, which Omarchy enables by default.
PACKAGES_GAMING=(steam gamescope mangohud lib32-mangohud)
#   tailscale -- mesh VPN. Omarchy has first-party support for this (a bar
#                widget, a Taildrop receive service and an installer script),
#                so step_tailscale reproduces what
#                `omarchy-install-service-tailscale` does rather than inventing
#                its own arrangement.
PACKAGES_TAILSCALE=(tailscale)
#   cifs-utils -- mount.cifs, for SMB shares on other tailnet machines
#   keyutils   -- kernel keyring, used by cifs for credential caching
PACKAGES_SMB=(cifs-utils keyutils)
#   nautilus -- a second file manager, installed only where Folio is the
#               default (Omarchy 4.6 replaced Nautilus with it). A backup for
#               when Folio misbehaves, e.g. with the share's server offline
#               (folio#551). Folio stays the default for folders: the default
#               comes from /usr/share/applications/mimeapps.list, which outranks
#               the desktop file Nautilus installs.
PACKAGES_FILE_MANAGER_BACKUP=(nautilus)
#   clamav -- signature AV for a weekly ~/Downloads scan; SOC 2 evidence
PACKAGES_ANTIVIRUS=(clamav)
#   remmina   -- GUI remote desktop client (the Linux answer to the Windows App)
#   freerdp   -- an OPTIONAL dep of remmina, and the RDP plugin. Installing
#                remmina alone gives a remote desktop client that cannot speak
#                RDP at all, which is a confusing way to find out.
#   libsecret -- also optional; the Secret plugin. Without it remmina stores
#                connection passwords obfuscated in the .remmina profile file
#                rather than in the keyring.
PACKAGES_RDP=(remmina freerdp libsecret)

# Public keys authorized to SSH IN to this machine. Public halves only -- these
# are safe in a public repo by construction, which is the whole point of the
# asymmetry. Every login needs a physical touch on the YubiKey, because the
# private half never leaves the token.
#
# This is what lets any machine reach any other: plug the key into whichever
# machine you are sitting at, and every machine in the fleet accepts it.
SSH_AUTHORIZED_KEYS=(
  "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBEJtav4wle78BsUth+6R3Pvl4eQhZQjpqRqS0cAnUvAkVk7+vkNe+1lsmIJfpBl8PnB8tp+zAEoejLi1ebd00iY= davidkhanks-yubikey-piv-9a"
)
# sshd hardening written by step_ssh_server. Not in hosts/<hostname>/ because it
# is identical on every machine; same precedent as the udev rule written by
# step_yubikey_ssh.
SSHD_DROPIN="/etc/ssh/sshd_config.d/10-hardening.conf"

# AUR packages, installed with yay (Omarchy ships it). Left interactive on
# purpose -- yay shows PKGBUILDs for review and needs your sudo password, and
# it must never be run as root.
#   slack-desktop     -- official native Slack client
#   coolercontrol-bin -- prebuilt CoolerControl; the plain AUR `coolercontrol`
#                        package compiles a Tauri app for 10-20 minutes
AUR_SLACK=(slack-desktop)
AUR_COOLERCONTROL=(coolercontrol-bin)

# CoolerControl in the official repos, where the distro ships it.
#
# CachyOS packages it in its own `cachyos` repo (`coolercontrol` plus the
# `coolercontrold` daemon it depends on); Omarchy and plain Arch do not, and
# have to go to the AUR. Which channel to use is therefore a per-machine
# question, not a constant -- `step_packages` prefers this when `pacman -Si`
# resolves it and `step_aur_packages` falls back to AUR_COOLERCONTROL when it
# does not.
#
# This is what makes the module work on a box with no AUR helper at all. The
# CachyOS desktop has neither yay nor paru, so hardcoding the AUR name meant
# `step_aur_packages` skipped, printed a note, and CoolerControl never got
# installed -- with every other part of the module (nct6775, the service, the
# host files) reporting success around the gap.
PKG_COOLERCONTROL=coolercontrol

# Third-party Omarchy shell plugin providing an AirPods bar widget. `plugin add`
# only clones files; the plugin's own `setup` script compiles a C++/Qt6 daemon
# and enables a user service, so the build dependencies must exist first.
# Monitor profiles keyed on make/model/serial rather than port, re-applied on
# hotplug, lid events and resume. The plugin is pure QML, but it drives an
# external hyprmoncfg binary, so the AUR package must exist before it is useful.
# A settings GUI covering Hyprland, keybindings, tmux and more. Self-contained
# QML plus its own bin/, so no external package. Note it edits config files that
# this repo stows -- see the symlink caveat in README.md.
# Brave via Omarchy's own installer rather than a bare AUR install: it also
# sets up /etc/brave/policies/managed, copies Omarchy's chromium flags to
# ~/.config/brave-flags.conf, installs the copy-url and yt-dlp native messaging
# hosts, and applies the current theme to the browser.
BRAVE_DESKTOP_ID="brave-browser.desktop"

# Web apps to create launchers for, as name|url|icon-url. Only apps added by
# hand belong here -- Omarchy's own defaults (HEY, Basecamp, ...) come back on
# a fresh install by themselves.
#
# The icon URL is explicit because omarchy-webapp-install only auto-fetches
# icons in its interactive mode, and the conventional /apple-touch-icon.png
# does not work for every site (linear.app serves HTML there; the real icon is
# under /static/ with a cache-busting query string).
WEBAPPS=(
  "Linear|https://linear.app|https://linear.app/static/apple-touch-icon.png?v=2"
  "Tailscale|https://login.tailscale.com/admin/machines|https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/png/tailscale-light.png"
)

# Omarchy's own id for the first-party Tailscale bar widget. It ships disabled.
TAILSCALE_PLUGIN_ID="omarchy.tailscale"
TAILSCALE_RECEIVE_UNIT="omarchy-tailscale-receive.service"

# Middle-click primary-selection paste, turned off. The trackpad synthesises a
# middle click from a 3-finger press, which is easy to do mid-swipe, and the
# paste is what does the damage -- it dumps the selection into whatever has
# focus. The long rationale is in hypr/.config/hypr/bindings.lua; the short
# version is that Hyprland binds carry no device field, so swallowing the
# button at the compositor also killed middle-click-to-open-in-new-tab on the
# external mouse. Disabling the paste instead keeps the button working.
#
# Not stowed: dconf is a binary database, and the settings.ini files are also
# written by GTK tooling. Reapplied from here instead, same as BAR_SETTINGS.
#
# Primary paste is per-toolkit. This covers GTK and, in practice, Chromium.
# Terminals implement it themselves and are deliberately left alone -- a middle
# click in a terminal is a much less likely accident, and useful there.
PRIMARY_PASTE_SCHEMA="org.gnome.desktop.interface"
PRIMARY_PASTE_KEY="gtk-enable-primary-paste"
GTK_SETTINGS_FILES=(
  "$HOME/.config/gtk-3.0/settings.ini"
  "$HOME/.config/gtk-4.0/settings.ini"
)

# Bar widget properties. These live in ~/.config/omarchy/shell.json, which is
# deliberately NOT tracked -- Omarchy rewrites it on every `omarchy bar`
# command and from the settings UI -- so anything worth keeping is reapplied
# from here instead of stowed. Same gap `step_own_plugins` closes for whether a
# plugin is enabled.
#
# Format: <widget-id>|<key>|<json-value>. The value is JSON, and is passed with
# --json, so a string needs its quotes and can carry escapes: verticalFormat is
# four stacked lines and would be unwriteable as a bare shell word.
#
# The clock formats are Qt's (Qt.formatDateTime), not strftime: "h" is the
# 12-hour hour but ONLY when AP is present, and "HH" is always 24-hour. These
# two are Omarchy's own presets, the 12-hour twins of the stock defaults.
# The vertical one is unused while the bar is horizontal; it is set so that
# moving the bar to a side does not quietly restore a 24-hour clock.
# smart-splits.nvim bridges Neovim splits to both tmux panes and herdr panes
# with one set of C-h/j/k/l bindings. It replaced vim-tmux-navigator, which only
# spoke tmux.
#
# The tmux half needs NO plugin: smart-splits sets a pane-local @pane-is-vim
# variable from Neovim and the stowed tmux config just reads it. Only herdr
# needs wiring, because its integration is a herdr plugin shipped inside the
# Neovim plugin's own repo -- so it can only be linked after Neovim has cloned
# it (nvim_sync, or ./bootstrap.sh --nvim-sync, or opening nvim once).
# ble.sh -- fish-style autosuggestions, syntax highlighting and a better
# completion menu for bash. The stowed .bashrc sources it behind an existence
# guard, so a machine without it simply gets a plain bash line editor.
BLESH_REPO="${BLESH_REPO:-https://github.com/akinomyoga/ble.sh.git}"
BLESH_DIR="${BLESH_DIR:-$HOME/.local/share/blesh}"

SMART_SPLITS_DIR="${SMART_SPLITS_DIR:-$HOME/.local/share/nvim/lazy/smart-splits.nvim}"
HERDR_CONFIG="${HERDR_CONFIG:-$HOME/.config/herdr/config.toml}"

BAR_SETTINGS=(
  'omarchy.clock|format|"ddd d MMM h:mm AP"'
  'omarchy.clock|verticalFormat|"h\n—\nmm\nAP"'
)

# Idle timeouts, in seconds. SOC 2 endpoint policy requires the screen to lock
# after at most 15 minutes idle, and on Linux that cannot be shown by a
# compliance agent -- `compliance-check` is the evidence instead.
#
# Omarchy 4 runs idle and lock inside its shell, not hypridle, and reads them
# from the "idle" object in shell.json -- the same untracked file as the bar
# settings above, for the same reason. These are CEILINGS, not values: a
# shorter timeout set in OmaSettings is left alone, and only one above the
# ceiling is pulled down. The screensaver ceiling keeps it starting before the
# lock, as Omarchy's own defaults do.
IDLE_CEILINGS=(
  'screensaver|600'
  'lock|900'
)

# A system monitor for the bar: CPU, GPU, memory, disk, network, temperature,
# fan and battery with live graphs. Same author as the hyprmoncfg plugin.
OMASTATS_PLUGIN_URL="https://github.com/crmne/omastats.git"
OMASTATS_PLUGIN_ID="crmne.omastats"

# Claude Code plugins published from this repo. The repo root carries
# .claude-plugin/marketplace.json, so the repo is itself a marketplace. It is
# added as a FOLDER rather than by its GitHub URL on purpose: a folder
# marketplace whose entry is a relative path is read from the working tree, so
# an edit here reaches a running session through /reload-plugins with no
# reinstall and no version bump. A git source would install a copy instead.
CLAUDE_MARKETPLACE="davidkhanks"
CLAUDE_PLUGINS=(ship tickets prs)

OMASETTINGS_PLUGIN_URL="https://github.com/twiking/omasettings.git"
OMASETTINGS_PLUGIN_ID="io.github.twiking.omasettings"

HYPRMONCFG_PLUGIN_URL="https://github.com/crmne/omarchy-hyprmoncfg.git"
HYPRMONCFG_PLUGIN_ID="crmne.hyprmoncfg"
AUR_HYPRMONCFG=(hyprmoncfg)

# SSH over AWS Systems Manager needs the Session Manager plugin, which AWS
# ships only as a vendor package -- the AUR build is how it reaches Arch.
# Product name, not an employer name, so it belongs here rather than in the
# manifest.
AUR_WORK=(aws-session-manager-plugin)

# Keyboard backlight control from the bar. Bar-widget kind only -- no service,
# so its QML runs only when the widget is drawn.
KBDBRIGHTNESS_PLUGIN_URL="https://github.com/Anes-03/keyboard-brightness-plugin.git"
KBDBRIGHTNESS_PLUGIN_ID="io.github.anes-03.keyboard-brightness"

# Disk usage in the bar, with a panel listing the biggest directories. Declares
# a service kind, so it runs continuously inside the shell process.
STORAGE_PLUGIN_URL="https://github.com/zaki2993/zakarch.storage.git"
STORAGE_PLUGIN_ID="zakarch.storage"

# Keyboard-first todo.txt dashboard in the bar. Bar-widget kind only, so its
# QML runs only when the widget is drawn.
#
# Unusual among these plugins in needing an external binary: every add,
# complete, delete and edit shells out to the `tuxedo` CLI, which the plugin
# does NOT ship. Reading the file is pure Python, so without the AUR package
# the widget opens and lists tasks but cannot change one -- which is why the
# package and the plugin are the same module rather than two.
TUXEDO_PLUGIN_URL="https://github.com/lpanebr/omarchy-tuxedo-todo.git"
TUXEDO_PLUGIN_ID="omarchy-tuxedo"
# The AUR package, which cargo-builds from a sha256-pinned source tarball --
# NOT the prebuilt release binary the plugin's README points at.
AUR_TUXEDO=(tuxedo)
# Where the task list lives. The widget stores the real path in
# ~/.local/state/omarchy/omarchy-tuxedo/state.json, which is machine state
# this repo does not own; this is only the path to CREATE when the file is
# missing entirely, and it matches the widget's own default.
TUXEDO_TODO_FILE="$HOME/todo.txt"

# Claude Desktop -- the Chat / Cowork / Claude Code app. Omarchy ships it in
# its own pacman repo, so there it is a plain package; on CachyOS or stock Arch
# the AUR carries a build that repackages the same official .deb from
# downloads.claude.ai, and step_aur_packages falls back to that. Same shape as
# PKG_COOLERCONTROL above.
PKG_CLAUDE_DESKTOP=claude-desktop
AUR_CLAUDE_DESKTOP=(claude-desktop)

# Cowork runs its sandbox in a QEMU/KVM virtual machine on Linux, and NONE of
# that stack arrives on its own: Omarchy's package lists only qemu-system-x86,
# as an *optional* dependency, and does not mention the other two at all.
#
# Installing them is not optional in practice, because of how the app fails
# without them. It probes once at startup, finds no QEMU, and marks its
# VM-backed features "unsupported" in an internal feature blob -- no error, no
# notification, nothing in the UI. Everything else keeps working, so the app
# looks healthy while silently missing capabilities. That is why this is a
# package list rather than a note telling a future reader to install it if they
# want Cowork.
#   qemu-system-x86 -- the virtual machine itself
#   edk2-ovmf       -- UEFI firmware. The package ships
#                      /usr/share/edk2/OVMF_CODE_4M.fd (Debian's filename) as a
#                      symlink into this package's x64/ directory.
#   virtiofsd       -- host<->guest filesystem sharing, reached through
#                      /usr/libexec/virtiofsd, likewise a symlink.
# Both symlinks ship DANGLING until these are installed -- which is the quickest
# way to tell a half-finished install from a working one. step_claude_desktop
# below checks exactly that.
PACKAGES_CLAUDE_DESKTOP=(qemu-system-x86 edk2-ovmf virtiofsd)

AIRPODS_PLUGIN_URL="https://github.com/thisisgm/omarchy-pods"
AIRPODS_PLUGIN_ID="io.github.thisisgm.omapods"
PACKAGES_AIRPODS=(cmake ninja qt6-connectivity qt6-tools qt6-declarative pkgconf libpulse)

# AirDrop to and from iPhones. Two halves that must both be present:
#   omdrop-owl  -- the radio backend: AWDL (the Wi-Fi link AirDrop runs on) in
#                  software, through Owly's `owlyd`. Only for cards on Owly's
#                  supported list, which `owly doctor` checks; step_airdrop
#                  stops there when it does not say "ready". It conflicts with
#                  brcmfmac-awdl-dkms, the backend for Apple Silicon Macs.
#   omdrop      -- the bar plugin: panel, receiver service, `omdrop` command.
# On Intel cards Owly runs in EXCLUSIVE mode: Wi-Fi is down while omdrop is
# visible and comes back when it is turned off. Docked on ethernet that costs
# nothing; on Wi-Fi alone the machine is offline for the transfer.
AIRDROP_PLUGIN_URL="https://github.com/netmojo-systems/omdrop-plugin.git"
AIRDROP_PLUGIN_ID="netmojo.omdrop"
AUR_AIRDROP=(omdrop-owl)

# Kernel modules that must be present at every boot.
#   nct6775 -- Nuvoton NCT6791D Super I/O on this ASRock board. Without it
#              there are no fan/PWM hwmon entries at all and CoolerControl has
#              nothing to drive. A one-off `modprobe` does NOT survive reboot.
KERNEL_MODULES=(nct6775)

# System units to enable + start. Skipped silently when the unit is absent, so
# this stays safe before the AUR packages are installed.
#   pcscd.socket          -- PC/SC daemon; YubiKey PIV/CCID access needs it
#   coolercontrold.service -- CoolerControl daemon that owns the fan headers
SERVICES=(pcscd.socket coolercontrold.service)

# Machine-specific root-owned files, tracked under hosts/<hostname>/ because
# stow only targets $HOME. Paths are relative to /. These are NOT portable:
# CoolerControl's config embeds hardware-derived device UIDs and fan curves
# tuned to this box's specific fans, so another machine must never get them.
# Entries are <path-relative-to-/>|<module>. An empty module means always; a
# named one ties the file to that module, so turning the module off removes its
# host files from the run as well as its packages and services.
HOST_FILES=(
  "etc/coolercontrol/config.toml|coolercontrol"
  "etc/systemd/logind.conf.d/30-lid-external-power.conf|"
  "etc/systemd/logind.conf.d/40-lid-suspend-then-hibernate.conf|"
  "etc/systemd/sleep.conf.d/30-suspend-then-hibernate.conf|"
  "etc/systemd/system/mnt-spartacus-6TB_Storage.mount|smb_shares"
  "etc/systemd/system/mnt-spartacus-6TB_Storage.automount|smb_shares"
  "etc/systemd/system/mnt-spartacus-8TB_Storage.mount|smb_shares"
  "etc/systemd/system/mnt-spartacus-8TB_Storage.automount|smb_shares"
)

# Work repositories are described by a manifest kept OUTSIDE this repo, because
# this repo is public and internal project names are not for publishing. The
# mechanism lives here; the list does not. Absent manifest => step is skipped.
# Encrypted in the repo (age, YubiKey PIV + a backup recipient) so the list can
# live alongside everything else without publishing it. Decrypting needs the
# YubiKey and a touch. A plaintext file at WORK_REPOS_MANIFEST, if present,
# takes precedence -- handy for editing without a touch per run.
# Per-machine module selection. Git-ignored: this desktop and a laptop want
# different things (no fan control on a laptop, for instance), and neither
# should have to re-answer the prompts on every run.
BOOTSTRAP_CONF="${BOOTSTRAP_CONF:-$DOTFILES_DIR/bootstrap.conf}"
MODULE_KEYS=(yubikey coolercontrol slack brave webapps airpods airdrop hyprmoncfg omasettings omastats keyboard_brightness storage_analyzer tuxedo_todo claude_desktop claude_plugins blesh gaming tailscale smb_shares rdp ssh_server herdr_nav work_repos work_setup nvim_default nvim_sync antivirus)
declare -A MODULE_ENABLED=()

module_desc() {
  case "$1" in
    yubikey)       echo "YubiKey PIV SSH (libfido2, pcscd, ssh config, key export)" ;;
    coolercontrol) echo "CoolerControl fan curves (nct6775 module, daemon, host config)" ;;
    slack)         echo "Slack desktop app with Wayland flags" ;;
    brave)         echo "Brave browser, set as the default" ;;
    webapps)       echo "Web app launchers for sites with no Linux desktop app" ;;
    airpods)       echo "AirPods bar widget (third-party shell plugin + compiled daemon)" ;;
    airdrop)       echo "AirDrop with iPhones: omdrop plugin + Owly Wi-Fi backend (supported cards only)" ;;
    hyprmoncfg)    echo "Monitor profiles that auto-switch on hotplug (third-party plugin)" ;;
    omasettings)   echo "GUI settings window for Omarchy config (third-party plugin)" ;;
    omastats)      echo "System monitor bar widget (third-party plugin)" ;;
    keyboard_brightness) echo "Keyboard backlight control in the bar (third-party plugin)" ;;
    storage_analyzer)    echo "Disk usage bar widget with a Space Hogs panel (third-party plugin)" ;;
    tuxedo_todo)         echo "todo.txt dashboard in the bar (third-party plugin + tuxedo CLI from the AUR)" ;;
    claude_desktop) echo "Claude Desktop app (Chat, Cowork, Claude Code) and Cowork's QEMU/KVM stack" ;;
    claude_plugins) echo "Claude Code plugins from this repo (/ship and its bar button, /tickets, /prs)" ;;
    blesh)         echo "ble.sh: fish-style autosuggestions for bash" ;;
    gaming)        echo "Steam, gamescope and the MangoHud overlay" ;;
    tailscale)     echo "Tailscale mesh VPN (daemon, Taildrop, bar widget, admin web app)" ;;
    smb_shares)    echo "Automount SMB shares from other tailnet machines (needs a credentials file)" ;;
    rdp)           echo "Remmina remote desktop client, with the RDP and keyring plugins" ;;
    ssh_server)    echo "Accept SSH in over the tailnet only, YubiKey key auth (opens no port to the LAN)" ;;
    herdr_nav)     echo "C-h/j/k/l navigation between herdr panes and Neovim" ;;
    work_repos)    echo "Clone work repositories (age-encrypted manifest)" ;;
    work_setup)    echo "Prepare the work dev environment (tools, worktrees, containers)" ;;
    nvim_default)  echo "Make this Neovim config the default (~/.config/nvim)" ;;
    nvim_sync)     echo "Restore Neovim plugins from lazy-lock.json (slow)" ;;
    antivirus)     echo "ClamAV: daily signature updates, weekly ~/Downloads scan on AC power" ;;
    *)             echo "$1" ;;
  esac
}
# Anything hardware- or host-specific defaults to asking; nvim_sync is slow so
# it defaults off.
# smb_shares defaults off: it is useless without a machine-local credentials
# file that this repo deliberately does not carry.
# antivirus defaults off: it exists for a compliance requirement, not because
# signature AV protects a Linux desktop much, so a machine opts in.
# airdrop defaults off: it only works on Wi-Fi cards Owly supports, and the
# backend package conflicts with the one an Apple Silicon Mac would need.
module_default() { case "$1" in nvim_sync|gaming|smb_shares|ssh_server|antivirus|airdrop) echo no ;; *) echo yes ;; esac; }

enabled() { [[ "${MODULE_ENABLED[$1]:-no}" == yes ]]; }

load_modules() {
  local line k v
  [[ -r "$BOOTSTRAP_CONF" ]] || return 0
  while IFS= read -r line; do
    line="${line%%#*}"
    [[ $line == *=* ]] || continue
    k="${line%%=*}"; v="${line#*=}"
    k="${k//[[:space:]]/}"; v="${v//[[:space:]]/}"
    [[ -n $k ]] && MODULE_ENABLED[$k]="$v"
  done < "$BOOTSTRAP_CONF"
}

save_modules() {
  { printf '# Per-machine module selection for bootstrap.sh -- git-ignored.\n'
    printf '# Regenerate the prompts with: ./bootstrap.sh --reconfigure\n'
    printf '# Host: %s   Written: %s\n\n' "$HOSTNAME_SHORT" "$(date -Is)"
    for k in "${MODULE_KEYS[@]}"; do
      printf '# %s\n%s=%s\n\n' "$(module_desc "$k")" "$k" "${MODULE_ENABLED[$k]}"
    done
  } > "$BOOTSTRAP_CONF"
  chmod 600 "$BOOTSTRAP_CONF"
}

# Ask about any module not already answered. Only prompts on a real terminal;
# non-interactive runs fall back to defaults rather than hanging.
configure_modules() {
  local k ans missing=() default
  (( RECONFIGURE )) && MODULE_ENABLED=()
  for k in "${MODULE_KEYS[@]}"; do
    [[ -n "${MODULE_ENABLED[$k]:-}" ]] || missing+=("$k")
  done
  (( ${#missing[@]} )) || return 0

  if [[ ! -t 0 ]]; then
    for k in "${missing[@]}"; do MODULE_ENABLED[$k]="$(module_default "$k")"; done
    note "not a terminal, so module prompts were skipped; used defaults. Run ./bootstrap.sh --reconfigure from a terminal to choose."
    return 0
  fi

  printf '\n%sWhich modules should run on this machine (%s)?%s\n' "$C_BOLD" "$HOSTNAME_SHORT" "$C_OFF"
  printf '%sSaved to %s -- you will not be asked again.%s\n\n' \
    "$C_DIM" "${BOOTSTRAP_CONF/#$HOME/~}" "$C_OFF"
  for k in "${missing[@]}"; do
    default="$(module_default "$k")"
    while true; do
      printf '  %-14s %s\n' "$k" "$(module_desc "$k")"
      read -r -p "    enable? [$( [[ $default == yes ]] && echo 'Y/n' || echo 'y/N' )] " ans || ans=""
      ans="${ans,,}"
      case "${ans:-$default}" in
        y|yes) MODULE_ENABLED[$k]=yes; break ;;
        n|no)  MODULE_ENABLED[$k]=no;  break ;;
        *)     printf '    please answer y or n\n' ;;
      esac
    done
  done
  printf '\n'
  (( DRY_RUN )) || save_modules
}

WORK_REPOS_AGE="${WORK_REPOS_AGE:-$DOTFILES_DIR/secrets/work-repos.age}"
# age-plugin-yubikey cannot discover the token on its own; it needs an identity
# file. This one is a hardware stub (serial + slot, no key material), so it is
# safe to commit. Override to decrypt with a backup key instead.
# Where the work repos live and which projects need a dev environment. Read
# from the manifest's "root" line at runtime; this is only the fallback.
# Clone root comes from the manifest; no default is hardcoded here.
WORK_REPOS_AGE_IDENTITY="${WORK_REPOS_AGE_IDENTITY:-$DOTFILES_DIR/secrets/yubikey-identity.txt}"
WORK_REPOS_MANIFEST="${WORK_REPOS_MANIFEST:-$HOME/.config/dotfiles/work-repos}"

# Neovim: the repo ships the config as `davidkhanks-nvim` so it can live
# alongside another config; this symlink makes it the default for plain `nvim`.
NVIM_APPDIR="davidkhanks-nvim"

# YubiKey PIV SSH
PIV_SLOT="9a"
PKCS11_MODULE="/usr/lib/libykcs11.so"
SSH_DIR="$HOME/.ssh"
SSH_PUBKEY="$SSH_DIR/id_yubikey_piv.pub"
SSH_CONFIG="$SSH_DIR/config"

# ── Output helpers ──────────────────────────────────────────────────────────
if [[ -t 1 ]]; then
  C_OK=$'\033[32m'; C_CHANGE=$'\033[33m'; C_ERR=$'\033[31m'
  C_DIM=$'\033[90m'; C_BOLD=$'\033[1m'; C_OFF=$'\033[0m'
else
  C_OK=""; C_CHANGE=""; C_ERR=""; C_DIM=""; C_BOLD=""; C_OFF=""
fi

DRY_RUN=0
NVIM_SYNC=0
RESTORE_HOST=0
RECONFIGURE=0
HOSTNAME_SHORT="$(hostnamectl hostname 2>/dev/null || hostname)"
CHANGES=0
declare -a NOTES=()

section() { printf '\n%s== %s ==%s\n' "$C_BOLD" "$1" "$C_OFF"; }
ok()      { printf '  %s✓%s %s\n' "$C_OK" "$C_OFF" "$1"; }
changed() { printf '  %s→%s %s\n' "$C_CHANGE" "$C_OFF" "$1"; CHANGES=$((CHANGES + 1)); }
skip()    { printf '  %s·%s %s\n' "$C_DIM" "$C_OFF" "$1"; }
fail()    { printf '  %s✗%s %s\n' "$C_ERR" "$C_OFF" "$1" >&2; }
note()    { NOTES+=("$1"); }
die()     { fail "$1"; exit 1; }

# Would-change guard. Returns 0 when the caller should actually act.
acting() {
  if (( DRY_RUN )); then
    printf '  %s→%s [dry-run] %s\n' "$C_CHANGE" "$C_OFF" "$1"
    CHANGES=$((CHANGES + 1))
    return 1
  fi
  return 0
}

have() { command -v "$1" >/dev/null 2>&1; }

# Is this package available from a configured pacman repository? Used to pick
# between a repo package and its AUR equivalent per distro. Output is discarded
# rather than piped, so there is no `grep -q` SIGPIPE race under pipefail.
repo_has() { pacman -Si "$1" >/dev/null 2>&1; }

# Back up a path that exists and is not already the symlink we want.
backup_path() {
  local path="$1" stamp
  stamp="$(date +%s)"
  mv "$path" "$path.bak.$stamp"
  printf '%s' "$path.bak.$stamp"
}

# Idempotent symlink: ensure $link points at $target.
ensure_link() {
  local target="$1" link="$2" label="${3:-$2}" resolved
  # A relative target is relative to the link's own directory, not $PWD.
  if [[ "$target" == /* ]]; then
    resolved="$target"
  else
    resolved="$(dirname "$link")/$target"
  fi
  if [[ -L "$link" ]]; then
    if [[ "$(readlink -f "$link")" == "$(readlink -f "$resolved")" ]]; then
      ok "$label already linked"
      return 0
    fi
    acting "relink $label" || return 0
    ln -sfn "$target" "$link"
    changed "$label relinked -> $target"
    return 0
  fi
  if [[ -e "$link" ]]; then
    acting "back up existing $label and link it" || return 0
    local backup; backup="$(backup_path "$link")"
    ln -sfn "$target" "$link"
    changed "$label linked (previous saved to ${backup##*/})"
    return 0
  fi
  acting "link $label" || return 0
  mkdir -p "$(dirname "$link")"
  ln -sfn "$target" "$link"
  changed "$label linked -> $target"
}

# ── Steps ───────────────────────────────────────────────────────────────────

step_preflight() {
  section "Preflight"
  # Arch derivatives do not all ship /etc/arch-release, so fall back to
  # os-release. CachyOS is the case this exists for; ID_LIKE carries "arch".
  local os_id="" os_like="" pretty="Arch"
  if [[ -r /etc/os-release ]]; then
    os_id="$(. /etc/os-release && printf '%s' "${ID-}")"
    os_like="$(. /etc/os-release && printf '%s' "${ID_LIKE-}")"
    pretty="$(. /etc/os-release && printf '%s' "${PRETTY_NAME-${NAME-Arch}}")"
  fi
  if [[ ! -f /etc/arch-release && $os_id != arch && $os_like != *arch* ]]; then
    die "This script targets Arch and its derivatives (Omarchy, CachyOS)."
  fi
  (( EUID != 0 )) || die "Run as your normal user, not root (it calls sudo where needed)."
  have sudo || die "sudo not found."
  ok "$pretty, running as $USER"
}

step_packages() {
  section "Packages"
  local -a want=("${PACKAGES_CORE[@]}")
  enabled yubikey    && want+=("${PACKAGES_YUBIKEY[@]}")
  enabled airpods    && want+=("${PACKAGES_AIRPODS[@]}")
  enabled work_repos && want+=("${PACKAGES_AGE[@]}")
  enabled gaming     && want+=("${PACKAGES_GAMING[@]}")
  enabled tailscale  && want+=("${PACKAGES_TAILSCALE[@]}")
  enabled smb_shares && want+=("${PACKAGES_SMB[@]}")
  if enabled smb_shares && have folio; then
    want+=("${PACKAGES_FILE_MANAGER_BACKUP[@]}")
  fi
  enabled antivirus  && want+=("${PACKAGES_ANTIVIRUS[@]}")
  enabled rdp        && want+=("${PACKAGES_RDP[@]}")
  enabled work_setup && want+=("${PACKAGES_WORK[@]}")
  enabled claude_desktop && want+=("${PACKAGES_CLAUDE_DESKTOP[@]}")
  # Prefer the repo package where the distro has one (CachyOS); otherwise this
  # stays empty and step_aur_packages picks it up instead. Spelled as an `if`
  # rather than extending the `&&` column above only because it is two
  # conditions, matching the `if acting ...; then` convention used elsewhere.
  if enabled coolercontrol && repo_has "$PKG_COOLERCONTROL"; then
    want+=("$PKG_COOLERCONTROL")
  fi
  if enabled claude_desktop && repo_has "$PKG_CLAUDE_DESKTOP"; then
    want+=("$PKG_CLAUDE_DESKTOP")
  fi
  local missing=()
  for p in "${want[@]}"; do
    pacman -Qq "$p" >/dev/null 2>&1 || missing+=("$p")
  done

  if (( ${#missing[@]} == 0 )); then
    ok "all ${#want[@]} packages present"
    return 0
  fi

  acting "install: ${missing[*]}" || return 0
  # Sync databases first: a fresh Omarchy install ships only an offline repo,
  # so `pacman -S` fails with "target not found" until the real dbs exist.
  if [[ ! -f /var/lib/pacman/sync/core.db ]]; then
    note "pacman databases were missing; ran a full sync. Consider 'omarchy update'."
    sudo pacman -Syu --noconfirm
  fi
  # Prefer Omarchy's wrapper: same --needed semantics, but it re-checks with
  # `pacman -Q` afterwards and fails loudly if a package silently did not land.
  # Fall back to pacman so this still works on a plain Arch box.
  if have omarchy-pkg-add; then
    omarchy-pkg-add "${missing[@]}"
  else
    sudo pacman -S --needed --noconfirm "${missing[@]}"
  fi
  changed "installed: ${missing[*]}"
}

step_aur_packages() {
  section "AUR packages"
  local -a want=()
  enabled slack         && want+=("${AUR_SLACK[@]}")
  enabled hyprmoncfg    && want+=("${AUR_HYPRMONCFG[@]}")
  enabled airdrop       && want+=("${AUR_AIRDROP[@]}")
  enabled tuxedo_todo   && want+=("${AUR_TUXEDO[@]}")
  enabled work_setup    && want+=("${AUR_WORK[@]}")
  # Only when the distro has no repo package -- step_packages already took it
  # from `cachyos` otherwise, and asking the AUR for a second copy would drag
  # in a helper this machine may not have.
  if enabled coolercontrol && ! repo_has "$PKG_COOLERCONTROL"; then
    want+=("${AUR_COOLERCONTROL[@]}")
  fi
  if enabled claude_desktop && ! repo_has "$PKG_CLAUDE_DESKTOP"; then
    want+=("${AUR_CLAUDE_DESKTOP[@]}")
  fi
  if (( ${#want[@]} == 0 )); then
    skip "no AUR packages selected"
    return 0
  fi
  # Omarchy ships yay, CachyOS ships paru. The flags below are common to both.
  # Choosing what we want BEFORE probing for a helper is deliberate: it lets
  # the skip message name the packages that were actually missed. (It used to
  # print ${AUR_PACKAGES[*]}, an array that has never existed, so the message
  # listed nothing at all.)
  local helper=""
  if have yay; then
    helper=yay
  elif have paru; then
    helper=paru
  fi
  if [[ -z $helper ]]; then
    note "no AUR helper (yay/paru) found; skipped AUR packages: ${want[*]}"
    skip "no AUR helper installed"
    return 0
  fi
  local missing=()
  for p in "${want[@]}"; do
    pacman -Qq "$p" >/dev/null 2>&1 || missing+=("$p")
  done
  if (( ${#missing[@]} == 0 )); then
    ok "all ${#want[@]} AUR packages present"
    return 0
  fi
  acting "install from AUR: ${missing[*]}" || return 0
  # Omarchy's wrapper adds a post-install `pacman -Q` verification pass, which
  # catches the case where yay exits 0 but the package is not actually there.
  # Note it hardcodes --noconfirm, so PKGBUILDs are NOT shown. To review one
  # first, run `yay -S <pkg>` (or `paru -S <pkg>`) by hand before running this
  # script; the step then sees it as present and skips it.
  if have omarchy-pkg-aur-add; then
    omarchy-pkg-aur-add "${missing[@]}"
  else
    "$helper" -S --needed --noconfirm "${missing[@]}"
  fi
  changed "installed from AUR: ${missing[*]}"
}

step_dotfiles() {
  section "Dotfiles repo"
  if [[ -d "$DOTFILES_DIR/.git" ]]; then
    ok "repo present at $DOTFILES_DIR"
    # Deliberately not pulling: a surprise fast-forward mid-bootstrap can
    # change what gets stowed underneath you. Update it yourself.
    return 0
  fi
  if [[ -e "$DOTFILES_DIR" ]]; then
    die "$DOTFILES_DIR exists but is not a git repo; move it aside first."
  fi
  acting "clone $DOTFILES_REPO -> $DOTFILES_DIR" || return 0
  git clone "$DOTFILES_REPO" "$DOTFILES_DIR"
  changed "cloned $DOTFILES_DIR"
}

step_ssh_dir() {
  section "SSH directory"
  # Must run before stow: if ~/.ssh does not exist, stow creates it with the
  # umask default (typically 755) and ssh refuses a loose ~/.ssh.
  if [[ -d "$SSH_DIR" ]]; then
    ok "~/.ssh exists"
  elif acting "create ~/.ssh (700)"; then
    mkdir -p "$SSH_DIR"
    changed "created ~/.ssh"
  fi
  if [[ -d "$SSH_DIR" && "$(stat -Lc '%a' "$SSH_DIR")" != "700" ]]; then
    if acting "chmod 700 ~/.ssh"; then
      chmod 700 "$SSH_DIR"
      changed "tightened ~/.ssh to 700"
    fi
  fi
}

step_stow() {
  section "Stow packages"
  have stow || { skip "stow not installed yet (dry-run?)"; return 0; }
  [[ -d "$DOTFILES_DIR" ]] || { skip "no dotfiles dir yet (dry-run?)"; return 0; }

  for pkg in "${STOW_PACKAGES[@]}"; do
    # A couple of packages only make sense when their module is enabled.
    case "$pkg" in
      slack) enabled slack || { skip "$pkg (module off)"; continue; } ;;
      clamav) enabled antivirus || { skip "$pkg (module off)"; continue; } ;;
      tuxedo) enabled tuxedo_todo || { skip "$pkg (module off)"; continue; } ;;
      claude-desktop) enabled claude_desktop || { skip "$pkg (module off)"; continue; } ;;
      # Hyprland config and Omarchy branding/hooks have nothing to attach to on
      # a non-Omarchy box that shares this repo (the CachyOS gaming machine).
      # Auto-detected rather than made a module so existing bootstrap.conf
      # answers stay valid -- same test step_bar_settings and step_own_plugins
      # already use.
      hypr|omarchy) have omarchy || { skip "$pkg (not an Omarchy system)"; continue; } ;;
      # Only useful where fish is actually installed -- it is the login shell
      # on the CachyOS desktop and absent on Omarchy. Auto-detected rather
      # than made a module, same as hypr/omarchy above, so existing
      # bootstrap.conf answers stay valid.
      fish) have fish || { skip "$pkg (fish not installed)"; continue; } ;;
      # Omarchy's default terminal, so present on every Omarchy box, but the
      # CachyOS drive runs KDE and may not have it.
      foot) have foot || { skip "$pkg (foot not installed)"; continue; } ;;
      # Relabels Nautilus as "Nautilus" so it is not a second "Files" row
      # beside Folio. Only meaningful where both are installed, which is where
      # step_packages adds Nautilus as a backup.
      nautilus) have nautilus && have folio || { skip "$pkg (Nautilus or Folio not installed)"; continue; } ;;
    esac
    if [[ ! -d "$DOTFILES_DIR/$pkg" ]]; then
      fail "package '$pkg' missing from repo"
      continue
    fi

    # --no-folding keeps stow from replacing a whole directory with one link.
    # That matters under ~/.config/omarchy and ~/.config/hypr, which also hold
    # Omarchy-managed files we must not swallow.
    local sim
    if ! sim="$(cd "$DOTFILES_DIR" && stow --no-folding --target="$HOME" --simulate --verbose "$pkg" 2>&1)"; then
      fail "$pkg: stow conflict"
      printf '%s\n' "$sim" | sed 's/^/      /'
      continue
    fi

    if ! grep -q '^LINK:' <<<"$sim"; then
      ok "$pkg already stowed"
      continue
    fi

    acting "stow $pkg" || continue
    (cd "$DOTFILES_DIR" && stow --no-folding --restow --target="$HOME" "$pkg")
    changed "stowed $pkg"
  done
}

step_desktop_db() {
  enabled slack || return 0
  section "Desktop entries"
  local dir="$HOME/.local/share/applications"
  # The stowed slack.desktop registers the x-scheme-handler/slack MIME type;
  # that only takes effect once the cache is rebuilt.
  if [[ ! -e "$dir/slack.desktop" ]]; then
    skip "no slack.desktop (stow the slack package first)"
    return 0
  fi
  if grep -q 'slack.desktop' "$dir/mimeinfo.cache" 2>/dev/null; then
    ok "desktop database up to date"
    return 0
  fi
  acting "update desktop database" || return 0
  update-desktop-database "$dir" 2>/dev/null || true
  changed "rebuilt desktop database"
}

step_nvim_default() {
  enabled nvim_default || return 0
  section "Neovim as default config"
  local target="$HOME/.config/$NVIM_APPDIR"
  if [[ ! -e "$target" ]]; then
    skip "$NVIM_APPDIR not present yet (stow the nvim package first)"
    return 0
  fi
  # Relative link: ~/.config/nvim -> davidkhanks-nvim, which stow owns.
  ensure_link "$NVIM_APPDIR" "$HOME/.config/nvim" "~/.config/nvim"
}

step_kernel_modules() {
  # nct6775 exists only for CoolerControl here.
  enabled coolercontrol || return 0
  section "Kernel modules"
  for m in "${KERNEL_MODULES[@]}"; do
    local conf="/etc/modules-load.d/$m.conf"
    if [[ -f "$conf" ]]; then
      ok "$m persisted ($conf)"
    else
      if acting "persist $m via $conf"; then
        printf '%s\n' "$m" | sudo tee "$conf" >/dev/null
        changed "$m will now load at boot"
      fi
    fi
    # `lsmod | grep -q` is unreliable under `set -o pipefail`: grep -q exits
    # early, lsmod takes SIGPIPE, and the pipeline reports failure.
    if [[ -d "/sys/module/$m" ]]; then
      ok "$m loaded"
    else
      if acting "modprobe $m"; then
        sudo modprobe "$m"
        changed "$m loaded"
      fi
    fi
  done
}

step_host_files() {
  section "Host-specific files ($HOSTNAME_SHORT)"
  local root="$DOTFILES_DIR/hosts/$HOSTNAME_SHORT"
  if [[ ! -d "$root" ]]; then
    skip "no hosts/$HOSTNAME_SHORT in the repo"
    return 0
  fi
  local spec mod
  for spec in "${HOST_FILES[@]}"; do
    f="${spec%%|*}"; mod="${spec##*|}"
    if [[ -n $mod ]] && ! enabled "$mod"; then
      skip "$f ($mod module off)"
      continue
    fi
    if [[ ! -e "$root/$f" ]]; then
      skip "$f not captured for this host"
      continue
    fi
    if [[ ! -e "/$f" ]]; then
      if acting "install /$f from repo"; then
        sudo install -D -m 644 -o root -g root "$root/$f" "/$f"
        # logind reads its config only at start or reload; reload keeps the session.
        [[ $f == etc/systemd/logind.conf.d/* ]] && sudo systemctl reload systemd-logind.service || true
        changed "installed /$f"
      fi
      continue
    fi
    if cmp -s "$root/$f" "/$f"; then
      ok "$f matches repo"
    elif (( RESTORE_HOST )); then
      if acting "restore /$f from repo (overwrites live)"; then
        # CoolerControl rewrites its config while running.
        [[ $f == etc/coolercontrol/* ]] && sudo systemctl stop coolercontrold.service || true
        sudo install -m 644 -o root -g root "$root/$f" "/$f"
        [[ $f == etc/coolercontrol/* ]] && sudo systemctl start coolercontrold.service || true
        [[ $f == etc/systemd/logind.conf.d/* ]] && sudo systemctl reload systemd-logind.service || true
        changed "restored /$f"
      fi
    else
      # Deliberately NOT overwriting: the live file may hold tuning done in a
      # GUI since the last capture. `host-config capture` pulls it into the
      # repo; `--restore-host` pushes the repo copy out.
      note "/$f differs from the repo copy. Run 'host-config diff' to see it, then either 'host-config capture' (keep the live version) or bootstrap --restore-host (keep the repo version)."
      skip "$f drifted -- left untouched"
    fi
  done
}

step_services() {
  section "Services"
  local -a units=()
  enabled yubikey       && units+=(pcscd.socket)
  enabled coolercontrol && units+=(coolercontrold.service)
  enabled tailscale     && units+=(tailscaled.service)
  enabled ssh_server    && units+=(sshd.service)
  # Arch's daily one-shot updater, not the always-running freshclam daemon.
  enabled antivirus     && units+=(clamav-freshclam-once.timer)
  if (( ${#units[@]} == 0 )); then
    skip "no services selected"
    return 0
  fi
  for unit in "${units[@]}"; do
    # `systemctl cat` fails cleanly for a unit that does not exist.
    if ! systemctl cat "$unit" >/dev/null 2>&1; then
      skip "$unit not installed"
      continue
    fi
    # enabled and active are separate questions: a unit can be running now and
    # still be absent at the next boot. pcscd was exactly that.
    if [[ "$(systemctl is-enabled "$unit" 2>/dev/null)" == "enabled" ]]; then
      ok "$unit enabled"
    else
      if acting "enable $unit"; then
        sudo systemctl enable "$unit"
        changed "$unit enabled at boot"
      fi
    fi
    if [[ "$(systemctl is-active "$unit" 2>/dev/null)" == "active" ]]; then
      ok "$unit active"
    else
      if acting "start $unit"; then
        sudo systemctl start "$unit"
        changed "$unit started"
      fi
    fi
  done
}

# SMB shares automounted from other machines on the tailnet. The units are
# root-owned so they live in hosts/<hostname>/ and are installed by
# step_host_files; this step creates the mount points and enables the
# .automount units.
#
# The credentials file is deliberately NOT in this repo. It holds a plaintext
# Windows password (mount.cifs requires plaintext at mount time, so encrypting
# it would only move the problem), and this repo is public. It is machine-local
# at SMB_CREDENTIALS, root-owned, mode 600. This step reports when it is
# missing rather than inventing one -- same shape as the YubiKey steps.
SMB_CREDENTIALS="/etc/samba/credentials/spartacus"
# <automount unit>|<mount point>
SMB_AUTOMOUNTS=(
  "mnt-spartacus-6TB_Storage.automount|/mnt/spartacus/6TB_Storage"
  "mnt-spartacus-8TB_Storage.automount|/mnt/spartacus/8TB_Storage"
)

# File manager sidebar entries for the mounts above. A kernel CIFS mount under
# /mnt is not a "device", so neither file manager discovers it on its own -- a
# bookmark is what puts it in the sidebar. Two files, one list:
#   gtk-3.0/bookmarks   Nautilus (and GTK file dialogs). Lines of "<uri> <label>".
#   folio/bookmarks.json  Folio, Omarchy's file manager since 4.6. A JSON array
#                       of {label, uri}. Written only where Folio is installed.
# Both are owned and rewritten by their app whenever pins are dragged around,
# so neither is stowed; entries are appended from here instead, never
# reordered. Same gap step_bar_settings closes for shell.json.
#
# Format: <uri> <label>. The label may contain spaces; the URI may not.
NAUTILUS_BOOKMARKS_FILE="$HOME/.config/gtk-3.0/bookmarks"
FOLIO_BOOKMARKS_FILE="$HOME/.config/folio/bookmarks.json"
NAUTILUS_BOOKMARKS=(
  "file:///mnt/spartacus/6TB_Storage Spartacus 6TB"
  "file:///mnt/spartacus/6TB_Storage/Data Spartacus Data"
  "file:///mnt/spartacus/8TB_Storage Spartacus 8TB"
)

# Gated on the module rather than on the paths existing: these live under an
# autofs mount point, so a `[[ -d ]]` test would TRIGGER the automount and stall
# for the mount timeout whenever the server is unreachable.
# Remmina keeps connection profiles as plain .remmina files here. They are NOT
# stowed: the useful ones carry a server and a username, and this repo is
# public. Passwords go to the keyring via the Secret plugin, not into the file.
REMMINA_PROFILE_DIR="$HOME/.local/share/remmina"
# Profiles are carried between machines as an age-encrypted tar, using the same
# YubiKey identity as the work manifest. What is inside is a server, a username
# and display settings -- NOT a password: remmina's Secret plugin keeps that in
# the local keyring and writes only the placeholder `password=.` to the file.
# So a rolled-out profile is complete except for the password, which is entered
# once per machine. That is the right split; see docs/remote-desktop.md.
REMMINA_PROFILES_AGE="${REMMINA_PROFILES_AGE:-$DOTFILES_DIR/secrets/remmina-profiles.age}"

step_ssh_server() {
  enabled ssh_server || return 0
  section "SSH server"
  have sshd || { skip "openssh not installed"; return 0; }

  # 1. authorize the key. Appended rather than stowed: authorized_keys is a
  #    file other tools legitimately add to, and sshd's StrictModes is fussy
  #    about what it will read, so an additive plain file avoids both problems.
  local ak="$SSH_DIR/authorized_keys" key present
  for key in "${SSH_AUTHORIZED_KEYS[@]}"; do
    present=""
    [[ -f $ak ]] && present="$(grep -Fxc "$key" "$ak" 2>/dev/null || true)"
    if [[ ${present:-0} != 0 ]]; then
      ok "key authorized (${key##* })"
    elif acting "authorize key ${key##* }"; then
      mkdir -p "$SSH_DIR"; chmod 700 "$SSH_DIR"
      printf '%s\n' "$key" >> "$ak"
      chmod 600 "$ak"
      changed "authorized ${key##* }"
    fi
  done

  # 2. keys only. No passwords, no root, no keyboard-interactive.
  local want="# Managed by bootstrap.sh -- see step_ssh_server.
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
PubkeyAuthentication yes"
  # Plain cat, not sudo cat: the file is mode 644, and a sudo read here would
  # make the idempotency check fail wherever sudo needs a TTY.
  if [[ -r $SSHD_DROPIN ]] && [[ "$(cat "$SSHD_DROPIN" 2>/dev/null)" == "$want" ]]; then
    ok "sshd hardening in place"
  elif acting "write $SSHD_DROPIN"; then
    printf '%s\n' "$want" | sudo tee "$SSHD_DROPIN" >/dev/null
    sudo chmod 644 "$SSHD_DROPIN"
    changed "wrote $SSHD_DROPIN"
  fi

  # 3. reachable over the tailnet ONLY. ufw defaults to deny-incoming here, so
  #    without this rule sshd listens but nothing can reach it; with it, the
  #    port is open on tailscale0 and on no other interface. An interface rule
  #    rather than an address rule keeps tailnet IPs out of this public repo.
  local rules
  rules="$(sudo -n ufw status 2>/dev/null || true)"
  if [[ $rules == *"22/tcp on tailscale0"* || $rules == *"22 on tailscale0"* ]]; then
    ok "ufw allows ssh on tailscale0"
  elif [[ -z $rules ]] && have ufw; then
    # Reading ufw state needs root. Rather than propose a rule that may already
    # exist, say so -- a real run has a TTY for sudo and resolves this properly.
    skip "cannot read ufw state without sudo"
  elif ! have ufw; then
    note "ufw not installed; sshd is reachable on every interface. Restrict it."
  elif acting "ufw allow ssh on tailscale0 only"; then
    sudo ufw allow in on tailscale0 to any port 22 proto tcp >/dev/null \
      && changed "ufw: ssh allowed on tailscale0" || fail "ufw rule failed"
  fi
}

step_rdp() {
  enabled rdp || return 0
  section "Remote desktop"
  have remmina || { skip "remmina not installed"; return 0; }

  # The plugin is the thing worth checking. remmina installs and launches
  # perfectly well without it and simply offers no RDP protocol option.
  if [[ -e /usr/lib/remmina/plugins/remmina-plugin-rdp.so ]]; then
    ok "RDP plugin present"
  else
    fail "remmina has no RDP plugin -- install freerdp"
  fi
  if [[ -e /usr/lib/remmina/plugins/remmina-plugin-secret.so ]]; then
    ok "keyring plugin present"
  else
    note "remmina has no Secret plugin (install libsecret); connection passwords
     would be stored obfuscated in ~/.local/share/remmina/*.remmina rather
     than in the keyring."
  fi

  local n=0
  [[ -d $REMMINA_PROFILE_DIR ]] && n=$(find "$REMMINA_PROFILE_DIR" -maxdepth 1 -name '*.remmina' 2>/dev/null | wc -l)
  if (( n > 0 )); then
    ok "$n connection profile(s) present"
    return 0
  fi

  # Only restore when there are none. Decrypting on every run would demand a
  # YubiKey touch every time, and would also clobber profiles edited in the GUI
  # since the payload was last refreshed. To pull down updated profiles, remove
  # the local ones first, or decrypt by hand (see docs/remote-desktop.md).
  if [[ ! -r $REMMINA_PROFILES_AGE ]]; then
    skip "no profiles, and no ${REMMINA_PROFILES_AGE##*/} to restore from"
    return 0
  fi
  have age || { skip "age not installed; cannot restore profiles"; return 0; }
  if [[ ! -r $WORK_REPOS_AGE_IDENTITY ]]; then
    skip "no age identity at ${WORK_REPOS_AGE_IDENTITY##*/}"
    return 0
  fi
  acting "restore Remmina profiles from ${REMMINA_PROFILES_AGE##*/}" || return 0

  printf '  %s·%s decrypting %s -- TOUCH YOUR YUBIKEY\n' "$C_DIM" "$C_OFF" "${REMMINA_PROFILES_AGE##*/}"
  local tmp
  tmp="$(mktemp)"; chmod 600 "$tmp"
  if age -d -i "$WORK_REPOS_AGE_IDENTITY" -o "$tmp" "$REMMINA_PROFILES_AGE"; then
    mkdir -p "$REMMINA_PROFILE_DIR"
    if tar -C "$REMMINA_PROFILE_DIR" -xf "$tmp"; then
      changed "restored $(find "$REMMINA_PROFILE_DIR" -maxdepth 1 -name '*.remmina' | wc -l) profile(s)"
      note "Remmina profiles carry no password -- the Secret plugin keeps those in
     each machine's own keyring. Enter it once on first connect."
    else
      fail "could not unpack ${REMMINA_PROFILES_AGE##*/}"
    fi
  else
    fail "could not decrypt ${REMMINA_PROFILES_AGE##*/} (YubiKey plugged in? touched in time?)"
  fi
  rm -f "$tmp"
}

step_nautilus_bookmarks() {
  enabled smb_shares || return 0
  section "File manager bookmarks"
  [[ -d "${NAUTILUS_BOOKMARKS_FILE%/*}" ]] || { skip "no GTK config dir"; return 0; }

  local entry added=0
  for entry in "${NAUTILUS_BOOKMARKS[@]}"; do
    if [[ -f $NAUTILUS_BOOKMARKS_FILE ]] && grep -qxF "$entry" "$NAUTILUS_BOOKMARKS_FILE"; then
      ok "${entry#* } bookmarked"
    elif acting "bookmark ${entry#* }"; then
      printf '%s\n' "$entry" >> "$NAUTILUS_BOOKMARKS_FILE"
      changed "bookmarked ${entry#* }"
      added=1
    fi
  done
  (( added )) && note "Nautilus picks up new bookmarks immediately; if not, restart it with 'nautilus -q'."

  # Folio: same entries, matched on URI so a pin renamed in Folio is not re-added.
  have folio || return 0
  if ! have jq; then
    skip "jq not installed; Folio bookmarks not checked"
    return 0
  fi
  local uri label json
  if [[ -f $FOLIO_BOOKMARKS_FILE ]]; then
    json="$(cat "$FOLIO_BOOKMARKS_FILE")"
    if ! jq -e 'type == "array"' >/dev/null 2>&1 <<<"$json"; then
      skip "$FOLIO_BOOKMARKS_FILE is not a JSON array; left untouched"
      return 0
    fi
  else
    json='[]'
  fi
  added=0
  for entry in "${NAUTILUS_BOOKMARKS[@]}"; do
    uri="${entry%% *}"; label="${entry#* }"
    if jq -e --arg u "$uri" 'any(.[]; .uri == $u)' >/dev/null <<<"$json"; then
      ok "$label pinned in Folio"
    elif acting "pin $label in Folio"; then
      json="$(jq --arg u "$uri" --arg l "$label" '. + [{label: $l, uri: $u}]' <<<"$json")"
      changed "pinned $label in Folio"
      added=1
    fi
  done
  if (( added )); then
    mkdir -p "${FOLIO_BOOKMARKS_FILE%/*}"
    jq --indent 4 . <<<"$json" > "$FOLIO_BOOKMARKS_FILE.tmp" && mv "$FOLIO_BOOKMARKS_FILE.tmp" "$FOLIO_BOOKMARKS_FILE"
    note "If Folio was open, close and reopen it to see the new pins."
  fi
  return 0
}

step_smb_shares() {
  enabled smb_shares || return 0
  section "SMB shares"
  have mount.cifs || { skip "cifs-utils not installed"; return 0; }

  if [[ ! -e $SMB_CREDENTIALS ]]; then
    note "SMB credentials are missing. Create $SMB_CREDENTIALS as root, mode 600:
       username=<windows account>
       password=<its password>
     It is intentionally not in this repo -- the repo is public."
    skip "no credentials at $SMB_CREDENTIALS"
    return 0
  fi
  ok "credentials present"

  local entry unit mountpoint
  for entry in "${SMB_AUTOMOUNTS[@]}"; do
    IFS='|' read -r unit mountpoint <<<"$entry"

    # mount.cifs needs the mount point to exist; it is under /mnt, so root owns it.
    if [[ -d $mountpoint ]]; then
      ok "${mountpoint} exists"
    elif acting "create $mountpoint"; then
      sudo mkdir -p "$mountpoint" && changed "created $mountpoint" \
        || fail "could not create $mountpoint"
    fi

    if ! systemctl cat "$unit" >/dev/null 2>&1; then
      skip "$unit not installed (run --restore-host, or check hosts/$(hostname)/)"
      continue
    fi
    # Enable the .automount, never the .mount: the share is only reachable when
    # tailscaled is up and the server is online, and a boot-time CIFS mount
    # that cannot reach its server stalls boot and hangs `df`.
    if [[ "$(systemctl is-enabled "$unit" 2>/dev/null)" == "enabled" ]]; then
      ok "$unit enabled"
    elif acting "enable $unit"; then
      sudo systemctl daemon-reload
      sudo systemctl enable --now "$unit" && changed "$unit enabled" \
        || fail "could not enable $unit"
    fi
  done
}

step_tailscale() {
  enabled tailscale || return 0
  section "Tailscale"
  have tailscale || { skip "tailscale not installed"; return 0; }

  # tailscaled itself is enabled by step_services, which runs earlier.
  if [[ "$(systemctl is-active tailscaled.service 2>/dev/null)" != "active" ]]; then
    skip "tailscaled not running yet"
    return 0
  fi

  # `--operator` is what lets tailscale commands -- and the bar widget, which
  # shells out to them -- work without sudo. Read the current value back rather
  # than setting it every run, so a configured machine reports no changes.
  # Spacing in the JSON has changed between versions, hence the regex.
  local prefs
  prefs="$(tailscale debug prefs 2>/dev/null || true)"
  if [[ $prefs =~ \"OperatorUser\"[[:space:]]*:[[:space:]]*\"$USER\" ]]; then
    ok "operator is $USER"
  elif [[ -z $prefs ]]; then
    skip "could not read tailscale prefs; leaving operator alone"
  elif acting "set tailscale operator to $USER"; then
    sudo tailscale set --operator="$USER" && changed "operator set to $USER" \
      || fail "could not set operator"
  fi

  # Taildrop: incoming files land in ~/Downloads. Omarchy ships the unit.
  if ! systemctl --user cat "$TAILSCALE_RECEIVE_UNIT" >/dev/null 2>&1; then
    skip "$TAILSCALE_RECEIVE_UNIT not installed"
  elif [[ "$(systemctl --user is-enabled "$TAILSCALE_RECEIVE_UNIT" 2>/dev/null)" == "enabled" ]]; then
    ok "Taildrop receiver enabled"
  elif acting "enable $TAILSCALE_RECEIVE_UNIT"; then
    systemctl --user enable --now "$TAILSCALE_RECEIVE_UNIT" && changed "Taildrop receiver enabled" \
      || fail "could not enable $TAILSCALE_RECEIVE_UNIT"
  fi

  # The bar widget is first-party and ships disabled, so this is a plain
  # enable -- no `plugin add`, no third-party code, none of the --yes
  # confirmation the other plugin steps need.
  if ! have omarchy; then
    skip "omarchy not available; bar widget not enabled"
  else
    local listing
    listing="$(omarchy plugin list 2>/dev/null || true)"
    if [[ $listing =~ $TAILSCALE_PLUGIN_ID[[:space:]]+enabled ]]; then
      ok "bar widget enabled"
    elif acting "enable the $TAILSCALE_PLUGIN_ID bar widget"; then
      omarchy plugin enable "$TAILSCALE_PLUGIN_ID" && changed "bar widget enabled" \
        || fail "could not enable $TAILSCALE_PLUGIN_ID"
    fi
  fi

  # Account auth is a browser flow and cannot be scripted, so it is reported,
  # not performed -- the same shape as the YubiKey steps. Re-running
  # `tailscale up` unconditionally would also fight any flags set by hand.
  local status
  status="$(tailscale status 2>&1 || true)"
  if [[ $status == *"Logged out"* || $status == *"NeedsLogin"* || $status == *"logged out"* ]]; then
    note "Tailscale is installed but not logged in. Run:
       sudo tailscale up --accept-routes
     then re-run this script to finish the operator and widget setup."
    skip "not logged in yet"
  else
    ok "logged in to the tailnet"
  fi
}

step_yubikey_ssh() {
  enabled yubikey || return 0
  section "YubiKey PIV SSH"
  # No mkdir/chmod of ~/.ssh here. step_ssh_dir owns that, runs unconditionally
  # and earlier in main(), and guards both behind acting(). Repeating it here
  # unguarded meant --dry-run created ~/.ssh for real, against the promise at
  # the top of this file that a dry run modifies nothing. The only write below
  # is $SSH_PUBKEY, which is already behind acting().

  if ! have ykman; then
    skip "ykman not installed yet"
    return 0
  fi
  # Capture first: piping into `grep -q` under pipefail is a SIGPIPE race.
  local yk_list; yk_list="$(ykman list 2>/dev/null || true)"
  if [[ -z "$yk_list" ]]; then
    skip "no YubiKey detected -- plug it in and re-run to finish SSH setup"
    return 0
  fi

  # Public keys are readable without any PIN.
  local tmp exported
  tmp="$(mktemp)"
  if ! ykman piv keys export "$PIV_SLOT" "$tmp" >/dev/null 2>&1; then
    rm -f "$tmp"
    fail "no key in PIV slot ${PIV_SLOT^^}"
    return 0
  fi
  exported="$(ssh-keygen -i -m PKCS8 -f "$tmp" 2>/dev/null) ${USER}-yubikey-piv-${PIV_SLOT}"
  rm -f "$tmp"

  if [[ -f "$SSH_PUBKEY" ]] && [[ "$(cat "$SSH_PUBKEY")" == "$exported" ]]; then
    ok "public key matches slot ${PIV_SLOT^^}"
  else
    if acting "write $SSH_PUBKEY"; then
      printf '%s\n' "$exported" > "$SSH_PUBKEY"
      # ssh treats an IdentityFile as a private key and refuses 0644 with
      # "UNPROTECTED PRIVATE KEY FILE", even though this is only a public key.
      chmod 600 "$SSH_PUBKEY"
      changed "exported slot ${PIV_SLOT^^} public key"
    fi
  fi

  # ~/.ssh/config comes from the `ssh` stow package, not from this script, so
  # edits stay version-controlled. We only verify and tighten permissions.
  if [[ ! -e "$SSH_CONFIG" ]]; then
    fail "$SSH_CONFIG missing -- the 'ssh' stow package should provide it"
  elif grep -q 'IdentitiesOnly' "$SSH_CONFIG"; then
    # Deliberately NOT looking for PKCS11Provider: the module is loaded into
    # ssh-agent instead, and having both open competing PIV sessions on the
    # token ("agent refused operation"). What we do want is IdentitiesOnly,
    # which keeps the agent's six identities from tripping MaxAuthTries.
    ok "ssh config pins identities to the YubiKey key"
    # stat -L / chmod follow the symlink, so this acts on the file in the repo.
    if [[ "$(stat -Lc '%a' "$SSH_CONFIG")" != "600" ]]; then
      if acting "chmod 600 $SSH_CONFIG"; then
        chmod 600 "$SSH_CONFIG"
        changed "tightened ssh config to 600"
      fi
    fi
  else
    note "$SSH_CONFIG has no IdentitiesOnly line. Add to the ssh stow package:
        IdentityFile   $SSH_PUBKEY
        IdentitiesOnly yes
     (do NOT add PKCS11Provider -- the module belongs in ssh-agent only)"
    skip "ssh config present but not YubiKey-aware"
  fi

  # Sanity check: can OpenSSH actually see the key? Needs no PIN.
  local pkcs11_keys; pkcs11_keys="$(ssh-keygen -D "$PKCS11_MODULE" 2>/dev/null || true)"
  if [[ "$pkcs11_keys" == *"PIV Authentication"* ]]; then
    ok "OpenSSH can read the key via PKCS#11"
  else
    fail "PKCS#11 module did not return the PIV key (is pcscd running?)"
  fi
}

# Where our own bar widgets go. The default is the right section; entries here
# override it. Format: <section>[|<omarchy bar move args>]. The second field
# exists because `omarchy plugin enable` can only pick a section, not a
# position inside it -- ordering needs `omarchy bar move --before/--after`.
declare -A OWN_PLUGIN_PLACEMENT=(
  [davidkhanks.lock]="center|--section center --before omarchy.indicators"
  # Left, after the workspace widget. The anchor is omarchy.workspaces, the
  # first-party widget, which is no longer in BAR_DISABLED.
  #
  # It used to anchor to the third-party jankeesvw.workspace-name, which
  # showed workspace icons instead of numbers. That plugin was removed on
  # 2026-11-06 in favour of the stock numbers. Note bootstrap never had an
  # ensure_plugin call for it, so this anchor could only ever resolve on a
  # machine where it had been installed BY HAND -- on a fresh build it
  # silently no-opped while BAR_DISABLED also turned the first-party widget
  # off, leaving the bar with no workspace widget at all.
  [davidkhanks.kblayout]="left|--section left --after omarchy.workspaces"
  # Left with the other small tools, kept off the right so it does not crowd
  # the clock on the laptop's own screen. Anchors are tried in order (see
  # place_widget): on a fresh build the third-party neighbours do not exist
  # yet, so it lands after kblayout and they slot in before it.
  [davidkhanks.screenshot]="left|--after io.github.anes-03.keyboard-brightness;--after io.github.twiking.omasettings;--after omarchy-tuxedo;--after davidkhanks.kblayout"
)

# Where third-party bar widgets go, applied by ensure_plugin when it adds or
# enables the plugin (never on later runs, same rule as OWN_PLUGIN_PLACEMENT).
# Without an entry a plugin stays wherever its manifest puts it, usually the
# right section, which on the laptop's own screen overflows into the clock.
# Target left order: kblayout, tuxedo, omasettings, keyboard light, screenshot.
# Each value is `omarchy bar move` args, with ;-separated fallbacks for when
# an anchor is not on the bar (module off, or not installed yet).
declare -A PLUGIN_PLACEMENT=(
  [omarchy-tuxedo]="--after davidkhanks.kblayout;--after omarchy.workspaces"
  [io.github.twiking.omasettings]="--after omarchy-tuxedo;--before davidkhanks.screenshot;--after davidkhanks.kblayout"
  [io.github.anes-03.keyboard-brightness]="--after io.github.twiking.omasettings;--before davidkhanks.screenshot;--after omarchy-tuxedo;--after davidkhanks.kblayout"
)

# First-party bar widgets deliberately turned off because something else took
# their place. Omarchy ships both ENABLED, so without this a rebuild brings
# them back alongside their replacements and the bar shows each job twice.
#
# Only widgets in Omarchy's default layout belong here. A widget that ships
# disabled is already off and needs no help.
BAR_DISABLED=(
  # omarchy.workspaces was here, replaced by jankeesvw.workspace-name (icons
  # rather than numbers). That plugin was removed on 2026-11-06 and the stock
  # numbered widget is wanted again, so it must NOT be disabled.
  # replaced by davidkhanks.kblayout, which switches the whole seat rather than
  # trying to guess which of the ALT's four keyboard devices to name
  "omarchy.keyboard-layout"
)

# State of a plugin as omarchy sees it: enabled, disabled, or absent.
#
# The listing is captured into a variable rather than piped into `grep -q`.
# Under `set -o pipefail` grep -q exits on its first match, the upstream
# `omarchy plugin list` dies of SIGPIPE, and pipefail turns that into a false
# condition -- the trap CLAUDE.md documents. awk reads its input to the end,
# so there is nothing to race.
plugin_state() {
  local id="$1" listing
  have omarchy || { printf 'unknown\n'; return 0; }
  listing="$(omarchy plugin list 2>/dev/null || true)"
  awk -v id="$id" '$1 == id { print $2; found = 1; exit } END { if (!found) print "absent" }' \
    <<<"$listing"
}

# Install a third-party plugin, or enable one that is already cloned.
#
# The two are NOT the same thing, which is what the old directory-existence
# check got wrong. `omarchy plugin add --enable` clones first and enables
# second, and the enable needs the running shell -- which a remote `ssh host
# ./bootstrap.sh` cannot reach. That leaves the plugin cloned and disabled, and
# a check for the directory then reports "plugin present" on every subsequent
# run while never enabling it. That is exactly what happened on the desktop.
# Move a bar widget using the first alternative whose anchor is on the bar.
# $2 is ;-separated `omarchy bar move` args; `omarchy bar move` exits 1 when
# its --before/--after target is missing, which is what moves us on. A bare
# `--section left` is no fallback: it inserts near the start, not the end.
place_widget() {
  local id="$1" alt
  local -a alts
  IFS=';' read -ra alts <<<"$2"
  for alt in "${alts[@]}"; do
    # Unquoted on purpose: $alt is a small set of flags, not a path.
    omarchy bar move "$id" $alt >/dev/null 2>&1 && return 0
  done
  return 1
}

ensure_plugin() {
  local id="$1" url="$2" state
  local place="${PLUGIN_PLACEMENT[$id]:-}"
  state="$(plugin_state "$id")"
  case $state in
    enabled)
      ok "plugin enabled"
      ;;
    disabled)
      if acting "enable $id (already cloned)"; then
        if omarchy plugin enable "$id"; then
          if [[ -n $place ]] && ! place_widget "$id" "$place"; then skip "no anchor to place $id; left where it landed"; fi
          changed "plugin enabled"
        else
          fail "could not enable $id"
        fi
      fi
      ;;
    unknown)
      skip "omarchy not available"
      ;;
    *)
      if acting "add plugin from $url"; then
        if omarchy plugin add "$url" --enable --yes; then
          if [[ -n $place ]] && ! place_widget "$id" "$place"; then skip "no anchor to place $id; left where it landed"; fi
          changed "plugin added"
        else
          fail "plugin add failed"
        fi
      fi
      ;;
  esac
}

step_bar_disabled() {
  section "Disabled bar widgets"
  have omarchy || { skip "omarchy not available"; return 0; }

  local id state
  for id in "${BAR_DISABLED[@]}"; do
    state="$(plugin_state "$id")"
    case $state in
      disabled|absent)
        ok "$id off"
        ;;
      enabled)
        if acting "disable $id"; then
          omarchy plugin disable "$id" && changed "disabled $id" \
            || fail "could not disable $id"
        fi
        ;;
      *)
        skip "$id state unknown"
        ;;
    esac
  done
}

step_own_plugins() {
  section "Own shell plugins"

  # Plugins we author ourselves ship as files in the omarchy stow package, but
  # whether a plugin is enabled and where it sits in the bar lives in
  # shell.json, which is not tracked (Omarchy rewrites it constantly). So the
  # files arrive via stow and this enables them.
  #
  # Matched by the "<user>." id prefix rather than a hardcoded list, so a new
  # one is picked up just by being stowed.
  if ! have omarchy; then
    skip "omarchy not available"
    return 0
  fi

  local dir id found=0
  for dir in "$HOME/.config/omarchy/plugins/$USER".*; do
    [[ -d "$dir" ]] || continue
    found=1
    id="$(basename "$dir")"
    # plugin_state, not a piped `grep -q`: see the helper for why that races
    # under pipefail.
    if [[ "$(plugin_state "$id")" == enabled ]]; then
      # Placement is applied only on first enable. Re-applying it every run
      # would undo any reordering done by dragging widgets on the bar, which
      # Omarchy supports and which shell.json -- not this repo -- owns.
      ok "$id enabled"
    elif acting "enable $id"; then
      local spec section move
      spec="${OWN_PLUGIN_PLACEMENT[$id]:-right}"
      section="${spec%%|*}"
      move=""
      [[ $spec == *"|"* ]] && move="${spec#*|}"
      if omarchy plugin enable "$id" "$section"; then
        if [[ -n $move ]] && ! place_widget "$id" "$move"; then skip "no anchor to place $id; left in $section"; fi
        changed "enabled $id ($section)"
      else
        fail "could not enable $id"
      fi
    fi
  done
  (( found )) || skip "none stowed"
}

# Install one web app launcher. Takes a "name|url|icon" spec so the same
# routine serves both the public WEBAPPS list and the work manifest, whose
# entries cannot be named in this repo. Idempotent: an existing launcher is
# reported and left alone.
install_webapp() {
  local spec="$1" name url icon icon_ref slug
  local apps_dir="$HOME/.local/share/applications"
  local icon_dir="$HOME/.local/share/icons/hicolor/256x256/apps"

  IFS='|' read -r name url icon <<<"$spec"
  if [[ -z $name || -z $url ]]; then
    fail "malformed web app entry (expected name|url[|icon])"
    return 0
  fi
  if [[ -f "$apps_dir/$name.desktop" ]]; then
    ok "$name present"
    return 0
  fi
  acting "install $name web app" || return 0

  # Resolve an icon we KNOW works before calling the installer. omarchy-webapp-
  # install only auto-fetches icons in its interactive mode, and it aborts the
  # whole install when it cannot download one -- so handing it a URL that might
  # 404 loses the launcher, not just the icon. Internal sites are exactly the
  # case that fails: bitbucket.org has no /apple-touch-icon.png, and anything
  # behind SSO serves a login page instead of an image.
  slug="$(tr '[:upper:]' '[:lower:]' <<<"$name" | sed 's/[^[:alnum:]]\+/-/g; s/^-//; s/-$//')"
  mkdir -p "$icon_dir"
  icon_ref=""

  # 1. the icon URL from the spec, when one was given
  # 2. the site's conventional /apple-touch-icon.png
  local candidate
  for candidate in ${icon:+"$icon"} "$(sed -E 's#^(https?://[^/]+).*#\1#' <<<"$url")/apple-touch-icon.png"; do
    if curl -fsSL --max-time 20 -o "$icon_dir/$slug.png" "$candidate" 2>/dev/null \
       && [[ "$(file -b --mime-type "$icon_dir/$slug.png" 2>/dev/null)" == image/* ]]; then
      gtk-update-icon-cache "$HOME/.local/share/icons/hicolor" &>/dev/null || true
      icon_ref="$slug"
      break
    fi
    rm -f "$icon_dir/$slug.png"
  done

  # 3. a generic globe from the icon theme, so a missing icon costs the icon
  #    rather than the launcher.
  if [[ -z $icon_ref ]]; then
    icon_ref="applications-internet"
    note "$name has no icon of its own; used the generic '$icon_ref'. Drop a PNG at ${icon_dir/#$HOME/\~}/$slug.png and re-run to replace it."
  fi

  if omarchy webapp install "$name" "$url" "$icon_ref" >/dev/null 2>&1; then
    changed "installed $name"
  else
    fail "$name web app install failed"
  fi
}

step_blesh() {
  enabled blesh || return 0
  section "Bash line editor"

  if [[ -r "$BLESH_DIR/ble.sh" ]]; then
    ok "ble.sh present"
    return 0
  fi
  local missing=()
  for t in git make gawk; do have "$t" || missing+=("$t"); done
  if (( ${#missing[@]} )); then
    skip "needs ${missing[*]}"
    return 0
  fi
  acting "build and install ble.sh into ~/.local" || return 0

  # Built from source rather than the AUR on purpose. The AUR package needs yay,
  # which needs a terminal for its sudo prompt, and ble.sh installs entirely
  # under ~/.local with no root at all -- so this works unattended and the AUR
  # version (0.3.4) lags the source tree (0.4.0-devel).
  local tmp
  tmp="$(mktemp -d)"
  if git clone --quiet --recursive --depth 1 --shallow-submodules "$BLESH_REPO" "$tmp/ble.sh" \
     && make -C "$tmp/ble.sh" install PREFIX="$HOME/.local" >/dev/null 2>&1; then
    changed "installed ble.sh"
  else
    fail "ble.sh build failed"
  fi
  rm -rf "$tmp"
}

step_herdr_navigation() {
  enabled herdr_nav || return 0
  section "herdr navigation"

  if ! have herdr; then
    skip "herdr not installed"
    return 0
  fi
  if [[ ! -d "$SMART_SPLITS_DIR" ]]; then
    skip "smart-splits.nvim not cloned yet -- run ./bootstrap.sh --nvim-sync, or open nvim once"
    return 0
  fi

  # --- link the plugin that ships inside smart-splits.nvim ------------------
  # Capture rather than pipe into grep -q: under pipefail, grep exiting early
  # kills herdr with SIGPIPE and the check reports a false negative.
  local listed
  listed="$(herdr plugin list 2>/dev/null || true)"
  if [[ "$listed" == *"smart-splits.nvim"* ]]; then
    ok "plugin linked"
  elif acting "link smart-splits.nvim into herdr"; then
    if herdr plugin link "$SMART_SPLITS_DIR" >/dev/null 2>&1; then
      changed "linked smart-splits.nvim"
    else
      fail "could not link smart-splits.nvim"
      return 0
    fi
  fi

  # --- keybindings ----------------------------------------------------------
  # herdr's config.toml is Omarchy's, not stowed -- same situation as
  # shell.json, so the keys are reapplied here rather than shipped.
  if [[ ! -w "$HERDR_CONFIG" ]]; then
    skip "no writable ${HERDR_CONFIG/#$HOME/\~}"
    return 0
  fi
  local conf
  conf="$(<"$HERDR_CONFIG")"
  if [[ "$conf" == *"smart-splits.nvim.left"* ]]; then
    ok "keybindings present"
    return 0
  fi
  acting "add C-h/j/k/l keybindings to herdr" || return 0
  {
    printf '\n# Seamless Ctrl+h/j/k/l between herdr panes and Neovim splits, via the\n'
    printf '# smart-splits.nvim herdr plugin. The plugin asks `herdr pane process-info`\n'
    printf '# whether the focused pane runs Vim and forwards the key if so, so Vim moves\n'
    printf '# its own splits and only crosses the pane boundary at an edge.\n'
    local dir
    for dir in left down up right; do
      case $dir in
        left)  key=ctrl+h ;;
        down)  key=ctrl+j ;;
        up)    key=ctrl+k ;;
        right) key=ctrl+l ;;
      esac
      printf '[[keys.command]]\nkey = "%s"\ntype = "plugin_action"\ncommand = "smart-splits.nvim.%s"\ndescription = "navigate %s (vim/herdr)"\n\n' \
        "$key" "$dir" "$dir"
    done
  } >> "$HERDR_CONFIG"

  if herdr config check >/dev/null 2>&1; then
    herdr server reload-config >/dev/null 2>&1 || true
    changed "added herdr keybindings"
  else
    fail "herdr rejected the config it was just given; check 'herdr config check'"
  fi
}

# Home-row workspace switching, appended to herdr's own binding lists rather
# than bound separately, so the help popup lists them alongside the arrows.
#
# Plain Alt is safe because resizing lives on the multiplexer's own
# Ctrl+Alt+Shift+arrows and nothing binds Alt+h/j/k/l any more. k is up/previous
# and j is down/next, matching vim and the Alt+arrow bindings they sit beside.
#   <option key>|<binding to append>
#   <option>|<binding>   -- set inside [keys] when the option is absent entirely
# Inserted before the next table header, not appended at EOF: the file ends with
# [[keys.command]] blocks, and a bare key after those would belong to that table
# rather than [keys].
HERDR_KEY_SETS=(
  "previous_agent|alt+shift+k"
  "next_agent|alt+shift+j"
)

#   <option key>|<binding to append>
#
# zoom keeps herdr's own prefix+z and gains prefix+m as well -- muscle memory
# from tmux, where the maximize binding sat on m. Appended rather than replaced
# so both spellings work and the help popup lists them together. This only
# lands if zoom is already a list; on a config where it is still herdr's plain
# string the step says so and leaves the file alone.
HERDR_KEY_APPENDS=(
  "previous_workspace|alt+k"
  "next_workspace|alt+j"
  "previous_tab|alt+h"
  "next_tab|alt+l"
  "zoom|prefix+m"
)

step_herdr_keys() {
  enabled herdr_nav || return 0
  section "herdr key additions"

  if ! have herdr; then
    skip "herdr not installed"
    return 0
  fi
  if [[ ! -w "$HERDR_CONFIG" ]]; then
    skip "no writable ${HERDR_CONFIG/#$HOME/\~}"
    return 0
  fi

  local spec key binding conf touched=0
  for spec in "${HERDR_KEY_APPENDS[@]}"; do
    key="${spec%%|*}"; binding="${spec##*|}"
    conf="$(<"$HERDR_CONFIG")"
    if [[ "$conf" == *"\"$binding\""* ]]; then
      ok "$key has $binding"
      continue
    fi
    # Only append to an option that already exists as a list. Creating one from
    # scratch risks duplicating a key Omarchy defines elsewhere in the file.
    if [[ "$conf" != *"$key = ["* ]]; then
      fail "$key is not a list in ${HERDR_CONFIG##*/}; left alone"
      continue
    fi
    if acting "add $binding to $key"; then
      sed -i "s|^\($key = \[[^]]*\)\]|\1, \"$binding\"]|" "$HERDR_CONFIG"
      touched=1
      changed "$key gained $binding"
    fi
  done


  local setspec setkey setbind insert_at
  for setspec in "${HERDR_KEY_SETS[@]}"; do
    setkey="${setspec%%|*}"; setbind="${setspec##*|}"
    conf="$(<"$HERDR_CONFIG")"
    if [[ "$conf" == *"$setkey = "* ]]; then
      ok "$setkey set"
      continue
    fi
    insert_at="$(awk '/^\[keys\]/{f=1;next} f&&/^\[/{print NR;exit}' "$HERDR_CONFIG")"
    if [[ -z $insert_at ]]; then
      fail "could not find the end of [keys] in ${HERDR_CONFIG##*/}"
      continue
    fi
    if acting "set $setkey = $setbind"; then
      sed -i "${insert_at}i\\${setkey} = \"${setbind}\"" "$HERDR_CONFIG"
      touched=1
      changed "$setkey = $setbind"
    fi
  done
  if (( touched )); then
    if herdr config check >/dev/null 2>&1; then
      herdr server reload-config >/dev/null 2>&1 || true
    else
      fail "herdr rejected the edited config; check 'herdr config check'"
    fi
  fi
}

# Half-step pane resizing. herdr's built-in resize_pane_* moves the split by
# 0.05 per press, which overshoots badly on a wide screen. There is no step-size
# option, so the built-ins are commented out and the same keys are rebound to
# the CLI with an explicit --amount.
#
# 0.05 is measured, not assumed: `herdr pane layout` reports the split ratio and
# one default press moved it 0.50 -> 0.55.
#
# Options to comment out so their keys are free. herdr resolves a collision by
# keeping the built-in and disabling the [[keys.command]], so without this the
# rebinding silently does nothing -- `herdr config check` says so explicitly.
HERDR_KEYS_DISABLE=(resize_pane_left resize_pane_down resize_pane_up resize_pane_right)

#   <key>|<shell command>|<description>
HERDR_SHELL_KEYS=(
  "ctrl+alt+shift+left|herdr pane resize --direction left --amount 0.025 --current|resize pane left (half step)"
  "ctrl+alt+shift+down|herdr pane resize --direction down --amount 0.025 --current|resize pane down (half step)"
  "ctrl+alt+shift+up|herdr pane resize --direction up --amount 0.025 --current|resize pane up (half step)"
  "ctrl+alt+shift+right|herdr pane resize --direction right --amount 0.025 --current|resize pane right (half step)"
)

step_herdr_resize() {
  enabled herdr_nav || return 0
  section "herdr resize step"

  if ! have herdr; then
    skip "herdr not installed"
    return 0
  fi
  if [[ ! -w "$HERDR_CONFIG" ]]; then
    skip "no writable ${HERDR_CONFIG/#$HOME/\~}"
    return 0
  fi

  local opt spec key cmd desc conf touched=0

  for opt in "${HERDR_KEYS_DISABLE[@]}"; do
    conf="$(<"$HERDR_CONFIG")"
    if [[ "$conf" != *$'\n'"$opt = "* && "$conf" != "$opt = "* ]]; then
      ok "$opt already commented out"
      continue
    fi
    if acting "comment out $opt"; then
      sed -i "s|^\($opt = .*\)$|# \1   # superseded by the half-step keys.command below|" "$HERDR_CONFIG"
      touched=1
      changed "$opt disabled"
    fi
  done

  for spec in "${HERDR_SHELL_KEYS[@]}"; do
    key="${spec%%|*}"
    cmd="${spec#*|}"; cmd="${cmd%|*}"
    desc="${spec##*|}"
    conf="$(<"$HERDR_CONFIG")"
    if [[ "$conf" == *"$cmd"* ]]; then
      ok "$key bound"
      continue
    fi
    if acting "bind $key to a half-step resize"; then
      printf '\n[[keys.command]]\nkey = "%s"\ntype = "shell"\ncommand = "%s"\ndescription = "%s"\n' \
        "$key" "$cmd" "$desc" >> "$HERDR_CONFIG"
      touched=1
      changed "$key bound"
    fi
  done

  if (( touched )); then
    # config check reports a collision as an issue rather than a failure, so
    # look at the text: a kept built-in means the rebinding is inert.
    local report
    report="$(herdr config check 2>&1 || true)"
    if [[ "$report" == *"disabled keys.command"* ]]; then
      fail "herdr disabled the new bindings as conflicting: $report"
    elif herdr config check >/dev/null 2>&1; then
      herdr server reload-config >/dev/null 2>&1 || true
    else
      fail "herdr rejected the edited config; run 'herdr config check'"
    fi
  fi
}

step_primary_paste() {
  section "Middle-click paste"

  # dconf first: this is what GTK4 and anything running under a session bus
  # reads. gsettings is absent on a machine with no GTK stack at all.
  if ! have gsettings; then
    skip "gsettings not installed"
  elif [[ "$(gsettings get "$PRIMARY_PASTE_SCHEMA" "$PRIMARY_PASTE_KEY" 2>/dev/null)" == "false" ]]; then
    ok "primary paste disabled (dconf)"
  elif acting "disable $PRIMARY_PASTE_KEY in dconf"; then
    gsettings set "$PRIMARY_PASTE_SCHEMA" "$PRIMARY_PASTE_KEY" false \
      && changed "primary paste disabled in dconf" || fail "gsettings set failed"
  fi

  # The ini files as well: dconf alone is not reliable for GTK3 apps launched
  # outside a full GNOME session, which is every app here.
  local f line
  for f in "${GTK_SETTINGS_FILES[@]}"; do
    line=""
    [[ -r $f ]] && line="$(grep -m1 "^${PRIMARY_PASTE_KEY}=" "$f" 2>/dev/null || true)"
    if [[ $line == "${PRIMARY_PASTE_KEY}=false" ]]; then
      ok "${f#$HOME/} set"
    elif acting "set $PRIMARY_PASTE_KEY=false in ${f#$HOME/}"; then
      mkdir -p "${f%/*}"
      [[ -e $f ]] || printf '[Settings]\n' > "$f"
      if [[ -n $line ]]; then
        sed -i "s/^${PRIMARY_PASTE_KEY}=.*/${PRIMARY_PASTE_KEY}=false/" "$f"
      else
        # Insert under the first [Settings] header, adding one if absent.
        grep -q '^\[Settings\]' "$f" || printf '[Settings]\n' >> "$f"
        sed -i "0,/^\\[Settings\\]/s//[Settings]\\n${PRIMARY_PASTE_KEY}=false/" "$f"
      fi
      changed "set $PRIMARY_PASTE_KEY=false in ${f#$HOME/}"
    fi
  done
}

step_bar_settings() {
  section "Bar widget settings"

  if ! have omarchy; then
    skip "omarchy not available"
    return 0
  fi
  # jq is a hard dependency of the omarchy package, so it is present wherever
  # `omarchy bar` is -- checked anyway rather than assumed.
  if ! have jq; then
    skip "jq not installed"
    return 0
  fi

  local shell_json="$HOME/.config/omarchy/shell.json"
  if [[ ! -r "$shell_json" ]]; then
    skip "no shell.json yet (run the shell once first)"
    return 0
  fi

  local spec id key json want current
  for spec in "${BAR_SETTINGS[@]}"; do
    IFS='|' read -r id key json <<<"$spec"

    # Decode the JSON value so it can be compared with what shell.json holds.
    if ! want="$(jq -re . <<<"$json" 2>/dev/null)"; then
      fail "$id $key: value is not valid JSON"
      continue
    fi

    # The widget can sit in any bar section, so search all of them rather than
    # assuming where the user last moved it.
    current="$(jq -r --arg id "$id" --arg key "$key" \
      '[.. | objects | select(.id? == $id) | .[$key]?] | map(select(. != null)) | first // empty' \
      "$shell_json" 2>/dev/null)"

    if [[ "$current" == "$want" ]]; then
      ok "$id $key"
      continue
    fi
    if acting "set $id $key"; then
      if omarchy bar set "$id" "$key" "$json" --json >/dev/null 2>&1; then
        changed "$id $key set"
      else
        fail "could not set $id $key"
      fi
    fi
  done
}

step_idle_lock() {
  section "Idle screen lock"

  if ! have omarchy; then
    skip "omarchy not available"
    return 0
  fi
  if ! have jq; then
    skip "jq not installed"
    return 0
  fi

  local shell_json="$HOME/.config/omarchy/shell.json"
  if [[ ! -r "$shell_json" ]]; then
    skip "no shell.json yet (run the shell once first)"
    return 0
  fi

  local spec key ceiling current tmp
  for spec in "${IDLE_CEILINGS[@]}"; do
    IFS='|' read -r key ceiling <<<"$spec"

    # Absent means the shell's built-in default, which is not known from here,
    # so it is treated as over the ceiling and written explicitly.
    current="$(jq -r --arg key "$key" '.idle[$key] // empty' "$shell_json" 2>/dev/null)"
    if [[ "$current" =~ ^[0-9]+$ ]] && (( current <= ceiling )); then
      ok "$key after $((current / 60)) min (max $((ceiling / 60)))"
      continue
    fi

    if acting "set $key to $((ceiling / 60)) min (was ${current:-unset})"; then
      # Same jq edit OmaSettings makes. Written beside the original and renamed
      # over it, keeping its mode (600), so the shell never reads half a file.
      tmp="$(mktemp "$shell_json.XXXXXX")"
      if jq --arg key "$key" --argjson s "$ceiling" '.idle = ((.idle // {}) | .[$key] = $s)' \
          "$shell_json" >"$tmp" && chmod --reference="$shell_json" "$tmp" \
          && mv -f "$tmp" "$shell_json"; then
        changed "$key set to $((ceiling / 60)) min"
      else
        rm -f "$tmp"
        fail "could not set idle $key"
      fi
    fi
  done
}

step_antivirus() {
  enabled antivirus || return 0
  section "Antivirus (ClamAV)"
  have clamscan || { skip "clamav not installed yet (dry-run?)"; return 0; }

  # The daily timer (enabled in step_services) has no previous run to catch up
  # on, so a fresh install would have no signatures until the next midnight and
  # the first scan would have nothing to scan with. Fetch them once now.
  local sigs=(/var/lib/clamav/daily.cvd /var/lib/clamav/daily.cld)
  if [[ -e ${sigs[0]} || -e ${sigs[1]} ]]; then
    ok "virus signatures present"
  elif acting "download virus signatures (~300 MB)"; then
    sudo systemctl start clamav-freshclam-once.service && changed "virus signatures downloaded" \
      || fail "freshclam failed; see journalctl -u clamav-freshclam-once"
  fi

  # The scan itself is a user timer from the stowed clamav package: Tuesday
  # 09:00, and the service skips the run entirely when on battery.
  local timer=clamscan-downloads.timer
  if [[ ! -e "$HOME/.config/systemd/user/$timer" ]]; then
    skip "$timer missing (stow the clamav package first)"
  elif [[ "$(systemctl --user is-enabled "$timer" 2>/dev/null)" == "enabled" ]]; then
    ok "$timer enabled (Tuesday 09:00, on AC only)"
  elif acting "enable $timer"; then
    systemctl --user daemon-reload
    systemctl --user enable --now "$timer" && changed "$timer enabled" \
      || fail "could not enable $timer"
  fi
}

step_webapps() {
  enabled webapps || return 0
  section "Web apps"

  if ! have omarchy; then
    skip "omarchy not available"
    return 0
  fi

  local spec
  for spec in "${WEBAPPS[@]}"; do
    install_webapp "$spec"
  done
}

step_brave() {
  enabled brave || return 0
  section "Brave browser"

  if ! have omarchy; then
    skip "omarchy not available"
    return 0
  fi

  if have brave; then
    ok "brave installed"
  elif acting "install brave (AUR build)"; then
    # Interactive: omarchy-install-browser shells out to yay, which must not
    # run as root and will prompt for a sudo password.
    omarchy install browser brave && changed "brave installed" || fail "brave install failed"
  fi

  # omarchy-launch-webapp switches on the xdg default and accepts brave*, so
  # setting this also moves every Omarchy webapp over.
  # Read the default the way omarchy-default-browser writes it, from
  # mimeapps.list only. Omarchy's desktop-specific list answers every http(s)
  # query with its omarchy-browser.desktop shim, which forwards to the real
  # default -- so a plain `xdg-settings get` reports the shim even when Brave
  # is set, and this step used to propose the change on every run.
  local current
  current="$(env -u BROWSER XDG_CURRENT_DESKTOP= xdg-settings get default-web-browser 2>/dev/null)"
  if [[ "$current" == "$BRAVE_DESKTOP_ID" ]]; then
    ok "brave is the default browser"
  elif ! have brave; then
    skip "cannot set default until brave is installed"
  elif acting "set brave as the default browser (currently ${current:-unset})"; then
    omarchy default browser brave && changed "brave set as default browser" \
      || fail "could not set default browser"
  fi
}

step_keyboard_brightness() {
  enabled keyboard_brightness || return 0
  section "Keyboard brightness widget"

  ensure_plugin "$KBDBRIGHTNESS_PLUGIN_ID" "$KBDBRIGHTNESS_PLUGIN_URL"

  note "A newly added plugin needs 'omarchy restart shell' before it renders."
}

step_storage_analyzer() {
  enabled storage_analyzer || return 0
  section "Storage widget"

  ensure_plugin "$STORAGE_PLUGIN_ID" "$STORAGE_PLUGIN_URL"

  note "A newly added plugin needs 'omarchy restart shell' before it renders."
}

step_tuxedo_todo() {
  enabled tuxedo_todo || return 0
  section "Todo widget"

  ensure_plugin "$TUXEDO_PLUGIN_ID" "$TUXEDO_PLUGIN_URL"

  # The widget does not create its own file. A missing path is reported as
  # "The configured todo.txt file does not exist" and the panel stays empty;
  # `tuxedo add` would create it, but only once there is a task to add, so a
  # fresh machine shows an error until then. Creating it empty is the whole
  # fix. 600 rather than the umask default: a todo list is personal, and the
  # plugin's helper only requires a regular file owned by this user, so
  # tightening the mode costs nothing.
  if [[ -e "$TUXEDO_TODO_FILE" ]]; then
    ok "todo file present"
  elif acting "create $TUXEDO_TODO_FILE"; then
    if (umask 077; : > "$TUXEDO_TODO_FILE"); then
      changed "created $TUXEDO_TODO_FILE"
    else
      fail "could not create $TUXEDO_TODO_FILE"
    fi
  fi

  # The widget's activity heatmap reads only done.txt, and nothing but
  # `tuxedo archive` moves checked-off tasks there -- the widget never calls
  # it. So without this timer the heatmap stays empty however much gets done.
  # The unit comes from the stowed tuxedo package.
  local timer=tuxedo-archive.timer
  if [[ ! -e "$HOME/.config/systemd/user/$timer" ]]; then
    skip "$timer missing (stow the tuxedo package first)"
  elif [[ "$(systemctl --user is-enabled "$timer" 2>/dev/null)" == "enabled" ]]; then
    ok "$timer enabled (nightly 00:05)"
  elif acting "enable $timer"; then
    systemctl --user daemon-reload
    systemctl --user enable --now "$timer" && changed "$timer enabled" \
      || fail "could not enable $timer"
  fi

  # Worth saying out loud: the widget looks installed and working right up
  # until the first attempt to add a task.
  have tuxedo || note "The todo widget cannot add or complete tasks until the tuxedo CLI is installed (AUR)."

  note "A newly added plugin needs 'omarchy restart shell' before it renders."
}

step_omastats() {
  enabled omastats || return 0
  section "System monitor widget"

  ensure_plugin "$OMASTATS_PLUGIN_ID" "$OMASTATS_PLUGIN_URL"

  note "A newly added plugin needs 'omarchy restart shell' before it renders."
}

step_claude_desktop() {
  enabled claude_desktop || return 0
  section "Claude Desktop"

  # The packages themselves are installed by step_packages / step_aur_packages;
  # this verifies the half of the setup that a package manager cannot.
  if ! have claude-desktop; then
    skip "claude-desktop not installed"
    return 0
  fi

  # Cowork's VM needs hardware virtualization. A machine with it disabled in
  # firmware, or a guest without nested virt, installs every package happily
  # and still cannot start a Cowork VM -- so check the device, not the package.
  # Arch's udev ships /dev/kvm mode 0666, so group membership is not the issue
  # it is on Debian; if that ever changes, the symptom is a permission error
  # here rather than a missing node.
  if [[ -e /dev/kvm ]]; then
    ok "hardware virtualization available"
  else
    note "No /dev/kvm on $HOSTNAME_SHORT -- Cowork's local VM cannot start. Enable virtualization in the BIOS/UEFI."
    skip "no /dev/kvm"
  fi

  # The app hardcodes Debian's paths for the VM stack and the package ships
  # symlinks for them. They dangle until edk2-ovmf and virtiofsd are installed,
  # which is the one externally visible sign of the silent degradation
  # described at PACKAGES_CLAUDE_DESKTOP.
  local link broken=()
  for link in /usr/libexec/virtiofsd /usr/share/edk2/OVMF_CODE_4M.fd; do
    [[ -e $link ]] || broken+=("$link")
  done
  if (( ${#broken[@]} == 0 )); then
    ok "Cowork VM stack resolves"
  else
    note "Dangling Cowork symlinks (${broken[*]}) -- Cowork's VM features stay off until the packages above are installed."
    fail "Cowork VM stack incomplete"
  fi

  # Worth stating because nothing in the UI does: the probe runs once, at
  # startup. Installing the stack under a running app changes nothing until it
  # is fully quit -- and the window close button only hides it in the tray.
  note "Claude Desktop checks for QEMU only at startup; quit it from the tray and relaunch after a change here."
}

step_claude_plugins() {
  enabled claude_plugins || return 0
  section "Claude Code plugins"

  # Installed through mise, so a non-interactive `ssh host ./bootstrap.sh` may
  # not have it on PATH even where it is installed. Skipping is correct; the
  # plugins are files in this repo either way.
  if ! have claude; then
    skip "claude not on PATH -- run this from a login shell to install the plugins"
    return 0
  fi

  # Captured, not piped into grep: `grep -q` in a pipeline under pipefail is a
  # SIGPIPE race, and that has already caused a false module check here.
  local markets; markets="$(claude plugin marketplace list 2>/dev/null || true)"
  if [[ "$markets" == *"Folder ($DOTFILES_DIR)"* ]]; then
    ok "marketplace $CLAUDE_MARKETPLACE reads from this repo"
  elif acting "claude plugin marketplace add $DOTFILES_DIR"; then
    if claude plugin marketplace add "$DOTFILES_DIR" >/dev/null 2>&1; then
      changed "added $DOTFILES_DIR as the $CLAUDE_MARKETPLACE marketplace"
    else
      fail "could not add $DOTFILES_DIR as a marketplace"
      return 0
    fi
  fi

  local installed; installed="$(claude plugin list 2>/dev/null || true)"
  local plugin
  for plugin in "${CLAUDE_PLUGINS[@]}"; do
    if [[ "$installed" == *"$plugin@$CLAUDE_MARKETPLACE"* ]]; then
      ok "$plugin installed"
    elif acting "claude plugin install $plugin@$CLAUDE_MARKETPLACE"; then
      if claude plugin install "$plugin@$CLAUDE_MARKETPLACE" >/dev/null 2>&1; then
        changed "installed $plugin"
      else
        fail "could not install $plugin@$CLAUDE_MARKETPLACE"
      fi
    fi
  done

  note "A plugin added mid-session needs '/reload-plugins'. The Ship button
     needs Claude Code 2.1.293 or newer -- an older build gets /ship and no
     band, with nothing on screen to say why."
}

step_omasettings() {
  enabled omasettings || return 0
  section "Settings GUI"

  ensure_plugin "$OMASETTINGS_PLUGIN_ID" "$OMASETTINGS_PLUGIN_URL"

  note "OmaSettings edits Omarchy config files, several of which are symlinks
     into this repo (hypr/bindings.lua, hypr/looknfeel.lua, .tmux.conf,
     .bashrc). Changes made in its UI land in the repo, so expect git status
     to be dirty after using it. A new plugin needs 'omarchy restart shell'."
}

step_hyprmoncfg() {
  enabled hyprmoncfg || return 0
  section "Monitor profile manager"

  # The AUR package is installed by step_aur_packages, which runs earlier, so
  # the binary the plugin drives is already present by the time we get here.
  if have hyprmoncfg; then
    ok "hyprmoncfg binary present"
  else
    fail "hyprmoncfg binary missing (AUR install did not run or failed)"
  fi

  ensure_plugin "$HYPRMONCFG_PLUGIN_ID" "$HYPRMONCFG_PLUGIN_URL"

  note "A newly added plugin needs 'omarchy restart shell' before it renders.
     Monitor profiles are stored by the hyprmoncfg binary, not in this repo."
}

step_airpods() {
  enabled airpods || return 0
  section "AirPods bar widget"

  ensure_plugin "$AIRPODS_PLUGIN_ID" "$AIRPODS_PLUGIN_URL"

  # The daemon is compiled, so a fresh clone has no binary until setup runs.
  if [[ -x "$HOME/.local/bin/librepods" ]]; then
    ok "daemon built"
  elif [[ ! -x "$dir/setup" ]]; then
    skip "plugin has no setup script"
  elif acting "run the plugin setup (compiles the daemon, several minutes)"; then
    # setup's first line installs build deps with sudo; they are already in
    # PACKAGES_AIRPODS so that step is a no-op by the time we get here.
    ("$dir/setup") && changed "daemon built and service enabled" || fail "plugin setup failed"
  fi

  if systemctl --user list-unit-files librepods.service >/dev/null 2>&1; then
    if [[ "$(systemctl --user is-enabled librepods.service 2>/dev/null)" == "enabled" ]]; then
      ok "librepods.service enabled"
    elif acting "enable librepods.service"; then
      systemctl --user enable --now librepods.service; changed "librepods.service enabled"
    fi
    if [[ "$(systemctl --user is-active librepods.service 2>/dev/null)" == "active" ]]; then
      ok "librepods.service active"
    elif acting "start librepods.service"; then
      systemctl --user start librepods.service; changed "librepods.service started"
    fi
  else
    skip "librepods.service not installed yet"
  fi

  # The widget hides itself when nothing is connected, which reads as a broken
  # install. Worth saying once rather than rediscovering it.
  note "The AirPods icon stays hidden unless AirPods are connected. To pin it:
       omarchy bar set $AIRPODS_PLUGIN_ID hideWhenDisconnected false --json
     A newly added plugin needs 'omarchy restart shell' before it renders."
}

step_airdrop() {
  enabled airdrop || return 0
  section "AirDrop (omdrop)"

  # The backend comes from step_aur_packages, which runs earlier.
  if ! have owly; then
    fail "owly missing (the omdrop-owl AUR install did not run or failed)"
    return 0
  fi

  # Owly's own check of this Wi-Fi card. It exits 0 either way, so the verdict
  # is read from its output: a line that is exactly "ready". Matched in bash,
  # not through `grep -q` in a pipeline (see CLAUDE.md).
  local doctor mode
  doctor="$(owly doctor </dev/null 2>&1 || true)"
  if [[ $'\n'"$doctor"$'\n' != *$'\n'ready$'\n'* ]]; then
    note "owly doctor does not report this Wi-Fi card as ready for AirDrop:
$doctor"
    skip "Wi-Fi card not ready for AirDrop; plugin not installed"
    return 0
  fi
  mode="$(awk '$1 == "mode" { $1 = ""; sub(/^ +/, ""); print; exit }' <<<"$doctor")"
  ok "Wi-Fi card ready (${mode:-mode unknown})"

  ensure_plugin "$AIRDROP_PLUGIN_ID" "$AIRDROP_PLUGIN_URL"

  # `omdrop setup` puts the command at ~/.local/bin/omdrop and creates the
  # receiver service and this machine's AirDrop certificate. It is safe to
  # re-run, but only the command's presence is checked so a second run of this
  # script reports nothing to do.
  local dir="$HOME/.config/omarchy/plugins/$AIRDROP_PLUGIN_ID"
  local omdrop="$HOME/.local/bin/omdrop"
  if [[ -x $omdrop ]]; then
    ok "omdrop command and receiver set up"
  elif [[ ! -x $dir/bin/omdrop ]]; then
    skip "plugin not cloned yet; omdrop setup will run next time"
  elif acting "run omdrop setup (command, receiver service, certificate)"; then
    "$dir/bin/omdrop" setup </dev/null >/dev/null 2>&1 \
      && changed "omdrop set up" || fail "omdrop setup failed"
  fi

  # The receiver listens on TCP 8771 on awdl0. With ufw enforcing and no rule,
  # iPhones see this machine but cannot connect. The rule itself is defined by
  # the plugin (`omdrop firewall install`: link-local only, awdl0 only); this
  # only decides whether it is needed. ufw's rule files are world-readable.
  if ! have ufw || ! systemctl is-active --quiet ufw.service \
     || [[ "$(cat /etc/ufw/ufw.conf 2>/dev/null)" != *ENABLED=yes* ]]; then
    ok "ufw not enforcing; no firewall rule needed"
  elif [[ ! -r /etc/ufw/user6.rules ]]; then
    skip "cannot read ufw rules to check the AirDrop rule"
  elif [[ "$(</etc/ufw/user6.rules)" == *" 8771 "*"in_awdl0"* ]]; then
    ok "ufw allows the AirDrop receiver on awdl0"
  elif [[ ! -x $omdrop ]]; then
    skip "omdrop command missing; firewall rule will be added next time"
  elif acting "allow the AirDrop receiver through ufw (TCP 8771, awdl0, link-local)"; then
    "$omdrop" firewall install >/dev/null && changed "ufw rule added" \
      || fail "could not add the ufw rule"
  fi

  # omdrop-core is the Rust version; the plugin's Python fallback is being
  # retired. `omdrop install-core` builds it from the plugin's core/ in a
  # floating terminal of its own, so it is suggested rather than run here.
  if pacman -Qq omdrop-core >/dev/null 2>&1; then
    ok "omdrop-core installed"
  else
    note "omdrop-core (the Rust version omdrop prefers) is not installed. Run: omdrop install-core"
  fi

  if [[ $mode == exclusive* ]]; then
    note "AirDrop runs in exclusive mode on this card: Wi-Fi is down while omdrop is
     visible. A newly added plugin needs 'omarchy restart shell' before it renders."
  fi
}

step_ssh_agent() {
  enabled yubikey || return 0
  section "SSH agent (YubiKey)"

  # Arch's stock ssh-agent.socket starts the agent with no -P whitelist, so
  # `ssh-add -s` is refused outright. Our unit (ssh stow package) adds it.
  if [[ "$(systemctl --user is-enabled ssh-agent.socket 2>/dev/null)" == "enabled" ]]; then
    if acting "disable stock ssh-agent.socket (no PKCS#11 whitelist)"; then
      systemctl --user disable --now ssh-agent.socket >/dev/null 2>&1 || true
      changed "disabled stock ssh-agent.socket"
    fi
  else
    ok "stock ssh-agent.socket not in use"
  fi

  if [[ ! -e "$HOME/.config/systemd/user/ssh-agent.service" ]]; then
    skip "ssh-agent.service missing (stow the ssh package first)"
    return 0
  fi
  if [[ "$(systemctl --user is-enabled ssh-agent.service 2>/dev/null)" == "enabled" ]]; then
    ok "ssh-agent.service enabled"
  elif acting "enable ssh-agent.service"; then
    systemctl --user daemon-reload
    systemctl --user enable --now ssh-agent.service
    changed "ssh-agent.service enabled"
  fi
  if [[ "$(systemctl --user is-active ssh-agent.service 2>/dev/null)" == "active" ]]; then
    ok "ssh-agent.service active"
  elif acting "start ssh-agent.service"; then
    systemctl --user start ssh-agent.service
    changed "ssh-agent.service started"
  fi

  # Desktop notification when the key is waiting for a touch. A missed touch
  # fails with the same "agent refused operation" as a stale PIV session, so
  # this removes both the missed touches and the misdiagnosis. See the header
  # of bin/.local/bin/yk-touch-notify for how it detects a pending touch.
  local notify_unit=yk-touch-notify.service
  if [[ ! -e "$HOME/.config/systemd/user/$notify_unit" ]]; then
    skip "$notify_unit missing (stow the ssh package first)"
  elif [[ "$(systemctl --user is-enabled "$notify_unit" 2>/dev/null)" == "enabled" ]]; then
    ok "$notify_unit enabled"
  elif acting "enable $notify_unit"; then
    systemctl --user daemon-reload
    systemctl --user enable --now "$notify_unit" && changed "$notify_unit enabled" \
      || fail "could not enable $notify_unit"
  fi

  # udev -> systemd bridge: replugging the key reloads the PKCS#11 module.
  local rule=/etc/udev/rules.d/85-yubikey-ssh-reload.rules
  if [[ -f "$rule" ]]; then
    ok "hotplug udev rule installed"
  elif acting "install $rule"; then
    sudo tee "$rule" >/dev/null <<'RULE'
# Reload the YubiKey PKCS#11 module into the user's ssh-agent on insert.
# 1050 is Yubico's USB vendor id (all models). SYSTEMD_USER_WANTS is the
# udev -> systemd user-session bridge, so no sudo is needed at event time.
ACTION=="add", SUBSYSTEM=="usb", ATTRS{idVendor}=="1050", TAG+="systemd", ENV{SYSTEMD_USER_WANTS}+="yubikey-ssh-reload.service"
RULE
    sudo udevadm control --reload-rules
    changed "installed hotplug udev rule"
  fi

  # Informational: the PIN is needed once per agent lifetime, so an empty
  # agent right after boot is normal, not an error.
  local ids
  ids="$(SSH_AUTH_SOCK="${XDG_RUNTIME_DIR}/ssh-agent.sock" ssh-add -l 2>&1 || true)"
  if [[ "$ids" == *"no identities"* ]]; then
    note "ssh-agent holds no identities. Replug the YubiKey, or run 'yk-reload' (one PIN, then a touch per signature)."
    skip "agent empty -- load it before any git-over-SSH step"
  elif [[ "$ids" == *"PIV"* ]]; then
    ok "agent holds the YubiKey identities"
  else
    skip "agent not reachable yet"
  fi
}

step_work_repos() {
  enabled work_repos || return 0
  section "Work repositories"

  local manifest="" tmp_manifest=""
  if [[ -r "$WORK_REPOS_MANIFEST" ]]; then
    manifest="$WORK_REPOS_MANIFEST"
    ok "using plaintext manifest ${WORK_REPOS_MANIFEST/#$HOME/\~}"
  elif [[ -r "$WORK_REPOS_AGE" ]]; then
    if ! have age; then
      fail "age not installed; cannot read ${WORK_REPOS_AGE##*/}"
      return 0
    fi
    if [[ ! -r "$WORK_REPOS_AGE_IDENTITY" ]]; then
      fail "no age identity at ${WORK_REPOS_AGE_IDENTITY##*/}"
      return 0
    fi
    # Slot 1's touch policy is "always", so this blocks until you touch the key.
    printf '  %s·%s decrypting %s -- TOUCH YOUR YUBIKEY\n' "$C_DIM" "$C_OFF" "${WORK_REPOS_AGE##*/}"
    tmp_manifest="$(mktemp)"; chmod 600 "$tmp_manifest"
    if age -d -i "$WORK_REPOS_AGE_IDENTITY" -o "$tmp_manifest" "$WORK_REPOS_AGE" 2>/dev/null; then
      manifest="$tmp_manifest"
      ok "decrypted ${WORK_REPOS_AGE##*/}"
    else
      rm -f "$tmp_manifest"
      fail "could not decrypt ${WORK_REPOS_AGE##*/} (YubiKey plugged in? touched in time?)"
      return 0
    fi
  else
    skip "no work-repo manifest (plaintext or .age)"
    return 0
  fi
  # Shred the decrypted copy however this function exits. The trap must disarm
  # itself: a RETURN trap set inside a function is global, not function-local,
  # so it survives this return and fires again when `main` returns -- by which
  # point $tmp_manifest is out of scope and `set -u` aborts the script with
  # "tmp_manifest: unbound variable" after the summary has already printed.
  # `if` rather than `&&`: when the manifest is plaintext the test is false,
  # and a bare failing AND-list is exactly the `set -e` landmine in CLAUDE.md.
  if [[ -n $tmp_manifest ]]; then
    trap 'rm -f "${tmp_manifest:-}"; trap - RETURN' RETURN
  fi

  local root="" url dir line
  local -a pending=()
  while read -r line; do
    line="${line%%#*}"; line="${line#"${line%%[![:space:]]*}"}"
    [[ -z $line ]] && continue
    read -r a b <<<"$line"
    if [[ $a == root ]]; then
      root="${b/#\~/$HOME}"
      continue
    fi
    [[ -n $root ]] || { fail "manifest sets a repo before 'root'"; return 0; }
    # Only URL-shaped lines name a repository. Every other keyword is a
    # directive consumed by parse_work_manifest (tool, shared, pinfile,
    # worktree, devhome, settings, image, services, credtool); without this
    # guard they are read as "<url> <dirname>" and the step tries to clone
    # them, failing with "repository 'tool' does not exist". Same test as
    # parse_work_manifest uses, so the two agree on the grammar.
    [[ $a == *:* || $a == git@* || $a == http* ]] || continue
    url="$a"
    dir="${b:-$(basename "${url%.git}")}"
    if [[ -d "$root/$dir/.git" ]]; then
      ok "$dir present"
    elif [[ -e "$root/$dir" ]]; then
      fail "$root/$dir exists but is not a git repo"
    else
      pending+=("$url|$dir")
    fi
  done < "$manifest"

  (( ${#pending[@]} )) || return 0

  # Cloning over SSH needs the YubiKey. With the provider loaded into the agent
  # that is one touch per repo; without it, a PIN prompt per repo.
  if ! ssh-add -l >/dev/null 2>&1; then
    note "ssh-agent holds no identities. Run 'ssh-add -s /usr/lib/libykcs11.so' first (one PIN), then each clone needs only a touch."
  fi

  for line in "${pending[@]}"; do
    url="${line%%|*}"; dir="${line##*|}"
    if acting "clone $dir"; then
      mkdir -p "$root"
      if git clone --quiet "$url" "$root/$dir"; then
        changed "cloned $dir"
      else
        fail "clone failed: $dir (YubiKey plugged in and agent loaded?)"
      fi
    fi
  done
}

# Parse the work manifest once into globals. Every work-specific name lives in
# that file (encrypted in secrets/, plaintext outside this repo), so nothing in
# this script names an employer, a project or a host.
WORK_ROOT=""
declare -a WORK_REPOS=() WORK_TOOLS=() WORK_WORKTREES=() WORK_DEVHOMES=() WORK_SETUPSCRIPTS=()
declare -a WORK_SETTINGS=() WORK_IMAGES=() WORK_SERVICES=() WORK_WEBAPPS=()
WORK_VLIB=""
WORK_PINFILE="version"   # file in each project naming the shared-lib ref
WORK_CREDTOOL="the credential manager"
WORK_PARSED=0

parse_work_manifest() {
  (( WORK_PARSED )) && return 0
  local file="$1" line a b c d
  [[ -r "$file" ]] || return 1
  while IFS= read -r line; do
    line="${line%%#*}"
    [[ -z "${line//[[:space:]]/}" ]] && continue
    read -r a b c d <<<"$line"
    case "$a" in
      root)      WORK_ROOT="${b/#\~/$HOME}" ;;
      shared)    WORK_VLIB="$b" ;;                    # repo whose ./dev makes worktrees
      pinfile)   WORK_PINFILE="$b" ;;                 # per-project file naming the pinned ref
      credtool)  WORK_CREDTOOL="$b" ;;                # command that loads credential profiles
      tool)      WORK_TOOLS+=("$b") ;;                # repo to build+install via make
      worktree)  WORK_WORKTREES+=("$b|$c") ;;         # <worktree-dir>|<project pinning it>
      devhome)   WORK_DEVHOMES+=("$b") ;;
      settings)  WORK_SETTINGS+=("$b|$c|$d") ;;       # <project>|<template>|<target>
      # <project> <script relative to it> [VAR=value ...]
      # An idempotent setup script the project ships and owns. Everything
      # specific -- which project, which script, which variables -- stays in
      # the manifest; bootstrap only knows how to run one.
      setupscript) WORK_SETUPSCRIPTS+=("$b|$c|${line#*"$b" "$c"}") ;;
      image)     WORK_IMAGES+=("$b|$c") ;;            # <project>|<dev subcommand>
      services)  WORK_SERVICES+=("$b") ;;             # project providing shared services
      # Web app launcher for an internal URL. Takes the rest of the line rather
      # than positional fields, because the display name may contain spaces:
      #   webapp Bitbucket PRs|https://host/org/repo/pulls|https://host/icon.png
      # The icon is optional; without one the installer is handed the URL.
      webapp)    WORK_WEBAPPS+=("${line#*webapp }") ;;
      *)         [[ "$a" == *:* || "$a" == git@* || "$a" == http* ]] && WORK_REPOS+=("$a|${b:-}") ;;
    esac
  done < "$file"
  WORK_PARSED=1
}

step_work_setup() {
  enabled work_setup || return 0
  section "Work dev environment"

  local manifest="" tmp=""
  if [[ -r "$WORK_REPOS_MANIFEST" ]]; then
    manifest="$WORK_REPOS_MANIFEST"
  elif [[ -r "$WORK_REPOS_AGE" ]] && have age && [[ -r "$WORK_REPOS_AGE_IDENTITY" ]]; then
    tmp="$(mktemp)"; chmod 600 "$tmp"
    printf '  %s·%s decrypting manifest -- TOUCH YOUR YUBIKEY\n' "$C_DIM" "$C_OFF"
    age -d -i "$WORK_REPOS_AGE_IDENTITY" -o "$tmp" "$WORK_REPOS_AGE" 2>/dev/null \
      && manifest="$tmp" || { rm -f "$tmp"; fail "could not decrypt manifest"; return 0; }
  fi
  [[ -n $manifest ]] || { skip "no work manifest"; return 0; }
  parse_work_manifest "$manifest"
  [[ -n $tmp ]] && rm -f "$tmp"

  # --- project-owned setup scripts ---------------------------------------
  # Each project ships its own idempotent setup script; this only runs them.
  # Anything that would name a project, a path or a hostname stays in the
  # manifest, so bootstrap.sh keeps no work detail of its own.
  local entry proj rel env_assigns script
  for entry in "${WORK_SETUPSCRIPTS[@]}"; do
    IFS='|' read -r proj rel env_assigns <<<"$entry"
    script="$WORK_ROOT/$proj/$rel"
    if [[ ! -x "$script" ]]; then
      skip "${rel##*/} not found or not executable in $proj"
      continue
    fi
    # Expand a leading ~ and any $HOME in each assignment, the way the root
    # directive does, so the manifest stays portable between machines. Built as
    # an array and passed to env rather than eval'd: the manifest is trusted,
    # but nothing here needs a shell to re-parse it.
    local -a envv=() assign
    for assign in $env_assigns; do
      assign="${assign//\$HOME/$HOME}"
      assign="${assign/=\~\//=$HOME/}"
      envv+=("$assign")
    done

    if acting "run ${rel##*/} from $proj"; then
      # stdin from /dev/null on purpose. A setup script that hits a missing
      # dependency may stop to ask about installing it, and with a terminal
      # attached that blocks the whole run forever with no output explaining
      # why. Closed stdin turns a prompt into an immediate EOF, so the script
      # either proceeds or fails and says so. Its dependencies are supposed to
      # be installed earlier in this run anyway -- see AUR_WORK -- and a prompt
      # means that did not happen, which is worth failing over rather than
      # waiting on.
      # Output is captured rather than discarded, and the tail is printed on
      # failure. Swallowing it meant a script that ran and failed looked the
      # same as one that never ran, with nothing to go on but "run it by hand".
      local out rc=0
      out="$( cd "$WORK_ROOT/$proj" && env "${envv[@]}" "$script" 2>&1 </dev/null )" || rc=$?
      if (( rc == 0 )); then
        changed "ran ${rel##*/}"
      else
        fail "${rel##*/} failed (exit $rc)"
        printf '%s\n' "$out" | tail -8 | sed 's/^/      /'
      fi
    fi
  done

  # --- web app launchers for internal URLs -------------------------------
  # Deliberately above the clone-root check: a launcher is just a .desktop
  # file and does not need the repositories to exist. Reuses the manifest
  # this step already decrypted rather than paying for a second YubiKey
  # touch in step_webapps, which only knows the public WEBAPPS list.
  if (( ${#WORK_WEBAPPS[@]} )); then
    if ! have omarchy; then
      skip "omarchy not available, so web apps were left out"
    elif ! enabled webapps; then
      skip "${#WORK_WEBAPPS[@]} web app(s) in the manifest (webapps module off)"
    else
      local spec
      for spec in "${WORK_WEBAPPS[@]}"; do
        install_webapp "$spec"
      done
    fi
  fi

  local root="$WORK_ROOT"
  [[ -d "$root" ]] || { skip "clone root not present yet"; return 0; }

  # --- docker -------------------------------------------------------------
  if have docker; then
    if [[ "$(systemctl is-enabled docker.service 2>/dev/null)" == "enabled" ]]; then
      ok "docker enabled"
    elif acting "enable docker.service"; then
      sudo systemctl enable --now docker.service; changed "docker enabled"
    fi
    if id -nG "$USER" | grep -qw docker; then
      ok "in the docker group"
    elif acting "add $USER to the docker group"; then
      sudo usermod -aG docker "$USER"
      note "Added to the docker group; log out and back in for it to take effect."
      changed "added to docker group"
    fi
  else
    fail "docker not installed"
  fi

  # --- locally built tools (e.g. the credential manager) ------------------
  # Built from a cloned repo so no pre-existing API token is needed -- the
  # chicken-and-egg of needing credentials to fetch the credential tool.
  local t
  for t in "${WORK_TOOLS[@]}"; do
    if have "$t"; then
      ok "$t installed"
    elif [[ ! -d "$root/$t" ]]; then
      skip "$t repo not cloned"
    elif ! have go; then
      fail "go not installed; cannot build $t"
    elif acting "build + install $t from source"; then
      (cd "$root/$t" && make install >/dev/null) && changed "$t installed" || fail "$t build failed"
    fi
  done

  # --- shared-library worktrees -------------------------------------------
  # Each consuming project pins its own version, so one checkout cannot serve
  # them all. The shared repo's own ./dev owns this; fall back to git worktree
  # directly when that script is absent.
  if [[ -n "$WORK_VLIB" && -d "$root/$WORK_VLIB" ]]; then
    local pair wt proj ref missing=()
    for pair in "${WORK_WORKTREES[@]}"; do
      wt="${pair%%|*}"; proj="${pair##*|}"
      [[ -f "$root/$proj/$WORK_PINFILE" ]] || continue
      [[ -d "$root/$wt" ]] || missing+=("$pair")
    done
    if (( ${#missing[@]} == 0 )); then
      ok "shared-library worktrees present"
    elif acting "create ${#missing[@]} worktree(s)"; then
      if [[ -x "$root/$WORK_VLIB/dev" ]]; then
        (cd "$root/$WORK_VLIB" && ./dev setup)
      else
        for pair in "${missing[@]}"; do
          wt="${pair%%|*}"; proj="${pair##*|}"; ref="$(<"$root/$proj/$WORK_PINFILE")"
          git -C "$root/$WORK_VLIB" worktree add "../$wt" "$ref" >/dev/null 2>&1 \
            && printf '    %s -> %s\n' "$wt" "$ref"
        done
        note "the shared repo has no ./dev script; created worktrees directly"
      fi
      changed "worktrees created"
    fi
  fi

  # --- per-project container home -----------------------------------------
  # Bind-mounted as /root inside each container. SSL certs are deliberately not
  # copied: the projects fetch and refresh their own at container start.
  local dh
  for proj in "${WORK_DEVHOMES[@]}"; do
    [[ -d "$root/$proj" ]] || continue
    dh="$root/$proj/.devhome"
    if [[ -d "$dh" ]]; then ok "$proj/.devhome present"; continue; fi
    if acting "create $proj/.devhome"; then
      mkdir -p "$dh"; touch "$dh/.env" "$dh/.zshrc"
      [[ -d "$HOME/.ssh" ]] && cp -R "$HOME/.ssh" "$dh/" 2>/dev/null
      [[ -d "$HOME/.aws" ]] && cp -R "$HOME/.aws" "$dh/" 2>/dev/null
      changed "created $proj/.devhome"
    fi
  done

  # --- per-project local settings -----------------------------------------
  local spec src dst
  for spec in "${WORK_SETTINGS[@]}"; do
    IFS='|' read -r proj src dst <<<"$spec"
    [[ -d "$root/$proj" ]] || continue
    if [[ -f "$root/$proj/$dst" ]]; then
      ok "$proj/$dst present"
    elif [[ -f "$root/$proj/$src" ]] && acting "create $proj/$dst"; then
      cp "$root/$proj/$src" "$root/$proj/$dst"; changed "created $proj/$dst"
    fi
  done

  # --- credentials gate ---------------------------------------------------
  # Everything above is mechanical. Everything below needs credentials, which
  # come from a loaded profile in the credential manager.
  if [[ -z "${AEGIS_LOADED_KEYS:-}" ]]; then
    note "No credential profile is loaded, so image builds and container startup were skipped.
     On a new machine:  $WORK_CREDTOOL setup
                        $WORK_CREDTOOL import bundle <file exported from your other machine>
     Then:              $WORK_CREDTOOL load <profile>   &&   ./bootstrap.sh"
    skip "no credential profile loaded -- stopping before builds"
    return 0
  fi
  ok "credential profile loaded"

  # --- images -------------------------------------------------------------
  local sub
  for spec in "${WORK_IMAGES[@]}"; do
    proj="${spec%%|*}"; sub="${spec##*|}"
    [[ -x "$root/$proj/dev" ]] || continue
    if docker image inspect "$proj" >/dev/null 2>&1; then
      ok "$proj image present"
    elif acting "build $proj image (several minutes, ~2.5GB)"; then
      (cd "$root/$proj" && ./dev "$sub") && changed "built $proj image" || fail "$proj image build failed"
    fi
  done

  # --- bring up the project that provides shared services -----------------
  for proj in "${WORK_SERVICES[@]}"; do
    [[ -x "$root/$proj/dev" ]] || continue
    if docker compose --file "$root/$proj/.devcontainer/docker-compose.yml" ps --status running -q "$proj" 2>/dev/null | grep -q .; then
      ok "$proj containers running"
    elif acting "start $proj containers and initialize"; then
      (cd "$root/$proj" && ./dev up -d && sleep 10 && ./dev initialize) \
        && changed "$proj up and initialized" || fail "$proj startup failed"
    fi
  done
}

step_nvim_sync() {
  (( NVIM_SYNC )) || enabled nvim_sync || return 0
  section "Neovim plugins"
  have nvim || { skip "nvim not installed"; return 0; }
  acting "sync plugins via lazy.nvim" || return 0
  # `restore` pins to lazy-lock.json. Do NOT use `sync`/`update` here: that
  # walks plugins forward off their pinned commits.
  nvim --headless "+Lazy! restore" +qa 2>/dev/null || true
  changed "Neovim plugins restored to lazy-lock.json"
}

usage() {
  sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'
  exit 0
}

main() {
  while (( $# )); do
    case "$1" in
      --dry-run)   DRY_RUN=1 ;;
      --nvim-sync) NVIM_SYNC=1 ;;
      --restore-host) RESTORE_HOST=1 ;;
      --reconfigure)  RECONFIGURE=1 ;;
      -h|--help)   usage ;;
      *) die "Unknown option: $1 (try --help)" ;;
    esac
    shift
  done

  (( DRY_RUN )) && printf '%s[dry run -- nothing will be modified]%s\n' "$C_DIM" "$C_OFF"

  step_preflight
  load_modules
  configure_modules

  section "Modules ($HOSTNAME_SHORT)"
  for k in "${MODULE_KEYS[@]}"; do
    if enabled "$k"; then ok "$k"; else skip "$k (disabled)"; fi
  done

  step_packages
  step_aur_packages
  step_dotfiles
  step_ssh_dir
  step_stow
  step_desktop_db
  step_nvim_default
  step_blesh
  step_herdr_navigation
  step_herdr_keys
  step_herdr_resize
  step_kernel_modules
  step_host_files
  step_services
  step_brave
  step_webapps
  step_own_plugins
  step_bar_disabled
  step_bar_settings
  step_idle_lock
  step_antivirus
  step_primary_paste
  step_airpods
  step_airdrop
  step_hyprmoncfg
  step_omasettings
  step_omastats
  step_keyboard_brightness
  step_storage_analyzer
  step_tuxedo_todo
  step_claude_desktop
  step_claude_plugins
  step_tailscale
  step_smb_shares
  step_nautilus_bookmarks
  step_rdp
  step_ssh_server
  step_yubikey_ssh
  step_ssh_agent
  step_work_repos
  step_work_setup
  step_nvim_sync

  section "Summary"
  if (( CHANGES == 0 )); then
    ok "everything already in place; nothing to do"
  else
    printf '  %s%d change(s)%s\n' "$C_CHANGE" "$CHANGES" "$C_OFF"
  fi
  if (( ${#NOTES[@]} )); then
    printf '\n%sNotes:%s\n' "$C_BOLD" "$C_OFF"
    for n in "${NOTES[@]}"; do printf '  - %s\n' "$n"; done
  fi
  printf '\n'
}

main "$@"
