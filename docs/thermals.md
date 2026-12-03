# Fan control and thermals

Hardware-specific notes for this desktop. Everything here was measured on the
machine, not taken from a datasheet. The laptop shares none of this — it has no
Super I/O and no CoolerControl; see [`laptop-thermals.md`](laptop-thermals.md).

The desktop was rebuilt in late 2026 (new board, CPU and RAM; the RTX 3070
carried over). The previous build's notes — ASRock Z390 / i9-9900K / nct6791 —
are in git history before 2026-12-03 and describe none of the current hardware.

## Hardware

| | |
|---|---|
| Board | ASUS TUF GAMING B850M-PLUS WIFI7 |
| CPU | AMD Ryzen 7 9800X3D (Zen 5), throttles at **95°C** Tctl |
| GPU | NVIDIA RTX 3070 (fans driven by the NVIDIA driver, not the board) |
| Super I/O | Nuvoton NCT6799 @ `0x290`, driver `nct6775` |

## The `nct6775` module

Without it there are **no fan or PWM hwmon entries** and CoolerControl has
nothing to drive. `/etc/modules-load.d/nct6775.conf` pins it (installed by
`bootstrap.sh`).

**The CoolerControl device UID survived the board swap.** The nct6791 and the
nct6799 hash to the same UID (`00a4da18…`), because it is derived from the
driver and platform path, not the chip. So the old `[device-settings]` block
applied cleanly to the new board's headers — but its curves pointed at the
departed Intel CPU, startup failed with `temp_source Device must currently be
present`, and `pwm1`–`pwm3` were left in manual mode at a fixed 60%. That was
the "fans audible for no reason" symptom after the rebuild. After any hardware
change, check `journalctl -u coolercontrold -b` for that error.

## Fan topology (measured 2026-12-03)

Driven one header at a time through CoolerControl's fixed-duty API while
watching every tach.

| Header | Fans | Max RPM | Floor |
|---|---|---|---|
| `fan1` | case fans (one PWM channel) | ~2030 | stops at 0% |
| `fan2` | CPU cooler fan (CPU_FAN) | ~1550 | **~380 RPM** at ≤25% duty |
| `fan5` | second CPU cooler fan (CPU_OPT) | ~1490 | tracks `fan2` |
| `fan3`, `fan4`, `fan7` | nothing connected | — | — |

`fan5` is RPM-only — CoolerControl lists it as uncontrollable. It follows
`fan2`'s PWM exactly (ASUS's CPU_OPT behaviour), so the `fan2` curve drives
both cooler fans.

### duty → RPM (`fan1` and `fan2` driven together)

| duty | fan1 (case) | fan2 (CPU) | fan5 (CPU_OPT) |
|---|---|---|---|
| 10% | 243 | 387 | 351 |
| 20% | 485 | 384 | 350 |
| 30% | 735 | 534 | 513 |
| 40% | 944 | 693 | 691 |
| 50% | 1169 | 873 | 854 |
| 60% | 1376 | 1008 | 980 |
| 70% | 1569 | 1141 | 1111 |
| 80% | 1737 | 1306 | 1237 |
| 100% | 2070 | 1555 | 1488 |

## Sensors

- **CPU:** `temp1` on the CPU device = **Tctl** (`k10temp`). Zen 5 has no Tctl
  offset, so this is the real die temperature and what the curves use.
- **GPU:** `GPU Temp` on the NVIDIA device.
- Ignore the nct6799's own `CPUTIN`, `AUXTIN*` and `PCH_*` readings — several are
  unwired (`AUXTIN1` reads 3°C, the `PCH_*` trio reads 0). Bind curves to the
  CPU and GPU devices only.

## Curves

| Profile | Fan | Source | Curve (°C → duty%) |
|---|---|---|---|
| CPU Cooler | fan2 (+fan5) | Tctl | 40→20, 60→25, 70→40, 80→60, 88→85, 92→100 |
| Case (CPU leg) | — | Tctl | 40→15, 60→20, 75→35, 85→60, 92→90 |
| Case (GPU leg) | — | GPU Temp | 40→15, 55→20, 65→35, 75→60, 83→100 |
| Case Mix | fan1 | `Max` of the two legs | — |

All use `Smooth (hysteresis+delay)` — deviance 3°C, response delay 8s. Zen 5
X3D parts spike Tctl hard on brief background bursts; without the delay the
fans would hunt up and down on every one.

The CPU cooler idles at its ~380 RPM floor (20% sits below the 25% threshold
where it starts responding), so there is nothing quieter to gain there.

### Idle result

| Fan | Before (stuck at 60%) | These curves |
|---|---|---|
| fan1 (case) | ~1370 | ~350 |
| fan2 / fan5 (CPU) | ~1000 | ~380 |

### Full-load check (2026-12-03)

16 busy-loop threads for 75s: Tctl reached **95°C within 15s and held there**
with `fan2` at 100% (~1530 RPM) and the case fans at 92%. Back to ~42°C and idle
speeds within 25s of the load stopping.

95°C under all-core load is the 9800X3D boosting until it hits its thermal limit
— by design it holds 95°C rather than running away — so the curves are not at
fault. It does mean **the cooler has no headroom left at full synthetic load**.
Gaming load is far lighter and is still unmeasured on this build; run
`thermal-log` during a session before trusting the curves there.

## CoolerControl daemon API

Useful for scripting profiles instead of clicking through the GUI.

```bash
curl -sS -X POST -u 'CCAdmin:coolAdmin' -c /tmp/cc.jar http://localhost:11987/login
curl -sS -b /tmp/cc.jar http://localhost:11987/devices
curl -sS -b /tmp/cc.jar http://localhost:11987/profiles
```

Endpoints: `/devices`, `/profiles`, `/functions`, `/status`, and
`PUT /devices/<uid>/settings/<channel>/profile` with `{"profile_uid": "..."}`.

Two traps:

- **UUIDs are client-supplied.** Posting `"uid": ""` creates an unusable record
  that the API then refuses to delete (405/500). Always send a real UUID.
- **`POST` returns 200 with an empty body**, not the created object. Re-`GET`
  the collection to confirm what landed.

### Editing `config.toml` by hand

`/etc/coolercontrol/config.toml` is root-owned and the daemon rewrites it at
runtime, so stop the service before editing or your changes are overwritten.

Be careful removing a `[[...]]` block: a naive regex once consumed the trailing
comment block **and the entire `[settings]` table**, and the daemon then failed
to start with `Error: Setting table not found in configuration file`. Prefer a
line-based edit that stops at the next line beginning with `[` or `#`, and diff
before applying.
