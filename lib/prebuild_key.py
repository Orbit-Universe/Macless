#!/usr/bin/env python3
"""Decide whether a generated ios/ is still current, ignoring version-only changes.

usage: expo config --json --type prebuild | prebuild_key.py <project dir> <versions.json out>

Prints a hash of everything `expo prebuild` turns into ios/: the resolved config, package.json, dynamic config
files, and the icons, fonts and local plugins the config refers to. `version` and `ios.buildNumber` are left out
and written to <versions.json> instead; finalize_plist.py puts them in the built app.
"""
import hashlib
import json
import sys
from pathlib import Path

project = Path(sys.argv[1]).resolve()
# Config files may print to stdout; the config itself is the last line that is a JSON object.
config = json.loads([l for l in sys.stdin.read().splitlines() if l.startswith("{")][-1])
ios = config.get("ios") or {}

# The same defaults expo prebuild uses.
Path(sys.argv[2]).write_text(json.dumps({
    "version": ios.get("version") or config.get("version") or "1.0.0",
    "buildNumber": ios.get("buildNumber") or "1"}))

config.pop("_internal", None)
# A runtimeVersion policy (expo-updates) is computed from the version and written into ios/, so keep it then.
if not any(isinstance(c.get("runtimeVersion"), dict) for c in (config, ios)):
    config.pop("version", None)
    for k in ("version", "buildNumber"):
        ios.pop(k, None)

package = json.loads((project / "package.json").read_text(encoding="utf-8"))
for k in ("version", "scripts"):
    package.pop(k, None)

files = {p for n in ("app.config.js", "app.config.ts", "app.config.cjs", "app.config.mjs") if (p := project / n).is_file()}
CODE = (".js", ".cjs", ".mjs", ".ts")


def strings(v):
    if isinstance(v, str):
        yield v
    elif isinstance(v, (dict, list)):
        for x in (v.values() if isinstance(v, dict) else v):
            yield from strings(x)


for s in strings(config):
    if "/" not in s or "://" in s or len(s) > 500 or "\n" in s:
        continue
    p = (project / s).resolve()
    if project not in p.parents or "node_modules" in p.parts:
        continue
    if p.is_dir() and p.suffix:                       # e.g. assets/expo.icon
        files.update(f for f in p.rglob("*") if f.is_file())
        continue
    for c in [p, *(p.with_name(p.name + e) for e in CODE), *(p / f"index{e}" for e in CODE)]:
        if c.is_file():
            files.add(c)
            if c.suffix in CODE and c.parent != project:   # a local plugin and the helpers next to it
                files.update(f for f in c.parent.iterdir() if f.suffix in CODE and f.is_file())

h = hashlib.sha256(json.dumps([config, package], sort_keys=True).encode())
for f in sorted(files):
    h.update(f"\0{f.relative_to(project)}\0".encode() + hashlib.sha256(f.read_bytes()).digest())
print(h.hexdigest()[:16])
