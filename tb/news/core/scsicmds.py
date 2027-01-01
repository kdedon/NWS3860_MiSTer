#!/usr/bin/env python3
"""Lists the SCSI commands in an IOP trace: scsicmds.py TRACE [FROM_SECONDS]
Commands are the bytes the driver writes by hand in the command phase."""
import gzip, sys

def commands(path):
    icr = tcr = 0; byte = 0; cdb = []; t0 = 0
    for l in (gzip.open if path.endswith('.gz') else open)(path, 'rt'):
        w = l.split()
        if len(w) < 6 or w[0] == '*' or w[-4] != 'W' or not w[-2].startswith('2608000'):
            continue
        r, d = int(w[-2][-1]), int(w[-1], 16)
        if r == 0: byte = d
        elif r == 3: tcr = d
        elif r == 1:
            if tcr & 7 == 2 and d & 0x10 and not icr & 0x10:        # ACK in the command phase
                if not cdb: t0 = int(w[-6])
                cdb.append(byte)
                if len(cdb) == {0: 6, 1: 10, 2: 10}.get(cdb[0] >> 5, 12):
                    yield t0, bytes(cdb); cdb = []
            icr = d

if __name__ == '__main__':
    start = float(sys.argv[2]) * 1e6 if len(sys.argv) > 2 else 0
    for t, c in commands(sys.argv[1]):
        if t >= start:
            print('%.6f' % (t / 1e6), c.hex(' '))
