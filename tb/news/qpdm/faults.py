#!/usr/bin/env python3
"""The bench must fail on each of these faults, one build at a time, in obj_faults.
ONLY=3,7 runs some of them."""
import os, shutil, subprocess, sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
RTL = HERE.parents[2] / "rtl"
FILE = "news/news_qpdm.sv"
FAULTS = [  # what, old, new
    ("function 5 without the color", "3'd5:    rop = (d & ~s) | (s & c);", "3'd5:    rop = (d & ~s) | s;"),
    ("inactive planes drawn", "beat_q <= (res & {8{act}}) | (dq & ~{8{act}});", "beat_q <= res;"),
    ("chips' nibbles swapped", "nib = {4'(w >> {p1, 2'b00}), 4'(w >> {p0, 2'b00})};",
     "nib = {4'(w >> {p0, 2'b00}), 4'(w >> {p1, 2'b00})};"),
    ("relative taken as absolute", "ea = (am == 2'b10) ?", "ea = (am == 2'b11) ?"),
    ("copy always downwards", "b_up <= opc == O_COPY && p1y > p0y;", "b_up <= 1'b0;"),
    ("source inverted ignored", "if (b_si) v = ~v;", "if (1'b0) v = ~v;"),
    ("single plane from the wrong chip half", "{{4{v[7 - fp]}}, {4{v[3 - fp]}}}", "{{4{v[3 - fp]}}, {4{v[7 - fp]}}}"),
    ("right edge one pixel long", "dmask[i] = c >= lo && c <= hi;", "dmask[i] = c >= lo && c <= hi + 15'sd1;"),
    ("clipping off for rectangles", "b_noclip <= opc != O_RECT && opc != O_COPY;", "b_noclip <= 1'b1;"),
    ("clip rows ignored", "(r_dy >= cl_y0 && r_dy <= cl_y1)", "1'b1"),
    ("burst over the line's end", "if (r < l) l = r;", "if (1'b0) l = r;"),
    ("lane rotation lost", "j = 3'(l) - rot;", "j = 3'(l);"),
    ("source word in the wrong lane word", "ln_wa[l] = sbase + k[7:0] + {7'd0, 3'(l) < rot};", "ln_wa[l] = sbase + k[7:0];"),
    ("host bits backwards", "{8{bi_q[15 - j - (k[0] ? 8 : 0)]}}", "{8{bi_q[j + (k[0] ? 8 : 0)]}}"),
    ("host words through the function", "assign res = b_host ? sq :", "assign res = 1'b0 ? sq :"),
    ("output past the block", "{oc, kd[0], 3'(i)} <= 14'(hi);", "1'b1;"),
    ("output ignores the activity bits", "|(ln_q[i] & act) &&", "|ln_q[i] &&"),
    ("DMX block still drawn", "row_ok <= !b_dmx &&", "row_ok <="),
    ("line tie steps", "if (err > 0) begin", "if (err >= 0) begin"),
    ("Line Current draws its first point", "first  <= opc != O_LINC;", "first  <= 1'b1;"),
    ("end point not forced", "(i_n == maj && ep)", "1'b0"),
    ("style phase reset each line", "end else if (go && opc == O_SLSP) begin", "end else if (go && (opc == O_SLSP || opc == O_LINE)) begin"),
    ("dash and space swapped", "2'd1:       lsc <= ls_dash;", "2'd1:       lsc <= ls_space;"),
    ("line pixels unclipped", "else if (clip_on && (lx < cl_x0", "else if (1'b0 && (lx < cl_x0"),
    ("cache written back without a hit check", "else if (cv && ca == pa)", "else if (cv)"),
    ("dirty word dropped", "else if (cv && cdirty)                           lst <= L_WB;", "else if (1'b0)    lst <= L_WB;"),
    ("CPP not moved by a line", "O_LINE, O_LINC: if (!l_abort) begin cpp_x <= p1x;", "O_LINE, O_LINC: if (1'b0) begin cpp_x <= p1x;"),
    ("continuation lost", "dst <= more ? D_ARG : D_OP;", "dst <= D_OP;"),
    ("Block In FIFO overrun", "assign take_in  = acc && we && (both || alone1 || alone0) && p_blk && !bi_full;",
     "assign take_in  = acc && we && (both || alone1 || alone0) && p_blk;"),
    ("Y wraps at 512", "assign pa = {ly[9:0], lx[10:3]};", "assign pa = {1'b0, ly[8:0], lx[10:3]};"),
]


def run(n, args):
    what, old, new = FAULTS[n]
    d = HERE / "obj_faults"
    shutil.rmtree(d, ignore_errors=True)
    (d / "rtl" / FILE).parent.mkdir(parents=True)
    s = (RTL / FILE).read_text()
    if s.count(old) != 1:
        return f"FAIL {what}: {s.count(old)} places"
    (d / "rtl" / FILE).write_text(s.replace(old, new))
    b = subprocess.run(["make", "-s", f"{d}/obj/Vnews_qpdm", f"OBJ={d}/obj", f"RTL={d}/rtl"], cwd=HERE,
                       capture_output=True, text=True, timeout=1200)
    if b.returncode:
        return f"FAIL {what}: does not build\n{b.stdout[-500:]}"
    r = subprocess.run(["./run.sh", *args], cwd=HERE, capture_output=True, text=True, env={"OBJ": f"{d}/obj", "PATH": "/usr/bin:/bin"},
                       timeout=7200)
    shutil.rmtree(d, ignore_errors=True)
    why = next((x for x in r.stdout.splitlines() if "FAIL" in x and x != "FAIL"), "")
    return f"{'PASS caught' if r.returncode else 'FAIL missed'}: {what} ({why[:100]})"


args = [" ".join(map(str, range(1, 5))), "300"] + sys.argv[1:]
res = []
only = os.environ.get("ONLY")
for n in ([int(x) for x in only.split(",")] if only else range(len(FAULTS))):
    res.append(run(n, args)); print(res[-1], flush=True)
shutil.rmtree(HERE / "out" / "obj", ignore_errors=True)
bad = sum(not x.startswith("PASS") for x in res)
print(f"{'PASS' if not bad else 'FAIL'} faults: {len(res) - bad} of {len(res)} caught")
sys.exit(bad != 0)
