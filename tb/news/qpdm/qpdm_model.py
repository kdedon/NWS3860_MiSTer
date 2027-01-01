#!/usr/bin/env python3
"""NWB-251 reference model: two Am95C60 QPDMs of four planes each, after AMD's
Technical Manual (Rev. B, 1987), for the instructions NEWS-OS uses.

The frame memory is kept as the core keeps it: a byte a pixel, 2048 x MEM_H.
Bit k of a pixel is bit k of the activity and color operands: chip 0 (QPDM
position 0) has bits 3-0, chip 1 bits 7-4, and the high bit of a chip's nibble
is its plane 0.

Stream (one access a line, hex), as the machine bench logs it:
  I w   instruction word to both chips       B w   Input Block word
  b w   Output Block word read                A w / D w  register address, data
  P o w palette (10-16) and control (20)     1 o w one chip alone (30-3E)

Where the manual leaves a choice, the model takes one and names it:
  - a line steps its minor axis when the error term is > 0 (TIE_STEP = False)
    or >= 0 (TIE_STEP = True); the error starts at 2 * minor - major
  - line style: every pixel a line visits counts one, the first of Line Current
    too, though it is not drawn; a pixel is drawn in a dash or dot element
  - Output Block by plane: a chip gives the OR of its active planes, 0 with
    none; the board gives the OR of both chips; bits past the block are 0
  - a block (Filled Rectangle, Copy Block, Block I/O) with a corner outside
    0-4095 (DMX) draws nothing; its Block I/O words still pass, Output Block
    words are then 0. A line or point pixel outside ends the instruction.
    Inside, X and Y wrap at the memory's size
  - addressing modes viewport and indirect are taken as absolute; sums wrap
    at 14 bits
"""
import sys

W, MEM_H = 2048, 1024
TIE_STEP = False

# Opcodes (bits 6-0 of the first word)
NOP, SCOL, SBLK, SFBC, SLS, SLSP, SSCALE = 0x00, 0x20, 0x22, 0x23, 0x25, 0x26, 0x29
SACT, CCLIP, CPICK, DPEL, SPOS, SSTACK = 0x30, 0x34, 0x35, 0x36, 0x38, 0x39
LINEC, POINTC, MOVE, LINE, POINT = 0x0C, 0x0E, 0x40, 0x4C, 0x4E
RECT, INB, OUTB, COPY, SCLIP = 0x50, 0x58, 0x5A, 0x5C, 0x64
# words after the first, where fixed
FIXED = {NOP: 0, SCOL: 1, SBLK: 2, SFBC: 2, SLS: 3, SLSP: 1, SACT: 1, CCLIP: 0, CPICK: 0, DPEL: 1,
         SPOS: 0, SSTACK: 3, MOVE: 2, POINTC: 0, RECT: 4, INB: 2, OUTB: 2, COPY: 4, SCLIP: 4}


def rop(op, s, d, c):
    """Figure 8-1: one bit of the result. Instructions without a source have s = 1."""
    if op == 0: return s
    if op == 1: return s | d
    if op == 2: return s & d
    if op == 3: return s ^ d
    if op == 4: return d & (s ^ 1)
    if op == 5: return (d & (s ^ 1)) | (s & c)
    if op == 6: return d | (s & c)
    return d ^ (s & c)


# rop on 8-plane bytes: per bit, with color byte c
def rop8(op, s, d, c):
    if op == 0: return s
    if op == 1: return s | d
    if op == 2: return s & d
    if op == 3: return s ^ d
    if op == 4: return d & ~s & 0xFF
    if op == 5: return (d & ~s & 0xFF) | (s & c)
    if op == 6: return d | (s & c)
    return d ^ (s & c)


class Dmx(Exception):
    pass


class Board:
    def __init__(self, mem_h=MEM_H, tie_step=TIE_STEP):
        self.h = mem_h
        self.tie = tie_step
        self.mem = bytearray(W * mem_h)
        self.pos = [0, 1]          # QPDM positions (bits 1-0 used)
        self.act = 0               # 8 bits, pixel order
        self.col = 0
        self.fp = 0                # FP of Set Character Font Base
        self.cpp = (0, 0)
        self.blk = (0, 0)
        self.clip_on = False
        self.clip = (0, 0, 0, 0)
        self.ls = [0, 0, 0]        # dash, space, dot
        self.lss, self.lsc = 1, 0
        self.ifq, self.bif, self.bof = [], [], []
        self.cur = None            # instruction being taken: list of words
        self.inb = None            # Input Block in progress: (x, y, w, h, n)
        self.pal = [[0, 0, 0] for _ in range(256)]
        self.pal_a, self.pal_k = 0, 0
        self.stats = {}
        self.max_y = 0
        self.n_dmx = 0
        self.bad_out = 0
        self.outs = []

    # ---------------------------------------------------------- bit operands
    def nibbles(self, w):
        """The 8-bit pixel-order mask the two chips take from a bit operand."""
        v = 0
        for chip in (0, 1):
            v |= ((w >> (4 * self.pos[chip])) & 0xF) << (4 * chip)
        return v

    # ---------------------------------------------------------- addresses
    @staticmethod
    def s14(v):
        v &= 0x3FFF
        return v - 0x4000 if v & 0x2000 else v

    def soap(self, w1, w2, rel):
        x, y = self.s14(w1), self.s14(w2)
        if w1 >> 14 == 2:
            x, y = self.s14(rel[0] + x), self.s14(rel[1] + y)
        return x, y

    @staticmethod
    def in4k(*v):
        return all(0 <= c <= 4095 for c in v)

    def blk_dmx(self, x, y, w, h):
        if self.in4k(x, y, x + w - 1, y + h - 1): return False
        self.n_dmx += 1
        return True

    def addr(self, x, y):
        if not (0 <= x < 4096 and 0 <= y < 4096):
            self.n_dmx += 1
            raise Dmx()
        x &= W - 1
        y &= self.h - 1
        self.max_y = max(self.max_y, y)
        return y * W + x

    def clipped(self, x, y):
        if not self.clip_on: return False
        x0, y0, x1, y1 = self.clip
        return not (x0 <= x <= x1 and y0 <= y <= y1)

    # ---------------------------------------------------------- pixel writes
    def put(self, x, y, s, op):
        """s: 8-plane source byte. Active planes take the result."""
        if self.clipped(x, y):
            self.addr(x, y)
            return
        a = self.addr(x, y)
        d = self.mem[a]
        r = rop8(op, s, d, self.col)
        self.mem[a] = (r & self.act) | (d & ~self.act & 0xFF)

    # ---------------------------------------------------------- the engine
    def word(self, w):
        self.ifq.append(w)
        self.run()

    def run(self):
        while True:
            if self.inb is not None:
                if not self.bif: return
                self.input_word(self.bif.pop(0))
                continue
            if not self.ifq: return
            if self.cur is None:
                self.cur = [self.ifq.pop(0)]
            elif not self.complete():
                self.cur.append(self.ifq.pop(0))
            if self.complete():
                ins, self.cur = self.cur, None
                op = ins[0] & 0x7F
                self.stats[op] = self.stats.get(op, 0) + 1
                try:
                    self.execute(ins)
                except Dmx:
                    pass

    def complete(self):
        ins = self.cur
        op = ins[0] & 0x7F
        n = len(ins) - 1
        if op in FIXED: return n >= FIXED[op]
        if op == SSCALE: return n >= (3 if ins[0] & 0x80 else 2)
        if op == LINE:   # start, end; C on the end's Y fetches another start and end
            return n >= 4 and (n % 4 == 0) and not (ins[n] & 0x8000)
        if op in (LINEC, POINT):
            return n >= 2 and n % 2 == 0 and not (ins[n] & 0x8000)
        raise NotImplementedError("opcode %02X (word %04X)" % (op, ins[0]))

    def execute(self, ins):
        w0 = ins[0]
        op = w0 & 0x7F
        soaxz = (w0 >> 8) & 7
        if op in (NOP, CPICK, DPEL, SSTACK, SPOS):
            pass                    # picking, the PEL and the stack are never used on
        elif op == SSCALE:
            if ins[1] or ins[2]: raise NotImplementedError("scaling")
        elif op in (SCOL, SACT) and w0 >> 12 != 0:
            pass                    # another group of four chips (PPRH)
        elif op == SCOL:
            self.col = self.nibbles(ins[1])
        elif op == SACT:
            self.act = self.nibbles(ins[1])
        elif op == SBLK:
            self.blk = self.soap(ins[1], ins[2], self.cpp)
        elif op == SFBC:
            self.fp = (w0 >> 14) & 3
        elif op == SLS:
            self.ls = [ins[1] & 0xFFF, ins[2] & 0xFFF, ins[3] & 0xFFF]
        elif op == SLSP:
            self.lss, self.lsc = (w0 >> 12) & 3, ins[1] & 0xFFF
        elif op == CCLIP:
            self.clip_on = bool(w0 & 0x80)
        elif op == SCLIP:
            b = self.soap(ins[1], ins[2], self.cpp)
            e = self.soap(ins[3], ins[4], b)
            self.clip = (b[0], b[1], e[0], e[1])
            self.clip_on = bool(w0 & 0x80)
            self.cpp = b
        elif op == MOVE:
            self.cpp = self.soap(ins[1], ins[2], self.cpp)
        elif op == RECT:
            s = self.soap(ins[1], ins[2], self.cpp)
            e = self.soap(ins[3], ins[4], s)
            self.cpp = s
            w, h = self.s14(e[0] - s[0] + 1), self.s14(e[1] - s[1] + 1)
            if w > 0 and h > 0 and not self.blk_dmx(s[0], s[1], w, h):
                self.rect(s, w, h, soaxz)
        elif op == COPY:
            src = self.soap(ins[1], ins[2], self.cpp)
            dst = self.soap(ins[3], ins[4], src)
            self.cpp = src
            self.copy(src, dst, soaxz, bool(w0 & 0x4000), bool(w0 & 0x8000), bool(w0 & 0x2000))
        elif op == INB:
            if w0 & 0x80: raise NotImplementedError("Input Block by pixel")
            x, y = self.soap(ins[1], ins[2], self.cpp)
            bw, bh = self.blk
            if bw > 0 and bh > 0:
                self.inb = [x, y, bw, bh, 0, 0, self.blk_dmx(x, y, bw, bh)]
        elif op == OUTB:
            if w0 & 0x80: raise NotImplementedError("Output Block by pixel")
            x, y = self.soap(ins[1], ins[2], self.cpp)
            self.output(x, y)
        elif op == LINE:
            for k in range(1, len(ins), 4):
                s = self.soap(ins[k], ins[k + 1], self.cpp)
                e = self.soap(ins[k + 2], ins[k + 3] & 0x7FFF, s)
                self.cpp = e
                self.line(s, e, w0, first=True)
        elif op == LINEC:
            for k in range(1, len(ins), 2):
                s = self.cpp
                e = self.soap(ins[k], ins[k + 1] & 0x7FFF, s)
                self.cpp = e
                self.line(s, e, w0, first=False)
        elif op == POINT:
            for k in range(1, len(ins), 2):
                p = self.soap(ins[k], ins[k + 1] & 0x7FFF, self.cpp)
                self.cpp = p
                self.put(p[0], p[1], 0xFF, soaxz)
        elif op == POINTC:
            self.put(self.cpp[0], self.cpp[1], 0xFF, soaxz)
        else:
            raise NotImplementedError("opcode %02X" % op)

    def rect(self, s, w, h, op):
        for y in range(s[1], s[1] + h):
            for x in range(s[0], s[0] + w):
                self.put(x, y, 0xFF, op)

    def copy(self, src, dst, op, si, sp, m):
        if m: raise NotImplementedError("Copy Block with match")
        bw, bh = self.blk
        if bw <= 0 or bh <= 0: return
        if self.blk_dmx(dst[0], dst[1], bw, bh) or self.blk_dmx(src[0], src[1], bw, bh): return
        # the whole source first: "the operands may overlap arbitrarily"
        rows = []
        for y in range(bh):
            row = []
            for x in range(bw):
                v = self.mem[self.addr(src[0] + x, src[1] + y)]
                if sp:   # plane FP of each chip, to all its planes
                    v = (0x0F if v >> (3 - self.fp) & 1 else 0) | (0xF0 if v >> (7 - self.fp) & 1 else 0)
                if si: v ^= 0xFF
                row.append(v)
            rows.append(row)
        for y in range(bh):
            for x in range(bw):
                self.put(dst[0] + x, dst[1] + y, rows[y][x], op)

    def input_word(self, w):
        x, y, bw, bh, r, c, dmx = self.inb
        for i in range(16):
            px = c * 16 + i
            if px < bw and not dmx:
                a = self.addr(x + px, y + r)
                s = 0xFF if w >> (15 - i) & 1 else 0
                d = self.mem[a]
                self.mem[a] = (s & self.act) | (d & ~self.act & 0xFF)
        c += 1
        if c * 16 >= bw:
            c, r = 0, r + 1
        self.inb = None if r >= bh else [x, y, bw, bh, r, c, dmx]

    def output(self, x, y):
        bw, bh = self.blk
        if bw <= 0 or bh <= 0: return
        dmx = self.blk_dmx(x, y, bw, bh)
        for r in range(bh):
            for c in range(0, bw, 16):
                w = 0
                for i in range(16):
                    if c + i < bw and not dmx:
                        v = self.mem[self.addr(x + c + i, y + r)] & self.act
                        if v: w |= 0x8000 >> i
                self.bof.append(w)

    def line(self, s, e, w0, first):
        op = (w0 >> 8) & 7
        styled = bool(w0 & 0x1000)
        ep = bool(w0 & 0x0800)
        (x, y), (x1, y1) = s, e
        dx, dy = x1 - x, y1 - y
        sx, sy = (1 if dx >= 0 else -1), (1 if dy >= 0 else -1)
        adx, ady = abs(dx), abs(dy)
        xmaj = adx >= ady
        maj, mnr = (adx, ady) if xmaj else (ady, adx)
        err = 2 * mnr - maj
        for i in range(maj + 1):
            if i > 0:
                if err > 0 or (self.tie and err == 0):
                    if xmaj: y += sy
                    else: x += sx
                    err -= 2 * maj
                err += 2 * mnr
                if xmaj: x += sx
                else: y += sy
            if i == 0 and not first:
                draw = False
            elif not styled:
                draw = True
            else:
                draw = self.lss & 1 == 1
                if i == 0 or (i == maj and ep): draw = True
            if i > 0 or first:
                if styled: self.style_step()
            if draw:
                self.put(x, y, 0xFF, op)

    def style_step(self):
        self.lsc = (self.lsc - 1) & 0xFFF
        if self.lsc == 0:
            self.lss = (self.lss + 1) & 3
            self.lsc = (self.ls[1], self.ls[0], self.ls[1], self.ls[2])[self.lss]

    # ---------------------------------------------------------- palette
    def palette(self, off, w):
        if off == 0x10:
            self.pal_a, self.pal_k = w & 0xFF, 0
        elif off == 0x12:
            self.pal[self.pal_a][self.pal_k] = w & 0xFF
            self.pal_k += 1
            if self.pal_k == 3:
                self.pal_k, self.pal_a = 0, (self.pal_a + 1) & 0xFF


def replay(lines, board, check_out=False):
    """Feeds a logged stream to the model; with check_out, counts the Output
    Block words that differ from the log."""
    for ln in lines:
        f = ln.split()
        if not f: continue
        k = f[0]
        if k == 'I':
            board.word(int(f[1], 16))
        elif k == 'B':
            board.bif.append(int(f[1], 16))
            board.run()
        elif k == 'b':
            board.run()
            w = board.bof.pop(0) if board.bof else None
            board.outs.append(0 if w is None else w)
            if check_out and (w is None or w != int(f[1], 16)): board.bad_out += 1
        elif k == 'P':
            board.palette(int(f[1], 16), int(f[2], 16))
        elif k == '1':
            off, w = int(f[1], 16), int(f[2], 16)
            if w & 0x7F == SPOS and off in (0x30, 0x38):
                board.pos[1 if off == 0x30 else 0] = (w >> 10) & 3
    return board


def write_ppm(board, path, x0=0, y0=0, w=1280, h=1024):
    with open(path, 'wb') as f:
        f.write(b'P6\n%d %d\n255\n' % (w, h))
        out = bytearray()
        for y in range(y0, y0 + h):
            row = board.mem[y * W + x0:y * W + x0 + w]
            for v in row: out += bytes(board.pal[v])
        f.write(out)


def main():
    import argparse
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('stream')
    ap.add_argument('--init', help='frame memory before, a byte a pixel, 2048 x lines')
    ap.add_argument('--mem', help='frame memory after')
    ap.add_argument('--outw', help='the Output Block words read, one hex a line')
    ap.add_argument('--ppm', help='the shown 1280 x 1024 through the palette')
    ap.add_argument('--tie', action='store_true', help='step the minor axis on a tie')
    ap.add_argument('--check-out', action='store_true', help='compare the Output Block words read')
    a = ap.parse_args()
    b = Board(tie_step=a.tie)
    if a.init:
        with open(a.init, 'rb') as f: b.mem[:] = f.read()
    with open(a.stream) as f:
        replay(f, b, a.check_out)
    print('instructions:', ' '.join('%02X:%d' % kv for kv in sorted(b.stats.items())))
    print('highest Y %d, DMX %d, Output Block words differing %d, left over: %d instruction words, %d block in, %d out'
          % (b.max_y, b.n_dmx, b.bad_out, len(b.ifq) + (len(b.cur) if b.cur else 0), len(b.bif), len(b.bof)))
    if a.mem:
        with open(a.mem, 'wb') as f: f.write(b.mem)
    if a.outw:
        with open(a.outw, 'w') as f: f.writelines('%04x\n' % w for w in b.outs)
    if a.ppm:
        write_ppm(b, a.ppm)


if __name__ == '__main__':
    main()
