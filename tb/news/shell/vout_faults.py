#!/usr/bin/env python3
"""make vout must fail on each of these faults in copies of NWS3860.sv. Builds in obj_voutf."""
import os, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
NWS = HERE.parents[2] / "NWS3860.sv"
FAULTS = [  # what, old, new
    ("analog color changed by the border", "assign VGA_R  = vid_r;", "assign VGA_R  = vid_r | {6'd0, bd_v};"),
    ("DE widened by the border", ".VGA_DE_IN(de),", ".VGA_DE_IN(de || bd_v != 2'd0 && !hs),"),
    ("vsync changed by the border", "assign VGA_VS = vs;", "assign VGA_VS = vs ^ (bd_v != 2'd0 && de);"),
    ("no border on HDMI", "!(fb_on_pix || border != 2'd0)", "!fb_on_pix"),
    ("Border not greyed", "status[11:10] != 2'd0 || hb", "1'b0 || hb"),
    ("VESA: clock not set", "pix108 <= !color & status[36];", "pix108 <= 1'b0;"),
    ("VESA: set with the NWB-225A on analog", "pix108 <= !color & status[36];", "pix108 <= status[36];"),
    ("VGA timing not greyed", "no_rot, vid != 2'd0, status[11:10]", "no_rot, 1'b0, status[11:10]"),
    ("Mono rotate not greyed", "fit != 3'd3, no_rot,", "fit != 3'd3, 1'b0,"),
    ("VESA: window ignored on HDMI", ".vesa(vesa_v && !fb_on_pix && !wide)", ".vesa(1'b0)"),
]


def run(n):
    what, old, new = FAULTS[n]
    d = HERE / "obj_voutf" / str(n)
    shutil.rmtree(d, ignore_errors=True)
    d.mkdir(parents=True)
    s = NWS.read_text()
    if s.count(old) != 1:
        return f"FAIL {what}: {s.count(old)} places"
    (d / "NWS3860.sv").write_text(s.replace(old, new))
    r = subprocess.run(["make", "-s", "vout", f"NWS={d}/NWS3860.sv", f"VOUT={d}/obj"], cwd=HERE,
                       capture_output=True, text=True)
    lines = r.stdout.splitlines()
    built = any(x.startswith(("PASS tb_vout", "FAIL tb_vout")) for x in lines)
    shutil.rmtree(d, ignore_errors=True)
    if not built:
        return f"FAIL {what}: did not build or run"
    caught = r.returncode != 0 and any(x.startswith("FAIL tb_vout") for x in lines)
    return f"{'PASS caught' if caught else 'FAIL missed'}: {what}"


with ThreadPoolExecutor(int(os.environ.get("JOBS", "2"))) as pool:
    res = list(pool.map(run, range(len(FAULTS))))
print("\n".join(res))
shutil.rmtree(HERE / "obj_voutf", ignore_errors=True)
bad = sum(not x.startswith("PASS") for x in res)
print(f"{'PASS' if not bad else 'FAIL'} faults: {len(res) - bad} of {len(res)} caught")
sys.exit(bad != 0)
