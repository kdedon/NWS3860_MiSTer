// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer 181dfb2, rtl/cpu/r3000_caches.sv.
// I- and D-cache with the swap (SR.SwC) mux: swapped, the data side uses the
// I-cache and fetch uses the D-cache.
//
//   fetch side ---+---X---> I-cache (ICB)
//   data side  ---+---X---> D-cache (DCB)
//
// swap_rd steers this cycle's reads; it is registered to steer their results
// and compares. swap_wr steers writes. icb and dcb select each array's size
// (r3000_cache), and stay with the array when it is swapped.
`default_nettype none

module r3000_caches #(
  parameter int ICB = 16,
  parameter int DCB = 16,
  parameter int ICBMIN = ICB,
  parameter int DCBMIN = DCB
) (
  input  logic        clk,
  input  logic        en,           // clock enable for every register
  input  logic [4:0]  icb,
  input  logic [4:0]  dcb,
  input  logic        swap_rd,
  input  logic        swap_wr,
  // fetch side
  input  logic [31:2] i_raddr,
  input  logic [31:2] i_pa,
  output logic        i_ok,
  output logic        i_hit,
  output logic [31:0] i_data,
  input  logic        i_we,
  input  logic [31:2] i_waddr,
  input  logic [31:0] i_wdata,
  // data side
  input  logic [31:2] d_raddr,
  input  logic [31:2] d_pa,
  output logic        d_ok,
  output logic        d_hit,
  output logic [31:0] d_data,
  input  logic        d_we,
  input  logic [31:2] d_waddr,
  input  logic        d_wvalid,
  input  logic [31:0] d_wdata
);

  logic        swq;
  always_ff @(posedge clk) if (en) swq <= swap_rd;

  logic        ic_ok, ic_hit, dc_ok, dc_hit;
  logic [31:0] ic_q, dc_q;

  r3000_cache #(.CB(ICB), .CBMIN(ICBMIN)) u_ic (
    .clk    (clk),
    .en     (en),
    .cb     (icb),
    .raddr  (swap_rd ? d_raddr : i_raddr),
    .pa     (swq ? d_pa : i_pa),
    .ok     (ic_ok),
    .hit    (ic_hit),
    .q_data (ic_q),
    .we     (swap_wr ? d_we : i_we),
    .waddr  (swap_wr ? d_waddr : i_waddr),
    .wvalid (swap_wr ? d_wvalid : 1'b1),
    .wdata  (swap_wr ? d_wdata : i_wdata)
  );

  r3000_cache #(.CB(DCB), .CBMIN(DCBMIN)) u_dc (
    .clk    (clk),
    .en     (en),
    .cb     (dcb),
    .raddr  (swap_rd ? i_raddr : d_raddr),
    .pa     (swq ? i_pa : d_pa),
    .ok     (dc_ok),
    .hit    (dc_hit),
    .q_data (dc_q),
    .we     (swap_wr ? i_we : d_we),
    .waddr  (swap_wr ? i_waddr : d_waddr),
    .wvalid (swap_wr ? 1'b1 : d_wvalid),
    .wdata  (swap_wr ? i_wdata : d_wdata)
  );

  assign i_ok   = swq ? dc_ok  : ic_ok;
  assign i_hit  = swq ? dc_hit : ic_hit;
  assign i_data = swq ? dc_q   : ic_q;
  assign d_ok   = swq ? ic_ok  : dc_ok;
  assign d_hit  = swq ? ic_hit : dc_hit;
  assign d_data = swq ? ic_q   : dc_q;

endmodule
