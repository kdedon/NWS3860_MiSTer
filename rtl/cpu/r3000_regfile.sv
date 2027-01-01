// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer 181dfb2, rtl/cpu/r3000_regfile.sv.
// 32x32 register file, two read ports (one array copy each), one write port.
// Reads are asynchronous with write-first bypass; r0 reads zero.
`default_nettype none

module r3000_regfile #(
  parameter bit FWD = 1'b1          // see ce_lutram
) (
  input  logic        clk,
  input  logic        en,           // clock enable for every register
  input  logic        we,
  input  logic [4:0]  waddr,
  input  logic [31:0] wdata,
  input  logic [4:0]  raddr_a,
  output logic [31:0] rdata_a,
  input  logic [4:0]  raddr_b,
  output logic [31:0] rdata_b
);

  logic [31:0] qa, qb;
  ce_lutram #(.AW(5), .W(32), .R(2), .B(1), .FWD(FWD)) u_mem (
    .clk, .en, .we(we), .waddr(waddr), .wdata(wdata), .raddr({raddr_b, raddr_a}), .q({qb, qa}));

  always_comb begin
    if (raddr_a == 5'd0)                 rdata_a = 32'd0;
    else if (we && waddr == raddr_a)     rdata_a = wdata;
    else                                 rdata_a = qa;
  end

  always_comb begin
    if (raddr_b == 5'd0)                 rdata_b = 32'd0;
    else if (we && waddr == raddr_b)     rdata_b = wdata;
    else                                 rdata_b = qb;
  end

endmodule
