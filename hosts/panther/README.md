# panther

Framework Laptop 13 (Intel Core Ultra Series 3). Root-owned files that cannot
be stowed, installed by `bootstrap.sh` via `HOST_FILES`.

## `etc/systemd/logind.conf.d/30-lid-external-power.conf`

Sets `HandleLidSwitchExternalPower=ignore` so losing the external display in
clamshell mode does not suspend the machine while it is on AC. See the comments
in the file for why the default does the wrong thing here.

Unlike the CoolerControl config under `hosts/omarchy/`, this one carries no
hardware-derived identifiers and would be safe on any laptop; it lives here
because the desktop has no lid.

## Suspend-then-hibernate on lid close

`etc/systemd/logind.conf.d/40-lid-suspend-then-hibernate.conf` sets
`HandleLidSwitch=suspend-then-hibernate`, and
`etc/systemd/sleep.conf.d/30-suspend-then-hibernate.conf` sets
`HibernateDelaySec=6h` with `HibernateOnACPower=no`. Closing the lid on battery
suspends as before; if it stays shut for 6 hours the machine wakes and
hibernates. On AC nothing changes (the lid is ignored, and the countdown only
runs on battery). The menu's Suspend entry is plain `systemctl suspend` and
never hibernates.

logind reads its config only at start or on reload, so `step_host_files`
reloads `systemd-logind` (a reload, not a restart, which would end the session)
after installing a logind drop-in. The sleep setting is read at each suspend.
