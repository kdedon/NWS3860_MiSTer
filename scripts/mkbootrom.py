#!/usr/bin/env python3
"""Make the NWS-3860's boot files, boot0-3.rom, from ROM dumps.

  mkbootrom.py SOURCE... [-o DIR]

Each source is a zip file, a directory or a single ROM; files are known by
their contents. The files go in DIR, by default the current directory:

  boot0.rom  monitor EPROM, 64 KB
  boot1.rom  ID ROM, 256 bytes
  boot2.rom  NWB-512 kanji ROM, 256 KB. In its place the NWS-1580's, which
             has the same layout, or one made from the NWS-3260's. Not
             written if none is found: the serial console works without it,
             the NWB-512 shows no text.
  boot3.rom  NWB-225A font ROM, 1 MB, not written if not found: a stand-in
             made from the NWS-3260's, as the board's own is not known
"""
import argparse, hashlib, sys, zipfile, zlib
from pathlib import Path

ROMS = {  # name: size, CRC32, SHA1
    "mpu_10__ver.1.6__1990_sony.ic159": (0x10000, 0x542E21B8, "631dca1f3446761973073f5c32c1a0aeba538c2c"),
    "idrom.bin": (0x100, 0xA2B9E968, "09c7d253c7ed0b368c49f4b60bfe5ca76acd7cc3"),
    "hn62301ap-aa1.ic128": (0x20000, 0x3EAA0DBC, "9c4e66cc122fd60963f51649c945cdfc39f230eb"),   # D15-D8
    "hn62301ap-aa2.ic127": (0x20000, 0xB8705AF7, "915333f082ecbfee512f1166fc38d9dd29dcaf26"),   # D7-D0
    "aa1.ic14": (0x20000, 0xDB274954, "4bc9b8a862ce9bdbf43c70f84921253876e21e58"),              # NWS-1580, D15-D8
    "aa2.ic15": (0x20000, 0x0D7686C7, "b0be18166b4690518e6a11ea194cc1c7a1ea6347"),              # D7-D0
    "051_aa.ic109": (0x80000, 0x1411CBCB, "793394cd3919034f85bfb015d6d3c504f83b6626"),          # NWS-3260, D31-D16
    "052_aa.ic110": (0x80000, 0xDF0F39DA, "076881da022a3fe6731de0ead217285293c25dc7"),          # D15-D0
}
EPROM, IDROM, KANJI_HI, KANJI_LO, K1580_HI, K1580_LO, FONT_EVEN, FONT_ODD = ROMS
# The same characters, put into this layout from the NWS-3260's font ROMs.
STAND_IN = "NWS-3260 stand-in"
KNOWN = dict(ROMS, **{STAND_IN: (0x40000, 0xB6330573, "915c69077fe3031d2d371e03deeac2a128212059")})


def files(src):
    """name and contents of every file of a source that has a known size"""
    sizes = {k[0] for k in KNOWN.values()}
    if not src.exists():
        sys.exit(f"{src}: not found")
    if src.is_file() and zipfile.is_zipfile(src):
        with zipfile.ZipFile(src) as z:
            return [(i.filename, z.read(i)) for i in z.infolist() if i.file_size in sizes]
    paths = sorted(src.iterdir()) if src.is_dir() else [src]
    return [(str(p), p.read_bytes()) for p in paths if p.is_file() and p.stat().st_size in sizes]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("source", type=Path, nargs="+")
    ap.add_argument("-o", "--output", type=Path, default=Path("."), help="directory for boot0-3.rom")
    a = ap.parse_args()

    got, bad = {}, []
    for name, data in (f for s in a.source for f in files(s)):
        crc, sha = zlib.crc32(data), hashlib.sha1(data).hexdigest()
        for rom, want in KNOWN.items():
            if (len(data), crc, sha) == want:
                got[rom] = data
                break
        else:
            bad.append(f"  {name}: {len(data)} bytes, CRC {crc:08x} unknown")

    def need(rom):
        if rom not in got:
            size, crc, sha = KNOWN[rom]
            sys.exit("\n".join([f"missing {rom}: {size} bytes, CRC {crc:08x}, SHA1 {sha}"] + bad))
        print(f"{rom:33} {len(got[rom]):6} bytes, CRC {KNOWN[rom][1]:08x} and SHA1 match")
        return got[rom]

    boot = {0: need(EPROM), 1: need(IDROM)}
    if KANJI_HI in got or KANJI_LO in got:
        boot[2] = b"".join(bytes(p) for p in zip(need(KANJI_HI), need(KANJI_LO)))
    elif K1580_HI in got or K1580_LO in got:
        boot[2] = b"".join(bytes(p) for p in zip(need(K1580_HI), need(K1580_LO)))
        print("NOTICE: this is the NWS-1580's kanji ROM, not the NWB-512's. Some glyphs may differ.\n"
              f"        For the original add {KANJI_HI} and {KANJI_LO}.")
    elif STAND_IN in got:
        boot[2] = need(STAND_IN)
        print("NOTICE: this is not the NWB-512's kanji ROM but a stand-in made from the NWS-3260's. Glyphs may differ.\n"
              f"        For the original add {KANJI_HI} and {KANJI_LO}.")
    else:
        print("\n".join(["NOTICE: no kanji ROM. Use the serial console: the NWB-512 will show no text.",
                         f"        It is {KANJI_HI} and {KANJI_LO}."] + bad))
    if FONT_EVEN in got and FONT_ODD in got:
        fonts = bytearray(0x100000)
        for i, rom in enumerate((need(FONT_EVEN), need(FONT_ODD))):     # 16-bit words in turn
            fonts[2 * i::4], fonts[2 * i + 1::4] = rom[0::2], rom[1::2]
        boot[3] = bytes(fonts)
    else:
        print(f"NOTICE: no fonts for the NWB-225A: it will show no text. They are {FONT_EVEN} and {FONT_ODD}.")
    a.output.mkdir(parents=True, exist_ok=True)
    for n, data in boot.items():
        path = a.output / f"boot{n}.rom"
        path.write_bytes(data)
        print(f"{path}: {len(data)} bytes, CRC {zlib.crc32(data):08x}")
    for n in sorted({2, 3} - boot.keys()):
        if (a.output / f"boot{n}.rom").exists():
            print(f"NOTICE: {a.output / f'boot{n}.rom'} is from before and was left as it is.")


if __name__ == "__main__":
    main()
