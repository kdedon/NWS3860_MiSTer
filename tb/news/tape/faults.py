#!/usr/bin/env python3
"""The tape bench must fail on each of these faults. JOBS builds at a time (default 1), in obj_faults."""
import os, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
RTL = HERE.parents[2] / "rtl" / "news" / "news_tape.sv"
FAULTS = [  # what, old, new
    ("no incorrect length for a record not of 512 bytes", "if (fixed && hdr != 32'd512) begin", "if (1'b0) begin"),
    ("file mark not passed", "pos <= rev ? pos - 32'd4 : pos + 32'd4;", "pos <= pos;"),
    ("odd record without its pad byte", "rec <= 32'd8 + hdr + {31'd0, hdr[0]};", "rec <= 32'd8 + hdr;"),
    ("end of data as NO SENSE", "RS_EOD:  {s_key, s_asc, s_ascq} <= {4'h8, 8'h00, 8'h05};", "RS_EOD:  {s_key, s_asc, s_ascq} <= {4'h0, 8'h00, 8'h05};"),
    ("residue one short", "assign left = var_rd ? tlen : {8'd0, cnt};", "assign left = var_rd ? tlen : {8'd0, cnt - 24'd1};"),
    ("variable residue of the wrong sign", "rinfo <= tlen - hdr;", "rinfo <= hdr - tlen;"),
    ("SILI ignored", "!(sili && hdr < tlen)", "!(1'b0 && hdr < tlen)"),
    ("inquiry additional length 32", "6'd4:    inq = 8'd31;", "6'd4:    inq = 8'd32;"),
    ("only density 0 accepted", "(ms_dens != 8'h00 && ms_dens != 8'h05 && ms_dens != 8'h0F && ms_dens != 8'h10)", "(ms_dens != 8'h00)"),
    ("no unit attention for a new tape", "        ua      <= 1'b1;\n        ua_rst  <= 1'b0;", "        ua      <= 1'b0;\n        ua_rst  <= 1'b0;"),
    ("spacing back moves forward", "pos <= rev ? pos - rec : pos + rec;", "pos <= pos + rec;"),
    ("fill past the end of the image", "fl_n   <= nsec - ms >= 23'd8 ? 4'd8 : 4'(nsec - ms);", "fl_n   <= 4'd8;"),
    ("byte read before it came", "if (off[12:0] < got) begin", "if (1'b1) begin"),
    ("a new tape keeps the window", "        wvalid <= 1'b0;\n        dirty  <= 1'b0;", "        dirty  <= 1'b0;"),
    ("bus reset does not rewind", "if (!por_n || img_mounted || i_rst) begin", "if (!por_n || img_mounted) begin"),
    ("read-only image written", "wp      <= img_readonly || img_size", "wp      <= img_size"),
    ("MODE SENSE without write protect", "4'd2:    reply = {wp, bmode, 4'd0};", "4'd2:    reply = {1'b0, bmode, 4'd0};"),
    ("WRITE FILEMARKS of 0 refused when protected", "(op == 8'h10 && len24 != 24'd0)", "op == 8'h10"),
    ("no write-back before a write's status", "S_FIN: if (wcmd && !wbd) begin", "S_FIN: if (1'b0) begin"),
    ("no end of data marker after a record", "K_TRL:   wk <= K_EOM;", "K_TRL:   ex <= X_WN;"),
    ("odd record written without its pad byte", "wk   <= !fixed && tlen[0] ? K_PAD : K_TRL;", "wk   <= K_TRL;"),
    ("file mark written as length 1", ": 32'd0;\n              rec    <=", ": 32'd1;\n              rec    <="),
    ("no room check", "if (!w_fit) begin", "if (1'b0) begin"),
    ("no room kept for file marks", "(b1[0] ? 32'd532 :", "(b1[0] ? 32'd524 :"),
    ("end of medium as VOLUME OVERFLOW", "RS_EOM:  {s_key, s_asc, s_ascq} <= {4'h0,", "RS_EOM:  {s_key, s_asc, s_ascq} <= {4'hD,"),
    ("writing anywhere", "else if (wcmd && !at_bot && !wok) begin", "else if (1'b0) begin"),
    ("spacing back keeps the write position", "wok <= !rev && res != RS_MED;", "wok <= res != RS_MED;"),
    ("a new tape keeps the written window", "        wvalid <= 1'b0;\n        dirty  <= 1'b0;", "        wvalid <= 1'b0;"),
    ("a store goes on after a new tape", "if (beyond || (fw && (fx || img_mounted))) begin", "if (beyond) begin"),
    ("no write-back while the bus is free", "end else if (dirty && idle && fl_free) wb_go <= 1'b1;", "end"),
    ("write-back not cancelled by a new tape", "FL_REQ:  if (img_mounted && fl_w) fl <= FL_IDLE;", "FL_REQ:  if (1'b0) fl <= FL_IDLE;"),
    ("store while the window fills", "if (fw ? fl_free : !fl_w || fl == FL_IDLE) begin", "if (fw ? 1'b1 : !fl_w || fl == FL_IDLE) begin"),
    ("REQUEST SENSE clears nothing", "end else begin\n          chk    <= res != RS_GOOD;", "end else if (op == 8'h03) st <= S_STAT; else begin\n          chk    <= res != RS_GOOD;"),
]


def run(n):
    what, old, new = FAULTS[n]
    d = HERE / "obj_faults" / str(n)
    shutil.rmtree(d, ignore_errors=True)
    d.mkdir(parents=True)
    s = RTL.read_text()
    if s.count(old) != 1:
        return f"FAIL {what}: {s.count(old)} places"
    (d / "news_tape.sv").write_text(s.replace(old, new))
    r = subprocess.run(["make", "-s", "test", f"RTL={d}/news_tape.sv", f"OBJ={d}/obj", "SEEDS=1 2", "CMDS=800",
                        "VOPT=-MAKEFLAGS 'OPT_FAST=-O0 OPT_GLOBAL=-O0 OPT_SLOW=-O0'"],
                       cwd=HERE, capture_output=True, text=True, timeout=1800)
    shutil.rmtree(d, ignore_errors=True)
    lines = (r.stdout + r.stderr).splitlines()
    caught = r.returncode != 0 or any(x.startswith("FAIL") for x in lines)
    return f"{'PASS caught' if caught else 'FAIL missed'}: {what}"


res = []
with ThreadPoolExecutor(int(os.environ.get("JOBS", "1"))) as ex:
    for r in ex.map(run, range(len(FAULTS))):
        res.append(r)
        print(r, flush=True)
shutil.rmtree(HERE / "obj_faults", ignore_errors=True)
bad = sum(not x.startswith("PASS") for x in res)
print(f"{'PASS' if not bad else 'FAIL'} faults: {len(res) - bad} of {len(res)} caught")
sys.exit(bad != 0)
