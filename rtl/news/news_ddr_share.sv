// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// Two masters, the network (a) and the disks (b), on the second port of
// ddr_arb. Each waits for at most one burst of the other: after a burst the
// port goes to the other one if it asks, and it changes hands while its owner
// asks for nothing. A master has one burst under way; its next command is
// held, as by the port's own busy, until the beats of a read are there.
// With OUTREG the command leaves through a stage of two entries whose busy
// toward the masters is a flop, so no path runs from a master to the port's
// arbiter.
`default_nettype none

module news_ddr_share #(
  parameter bit OUTREG = 1'b0
) (
  input  logic        clk,
  input  logic        rst_n,

  input  logic        a_rd,
  input  logic        a_we,
  input  logic [28:0] a_addr,
  input  logic [7:0]  a_burst,
  input  logic [63:0] a_din,
  output logic        a_busy,
  output logic        a_dout_ready,

  input  logic        b_rd,
  input  logic        b_we,
  input  logic [28:0] b_addr,
  input  logic [7:0]  b_burst,
  input  logic [63:0] b_din,
  output logic        b_busy,
  output logic        b_dout_ready,

  input  logic        busy,
  input  logic        dout_ready,
  output logic        rd,
  output logic        we,
  output logic [28:0] addr,
  output logic [7:0]  burst,
  output logic [63:0] din
);

  // Justification: (reg-a) the port's owner; a read or a write burst under
  // way and its beats still to come.
  logic       sel, rd_on, wr_on;
  logic [7:0] left;

  logic       want, other, acc, last;
  // the chosen master's command, and the busy it sees
  logic        c_rd, c_we, c_busy;
  logic [28:0] c_addr;
  logic [7:0]  c_burst;
  logic [63:0] c_din;
  assign want  = sel ? b_rd || b_we : a_rd || a_we;
  assign other = sel ? a_rd || a_we : b_rd || b_we;
  assign acc   = (c_rd || c_we) && !c_busy;
  assign last  = rd_on ? dout_ready && left == 8'd1 : acc && c_we && (wr_on ? left == 8'd1 : c_burst == 8'd1);

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      sel   <= 1'b0;
      rd_on <= 1'b0;
      wr_on <= 1'b0;
    end else begin
      if (last) begin
        rd_on <= 1'b0;
        wr_on <= 1'b0;
      end else if (acc && c_rd) rd_on <= 1'b1;
      else if (acc)           wr_on <= 1'b1;
      if (other && (last || (!rd_on && !wr_on && !want))) sel <= !sel;
    end
    if (rd_on)    left <= left - {7'd0, dout_ready};
    else if (acc) left <= (wr_on ? left : c_burst) - {7'd0, c_we};
  end

  assign c_rd         = sel ? b_rd : a_rd;
  assign c_we         = sel ? b_we : a_we;
  assign c_addr       = sel ? b_addr : a_addr;
  assign c_burst      = sel ? b_burst : a_burst;
  assign c_din        = sel ? b_din : a_din;
  assign a_busy       = sel || rd_on || c_busy;
  assign b_busy       = !sel || rd_on || c_busy;
  assign a_dout_ready = !sel && dout_ready;
  assign b_dout_ready = sel && dout_ready;

  generate if (OUTREG) begin : g_out
    // Justification: (reg-b) the command at the port, and one taken while
    // the port was busy, which c_busy flags. Beats keep their order.
    localparam int CW = 2 + 29 + 8 + 64;
    logic          o_v, k_v, free;
    logic [CW-1:0] o_cmd, k_cmd, c_cmd;
    assign c_cmd  = {c_rd, c_we, c_addr, c_burst, c_din};
    assign c_busy = k_v;
    assign free   = !o_v || !busy;
    always_ff @(posedge clk) begin
      if (!rst_n) begin
        o_v <= 1'b0;
        k_v <= 1'b0;
      end else if (free) begin
        o_v <= k_v || acc;
        k_v <= 1'b0;
      end else if (acc) k_v <= 1'b1;
    end
    always_ff @(posedge clk) if (free) o_cmd <= k_v ? k_cmd : c_cmd;
    always_ff @(posedge clk) if (!k_v) k_cmd <= c_cmd;
    assign {rd, we}           = o_v ? o_cmd[CW-1 -: 2] : 2'b00;
    assign {addr, burst, din} = o_cmd[CW-3:0];
  end else begin : g_through
    assign c_busy = busy;
    assign {rd, we, addr, burst, din} = {c_rd, c_we, c_addr, c_burst, c_din};
  end endgenerate

endmodule

`default_nettype wire
