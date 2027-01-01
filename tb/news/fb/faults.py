#!/usr/bin/env python3
"""The turned scan-out bench (make rot, shortened) must fail on each of these
faults of a change of turn while running. Builds in obj_faults."""
import os, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
RTL = HERE.parents[2] / "rtl"
FILES = ["news/news_nwb512.sv", "news/news_rot512.sv", "news/news_sync.sv", "news/news_vtiming.sv"]
FB = "news/news_nwb512.sv"
FAULTS = [  # what, old, new
    ("taken at once, not where the blanking starts",
     "if ((shown_q && rd_raw == 10'd0 && rot != rot_q) ||", "if ((rot != rot_q) ||"),
    ("taken with a fetch under way", "(sw == SW_DRAIN && !fs_req)) {rot_q, ext_q}", "(sw == SW_DRAIN)) {rot_q, ext_q}"),
    ("first lines not made in the blanking", "rd_line <= !fresh ? rd_raw :", "rd_line <= 1'b1 ? rd_raw :"),
    ("turned lines from bands of the other way", ".on(turn && !stop)", ".on(turn)"),
    ("way round as asked, not as shown", ".ccw(rot_q[1])", ".ccw(rot[1])"),
    ("raster not moved to the other's blanking", "assign jump = p_mode != p_mode_q;", "assign jump = 1'b0;"),
    ("upright fetch not started again", "else if (stop && !l_req)                 wr_line <= '0;", ""),
    ("raster runs while held", "always_ff @(posedge clk_pix) if (pix_en && !(p_at && !jump)) hc",
     "always_ff @(posedge clk_pix) if (!(p_at && !jump)) hc"),
    ("shift register runs while held", "always_ff @(posedge clk_pix) if (pix_en) pix_sr", "always_ff @(posedge clk_pix) pix_sr"),
    ("own raster not parked", "if (pix_en && !(p_at && !jump)) hc", "if (pix_en) hc"),
    ("parked in the vsync", "assign p_at = p_park && hc == 12'd0 && vc == r_vse;", "assign p_at = p_park && hc == 12'd0 && vc == r_vss;"),
    ("parked reported early", "always_ff @(posedge clk_pix) p_parked <= p_at;", "always_ff @(posedge clk_pix) p_parked <= p_park;"),
    ("line fetch not restarted at a hand-over", "|| ext != ext_q) sw <= SW_DRAIN;", ") sw <= SW_DRAIN;"),
    ("vsync of the own raster while handed over", "assign vs_in = ext ? ext_vs : vs_s;", "assign vs_in = vs_s;"),
    # VESA 1280x1024 (+vesa=1)
    ("VESA: wrong front porch", "2'd2:    ras = {12'd816, 12'd1096,", "2'd2:    ras = {12'd816, 12'd1104,", ["+vesa=1", "+rot=0"]),
    ("VESA: picture off centre", "12'd816, 12'd1096, 12'd1208,", "12'd816, 12'd1080, 12'd1192,", ["+vesa=1", "+rot=0"]),
    ("VESA turned: vertical porches of the color raster", "12'd816, 12'd921, 12'd924,", "12'd816, 12'd923, 12'd926,", ["+vesa=1"]),
    ("VESA ignored", "assign p_mode = {p_vesa, p_turn};", "assign p_mode = {1'b0, p_turn};", ["+vesa=1"]),
]


def run(n):
    what, old, new, *more = FAULTS[n]
    args = more[0] if more else []
    d = HERE / "obj_faults" / str(n)
    shutil.rmtree(d, ignore_errors=True)
    for x in FILES:
        (d / "rtl" / x).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(RTL / x, d / "rtl" / x)
    p = d / "rtl" / FB
    s = p.read_text()
    if s.count(old) != 1:
        return f"FAIL {what}: {s.count(old)} places"
    p.write_text(s.replace(old, new))
    rtl = " ".join(str(d / "rtl" / x) for x in FILES)
    b = subprocess.run(["make", "-s", f"{d}/obj/Vtb_fb", f"OBJ={d}/obj", f"RTL={rtl}"], cwd=HERE,
                       capture_output=True, text=True)
    if b.returncode:
        return f"FAIL {what}: does not build\n{(b.stdout + b.stderr)[-500:]}"
    try:
        out = subprocess.run(["nice", f"{d}/obj/Vtb_fb", "+verilator+rand+reset+2", "+verilator+seed+1", "+seed=1",
                              "+ops=300", *args, *([] if any(x.startswith("+rot=") for x in args) else ["+rot=1"])], capture_output=True, text=True, timeout=1800).stdout
    except subprocess.TimeoutExpired:
        out = "FAIL time over"
    shutil.rmtree(d, ignore_errors=True)
    why = next((x for x in out.splitlines() if x.startswith("FAIL")), "")
    caught = bool(why) and not any(x.startswith("PASS") for x in out.splitlines())
    return f"{'PASS caught' if caught else 'FAIL missed'}: {what} ({why[:80]})"


with ThreadPoolExecutor(int(os.environ.get("JOBS", "2"))) as pool:
    res = list(pool.map(run, range(len(FAULTS))))
print("\n".join(res))
shutil.rmtree(HERE / "obj_faults", ignore_errors=True)
bad = sum(not x.startswith("PASS") for x in res)
print(f"{'PASS' if not bad else 'FAIL'} faults: {len(res) - bad} of {len(res)} caught")
sys.exit(bad != 0)
