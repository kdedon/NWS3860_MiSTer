"""PC keyboard -> NEWS key map drawing (docs/img/keymap-news.svg).

  gen_kbd_img.py [outdir]

Labels come from PS2 in gen_kbd_map.py, so the drawing follows the RTL.
The PNG is the SVG rendered at 2x (headless Firefox).
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gen_kbd_map import PS2  # noqa: E402

U = 64           # pixels per key unit
PAD = 3          # gap between keys
BLACK, GREY, BLUE = '#000', '#777', '#1040e0'

# NEWS key number -> legend, shifted line first; Shift+F1-F10 is F11-F20
LEGEND = {
    1: 'F11\nF1', 2: 'F12\nF2', 3: 'F13\nF3', 4: 'F14\nF4', 5: 'F15\nF5',
    6: 'F16\nF6', 7: 'F17\nF7', 8: 'F18\nF8', 9: 'F19\nF9', 10: 'F20\nF10',
    11: 'Esc', 12: '!\n1', 13: '@\n2', 14: '#\n3', 15: '$\n4', 16: '%\n5',
    17: '^\n6', 18: '&\n7', 19: '*\n8', 20: '(\n9', 21: ')\n0', 22: '_\n-',
    23: '+\n=', 24: '|\n\\', 25: 'BS', 26: 'Tab',
    27: 'Q', 28: 'W', 29: 'E', 30: 'R', 31: 'T', 32: 'Y', 33: 'U', 34: 'I',
    35: 'O', 36: 'P', 37: '{\n[', 38: '}\n]', 39: 'Ins\nDel', 40: 'Ctrl',
    41: 'A', 42: 'S', 43: 'D', 44: 'F', 45: 'G', 46: 'H', 47: 'J', 48: 'K',
    49: 'L', 50: ':\n;', 51: '"\n\'', 52: '~\n`', 53: 'Return', 54: 'Shift',
    55: 'Z', 56: 'X', 57: 'C', 58: 'V', 59: 'B', 60: 'N', 61: 'M',
    62: '<\n,', 63: '>\n.', 64: '?\n/', 65: 'Ro', 66: 'Shift', 67: 'Alt',
    68: 'Caps', 69: 'Nfer', 70: 'Space', 71: 'Xfer', 72: 'Eisu', 73: 'Kana',
    74: 'Exec', 75: '7', 76: '8', 77: '9', 78: '/\n-', 79: '4', 80: '5',
    81: '6', 82: '*\n+', 83: '1', 84: '2', 85: '3', 86: '=\n,', 87: '0',
    88: 'UP', 89: '.', 90: 'Enter', 91: 'LEFT', 92: 'DOWN', 93: 'RIGHT',
}
ARROW = {'UP': '&#8593;', 'DOWN': '&#8595;', 'LEFT': '&#8592;', 'RIGHT': '&#8594;'}

F12, MENU, NUM, SCRL = (0, 0x07), (1, 0x2F), (0, 0x77), (0, 0x7E)
MISTER = {F12: 'MiSTer\nmenu', MENU: 'MiSTer\nmenu', NUM: 'MiSTer', SCRL: 'MiSTer'}


def pc_layout():
    """US 104-key layout: (x, y, w, h, PC name, (extended, set-2 code))."""
    k = []

    def row(y, x, keys):
        for name, w, code in keys:
            k.append((x, y, w, 1, name, code))
            x += w
    fk = (0x05, 0x06, 0x04, 0x0C, 0x03, 0x0B, 0x83, 0x0A, 0x01, 0x09, 0x78, 0x07)
    row(0, 0, [('Esc', 1, (0, 0x76))])
    for i, x0 in enumerate((2, 6.5, 11)):
        row(0, x0, [('F%d' % (4 * i + j + 1), 1, (0, fk[4 * i + j])) for j in range(4)])
    row(0, 15.25, [('PrtSc', 1, (1, 0x7C)), ('ScrLk', 1, SCRL), ('Pause', 1, (1, 0x77))])
    y = 1.5
    row(y, 0, [(n, 1, (0, c)) for n, c in zip('` 1 2 3 4 5 6 7 8 9 0 - ='.split(),
               (0x0E, 0x16, 0x1E, 0x26, 0x25, 0x2E, 0x36, 0x3D, 0x3E, 0x46, 0x45, 0x4E, 0x55))]
        + [('Backspace', 2, (0, 0x66))])
    row(y + 1, 0, [('Tab', 1.5, (0, 0x0D))] + [(n, 1, (0, c)) for n, c in zip(
        'Q W E R T Y U I O P [ ]'.split(),
        (0x15, 0x1D, 0x24, 0x2D, 0x2C, 0x35, 0x3C, 0x43, 0x44, 0x4D, 0x54, 0x5B))]
        + [('\\', 1.5, (0, 0x5D))])
    row(y + 2, 0, [('Caps Lock', 1.75, (0, 0x58))] + [(n, 1, (0, c)) for n, c in zip(
        "A S D F G H J K L ; '".split(),
        (0x1C, 0x1B, 0x23, 0x2B, 0x34, 0x33, 0x3B, 0x42, 0x4B, 0x4C, 0x52))]
        + [('Enter', 2.25, (0, 0x5A))])
    row(y + 3, 0, [('Shift', 2.25, (0, 0x12))] + [(n, 1, (0, c)) for n, c in zip(
        'Z X C V B N M , . /'.split(), (0x1A, 0x22, 0x21, 0x2A, 0x32, 0x31, 0x3A, 0x41, 0x49, 0x4A))]
        + [('Shift', 2.75, (0, 0x59))])
    row(y + 4, 0, [('Ctrl', 1.25, (0, 0x14)), ('Win', 1.25, (1, 0x1F)), ('Alt', 1.25, (0, 0x11)),
                   ('Space', 6.25, (0, 0x29)), ('Alt', 1.25, (1, 0x11)), ('Win', 1.25, (1, 0x27)),
                   ('Menu', 1.25, MENU), ('Ctrl', 1.25, (1, 0x14))])
    row(y, 15.25, [('Insert', 1, (1, 0x70)), ('Home', 1, (1, 0x6C)), ('PgUp', 1, (1, 0x7D))])
    row(y + 1, 15.25, [('Delete', 1, (1, 0x71)), ('End', 1, (1, 0x69)), ('PgDn', 1, (1, 0x7A))])
    row(y + 3, 16.25, [('Up', 1, (1, 0x75))])
    row(y + 4, 15.25, [('Left', 1, (1, 0x6B)), ('Down', 1, (1, 0x72)), ('Right', 1, (1, 0x74))])
    row(y, 18.5, [('Num', 1, NUM), ('/', 1, (1, 0x4A)), ('*', 1, (0, 0x7C)), ('-', 1, (0, 0x7B))])
    row(y + 1, 18.5, [('7', 1, (0, 0x6C)), ('8', 1, (0, 0x75)), ('9', 1, (0, 0x7D))])
    row(y + 2, 18.5, [('4', 1, (0, 0x6B)), ('5', 1, (0, 0x73)), ('6', 1, (0, 0x74))])
    row(y + 3, 18.5, [('1', 1, (0, 0x69)), ('2', 1, (0, 0x72)), ('3', 1, (0, 0x7A))])
    row(y + 4, 18.5, [('0', 2, (0, 0x70)), ('.', 1, (0, 0x71))])
    k.append((21.5, y + 1, 1, 2, '+', (0, 0x79)))
    k.append((21.5, y + 3, 1, 2, 'Enter', (1, 0x5A)))
    return k


def label(code):
    """(legend lines, color) for a PC key."""
    if code in MISTER:
        return [(t, BLUE) for t in MISTER[code].split('\n')]
    return [(t, BLACK) for t in LEGEND.get(PS2.get(code), '').split('\n') if t]


def esc(t):
    return ARROW.get(t) or t.replace('&', '&amp;').replace('<', '&lt;').replace('>', '&gt;')


def key_svg(x, y, w, h, corner, lab):
    px, py, pw, ph = x * U + PAD, y * U + PAD, w * U - 2 * PAD, h * U - 2 * PAD
    s = ['<rect x="%.1f" y="%.1f" width="%.1f" height="%.1f" rx="5" fill="%s" stroke="#222" '
         'stroke-width="1.5"/>' % (px, py, pw, ph, '#fff')]
    s.append('<text x="%.1f" y="%.1f" font-size="9" fill="%s">%s</text>'
             % (px + 4, py + 11, GREY, esc(corner)))
    if lab:
        size = 15 if len(lab) == 1 else 13
        sizes = [min(size, (pw - 8) / (0.62 * max(len(t), 1))) for t, _ in lab]
        if any(t in ARROW for t, _ in lab):
            sizes = [20]
        top = 12
        total = sum(sizes) * 1.15
        ty = py + top + (ph - top - total) / 2
        for (t, c), sz in zip(lab, sizes):
            ty += sz * 1.15
            s.append('<text x="%.1f" y="%.1f" font-size="%.1f" fill="%s" text-anchor="middle">%s</text>'
                     % (px + pw / 2, ty - sz * 0.25, sz, c, esc(t)))
    return s


NOTES = [
    [('Black: the NEWS key it presses, shifted legend above.  ', BLACK),
     ('Grey, in the corner: the PC key.  ', GREY), ('Blue: kept by MiSTer.  ', BLUE),
     ('Blank: no NEWS key.', BLACK)],
    [('F12 or Menu: the MiSTer menu.  Num Lock, Scroll Lock: MiSTer\'s mouse and joystick emulation.  '
      'In X, Shift+F1-F10 are F11-F20.', BLACK)],
    [('The NWS-3860\'s NWP-411 has no Insert, Home, End, Page keys, F11 or keypad *. In X, Shift+Del is Insert, '
      'Shift+keypad - and + are / and *.', BLACK)],
    [('PrtSc: the keypad\'s comma.  Japanese PC keyboard: Muhenkan Nfer, Henkan Xfer, Katakana/Hiragana and Ro: Kana.', BLACK)],
]


def svg():
    width, top = int(22.5 * U) + 2 * PAD, int(6.5 * U) + 2 * PAD
    height = top + 22 * len(NOTES) + 12
    s = ['<?xml version="1.0" encoding="UTF-8"?>',
         '<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d" '
         'font-family="DejaVu Sans, Verdana, Arial, sans-serif">' % (width, height, width, height),
         '<rect width="100%" height="100%" fill="#fff"/>']
    for x, y, w, h, name, code in pc_layout():
        s += key_svg(x, y, w, h, name, label(code))
    y = top + 20
    for parts in NOTES:
        s.append('<text x="%d" y="%d" font-size="14">' % (PAD + 2, y) + ''.join(
            '<tspan fill="%s">%s</tspan>' % (c, esc(t)) for t, c in parts) + '</text>')
        y += 22
    s.append('</svg>')
    return '\n'.join(s) + '\n'


def main():
    used = {code for *_, code in pc_layout()}
    missing = [c for c in PS2 if c not in used and c not in ((0, 0x67), (0, 0x64), (0, 0x13), (0, 0x51))]
    assert not missing, missing
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), '..', 'docs', 'img')
    os.makedirs(out, exist_ok=True)
    open(os.path.join(out, 'keymap-news.svg'), 'w').write(svg())
    print('keymap-news.svg')


if __name__ == '__main__':
    main()
