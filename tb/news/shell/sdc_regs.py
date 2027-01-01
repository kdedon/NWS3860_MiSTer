#!/usr/bin/env python3
"""sdc_regs.py <core.xml> [NWS3860.post_fit.txt NWS3860.fit.rpt]

For every register pattern of NWS3860.sdc, the register bits of the sources it
names, counted in Verilator's XML of emu, and what Quartus found. Memories
with a ramstyle are left out. Synthesis removes constant and unused bits,
duplication adds some.

A pattern that takes in a whole entity also finds the registers inside its
RAM and DSP blocks. There the count must be the entity's registers in the fit
report plus those of its blocks. Exits 1 if a pattern finds too many.
"""
import math, re, sys
import xml.etree.ElementTree as ET
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(REPO / "scripts"))
sys.dont_write_bytecode = True
from post_fit import ramstyles, table

# sys_top's own registers, which the XML does not have: pattern, bits
SYS_TOP = {"cfg_done*": 1, "LFB_EN*": 1, "LFB_FLT*": 1, "HDMI_PR*": 1, "FREESCALE*": 1, "lowlat*": 1, "subcarrier": 1,
           "*vga_osd|info*": 1 + 9 + 9 + 22 + 22, "*vga_osd|osd_enable*": 1, "*vga_osd|osd_h[*]": 22, "*vga_osd|osd_w[*]": 22}

root = ET.parse(sys.argv[1]).getroot()
types = {t.get("id"): t for t in root.find(".//typetable")}


def num(e):
    return int(re.search(r"'s?h([0-9a-fA-F]+)", e.get("name"))[1], 16)


def dims(t):
    """unpacked element count, bits in one"""
    t = types[t] if isinstance(t, str) else t
    if t.tag == "basicdtype":
        if t.get("left"):
            return 1, abs(int(t.get("left")) - int(t.get("right"))) + 1
        return 1, {"int": 32, "integer": 32, "byte": 8, "longint": 64}.get(t.get("name"), 1)
    if t.tag in ("unpackarraydtype", "packarraydtype"):
        a, b = (num(c) for c in t.find("range"))
        n, w = dims(t.get("sub_dtype_id"))
        k = abs(a - b) + 1
        return (n * k, w) if t.tag == "unpackarraydtype" else (n, w * k)
    if t.tag == "structdtype":
        return 1, sum(dims(m.get("sub_dtype_id"))[1] for m in t)
    return dims(t.get("sub_dtype_id"))


def target(e):
    while e.tag != "varref":
        e = e[0]
    return e.get("name")


styles = ramstyles()
regs = {}                              # elaborated module: {name: bits}
for m in root.iter("module"):
    names = set()
    for a in m.iter("always"):
        if a.find("sentree") is None or not any(s.get("edgeType") in ("POS", "NEG") for s in a.iter("senitem")):
            continue
        for d in a.iter("assigndly"):
            lhs = [d[1]]
            while lhs:
                e = lhs.pop()
                if e.tag == "concat":
                    lhs += list(e)
                else:
                    names.add(target(e))
    regs[m.get("name")] = out = {}
    for v in m.iter("var"):
        if v.get("name") in names and v.get("name") not in styles.get(m.get("origName"), {}):
            n, w = dims(v.get("dtype_id"))
            out[v.get("origName")] = out.get(v.get("origName"), 0) + n * w
orig = {m.get("name"): m.get("origName") for m in root.iter("module")}

tree = []                              # (Quartus name, bits)


def walk(cell, path):
    mod = cell.get("submodname")
    p = path + [f"{orig[mod]}:{cell.get('name')}"]
    tree.extend(("|".join(p + [n]), b) for n, b in regs[mod].items())
    for c in cell.findall("cell"):
        walk(c, p)


for c in root.findall("cells/cell"):
    walk(c, [])


def match(pat):
    r = re.compile(re.escape(pat.replace("[*]", "")).replace(r"\*", ".*") + "$")
    return {n: b for n, b in tree if r.match(n)}


def ram_regs(rams):
    """least and most registers in the ports of a list of RAMs"""
    lo = hi = 0
    blocks = {}
    for r in rams:
        a, w = math.ceil(math.log2(int(r["Port A Depth"]))), int(r["Port A Width"])
        if r["Type"] == "MLAB":        # each bit: address, data, write, cell; output if registered
            n = w * (a + 3 + (r["Port B Output Registers"] == "yes"))
            lo, hi = lo + n, hi + n
        else:                          # RAMs at one place share the block
            b = blocks.setdefault(r["Location"], [a, 0, int(r["M10K blocks"])])
            b[1] += w
    for a, w, n in blocks.values():
        if a > 9:                      # 8192 deep at most, independent of the width
            k = n * (3 * min(a, 13) + 8)
            lo, hi = lo + k, hi + k
        else:                          # both addresses, data, 3 or 4 controls
            lo, hi = lo + n * (2 * a + 3) + w, hi + n * (2 * a + 4) + w
    return lo, hi


def dsp_regs(dsps):
    """the same for DSP blocks: 18 bits an input, 54 or 37 to 74 the output"""
    lo = hi = 0
    for d in dsps:
        n = 18 * sum(d[f"Data {p} Input Register"] == "yes" for p in ("AX", "AY", "BX", "BY"))
        out = (0, 0) if d["Output Register"] != "yes" else (54, 54) if "27x27" in d["Mode"] else (37, 74)
        lo, hi = lo + n + out[0], hi + n + out[1]
    return lo, hi


found, fit, post = {}, None, ""
if len(sys.argv) > 3:
    text = Path(sys.argv[3]).read_text(errors="replace")

    def rows(title):
        t = table(text, title)
        return [dict(zip(t[0], r)) for r in t[1:] if len(r) > 4]

    fit = {r["Full Hierarchy Name"]: int(r["Dedicated Logic Registers"].split()[0])
           for r in rows("Fitter Resource Utilization by Entity")}
    rams, dsps = rows("Fitter RAM Summary"), rows("DSP Block Details")


def whole(pat):
    """registers the fit has for a pattern that takes in whole entities"""
    if fit is None or not pat.endswith("|*"):
        return None
    r = re.compile(r"\|sys_top\|" + re.escape(pat[:-2]).replace(r"\*", ".*") + "$")
    names = [n for n in fit if r.match(n) and "|" not in n[r.match(n).end():]]
    names = [n for n in names if not any(n.startswith(m + "|") for m in names)]
    if not names:
        return None
    under = tuple(n[len("|sys_top|"):] + "|" for n in names)
    n = sum(fit[x] for x in names)
    a, b = ram_regs([x for x in rams if x["Name"].startswith(under)])
    c, d = dsp_regs([x for x in dsps if x["Name"].startswith(under)])
    return n, (a, b), (c, d)


bad = 0
if len(sys.argv) > 2:
    post = Path(sys.argv[2]).read_text()
    for n, kind, pat in re.findall(r"^SDC (\d+) (\w+) (\S+)", post, re.M):
        found[pat] = int(n)
if fit:                                # the sums for the RAMs that the timing report counts on their own
    for q, name in re.findall(r"^ENTITY \S+ (\d+) (emu:emu\S*\|altsyncram:[^|\s]+)$", post, re.M):
        one = [r for r in rams if r["Name"].startswith(name + "|") and r["Mode"] == "Simple Dual Port"]
        lo, hi = ram_regs(one)
        if one and not lo <= int(q) <= hi:
            bad += 1
            print(f"FAIL {name}: {q} port registers, {lo} to {hi} expected")
sdc = re.sub(r"^\s*#.*$", "", (REPO / "NWS3860.sdc").read_text(), flags=re.M).replace("\\\n", " ")
print(f"{'RTL bits':>9} {'Quartus':>8}  pattern")
sets = {}
for var, body in re.findall(r"^(?:set (\w+) )?(.*)$", sdc, re.M):
    for pats in re.findall(r"get_registers\s+\{([^}]*)\}", body):
        for p in pats.split():
            if "altsyncram:" in p or "altdpram:" in p:
                continue               # RAM ports, not in the sources
            got = match(p)
            sets.setdefault(var, {}).update(got)
            n = sum(got.values()) or SYS_TOP.get(p, 0)
            q = found.get(p)
            lo, hi, note = 0, 1.25 * n + 8, ""
            if q is not None and (w := whole(p)):
                f, r, d = w
                lo, hi = f + r[0] + d[0], f + r[1] + d[1]
                if f > 1.25 * n + 8:
                    hi = 0
                note = f"   = {f} + RAM ports {r[0]}-{r[1]} + DSP {d[0]}-{d[1]}"
            if q is not None and not lo <= q <= hi:
                bad += 1
                note += f"   <-- {lo} to {hi:.0f} expected" if n or lo else "   <-- not in the sources"
            print(f"{n:>9} {'' if q is None else q:>8}  {p}{note}")
for var, got in sets.items():
    if var:
        print(f"{sum(got.values()):>9}           all of ${var}" + (" beyond $ce_regs" if var == "ce_src" else ""))
if found:
    print("FAIL sdc_regs" if bad else "PASS sdc_regs")
sys.exit(bad != 0)
