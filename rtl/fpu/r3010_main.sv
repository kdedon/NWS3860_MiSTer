// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer 181dfb2, rtl/fpu/r3010_main.sv.
// R3010 main datapath: add/subtract, conversions and the shared rounder
// that also finishes multiplies and divides.
//
// Every result leaves through the rounder stage, which belongs to one
// operation per cycle (the R3010's exclusive cycles; the issue logic
// guarantees it). Cycle numbers count from the operation's first E cycle:
//   ADD/SUB   0: align, add; close path: count leading zeros
//             1: round (far) or normalise (close, exact)
//   CVT.S.D   0: re-bias            1: round
//   CVT.W     0: shift to integer   1: round, range check
//   CVT.x.W   0: magnitude, leading zeros   1: normalise   2: round
//   MUL, DIV  the unit's request cycle loads the rounder, which runs next
// Significands enter the rounder as m[56:0]: bit 55 = 2^0, a value in
// [0.5, 4); single results use the top 24 significant bits. Exponents are
// biased for the result format, for bit 55.
`default_nettype none

module r3010_main (
  input  logic         clk,
  input  logic         en,           // clock enable for every register
  input  logic         rst_n,
  input  logic         ce,

  input  logic         st_add,    // ADD or SUB in cycle 0
  input  logic         st_sub,
  input  logic         st_cds,    // CVT.S.D
  input  logic         st_cw,     // CVT.W.fmt
  input  logic         st_cxw,    // CVT.S.W or CVT.D.W
  input  logic         op_cw,     // the E instruction is CVT.W (datapath select)
  input  logic         op_cxw,    // the E instruction is CVT.x.W (datapath select)
  input  logic         dbl,       // source format D (CVT.x.W: result format D)
  input  logic         src_dbl,   // source format D, not for CVT.x.W
  input  logic [1:0]   rm,
  input  logic         ev,        // V trap enabled
  input  logic         sa,
  input  logic [10:0]  ea,
  input  logic [52:0]  ma,
  input  logic         sb,
  input  logic [10:0]  eb,
  input  logic [52:0]  mb,
  input  logic [31:0]  aw,        // word operand
  input  logic         zero_a,
  input  logic         zero_b,
  input  logic         inf_a,
  input  logic         inf_b,
  input  logic         a_lt,      // |a| < |b|

  input  logic         mul_req,
  input  logic [56:0]  mul_m,
  input  logic [12:0]  mul_e,
  input  logic         mul_sign,
  input  logic         mul_dbl,
  input  logic [1:0]   mul_rm,
  input  logic         mul_spec,
  input  logic [63:0]  mul_spec_val,

  input  logic         div_req,
  input  logic [56:0]  div_m,
  input  logic [12:0]  div_e,
  input  logic         div_sign,
  input  logic         div_dbl,
  input  logic [1:0]   div_rm,
  input  logic         div_spec,
  input  logic [63:0]  div_spec_val,
  input  logic         div_spec_z,

  output logic         rb_v,
  output logic [1:0]   rb_unit,   // 1 main, 2 multiply, 3 divide
  output logic         rb_we,
  output logic [63:0]  rb_data,
  output logic [5:0]   rb_cause   // E V Z O U I
);

  localparam logic [1:0] U_A = 2'd1, U_M = 2'd2, U_D = 2'd3;

  // Leading zeros of a 64-bit value, 64 for zero: 8-bit groups, then the
  // first non-empty group.
  function automatic logic [6:0] lzc64(input logic [63:0] x);
    logic [7:0]      any;
    logic [7:0][2:0] loc;
    logic [6:0]      n;
    for (int g = 0; g < 8; g++) begin
      any[g] = |x[g*8 +: 8];
      loc[g] = 3'd7;
      for (int i = 0; i < 8; i++) if (x[g*8 + i]) loc[g] = 3'(7 - i);
    end
    n = 7'd64;
    for (int g = 0; g < 8; g++) if (any[g]) n = {1'b0, 3'(7 - g), loc[g]};
    return n;
  endfunction

  function automatic logic [63:0] rev64(input logic [63:0] x);
    logic [63:0] r;
    for (int i = 0; i < 64; i++) r[i] = x[63 - i];
    return r;
  endfunction

  // {m >> d with the lost bits ORed into bit 0}; tz = trailing zeros of m
  function automatic logic [55:0] align(input logic [55:0] m, input logic [11:0] d,
                                        input logic [6:0] tz);
    logic [55:0] s;
    logic        lost;
    if (d[11:6] != 6'd0) begin
      s    = 56'd0;
      lost = m != 56'd0;
    end else begin
      s    = m >> d[5:0];
      lost = {1'b0, d[5:0]} > tz;
    end
    return {s[55:1], s[0] | lost};
  endfunction

  // ================================================================ cycle 0
  logic [12:0] bias;
  assign bias = src_dbl ? 13'd1023 : 13'd127;

  // ---------------------------------------------------------------- CVT.W
  logic [12:0] cw_x, cw_d;
  logic [11:0] cw_sh;
  logic        cw_hi;

  always_comb begin
    cw_x  = {2'b00, ea} - bias;                 // unbiased exponent
    // right shift of {ma, 3'b000} to the integer point plus two guard
    // bits; an amount of zero or less (x > 52, so cw_hi) shifts all out
    cw_d  = (src_dbl ? 13'd1076 : 13'd180) - {2'b00, ea};
    cw_sh = (cw_d[12] || cw_d == 13'd0) ? 12'hfff : cw_d[11:0];
    // |x| >= 2^32, or x >= 2^31: out of range whatever the rounding
    cw_hi = !cw_x[12] && (cw_x > 13'd31 || (cw_x == 13'd31 && !sa));
  end

  // ---------------------------------------------------------------- CVT.x.W
  logic        cx_neg;
  logic [31:0] cx_mag;
  assign cx_neg = aw[31];
  assign cx_mag = cx_neg ? 32'd0 - aw : aw;

  // ---------------------------------------------------------------- add
  logic        sb2, effsub, a_big, rev;
  logic [11:0] dab, dba;
  logic [6:0]  tz;
  logic [55:0] xa, xb, big, sml_in, sml;
  logic [56:0] far;
  logic [10:0] e_big;
  logic        far_sign;
  logic        cl_d0_c, cl_ok_c, cl_sign_c, cl_use_c, cl_tiny_c;
  logic [53:0] cl_val_c;
  logic [6:0]  cl_lz_c;
  logic [10:0] cl_e_c;

  always_comb begin
    sb2    = sb ^ st_sub;
    effsub = sa ^ sb2;
    dab    = {1'b0, ea} - {1'b0, eb};
    dba    = {1'b0, eb} - {1'b0, ea};
    // larger exponent first, then one aligner for the smaller (CVT.W: for
    // its source). With equal exponents a smaller a subtracts reversed, so
    // the difference is never negative; the magnitude compare reaches only
    // the adder. CVT.x.W passes its magnitude to the close path's
    // leading-zero count and normaliser.
    a_big  = !dab[11];
    rev    = effsub && dab == 12'd0 && a_lt && !op_cxw;
    xa     = {ma, 3'b000};
    xb     = {mb, 3'b000};
    big    = op_cxw ? {cx_mag, 24'd0} : a_big ? xa : xb;
    sml_in = op_cxw ? 56'd0 : a_big && !op_cw ? xb : xa;
    tz     = lzc64(rev64({8'd0, sml_in}));
    sml    = align(sml_in, op_cw ? cw_sh : a_big ? dab : dba, tz);
    far    = !effsub ? {1'b0, big} + {1'b0, sml}
           : rev     ? {1'b0, sml} - {1'b0, big} : {1'b0, big} - {1'b0, sml};
    e_big  = a_big ? ea : eb;
    far_sign = effsub && (!a_big || rev) ? sb2 : sa;

    // close path: effective subtraction, exponents at most one apart. The
    // far difference is exact here (three guard bits, and never negative)
    cl_d0_c   = dab == 12'd0;
    cl_ok_c   = effsub && (cl_d0_c || dab == 12'd1 || dab == 12'hfff);
    cl_val_c  = far[55:2];
    cl_sign_c = far_sign;
    // exact unless one place apart with no cancellation (then the far path)
    cl_use_c  = cl_ok_c && (cl_d0_c || !cl_val_c[53]);
    cl_lz_c   = lzc64({cl_val_c, 10'd0});
    cl_e_c    = e_big - {4'd0, cl_lz_c};
    // the exponent less the count is zero or below
    cl_tiny_c = !cl_lz_c[6] && e_big[10:6] == 5'd0 && e_big[5:0] <= cl_lz_c[5:0];
  end

  // ================================================================ registers
  // Justification: (reg-d) close path of ADD/SUB, cycle 0 to 1; value,
  // count and zero also CVT.x.W's
  logic        cl_use_q, cl_zero_q, cl_tiny_q, cl_sign_q;
  logic [53:0] cl_val_q;
  logic [5:0]  cl_lz_q;
  logic [10:0] cl_e_q;
  // Justification: (reg-d) CVT.W, cycle 0 to 1
  logic        cw_v_q, cw_sign_q, cw_g_q, cw_st_q, cw_hi_q, cw_ev_q;
  logic [1:0]  cw_rm_q;
  logic [32:0] cw_mag_q;
  // Justification: (reg-d) CVT.x.W, cycle 0 to 1
  logic        cx_v_q, cx_neg_q, cx_dbl_q;
  logic [1:0]  cx_rm_q;

  always_ff @(posedge clk) if (en) begin
    if (!rst_n) begin
      cw_v_q <= 1'b0;
      cx_v_q <= 1'b0;
    end else if (ce) begin
      cw_v_q <= st_cw;
      cx_v_q <= st_cxw;
    end
  end

  always_ff @(posedge clk) if (en && ce) begin
    if (st_add || st_cxw) begin
      cl_zero_q <= cl_lz_c[6];
      cl_val_q  <= cl_val_c;
      cl_lz_q   <= cl_lz_c[5:0];
    end
    if (st_add) begin
      cl_use_q  <= cl_use_c;
      cl_tiny_q <= cl_tiny_c;
      cl_sign_q <= cl_sign_c;
      cl_e_q    <= cl_e_c;
    end
    if (st_cw) begin
      cw_sign_q <= sa;
      cw_rm_q   <= rm;
      cw_ev_q   <= ev;
      cw_mag_q  <= sml[34:2];               // larger magnitudes set cw_hi
      cw_g_q    <= sml[1];
      cw_st_q   <= sml[0];
      cw_hi_q   <= cw_hi;
    end
    if (st_cxw) begin
      cx_neg_q <= cx_neg;
      cx_dbl_q <= dbl;
      cx_rm_q  <= rm;
    end
  end

  // close path and CVT.x.W cycle 1: normalise
  logic [53:0] cl_norm;
  logic [12:0] cx_e;
  assign cl_norm = cl_val_q << cl_lz_q;
  assign cx_e    = (cx_dbl_q ? 13'd1054 : 13'd158) - {6'd0, cl_zero_q, cl_lz_q};   // bias + 31 - lz

  // ================================================================ rounder input
  logic        ld, ld_add;
  logic [1:0]  ld_unit;
  logic [56:0] ld_m;
  logic [12:0] ld_e;
  logic        ld_sign, ld_dbl, ld_spec, ld_z;
  logic [1:0]  ld_rm;
  logic [63:0] ld_spec_val;

  always_comb begin
    ld          = st_add || st_cds || cx_v_q || mul_req || div_req;
    ld_add      = st_add;
    ld_unit     = mul_req ? U_M : div_req ? U_D : U_A;
    ld_m        = far;
    ld_e        = {2'b00, e_big};
    ld_sign     = far_sign;
    ld_dbl      = dbl;
    ld_rm       = rm;
    ld_spec     = 1'b0;
    ld_z        = 1'b0;
    ld_spec_val = dbl ? {sa, {11{inf_a}}, 52'd0} : {32'd0, sa, {8{inf_a}}, 23'd0};
    if (st_add) begin
      // infinity (the other operand finite, or the same infinity), or a
      // zero sum of zeros of one sign
      if (inf_a || inf_b) begin
        ld_spec     = 1'b1;
        ld_spec_val = dbl ? {inf_a ? sa : sb2, 11'h7ff, 52'd0}
                          : {32'd0, inf_a ? sa : sb2, 8'hff, 23'd0};
      end else if (zero_a && zero_b && !effsub) begin
        ld_spec     = 1'b1;
        ld_spec_val = dbl ? {sa, 63'd0} : {32'd0, sa, 31'd0};
      end
    end
    if (st_cds) begin
      ld_m        = {2'b01, ma[51:0], 3'b000};
      ld_e        = {2'b00, ea} - 13'd896;
      ld_sign     = sa;
      ld_dbl      = 1'b0;
      ld_spec     = zero_a || inf_a;
      ld_spec_val = {32'd0, sa, {8{inf_a}}, 23'd0};
    end
    if (cx_v_q) begin
      ld_m        = {1'b0, cl_norm[53:22], 24'd0};
      ld_e        = cx_e;
      ld_sign     = cx_neg_q;
      ld_dbl      = cx_dbl_q;
      ld_rm       = cx_rm_q;
      ld_spec     = cl_zero_q;
      ld_spec_val = 64'd0;
    end
    if (mul_req) begin
      ld_m        = mul_m;
      ld_e        = mul_e;
      ld_sign     = mul_sign;
      ld_dbl      = mul_dbl;
      ld_rm       = mul_rm;
      ld_spec     = mul_spec;
      ld_spec_val = mul_spec_val;
    end
    if (div_req) begin
      ld_m        = div_m;
      ld_e        = div_e;
      ld_sign     = div_sign;
      ld_dbl      = div_dbl;
      ld_rm       = div_rm;
      ld_spec     = div_spec;
      ld_z        = div_spec_z;
      ld_spec_val = div_spec_val;
    end
  end

  // exponent for each normalisation shift (right, none, left) and plus one
  logic [10:0] ld_ep2;
  logic [12:0] ld_ep1, ld_em1, ld_max;
  logic [2:0]  ld_tiny, ld_ovf, ld_ovfc;

  always_comb begin
    ld_ep2  = ld_e[10:0] + 11'd2;
    ld_ep1  = ld_e + 13'd1;
    ld_em1  = ld_e - 13'd1;
    ld_max  = ld_dbl ? 13'd2047 : 13'd255;
    ld_tiny = {$signed(ld_em1) <= 0, $signed(ld_e) <= 0, $signed(ld_ep1) <= 0};
    ld_ovf  = {$signed(ld_em1) >= $signed(ld_max), $signed(ld_e) >= $signed(ld_max),
               $signed(ld_ep1) >= $signed(ld_max)};
    ld_ovfc = {$signed(ld_em1) >= $signed(ld_max - 13'd1), $signed(ld_e) >= $signed(ld_max - 13'd1),
               $signed(ld_ep1) >= $signed(ld_max - 13'd1)};
  end

  // Justification: (reg-d) rounder input, one operation per cycle
  logic        r_v_q, r_add_q, r_sign_q, r_dbl_q, r_spec_q, r_z_q;
  logic [1:0]  r_unit_q, r_rm_q;
  logic [56:0] r_m_q;
  logic [10:0] r_ep2_q, r_ep1_q, r_e0_q, r_em1_q;
  logic [2:0]  r_tiny_q, r_ovf_q, r_ovfc_q;
  logic [63:0] r_spec_val_q;

  always_ff @(posedge clk) if (en) begin
    if (!rst_n) r_v_q <= 1'b0;
    else if (ce) r_v_q <= ld;
  end

  always_ff @(posedge clk) if (en && ce && ld) begin
    r_add_q      <= ld_add;
    r_unit_q     <= ld_unit;
    r_m_q        <= ld_m;
    r_sign_q     <= ld_sign;
    r_dbl_q      <= ld_dbl;
    r_rm_q       <= ld_rm;
    r_spec_q     <= ld_spec;
    r_z_q        <= ld_z;
    r_spec_val_q <= ld_spec_val;
    r_ep2_q      <= ld_ep2;
    r_ep1_q      <= ld_ep1[10:0];
    r_e0_q       <= ld_e[10:0];
    r_em1_q      <= ld_em1[10:0];
    r_tiny_q     <= ld_tiny;
    r_ovf_q      <= ld_ovf;
    r_ovfc_q     <= ld_ovfc;
  end

  // ================================================================ rounder
  logic [1:0]  sel;
  logic [52:0] sig;
  logic        g, st, lsb, rg, rs, inc, carry, ovf, tiny, inexact, maxfin;
  logic [53:0] sum;
  logic [10:0] e_sel, e_selp1, e_out;
  logic [63:0] r_data;
  logic [5:0]  r_cause;

  always_comb begin
    if (r_m_q[56])      sel = 2'd0;
    else if (r_m_q[55]) sel = 2'd1;
    else                sel = 2'd2;
    unique case (sel)
      2'd0:    begin sig = r_m_q[56:4]; g = r_m_q[3]; st = |r_m_q[2:0]; e_sel = r_ep1_q; e_selp1 = r_ep2_q; end
      2'd1:    begin sig = r_m_q[55:3]; g = r_m_q[2]; st = |r_m_q[1:0]; e_sel = r_e0_q;  e_selp1 = r_ep1_q; end
      default: begin sig = r_m_q[54:2]; g = r_m_q[1]; st = r_m_q[0];    e_sel = r_em1_q; e_selp1 = r_e0_q;  end
    endcase
    lsb = r_dbl_q ? sig[0] : sig[29];
    rg  = r_dbl_q ? g      : sig[28];
    rs  = r_dbl_q ? st     : (|sig[27:0] || g || st);
    unique case (r_rm_q)
      2'd0:    inc = rg && (rs || lsb);
      2'd2:    inc = !r_sign_q && (rg || rs);
      2'd3:    inc =  r_sign_q && (rg || rs);
      default: inc = 1'b0;
    endcase
    sum     = {1'b0, sig} + (inc ? (r_dbl_q ? 54'd1 : 54'd1 << 29) : 54'd0);
    carry   = sum[53];
    e_out   = carry ? e_selp1 : e_sel;
    ovf     = r_ovf_q[sel] || (carry && r_ovfc_q[sel]);
    tiny    = r_tiny_q[sel];
    inexact = rg || rs;
    // overflow gives the largest finite number when rounding toward zero
    // or away from the result's infinity
    maxfin  = r_rm_q == 2'd1 || (r_rm_q == 2'd2 && r_sign_q) || (r_rm_q == 2'd3 && !r_sign_q);

    r_data  = r_dbl_q ? {r_sign_q, e_out, sum[51:0]} : {32'd0, r_sign_q, e_out[7:0], sum[51:29]};
    if (ovf) begin
      if (r_dbl_q) r_data = maxfin ? {r_sign_q, 11'h7fe, {52{1'b1}}} : {r_sign_q, 11'h7ff, 52'd0};
      else         r_data = maxfin ? {32'd0, r_sign_q, 8'hfe, {23{1'b1}}} : {32'd0, r_sign_q, 8'hff, 23'd0};
    end
    // a tiny result traps Unimplemented: the R3010 never delivers one
    r_cause = tiny ? 6'b100000 : {3'b000, ovf, 1'b0, inexact || ovf};
    if (r_spec_q) begin
      r_data  = r_spec_val_q;
      r_cause = {2'b00, r_z_q, 3'b000};
    end
  end

  // ---------------------------------------------------------------- close path, cycle 1
  logic [63:0] cl_data;

  always_comb begin
    // an exact zero difference is +0, -0 when rounding toward -infinity
    if (cl_zero_q)    cl_data = r_dbl_q ? {r_rm_q == 2'd3, 63'd0} : {32'd0, r_rm_q == 2'd3, 31'd0};
    else if (r_dbl_q) cl_data = {cl_sign_q, cl_e_q, cl_norm[52:1]};
    else              cl_data = {32'd0, cl_sign_q, cl_e_q[7:0], cl_norm[52:30]};
  end

  // ---------------------------------------------------------------- CVT.W, cycle 1
  logic        cw_inc, cw_inv;
  logic [32:0] cw_magp1, cw_r;
  logic [31:0] cw_res;

  always_comb begin
    unique case (cw_rm_q)
      2'd0:    cw_inc = cw_g_q && (cw_st_q || cw_mag_q[0]);
      2'd2:    cw_inc = !cw_sign_q && (cw_g_q || cw_st_q);
      2'd3:    cw_inc =  cw_sign_q && (cw_g_q || cw_st_q);
      default: cw_inc = 1'b0;
    endcase
    cw_magp1 = cw_mag_q + 33'd1;
    cw_r     = cw_inc ? cw_magp1 : cw_mag_q;
    cw_inv   = cw_hi_q || (cw_sign_q ? cw_r > 33'h0_8000_0000 : cw_r >= 33'h0_8000_0000);
    if (cw_sign_q) cw_res = cw_inc ? ~cw_mag_q[31:0] : 32'd0 - cw_mag_q[31:0];
    else           cw_res = cw_r[31:0];
  end

  // ================================================================ result bus
  always_comb begin
    rb_v     = r_v_q || cw_v_q;
    rb_unit  = r_v_q ? r_unit_q : U_A;
    rb_data  = r_data;
    rb_cause = r_cause;
    if (r_v_q && r_add_q && cl_use_q && !r_spec_q) begin
      rb_data  = cl_data;
      rb_cause = cl_tiny_q ? 6'b100000 : 6'b000000;
    end
    if (cw_v_q) begin
      rb_data  = {32'd0, cw_res};
      rb_cause = cw_inv ? (cw_ev_q ? 6'b010000 : 6'b100000) : {5'b00000, cw_g_q || cw_st_q};
    end
    rb_we = !rb_cause[5] && !(cw_v_q && cw_inv);
  end

  // synthesis translate_off
  always_ff @(posedge clk) if (en) begin
    if (rst_n && ce) begin
      if (r_v_q && cw_v_q)
        $error("r3010_main: two results in one cycle");
      if (ld && ($countones({st_add, st_cds, cx_v_q, mul_req, div_req}) != 1))
        $error("r3010_main: two rounder loads in one cycle");
      if (r_v_q && !r_spec_q && !(r_add_q && cl_use_q) && (r_m_q[56:54] == 3'd0 || !(sum[52] || carry)))
        $error("r3010_main: unnormalised rounder input");
      if (r_v_q && r_add_q && cl_use_q && !cl_zero_q && !(cl_norm[53] && !cl_norm[0]))
        $error("r3010_main: close path not normalised");
    end
  end
  // synthesis translate_on

endmodule
