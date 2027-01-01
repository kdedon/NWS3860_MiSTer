#!/usr/bin/env python3
"""Check the fplat windows (bench output on stdin) against the R3010 timing.

Prints one PASS or FAIL line. The second pass of fplat is the last 50
windows; pairs run an operation 4 and 12 times.
"""
import re
import sys

# name, R3010 cycles per operation (compare: compare, BC1T, NOP)
PAIRS = [("mov.d", 1), ("abs.d", 1), ("neg.d", 1), ("add.s", 2), ("add.d", 2), ("sub.d", 2),
         ("mul.s", 4), ("mul.d", 5), ("div.s", 12), ("div.d", 19),
         ("cvt.d.s+cvt.s.d", 3), ("cvt.s.d+mov.d", 3), ("cvt.w.s+cvt.s.w", 5),
         ("cvt.s.w+mov.s", 4), ("cvt.w.d+cvt.d.w", 5), ("cvt.d.w+mov.s", 4),
         ("c.lt.d+bc1t+nop", 3)]

text = sys.stdin.read()
w = [int(c) for c in re.findall(r"^window \d+: (\d+) cycles", text, re.M)]
if "PASS fplat" not in text or len(w) < 101:
    print("FAIL fplat latency: test did not pass")
    sys.exit(1)
w = w[-50:]
got, bad = [], []


def check(name, value, want):
    got.append(f"{name}={value:g}")
    if value != want:
        bad.append(f"{name} {value:g} want {want}")


for i, (name, want) in enumerate(PAIRS):
    check(name, (w[2 * i + 1] - w[2 * i]) / 8, want)
check("div.d+2add-6add", w[35] - w[34], 0)       # adds hide under a divide
check("mul.d+add", w[37] - w[36], 0)             # an add hides under a multiply
check("div.d+1mul-3mul", w[39] - w[38], 0)       # multiplies hide under a divide
check("div.d,div.d", w[41] - w[40], 19)          # a second divide waits
check("mul.d,mul.d", w[42] - w[36], 5)           # a second multiply waits
check("add.d stall mode", (w[45] - w[44]) / 8, 3)
check("add.d", (w[48] - w[47]) / 8, 2)
if bad:
    print("FAIL fplat latency: " + ", ".join(bad))
    sys.exit(1)
print("PASS fplat latency " + " ".join(got))
