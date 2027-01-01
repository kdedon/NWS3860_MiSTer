"""verify.py header_file pkgfile... : each package (in header order) decompressed and checked against its pkgmap"""
import sys, os, subprocess
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import cpio
def ssum(b):
    s = sum(b); s = (s & 0xffff) + (s >> 16); return (s & 0xffff) + (s >> 16)
hdr = open(sys.argv[1], 'rb').read()
names = [l.split()[0] for l in hdr.split(b'# end of header')[0].decode('latin1').splitlines()[1:]]
maps = {}
for nm, mode, size, data, ok, p in cpio.entries(hdr):
    if nm.endswith('/pkgmap'): maps[nm.split('/')[0]] = data.decode('latin1')
for name, f in zip(names, sys.argv[2:]):
    raw = open(f, 'rb').read()
    d = raw if raw[:6] == b'070701' else subprocess.run(['gzip', '-dc'], input=raw, capture_output=True).stdout
    F = {}
    for nm, mode, size, data, ok, p in cpio.entries(d):
        F[nm] = (data, ok)
    bad = []; n = 0
    for l in maps[name].splitlines():
        p = l.split()
        if len(p) < 4: continue
        if p[1] in 'fve' and len(p) >= 9:
            key = [k for k in ('root' + p[3], 'reloc' + p[3], 'reloc/' + p[3]) if k in F]
            n += 1
            if not key: bad.append(('missing', p[3])); continue
            data, ok = F[key[0]]
            if len(data) != int(p[7]) or ssum(data) != int(p[8]): bad.append(('differs', p[3]))
        elif p[1] == 'i':
            n += 1
            k = p[2] if p[2] in ('pkginfo',) else 'install/' + p[2]
            if k not in F: bad.append(('missing', k)); continue
            data, ok = F[k]
            if len(data) != int(p[3]) or ssum(data) != int(p[4]): bad.append(('differs', k))
    print('%-8s %4d entries %s' % (name, n, 'OK' if not bad else bad[:12] + (['...%d' % len(bad)] if len(bad) > 12 else [])))
