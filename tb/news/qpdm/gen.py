#!/usr/bin/env python3
"""Random QPDM streams for the NWB-251 bench, in the machine bench's log
format, and a random frame memory to start from.
usage: gen.py SEED OPS STREAM INIT"""
import random
import sys


def main():
    seed, ops, out, init = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3], sys.argv[4]
    r = random.Random(seed)
    with open(init, 'wb') as f:
        f.write(bytes(r.getrandbits(8) for _ in range(2048 * 1024)))
    L = []

    def I(*ws):
        for w in ws: L.append('I %04x' % (w & 0xFFFF))

    def c14(v):
        return v & 0x3FFF

    def xy():
        """a point, mostly on the screen, sometimes in the rest of 0-4095 or outside"""
        k = r.random()
        if k < 0.8: return r.randrange(0, 1400), r.randrange(0, 1024)
        if k < 0.97: return r.randrange(0, 4096), r.randrange(0, 4096)
        return r.randrange(-40, 40), r.randrange(-40, 40)

    def pair(x, y, rel=None):
        """an address pair, absolute or relative to rel"""
        if rel is not None and r.random() < 0.3:
            return [0x8000 | c14(x - rel[0]), c14(y - rel[1])]
        return [c14(x), c14(y)]

    cpp = [0, 0]
    # QPDM positions as mrx sets them
    L.append('1 38 00b8')
    L.append('1 30 04b8')
    for _ in range(ops):
        k = r.random()
        if k < 0.06:
            I(0x30, r.choice([0xFF, 0xFF, r.getrandbits(8), 0x0F, 0xF0, 0x80, 0x08]))
        elif k < 0.12:
            I(0x20, r.getrandbits(8))
        elif k < 0.14:
            I(0x23 | r.randrange(4) << 14, 0, 0)
        elif k < 0.18:
            x0, y0 = r.randrange(0, 1200), r.randrange(0, 900)
            x1, y1 = x0 + r.randrange(-5, 300), y0 + r.randrange(-5, 200)
            p0 = pair(x0, y0, cpp)
            I(0x64 | (0x80 if r.random() < 0.7 else 0), *p0, *pair(x1, y1, (x0, y0)))
            cpp = [x0, y0]
        elif k < 0.20:
            I(0x34 | (0x80 if r.random() < 0.3 else 0))
        elif k < 0.34:     # filled rectangle
            x0, y0 = xy()
            w, h = r.randrange(-2, 90), r.randrange(-2, 40)
            I(0x50 | r.randrange(8) << 8, *pair(x0, y0, cpp), *pair(x0 + w - 1, y0 + h - 1, (x0, y0)))
            cpp = [x0, y0]
        elif k < 0.50:     # copy block, often overlapping
            w, h = r.randrange(1, 120), r.randrange(1, 40)
            wide = r.random() < 0.08     # a row as long as the line, the source not on a word
            if wide: w, h = 2048 - r.randrange(0, 6), r.randrange(1, 3)
            I(0x22, w, h)
            sx, sy = xy()
            if wide:
                sx, sy, dx, dy = r.randrange(1, 2048), r.randrange(0, 1020), r.randrange(0, 2048), r.randrange(0, 1020)
            elif r.random() < 0.5:
                dx, dy = sx + r.randrange(-20, 21), sy + r.randrange(-12, 13)
            else:
                dx, dy = xy()
            fl = r.randrange(8) << 8 | (0x4000 if r.random() < 0.3 else 0) | (0x8000 if r.random() < 0.3 else 0)
            I(0x5C | fl, *pair(sx, sy, cpp), *pair(dx, dy, (sx, sy)))
            cpp = [sx, sy]
        elif k < 0.60:     # input block
            w, h = r.randrange(1, 70), r.randrange(1, 12)
            if r.random() < 0.05: w, h = r.randrange(2030, 2049), 1
            I(0x22, w, h)
            x0, y0 = xy()
            I(0x2058 | r.randrange(8) << 8, *pair(x0, y0, cpp))     # SOAXZ is not used
            for _ in range(h * ((w + 15) // 16)):
                L.append('B %04x' % r.getrandbits(16))
        elif k < 0.66:     # output block
            w, h = r.randrange(1, 70), r.randrange(1, 8)
            I(0x22, w, h)
            x0, y0 = xy()
            I(0x205A, *pair(x0, y0, cpp))
            for _ in range(h * ((w + 15) // 16)):
                L.append('b 0000')
        elif k < 0.70:     # line style
            I(0x25, r.randrange(0, 9), r.randrange(0, 9), r.randrange(0, 9))
            I(0x26 | r.randrange(4) << 12, r.randrange(0, 12))
        elif k < 0.84:     # line, maybe a polyline
            fl = r.randrange(8) << 8 | (0x1000 if r.random() < 0.3 else 0) | (0x0800 if r.random() < 0.5 else 0)
            ws = [0x4C | fl]
            for s in range(r.randrange(1, 4)):
                x0, y0 = xy()
                x1, y1 = x0 + r.randrange(-200, 200), y0 + r.randrange(-150, 150)
                if r.random() < 0.2: y1 = y0
                if r.random() < 0.2: x1 = x0
                a = pair(x0, y0, cpp)
                b = pair(x1, y1, (x0, y0))
                ws += a + b
                cpp = [x1, y1]
            for i in range(4, len(ws) - 1, 4): ws[i] |= 0x8000
            I(*ws)
        elif k < 0.92:     # move pen, then line current or points
            x0, y0 = xy()
            I(0x40, *pair(x0, y0, cpp))
            cpp = [x0, y0]
            fl = r.randrange(8) << 8 | (0x1000 if r.random() < 0.3 else 0) | (0x0800 if r.random() < 0.5 else 0)
            op = 0x0C if r.random() < 0.7 else 0x4E
            ws = [op | (fl & (0xF7FF if op == 0x4E else 0xFFFF) & (0xEFFF if op == 0x4E else 0xFFFF))]
            for s in range(r.randrange(1, 5)):
                x1, y1 = cpp[0] + r.randrange(-100, 100), cpp[1] + r.randrange(-80, 80)
                ws += pair(x1, y1, cpp)
                cpp = [x1, y1]
            for i in range(2, len(ws) - 1, 2): ws[i] |= 0x8000
            I(*ws)
        elif k < 0.94:
            I(0x0E | r.randrange(8) << 8)
        else:              # set-up instructions that change nothing drawn
            I(*r.choice([[0x29, 0, 0], [0x35], [0x36, 0], [0x39, 0x7F0, 0x400, 0x5FF], [0x00]]))
    with open(out, 'w') as f:
        f.write('\n'.join(L) + '\n')


if __name__ == '__main__':
    main()
