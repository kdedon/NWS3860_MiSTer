#!/usr/bin/env python3
"""tb_core must fail on each of these faults of the second display.
Builds in obj_dfaults; JOBS faults at a time, default 2; ONLY=a,b,... runs those."""
import os, re, shlex, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
FAULTS = [  # what, file under rtl/news, old, new
    ("NWB-225A not decoded with both", "n38_iop_io", "((cfg_color || cfg_both) && i_addr[23:21]", "((cfg_color) && i_addr[23:21]"),
    ("NWB-512 not decoded with both", "n38_iop_io", "((!cfg_color || cfg_both) && i_addr[23:20]", "((!cfg_color) && i_addr[23:20]"),
    ("slot access to the wrong board", "n38_iop_io", "d_slotc <= !a23_q;", "d_slotc <= a23_q;"),
    ("board by the switch with two", "n38_core", "assign slot_c = dual ? d_slotc : cfg_color;", "assign slot_c = cfg_color;"),
    ("NWB-512 left in reset", "n38_core", "assign fit_m  = !cfg_color || dual;", "assign fit_m  = !cfg_color;"),
    ("NWB-225A left in reset", "n38_core", "assign fit_c  = cfg_color || dual;", "assign fit_c  = cfg_color;"),
    ("NWB-512 vsync from its own raster", "news_nwb512", "assign vs_in = ext ? ext_vs : vs_s;", "assign vs_in = vs_s;"),
    ("NWB-225A vsync from its own raster", "news_nwb225", "assign vs_in  = ext ? ext_vs : vs_s;", "assign vs_in  = vs_s;"),
    ("copy of the line shown, not fetched", "news_nwb512", "assign tap_line = turn ? r_oline : wr_line;",
     "assign tap_line = turn ? r_oline : rd_line;"),
    ("copy of the font reads", "news_nwb512", "assign tap_we   = turn ? r_we    : l_ack;", "assign tap_we   = turn ? r_we    : l_ack || fg_ack;"),
    ("turned copy of the fetched longwords", "news_nwb512", "assign tap_data = turn ? r_data  : mem_rdata;",
     "assign tap_data = mem_rdata;"),
    ("turned the wrong way", "news_nwb512", ".ccw(rot_q[1])", ".ccw(rot_q[0])"),
    ("turned, 1024 lines", "news_nwb512", "(turn && ext_line >= 10'(H_ACT)) ? 10'd0 : ext_line", "ext_line"),
    ("not turned behind the scaler", "n38_core", ".rot(cfg_rot), .rot_on(rot), .vesa(cfg_vesa), .fs_hold(m_hold),",
     ".rot(2'd0), .rot_on(rot), .vesa(cfg_vesa), .fs_hold(m_hold),"),
    ("turn as asked, not as shown", "n38_core", ".rot_on(rot), .fs_hold(m_hold),", ".rot_on(), .fs_hold(m_hold),"),
    ("turn taken at once, not in the blanking", "news_nwb512", "if ((shown_q && rd_raw == 10'd0 && rot != rot_q) ||",
     "if ((rot != rot_q) ||"),
    ("board handed over with no fresh fetch", "news_nwb512", "|| ext != ext_q) sw <= SW_DRAIN;", ") sw <= SW_DRAIN;"),
    ("NWB-512 raster not held for the swap", "news_nwb512", "if (pix_en && !(p_at && !jump)) hc", "if (pix_en) hc"),
    ("NWB-225A raster not held for the swap", "news_fbscan", "if (!p_at) hc <=", "hc <="),
    ("NWB-225A shows a stale line after a swap", "news_fbscan", "rd_line <= fresh ? 10'(V_ACT - 1) : rd_bin;", "rd_line <= rd_bin;"),
    ("NWB-225A scan off while parked", "n38_core", "c_scan <= dual ? !c_ext || c_park : cfg_color;", "c_scan <= dual ? !c_ext : cfg_color;"),
    ("B back before the pixel clock is set", "news_swap", "&wait_n && pix_ok && b_at", "b_at"),
    ("scaler changed outside its blanking", "news_swap", "(vbl && !vbl_q) || &tmo", "1'b1"),
    ("copy shown before a whole frame", "news_swap", "if (m_xvs && !xvs_q) fb_rdy <= 1'b1;", "fb_rdy <= 1'b1;"),
    ("turned the way asked before it is taken", "news_nwb512", ".ccw(rot_q[1])", ".ccw(rot[1])"),
    ("raster not moved at a turn", "news_nwb512", "assign jump = p_mode != p_mode_q;", "assign jump = 1'b0;"),
    ("palette writes lost", "news_fbpal", "wr  <= mono || live || v1;", "wr  <= mono || v1;"),
    ("palette not replayed", "news_fbpal", "      ra <= 9'h000;", "      ra <= 9'h100;"),
    ("palette red and blue swapped", "news_ramdac", "{pal_we, addr, hold_r, hold_g, wdata}", "{pal_we, addr, wdata, hold_g, hold_r}"),
    ("NWB-512 white not white", "news_fbpal", "{3{white}}", "{white, white, 8'd0}"),
]


def cmd():
    out = subprocess.run(["make", "-n", "-B", f"{HERE}/obj_core/Vtb_core"], cwd=HERE, capture_output=True, text=True).stdout
    line = next(x for x in out.replace("\\\n", " ").splitlines() if "verilator" in x and "tb_core" in x)
    return shlex.split(line.split(">")[0])


def run(n, base):
    what, f, old, new = FAULTS[n]
    d = HERE / "obj_dfaults" / str(n)
    shutil.rmtree(d, ignore_errors=True)
    d.mkdir(parents=True)
    src = ROOT / "rtl" / "news" / f"{f}.sv"
    s = src.read_text()
    if s.count(old) != 1:
        return f"FAIL {what}: {s.count(old)} places"
    (d / f"{f}.sv").write_text(s.replace(old, new))
    c = [str(d / f"{f}.sv") if x == str(src) else x for x in base]
    c = [str(d / "obj") if x == str(HERE / "obj_core") else x for x in c]
    b = subprocess.run(c, cwd=HERE, capture_output=True, text=True)
    if b.returncode:
        return f"FAIL {what}: does not build\n{(b.stdout + b.stderr)[-800:]}"
    try:
        out = subprocess.run(["nice", str(d / "obj" / "Vtb_core"), f"+prog={HERE}/out/boot.bin"],
                             capture_output=True, text=True, timeout=1200).stdout
    except subprocess.TimeoutExpired:
        out = "FAIL time over"
    shutil.rmtree(d, ignore_errors=True)
    why = next((x for x in out.splitlines() if x.startswith("FAIL")), "")
    return f"{'PASS caught' if why and 'PASS' not in out else 'FAIL missed'}: {what}"


base = cmd()
with ThreadPoolExecutor(int(os.environ.get("JOBS", "2"))) as pool:
    only = os.environ.get("ONLY")    # e.g. ONLY=19,20,21: those faults alone
    res = list(pool.map(lambda n: run(n, base), [int(x) for x in only.split(",")] if only else range(len(FAULTS))))
print("\n".join(res))
shutil.rmtree(HERE / "obj_dfaults", ignore_errors=True)
bad = sum(not x.startswith("PASS") for x in res)
print(f"{'PASS' if not bad else 'FAIL'} faults: {len(res) - bad} of {len(res)} caught")
sys.exit(bad != 0)
