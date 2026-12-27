#!/usr/bin/env python3
"""memlog.py <out.json>: sample compile jobs every second until killed; record peak memory per kind of job.

Kinds: clang C/C++/ObjC compile, clang module build, Swift interface (module) build, Swift source compile, other.
Also records the largest total memory of all jobs at once and of the build process itself.
"""
import json
import os
import signal
import sys
import time

out = sys.argv[1]
peak = {}          # kind -> {"max_mb", "count"}
seen = set()
total_peak = 0
xtool_peak = 0


def kind(args):
    exe = os.path.basename(args[0])
    a = " ".join(args)
    if exe.startswith("swift-frontend"):
        if "-compile-module-from-interface" in a:
            return "swift interface module"
        if "-emit-pcm" in a:
            return "clang module (for Swift)"
        if "-scan-dependencies" in a:
            return "swift dependency scan"
        return "swift compile"
    if exe.startswith("clang"):
        o = args[args.index("-o") + 1] if "-o" in args[:-1] else ""
        if "-emit-module" in args or o.endswith(".pcm"):
            return "clang module"
        return "clang compile"
    if exe == "xtool":
        return "xtool"
    return None


def save(*_):
    json.dump({"jobs": peak, "all_jobs_peak_mb": total_peak, "xtool_peak_mb": xtool_peak}, open(out, "w"), indent=1)
    sys.exit(0)


signal.signal(signal.SIGTERM, save)
signal.signal(signal.SIGINT, save)
while True:
    total = 0
    for pid in os.listdir("/proc"):
        if not pid.isdigit():
            continue
        try:
            args = open(f"/proc/{pid}/cmdline", "rb").read().split(b"\0")
            args = [x.decode(errors="replace") for x in args if x]
            if not args:
                continue
            k = kind(args)
            if not k:
                continue
            rss = next(int(l.split()[1]) // 1024 for l in open(f"/proc/{pid}/status") if l.startswith("VmRSS"))
        except (OSError, StopIteration, IndexError):
            continue
        if k == "xtool":
            xtool_peak = max(xtool_peak, rss)
            continue
        total += rss
        p = peak.setdefault(k, {"max_mb": 0, "count": 0})
        p["max_mb"] = max(p["max_mb"], rss)
        if pid not in seen:
            seen.add(pid)
            p["count"] += 1
    total_peak = max(total_peak, total)
    time.sleep(1)
