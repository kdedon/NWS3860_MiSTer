// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// 2^AW bytes with two read/write ports on one clock, in M10K. A port that
// writes reads back the new byte; the same byte written by both ports at
// once is undefined.
`default_nettype none

module news_dpram8 #(
  parameter int AW = 13
) (
  input  logic          clk,
  input  logic          a_we,
  input  logic [AW-1:0] a_addr,
  input  logic [7:0]    a_wd,
  output logic [7:0]    a_rd,
  input  logic          b_we,
  input  logic [AW-1:0] b_addr,
  input  logic [7:0]    b_wd,
  output logic [7:0]    b_rd
);

  (* ramstyle = "M10K, no_rw_check" *) logic [7:0] mem [2**AW];

  always_ff @(posedge clk) begin
    if (a_we) begin
      mem[a_addr] <= a_wd;
      a_rd        <= a_wd;
    end else a_rd <= mem[a_addr];
  end

  always_ff @(posedge clk) begin
    if (b_we) begin
      mem[b_addr] <= b_wd;
      b_rd        <= b_wd;
    end else b_rd <= mem[b_addr];
  end

endmodule
`default_nettype wire
