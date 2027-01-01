"""Unix compress (16 bits, block mode) in the byte layout of compress 4.0, for comparing streams."""
def compress(data, maxbits=16, stop_at=None):
    out = bytearray(b'\x1f\x9d' + bytes([0x80 | maxbits]))
    maxmax = 1 << maxbits
    n_bits = 9; maxcode = (1 << 9) - 1; free_ent = 257
    tab = {}
    buf = 0; nb = 0; grp = bytearray()   # bit accumulator for the current group
    gcount = 0                            # codes written in this group
    def flush_group(full):
        nonlocal buf, nb, grp, gcount
        b = bytearray()
        while nb > 0:
            b.append(buf & 0xff); buf >>= 8; nb -= 8
        buf = 0; nb = 0
        if full: b += bytes(n_bits - len(b)) if len(b) < n_bits else b''
        out.extend(b); gcount = 0
    def output(code):
        nonlocal buf, nb, gcount, n_bits, maxcode
        buf |= code << nb; nb += n_bits; gcount += 1
        if gcount == 8:
            flush_group(False)
        if free_ent > maxcode:
            if gcount: flush_group(True)
            n_bits += 1
            maxcode = maxmax if n_bits == maxbits else (1 << n_bits) - 1
    it = iter(data)
    ent = next(it)
    for c in it:
        k = (ent, c)
        v = tab.get(k)
        if v is not None:
            ent = v; continue
        output(ent)
        ent = c
        if free_ent < maxmax:
            tab[k] = free_ent; free_ent += 1
        else:
            pass                          # table full: no CLEAR, the dictionary stays as it is
        if stop_at and len(out) > stop_at: return bytes(out)
    output(ent)
    if nb: flush_group(False)
    return bytes(out)
