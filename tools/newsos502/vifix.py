"""vifix.py vi.cut out : rebuild the lost section headers 2-18 of 5.0.2's vi from its dynamic table, symbols and
the layout of ctags (same link); keep the candidate whose SysV sum is the pkgmap's 37351."""
import struct, sys
d = open(sys.argv[1], 'rb').read(); SIZE, SUM = 258952, 37351
SHOFF = 258192
def ssum(b):
    s = sum(b); s = (s & 0xffff) + (s >> 16); return (s & 0xffff) + (s >> 16)
def r16(x): return (x + 15) & ~15
names = {n: i for i, n in []}
strtab = d[0x3f000:0x3f088]
def nm(s): return strtab.index(b'\0' + s.encode() + b'\0') + 1
TXT, DAT = 0x400000, 0x100c0000 - 0x3b000
def sec(name, typ, flags, addr, off, size, link=0, info=0, align=0x10, ent=0):
    return struct.pack('>10I', nm(name), typ, flags, addr, off, size, link, info, align, ent)
hits = []
for ist in (0x43a6b0, 0x43a6c0):
    for isz in (0x10, 0x20, 0x30):
        if not ist <= 0x43a6d0 < ist + isz: continue
        for sb_end in range(0x100c41a0, 0x100c5691, 0x10):
            S = [sec('.reginfo', 0x70000006, 2, 0x400120, 0x120, 0x18, ent=0x18),
                 sec('.dynamic', 6, 2, 0x400140, 0x140, 0xf0, link=7),
                 sec('.liblist', 0x70000000, 2, 0x400230, 0x230, 0x70, link=7, info=5, ent=0x14),
                 sec('.rel.dyn', 9, 2, 0x4002a0, 0x2a0, 0x60, link=8, ent=8),
                 sec('.conflict', 0x70000002, 2, 0x400300, 0x300, 0x40, link=8, ent=4),
                 sec('.dynstr', 3, 2, 0x400340, 0x340, 0x1830),
                 sec('.dynsym', 0xb, 2, 0x401b70, 0x1b70, 0x34f0, link=7, ent=0x10),
                 sec('.hash', 5, 2, 0x405060, 0x5060, 0x1d50, link=8),
                 sec('.rodata', 1, 2, 0x406db0, 0x6db0, 0xf60),
                 sec('.text', 1, 6, 0x407d10, 0x7d10, ist - 0x407d10),
                 sec('.init', 1, 6, ist, ist - TXT, isz),
                 sec('.data', 1, 3, 0x100c0000, 0x3b000, 0x2470),
                 sec('.sdata', 1, 0x10000003, 0x100c2470, 0x3d470, 0x7f0),
                 sec('.got', 1, 0x10000003, 0x100c2c60, 0x3dc60, 0x1160, ent=4),
                 sec('.sbss', 8, 0x10000003, 0x100c3dc0, 0x3edc0, sb_end - 0x100c3dc0),
                 sec('.bss', 8, 3, sb_end, 0x3edc0, 0x1012a910 - sb_end),
                 sec('.shstrtab', 3, 0, 0, 0x3f000, 0x88, align=1)]
            out = d[:SHOFF + 80] + b''.join(S)
            assert len(out) == SIZE
            if out[:len(d)] == d and ssum(out) == SUM:
                hits.append((ist, isz, sb_end, out))
print(len(hits), 'candidates match the sum:', [(hex(a), hex(b), hex(c)) for a, b, c, _ in hits])
hits = [h for h in hits if h[:3] == (0x43a6c0, 0x20, 0x100c41a0)]
if len(hits) == 1:
    open(sys.argv[2], 'xb').write(hits[0][3])
