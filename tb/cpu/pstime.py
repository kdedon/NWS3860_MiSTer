#!/usr/bin/env python3
"""Check the pstime windows (bench output on stdin): cycles per store item.

usage: pstime.py [--inval]   (--inval: partial stores invalidate, R2000)
"""
import re
import sys

inval = "--inval" in sys.argv[1:]
# name, item cycles (store + 7 NOPs), merge mode / invalidate mode
ITEMS = [("sb hit", 9, 8), ("sh hit", 9, 8), ("swl hit", 9, 8), ("swr hit", 9, 8),
         ("sw hit", 8, 8), ("sb miss", 9, 8), ("sb uncached", 8, 8)]
text = sys.stdin.read()
w = [int(c) for c in re.findall(r"^window \d+: (\d+) cycles", text, re.M)]
n = 2 * len(ITEMS)
if "PASS pstime" not in text or len(w) < 2 * n + 3:
    print("FAIL pstime: test did not pass")
    sys.exit(1)
w = w[-n - 1:-1]
got, bad = [], []
for i, (name, merge, inv) in enumerate(ITEMS):
    v = (w[2 * i + 1] - w[2 * i]) / 8
    want = inv if inval else merge
    got.append(f"{name}={v:g}")
    if v != want:
        bad.append(f"{name} {v:g} want {want}")
mode = "invalidate" if inval else "merge"
if bad:
    print(f"FAIL pstime {mode}: " + ", ".join(bad))
    sys.exit(1)
print(f"PASS pstime {mode} " + " ".join(got))
