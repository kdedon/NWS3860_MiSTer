#!/usr/bin/env python3
"""clk_video.py [emu source]: CLK_VIDEO must be a PLL's output itself, as
sys_top's clock select blocks take only those. Follows plain assigns from
CLK_VIDEO to a net, which must be an outclk of a PLL (a module that
instantiates altera_pll) and an output of nothing else. --faults: the
check must fail on each planted fault."""
import re, sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]


def strip(s):
    return re.sub(r"//[^\n]*|/\*.*?\*/", "", s, flags=re.S)


def modules():
    """module name: (source, is a PLL)"""
    out = {}
    for f in [*REPO.glob("rtl/**/*.v"), *REPO.glob("rtl/**/*.sv"), *REPO.glob("sys/*.v"), *REPO.glob("sys/*.sv")]:
        s = strip(f.read_text(errors="replace"))
        for m in re.finditer(r"\bmodule\s+(\w+)(.*?)\bendmodule\b", s, re.S):
            out.setdefault(m[1], (m[2], re.search(r"\baltera_pll\s", m[2]) is not None))
    return out


def direction(body, port):
    m = re.search(r"\b(input|output|inout)\b[^;,)]*?\b" + re.escape(port) + r"\b", body)
    return m[1] if m else None


def check(src, mods):
    s = strip(src)
    fails = []
    m = re.search(r"\bassign\s+CLK_VIDEO\s*=\s*([^;]*);", s)
    if not m:
        return ["no assign to CLK_VIDEO"]
    net, seen = m[1].strip(), {"CLK_VIDEO"}
    while True:
        if not re.fullmatch(r"\w+", net):
            return [f"CLK_VIDEO is an expression: {net}"]
        if net in seen:
            return [f"assigns loop at {net}"]
        seen.add(net)
        a = re.findall(r"\bassign\s+" + net + r"\s*=\s*([^;]*);", s)
        if len(a) > 1:
            return [f"{net}: {len(a)} assigns"]
        if not a:
            break
        net = a[0].strip()
    if re.search(r"\balways\b[^;]*?\b" + net + r"\s*<?=", s):
        fails.append(f"{net}: a register")
    plls = 0
    # instances: module [#(...)] name ( ... );
    for inst in re.finditer(r"\b(\w+)\s*(?:#\s*\((?:[^()]|\([^()]*\))*\)\s*)?(\w+)\s*\(((?:[^()]|\((?:[^()]|\([^()]*\))*\))*)\)\s*;", s):
        mod, name, conns = inst[1], inst[2], inst[3]
        for c in re.finditer(r"\.(\w+)\s*\(\s*" + net + r"\s*\)", conns):
            port = c[1]
            if mod not in mods:
                fails.append(f"{net}: on {name}.{port} of {mod}, which is not found")
                continue
            body, is_pll = mods[mod]
            d = direction(body, port)
            if d == "input":
                continue
            if is_pll and re.fullmatch(r"outclk_\d+", port):
                plls += 1
            else:
                fails.append(f"{net}: driven by {name}.{port} of {mod}, not a PLL's output")
    if plls != 1:
        fails.append(f"{net}: {plls} PLL outputs drive it, 1 expected")
    return fails


FAULTS = [  # what, old, new
    ("through a clock gate (the pixel clock module's output)",
     ".outclk_0(clk_pix),", ".outclk_0(pix_raw),\n\t.clk_pix_out(),"),
    ("an expression", "assign CLK_VIDEO = clk_pix;", "assign CLK_VIDEO = clk_pix & pix_en;"),
    ("from a register", "assign CLK_VIDEO = clk_pix;", "reg clk_div;\nalways @(posedge clk) clk_div <= !clk_div;\nassign CLK_VIDEO = clk_div;"),
    ("through an alias to a module output", "assign CLK_VIDEO = clk_pix;",
     "wire v_clk;\nassign CLK_VIDEO = v_clk;\nnews_sync u_x (.clk(clk), .d(clk_pix), .q(v_clk));"),
    ("the PLL's lock", ".outclk_0(clk_pix),", ".outclk_0(),\n\t.locked(clk_pix),"),
]


def main():
    mods = modules()
    if sys.argv[1:2] == ["--faults"]:
        src = (REPO / "NWS3860.sv").read_text()
        bad = 0
        for what, old, new in FAULTS:
            if src.count(old) != 1:
                print(f"FAIL {what}: {src.count(old)} places"); bad += 1; continue
            f = check(src.replace(old, new), mods)
            print(f"{'PASS caught' if f else 'FAIL missed'}: {what} ({f[0] if f else ''})")
            bad += not f
        print(f"{'PASS' if not bad else 'FAIL'} clk_video faults: {len(FAULTS) - bad} of {len(FAULTS)} caught")
        return bad != 0
    path = Path(sys.argv[1]) if len(sys.argv) > 1 else REPO / "NWS3860.sv"
    f = check(path.read_text(), mods)
    for x in f:
        print(f"  {x}")
    print(f"{'FAIL' if f else 'PASS'} CLK_VIDEO is a PLL's output")
    return bool(f)


sys.exit(main())
