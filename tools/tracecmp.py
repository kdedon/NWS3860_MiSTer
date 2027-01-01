#!/usr/bin/env python3
"""Compare two R3000 step traces (r3kiss, gxemul GXEMUL_R3KTRACE, or a DUT
retire trace in the same format) by architectural state at step boundaries.

A step is one instruction, or a branch plus its delay slot when either trace
marks it with D:<insn>. Interrupt records (IRQ) fold into the step before.
Compared after each step: PC of the next step, GPRs, HI/LO, FPRs/FCR31, and
CP0 SR, Cause (ExcCode/BD/CE/IP), EPC, BadVAddr, EntryHi, EntryLo, Context,
Index.P. Store streams are compared per step; a step that takes an
exception stores nothing.

Masks (timing-dependent or undefined state):
- TLB index and Random are not compared. A GPR loaded from Index or Random,
  and anything computed from it, is not compared either.
- --gx (ref is gxemul): stores are given as virtual address, register value
  and size; they are converted to lanes, and only the page offset is
  compared for mapped addresses. EntryHi and Context written by an address
  error are ignored (undefined on the R3000; gxemul loads EntryHi).

usage: tracecmp.py ref.trace dut.trace [--skip-cp0] [--gx]
"""
import re, sys

CP0_MASK = {12: 0xffffffff, 13: 0xb000ff7c, 14: 0xffffffff, 8: 0xffffffff,
            10: 0xffffffff, 2: 0xffffffff, 4: 0xffffffff, 0: 0x80000000}
TOK = re.compile(r'(r|f|c0r)(\d+)=([0-9a-f]+)|(hi|lo|fcr31)=([0-9a-f]+)|st\[([0-9a-f]+)u?\]=([0-9a-f]+)/(\w+)')
GX = '--gx' in sys.argv

def records(path):
    for line in open(path):
        p = line.split()
        if len(p) < 3 or not p[0].isdigit():
            continue
        yield p

def gx_store(insn, va, val):
    """gxemul store (virtual address, register value) -> (address, lane data, mapped)."""
    op, a = insn >> 26, va & 3
    if op == 0x28:   d, be = val << (8 * a), 1 << a
    elif op == 0x29: d, be = val << (8 * (a & 2)), 3 << (a & 2)
    elif op == 0x2a: d, be = val >> (8 * (3 - a)), 0xf >> (3 - a)
    elif op == 0x2e: d, be = val << (8 * a), (0xf << a) & 0xf
    else:            d, be = val, 0xf
    mask = sum(0xff << (8 * i) for i in range(4) if be >> i & 1)
    mapped = va < 0x80000000 or va >= 0xc0000000
    return (va & (0xffc if mapped else 0x1ffffffc), d & mask, mapped)

def steps(path, gx):
    """Yield dict(pc, insns, w{key:val}, st[], exc) per step."""
    pend = None
    for p in records(path):
        pc = int(p[1], 16)
        irq = 'IRQ' in p[2:] or any(t.startswith('IRQ=') for t in p[2:]) or p[2] == '--------'
        insn = int(p[2], 16) if not p[2].startswith('-') else None
        w, st, exc, ds = {}, [], None, None
        for t in p[3:]:
            if t.startswith('D:'):
                ds = int(t[2:], 16)
            elif t.startswith('EXC=') or t.startswith('IRQ='):
                exc = int(t[4:])
            m = TOK.fullmatch(t)
            if not m:
                continue
            if m.group(1):
                w[(m.group(1), int(m.group(2)))] = int(m.group(3), 16)
            elif m.group(4):
                w[(m.group(4), 0)] = int(m.group(5), 16)
            elif gx:
                si = [i for i in (insn, ds) if i is not None and 0x28 <= i >> 26 <= 0x3b]
                st.append(gx_store(si[0] if si else 0, int(m.group(6), 16), int(m.group(7), 16)))
            else:
                st.append((int(m.group(6), 16) & 0x1ffffffc, int(m.group(7), 16), False))
        if exc is not None and not irq:
            st = []
        rec = dict(pc=pc, insns=[i for i in (insn, ds) if i is not None],
                   ds=ds, w=w, st=st, exc=exc, irq=irq)
        if irq and pend is not None:
            pend['w'].update(w)
            continue
        if pend is not None:
            yield pend
        pend = rec
    if pend is not None:
        yield pend

class State:
    def __init__(self):
        self.v = {}
    def apply(self, w):
        for k, x in w.items():
            if k[0] == 'c0r':
                if k[1] not in CP0_MASK:
                    continue
                x &= CP0_MASK[k[1]]
            self.v[k] = x

def taint_step(tainted, insns, w):
    """Track GPRs derived from Index/Random (MFC0 $0/$1)."""
    for insn in insns:
        rs, rt = (insn >> 21) & 31, (insn >> 16) & 31
        mfc0_tlb = insn >> 26 == 0x10 and rs == 0 and (insn >> 11) & 31 in (0, 1)
        src = mfc0_tlb or rs in tainted or rt in tainted
        for k in w:
            if k[0] == 'r':
                (tainted.add if src else tainted.discard)(k[1])

def stores_eq(sa, sb):
    if len(sa) != len(sb):
        return False
    for (aa, ad, am), (ba, bd, _) in zip(sa, sb):
        if ad != bd or aa != (ba & 0xffc if am else ba):
            return False
    return True

def main():
    a_path, b_path = [a for a in sys.argv[1:] if not a.startswith('--')][:2]
    skip_cp0 = '--skip-cp0' in sys.argv
    A, B = list(steps(a_path, GX)), list(steps(b_path, False))
    sa, sb = State(), State()
    tainted = set()
    i = j = n = 0
    while i < len(A) and j < len(B):
        a, b = A[i], B[j]
        if a['pc'] != b['pc']:
            print(f'MISMATCH step {n}: pc ref={a["pc"]:08x} dut={b["pc"]:08x}'); return 1
        aw, bw = dict(a['w']), dict(b['w'])
        sta, stb = list(a['st']), list(b['st'])
        insns, exc = list(a['insns']), [a['exc'], b['exc']]
        # one side merged a branch with its delay slot: consume the other's next record
        if a['ds'] is not None and b['ds'] is None and j + 1 < len(B):
            j += 1; bw.update(B[j]['w']); stb += B[j]['st']; exc.append(B[j]['exc'])
            # the merged step also took a fault fetching the branch target
            if a['exc'] is not None and exc[1:] == [None, None] and j + 1 < len(B) and B[j + 1]['exc'] is not None:
                j += 1; bw.update(B[j]['w']); exc.append(B[j]['exc'])
        elif b['ds'] is not None and a['ds'] is None and i + 1 < len(A):
            i += 1; aw.update(A[i]['w']); sta += A[i]['st']; insns += A[i]['insns']; exc.append(A[i]['exc'])
        taint_step(tainted, insns, aw)
        sa.apply(aw); sb.apply(bw)
        if GX and (4 in exc or 5 in exc):
            for k in (('c0r', 10), ('c0r', 4)):
                if k in sb.v:
                    sa.v[k] = sb.v[k]
        keys = set(sa.v) | set(sb.v)
        bad = [k for k in sorted(keys) if k in sa.v and k in sb.v and sa.v[k] != sb.v[k]
               and not (skip_cp0 and k[0] == 'c0r') and not (k[0] == 'r' and k[1] in tainted)]
        tst = any(x >> 26 >= 0x28 and (x >> 16) & 31 in tainted for x in insns)
        if bad or (not tst and not stores_eq(sta, stb)):
            print(f'MISMATCH step {n} pc={a["pc"]:08x} insn={insns[0] if insns else 0:08x}')
            for k in bad:
                ra, rb = sa.v.get(k), sb.v.get(k)
                print(f'  {k[0]}{k[1] if k[0] in ("r","f","c0r") else ""}: ref={ra if ra is None else hex(ra)} dut={rb if rb is None else hex(rb)}')
            if not stores_eq(sta, stb):
                print(f'  stores ref={[(hex(x), hex(y)) for x, y, _ in sta]} dut={[(hex(x), hex(y)) for x, y, _ in stb]}')
            return 1
        i += 1; j += 1; n += 1
    print(f'MATCH {n} steps ({len(A) - i} ref / {len(B) - j} dut left over)')
    return 0

if __name__ == '__main__':
    sys.exit(main())
