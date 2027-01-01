#!/usr/bin/env python3
"""mkidrom.py IN SERIAL OUT: a copy of the 256-byte ID ROM IN with the serial number SERIAL (decimal, below 2^32).

The ID ROM holds 128 bytes, one nibble a byte on bits 3:0, high nibble first. Bytes 14-17 are the serial number,
big-endian. The 32 big-endian longwords of the 128 bytes sum to 0; the last one is set again so they still do.
Bits 7:4 of every byte are kept. Load OUT from the OSD's ID ROM row or as boot1.rom.
Run with python3 -I; OUT must not exist."""
import os, struct, sys

SERIAL = 0x14
SUM = 0x7C


def unpack(rom):
    return bytearray((rom[2 * i] & 15) << 4 | rom[2 * i + 1] & 15 for i in range(128))


def pack(data, rom):
    out = bytearray(rom)
    for i, b in enumerate(data):
        out[2 * i] = rom[2 * i] & 0xF0 | b >> 4
        out[2 * i + 1] = rom[2 * i + 1] & 0xF0 | b & 15
    return bytes(out)


def total(data):
    return sum(struct.unpack(">32I", data)) & 0xFFFFFFFF


def main(argv):
    if len(argv) != 4 or not argv[2].isdigit() or int(argv[2]) >= 1 << 32:
        sys.exit(__doc__)
    src, serial, out = argv[1], int(argv[2]), argv[3]
    rom = open(src, "rb").read()
    if len(rom) != 256:
        sys.exit(f"{src}: {len(rom)} bytes, not 256")
    data = unpack(rom)
    if total(data):
        sys.exit(f"{src}: longwords sum to {total(data):08x}, not 0")
    data[SERIAL:SERIAL + 4] = struct.pack(">I", serial)
    data[SUM:SUM + 4] = b"\0\0\0\0"
    data[SUM:SUM + 4] = struct.pack(">I", -total(data) & 0xFFFFFFFF)
    assert total(data) == 0
    if os.path.exists(out):
        sys.exit("exists: " + out)
    with open(out, "xb") as f:
        f.write(pack(data, rom))


if __name__ == "__main__":
    main(sys.argv)
