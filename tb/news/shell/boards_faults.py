#!/usr/bin/env python3
"""make boards must fail on each of these faults in copies of NWS3860.sv. Builds in obj_boardsf."""
import os, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
NWS = HERE.parents[2] / "NWS3860.sv"
FAULTS = [  # what, old, new
    ("NWB-512 + NWB-251 takes the NWB-225A", ".cfg_c251(fit == 3'd2 || fit == 3'd4)", ".cfg_c251(fit == 3'd2)"),
    ("HDMI list of NWB-512 + color reversed", "hb = hsel == 2'd1 ? cb : 2'd0;", "hb = hsel == 2'd0 ? cb : 2'd0;"),
    ("VGA Auto side by side the NWB-225A", "hb == 2'd2 ? 2'd1 : 2'd2;", "hb == 2'd2 ? 2'd1 : 2'd1;"),
    ("one board on both: frame buffer kept", ".fb_mode(fb_off ? 2'd0 : fb_mode)", ".fb_mode(fb_mode)"),
    ("direct_video not followed", "wire [1:0] vid = !direct_video ? vb", "wire [1:0] vid = 1'b1 ? vb"),
    ("all three without the NWB-512", ".cfg_three(fit == 3'd6)", ".cfg_three(1'b0)"),
    ("Boards 7 not as 0", "status[42:40] == 3'd7 ? 3'd0 : status[42:40]", "status[42:40]"),
    ("SW1: NWB-251 alone on the display", "2'd1: sw1[2:0] <= fit_m ? 3'd3 : fit_a ? 3'd6 : 3'd7;", "2'd1: sw1[2:0] <= fit_m ? 3'd3 : 3'd6;"),
    ("Mono rotate greyed with the NWB-512 on VGA", "hb_w != 2'd0 && vid_w != 2'd0", "hb_w != 2'd0"),
    ("VGA timing by HDMI", "no_rot, vid_w != 2'd0, status", "no_rot, hb_w != 2'd0, status"),
    ("Border not greyed side by side", "|| hb_w == 2'd3 && !direct_video,", ","),
    ("row variants swapped", "fit != 3'd5, fit != 3'd4", "fit != 3'd4, fit != 3'd5"),
]


def run(n):
    what, old, new = FAULTS[n]
    d = HERE / "obj_boardsf" / str(n)
    shutil.rmtree(d, ignore_errors=True)
    d.mkdir(parents=True)
    s = NWS.read_text()
    if s.count(old) != 1:
        return f"FAIL {what}: {s.count(old)} places"
    (d / "NWS3860.sv").write_text(s.replace(old, new))
    r = subprocess.run(["make", "-s", "boards", f"NWS={d}/NWS3860.sv", f"BOARDS={d}/obj"], cwd=HERE,
                       capture_output=True, text=True)
    lines = r.stdout.splitlines()
    built = any(x.startswith(("PASS tb_boards", "FAIL tb_boards")) for x in lines)
    shutil.rmtree(d, ignore_errors=True)
    if not built:
        return f"FAIL {what}: did not build or run"
    caught = r.returncode != 0 and any(x.startswith("FAIL tb_boards") for x in lines)
    return f"{'PASS caught' if caught else 'FAIL missed'}: {what}"


with ThreadPoolExecutor(int(os.environ.get("JOBS", "2"))) as pool:
    res = list(pool.map(run, range(len(FAULTS))))
print("\n".join(res))
shutil.rmtree(HERE / "obj_boardsf", ignore_errors=True)
bad = sum(not x.startswith("PASS") for x in res)
print(f"{'PASS' if not bad else 'FAIL'} faults: {len(res) - bad} of {len(res)} caught")
sys.exit(bad != 0)
