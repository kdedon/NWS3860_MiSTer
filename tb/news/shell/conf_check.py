#!/usr/bin/env python3
"""CONF_STR of NWS3860.sv: [HDhd]{i} before P{n}, i one character and at
most F, driven by status_menumask with the polarity its bit means; no status
bit used twice and every one read by the RTL; RESET_MASK made of O bits;
Reset and Apply and reset on menumask 15; at most 15 rows a page and no
page with fewer than two settings (separators and notices not counted); S slots
under VDNUM, S0 the hard disk; bootN.rom at ioctl index N * 40h to ld_file N;
the ID ROM pick on the main page, at the F index ld_pick takes (1, as MGLs name it).
--faults: each planted fault must fail."""
import re, sys
from pathlib import Path

SRC = Path(__file__).resolve().parents[3] / "NWS3860.sv"
# what each menumask bit hides or greys: H/D when it is 1, h/d when it is 0
POLARITY = {0: "H", 1: "H", 2: "D", 3: "D", 4: "D", 5: "H", 6: "H", 7: "H", 8: "H", 15: "Hh"}
IDX = "0123456789ABCDEFGHIJKLMNOPQRSTUV"


def bits_of(rest):
    b = re.match(r"[OTR]\[(\d+)(?::(\d+))?\]", rest)
    if not b:
        return []
    hi = int(b.group(1)); lo = int(b.group(2) or hi)
    return list(range(lo, hi + 1))


def check(text):
    errs = []
    body = text[text.index("localparam CONF_STR"):]
    body = body[:body.index("};")]
    lines = [x for s in re.findall(r'"([^"]*)"', body) for x in s.split(";") if x]
    rtl = text.replace(body, "")
    # menumask bits driven, from the concatenation's parts (N'd0: N bits of 0)
    mm = re.search(r"\.status_menumask\(\{(.*?)\}\)", text, re.S)
    parts = [p.strip() for p in mm.group(1).split(",")] if mm else []
    driven, pos = set(), 16
    for p in parts:
        z = re.fullmatch(r"(\d+)'d0", p)
        w = int(z.group(1)) if z else 1
        pos -= w
        if not z:
            driven.add(pos)
    if pos != 0:
        errs.append(f"menumask: {16 - pos} bits, not 16")
    used, pages, picks, resets, o_bits = {}, {}, 0, [], set()
    links, real = [], {}
    for ln in lines[1:]:
        if re.match(r"[vVIJ],|DEFMRA|DSK|UART", ln):
            continue
        m = re.match(r"((?:[HDhd][0-9A-V])*)((?:P\d)?)(.*)", ln)
        pre, page, rest = m.group(1), m.group(2), m.group(3)
        if re.match(r"[HDhd]", rest):
            errs.append(f"{ln}: H/D after P")
        for k, c in re.findall(r"([HDhd])([0-9A-V])", pre):
            i = IDX.index(c)
            if i > 15:
                errs.append(f"{ln}: menumask {c} past 15")
            elif i not in driven:
                errs.append(f"{ln}: menumask {c} not driven")
            elif k not in POLARITY.get(i, ""):
                errs.append(f"{ln}: {k}{c} against what menumask {i} means ({POLARITY.get(i, '-')})")
        if page and rest.startswith(","):
            pages.setdefault("main", []).append(ln)  # a page's link
            links.append(page)
            continue
        key = page or "main"
        bits = bits_of(rest)
        # rows a page shows at most: hidden alternatives of one setting are one row
        row = tuple(bits) if bits and pre[:1] in "Hh" else len(lines) + len(pages.get(key, []))
        if row not in pages.setdefault(key, []):
            pages[key].append(row)
        if page and not rest.startswith("-"):
            real.setdefault(page, set()).add(row)
        f = re.match(r"FS?C?(\d)?,[^,]*,(.*)", rest)
        if f and f.group(2) == "ID ROM":
            n = int(f.group(1) or 0)
            if page or pre:
                errs.append(f"{ln}: the ID ROM pick is on a page or hidden")
            if n != 1:
                errs.append(f"{ln}: the ID ROM is F index 1 in MGLs")
            want = f".ld_pick(ioctl_download && ioctl_index[15:8] == 8'd0 && ioctl_index[5:0] == 6'd{n}),"
            if want not in text:
                errs.append(f"{ln}: {want} missing")
            picks += 1
        s = re.match(r"SC?(\d),", rest)
        if s:
            vd = re.search(r"\.VDNUM\((\d+)\)", text)
            if not vd or int(s.group(1)) >= int(vd.group(1)):
                errs.append(f"{ln}: slot past VDNUM")
            if page or pre:
                errs.append(f"{ln}: a drive an MGL names is on a page or hidden")
            if s.group(1) == "0" and "disk" not in rest:
                errs.append(f"{ln}: S0 is the hard disk")
        if rest.startswith("R[0]"):
            resets.append((pre, rest))
            continue
        if rest.startswith("O"):
            o_bits.update(bits)
        name = rest.split(",")[1] if "," in rest else rest
        for bit in bits:
            if bit in used and used[bit] != name:
                errs.append(f"bit {bit}: {used[bit]} and {name}")
            used[bit] = name
    if sorted(resets) != [("HF", "R[0],Reset"), ("hF", "R[0],Apply and reset")]:
        errs.append(f"Reset rows {resets}")
    for k, rows in pages.items():
        if len(rows) > 15:
            errs.append(f"page {k}: {len(rows)} rows")
    for k in links:
        if len(real.get(k, ())) < 2:
            errs.append(f"page {k}: {len(real.get(k, ()))} setting(s), its row goes on the main page")
    if picks != 1:
        errs.append(f"{picks} ID ROM entries")
    # every O bit read by the RTL
    reads = set()
    for hi, lo in re.findall(r"status\[(\d+)(?::(\d+))?\]", rtl):
        h = int(hi); l = int(lo or hi)
        if h - l < 32:
            reads.update(range(l, h + 1))
    for bit in sorted(o_bits - reads):
        errs.append(f"bit {bit} ({used[bit]}) not read by the RTL")
    rm = re.search(r"RESET_MASK = 64'h([0-9A-Fa-f_]+);", text)
    if not rm:
        errs.append("no RESET_MASK")
    else:
        mask = int(rm.group(1).replace("_", ""), 16)
        for bit in range(64):
            if mask >> bit & 1 and bit not in o_bits:
                errs.append(f"RESET_MASK bit {bit} is no O bit")
    for want in (".ld_rom(ioctl_download && ioctl_index[15:8] == 8'd0 && ioctl_index[5:0] == 6'd0),",
                 ".ld_file(ioctl_index[7:6]),"):
        if want not in text:
            errs.append(f"bootN.rom load: {want} missing")
    return errs


text = SRC.read_text()
if "--faults" not in sys.argv:
    e = check(text)
    print("\n".join(e) or "PASS conf_check: prefixes, menumask and polarity, status bits read, RESET_MASK, rows, slots, bootN.rom load")
    sys.exit(bool(e))
FAULTS = [
    ("D after P", '"D2P1O[33:32]', '"P1D2O[33:32]'),
    ("menumask index not driven", '"D2P1O[33:32]', '"D9P1O[33:32]'),
    ("menumask index past F", '"D2P1O[33:32]', '"DGP1O[33:32]'),
    ("menumask polarity", '"D2P1O[33:32]', '"d2P1O[33:32]'),
    ("hidden for greyed", '"D2P1O[33:32]', '"H2P1O[33:32]'),
    ("grey for not applicable", '"H5P1O[22:21]', '"D5P1O[22:21]'),
    ("HDMI and VGA rows on one bit", '"H5P1O[44:43]', '"H5P1O[22:21]'),
    ("two-digit index", '"HFR[0],Reset;"', '"H15R[0],Reset;"'),
    ("Apply and reset row gone", '"hFR[0],Apply and reset;",', ''),
    ("status bit used twice", '"P2O[48],Disk', '"P2O[35],Disk'),
    ("status bit not read", "cfg_guard(!status[48])", "cfg_guard(1'b1)"),
    ("RESET_MASK bit no O bit", "64'h0000_0700_001C_03E0", "64'h0000_0700_001C_03E1"),
    ("page with one setting", '"FC1,ROM,ID ROM;",', '"P3,BIOS;","P3FC1,ROM,ID ROM;",'),
    ("page with one setting and its separators", '"P4O[8],5 Automatic boot,Off,On;",\n\t"P4O[9],', '"O[8],5 Automatic boot,Off,On;",\n\t"O[9],'),
    ("disk hidden", '"S0,IMGHDARAW,SCSI 0 disk;"', '"H0S0,IMGHDARAW,SCSI 0 disk;"'),
    ("slot past VDNUM", '"S4,TAP,SCSI 5 tape;"', '"S5,TAP,SCSI 5 tape;"'),
    ("bootN.rom from any extension index", "ioctl_index[15:8] == 8'd0 && ioctl_index[5:0] == 6'd0", "ioctl_index[5:0] == 6'd0"),
    ("ID ROM pick at F index 2", '"FC1,ROM,ID ROM;"', '"FC2,ROM,ID ROM;"'),
    ("ID ROM pick taken at another index", "ioctl_index[5:0] == 6'd1)", "ioctl_index[5:0] == 6'd2)"),
    ("ID ROM entry gone", '"FC1,ROM,ID ROM;",', ''),
    ("bootN.rom to the wrong file", ".ld_file(ioctl_index[7:6])", ".ld_file(ioctl_index[1:0])"),
    ("page over 15 rows", '"P1-;",\n\t"P1O[39:38]', '"P1-;","P1-;","P1-;","P1-;",\n\t"P1O[39:38]'),
]
bad = 0
if check(text):
    print("FAIL conf_check faults: the source itself fails")
    sys.exit(1)
for what, old, new in FAULTS:
    ok = text.count(old) == 1 and check(text.replace(old, new))
    print(f"{'PASS caught' if ok else 'FAIL missed'}: {what}")
    bad += not ok
print(f"{'PASS' if not bad else 'FAIL'} conf_check faults: {len(FAULTS) - bad} of {len(FAULTS)} caught")
sys.exit(bad != 0)
