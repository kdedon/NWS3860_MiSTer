#!/usr/bin/env python3
"""Check the RAMs after synthesis, before the fit.
       post_map.py <.map.rpt> [entity=count ...]   default: those of the machine

Fails if
  - a memory with a ramstyle went into logic, or ce_ram's or ce_lutram's into
    another kind of RAM
  - one of their RAMs has not the depth and width of its parameters
  - a ce_lutram has more registers than its staging ones
  - Quartus ignored or changed a setting of their altdpram or altsyncram
  - an input of an altdpram is stuck or open
  - a register that stuck_vcc_ok.txt does not list is stuck at VCC
"""
import re, sys
from pathlib import Path

sys.dont_write_bytecode = True
import post_fit
from post_fit import ENTITIES, check_lost, memories, read, result, table

# settings that Quartus lists as given and then leaves out of its table
UNLISTED = {"LPM_TYPE", "INTENDED_DEVICE_FAMILY", "POWER_UP_UNINITIALIZED"}
MLAB = {"RAM_BLOCK_TYPE": "MLAB", "READ_DURING_WRITE_MODE_MIXED_PORTS": "DONT_CARE", "OUTDATA_REG": "UNREGISTERED",
        "INDATA_REG": "INCLOCK", "WRADDRESS_REG": "INCLOCK", "WRCONTROL_REG": "INCLOCK",
        "RDADDRESS_REG": "UNREGISTERED", "RDCONTROL_REG": "UNREGISTERED",
        **{f"{x}_ACLR": "OFF" for x in ("INDATA", "WRADDRESS", "WRCONTROL", "RDADDRESS", "RDCONTROL", "OUTDATA")}}
ENTITY = "Analysis & Synthesis Resource Utilization by Entity"


def settings(text):
    """instance: {parameter: value}, of every table of parameters"""
    out = {}
    for m in re.finditer(r"^; Parameter Settings for User Entity Instance: (\S+) *;\n(.*?)\n(?!\+|;)", text, re.S | re.M):
        rows = [[c.strip() for c in x.strip("; ").split(";")] for x in m[2].splitlines() if x.startswith(";")]
        out[m[1]] = {r[0]: r[1] for r in rows[1:] if len(r) > 1}
    return out


def given(text):
    """instance: {parameter: value}, as the source set them"""
    out = {}
    for m in re.finditer(r'Instantiated megafunction "([^"]+)" with the following parameter.*\n'
                         r'((?: *Info \(12134\).*\n)+)', text):
        out[m[1]] = {a.upper(): b for a, b in re.findall(r'Parameter "(\w+)" = "([^"]*)"', m[2])}
    return out


def check(text, entities=None):
    """the checks of the R3000's and 68030's ce_ram and ce_lutram; prints the result"""
    rows = table(text, "Analysis & Synthesis RAM Summary")
    if not rows:
        result(False, "no RAM Summary in the synthesis report")
        return
    rams = [dict(zip(rows[0], r)) for r in rows[1:] if len(r) > 5]
    result(*memories(text, ENTITY, [(r["Name"], r["Type"]) for r in rams], entities))
    check_lost(text)

    par, src, fails, shapes = settings(text), given(text), [], {}
    for inst, p in par.items():
        kind = re.search(r"(?:^|\|)(ce_ram|ce_lutram):[^|]+$", inst)
        if not kind:
            continue
        depth, width = str(2 ** int(p["AW"])), p["W"]
        mine = [r for r in rams if r["Name"].startswith(inst + "|")]
        want = int(p["R"]) * int(p["B"]) if kind[1] == "ce_lutram" else 1
        got = [(r["Port A Depth"], r["Port A Width"], r["Port B Depth"], r["Port B Width"]) for r in mine]
        # a bit that nobody reads goes away: a 64 KB D-cache has 4 color bits
        if kind[1] == "ce_lutram":
            got = [(depth, width) * 2 if g == (depth, str(int(width) - 1)) * 2 else g for g in got]
        if got != [(depth, width) * 2] * want:
            fails.append(f"{inst}: {want} of {depth} x {width} expected, got {[' x '.join(g[:2]) for g in got]}")
        for r in mine:
            key = (kind[1], "|".join(x.split(":")[-1] for x in inst.split("|")[-2:]), f"{r['Port A Depth']} x {r['Port A Width']}", r["Type"])
            shapes[key] = shapes.get(key, 0) + 1
    fails += [f"{x}: no parameters in the report" for k in ("ce_ram", "ce_lutram")
              for x in post_fit.instances(text, ENTITY).get(k, []) if x not in par]
    result(bool(shapes) and not fails, f"sizes: {sum(shapes.values())} RAMs of ce_ram and ce_lutram as their parameters say",
           fails + [f"{n} x {'  '.join(k)}" for k, n in shapes.items()])

    ent, fails, notes = table(text, ENTITY), [], []
    col, full = ent[0].index("Dedicated Logic Registers"), ent[0].index("Full Hierarchy Name")
    for r in ent[1:]:
        path = r[full].strip("|").split("|")
        n = int(r[col].split()[0])
        if path[-1].startswith("ce_lutram:"):
            p = next((v for k, v in par.items() if k == "|".join(path[1:])), None)
            most = int(p["B"]) * (1 + int(p["W"])) + int(p["AW"]) if p else 0
            (fails if n > most else notes).append(f"{'|'.join(path[-2:])}: {n} registers, {most} to stage a write")
        elif path[-1] in ("r3000_r3010:u_r3000", "r3000_r3010:u_r3k"):
            notes.append(f"{path[-1]}: {n} registers")
    result(bool(notes) and not fails, "no word of a ce_lutram in registers", fails + notes)

    fails, n = [], 0
    for inst, p in par.items():
        kind = re.search(r"\|(ce_ram|ce_lutram):[^|]+\|(altsyncram|altdpram):", inst) or \
            re.search(r"^(ce_ram|ce_lutram):[^|]+\|(altsyncram|altdpram):", inst)
        if not kind:
            continue
        n += 1
        # the messages show one instance of each size
        want = dict(src.get(inst) or next((v for k, v in src.items() if k.split("|")[-1].split(":")[0] == kind[2] and par.get(k) == p), {}))
        if not want:
            fails.append(f"{inst}: its settings are not in the messages")
        if kind[2] == "altdpram":
            want.update(MLAB)
        fails += [f"{inst}: {k} is {p.get(k, 'unknown to Quartus')}, {v} set"
                  for k, v in want.items() if p.get(k) != v and not (k in UNLISTED and k not in p)]
    fails += sorted({x.strip()[:200] for x in re.findall(r"^.*(?:Warning|Error) \(\d+\).*$", text, re.M)
                     if re.search(r"altdpram|altsyncram|ce_l?u?t?ram|dpram_", x) and "arameter" in x})
    result(n > 0 and not fails, f"settings of {n} altdpram and altsyncram as given", fails)

    stuck = []
    for m in re.finditer(r'^; Port Connectivity Checks: "([^"]*altdpram:[^"|]*)" *;\n(.*?)\n(?!\+|;)', text, re.S | re.M):
        if "ce_lutram:" not in m[1]:
            continue
        for line in m[2].splitlines():
            c = [x.strip() for x in line.strip("; ").split(";")]
            if re.match(r"(wren|data|wraddress|rdaddress|inclock)(\[|$)", c[0]):
                stuck.append(f"{m[1]}: {' '.join(c)}")
    result(not stuck, "no input of an altdpram stuck or open", stuck)


def bits(name):
    """x[0,2..3] -> x[0], x[2], x[3]"""
    m = re.search(r"\[(\d+(?:(?:,|\.\.)\d+)+)\]", name)
    if not m:
        return [name]
    out = []
    for part in m[1].split(","):
        a, _, b = part.partition("..")
        for i in range(int(a), int(b or a) + 1):
            out += bits(f"{name[:m.start()]}[{i}]{name[m.end():]}")
    return out


def check_vcc(text):
    """a set-only flag without reset turns into a constant 1"""
    if "; Registers Removed During Synthesis" not in text:
        result(False, "no table of removed registers in the synthesis report")
        return
    lines = Path(__file__).with_name("stuck_vcc_ok.txt").read_text().splitlines()
    ok = [re.compile(re.escape(p).replace(r"\*", ".*"))
          for x in lines if x.split("#")[0].strip() for p in bits(x.split("#")[0].strip())]
    found = {b for x in re.findall(r"^; ([^;]+?) *; Stuck at VCC\b", text, re.M) for b in bits(x.removeprefix("emu:emu|"))}
    new = sorted(x for x in found if not any(p.fullmatch(x) for p in ok))
    result(not new, "no new register stuck at VCC", new)


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    entities = {k: int(v) for k, v in (a.split("=") for a in sys.argv[2:])} or None
    text = read(Path(sys.argv[1]))
    check(text, entities)
    check_vcc(text)
    print("PASS post_map" if not post_fit.bad else f"FAIL post_map: {post_fit.bad} checks")
    return post_fit.bad != 0


if __name__ == "__main__":
    sys.exit(main())
