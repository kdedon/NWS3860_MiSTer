#!/usr/bin/env python3
"""Split n38_mem's test-and-set: end the access after the read and queue the
write of 80000000 as one of its own, so other clients can get between."""
import sys
s = open(sys.argv[1]).read()
def sub(a, b):
    global s
    assert s.count(a) == 1, a
    s = s.replace(a, b)
# the old word is acked after the read, then the port is given back; the
# client's write half runs when the port is next free for it
sub("assign ack     = ob_ack || (m_ack && !tas_rd);", "assign ack     = ob_ack || m_ack;")
sub("assign done    = ack && c_last;",
    "assign done    = ack && c_last;\n"
    "  logic late;\n  logic [26:2] late_a;\n"
    "  always_ff @(posedge clk) begin\n"
    "    if (!rst_n) late <= 1'b0;\n"
    "    else if (tas_rd && m_ack) begin late <= 1'b1; late_a <= addr; end\n"
    "    else if (load_late) late <= 1'b0;\n  end\n"
    "  logic load_late;\n"
    "  assign load_late = late && (!busy || done);")
sub("assign load = (!busy || done) && (nxt & c_req) != 7'd0;",
    "assign load = (!busy || done) && (nxt & c_req) != 7'd0 && !load_late;")
sub("else if (load) busy <= 1'b1;", "else if (load || load_late) busy <= 1'b1;")
sub("else if (load) cur <= nxt;", "else if (load) cur <= nxt;\n    else if (load_late) cur <= '0;")
sub("end else if (tas_rd && m_ack) begin\n      m_we    <= 1'b1;",
    "end else if (load_late) begin\n      addr    <= late_a;\n      m_burst <= 6'd1;\n      m_we    <= 1'b1;")
open(sys.argv[2], "w").write(s)
