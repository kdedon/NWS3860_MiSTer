#!/usr/bin/env python3
"""mkdisk.py TAPE1 OUT: the disk that starts a 5.0.2U install on the NWS-3860, from the Basic Packages tape.

The tape's miniroot (file 0, after its 256 KB boot area) has no kernel for the 3800 series and only a stand-in
for mrx. Both come from the core package (file 2). Into partition 1 go the miniroot with /stand/unix (the dual
kernel without its symbols), /stand/mrx, /stand/boot (boot.dual), and a shell on the console at sysinit. The
disk gets a label (2099 cylinders, 17 heads, 76 sectors; / 102 cylinders, swap 104, /usr the rest) and the
dual boot blocks, in front of the disk and of partition 1. Run with python3 -I; OUT must not exist."""
import os, struct, subprocess, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import cpio
from miniufs import Mini

HEADS, SECTORS, CYLS = 17, 76, 2099
CYL = HEADS * SECTORS
ROOT, SWAP, TOTAL = 102 * CYL, 104 * CYL, CYLS * CYL
BSD, SONY = 0x82564557, 0x19880427          # label magics: the BSD disklabel at 64, Sony's table at 428


def tape_file(path, number):
    """The records of one file of a SIMH tape image."""
    out, n = [], 0
    with open(path, "rb") as f:
        while n <= number:
            h = f.read(4)
            if len(h) < 4:
                break
            size = struct.unpack("<I", h)[0]
            if size == 0:
                n += 1
                continue
            d = f.read((size & 0xFFFFFF) + (size & 1))
            f.read(4)
            if n == number:
                out.append(d)
    return b"".join(out)


def package_file(tape, number, name):
    """A file of the compressed cpio archive in a tape file."""
    d = subprocess.run(["gzip", "-dc"], input=tape_file(tape, number), stdout=subprocess.PIPE).stdout
    for nm, mode, size, data, ok, p in cpio.entries(d):
        if nm.endswith(name):
            assert ok, name + " is cut short"
            return data
    raise SystemExit("not in tape file %d: %s" % (number, name))


def strip(u):
    """The kernel without its symbol table."""
    sym = struct.unpack(">I", u[8:12])[0]
    return u[:8] + bytes(8) + u[16:sym]


def label(parts):
    """The disk label sector; its first 64 bytes are left for the boot block."""
    s = bytearray(512)
    struct.pack_into(">IHH16s", s, 64, BSD, 4, 0, b"hd1307")                     # SCSI disk
    struct.pack_into(">6I", s, 104, 512, SECTORS, HEADS, CYLS, CYL, TOTAL)
    struct.pack_into(">HH", s, 136, 3600, 1)                                       # rpm, interleave
    struct.pack_into(">IHHII", s, 196, BSD, 0, len(parts), 8192, 8192)
    for i, (off, size, bsize, fsize, typ) in enumerate(parts):
        struct.pack_into(">IIIBBH", s, 212 + 16 * i, size, off, fsize, typ, bsize // fsize, 16)
        struct.pack_into(">II", s, 448 + 8 * i, size, off)
    struct.pack_into(">5I", s, 428, SONY, SECTORS, HEADS, CYLS, 60)
    x = 0
    for (w,) in struct.iter_unpack(">H", s[64:212 + 16 * len(parts)]):
        x ^= w
    struct.pack_into(">H", s, 200, x)
    return s


def main(tape, out):
    m = Mini(tape_file(tape, 0)[262144:])
    m.write("/stand/boot", m.get("/stand/boot.dual"))
    for p in ("boot.single", "mdec/boot0.single", "mdec/boot00.single"):
        m.delete("/stand/" + p)
    m.write("/stand/unix", strip(package_file(tape, 2, "/stand/unix.dual")), 0o100755)
    if len(m.get("/stand/mrx")) < 1024:
        m.write("/stand/mrx", package_file(tape, 2, "/stand/mrx"))
    tab, sh = m.get("/etc/inittab"), b"mt::sysinit:/sbin/sh\n"
    assert tab.count(sh) == 1, "inittab"
    m.write("/etc/inittab", tab.replace(sh, b"mt::sysinit:/sbin/sh -i </dev/console >/dev/console 2>&1\n"))
    ok, free = m.totals()
    print("miniroot: %d blocks free" % free)
    usr = ROOT + SWAP
    rest = TOTAL - usr
    h, q = rest // 2, rest // 4
    parts = [(0, ROOT, 8192, 1024, 7), (ROOT, SWAP, 4096, 512, 1), (0, TOTAL, 4096, 512, 0), (usr, rest, 8192, 1024, 7),
             (usr, h, 8192, 1024, 0), (usr + h, h, 8192, 1024, 0), (usr + h, q, 8192, 1024, 0), (usr + h + q, q, 8192, 1024, 0)]
    s = label(parts)
    s[:64] = m.get("/stand/mdec/boot00.dual")[:64]
    boot = bytes(s) + m.get("/stand/mdec/boot0.dual").ljust(7680, b"\0")
    m.d[:8192] = boot               # the monitor reads the boot block of the partition it boots
    with open(out, "xb") as f:
        f.write(boot)
        f.seek(ROOT * 512)
        f.write(m.d)
        f.truncate(TOTAL * 512)
    print(out, "%d bytes" % (TOTAL * 512))


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    main(*sys.argv[1:])
