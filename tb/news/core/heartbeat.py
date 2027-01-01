#!/usr/bin/env python3
"""Checks a running boot against a reference boot by order and data.

heartbeat.py [--skip NAME,..] [--drop REGEX ..] DIR IOP.gz CPU.gz CONSOLE
DIR holds iop.txt, cpu.txt and con.  Streams, each compared in order:
  disk     SCSI, DMAC and floppy; once processes run side by side their
           transfers interleave differently, so after the first change of
           order whole SCSI commands are compared, the reads area by area
  lance    registers and the shared memory
  board    switches, ID ROM, status and control ports, slot probes
  R3000    register writes
  console  every complete line from the first NEWS> on
Left out, because they follow the clock or the line speed: timers, LEDs, the
SCC, interrupt status, the time of day.  --drop leaves out console lines
that are known to differ.  Exit status 1 at a difference, 2 when a stream is
empty or longer than the reference."""
import argparse, collections, gzip, os, re, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from scsicmds import commands

def lines(path):
    with (gzip.open if path.endswith('.gz') else open)(path, 'rt') as f:
        for l in f:
            w = l.split()
            if len(w) >= 6 and w[0] != '*':
                yield int(w[-6]), w[-5], w[-4], int(w[-2], 16), int(w[-1], 16)

def disk(path):
    mode = 0
    for t, pc, rw, a, data in lines(path):
        if a in (0x26080001, 0x26080002, 0x26080004, 0x26080005, 0x26080000):
            r = a & 7
            if r == 2 and rw == 'W':
                mode = data
            elif r == 1 and mode & 1:
                data &= ~8                        # BSY in arbitration, read and written back
            if rw == 'R':
                if r == 0:
                    data = 0                      # bus lines
                elif r == 1:
                    data &= ~1                    # data bus enable, falls with BSY
                elif r == 4:
                    data &= ~1                    # parity line
                elif r == 5:
                    data &= ~0x40                 # DRQ at the end of a transfer
        elif not (0x26080000 <= a < 0x26080008 or 0x28000000 <= a < 0x28000020 or
                  0x24000000 <= a < 0x24000200 or 0x26380000 <= a < 0x26380004):
            continue
        yield t, pc, rw, a, data

def lance(path):
    for e in lines(path):
        if 0x26200000 <= e[3] < 0x26204000 or 0x26300000 <= e[3] < 0x26300004:
            yield e

PROBES = (0x22000004, 0x22000005, 0x22000000, 0x22000001, 0x22000002, 0x22800000, 0x23800000)
def board(path):
    for t, pc, rw, a, data in lines(path):
        if a == 0x26340000:
            data &= ~0x10                         # parallel port busy: nothing plugged in
        elif a == 0x262C0000:
            data = 0                              # audio: none on either
        elif not (a in PROBES or 0x2C000000 <= a < 0x2C000200 or
                  0x2E000000 <= a < 0x2EE00000 and not 0x2E900000 <= a < 0x2EB00000):   # no frame buffer
            continue
        yield t, pc, rw, a, data

def cpu(path):
    for e in lines(path):
        if e[3] not in (0x18000004, 0x18000104, 0x18000080, 0x18000084):
            yield e

def folded(events):                               # polling
    last = None
    for e in events:
        if e[2:] != last:
            last = e[2:]
            yield e

def same(name, ours, ref):
    n, seen = 0, []
    ref = folded(ref)
    for a in folded(ours):
        b = next(ref, None)
        if b is None:
            print('%-8s LONGER than the reference (%d)' % (name, n))
            return 2
        if a[2:] != b[2:]:
            print('%-8s DIFFERS at %d, %.3f s (reference %.3f s)' % (name, n, a[0] / 1e6, b[0] / 1e6))
            for s in seen:
                print('    same  %s %08x %x' % s[2:] + '  pc ' + s[1])
            print('    ours  %s %08x %x' % a[2:] + '  pc ' + a[1])
            print('    ref   %s %08x %x' % b[2:] + '  pc ' + b[1])
            return 1
        seen = (seen + [a])[-4:]
        n += 1
    print('%-8s same: %d%s' % (name, n, ', to %.3f s' % (a[0] / 1e6) if n else ''))
    return 0 if n else 2

AREA = 14                     # log2 of the blocks of one area
def same_commands(ours, ref):
    # reads: the same sequence in every area; other commands: each one is in the reference
    area = lambda c: int.from_bytes(c[2:6], 'big') >> AREA if c[0] == 0x28 else None
    reads, rest = collections.defaultdict(list), collections.Counter()
    for t, c in commands(ref):
        if c[0] == 0x28:
            reads[area(c)].append((t, c))
        else:
            rest[c] += 1
    at, n = collections.Counter(), 0
    for t, c in commands(ours):
        k = area(c)
        if k is None:
            ok, want = rest[c] > 0, 'no more of these'
            rest[c] -= 1
        else:
            l = reads[k]
            want = l[at[k]] if at[k] < len(l) else (0, b'')
            ok = want[1] == c
            want = '%s at %.3f s' % (want[1].hex(' '), want[0] / 1e6)
            at[k] += 1
        if not ok:
            print('commands DIFFER at %d, %.3f s: %s\n    ref   %s' % (n, t / 1e6, c.hex(' '), want))
            return 1
        n += 1
    print('commands same: %d SCSI commands, reads in order in each of %d areas' % (n, len(at)))
    return 0 if n else 2

def console(ours, ref, drops):
    text = []
    for p in (ours, ref):
        l = [x.strip('\r\n') for x in open(p, errors='replace').read().split('\n')]
        if p == ours:
            l = l[:-1]                            # still being written
        i = next((k for k, x in enumerate(l) if x.startswith('NEWS>')), len(l))
        text.append([x for x in l[i:] if x and not any(re.search(d, x) for d in drops)])
    for k, a in enumerate(text[0]):
        b = text[1][k] if k < len(text[1]) else None
        if a != b:
            print('console  DIFFERS at line %d\n    ours  %r\n    ref   %r' % (k, a, b))
            return 1
    print('console  same: %d lines' % len(text[0]))
    return 0 if text[0] else 2

p = argparse.ArgumentParser()
p.add_argument('--skip', default='')
p.add_argument('--drop', action='append', default=[r' JST \d{4}$'])
p.add_argument('dir'); p.add_argument('iop'); p.add_argument('cpu'); p.add_argument('con')
o = p.parse_args()
rc = 0
for name, f, ours, ref in (('disk', disk, 'iop.txt', o.iop), ('lance', lance, 'iop.txt', o.iop),
                           ('board', board, 'iop.txt', o.iop), ('R3000', cpu, 'cpu.txt', o.cpu)):
    if name in o.skip.split(','):
        print('%-8s skipped' % name)
    else:
        new = same(name, f(o.dir + '/' + ours), f(ref))
        if name == 'disk':
            new = same_commands(o.dir + '/' + ours, ref)
        rc = max(rc, new, key=lambda x: (x == 1, x))
if 'console' not in o.skip.split(','):
    rc = max(rc, console(o.dir + '/con', o.con, o.drop), key=lambda x: (x == 1, x))
sys.exit(rc)
