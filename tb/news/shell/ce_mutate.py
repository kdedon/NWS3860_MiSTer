#!/usr/bin/env python3
"""ce_mutate.py <repo> <dir>: copies of the files that make the clock enables,
each with the faults that tb_ce.flt turns on."""
import sys
from pathlib import Path

EDITS = {
    "rtl/cpu/r3000_throttle.sv": [
        ("assign ce_next = step && !over && !ce;", "assign ce_next = (step && !over && !ce) || (tb_ce.flt[0] && ce);")],
    "rtl/news/n38_iop_cpu.sv": [
        ("ce   <= step && !hold;", "ce   <= (step && !hold) || (tb_ce.flt[1] && cnt == 3'd1);"),
        ("ce_f <= ce_q;", "ce_f <= tb_ce.flt[2] ? ce : tb_ce.flt[3] ? cnt == 3'd1 : ce_q;")],
    "rtl/dec/kmin_scc.sv": [("ce    <= !ce;", "ce    <= !ce || tb_ce.flt[4];")],
    "rtl/mem/r3000_bus_ce.sv": [
        ("always_ff @(posedge clk) if (!ce_next) begin", "always_ff @(posedge clk) if (!ce_next || tb_ce.flt[5]) begin"),
        ("always_ff @(posedge clk) if (!ce_next) {", "always_ff @(posedge clk) if (!ce_next || tb_ce.flt[5]) {")],
    "rtl/news/n38_top.sv": [
        ("if (ce) ce_rst_n <= rst_cnt == 8'hFF;",
         "if (ce || tb_ce.flt[6]) ce_rst_n <= tb_ce.flt[7] ? rst_cnt >= 8'd60 : rst_cnt == 8'hFF;")],
    "rtl/m68k/ap030_cache.v": [("if (rst || (ce && clr_all)) begin", "if ((rst && !tb_ce.flt[8]) || (ce && clr_all)) begin")],
    "rtl/cpu/ce_lutram.sv": [("always_ff @(posedge clk) if (en) begin", "always_ff @(posedge clk) if (en || tb_ce.flt[9]) begin")],
}
for name, edits in EDITS.items():
    s = Path(sys.argv[1], name).read_text()
    for a, b in edits:
        if s.count(a) != 1:
            sys.exit(f"{name}: '{a}' found {s.count(a)} times")
        s = s.replace(a, b)
    Path(sys.argv[2], Path(name).name).write_text(s)
