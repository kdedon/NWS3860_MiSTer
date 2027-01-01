#!/usr/bin/env python3
"""Plants one fault at a time in news_sound; the bench must fail on each."""
import pathlib, re, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

here = pathlib.Path(__file__).resolve().parent
src = (here / "../../../rtl/news/news_sound.sv").resolve().read_text()
FAULTS = [
    ("id", "3'd0:    rd <= 8'h03", "3'd0:    rd <= 8'h02"),
    ("residue wraps", "full ? 5'd31 : count[14:10]", "count[14:10]"),
    ("write when full", "addr == 3'd5 && !full", "addr == 3'd5"),
    ("stale FIFO byte", "q <= fifo[r_addr];", "q <= fifo[r_addr ^ 15'd1];"),
    ("threshold off by one", "da && kb < thr", "da && kb <= thr"),
    ("recording threshold", "!da && kb > thr", "!da && kb >= thr"),
    ("enables ignored", "cause    = cause & ien;", "cause    = cause;"),
    ("status bits swapped", "{da ? !full : !empty, da ? !empty : !full,", "{da ? !empty : !full, da ? !full : !empty,"),
    ("empty while playing", "(!run || starved)", "1'b1"),
    ("empty never", "(!run || starved)", "!run"),
    ("reset keeps the FIFO", "if (!rst_n || clr || drop) begin", "if (!rst_n || drop) begin"),
    ("reset keeps the enables", "      ien  <= 5'd0;\n", ""),
    ("reset clears the volume", "always_ff @(posedge clk) begin\n    if (!rst_n) begin\n      for", "always_ff @(posedge clk) begin\n    if (!rst_n || clr) begin\n      for"),
    ("volume off at power-up", "vol_mode[i] <= 3'b001", "vol_mode[i] <= 3'b000"),
    ("volume of the inputs", "addr == 3'd7 && !wd[1]", "addr == 3'd7"),
    ("volumes swapped", "ma <= gain[ph[0]];", "ma <= gain[!ph[0]];"),
    ("level one step off", "db(~vol_lvl[i])", "db(6'd62 - vol_lvl[i])"),
    ("37.8 kHz 0.1 % slow", "3'd7:    step = RW'(756)", "3'd7:    step = RW'(755)"),
    ("9.45 kHz wrong", "3'd5:    step = RW'(189)", "3'd5:    step = RW'(188)"),
    ("8 kHz wrong", "step = RW'(160)", "step = RW'(159)"),
    ("ADPCM rate", "2'd1:    step = RW'(378)", "2'd1:    step = RW'(379)"),
    ("little-endian samples", "if (eight || !n[0])", "if (eight || n[0])"),
    ("channels swapped, PCM", "16'sd0 : smp[stereo && !pcm && layout[5]]", "16'sd0 : smp[stereo && (pcm || layout[5])]"),
    ("mono on the left only", "smp[stereo && (pcm || !layout[4])]", "smp[pcm || (stereo && !layout[4])]"),
    ("8 bits unsigned", "{c_done ? q : 8'd0, 8'd0};", "{(c_done ? q : 8'd0) ^ {eight, 7'd0}, 8'd0};"),
    ("no padding", "S_PCM: if (c_done || (empty && rst == 2'd0))", "S_PCM: if (c_done)"),
    ("parameters of units 4-7", "unit | {2'd0, ch}} + 7'd4", "unit | {2'd0, ch}}"),
    ("nibbles swapped", "unit[0] || ch ? q[7:4] : q[3:0]", "unit[0] || ch ? q[3:0] : q[7:4]"),
    ("filter 2", "8'sd115", "8'sd114"),
    ("filter 3", "-8'sd55", "-8'sd54"),
    ("rounding down", "(sum[23] ? 24'sd63 : 24'sd0)", "24'sd0"),
    ("no clamp", "y_sat = 16'sh7FFF;", "y_sat = y[15:0];"),
    ("no clamp below", "y_sat = 16'sh8000;", "y_sat = y[15:0];"),
    ("shared history", "h2[ch] <= h1[ch];", "h2[ch] <= h1[0];"),
    ("units one by one in stereo", "stereo ? 3'd2 : 3'd1", "3'd1"),
    ("17 groups", "grp == 5'd17) fld", "grp == 5'd16) fld"),
    ("short group", "row_end = row == 5'd27", "row_end = row == 5'd26"),
    ("subheader skipped", "masked = layout[2]", "masked = !layout[2]"),
    ("coding from byte 2", "n == 5'd3) code", "n == 5'd2) code"),
    ("route bits swapped", "!pcm && layout[5]", "!pcm && layout[4]"),
    ("mute bits swapped", "!pcm && layout[7] ? 16'sd0", "!pcm && layout[6] ? 16'sd0"),
    ("short group stays", "age == 8'd255", "1'b0"),
    ("short subheader hangs", "else if (pend && empty) begin", "else if (1'b0) begin"),
    ("bad coding accepted", "code[3:2] == 2'd3)", "1'b0)"),
    ("stop not held", "if (s_bad)                    stopped <= 1'b1;", "if (s_bad && ien[2])          stopped <= 1'b1;"),
    ("stop not cleared", "else if (wr && addr == 3'd3)  stopped <= 1'b0;", ""),
    ("not busy", "busy = run &&", "busy = 1'b0 && run &&"),
    ("recording stuck", "c_push = st == S_REC && run", "c_push = 1'b0 && st == S_REC && run"),
    ("audio enable ignored", "(aon ? 17'(out_l)", "(1'b1 ? 17'(out_l)"),
    ("history survives a stop", "h1[i] <= 16'sd0;", "h1[i] <= h1[i];"),
    ("de-emphasis always", "if (code[6]) begin", "if (1'b1) begin"),
    ("de-emphasis never", "if (code[6]) begin", "if (1'b0) begin"),
    ("de-emphasis of 37.8 kHz at 18.9", "2'd1:    eg = 16'sd10330;", "2'd1:    begin eg = 16'sd6917;  eh = 16'sd1813; end"),
    ("de-emphasis without the 15 us", "eh = 16'sd1813", "eh = 16'sd0"),
    ("de-emphasis history shared", "ma <= 17'(h1[ch]) - 17'(lp[ch]);", "ma <= 17'(h1[ch]) - 17'(lp[0]);"),
    ("de-emphasis history kept", "lp[i] <= 16'sd0;", "lp[i] <= lp[i];"),
    ("beep pitch", "beep_high ? b_left[0]", "!beep_high ? b_left[0]"),
    ("acknowledge twice", "ack <= rst_n && (go || h_done)", "ack <= rst_n && (go || h_done || (ack && addr == 3'd5))"),
]
out = here / "out"
shutil.rmtree(out, ignore_errors=True)
out.mkdir()


def run(item):
    i, (name, a, b) = item
    if src.count(a) != 1:
        return f"FAIL {name}: the text is there {src.count(a)} times"
    d = out / f"f{i}"
    d.mkdir()
    (d / "news_sound.sv").write_text(src.replace(a, b))
    mk = subprocess.run(["make", "-s", "WARN=-Wno-fatal", f"OBJ={d}/obj", f"DUT={d}/news_sound.sv", f"{d}/obj/Vnews_sound"],
                        cwd=here, capture_output=True, text=True)
    exe = d / "obj/Vnews_sound"
    if mk.returncode:
        log = (d / "obj.log").read_text() if (d / "obj.log").exists() else mk.stdout + mk.stderr
        return f"FAIL {name}: does not build\n{log[:600]}"
    r = subprocess.run([exe, "1"], capture_output=True, text=True, timeout=900)
    hit = re.findall(r"^(FAIL.*)", r.stdout, re.M)
    shutil.rmtree(d / "obj")
    return f"caught  {name}: {hit[-1][5:]}" if r.returncode and hit else f"FAIL {name}: not noticed"


with ThreadPoolExecutor(2) as ex:
    res = list(ex.map(run, enumerate(FAULTS)))
print("\n".join(res))
bad = sum(x.startswith("FAIL") for x in res)
print(f"{'FAIL' if bad else 'PASS'} faults: {len(res) - bad} of {len(res)} caught")
sys.exit(bad != 0)
