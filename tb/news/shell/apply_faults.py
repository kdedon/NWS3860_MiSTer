#!/usr/bin/env python3
"""make apply must fail on each of these faults in copies of NWS3860.sv. Builds in obj_applyf."""
import os, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
NWS = HERE.parents[2] / "NWS3860.sv"
FAULTS = [  # what, old, new
    ("I/O processor not in RESET_MASK", "64'h0000_0700_001C_03E0", "64'h0000_0700_000C_03E0"),
    ("DIP 6 not in RESET_MASK", "64'h0000_0700_001C_03E0", "64'h0000_0700_001C_01E0"),
    ("a live bit in RESET_MASK", "64'h0000_0700_001C_03E0", "64'h0000_0704_001C_03E0"),
    ("a Boards bit not in RESET_MASK", "64'h0000_0700_001C_03E0", "64'h0000_0300_001C_03E0"),
    ("applied latched while running", "if (!running) applied <= taken;", "applied <= taken;"),
    ("marker not cleared by the reset", "if (!running) applied <= taken;", "if (!running && applied == 64'd0) applied <= taken;"),
]


def run(n):
    what, old, new = FAULTS[n]
    d = HERE / "obj_applyf" / str(n)
    shutil.rmtree(d, ignore_errors=True)
    d.mkdir(parents=True)
    s = NWS.read_text()
    if s.count(old) != 1:
        return f"FAIL {what}: {s.count(old)} places"
    (d / "NWS3860.sv").write_text(s.replace(old, new))
    r = subprocess.run(["make", "-s", "apply", f"NWS={d}/NWS3860.sv", f"APPLY={d}/obj"], cwd=HERE,
                       capture_output=True, text=True)
    lines = r.stdout.splitlines()
    built = any(x.startswith(("PASS tb_apply", "FAIL tb_apply")) for x in lines)
    shutil.rmtree(d, ignore_errors=True)
    if not built:
        return f"FAIL {what}: did not build or run"
    caught = r.returncode != 0 and any(x.startswith("FAIL tb_apply") for x in lines)
    return f"{'PASS caught' if caught else 'FAIL missed'}: {what}"


with ThreadPoolExecutor(int(os.environ.get("JOBS", "2"))) as pool:
    res = list(pool.map(run, range(len(FAULTS))))
print("\n".join(res))
shutil.rmtree(HERE / "obj_applyf", ignore_errors=True)
bad = sum(not x.startswith("PASS") for x in res)
print(f"{'PASS' if not bad else 'FAIL'} faults: {len(res) - bad} of {len(res)} caught")
sys.exit(bad != 0)
