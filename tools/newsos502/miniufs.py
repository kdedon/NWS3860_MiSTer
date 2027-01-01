"""miniufs.py: the one-cylinder-group UFS of the NEWS-OS 5 tape miniroot (big-endian, 4096/512):
read, list, add, replace and delete files, grow it into the space of its partition."""
import struct

B, F = 4096, 512          # block, fragment
NDIR = 12                 # direct block pointers


class Mini:
    def __init__(self, data, frags=16384):
        self.d = d = bytearray(data)
        g = lambda o: struct.unpack_from(">i", d, 8192 + o)[0]
        assert g(1372) == 0x011954 and g(44) == 1 and (g(48), g(52)) == (B, F), "not the miniroot's UFS"
        self.cg, self.ib, self.ipg, self.nsect, self.spc = g(12) * F, g(16) * F, g(184), g(168), g(172)
        assert struct.unpack_from(">I", d, self.cg + 980)[0] == 0x090255, "cylinder group magic"
        self.old = g(36)
        self.grow(min(frags, g(188)))

    def mark(self, i, n, free):
        for j in range(i, i + n):
            p = self.cg + 984 + j // 8
            self.d[p] = self.d[p] | 1 << j % 8 if free else self.d[p] & ~(1 << j % 8)

    def grow(self, n):
        """n fragments in all; the new ones free."""
        self.d.extend(bytes(n * F - len(self.d)))
        self.mark(self.old, n - self.old, True)
        w = lambda o, v: struct.pack_into(">i", self.d, 8192 + o, v)
        w(36, n)
        w(40, struct.unpack_from(">i", self.d, 8192 + 40)[0] + n - self.old)
        w(176, n // self.spc)
        struct.pack_into(">h", self.d, self.cg + 16, n // self.spc)
        struct.pack_into(">i", self.d, self.cg + 20, n)
        self.n = n

    def alloc(self, frags):
        """A free block, its first frags fragments taken."""
        for b in range(0, self.n, 8):
            if self.d[self.cg + 984 + b // 8] == 0xFF:
                self.mark(b, frags, False)
                return b
        raise SystemExit("miniroot full")

    def inode(self, i):
        return self.ib + i * 128

    def size(self, i):
        return struct.unpack_from(">I", self.d, self.inode(i) + 12)[0]

    def blocks(self, i):
        """(address, frags) of the data blocks, and of the indirect block."""
        size, p = self.size(i), list(struct.unpack_from(">15I", self.d, self.inode(i) + 40))
        if struct.unpack_from(">H", self.d, self.inode(i))[0] >> 12 not in (4, 8, 10):
            return [], []
        nb = (size + B - 1) // B
        data, meta = p[:min(nb, NDIR)], []
        if nb > NDIR:
            assert nb <= NDIR + 1024
            meta = [(p[12], 8)]
            data += list(struct.unpack_from(">%dI" % (nb - NDIR), self.d, p[12] * F))
        last = (size - (nb - 1) * B + F - 1) // F if 0 < nb <= NDIR else 8
        return [(a, 8 if k < nb - 1 else last) for k, a in enumerate(data)], meta

    def read(self, i):
        return b"".join(bytes(self.d[a * F:a * F + B]) for a, _ in self.blocks(i)[0])[:self.size(i)]

    def ls(self, i):
        x, o, r = self.read(i), 0, {}
        while o < len(x):
            a, l, m = struct.unpack_from(">IHH", x, o)
            if a:
                r[x[o + 8:o + 8 + m].decode("latin-1")] = a
            o += l
        return r

    def find(self, path):
        i = 2
        for p in path.strip("/").split("/"):
            if p:
                i = self.ls(i)[p]
        return i

    def get(self, path):
        return self.read(self.find(path))

    def entry(self, d, name, ino):
        """Add a directory entry; with ino None, clear it and return its inode."""
        for a, n in self.blocks(d)[0]:
            o, end = a * F, (a + n) * F
            while o < end:
                i, l, m = struct.unpack_from(">IHH", self.d, o)
                if ino is None:
                    if i and self.d[o + 8:o + 8 + m] == name.encode():
                        struct.pack_into(">I", self.d, o, 0)
                        return i
                else:
                    used = (8 + m + 4) // 4 * 4 if i else 0
                    if l - used >= (8 + len(name) + 4) // 4 * 4:
                        if i:
                            struct.pack_into(">H", self.d, o + 4, used)
                        q = o + used
                        struct.pack_into(">IHH", self.d, q, ino, l - used, len(name))
                        self.d[q + 8:q + 9 + len(name)] = name.encode() + b"\0"
                        return ino
                o += l
        raise SystemExit("no room in the directory for " + name)

    def delete(self, path):
        head, _, name = path.rpartition("/")
        i = self.entry(self.find(head), name, None)
        p = self.inode(i)
        n = struct.unpack_from(">h", self.d, p + 2)[0] - 1
        struct.pack_into(">h", self.d, p + 2, n)
        if n == 0:
            for part in self.blocks(i):
                for a, c in part:
                    self.mark(a, c, True)
            self.d[p:p + 128] = bytes(128)
            self.d[self.cg + 724 + i // 8] &= ~(1 << i % 8)

    def write(self, path, data, mode=0o100644):
        head, _, name = path.rpartition("/")
        d = self.find(head)
        if name in self.ls(d):
            self.delete(path)
        i = next(k for k in range(3, self.ipg) if not self.d[self.cg + 724 + k // 8] >> k % 8 & 1)
        self.d[self.cg + 724 + i // 8] |= 1 << i % 8
        nb = (len(data) + B - 1) // B
        ptr, total = [], 0
        for k in range(nb):
            part = data[k * B:k * B + B]
            fr = (len(part) + F - 1) // F if nb <= NDIR else 8
            a = self.alloc(fr)
            self.d[a * F:a * F + len(part)] = part
            ptr.append(a)
            total += fr
        ind = 0
        if nb > NDIR:
            ind = self.alloc(8)
            total += 8
            self.d[ind * F:ind * F + B] = struct.pack(">%dI" % (nb - NDIR), *ptr[NDIR:]).ljust(B, b"\0")
        t = struct.unpack_from(">I", self.d, 8192 + 32)[0]
        node = struct.pack(">HhHHIIIIIIII", mode, 1, 0, 0, 0, len(data), t, 0, t, 0, t, 0)
        node += struct.pack(">15I", *(ptr[:NDIR] + [0] * (NDIR - len(ptr[:NDIR])) + [ind, 0, 0]))
        node += struct.pack(">II", 0, total)
        p = self.inode(i)
        self.d[p:p + 128] = node.ljust(128, b"\0")
        self.entry(d, name, i)

    def totals(self):
        """Count the cylinder group's summary again; returns whether it was right, and the free blocks."""
        c = self.cg
        fr, bt, rp, nb, nf = [0] * 8, [0] * 32, [0] * 256, 0, 0
        for b in range(0, self.n, 8):
            v = self.d[c + 984 + b // 8]
            if v == 255:
                nb += 1
                bt[b // self.spc] += 1
                rp[b // self.spc * 8 + b % self.nsect * 8 // self.nsect] += 1
            else:
                for run in bin(v)[2:].split("0"):
                    if run:
                        fr[len(run)] += 1
                        nf += len(run)
        ni = sum(not self.d[c + 724 + k // 8] >> k % 8 & 1 for k in range(self.ipg))
        nd = sum(struct.unpack_from(">H", self.d, self.inode(k))[0] >> 12 == 4 for k in range(self.ipg))
        new = struct.pack(">iiii", nd, nb, ni, nf)
        sums = struct.pack(">8i32i256h", *fr, *bt, *rp)
        old = bytes(self.d[c + 24:c + 40]), bytes(self.d[c + 52:c + 724])
        self.d[c + 24:c + 40] = new
        self.d[c + 52:c + 724] = sums
        cs = struct.unpack_from(">i", self.d, 8192 + 152)[0] * F
        self.d[cs:cs + 16] = new
        self.d[8192 + 192:8192 + 208] = new
        return old == (new, sums), nb
