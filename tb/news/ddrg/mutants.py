"""make faults: the bench must fail on each planted fault in the guard."""
import pathlib, subprocess, sys
HERE = pathlib.Path(__file__).resolve().parent
GRD = HERE.parents[2] / "rtl" / "news" / "news_ddr_guard.sv"
FAULTS = [
    ("words not owed reach the user", "assign u_dout_ready = ddr_dout_ready && owe != 12'd0;", "assign u_dout_ready = ddr_dout_ready;"),
    ("a cut write burst is not sent again", "if (&t[7:0]) st <= rl != 8'd0 ? REST : RUN;", "if (&t[7:0]) st <= RUN;"),
    ("the user may give a command as RESET comes", "u_busy = ddr_busy || r;\n      end\n      HOLD", "u_busy = ddr_busy;\n      end\n      HOLD"),
    ("no empty writes to close a burst", "if (&t) begin st <= FILL;", "if (&t) begin st <= rl != 8'd0 ? REST : RUN;"),
]
bad = 0
for name, old, new in FAULTS:
    s = GRD.read_text()
    assert s.count(old) == 1, name
    d = HERE / "obj" / "fault"
    d.mkdir(parents=True, exist_ok=True)
    (d / "news_ddr_guard.sv").write_text(s.replace(old, new))
    r = subprocess.run(["make", "-s", "test", f"GRD={d}/news_ddr_guard.sv", f"O={d}/o", "N=150"], cwd=HERE,
                       capture_output=True, text=True)
    caught = r.returncode != 0 and "FAIL" in r.stdout + r.stderr
    print(("caught  " if caught else "MISSED  ") + name)
    bad += not caught
print("PASS faults" if bad == 0 else f"FAILED {bad} faults missed")
sys.exit(bad != 0)
