// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer 181dfb2, rtl/fpu/r3010_div.sv.
// R3010 divide unit: restoring radix-4 division, two digits (4 quotient
// bits) per cycle.
//
// Cycle 0 (start) loads the partial remainder a and the divisor multiples
// 2b, 4b, 6b. Cycles 1..7 (single) or 1..14 (double) each retire 4 quotient
// bits, most significant first, from 2^0 down. req is high in cycle 10
// (single) or 17 (double), so the rounder result lands in the last cycle of
// the R3010's 12 or 19.
//   remainder invariant: r < 2b; one digit: r <- 4r - k(2b), k = 0..3
// expect: ~600 ALMs, no DSP
`default_nettype none

module r3010_div (
  input  logic         clk,
  input  logic         en,           // clock enable for every register
  input  logic         rst_n,
  input  logic         ce,
  input  logic         start,
  input  logic         dbl,
  input  logic [1:0]   rm,
  input  logic         sa,
  input  logic         sb,
  input  logic [10:0]  ea,
  input  logic [10:0]  eb,
  input  logic [52:0]  ma,
  input  logic [52:0]  mb,
  input  logic         zero_a,
  input  logic         zero_b,
  input  logic         inf_a,
  input  logic         inf_b,

  output logic         req,
  output logic [56:0]  req_m,
  output logic [12:0]  req_e,
  output logic         req_sign,
  output logic         req_dbl,
  output logic [1:0]   req_rm,
  output logic         req_spec,
  output logic [63:0]  req_spec_val,
  output logic         req_spec_z
);

  // One radix-4 digit: {remainder, digit}.
  function automatic logic [55:0] digit(input logic [53:0] r, input logic [55:0] d1,
                                        input logic [55:0] d2, input logic [55:0] d3);
    logic [55:0] r4;
    logic [56:0] t1, t2, t3;
    r4 = {r, 2'b00};
    t1 = {1'b0, r4} - {1'b0, d1};
    t2 = {1'b0, r4} - {1'b0, d2};
    t3 = {1'b0, r4} - {1'b0, d3};
    // a non-negative difference is below 2b, so its top bits are clear
    if (t3[56:54] == 3'd0)      return {t3[53:0], 2'd3};
    else if (t2[56:54] == 3'd0) return {t2[53:0], 2'd2};
    else if (t1[56:54] == 3'd0) return {t1[53:0], 2'd1};
    else                        return {r4[53:0], 2'd0};
  endfunction

  // Justification: (reg-a) iteration state and the operation's side information
  logic        busy_q;
  logic [4:0]  cyc_q;
  logic [3:0]  it_q;
  logic [53:0] r_q;
  logic [55:0] d1_q, d2_q, d3_q, q_q;
  logic        dbl_q;

  logic [55:0] s1, s2;
  logic [12:0] bias;

  assign bias = dbl ? 13'd1023 : 13'd127;
  assign s1   = digit(r_q, d1_q, d2_q, d3_q);
  assign s2   = digit(s1[55:2], d1_q, d2_q, d3_q);
  assign req  = busy_q && cyc_q == (dbl_q ? 5'd17 : 5'd10);

  always_ff @(posedge clk) if (en) begin
    if (!rst_n) busy_q <= 1'b0;
    else if (ce) busy_q <= start || (busy_q && !req);
  end

  always_ff @(posedge clk) if (en && ce) begin
    cyc_q <= cyc_q + 5'd1;
    if (it_q != 4'd0) begin
      r_q  <= s2[55:2];
      q_q  <= {q_q[51:0], s1[1:0], s2[1:0]};
      it_q <= it_q - 4'd1;
    end
    if (start) begin
      cyc_q    <= 5'd1;
      it_q     <= dbl ? 4'd14 : 4'd7;
      r_q      <= {1'b0, ma};
      q_q      <= 56'd0;
      d1_q     <= {2'd0, mb, 1'b0};
      d2_q     <= {1'd0, mb, 2'b0};
      d3_q     <= {2'd0, mb, 1'b0} + {1'd0, mb, 2'b0};
      dbl_q    <= dbl;
      req_dbl  <= dbl;
      req_rm   <= rm;
      req_sign <= sa ^ sb;
      req_e    <= {2'b00, ea} - {2'b00, eb} + bias;
      // 0/x and x/inf give zero, inf/x infinity, finite/0 infinity and Z
      req_spec   <= zero_a || zero_b || inf_a || inf_b;
      req_spec_z <= zero_b && !inf_a;
      req_spec_val <= dbl ? {sa ^ sb, {11{inf_a || zero_b}}, 52'd0}
                          : {32'd0, sa ^ sb, {8{inf_a || zero_b}}, 23'd0};
    end
  end

  assign req_m = dbl_q ? {1'b0, q_q[55:1], q_q[0] || r_q != 54'd0}
                       : {1'b0, q_q[27:0], 27'd0, r_q != 54'd0};

endmodule
