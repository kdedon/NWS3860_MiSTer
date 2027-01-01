#!/usr/bin/env python3
"""The fbsize bench must fail on each of these faults. Builds in obj_faults."""
import shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
RTL = HERE.parents[2] / "rtl" / "news"
FILES = ["news_border_pkg.sv", "news_fbsize.sv"]
FAULTS = [  # what, file, old, new
    ("NWB-512 back porch left out", "news_border_pkg", "M_HB = 64 + 130", "M_HB = 64"),
    ("NWB-512 vertical porches symmetric 19", "news_border_pkg", "M_VB = 3 + 36", "M_VB = 38"),
    ("turned porches of the upright board", "news_border_pkg", "T_HB = 144 + 160,      T_VB = 107 + 130", "T_HB = 3 + 36,      T_VB = 64 + 130"),
    ("NWB-225A front porch left out", "news_border_pkg", "C_HB = 16 + 32", "C_HB = 32"),
    ("VESA window ignored", "news_border_pkg", "window = vesa ? {V_OW, V_OH} : {M_OW, M_OH};", "window = {M_OW, M_OH};"),
    ("VESA porches with the sync", "news_border_pkg", "V_HB = 48 + 248", "V_HB = 48 + 112 + 248"),
    ("extended: wrong factor", "news_fbsize", "fits(ph, hdmi_h, 3'd3, 3'd2)) e <= 3'd3;", "fits(ph, hdmi_h, 3'd3, 3'd2)) e <= 3'd2;"),
    ("extended: the porches made to fit", "news_fbsize", "fits(pw, hdmi_w, 3'd5, 3'd4) && fits(ph, hdmi_h, 3'd5, 3'd4)", "fits(ww, hdmi_w, 3'd5, 3'd4) && fits(wh, hdmi_h, 3'd5, 3'd4)"),
    ("extended: larger than the screen", "news_fbsize", "else if (fits(pw, hdmi_w, 3'd1, 3'd1) && fits(ph, hdmi_h, 3'd1, 3'd1)) e <= 3'd1;\n    else e <= 3'd0;", "else e <= 3'd1;"),
    ("extended as on", "news_fbsize", "if (border[1] && e != 3'd0) begin", "if (1'b0 && e != 3'd0) begin"),
    ("whole times past the display", "news_fbsize", "else if (wh <= hdmi_h && ww <= hdmi_w) k <= 2'd1;", "else k <= 2'd1;"),
    ("border left out of the whole times", "news_fbsize", "{ww, wh} = border != 2'd0 ? m : {pw, ph};", "{ww, wh} = {pw, ph};"),
    ("normal with a border stretched", "news_fbsize", "if (!second) nh <= res[11:0];", "if (!second) nh <= hdmi_h;"),
]


def run(n):
    what, f, old, new = FAULTS[n]
    d = HERE / "obj_faults" / str(n)
    shutil.rmtree(d, ignore_errors=True)
    d.mkdir(parents=True)
    for x in FILES:
        shutil.copy(RTL / x, d / x)
    p = d / f"{f}.sv"
    s = p.read_text()
    if s.count(old) != 1:
        return f"FAIL {what}: {s.count(old)} places"
    p.write_text(s.replace(old, new))
    sz = f"{d}/news_border_pkg.sv {d}/news_fbsize.sv {HERE.parents[2]}/sys/math.sv"
    out = ""
    for tgt in ("size",):
        r = subprocess.run(["make", "-s", tgt, f"SZ={sz}", f"OBJ_SZ={d}/obj_sz", f"LOG={d}"], cwd=HERE, capture_output=True, text=True)
        out += r.stdout
    shutil.rmtree(d, ignore_errors=True)
    lines = out.splitlines()
    caught = any(x.startswith("FAIL") for x in lines) or not any(x.startswith("PASS") for x in lines)
    return f"{'PASS caught' if caught else 'FAIL missed'}: {what}"


with ThreadPoolExecutor(2) as pool:
    res = list(pool.map(run, range(len(FAULTS))))
print("\n".join(res))
shutil.rmtree(HERE / "obj_faults", ignore_errors=True)
bad = sum(not x.startswith("PASS") for x in res)
print(f"{'PASS' if not bad else 'FAIL'} faults: {len(res) - bad} of {len(res)} caught")
sys.exit(bad != 0)
