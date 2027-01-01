#!/usr/bin/env python3
"""mktape.py SIZE_MB OUT: a blank SIMH .tap of SIZE_MB megabytes for the core's tape drive (OSD SCSI 5 tape).

The image is end-of-data markers (FFFFFFFF) throughout, so SIMH and the drive read it as blank tape from any
point. The drive writes in place and never grows the image: SIZE_MB is the tape's capacity (a QIC-150 cartridge
holds 150). Run with python3 -I; OUT must not exist."""
import os, sys

CHUNK = 1 << 20


def main(argv):
    if len(argv) != 3 or not argv[1].isdigit() or not 1 <= int(argv[1]) <= 4095:
        sys.exit(__doc__)
    size, out = int(argv[1]), argv[2]
    if os.path.exists(out):
        sys.exit("exists: " + out)
    with open(out, "xb") as f:
        for _ in range(size):
            f.write(b"\xff" * CHUNK)
    print("%s: %d MB blank tape" % (out, size))


if __name__ == "__main__":
    main(sys.argv)
