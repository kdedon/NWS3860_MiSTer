"""build2.py : 5.0.2U's Extended Packages tape with the pkgmap of bnu corrected. Run from the work directory.
Sony's bnu pkginfo (PSTAMP 04190000, dated 15 days after the rest of the package) has sum 12288 in both of the
tape's copies, but the pkgmap still gives 12298, so pkgadd refuses bnu. Only that number changes, in the
datastream header and in the package. Input: f2/t2.NN (5.0.2U_2.tap split). Output: out/5.0.2U_2_repaired.tap."""
import sys, os, struct, hashlib
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import subprocess, cpio, lzw
def ssum(b):
    s = sum(b); s = (s & 0xffff) + (s >> 16); return (s & 0xffff) + (s >> 16)
def unz(b): return subprocess.run(['gzip', '-dc'], input=b, capture_output=True).stdout
def entry(hdr110, name, data):
    h = bytearray(hdr110)
    h[54:62] = b'%08x' % len(data); h[94:102] = b'%08x' % (len(name) + 1)
    e = bytes(h) + name.encode() + b'\0'
    e += bytes(-len(e) % 4) + data + bytes(-len(data) % 4)
    return e
TRAILER = lambda: entry(b'070701' + b'0' * 32 + b'00000001' + b'0' * 64, 'TRAILER!!!', b'')   # nlink 1, as Sony's cpio writes it
def pad512(b): return b + bytes(-len(b) % 512)

OLD, NEW = b'1 i pkginfo 159 12298 735196031\n', b'1 i pkginfo 159 12288 735196031\n'
T2 = lambda n: open('f2/t2.%02d' % n, 'rb').read()
n_files = len([f for f in os.listdir('f2') if f.startswith('t2.')])

def remap(cp, name):
    out = bytearray()
    for nm, m, s, d, ok, p in cpio.entries(cp):
        if nm == name:
            assert d.count(OLD) == 1 and ssum(d) != ssum(d.replace(OLD, NEW))
            d = d.replace(OLD, NEW)
        out += entry(cp[p:p + 110], nm, d)
    return bytes(out + TRAILER())

hdr = T2(0)
c0 = hdr.index(b'070701')
cp = remap(hdr[c0:], 'bnu/pkgmap')
newhdr = pad512(hdr[:c0] + cp)
newhdr += bytes(max(0, len(hdr) - len(newhdr)))
names = [l.split()[0] for l in hdr.split(b'# end of header')[0].decode().splitlines()[1:]]
k = names.index('bnu') + 1
bnu = remap(unz(T2(k)), 'pkgmap')
pm = [d for nm, m, s, d, ok, p in cpio.entries(bnu) if nm == 'pkgmap'][0]
files = [newhdr] + [pad512(lzw.compress(bnu)) if n == k else T2(n) for n in range(1, n_files)]
os.makedirs('out', exist_ok=True)
with open('out/5.0.2U_2_repaired.tap', 'xb') as t:
    for b in files:
        assert len(b) % 512 == 0
        for i in range(0, len(b), 512):
            t.write(struct.pack('<I', 512) + b[i:i + 512] + struct.pack('<I', 512))
        t.write(bytes(4))
    t.write(bytes(4))
with open('out/MANIFEST', 'a') as m:
    m.write('%s\t%s\t%s\t%d\t%d\t%s\n' % ('bnu', 'pkgmap', '502, pkginfo sum 12298 -> 12288', len(pm), ssum(pm),
                                         hashlib.sha1(pm).hexdigest()))
print('written', [len(b) for b in files])
