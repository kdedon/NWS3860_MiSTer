// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer 181dfb2, rtl/fpu/r3010_mul.sv.
// R3010 multiply unit: significand product and exponent for the rounder.
//
// Cycle 0 (start): four 27x27 partial products, registered in the DSP
// blocks. Single operands sit in the low 24 bits, so a single product is
// the low partial product alone. Cycle 1: single products are done; double
// ones add the middle partial products. Cycle 2: double products add up.
// req is high in the cycle after the product is ready (2 for single, 3 for
// double), with the significand in rounder form: bit 55 = 2^0, bit 0
// sticky. The rounder runs in the cycle after req.
// expect: 4 DSP blocks (27x27 mode), ~250 ALMs
`default_nettype none

module r3010_mul (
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
  input  logic [52:0]  ma,        // significand, hidden bit at 52
  input  logic [52:0]  mb,
  input  logic         zero_ab,   // an operand is zero
  input  logic         inf_ab,    // an operand is infinite

  output logic         req,
  output logic [56:0]  req_m,
  output logic [12:0]  req_e,
  output logic         req_sign,
  output logic         req_dbl,
  output logic [1:0]   req_rm,
  output logic         req_spec,
  output logic [63:0]  req_spec_val
);

  logic [52:0] x, y;
  assign x = dbl ? ma : {29'd0, ma[52:29]};
  assign y = dbl ? mb : {29'd0, mb[52:29]};

  // Justification: (reg-d) partial products, DSP output registers
  logic [53:0] ll_q;
  logic [52:0] lh_q, hl_q;
  logic [51:0] hh_q;

  always_ff @(posedge clk) if (en && ce) begin
    ll_q <= x[26:0]  * y[26:0];   // expect: 1 DSP each, 27x27
    lh_q <= x[26:0]  * y[52:27];
    hl_q <= x[52:27] * y[26:0];
    hh_q <= x[52:27] * y[52:27];
  end

  // Justification: (reg-d) pipeline valids and side information
  logic        v1_q, v2_q;
  logic        dbl1_q, sign1_q, spec1_q;
  logic [1:0]  rm1_q;
  logic [12:0] e1_q;
  logic [53:0] s1_q;
  logic [53:0] ll2_q;
  logic [51:0] hh2_q;
  logic [12:0] bias;

  assign bias = dbl ? 13'd1023 : 13'd127;

  always_ff @(posedge clk) if (en) begin
    if (!rst_n) begin
      v1_q <= 1'b0;
      v2_q <= 1'b0;
      req  <= 1'b0;
    end else if (ce) begin
      v1_q <= start;
      v2_q <= v1_q && dbl1_q;
      req  <= (v1_q && !dbl1_q) || v2_q;
    end
  end

  always_ff @(posedge clk) if (en && ce) begin
    if (start) begin
      dbl1_q  <= dbl;
      sign1_q <= sa ^ sb;
      rm1_q   <= rm;
      e1_q    <= {2'b00, ea} + {2'b00, eb} - bias;
      spec1_q <= zero_ab || inf_ab;
      // the special value: zero, or infinity (zero times infinity traps earlier)
      req_spec_val <= dbl ? {sa ^ sb, {11{inf_ab}}, 52'd0}
                          : {32'd0, sa ^ sb, {8{inf_ab}}, 23'd0};
    end
    if (v1_q) begin
      s1_q  <= {1'b0, lh_q} + {1'b0, hl_q};
      ll2_q <= ll_q;
      hh2_q <= hh_q;
    end
  end

  logic [105:0] prod;
  assign prod = {hh2_q, ll2_q} + {25'd0, s1_q, 27'd0};

  always_ff @(posedge clk) if (en && ce) begin
    if (v1_q && !dbl1_q) req_m <= {ll_q[47:0], 9'd0};
    if (v2_q)            req_m <= {prod[105:50], |prod[49:0]};
    if (v1_q) begin
      req_e    <= e1_q;
      req_sign <= sign1_q;
      req_dbl  <= dbl1_q;
      req_rm   <= rm1_q;
      req_spec <= spec1_q;
    end
  end

endmodule
