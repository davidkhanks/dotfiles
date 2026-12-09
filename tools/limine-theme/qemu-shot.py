#!/usr/bin/env python3
"""Boot Limine in QEMU/OVMF from a scratch ESP and screenshot the menu.

Nothing here touches the real ESP. The ESP is a plain directory handed to
QEMU as a virtual FAT drive (`-drive file=fat:...`), so no image, no loop
device and no root are needed.

    qemu-shot.py --esp DIR --out PREFIX [--keys "down down ret"] [--wait 3]

DIR must hold EFI/BOOT/BOOTX64.EFI and limine.conf (plus whatever the config
loads). Writes PREFIX-0.png before any key is sent, then PREFIX-1.png ... one
per key group in --keys (groups separated by commas; "-" waits without a key).
"""
import argparse
import os
import shutil
import socket
import subprocess
import tempfile
import time

OVMF_CODE = "/usr/share/edk2/x64/OVMF_CODE.4m.fd"
OVMF_VARS = "/usr/share/edk2/x64/OVMF_VARS.4m.fd"


def monitor(sock_path, cmd):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.connect(sock_path)
    s.settimeout(2)
    try:
        s.recv(4096)  # banner
    except socket.timeout:
        pass
    s.sendall((cmd + "\n").encode())
    time.sleep(0.3)
    try:
        s.recv(65536)
    except socket.timeout:
        pass
    s.close()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--esp", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--keys", default="")
    ap.add_argument("--wait", type=float, default=4.0,
                    help="seconds after power-on before the first screenshot")
    ap.add_argument("--res", default="1920x1080")
    args = ap.parse_args()

    xres, yres = args.res.split("x")
    tmp = tempfile.mkdtemp(prefix="limine-qemu-")
    vars_copy = os.path.join(tmp, "vars.fd")
    shutil.copy(OVMF_VARS, vars_copy)
    mon = os.path.join(tmp, "mon.sock")

    cmd = [
        "qemu-system-x86_64", "-machine", "q35", "-m", os.environ.get("QEMU_MEM", "512"),
        "-drive", f"if=pflash,format=raw,readonly=on,file={OVMF_CODE}",
        "-drive", f"if=pflash,format=raw,file={vars_copy}",
        "-drive", f"file=fat:{os.path.abspath(args.esp)},format=raw,if=none,id=esp,readonly=on",
        "-device", "virtio-blk-pci,drive=esp,bootindex=0",
        "-vga", "none", "-device", f"VGA,edid=on,xres={xres},yres={yres},vgamem_mb=64",
        "-display", "none", "-net", "none",
        "-monitor", f"unix:{mon},server,nowait",
    ]
    if os.access("/dev/kvm", os.R_OK | os.W_OK):
        cmd[1:1] = ["-enable-kvm", "-cpu", "host"]
    proc = subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    try:
        for _ in range(50):
            if os.path.exists(mon):
                break
            time.sleep(0.1)
        time.sleep(args.wait)
        shots = []
        def shot(n):
            path = f"{args.out}-{n}.png"
            monitor(mon, f"screendump {path} -f png")
            shots.append(path)
        shot(0)
        groups = [g.split() for g in args.keys.split(",")] if args.keys else []
        for i, group in enumerate(groups, 1):
            for k in group:
                if k != "-":
                    monitor(mon, f"sendkey {k}")
                    time.sleep(0.25)
            time.sleep(1.0)
            shot(i)
        time.sleep(0.5)
        for p in shots:
            print(p if os.path.exists(p) else f"MISSING {p}")
    finally:
        proc.kill()
        err = proc.stderr.read().decode(errors="replace").strip()
        if err:
            print("qemu:", err[:500])
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    main()
