#!/usr/bin/env python3
"""The bench must fail on each of these faults. Builds in obj_faults."""
import shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
RTL = HERE.parents[2] / "rtl"
FILES = ["news/news_monofb.sv", "news/news_vtiming.sv", "news/news_fgshare.sv", "news/news_fbsel.sv",
         "news/news_ddr_share.sv", "news/news_swap.sv", "news/news_fbpal.sv", "news/news_cswap.sv"]
FAULTS = [  # what, file, old, new
    ("pixels of a byte row backwards", "news_monofb", "row[7 - k]}", "row[k]}"),
    ("beats in the wrong order", "news_monofb", "2'd0:    row = h_d[31:24];\n      2'd1:    row = h_d[23:16];",
     "2'd0:    row = h_d[23:16];\n      2'd1:    row = h_d[31:24];"),
    ("black and white swapped", "news_monofb", "{7'd0, row[7 - k]}", "{7'd0, !row[7 - k]}"),
    ("hold too late", "news_monofb", "FULL_AT = 6'd20", "FULL_AT = 6'd28"),
    ("no hold", "news_monofb", "assign hold = on && cnt >= FULL_AT;", "assign hold = 1'b0;"),
    ("lines 2048 bytes apart", "news_monofb", "{12'd0, h_line, h_x, 2'b00}", "{11'd0, h_line, 1'b0, h_x, 2'b00}"),
    ("last beat taken while busy", "news_monofb", "(!h_v || (beat_go && beat == 2'd3))", "(!h_v || (h_v && beat == 2'd3))"),
    ("copies while off", "news_monofb", "q_we <= rst_n && on && t_we;", "q_we <= rst_n && t_we;"),
    ("NWB-512 line a clock long", "news_vtiming", "11'd1563", "11'd1564"),
    ("NWB-225A frame of 1066 lines", "news_vtiming", "11'd1055", "11'd1065"),
    ("vsync a line late", "news_vtiming", "V_FP = 3,", "V_FP = 4,"),
    ("line counts on in blanking", "news_vtiming", "line <= vc < 11'(V_ACT) ? vc[9:0] : 10'd0;", "line <= vc[9:0];"),
    ("port changes hands under a request", "news_fgshare", "else if (!(q ? c_req : m_req)) q <=", "else q <="),
    ("one board: port by the arbiter", "news_fgshare", "assign own = both ? q : color;", "assign own = q;"),
    ("NWB-225A never gets the port", "news_fgshare", "q <= q ? !m_req : c_req;", "q <= 1'b0;"),
    ("NWB-512 lines 816 bytes apart", "news_fbsel", "14'd1024", "14'd816"),
    ("HDMI aspect of the analog board", "news_fbsel", "hdmi_color <= fb_mode[1] || (fb_mode == 2'd0 && color);",
     "hdmi_color <= color;"),
    ("turned NWB-512 not 816 lines", "news_fbsel", "fb_mode == 2'd1 && turn ? 12'd816 : 12'd1024", "12'd1024"),
    ("NWB-225A turned too", "news_fbsel", "fb_mode != 2'd1 ? 12'd1280 :", "fb_mode == 2'd2 && !turn ? 12'd1280 :"),
    ("frame buffer on with one board", "news_fbsel", "en          <= fb_mode != 2'd0;", "en          <= 1'b1;"),
    ("NWB-251 not on HDMI", "news_fbsel", "en          <= fb_mode != 2'd0;", "en          <= fb_mode == 2'd1 || fb_mode == 2'd2;"),
    ("NWB-251 shown from the NWB-225A's memory", "news_fbsel", "fb_mode == 2'd3 ? 32'h30E00000 : ", ""),
    ("interleaved lines 2048 bytes apart", "news_fbsel", "inter ? 14'd4096 : ", ""),
    ("NWB-251 shown from the left half", "news_fbsel", "32'h31000500", "32'h31000000"),
    ("side by side 1280 wide", "news_fbsel", "wide && fb_mode[1] ? 12'd2560 : ", ""),
    ("interleaved memory not used", "news_fbsel", "inter ? (fb_mode", "1'b0 ? (fb_mode"),
    ("core-clock raster not held", "news_vtiming", "assign stay   = hold && hc == 11'd0 && vc == V_END;", "assign stay   = 1'b0;"),
    ("core-clock raster held in its vsync", "news_vtiming", "assign stay   = hold && hc == 11'd0 && vc == V_END;",
     "assign stay   = hold && hc == 11'd0 && vc == 11'(V_ACT + V_FP + 1);"),
    ("hand-over before B is parked", "news_swap", "S_PARK:  if (b_parked && a_at) st <= S_A;", "S_PARK:  if (a_at) st <= S_A;"),
    ("A handed over mid-frame", "news_swap", "a_vs_q && !a_vs && a_at", "a_at"),
    ("video output of the wrong board", "news_swap", "vid_c <= a_m;", "vid_c <= !a_m;"),
    ("B back before the pixel clock is set", "news_swap", "&wait_n && pix_ok && b_at", "b_at"),
    ("scaler changed outside its blanking", "news_swap", "(vbl && !vbl_q) || &tmo", "1'b1"),
    ("a swap while the scaler changes", "news_swap", "if (want_c != cur_c && !fb_pend)", "if (want_c != cur_c)"),
    ("palette not replayed", "news_fbpal", "ra <= wide ? 10'h000 : 10'h100;", "ra <= 10'h200;"),
    ("replay not rewound for a write", "news_fbpal", "if (v1) ra <= a1;", ""),
    ("live palette writes lost", "news_fbpal", "wr  <= mono || live || v1;", "wr  <= mono || v1;"),
    ("NWB-512 white not white", "news_fbpal", "{3{white}}", "{white, white, 8'd0}"),
    ("one palette for both color boards", "news_fbpal", "pal[{pb, pa}] <= pd;", "pal[{1'b0, pa}] <= pd;"),
    ("no replay at a change of color board", "news_fbpal", "(!color_q || alt != alt_q || wide != wide_q)", "(!color_q || wide != wide_q)"),
    ("no replay going side by side", "news_fbpal", "(!color_q || alt != alt_q || wide != wide_q)", "(!color_q || alt != alt_q)"),
    ("the other board's writes sent", "news_fbpal", "pwr && (wide || pb == alt);", "pwr;"),
    ("side by side: the other board's writes lost", "news_fbpal", "pwr && (wide || pb == alt);", "pwr && pb == alt;"),
    ("side by side: NWB-251's writes to 0-255", "news_fbpal", "{wide && pb, pa, pd}", "{1'b0, pa, pd}"),
    ("side by side: replay into one half", "news_fbpal", "return wide ? r[8:0]", "return wide ? {1'b0, r[7:0]}"),
    ("side by side: replay of one board", "news_fbpal", "pal[wide ? ra[8:0] : {alt, ra[7:0]}]", "pal[{alt, ra[7:0]}]"),
    ("two color: scaler changed at once", "news_cswap", "((vbl && !vbl_q) || &tmo)", "1'b1"),
    ("two color: no time-out", "news_cswap", "((vbl && !vbl_q) || &tmo)", "(vbl && !vbl_q)"),
    ("two color: video output of the HDMI board", "news_cswap", "vid_b   <= on && !want_b;", "vid_b   <= on && want_b;"),
    ("two color: side by side ignored", "news_cswap", "assign diff = {want_w, want_b} != {fb_w, fb_b};", "assign diff = want_b != fb_b;"),
    ("two color: side by side with one board", "news_cswap", "fb_wide <= on && fb_w;", "fb_wide <= fb_w;"),
    ("two color: scaler on with one board", "news_cswap", "fb_mode <= !on ? 2'd0 : {1'b1, fb_b};", "fb_mode <= {1'b1, fb_b};"),
]


def run(n):
    what, f, old, new = FAULTS[n]
    d = HERE / "obj_faults" / str(n)
    shutil.rmtree(d, ignore_errors=True)
    for x in FILES:
        (d / "rtl" / x).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(RTL / x, d / "rtl" / x)
    p = d / "rtl" / "news" / f"{f}.sv"
    s = p.read_text()
    if s.count(old) != 1:
        return f"FAIL {what}: {s.count(old)} places"
    p.write_text(s.replace(old, new))
    b = subprocess.run(["make", "-s", f"{d}/obj/Vtb_dual", f"OBJ={d}/obj", f"RTL={d}/rtl"], cwd=HERE,
                       capture_output=True, text=True)
    if b.returncode:
        return f"FAIL {what}: does not build\n{b.stdout[-500:]}"
    try:
        out = subprocess.run(["nice", f"{d}/obj/Vtb_dual", "+verilator+rand+reset+2", "+verilator+seed+1"],
                             capture_output=True, text=True, timeout=900).stdout
    except subprocess.TimeoutExpired:
        out = "FAIL time over"
    shutil.rmtree(d, ignore_errors=True)
    why = next((x for x in out.splitlines() if x.startswith("FAIL")), "")
    return f"{'PASS caught' if why and 'PASS' not in out else 'FAIL missed'}: {what}"


with ThreadPoolExecutor(4) as pool:
    res = list(pool.map(run, range(len(FAULTS))))
print("\n".join(res))
shutil.rmtree(HERE / "obj_faults", ignore_errors=True)
bad = sum(not x.startswith("PASS") for x in res)
print(f"{'PASS' if not bad else 'FAIL'} faults: {len(res) - bad} of {len(res)} caught")
sys.exit(bad != 0)
