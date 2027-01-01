#!/usr/bin/env python3
"""Each bench must fail on each of these faults, one at a time. Builds in obj_faults."""
import shutil, subprocess, sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
RTL_FILES = ["news/news_nwb225.sv", "news/news_qpdm.sv", "news/news_fbscan.sv", "news/news_ramdac.sv",
             "news/news_sync.sv", "dec/ddr_arb.sv", "news/news_cmap.sv", "news/news_fbpal.sv"]
FAULTS = [  # what, target (run or ascal), file, old, new
    ("tail of a line from pixel 1288", "run", "rtl/news/news_cmap.sv", "a[7:0] >= 8'd160", "a[7:0] >= 8'd161"),
    ("NWB-251 left half on the NWB-225A's", "run", "rtl/news/news_cmap.sv", "(tail ? 9'd256 : 9'd160)", "(tail ? 9'd256 : 9'd0)"),
    ("NWB-225A tail over the NWB-251's left", "run", "rtl/news/news_cmap.sv", "(tail ? 9'd160 : 9'd0)", "(tail ? 9'd128 : 9'd0)"),
    ("lines 2048 bytes apart", "run", "rtl/news/news_cmap.sv", "{10'd0, a[17:8], col}", "{11'd0, a[17:8], col[7:0]}"),
    ("interleave off", "run", "rtl/news/news_cmap.sv", "p    = inter && hit ?", "p    = 1'b0 && hit ?"),
    ("engine bursts across pixel 1280, up", "run", "rtl/news/news_nwb225.sv", "x < 7'd80 ? 7'd79 - x : ~x", "~x"),
    ("engine bursts across pixel 1280, down", "run", "rtl/news/news_nwb225.sv", "x >= 7'd80 ? x - 7'd80 : x", "x"),
    ("QPDM bursts across pixel 1280", "run", "rtl/news/news_qpdm.sv", "split && w < 8'd160", "1'b0 && w < 8'd160"),
    ("NWB-251's colors at 0-255", "run", "rtl/news/news_fbpal.sv", "{wide && pb, pa, pd}", "{1'b0, pa, pd}"),
    ("scaler line of 2304", "ascal", "sys/sys_top.v", ".OHRES(2560),", ""),
    ("one palette for the whole line", "ascal", "sys/ascal.vhd", "pal2_mem(to_integer(pal_hi & pal_idx(7 DOWNTO 0)))",
     "pal2_mem(to_integer('0' & pal_idx(7 DOWNTO 0)))"),
    ("upper half from column 1279", "ascal", "sys/ascal.vhd", "o_palx>=1280", "o_palx>=1279"),
    ("upper half from column 1281", "ascal", "sys/ascal.vhd", "o_palx>=1280", "o_palx>=1281"),
    ("column count not restarted a line", "ascal", "sys/ascal.vhd", "IF o_pclr3='1' THEN", "IF false THEN"),
    ("pixels not counted", "ascal", "sys/ascal.vhd", "\t\t\t\t\t\to_shk<='1';\n", ""),
]


def run(n):
    what, target, f, old, new = FAULTS[n]
    d = HERE / "obj_faults" / str(n)
    shutil.rmtree(d, ignore_errors=True)
    for x in RTL_FILES:
        (d / "rtl" / x).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(ROOT / "rtl" / x, d / "rtl" / x)
    (d / "sys").mkdir(parents=True)
    for x in ("ascal.vhd", "sys_top.v"):
        shutil.copy(ROOT / "sys" / x, d / "sys" / x)
    p = d / f
    s = p.read_text()
    if s.count(old) != 1:
        return f"FAIL {what}: {s.count(old)} places"
    p.write_text(s.replace(old, new))
    try:
        r = subprocess.run(["make", "-s", target, f"OBJ={d}/obj", f"RTL={d}/rtl", f"SYS={d}/sys"], cwd=HERE,
                           capture_output=True, text=True, timeout=3600)
        out, failed = r.stdout + r.stderr, r.returncode != 0
    except subprocess.TimeoutExpired:
        out, failed = "time over", True
    shutil.rmtree(d, ignore_errors=True)
    if not failed:
        return f"FAIL missed: {what}"
    if "does not build" in out or "Error" in out and target == "run" and "FAIL" not in out:
        return f"FAIL {what}: does not build\n{out[-400:]}"
    return f"PASS caught: {what}"


only = [int(a) for a in sys.argv[1:]] or range(len(FAULTS))
res = [run(n) for n in only]
print("\n".join(res))
bad = sum(not r.startswith("PASS") for r in res)
print(f"{'PASS' if not bad else 'FAIL'} three faults: {len(res) - bad} of {len(res)} caught")
shutil.rmtree(HERE / "obj_faults", ignore_errors=True)
sys.exit(bad != 0)
