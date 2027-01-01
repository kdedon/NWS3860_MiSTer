#!/usr/bin/env python3
"""The bench must fail on each of these faults. Builds in obj_faults."""
import shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
RTL = HERE.parents[2] / "rtl"
FILES = ["news/news_nwb225.sv", "news/news_fbscan.sv", "news/news_ramdac.sv", "news/news_sync.sv", "dec/ddr_arb.sv",
         "news/news_qpdm.sv"]
Q = HERE.parent / "qpdm"
FAULTS = [  # what, old, new in news_nwb225.sv; or with the file, and "two" for the bench with both color boards
    ("function of plane 7 goes to plane 3", "func[ff_a[3:1]] <=", "func[{ff_a[3] && !ff_a[1], ff_a[2:1]}] <="),
    ("protected planes drawn", "prot[p] ? 4'b1010 : ", ""),
    ("plane protection upside down", "prot <= wd16[15:8]", "prot <= ~wd16[15:8]"),
    ("function 13 wrong", "4'b1101;", "4'b0101;"),
    ("destination not read", "use_d <= need_d != 8'd0", "use_d <= need_d[0]"),
    ("source left out", "use_s <= reading || need_s != 8'd0", "use_s <= reading || need_s[3:0] != 4'd0"),
    ("left edge one pixel off", "mask_l <= 16'hFFFF <<", "mask_l <= 16'hFFFE <<"),
    ("right edge from the wrong end", "up ? a_last[3:0] : a_first[3:0]", "a_last[3:0]"),
    ("shift 0 leftwards", "(!up && shift == 4'd0) ? 5'd0", "(!up && shift == 4'd0) ? 5'd16"),
    ("first source word missed", "prime  <= ph_s > ph_d", "prime  <= ph_s >= ph_d"),
    ("one word of source too few", ">> 4) + 9'd1", ">> 4)"),
    ("fetch one word short", "s_have <= f_n;", "s_have <= f_n - 5'd1;"),
    ("read before the write is out", "E_DREAD) && !wq_v)", "E_DREAD))"),
    ("leftward fetch from the wrong end", "(up ? 7'd0 : {3'd0, f_n1})", "7'd0"),
    ("fetch past the line", "if (f_more < {2'd0, f_room})", "if (1'b1)"),
    ("buffer read before its last beat is in", "f_done <= f_last;",
     "f_done <= f_st == F_DATA && m_rdy && f_beat == {f_n1, 1'b0};"),
    ("word halves swapped", "{buf_r[buf_a], buf_l[buf_a]}", "{buf_l[buf_a], buf_r[buf_a]}"),
    ("source and destination share a buffer", "f_slot = {f_dst,", "f_slot = {1'b0,"),
    ("second half of a word lost", "wq_both <= draw[7:0] != 8'd0 && draw[15:8] != 8'd0", "wq_both <= 1'b0"),
    ("host word backwards", "{8{ff_d[15 - i]}}", "{8{ff_d[i]}}"),
    ("plane read is always 0", "w_out[i][addr[3:1]]", "w_out[i][0]"),
    ("one word a row forgotten", "{dot, single_src, y_up, x_up} <= {ff_a[11], ff_a[7]", "{dot, single_src, y_up, x_up} <= {ff_a[11], 1'b0"),
    ("pixel bit of the wrong source", "data_r[~src_x[3:0]]", "data_r[src_x[3:0]]"),
    ("rows always downwards", "dst_y <= dst_y + {{11{!y_up}}, 1'b1}", "dst_y <= dst_y + 12'd1"),
    ("reads beside writes after a reset", "else if (est == E_IDLE && quiet)    abort", "else if (1'b1)    abort"),
    ("font longword kept for another address", "font_v && font_a == addr[19:2]", "font_v && font_a[19:3] == addr[19:3]"),
    ("engine before the picture", ".m0_rd(s_rd)", ".m0_rd(s_rd && !m_rd && !m_we)"),
    ("vsync interrupt stays", "if (!rst_n || !ctl[1])   int_vs", "if (!rst_n)   int_vs"),
    ("both: the NWB-251's beats to the engine too", "assign m_rdy   = a_rdy && !p_q;", "assign m_rdy   = a_rdy;",
     "news_nwb225", "two"),
    ("both: the port never handed over", "p_q <= !both ? qpdm : p_q ? !(m_rd || m_we) : qm_rd || qm_we;", "p_q <= qpdm;",
     "news_nwb225", "two"),
    ("both: the NWB-251 in the NWB-225A's memory", "assign qm_addr = both ? {BASE2[28:18], qm_a[17:0]} : qm_a;",
     "assign qm_addr = qm_a;", "news_nwb225", "two"),
    ("both: the NWB-251 answers all of slot 7", "assign q_hit  = addr[20:17] == 4'd7 && addr[15:6] == 10'd0;",
     "assign q_hit  = addr[20:17] == 4'd7;", "news_nwb225", "two"),
    ("both: the NWB-251's colors not marked", "assign pal_b  = pw2;", "assign pal_b  = 1'b0;", "news_nwb225", "two"),
    ("both: one Bt458 for both pictures", "alt_pix ? {r2, g2, b2} : {r1, g1, b1}", "{r1, g1, b1}", "news_nwb225", "two"),
    ("both: frame memory changed mid-frame", "else if (wr_line == 10'd0 && ask == 8'd0) alt_f <= alt;", "else alt_f <= alt;",
     "news_fbscan", "two"),
    ("both: colors changed mid-frame", "if (hc == 12'd0 && vc == 12'(V_ACT + V_FP + V_SYNC)) alt_pix <= alt_s;",
     "alt_pix <= alt_s;", "news_fbscan", "two"),
]


def two_files(d):
    """a QPDM stream, its start and the model's result, for the bench with both boards"""
    o = d / "two"
    o.mkdir(parents=True, exist_ok=True)
    py = ["python3", "-I"]
    subprocess.run(py + [str(Q / "gen.py"), "1", "200", f"{o}/q.str", f"{o}/q.init"], check=True)
    subprocess.run(py + [str(Q / "qpdm_model.py"), f"{o}/q.str", "--init", f"{o}/q.init", "--mem", f"{o}/q.exp",
                         "--outw", f"{o}/q.outw"], check=True, capture_output=True)
    return [f"+two={o}/q.str", f"+init2={o}/q.init", f"+expect2={o}/q.exp", f"+outw2={o}/q.outw", "+ops=600"]


def run(n):
    what, old, new = FAULTS[n][:3]
    f = FAULTS[n][3] if len(FAULTS[n]) > 3 else "news_nwb225"
    two = len(FAULTS[n]) > 4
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
    b = subprocess.run(["make", "-s", f"{d}/obj/Vnews_nwb225", f"OBJ={d}/obj", f"RTL={d}/rtl"], cwd=HERE, capture_output=True, text=True)
    if b.returncode:
        return f"FAIL {what}: does not build\n{b.stdout[-500:]}"
    try:
        args = two_files(d) if two else ["+ops=4000"]
        out = subprocess.run(["nice", f"{d}/obj/Vnews_nwb225", "+verilator+rand+reset+2", "+seed=1"] + args,
                             capture_output=True, text=True, timeout=1200).stdout
    except subprocess.TimeoutExpired:
        out = "FAIL time over"
    shutil.rmtree(d, ignore_errors=True)
    why = next((x for x in out.splitlines() if x.startswith("FAIL")), "")
    return f"{'PASS caught' if why and 'PASS' not in out else 'FAIL missed'}: {what} ({why[5:105]})"


# an argument: only the faults whose name has it
pick = [n for n in range(len(FAULTS)) if len(sys.argv) < 2 or sys.argv[1] in FAULTS[n][0]]
with ThreadPoolExecutor(2) as pool:
    res = list(pool.map(run, pick))
print("\n".join(res))
shutil.rmtree(HERE / "obj_faults", ignore_errors=True)
bad = sum(not x.startswith("PASS") for x in res)
print(f"{'PASS' if not bad else 'FAIL'} faults: {len(res) - bad} of {len(res)} caught")
sys.exit(bad != 0)
