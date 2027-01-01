#!/usr/bin/env python3
"""Compares two device traces by order and data: trcmp.py OURS REFERENCE.gz [n]
Polling loops, interrupt reads and times differ between machines, so writes and
reads are compared as separate streams for each device.  Prints the first n
differences of each."""
import collections, gzip, sys

def load(path):
    dev = collections.OrderedDict()
    prev = {}
    for line in (gzip.open if path.endswith('.gz') else open)(path, 'rt'):
        f = line.split()
        if len(f) < 6 or f[0] == '*':
            continue
        pc, rw, size, addr, data = f[-5:]
        a = int(addr, 16)
        key = (a & ~0x1F if 0x26000000 <= a < 0x30000000 else a & ~0xFF, rw)
        item = (a, size, int(data, 16) if a != 0x262C0000 else 0)    # audio: nothing fitted on either
        if prev.get(key) == item:                    # polling, repeats
            continue
        prev[key] = item
        dev.setdefault(key, []).append(item + (pc,))
    return dev

ours, ref = load(sys.argv[1]), load(sys.argv[2])
count = int(sys.argv[3]) if len(sys.argv) > 3 else 1
for key in sorted(set(ours) | set(ref)):
    a, b = ours.get(key, []), ref.get(key, [])
    diff = [i for i in range(min(len(a), len(b))) if a[i][:3] != b[i][:3]]
    print('%08x %s ours %d ref %d  %s' % (key[0], key[1], len(a), len(b), 'same so far' if not diff else 'differ at %d' % diff[0]))
    for i in diff[:count]:
        print('    ours %08x %s %x pc %s\n    ref  %08x %s %x pc %s' % (a[i] + b[i]))
