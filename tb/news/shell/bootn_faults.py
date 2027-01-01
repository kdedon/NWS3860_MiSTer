#!/usr/bin/env python3
"""make bootn must fail on each of these faults in copies of n38_top.sv. Builds in obj_bootnf.
Arguments: fault numbers to run, else all."""
import os, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
TOP = HERE.parents[2] / "rtl/news/n38_top.sv"
FAULTS = [  # what, old, new
    ("boot2.rom at the fonts' place", "ld_va = {4'hA, ld_addr[17:2]};", "ld_va = {2'b11, ld_addr[19:2]};"),
    ("boot3.rom at the kanji ROM's place", "ld_va = {2'b11, ld_addr[19:2]};", "ld_va = {4'hA, ld_addr[17:2]};"),
    ("boot1.rom's size not checked", "idrom_we   <= id_ld && ld_wr && ld_addr[26:8] == 19'd0;", "idrom_we   <= id_ld && ld_wr;"),
    ("boot3.rom's size not checked", "ld_in = ld_addr[26:20] == 7'd0;", "ld_in = 1'b1;"),
    ("boot0.rom past 64 KB to the ID ROM, as boot.rom was",
     "idrom_we   <= id_ld && ld_wr && ld_addr[26:8] == 19'd0;",
     "idrom_we   <= ld_wr && (id_ld && ld_addr[26:8] == 19'd0 || ld_rom && ld_file == 2'd0 && ld_addr[26:8] == 19'h00100);"),
    ("running without boot1.rom", "assign rom_ok = &got;", "assign rom_ok = got[0];"),
    ("boot1.rom over a picked ID ROM", "ld_file == 2'd1 && !picked;", "ld_file == 2'd1;"),
    ("a picked ID ROM not written", "assign id_ld = ld_pick ||", "assign id_ld = 1'b0 && ld_pick ||"),
    ("a picked ID ROM does not reset", "want_rst = reset || ld_rom || ld_pick ||", "want_rst = reset || ld_rom ||"),
    ("a short picked ID ROM runs", "if (!por_n || (id_ld && !id_ld_q))", "if (!por_n || (ld_rom && ld_file == 2'd1 && !id_ld_q))"),
    ("a pick kept past a core load", "if (!por_n)       picked <= 1'b0;", "if (1'b0)         picked <= 1'b0;"),
    ("a boot2.rom load does not reset", "want_rst = reset || ld_rom || ld_pick ||", "want_rst = reset || (ld_rom && ld_file != 2'd2) || ld_pick ||"),
]


def run(n):
    what, old, new = FAULTS[n]
    d = HERE / "obj_bootnf" / str(n)
    shutil.rmtree(d, ignore_errors=True)
    d.mkdir(parents=True)
    s = TOP.read_text()
    if s.count(old) != 1:
        return f"FAIL {what}: {s.count(old)} places"
    (d / "n38_top.sv").write_text(s.replace(old, new))
    try:
        r = subprocess.run(["make", "-s", "bootn", f"BTOP={d}/n38_top.sv", f"BOBJ={d}/obj"], cwd=HERE,
                           capture_output=True, text=True, timeout=1800)
        out = r.stdout
    except subprocess.TimeoutExpired:
        out, r = "", None
    shutil.rmtree(d, ignore_errors=True)
    lines = out.splitlines()
    if r is None or not any(x.startswith(("PASS boot files", "FAIL boot files")) for x in lines):
        return f"FAIL {what}: did not build or run to the end"
    caught = r.returncode != 0 and any(x.startswith("FAIL boot files") for x in lines)
    return f"{'PASS caught' if caught else 'FAIL missed'}: {what}"


with ThreadPoolExecutor(int(os.environ.get("JOBS", "2"))) as pool:
    res = list(pool.map(run, [int(x) for x in sys.argv[1:]] or range(len(FAULTS))))
print("\n".join(res))
shutil.rmtree(HERE / "obj_bootnf", ignore_errors=True)
bad = sum(not x.startswith("PASS") for x in res)
print(f"{'PASS' if not bad else 'FAIL'} faults: {len(res) - bad} of {len(res)} caught")
sys.exit(bad != 0)
