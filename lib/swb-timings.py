#!/usr/bin/env python3
"""swb-timings.py <xtool --verbose log> — wall-clock time per SwiftBuild task kind, and the slowest tasks."""
import re
import sys
from collections import defaultdict

log = open(sys.argv[1], errors="replace").read()
STR = r'"((?:[^"\\]|\\.)*)"'
started = {}
for tid, rule in re.findall(r"TaskStartedInfo\(taskID: (\d+), .*?ruleInfo: " + STR, log):
    started[tid] = rule.encode("latin-1", "backslashreplace").decode("unicode_escape", "replace")
done = re.findall(r"TaskCompleteInfo\(taskID: (\d+), .*?wcStartTime: (\d+), wcDuration: (\d+)", log)

by_kind = defaultdict(lambda: [0, 0])
tasks = []
first = last = None
for tid, start, dur in done:
    rule = started.get(tid, "?")
    start, dur = int(start), int(dur)
    first = start if first is None else min(first, start)
    last = start + dur if last is None else max(last, start + dur)
    kind = rule.split(" ")[0]
    by_kind[kind][0] += 1
    by_kind[kind][1] += dur
    tasks.append((dur, rule))

print(f"wall clock, first task start to last task end: {(last - first) / 1e6:.0f} s" if first else "no timed tasks")
print("\nkind                                 tasks   summed time")
for kind, (n, d) in sorted(by_kind.items(), key=lambda kv: -kv[1][1])[:15]:
    print(f"{kind:36} {n:5}   {d / 1e6:8.1f} s")
print("\nslowest tasks:")
for dur, rule in sorted(tasks, reverse=True)[:12]:
    name = re.sub(r"/\S+/", "", rule)[:110]
    print(f"{dur / 1e6:8.1f} s  {name}")
