#!/usr/bin/env python3
"""Add or remove "(PS5 Pro)" twins of the KytyPS5-Native shortcuts in Steam's shortcuts.vdf.

A twin is a copy of a Kyty shortcut (Exe is the KytyPS5-Native AppImage) named "<name> (PS5 Pro)" whose launch
options end in --ps5-pro=<PSSR upscaler>: the toolkit fork's kytyps5-run.sh then starts the game with Kyty's
experimental PS5 Pro mode (--trinity). Its artwork (config/grid/<appid>*) is copied from the original.

With --emu, a game whose param.json lacks the PS5 Pro bit (attribute3 bit 22) gets no twin: Kyty would run it as on
a PS5 anyway. A game whose param.json cannot be read gets one, with a note.

Steam must not be running: it writes shortcuts.vdf from memory when it exits.

  kyty-pro-shortcuts.py --vdf <shortcuts.vdf> [--emu <kyty_emulator>] [--pssr Linear|DLSS|FSR] [--dry-run]
  kyty-pro-shortcuts.py --vdf <shortcuts.vdf> --remove
"""
import argparse
import binascii
import json
import os
import re
import shutil
import struct
import subprocess
import sys

SUFFIX = " (PS5 Pro)"
PRO_ARG = "--ps5-pro"


# --- binary VDF ---------------------------------------------------------------------------------------------------
def _cstr(data, i):
    j = data.index(b"\x00", i)
    return data[i:j].decode("utf-8", "surrogateescape"), j + 1


def parse(data, i=0):
    out = []  # ordered (key, value) pairs; maps are lists, ints are ('int', n)
    while True:
        t = data[i]
        i += 1
        if t == 0x08:
            return out, i
        key, i = _cstr(data, i)
        if t == 0x00:
            val, i = parse(data, i)
        elif t == 0x01:
            val, i = _cstr(data, i)
        elif t == 0x02:
            val = ("int", struct.unpack_from("<i", data, i)[0])
            i += 4
        else:
            raise ValueError("unsupported VDF type 0x%02x at %d" % (t, i - 1))
        out.append((key, val))


def dump(pairs):
    b = bytearray()
    for key, val in pairs:
        k = key.encode("utf-8", "surrogateescape") + b"\x00"
        if isinstance(val, list):
            b += b"\x00" + k + dump(val)
        elif isinstance(val, tuple):
            b += b"\x02" + k + struct.pack("<i", val[1])
        else:
            b += b"\x01" + k + val.encode("utf-8", "surrogateescape") + b"\x00"
    return bytes(b + b"\x08")


def get(entry, name, default=None):
    for k, v in entry:
        if k.lower() == name.lower():
            return v
    return default


def put(entry, name, value):
    for n, (k, _) in enumerate(entry):
        if k.lower() == name.lower():
            entry[n] = (k, value)
            return
    entry.append((name, value))


# --- helpers ------------------------------------------------------------------------------------------------------
def is_kyty(entry):
    return "kytyps5" in (get(entry, "Exe", "") + get(entry, "LaunchOptions", "")).lower()


def is_pro(entry):
    return PRO_ARG in get(entry, "LaunchOptions", "") or get(entry, "AppName", "").endswith(SUFFIX)


def appid_of(exe, name):
    return (binascii.crc32((exe + name).encode("utf-8")) & 0xFFFFFFFF) | 0x80000000


def signed(u):
    return u - (1 << 32) if u >= 1 << 31 else u


def game_path(opts):
    m = re.search(r'"([^"]+)"', opts.split("%command%", 1)[-1])
    return m.group(1) if m else None


def pro_capable(emu, game):
    """True / False from the game's param.json, None when it cannot be read."""
    try:
        if os.path.isdir(game):
            with open(os.path.join(game, "sce_sys", "param.json"), encoding="utf-8") as f:
                param = json.load(f)
        else:
            r = subprocess.run([emu, "--zar-cat", game, "sce_sys/param.json"], capture_output=True, timeout=600)
            param = json.loads(r.stdout)
        return (int(param.get("attribute3", 0)) >> 22) & 1 == 1
    except Exception:
        return None


def copy_art(grid, old, new):
    if not os.path.isdir(grid):
        return 0
    n = 0
    for f in os.listdir(grid):
        m = re.match(r"^%d(p|_hero|_logo|_icon)?(\.\w+)$" % old, f)
        if m:
            shutil.copy2(os.path.join(grid, f), os.path.join(grid, "%d%s%s" % (new, m.group(1) or "", m.group(2))))
            n += 1
    return n


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--vdf", required=True)
    ap.add_argument("--emu", help="kyty_emulator, to skip games without the PS5 Pro bit")
    ap.add_argument("--pssr", default="Linear", choices=["Linear", "DLSS", "FSR"])
    ap.add_argument("--remove", action="store_true", help="remove the (PS5 Pro) twins instead")
    ap.add_argument("--dry-run", action="store_true")
    a = ap.parse_args()

    with open(a.vdf, "rb") as f:
        data = f.read()
    root, _ = parse(data)
    shortcuts = get(root, "shortcuts")
    if shortcuts is None:
        sys.exit("no 'shortcuts' map in %s" % a.vdf)
    entries = [v for _, v in shortcuts]
    grid = os.path.join(os.path.dirname(a.vdf), "grid")

    changed = 0
    if a.remove:
        keep = []
        for e in entries:
            if is_kyty(e) and is_pro(e):
                print("remove: %s" % get(e, "AppName", "?"))
                changed += 1
                if not a.dry_run and os.path.isdir(grid):
                    u = get(e, "appid", ("int", 0))[1] & 0xFFFFFFFF
                    for f in os.listdir(grid):
                        if re.match(r"^%d(p|_hero|_logo|_icon)?\.\w+$" % u, f):
                            os.remove(os.path.join(grid, f))
            else:
                keep.append(e)
        entries = keep
    else:
        names = {get(e, "AppName", "") for e in entries}
        for e in list(entries):
            if not is_kyty(e) or is_pro(e):
                continue
            name = get(e, "AppName", "")
            twin_name = (name[: -len(" (PS5)")] if name.endswith(" (PS5)") else name) + SUFFIX
            if twin_name in names:
                print("exists: %s" % twin_name)
                continue
            opts = get(e, "LaunchOptions", "")
            game = game_path(opts)
            if a.emu and game:
                cap = pro_capable(a.emu, game)
                if cap is False:
                    print("skip (no PS5 Pro support in param.json): %s" % name)
                    continue
                if cap is None:
                    print("note: could not read %s's param.json; adding the twin anyway" % name)
            exe = get(e, "Exe", "")
            twin = [(k, (list(v) if isinstance(v, list) else v)) for k, v in e]
            new = appid_of(exe, twin_name)
            put(twin, "AppName", twin_name)
            put(twin, "appid", ("int", signed(new)))
            put(twin, "LaunchOptions", (opts + " %s=%s" % (PRO_ARG, a.pssr)).strip())
            put(twin, "LastPlayTime", ("int", 0))
            entries.append(twin)
            names.add(twin_name)
            changed += 1
            old = get(e, "appid", ("int", 0))[1] & 0xFFFFFFFF
            art = 0 if a.dry_run else copy_art(grid, old, new)
            print("add: %s (PSSR %s, %d artwork files)" % (twin_name, a.pssr, art))

    if not changed:
        print("nothing to change")
        return
    if a.dry_run:
        print("dry run: %s not written" % a.vdf)
        return
    out = [(k, v) if k.lower() != "shortcuts" else (k, [(str(n), e) for n, e in enumerate(entries)]) for k, v in root]
    bak = a.vdf + ".bak-ps5pro"
    shutil.copy2(a.vdf, bak)
    tmp = a.vdf + ".tmp"
    with open(tmp, "wb") as f:
        f.write(dump(out))
    os.replace(tmp, a.vdf)
    print("written: %s (backup %s)" % (a.vdf, bak))


if __name__ == "__main__":
    main()
