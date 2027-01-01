#!/usr/bin/env python3
"""usage: ppm2png.py in.ppm out.png (8-bit binary PPM)"""
import struct, sys, zlib

data = open(sys.argv[1], "rb").read()
magic, size, top, pix = data.split(b"\n", 3)
w, h = map(int, size.split())
assert magic == b"P6" and len(pix) == w * h * 3


def chunk(tag, body):
    return struct.pack(">I", len(body)) + tag + body + struct.pack(">I", zlib.crc32(tag + body))


rows = b"".join(b"\0" + pix[y * w * 3:(y + 1) * w * 3] for y in range(h))
open(sys.argv[2], "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
                              + chunk(b"IDAT", zlib.compress(rows, 9)) + chunk(b"IEND", b""))
