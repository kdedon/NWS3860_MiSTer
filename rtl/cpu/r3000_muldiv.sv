// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer 181dfb2, rtl/cpu/r3000_muldiv.sv.
// HI/LO and the multiply/divide unit. MULT/MULTU take LAT_MUL cycles,
// DIV/DIVU LAT_DIV cycles from start; busy stalls MFHI/MFLO. A new start
// while busy restarts the unit. Division is restoring, one bit per cycle,
// on magnitudes; x/0 and 0x80000000/-1 fall out of the iteration.
`default_nettype none

module r3000_muldiv
  import r3000_pkg::*;
#(
  parameter int LAT_MUL = 12,
  parameter int LAT_DIV = 35
) (
  input  logic        clk,
  input  logic        en,           // clock enable for every register
  input  logic        rst_n,
  input  logic        ce,
  input  logic        start,      // MULT/DIV entering the memory stage
  input  md_e         op,
  input  logic [31:0] a,          // rs
  input  logic [31:0] b,          // rt
  input  logic        mthi,       // MTHI/MTLO commit
  input  logic        mtlo,
  input  logic [31:0] mt_val,
  output logic [31:0] hi,
  output logic [31:0] lo,
  output logic        busy,
  output logic        done
);

  logic       go_mul, go_div, sgn;
  assign go_mul = start && (op == MD_MULT || op == MD_MULTU);
  assign go_div = start && (op == MD_DIV  || op == MD_DIVU);
  assign sgn    = (op == MD_MULT) || (op == MD_DIV);

  // Justification: busy counter, cycles until HI/LO are written.
  logic [5:0] cnt;
  logic       is_div;

  always_ff @(posedge clk) if (en) begin
    if (!rst_n)      cnt <= 6'd0;
    else if (go_mul) cnt <= 6'(LAT_MUL);
    else if (go_div) cnt <= 6'(LAT_DIV);
    else if (ce && cnt != 6'd0) cnt <= cnt - 6'd1;
  end

  always_ff @(posedge clk) if (en) begin
    if (go_mul || go_div) is_div <= go_div;
  end

  assign busy = (cnt != 6'd0);

  assign done = ce && (cnt == 6'd1);

  // Multiply: registered operands and product. expect: 33x33 signed, DSP.
  logic signed [32:0] ma, mb;
  logic signed [63:0] prod;

  always_ff @(posedge clk) if (en) begin
    if (go_mul) begin
      ma <= {sgn && a[31], a};
      mb <= {sgn && b[31], b};
    end
    prod <= 64'(ma * mb);
  end

  // Divide: quotient shifts in from the right of dq, remainder in dr.
  logic [31:0] dq, dr, dd;
  logic        neg_q, neg_r;
  logic [32:0] rem_sh;
  logic        fits, dstep;

  assign rem_sh = {dr, dq[31]};
  assign fits   = rem_sh >= {1'b0, dd};
  assign dstep  = ce && is_div && (cnt > 6'(LAT_DIV - 32));

  always_ff @(posedge clk) if (en) begin
    if (go_div) begin
      dq    <= (sgn && a[31]) ? -a : a;
      dd    <= (sgn && b[31]) ? -b : b;
      dr    <= 32'd0;
      neg_q <= sgn && (a[31] ^ b[31]);
      neg_r <= sgn && a[31];
    end else if (dstep) begin
      dq <= {dq[30:0], fits};
      dr <= fits ? 32'(rem_sh - {1'b0, dd}) : rem_sh[31:0];
    end
  end

  always_ff @(posedge clk) if (en) begin
    if (mthi)                hi <= mt_val;
    else if (done && is_div) hi <= neg_r ? -dr : dr;
    else if (done)           hi <= prod[63:32];
  end

  always_ff @(posedge clk) if (en) begin
    if (mtlo)                lo <= mt_val;
    else if (done && is_div) lo <= neg_q ? -dq : dq;
    else if (done)           lo <= prod[31:0];
  end

endmodule
