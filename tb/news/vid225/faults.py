#!/usr/bin/env python3
"""The bench must fail on each of these faults. Builds in obj_faults."""
import shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
RTL = HERE.parents[2] / "rtl"
SCAN, DAC, ARB, CLK = "news/news_fbscan.sv", "news/news_ramdac.sv", "dec/ddr_arb.sv", "news/news_pixclk.sv"
FAULTS = [  # what, file, old, new, seed and stalls (3: parked)
    ("one pixel early", SCAN, "sel2   <= sel1;", "sel2   <= hc[2:0];", 0),
    ("lanes reversed", SCAN, "{sel2, 3'd0}", "{~sel2, 3'd0}", 0),
    ("slot of the line before", SCAN, "line_ram[{vc[1:0], hc", "line_ram[{vc[1:0] - 2'd1, hc", 0),
    ("fetches four lines ahead", SCAN, "!behind && ahead != 10'd4;", "!behind;", 0),
    ("a waiting command counted as taken", SCAN, "= ddr_rd && !ddr_busy;", "= ddr_rd;", 0),
    ("late lines not reported", SCAN, "on && armed && late;", "1'b0;", 1),
    ("front porch one pixel long", SCAN, "H_FP = 16", "H_FP = 17", 0),
    ("raster of the board's own clock", SCAN, "H_TOT = 1360", "H_TOT = 1696", 0),
    ("sync not delayed with the pixel", DAC, "hs_o, vs_o, de_o} = {d_hs[LAT-1], d_vs[LAT-1], d_de[LAT-1]}",
     "hs_o, vs_o, de_o} = {d_hs[LAT-1], d_vs[LAT-1], d_de[LAT-2]}", 0),
    ("red and green swapped", DAC, "pal_pix[addr] <= {hold_r, hold_g, wdata}", "pal_pix[addr] <= {hold_g, hold_r, wdata}", 0),
    ("palette reads back wrong", DAC, "2'd1 ? q_host[15:8]", "2'd1 ? q_host[23:16]", 0),
    ("mask bit lost", DAC, "pix & mask_p", "pix & mask_p & 8'hF7", 0),
    ("beats to the wrong master", ARB, "m0_dout_ready = ddr_dout_ready && !q_m", "m0_dout_ready = ddr_dout_ready && q_m", 0),
    ("writer first", ARB, "(m0_rd || m0_we) ? 1'b0 :", "(m0_rd || m0_we) && !(m1_rd || m1_we) ? 1'b0 :", 0),
    ("70.7 MHz: C not set", CLK, "32'h00000707", "32'h00020605", 2),
    ("a change counts at once", CLK, "&same && want_q != now", "want_q != now", 2),
    ("writes before the hold is seen", CLK, "(gst == G_STOP && !ena_b)", "(gst == G_STOP)", 2),
    ("pixel logic let run before the PLL locks", CLK, "if (gst != G_LOCK || !lk) held", "if (gst != G_LOCK) held", 2),
    ("pixel logic let run as the writes start", CLK, "run <= (gst == G_LOCK && &held && !change)", "run <= (gst == G_LOCK)", 2),
    ("setting of the choice before", CLK, "if (go) now <= want_q;", "if (go && 1'b0) now <= want_q;", 2),
    ("hold's count kept", CLK, "if (!p_go)        p_n <= '0;", "if (1'b0)         p_n <= '0;", 2),
    ("pixel logic never held", CLK, "pix_en <= p_go && &p_n;", "pix_en <= 1'b1;", 2),
    ("raster not parked", SCAN, "if (!p_at) hc <=", "hc <=", 3),
    ("parked in the vsync", SCAN, "vc == 12'(V_ACT + V_FP + V_SYNC);", "vc == 12'(V_ACT + V_FP);", 3),
    ("parked reported early", SCAN, "p_parked <= p_at;", "p_parked <= p_park;", 3),
    ("stale first line after scan-out comes back", SCAN, "rd_line <= fresh ? 10'(V_ACT - 1) : rd_bin;", "rd_line <= rd_bin;", 3),
]


def run(n):
    what, name, old, new, mode = FAULTS[n]
    d = HERE / "obj_faults" / str(n)
    shutil.rmtree(d, ignore_errors=True)
    for x in (SCAN, DAC, ARB, CLK, "news/news_sync.sv"):
        (d / "rtl" / x).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(RTL / x, d / "rtl" / x)
    p = d / "rtl" / name
    s = p.read_text()
    if s.count(old) != 1:
        return f"FAIL {what}: {s.count(old)} places"
    p.write_text(s.replace(old, new))
    env = [f"OBJ={d}/obj", f"RTL={d}/rtl"]
    if mode == 2:
        out = subprocess.run(["make", "-s", "pixclk", *env], cwd=HERE, capture_output=True, text=True).stdout
    else:
        b = subprocess.run(["make", "-s", f"{d}/obj/Vtb_vid225", *env], cwd=HERE, capture_output=True, text=True)
        if b.returncode:
            return f"FAIL {what}: does not build\n{b.stdout[-500:]}"
        args = ["+seed=3", "+frames=2", "+park=6"] if mode == 3 else [f"+seed={1 + mode}", "+frames=2", f"+stall={mode}"]
        out = subprocess.run(["nice", f"{d}/obj/Vtb_vid225", "+verilator+rand+reset+2", *args],
                             capture_output=True, text=True).stdout
    shutil.rmtree(d, ignore_errors=True)
    lines = out.splitlines()
    caught = any(x.startswith("FAIL") for x in lines) and not any(x.startswith("PASS") for x in lines)
    why = next((x for x in lines if not x.startswith(("filled", "long", "0 writes"))), "")
    return f"{'PASS caught' if caught else 'FAIL missed'}: {what} ({why[:70]})"


with ThreadPoolExecutor(3) as pool:
    res = list(pool.map(run, range(len(FAULTS))))
print("\n".join(res))
shutil.rmtree(HERE / "obj_faults", ignore_errors=True)
bad = sum(not x.startswith("PASS") for x in res)
print(f"{'PASS' if not bad else 'FAIL'} faults: {len(res) - bad} of {len(res)} caught")
sys.exit(bad != 0)
