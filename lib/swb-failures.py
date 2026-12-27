#!/usr/bin/env python3
"""swb-failures.py <xtool --verbose log> — print each failed SwiftBuild task with its output.

`xtool dev build --verbose` dumps SwiftBuild's message stream; the plain output only says
"Build failed". This digs out the failing tasks' command, output and diagnostics.
"""
import re
import sys

log = open(sys.argv[1], errors="replace").read().replace("\x1b[2K", "\n")
STR = r'"((?:[^"\\]|\\.)*)"'

def unescape(s):
    return s.encode("latin-1", "backslashreplace").decode("unicode_escape", "replace")

failed = re.findall(r"TaskCompleteInfo\(taskID: (\d+), taskSignature: " + STR +
                    r", result: SwiftBuild\.SwiftBuildMessage\.TaskCompleteInfo\.Result\.failed", log)
if not failed:
    print("no failed tasks")
for tid, sig in failed[:int(sys.argv[2]) if len(sys.argv) > 2 else 5]:
    print(f"\n=== task {tid}: {unescape(sig)[:400]}")
    m = re.search(r"TaskStartedInfo\(taskID: %s, .*?commandLineDisplayString: Optional\(%s\)" % (tid, STR), log)
    if m:
        print("--- command:\n" + unescape(m.group(1))[:2000])
    out = "".join(unescape(o) for o in re.findall(r"TaskOutputInfo\(taskID: %s, data: %s" % (tid, STR), log))
    if out:
        print("--- output:\n" + out[-4000:])
    for d in re.findall(r"TaskDiagnosticInfo\(taskID: %s, .*?message: %s" % (tid, STR), log)[:15]:
        print("--- diag: " + unescape(d)[:800])
