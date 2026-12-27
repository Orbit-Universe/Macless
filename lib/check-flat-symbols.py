#!/usr/bin/env python3
"""check-flat-symbols.py <App.app>: every symbol left to be looked up at launch must exist in the bundle.

Binaries linked with `-undefined dynamic_lookup` (ExpoModulesJSI does this for Hermes/JSI) link fine with
symbols missing; dyld then aborts the app at launch ("symbol not found in flat namespace").
"""
import os, subprocess, sys

app = sys.argv[1]

def nm(*args):
    return subprocess.run(["llvm-nm", *args], check=True, capture_output=True, text=True).stdout.splitlines()

def is_macho(path):
    with open(path, "rb") as f:
        return f.read(4) in (b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe")

exported, needed = set(), {}
for root, _, files in os.walk(app):
    for name in files:
        path = os.path.join(root, name)
        if os.path.islink(path) or not is_macho(path):
            continue
        exported.update(l.split()[-1] for l in nm("-gU", path) if l.strip() and not l.endswith(":"))
        for l in nm("-m", "-u", path):
            if "(dynamically looked up)" in l and " weak " not in l:
                needed.setdefault(l.split(" (dynamically")[0].split()[-1], os.path.relpath(path, app))

missing = {s: b for s, b in needed.items() if s not in exported}
for sym, binary in sorted(missing.items()):
    print(f"{binary}: {sym} is in no bundled binary; the app would crash at launch", file=sys.stderr)
print(f"{len(needed)} launch-time symbols checked, {len(missing)} missing", file=sys.stderr)
sys.exit(1 if missing else 0)
