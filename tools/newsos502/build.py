"""build.py : the repaired 5.0.2U Basic Packages tape. Run from the r502 directory.
Inputs: f/t1_try2.NN (5.0.2U tape 1, second dump), f1/u1.NN (5.0.1U tape 1), d/face_tail.bin, d/vi.fixed.
Output: out/5.0.2U_1_repaired.tap (SIMH), out/MANIFEST (file, source, size, sum)."""
import sys, os, re, struct, subprocess, hashlib
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import cpio, lzw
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

T2 = lambda n: open('f/t1_try2.%02d' % n, 'rb').read()
T1 = lambda n: open('f1/u1.%02d' % n, 'rb').read()
manifest = []

hdrfile = T2(1)
text_end = hdrfile.index(b'# end of header\n') + len(b'# end of header\n')
H = list(cpio.entries(hdrfile))
maps = {nm: d.decode('latin1') for nm, m, s, d, ok, p in H if nm.endswith('/pkgmap')}

def fix_map(pkg, changes):
    """changes: path or 'i:name' -> new bytes; rewrite size and sum in the map, keep everything else."""
    out = []
    for l in maps[pkg + '/pkgmap'].split('\n'):
        p = l.split(' ')
        if len(p) >= 9 and p[1] in 'fve' and p[3] in changes:
            b = changes[p[3]]; p[7], p[8] = str(len(b)), str(ssum(b)); l = ' '.join(p)
        elif len(p) >= 5 and p[1] == 'i' and 'i:' + p[2] in changes:
            b = changes['i:' + p[2]]; p[3], p[4] = str(len(b)), str(ssum(b)); l = ' '.join(p)
        out.append(l)
    maps[pkg + '/pkgmap'] = '\n'.join(out)

def files_of(cp):
    return {nm: (d, cp[p:p + 110]) for nm, m, s, d, ok, p in cpio.entries(cp)}

# ed: 5.0.2 for all it has, vi with rebuilt section headers, expreserve and exrecover from 5.0.1
ed2 = unz(T2(11)[:150016]); ed1 = files_of(unz(T1(11)))
e2 = list(cpio.entries(ed2))
don = {'/usr/lib/expreserve': ed1['root/usr/lib/expreserve'][0], '/usr/lib/exrecover': ed1['root/usr/lib/exrecover'][0]}
fix_map('ed', don)
vi = open('d/vi.fixed', 'rb').read()
ed = bytearray()
for nm, m, s, d, ok, p in e2:
    if nm == 'pkgmap': d = maps['ed/pkgmap'].encode()
    if nm == 'root/usr/bin/vi': d, src = vi, '502, section headers rebuilt'
    else: src = '502'
    ed += entry(ed2[p:p + 110], nm, d)
    if (m & 0o170000) == 0o100000: manifest.append(('ed', nm, src, d))
for path, d in don.items():
    nm = 'root' + path
    ed += entry(ed1[nm][1], nm, d); manifest.append(('ed', nm, '501 donor', d))
ed += TRAILER()

# face: 5.0.2 tail after the CLEAR, else 5.0.1 (identical by size and sum, or donor)
tail = files_of(open('d/face_tail.bin', 'rb').read())
f1cp = unz(T1(12))
want = {}
for l in maps['face/pkgmap'].split('\n'):
    p = l.split(' ')
    if len(p) >= 9 and p[1] in 'fve': want['root' + p[3]] = (int(p[7]), int(p[8]))
    if len(p) >= 5 and p[1] == 'i': want['install/' + p[2]] = (int(p[3]), int(p[4]))
donors = {}
face = bytearray()
info2 = [d for nm, m, s, d, ok, p in H if nm == 'face/pkginfo'][0]
for nm, m, s, d, ok, p in cpio.entries(f1cp):
    hdr = f1cp[p:p + 110]
    if nm == 'pkginfo': d = info2; src = '502 (datastream header)'
    elif nm == 'pkgmap': d = None; src = '502 (datastream header)'
    elif nm in tail and (m & 0o170000) == 0o100000:
        d, hdr = tail[nm]; src = '502'
    elif (m & 0o170000) == 0o100000:
        w = want.get(nm)
        if w and (len(d), ssum(d)) == w: src = '501, identical by size and sum'
        else:
            src = '501 donor'; donors[nm[4:] if nm.startswith('root') else 'i:' + nm.split('/')[1]] = d
    else: src = None
    face += entry(hdr, nm, d if d is not None else b'@PKGMAP@')
    if src and nm != 'pkgmap': manifest.append(('face', nm, src, d))
fix_map('face', donors)
pm = maps['face/pkgmap'].encode()
k = face.index(b'@PKGMAP@'); h = face.rindex(b'070701', 0, k)
old = face[h:k + 8 + (-8 % 4)]
face = face[:h] + entry(old[:110], 'pkgmap', pm) + face[h + len(old):]
face += TRAILER()
manifest.append(('ed', 'pkgmap', '502, edited for the donors', maps['ed/pkgmap'].encode()))
manifest.append(('face', 'pkgmap', '502, edited for the donors', pm))

# datastream header with the edited maps
hdr_cp = bytearray()
for nm, m, s, d, ok, p in H:
    if nm in ('ed/pkgmap', 'face/pkgmap'): d = maps[nm].encode()
    hdr_cp += entry(hdrfile[p:p + 110], nm, d)
hdr_cp += TRAILER()
newhdr = pad512(hdrfile[:text_end] + bytes(-text_end % 512) + hdr_cp) if False else None
# the header text sits in its own 512-byte block(s); the cpio starts where the original's did
c0 = hdrfile.index(b'070701')
newhdr = pad512(hdrfile[:c0] + hdr_cp)
newhdr += bytes(max(0, len(hdrfile) - len(newhdr)))

files = []
for n in range(17):
    if n == 1: files.append(newhdr)
    elif n == 11: files.append(pad512(lzw.compress(bytes(ed))))
    elif n == 12: files.append(pad512(lzw.compress(bytes(face))))
    else: files.append(T2(n))
os.makedirs('out', exist_ok=True)
with open('out/5.0.2U_1_repaired.tap', 'xb') as t:
    for b in files:
        assert len(b) % 512 == 0
        for i in range(0, len(b), 512):
            t.write(struct.pack('<I', 512) + b[i:i + 512] + struct.pack('<I', 512))
        t.write(bytes(4))
    t.write(bytes(4))
open('out/ed.cpio', 'xb').write(ed); open('out/face.cpio', 'xb').write(face)
with open('out/MANIFEST', 'x') as m:
    m.write('package\tfile\tsource\tsize\tsum\tsha1\n')
    for pkg, nm, src, d in manifest:
        m.write('%s\t%s\t%s\t%d\t%d\t%s\n' % (pkg, nm, src, len(d), ssum(d), hashlib.sha1(d).hexdigest()))
print('written', [len(b) for b in files])
