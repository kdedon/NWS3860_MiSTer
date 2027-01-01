#!/usr/bin/env python3
"""Check a finished build's reports.  post_fit.py <output dir> [revision]
       post_fit.py --area <.map.rpt or .fit.rpt>   prints the size of each entity

Fails if
  - a clock has negative slack, at any corner
  - a pattern of NWS3860.sdc finds nothing, or Quartus ignored one of its lines
  - a clock is illegal or a register has none
  - a PLL did not get the M, N, C and frequency of rtl/pll, or the timing analyzer counts with another clock
  - a memory with a ramstyle went into logic
  - a memory other than the boards' line RAMs and the palettes has two clocks
  - at any corner, a RAM port of the R3000, 68030 or SCC is neither gated by a clock enable
    nor timed at one clock with slack to spare
  - the register file's read path is late or not in the report
  - the report has no core clock path of one, two or four clocks
  - an SDRAM pin's register is not in its I/O cell
  - a path between the core clock and the pixel clock ends in anything but the
    first register of a news_sync, with one source, the line RAM, hps_io's
    measuring of the video, the OSD's picture or one of the framework's seven
    samplings of a vsync (VSYNCS); or a false path covers a
    register of the machine; or the list of them is missing
  - a setting of NWS3860.qsf for the core did not find its target
"""
import re, sys, tarfile
from collections import Counter
from fractions import Fraction
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent

# Patterns that may find nothing: registers with constant or unused values,
# which synthesis removes, and framework settings that some options leave out.
# ds_n_r drives only the 68030's data strobe, which n38_iop_cpu leaves open.
MAY_BE_EMPTY = re.compile(
    r"\|(halt_l|avec_l|br_l|bgack_l|ds_n_r|bg_n_r|cbreq_n_r|ecs_tog_n|dben_[rw][dr]_tn|status_n_r|refill_n_r)\*$"
    r"|^(LFB_EN|LFB_FLT|FREESCALE|HDMI_PR|lowlat|subcarrier)\*?$|^\*vga_osd\|")

# name in the fit report: output MHz, then M N C, as set or with the VCO halved
PLLS = {
    "emu:emu|pll:pll|": (Fraction(100), None),          # any whole M, N, C that give it
    "emu:emu|pll_vid:pll_pix|": (Fraction(10818, 100) * Fraction(1360, 1696), {(19, 1, 11)}),    # fractional: as it comes up
}

# What the analyzer makes of them: it cuts the oscillator's period to a whole
# picosecond, 11 x 1.047 ns for the pixel clock, 0.1 % on the safe side.
CLOCKS = {
    r"emu\|pll\|pll_inst\|altera_pll_i\|.*\[0\].*\|divclk": "100.0 MHz",
    r"emu\|pll_pix\|altera_pll_i\|.*divclk": "86.83 MHz",
}

# modules with memories, and how many of each the machine has
ENTITIES = {
    "r3000_cache": 2, "r3000_mmu": 1, "r3000_regfile": 1, "r3000_wbuf": 1, "r3000_cpu": 1, "r3010_fgr": 1,
    "news_net": 1, "kmin_scsi_ddr": 1,
    "ap030_cache": 2, "ap030_regfile": 1, "n38_core": 1, "news_dmac0266": 2, "news_dpram8": 2, "news_disk": 1,
    "news_fdc": 1, "news_nwb512": 1, "kmin_lance": 1, "news_sound": 1,
    "news_nwb225": 1, "news_fbscan": 1, "news_ramdac": 2,     # one Bt458 for each color board
}
if (REPO / "rtl/cpu/ce_ram.sv").exists():   # caches, TLB and the 68030's cache data share it
    ENTITIES.update(ce_ram=18)
    del ENTITIES["r3000_cache"], ENTITIES["r3000_mmu"]
if (REPO / "rtl/cpu/ce_lutram.sv").exists():    # the R3000's MLABs: 3 in the FGR, registers, colors, write buffer
    ENTITIES.update(ce_lutram=6)
    for x in ("r3000_regfile", "r3000_wbuf", "r3000_cpu", "r3010_fgr"):
        del ENTITIES[x]
COPIES = {("r3000_mmu", "ram"): 8}
LUTRAM_COPIES = {"r3010_fgr:u_fgr": 4, "r3000_regfile:u_rf": 2}
# groups that NWS3860.sdc gives more than one clock
CE_GROUP = re.compile(r"\|(r3000_r3010:u_r3000|ap030_top:u_cpu|kmin_scc:u_scc)\|")
PERIOD = 1000 / 100
FIRST_BUILD = 30022                         # ALMs
DUAL_CLOCK = re.compile(r"\|news_(nwb512:[^|]+\|altsyncram:line_ram|fbscan:[^|]+\|altsyncram:line_ram|ramdac:[^|]+\|altsyncram:pal_pix)")

bad = 0


def result(ok, what, detail=()):
    global bad
    bad += not ok
    print(("PASS " if ok else "FAIL ") + what)
    for d in detail:
        print("     " + d)


def read(p):
    if not p.exists():
        sys.exit(f"FAIL {p} not found")
    return p.read_text(errors="replace")


def table(text, title):
    """rows of a report's table, as lists of cells, the heading first"""
    m = re.search(r"^; " + re.escape(title) + r" *;\n(.*?)\n(?!\+|;)", text, re.S | re.M)
    if not m:
        return []
    return [[c.strip() for c in line.strip("; ").split(";")] for line in m[1].splitlines() if line.startswith(";")]


def ramstyles():
    """module: {memory: style}"""
    out = {}
    for p in sorted((REPO / "rtl").rglob("*.*v")):
        mod = None
        for line in p.read_text(errors="replace").splitlines():
            if m := re.match(r"\s*module\s+(\w+)", line):
                mod = m[1]
            m = re.search(r'ramstyle\s*=\s*"(M10K|MLAB)[^"]*"\s*\*\)\s*(?:logic|reg)\s*(?:\[[^\]]*\]\s*)*(\w+)\s*\[', line)
            if m and not line.lstrip().startswith("//"):
                out.setdefault(mod, {})[m[2]] = m[1]
    return out


def check_timing(summary, post):
    n, fails = 0, []
    for kind, slack in re.findall(r"^Type *: (.*)\nSlack *: (\S+)", summary, re.M):
        n += 1
        if float(slack) < 0:
            fails.append(f"{kind} {slack}")
    result(n > 0 and not fails, f"timing summary, {n} entries", fails)
    n, fails, worst = 0, [], {}
    for oc, kind, slack, clk in re.findall(r"^SLACK (\S+) (\w+) (\S+) (.*)", post, re.M):
        n += 1
        s = float(slack)
        worst[kind] = min(worst.get(kind, (s, oc, clk)), (s, oc, clk))
        if s < 0:
            fails.append(f"{oc} {kind} {s:.3f} {clk}")
    corners = len(set(re.findall(r"^SLACK (\S+)", post, re.M)))
    result(corners >= 2 and not fails, f"timing at {corners} corners, {n} entries",
           fails or [f"worst {k}: {s:.3f} at {oc}, {clk}" for k, (s, oc, clk) in worst.items()])


def check_sdc(post, sta, log):
    rows = re.findall(r"^SDC (\d+) (\w+) (\S+)", post, re.M)
    empty = [p for n, _, p in rows if n == "0"]
    missing = [p for p in empty if not MAY_BE_EMPTY.search(p)]
    result(bool(rows) and "\nEND" in post and not missing, f"NWS3860.sdc: {len(rows)} patterns find something",
           [f"nothing: {p}" for p in missing] or [f"{n:>6} {p}" for n, _, p in rows])
    # an ignored filter is judged above; an ignored command is not expected
    lines = {m for m in re.findall(r"^\s*(Warning \((?:332049|332054|332060|332087|332125|332158)\).*NWS3860\.sdc.*)", log, re.M)}
    lines |= {m for m in re.findall(r"^\s*((?:Critical Warning|Error).*NWS3860\.sdc.*)", log, re.M)}
    result(not lines, "no line of NWS3860.sdc ignored", sorted(x[:200] for x in lines))
    got = {r[0]: r[1:] for r in table(sta, "Unconstrained Paths Summary") if len(r) >= 3}
    vals = [got.get(k) for k in ("Illegal Clocks", "Unconstrained Clocks")]
    result(all(v and set(v) == {"0"} for v in vals), f"illegal and unconstrained clocks: {vals}")


def check_pll(fit):
    rows = table(fit, "PLL Usage Summary")
    plls, name = {}, None
    for r in rows:
        if r[0].endswith(("FRACTIONAL_PLL", "|fpll")):
            name = r[0]
            plls[name] = {}
        elif name and len(r) > 1 and r[0].startswith("--"):
            plls[name].setdefault(r[0].strip("- "), r[1])
    for want, (mhz, sets) in PLLS.items():
        got = [v for k, v in plls.items() if k.startswith(want)]
        if len(got) != 1:
            result(False, f"PLL {want} found {len(got)} times", plls)
            continue
        g = got[0]
        try:
            mnc = tuple(int(g[k]) for k in ("M Counter", "N Counter", "C Counter"))
            out = float(g["Output Clock Frequency"].split()[0])
        except (KeyError, ValueError) as e:
            result(False, f"PLL {want}: cannot read {e}", [str(g)])
            continue
        frac = g.get("PLL Fractional Division", "")
        k = Fraction(0) if frac == "N/A" else Fraction(re.sub(r"\s", "", frac) or "9")
        ok = (mnc in sets if sets else not k) and abs(out - float(mhz)) < 1e-3 and abs(50 * (mnc[0] + k) / (mnc[1] * mnc[2]) - mhz) < Fraction(1, 10**6)
        result(ok, f"PLL {want} M, N, C = {mnc}, {out} MHz, VCO {g.get('PLL VCO Frequency')}")


def check_clocks(sta):
    rows = table(sta, "Clocks")
    col = rows[0].index("Frequency") if rows else 0
    for want, mhz in CLOCKS.items():
        got = [r[col] for r in rows[1:] if re.fullmatch(want, r[0])]
        result(got == [mhz], f"timing analyzed at {' '.join(got) or 'no clock'}, {mhz} expected")


def instances(text, title):
    """entity: paths of its instances below the top"""
    inst = {}
    for r in table(text, title)[1:]:
        for c in r:
            if c.startswith("|"):
                path = c.split("|")[2:]
                if path:
                    inst.setdefault(path[-1].split(":")[0], []).append("|".join(path))
    return inst


def memories(text, title, rams, entities=None):
    """every memory with a ramstyle is in as many RAMs of that type as it has
    copies; rams: (name, type). Another type fails only for ce_ram and ce_lutram"""
    styles, inst = ramstyles(), instances(text, title)
    entities = ENTITIES if entities is None else entities
    fails, kinds, n = [], [], 0
    for mod, want in entities.items():
        if mod not in styles:
            fails.append(f"{mod}: no ramstyle in the source")
        found = inst.get(mod, [])
        if len(found) != want:
            fails.append(f"{mod}: {len(found)} in the design, {want} expected")
    for mod, mems in styles.items():
        for path in inst.get(mod, []) if entities is ENTITIES or mod in entities else []:
            for mem, style in mems.items():
                pat = re.compile(re.escape(path) + r"\|alt(?:syncram|dpram):(?:\w+(?:\[\d+\])?\.)*" + mem + r"(?:_rtl_|\[|__|\|)")
                hit = [x for x in rams if pat.search(x[0])]
                need = COPIES.get((mod, mem), 1)
                if mod == "ce_lutram":
                    need = LUTRAM_COPIES.get(("|" + path).split("|")[-2], 1)
                n += 1
                if len(hit) < need:
                    fails.append(f"{path}: {mem} in {len(hit)} RAMs, {need} expected")
                got = {"MLAB" if x[1] == "MLAB" else "M10K" for x in hit}
                if hit and got != {style}:
                    (fails if mod.startswith("ce_") else kinds).append(
                        f"{path}: {mem} is in {', '.join(sorted(got))}, {style} asked for")
    return not fails, f"memories: {n} with a ramstyle, all in RAM blocks", fails + kinds


def check_lost(mapr):
    styles = ramstyles()
    lost = []
    for path, why in re.findall(r'RAM logic "([^"]*)" is uninferred due to (.*?)(?: File:|$)', mapr, re.M):
        mod, _, mem = path.rpartition("|")
        mod = mod.split("|")[-1].split(":")[0]
        mem = mem.split(".")[-1].split("[")[0]
        if "emu:emu" in path:
            lost.append((mem in styles.get(mod, {}), f"{path}: {why}"))
    result(not any(x for x, _ in lost), "no memory with a ramstyle uninferred", [("! " if x else "  ") + m for x, m in lost])


def check_rams(mapr, fit):
    rows = table(fit, "Fitter RAM Summary")
    head = rows[0] if rows else []
    if "Clock Mode" not in head:
        result(False, "no Fitter RAM Summary")
        return
    rams = [dict(zip(head, r)) for r in rows[1:] if len(r) > 4]
    result(*memories(fit, "Fitter Resource Utilization by Entity", [(r["Name"], r["Type"]) for r in rams]))
    check_lost(mapr)
    two = [r["Name"] for r in rams if r["Clock Mode"] == "Dual Clocks" and r["Name"].startswith("emu:emu")]
    line = [x for x in two if DUAL_CLOCK.search(x)]
    result(len(line) == 4 and len(two) == 4, "four memories with two clocks, the line RAMs and the palettes", two)
    blocks = Counter()
    for r in rams:
        if r.get("M10K blocks", "").isdigit():
            blocks["core" if r["Name"].startswith("emu:emu") else "framework"] += int(r["M10K blocks"])
    print(f"     M10K blocks: {dict(blocks)}")


def ram_functions(path):
    """generated RAM function: (port registers gated, description)"""
    out = {}
    if not path.exists():
        return out
    with tarfile.open(path) as tar:
        for m in tar:
            if not m.isfile():
                continue
            text = tar.extractfile(m).read().decode(errors="replace")
            name = Path(m.name).stem
            par = dict(re.findall(r'^\s*(CLK[01]_(?:INPUT|CORE)_CLOCK_ENABLE) = "(\w+)"', text, re.M))
            wired = dict(re.findall(r"^\s*(?:ram_block\w*|lutrama)\[[\d.]*\]\.(\w+) = (.*?);", text, re.M | re.S))
            if name.startswith("dpram"):    # an MLAB's address and data have no enable
                out[name] = (False, f"MLAB, ena0 = {wired.get('ena0', 'none')[:20]}")
                continue
            clocks = [c for c in "01" if c == "0" or "clk1" in wired]
            gate = [par.get(f"CLK{c}_INPUT_CLOCK_ENABLE", "none") for c in clocks]
            core = [par.get(f"CLK{c}_CORE_CLOCK_ENABLE", "none") for c in clocks]
            ok = all(g in wired and not re.match(r'(B"1+"|VCC)', wired[g]) for g in gate)
            out[name] = (ok, f"input clock enable {'/'.join(gate)}, core {'/'.join(core)}")
    return out


def pin_table(post):
    """RAM pins by module and kind of pin, over all corners"""
    pins, over = {}, {}
    for s, ns, n, ram, _, port in re.findall(r"^RAMIN (\S+) (\S+) (\d+) (\S+) (\S+) (\S+)$", post, re.M):
        kind = next((v for k, v in {"ENABLE": "clock enable", "VIRTUALREG": "write enable", "_we_": "write enable",
                                    "DATAIN": "write data", "datain": "write data", "PORTAADDRESS": "write address",
                                    "porta_address": "write address", "portb_address": "read address"}.items() if k in port), port)
        part = [x for x in ram.split("|") if not x.startswith(("ce_ram:", "ce_lutram:", "alt"))][-1].split(":")[0]
        key = ("M10K" if "altsyncram:" in ram else "MLAB", CE_GROUP.search(ram + "|")[1].split(":")[0], part, kind)
        if kind == "clock enable":      # from anywhere, below
            continue
        p = pins.setdefault(key, {})
        q = p.get((ram, port, ns), (float("inf"), 0.0, 0))
        p[ram, port, ns] = (min(q[0], float(s)), max(q[1], float(ns)), max(q[2], int(n)))
    for s, ns, n, group in re.findall(r"^RAMEN (\S+) (\S+) (\d+) (\S+) ", post, re.M):
        key = ("M10K", group.split(":")[0], "all", "clock enable")
        q = over.get(key, (float("inf"), 0.0, 0))
        over[key] = (min(q[0], float(s)), max(q[1], float(ns)), max(q[2], int(n)))
    for k, p in pins.items():
        over[k] = (min(x[0] for x in p.values()), max(x[1] for x in p.values()), sum(x[2] for x in p.values()))
    corners = len(set(re.findall(r"^SLACK (\S+)", post, re.M)))
    runs = len(re.findall(r"^RAMREG r3000_r3010:", post, re.M))
    result(corners and runs == corners, f"RAM pins at {runs} of {corners} corners, worst slack at the clocks allowed")
    print(f"     {'':5}{'group':14}{'module':15}{'pin':15}{'pins':>6}{'clocks':>7}{'slack':>8}")
    for (kind, group, part, pin), (s, ns, n) in sorted(over.items(), key=lambda x: (x[0][1], x[0][0], x[0][2], x[0][3])):
        print(f"     {kind:5}{group:14}{part:15}{pin:15}{n:6}{ns / PERIOD:7.0f}{s:8.3f}")


def check_ram_ports(fit, post, funcs):
    """a port's registers are gated, or every path into them has one clock and meets it"""
    rows = table(fit, "Fitter RAM Summary")
    names = [r[0] for r in rows[1:] if len(r) > 4 and CE_GROUP.search(r[0])]
    timed = {}
    for s, ns, n, ram, _, port in re.findall(r"^RAMIN (\S+) (\S+) (\d+) (\S+) (\S+) (\S+)$", post, re.M):
        timed.setdefault(ram, []).append((float(s), float(ns), int(n), port))
    enables = {}
    for s, ns, group in re.findall(r"^RAMEN (\S+) (\S+) \d+ (\S+) ", post, re.M):
        enables.setdefault(group, []).append((float(s), float(ns)))
    for group, what in (("r3000_r3010:u_r3000", "R3000"), ("ap030_top:u_cpu", "68030")):
        bad_rams, good = Counter(), Counter()
        mine = [x for x in names if f"|{group}|" in x]
        for name in mine:
            path, func = name.split("|")[:-2], name.split("|")[-2].split(":")[0]
            ent, path = path[-2], "|".join(path)
            gated, how = funcs.get(func, (False, "RAM function not kept"))
            ports = timed.get(path, [])
            late = [p for p in ports if p[1] > PERIOD * 1.02 or p[0] < 0]
            slow_en = [p for p in late if "ENABLE" in p[3]]
            pins = {k: max((p[2] for p in ports if k in p[3]), default=0) for k in ("ADDRESS", "DATAIN", "VIRTUALREG")}
            if gated and slow_en:
                bad_rams[f"{ent}: {how}, {slow_en[0][3]} has {slow_en[0][1]} ns, slack {slow_en[0][0]:.3f}"] += 1
            elif gated:
                good[f"{ent}: {how}"] += 1
            elif not ports:
                bad_rams[f"{ent}: {how}, its ports not in the timing report"] += 1
            elif how.startswith("MLAB") and (not pins["DATAIN"] or pins["DATAIN"] != pins["VIRTUALREG"] or
                                             not pins["ADDRESS"] or pins["ADDRESS"] % pins["DATAIN"]):
                # one data pin and one write enable (VIRTUALREG) for each bit
                bad_rams[f"{ent}: {how}, pins without a path: " + ", ".join(f"{v} {k}" for k, v in pins.items())] += 1
            elif late:
                s, ns, _, port = min(late, key=lambda p: p[0] - p[1])
                bad_rams[f"{ent}: {how}, {port} has {ns} ns, slack {s:.3f}"] += 1
            else:
                good[f"{ent}: {how}, at one clock slack {min(ports)[0]:.3f}"] += 1
        en = enables.get(group, [])
        if not en or min(en)[0] < 0 or max(x[1] for x in en) > PERIOD * 1.02:
            bad_rams["clock enables: " + (f"{max(x[1] for x in en)} ns, slack {min(en)[0]:.3f}" if en else "not in the timing report")] += 1
        result(bool(mine) and not bad_rams,
               f"RAM ports of the {what}: {sum(good.values())} of {len(mine)} RAMs are gated or timed at one clock",
               [f"{n} x {k}" for k, n in (bad_rams or good).items()])
    other = [x for x in names if not re.search(r"\|(r3000_r3010:u_r3000|ap030_top:u_cpu)\|", x)]
    result(not other, "no RAM in the SCC", other)
    pin_table(post)


def check_read(post):
    """the register file's read path, two clocks"""
    rows = re.findall(r"^READ (\S+) (\S+) (\S+) -> (\S+)$", post, re.M)
    to = {r[3].split("|")[-1].split("[")[0] for r in rows}
    result(to == {"e_rs_v", "e_rt_v"} and all(float(r[0]) >= 0 for r in rows), "register file read into e_rs_v and e_rt_v",
           [f"slack {float(s):.3f} of {ns} ns, {'|'.join(a.split('|')[-2:])} -> {b.split('|')[-1]}" for s, ns, a, b in rows]
           or ["not in the timing report"])


def check_core(post):
    """the worst paths of the core clock by the clocks they have"""
    rows = re.findall(r"^CORE (\d+) (\S+) (\S+) -> (\S+)$", post, re.M)
    worst = {}
    for k, s, a, b in rows:
        worst.setdefault(int(k), (float(s), f"{'|'.join(a.split('|')[-2:])} -> {'|'.join(b.split('|')[-2:])}"))
    result({1, 2, 4} <= set(worst) and all(s >= 0 for s, _ in worst.values()), "core clock, worst path by clocks allowed",
           [f"{k} clocks: {s:.3f}, {path}" for k, (s, path) in sorted(worst.items())])


# where a checked path between the two clocks may end: (kind, from, to). A
# read from a RAM with two clocks starts at the pins of its write port.
CROSSINGS = (
    ("news_sync", r"", r"\|news_sync:[^|]+\|s\[0\]$"),
    ("line RAM", r"\|news_nwb512:[^|]+\|altsyncram:line_ram\w*\|ram$", r"\|news_nwb512:[^|]+\|(ram_q|pix_sr)\["),
    ("line RAM", r"\|news_fbscan:[^|]+\|altsyncram:line_ram\w*\|ram$", r"\|news_fbscan:[^|]+\|(ram_q|ram_q2)\["),
    ("palette", r"\|news_ramdac:[^|]+\|altsyncram:pal_pix\w*\|ram$", r"\|news_ramdac:[^|]+\|"),
    ("video measuring", r"", r"\|hps_io:hps_io\|video_calc:video_calc\|"),
    ("OSD picture", r"^osd:vga_osd\|altsyncram:osd_buffer\w*\|ram$", r"^osd:vga_osd\|"),
)

# The framework samples two vsyncs on the core clock without a synchroniser of
# two flops. Each is one wire that changes twice a frame and stays for lines.
# (from, to): why it may be. Whole names, but for the mark of a copy that the
# fitter made of the source: anything else that ends there fails.
COPY = re.compile(r"~(_Duplicate(_\d+)?|DUPLICATE)$")
COUNT = "frame counter: takes a level that two clocks running agree on"
WAIT = "HDMI vsync, when direct video puts the core's own on it: "


def vsyncs(vs):
    return {
        (vs, "vs_r"): COUNT + ", its first clock",
        (vs, "vs_old"): COUNT + ", the comparison",
        ("sync_fix:sync_v|pol", "vs_r"): COUNT + "; the sign of vsync, steady after the first frame",
        ("sync_fix:sync_v|pol", "vs_old"): COUNT + ", the comparison; the sign of vsync",
        ("hdmi_out_vs", "vs_d0"): WAIT + "ends a wait for the next frame, first clock",
        ("hdmi_out_vs", "vs_d1"): WAIT + "the same, the comparison of two clocks",
        ("hdmi_out_vs", "vsd"): WAIT + "a new HDMI mode starts at its edge, two flops",
    }


VSYNCS = vsyncs("emu:emu|n38_top:u_top|n38_core:u_core|vid_vs")
# news_syncs each way: dimmer 2, each Bt458's read mask 8, board 2, frame buffer on 1, turned 2, each
# board's park 2, VESA timing 2, the OSD's aspect, scale and border 6 and direct video 1;
# a line number, vsync and parked of each board, the color board's frame base,
# and the scaler's vertical blanking (FB_VBL, in clk_vid); the scaler's side by side 1
SYNCS = {"core pixel": 36, "pixel core": 25}


def check_crossings(post):
    """every register pair between the core clock and the pixel clock"""
    parts = re.split(r"^CDC (\d+) (core pixel|pixel core)$", post, flags=re.M)
    fails = re.findall(r"^CDCERR .*", post, re.M)
    lists = {way: (int(n), re.findall(r"^CROSS (timed|cut) (\S+) -> (\S+)$", text, re.M))
             for n, way, text in zip(parts[1::3], parts[2::3], parts[3::3])}
    kinds = Counter()
    for way, syncs in SYNCS.items():
        n, pairs = lists.get(way, (0, []))
        if not n or n != len(pairs):
            fails.append(f"{way}: {len(pairs)} of {n} pairs listed")
        into = {}
        for how, a, b in pairs:
            kind = next((k for k, x, y in CROSSINGS if re.search(x, a) and re.search(y, b)), None)
            if (COPY.sub("", a), b) in VSYNCS:
                kind = "the framework's sampling of a vsync"
            elif how == "cut":
                # named in a false path: only the framework and its settings
                kind = None if "|n38_top:" in a + b else "cut, framework"
            elif kind == "news_sync":
                into.setdefault(b, set()).add(a)
            if kind:
                kinds[f"{way}: {kind}"] += 1
            else:
                fails.append(f"{way}, {how}: {a} -> {b}")
        if len(into) != syncs:
            fails.append(f"{way}: {len(into)} news_sync found, {syncs} expected")
        fails += [f"{way}: {b} has {len(x)} sources, {', '.join(sorted(x)[:3])}" for b, x in into.items() if len(x) > 1]
    more = [f"and {len(fails) - 40} more"] if len(fails) > 40 else []
    result(not fails, "paths between core and pixel clock end in a synchroniser, a two-clock RAM or the framework's measuring",
           fails[:40] + more or [f"{n:6} {k}" for k, n in sorted(kinds.items())])


def check_sdram(fit):
    """the registers of the SDRAM pins are in the I/O cells"""
    want = {**{f"SDRAM_A[{i}]": 0 for i in range(13)}, **{f"SDRAM_DQ[{i}]": 1 for i in range(16)},
            **{f"SDRAM_{x}": 0 for x in ("BA[0]", "BA[1]", "DQML", "DQMH", "nCS", "nRAS", "nCAS", "nWE", "CLK")}}
    pins = {}
    for title in ("Output Pins", "Bidir Pins"):
        rows = table(fit, title)
        for r in rows[1:]:
            if len(r) > 4:
                pins[r[0]] = dict(zip(rows[0], r))
    fails = []
    for pin, both in want.items():
        for col in ["Output Register"] + both * ["Input Register", "Output Enable Register"]:
            if pins.get(pin, {}).get(col) != "yes":
                fails.append(f"{pin}: {col} {pins.get(pin, {}).get(col)}")
    result(not fails, f"SDRAM: registers of {len(want)} pins in I/O cells", fails)


def check_qsf(fit):
    # columns: name, ignored entity, ignored from, ignored to, value, source
    rows = [r for r in table(fit, "Ignored Assignments") if any("n38_" in c or "pll_pix" in c for c in r)]
    result(not rows, "every setting for the core found its target", [" ; ".join(r) for r in rows])


def alms(fit):
    """size of the whole design, beside the first build's"""
    m = re.search(r"Logic utilization \(in ALMs\) *; *([\d,]+) */ *([\d,]+)", fit)
    n, of = (int(x.replace(",", "")) for x in m.groups()) if m else (0, 0)
    result(bool(m), f"area: {n:,} of {of:,} ALMs, {n - FIRST_BUILD:+,} to the first build's {FIRST_BUILD:,}")


def area(rpt, depth=8):
    """the entity table, cut to the columns and levels of interest"""
    text = read(rpt)
    rows = table(text, "Fitter Resource Utilization by Entity") or \
        table(text, "Analysis & Synthesis Resource Utilization by Entity")
    if not rows:
        return
    full = rows[0].index("Full Hierarchy Name")
    cols = [i for i, h in enumerate(rows[0]) if re.match(r"ALMs needed|Combinational ALUTs|LC Comb|Dedicated Logic Reg|LC Reg"
                                                         r"|Block Memory Bits|M10Ks|DSP Blocks", h)]
    print(" ".join(f"{rows[0][i][:20]:>20}" for i in cols))
    for r in rows[1:]:
        path = r[full].strip("|").split("|")
        if len(path) <= depth:
            print(" ".join(f"{r[i]:>20}" for i in cols) + "  " + "  " * (len(path) - 1) + path[-1])


def main():
    if len(sys.argv) == 3 and sys.argv[1] == "--area":
        return area(Path(sys.argv[2]))
    d = Path(sys.argv[1]) if len(sys.argv) > 1 else sys.exit(__doc__)
    rev = sys.argv[2] if len(sys.argv) > 2 else "NWS3860"
    fit, mapr, sta = (read(d / f"{rev}.{x}.rpt") for x in ("fit", "map", "sta"))
    post = read(d / f"{rev}.post_fit.txt")
    check_timing(read(d / f"{rev}.sta.summary"), post)
    check_sdc(post, sta, read(d / f"{rev}_flow.log"))
    check_pll(fit)
    check_clocks(sta)
    check_rams(mapr, fit)
    check_ram_ports(fit, post, ram_functions(d / f"{rev}.ram_tdf.tar.gz"))
    check_read(post)
    check_core(post)
    check_crossings(post)
    check_sdram(fit)
    check_qsf(fit)
    alms(fit)
    print("PASS post_fit" if not bad else f"FAIL post_fit: {bad} checks")
    return bad != 0


if __name__ == "__main__":
    sys.exit(main())
