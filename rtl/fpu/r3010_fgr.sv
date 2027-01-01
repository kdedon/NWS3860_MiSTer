// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer 181dfb2, rtl/fpu/r3010_fgr.sv.
// FP general registers: 32 x 32 bits as 16 even/odd pairs, each bank with
// three write ports (commit, background completion, LWC1) and two
// asynchronous read ports. Every write port owns one array copy per read
// port; a live-value table records which port wrote each register last.
// Two ports never write the same register in one cycle.
`default_nettype none

module r3010_fgr #(
  parameter bit FWD = 1'b1    // see ce_lutram
) (
  input  logic        clk,
  input  logic        en,           // clock enable for every register
  input  logic [2:0]  we_e,      // per port, even bank
  input  logic [2:0]  we_o,      // per port, odd bank
  input  logic [3:0]  waddr_a,
  input  logic [3:0]  waddr_b,
  input  logic [3:0]  waddr_c,
  input  logic [31:0] wdata_ae,
  input  logic [31:0] wdata_ao,
  input  logic [31:0] wdata_be,
  input  logic [31:0] wdata_bo,
  input  logic [31:0] wdata_c,
  input  logic [3:0]  raddr_s,
  input  logic [3:0]  raddr_t,
  output logic [31:0] rs_e,
  output logic [31:0] rs_o,
  output logic [31:0] rt_e,
  output logic [31:0] rt_o
);

  // Indexed by read port {t, s} and bank {o, e}.
  logic [1:0][1:0][31:0] qa, qb, qc;

  ce_lutram #(.AW(4), .W(32), .R(2), .B(2), .FWD(FWD)) u_a (
    .clk, .en, .we({we_o[0], we_e[0]}), .waddr(waddr_a), .wdata({wdata_ao, wdata_ae}),
    .raddr({raddr_t, raddr_s}), .q(qa));
  ce_lutram #(.AW(4), .W(32), .R(2), .B(2), .FWD(FWD)) u_b (
    .clk, .en, .we({we_o[1], we_e[1]}), .waddr(waddr_b), .wdata({wdata_bo, wdata_be}),
    .raddr({raddr_t, raddr_s}), .q(qb));
  ce_lutram #(.AW(4), .W(32), .R(2), .B(2), .FWD(FWD)) u_c (
    .clk, .en, .we({we_o[2], we_e[2]}), .waddr(waddr_c), .wdata({wdata_c, wdata_c}),
    .raddr({raddr_t, raddr_s}), .q(qc));

  // Justification: (reg-a) last writer of each register, per bank
  logic [1:0] lvt_e [16];
  logic [1:0] lvt_o [16];

  always_ff @(posedge clk) if (en) begin
    for (int i = 0; i < 16; i++) begin
      if      (we_e[0] && waddr_a == 4'(i)) lvt_e[i] <= 2'd0;
      else if (we_e[1] && waddr_b == 4'(i)) lvt_e[i] <= 2'd1;
      else if (we_e[2] && waddr_c == 4'(i)) lvt_e[i] <= 2'd2;
      if      (we_o[0] && waddr_a == 4'(i)) lvt_o[i] <= 2'd0;
      else if (we_o[1] && waddr_b == 4'(i)) lvt_o[i] <= 2'd1;
      else if (we_o[2] && waddr_c == 4'(i)) lvt_o[i] <= 2'd2;
    end
  end

  function automatic logic [31:0] pick(input logic [1:0] l, input logic [31:0] a,
                                       input logic [31:0] b, input logic [31:0] c);
    return l == 2'd0 ? a : l == 2'd1 ? b : c;
  endfunction

  assign rs_e = pick(lvt_e[raddr_s], qa[0][0], qb[0][0], qc[0][0]);
  assign rs_o = pick(lvt_o[raddr_s], qa[0][1], qb[0][1], qc[0][1]);
  assign rt_e = pick(lvt_e[raddr_t], qa[1][0], qb[1][0], qc[1][0]);
  assign rt_o = pick(lvt_o[raddr_t], qa[1][1], qb[1][1], qc[1][1]);

endmodule
