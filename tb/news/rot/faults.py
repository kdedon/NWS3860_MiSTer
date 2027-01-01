#!/usr/bin/env python3
"""The bench must fail on each of these faults, one way round or the other. Builds in obj_faults."""
import shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
RTL = HERE.parents[2] / "rtl"
FILES = ["news/news_rot512.sv"]
FAULTS = [  # what, old, new
    ("pixels of a longword backwards", "p_bit  <= ~col[4:0];", "p_bit  <= col[4:0];"),
    ("wrong half of the pair", "ccw ? px : ~px, col[5]}", "ccw ? px : ~px, 1'b0}"),
    ("lines read in the wrong order", "ccw ? px : ~px, col[5]}", "px, col[5]}"),
    ("columns counted from the wrong side", "assign col   = ccw ? LAST - p_line : p_line;",
     "assign col   = p_line;"),
    ("next band the wrong way", "assign nb    = ccw ?", "assign nb    = !ccw ?"),
    ("band filled over the one in use", "f_bank        <= hit_c[0];", "f_bank        <= hit_c[1];"),
    ("line made before its band is in", "assign ready = hit_c != 2'b00 &&", "assign ready ="),
    ("pair halves swapped", "else if (fs_ack)                     half <= 1'b1;",
     "else if (fs_ack)                     half <= 1'b0;"),
    ("no hold", "(hold || behind)", "(behind)"),
    ("too far ahead", "ahead <= 10'd7;", "ahead <= 10'd9;"),
    ("late line not dropped", "else if (px[4:0] == 5'd0 && behind) pst <= P_IDLE;", ""),
    ("next line started before the last longword", "P_DRAIN: if (o_we && o_x == 5'd31) begin", "P_DRAIN: begin"),
    ("request dropped before the last word", "fs_req <= !(fs_ack && mem_last);", "fs_req <= !fs_ack;"),
    ("band of the wrong longword pair", "assign fs_lw = {1'b0, f_band, 1'b0};", "assign fs_lw = {2'b0, f_band};"),
    ("works while off", "fs_req <= f_busy && on;", "fs_req <= 1'b1;"),
    ("816 lines wrap at 1024", "nxt = l == LAST ? 10'd0 : l + 10'd1;", "nxt = l + 10'd1;"),
    ("a longword after stopping", "o_we   <= a_v && a_end && on;", "o_we   <= a_v && a_end;"),
]


def run(n):
    what, old, new = FAULTS[n]
    d = HERE / "obj_faults" / str(n)
    shutil.rmtree(d, ignore_errors=True)
    for x in FILES:
        (d / "rtl" / x).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(RTL / x, d / "rtl" / x)
    p = d / "rtl" / "news" / "news_rot512.sv"
    s = p.read_text()
    if s.count(old) != 1:
        return f"FAIL {what}: {s.count(old)} places"
    p.write_text(s.replace(old, new))
    b = subprocess.run(["make", "-s", f"{d}/obj/Vtb_rot", f"OBJ={d}/obj", f"RTL={d}/rtl"], cwd=HERE,
                       capture_output=True, text=True)
    if b.returncode:
        return f"FAIL {what}: does not build\n{b.stdout[-500:]}"
    caught = False
    for extra in ([], ["+ccw"]):
        try:
            out = subprocess.run(["nice", f"{d}/obj/Vtb_rot", "+verilator+rand+reset+2", "+verilator+seed+1"] + extra,
                                 capture_output=True, text=True, timeout=900).stdout
        except subprocess.TimeoutExpired:
            out = "FAIL time over"
        caught = caught or ("FAIL" in out and "PASS" not in out)
    shutil.rmtree(d, ignore_errors=True)
    return f"{'PASS caught' if caught else 'FAIL missed'}: {what}"


with ThreadPoolExecutor(4) as pool:
    res = list(pool.map(run, range(len(FAULTS))))
print("\n".join(res))
shutil.rmtree(HERE / "obj_faults", ignore_errors=True)
bad = sum(not x.startswith("PASS") for x in res)
print(f"{'PASS' if not bad else 'FAIL'} faults: {len(res) - bad} of {len(res)} caught")
sys.exit(bad != 0)
