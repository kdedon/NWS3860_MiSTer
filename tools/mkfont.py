#!/usr/bin/env python3
"""Make a stand-in for the NWB-512 font ROM from the NWS-3260's.

Both hold the same 8192 characters in the same order. The NWS-3260 keeps a
24-dot and a 16-dot glyph in each 128-byte cell; the NWB-512 has 32 bytes of
16 x 16 dots per character.

usage: mkfont.py <directory with 051_aa.ic109 and 052_aa.ic110> <output>
"""
import sys

src, out = sys.argv[1:]
even = open(src + "/051_aa.ic109", "rb").read()
odd = open(src + "/052_aa.ic110", "rb").read()
assert len(even) == len(odd) == 0x80000

font = bytearray()
for cell in range(8192):
    base = cell * 64 + 48
    for row in range(8):
        for chip in (even, odd):
            font += chip[base + 2 * row:base + 2 * row + 2]
assert len(font) == 0x40000
open(out, "wb").write(font)
