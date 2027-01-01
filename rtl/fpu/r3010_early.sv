// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer 181dfb2, rtl/fpu/r3010_early.sv.
// R3010 cycle-0 decisions for an arithmetic, convert or compare
// instruction: operand classes, the trap table cases known from the
// operands alone, the one-cycle operations (MOV, ABS, NEG, CVT.D.S,
// C.cond), and whether a multi-cycle operation might trap.
//
// Operands arrive unpacked: exponent in the source format's width (single
// in bits 7:0), fraction (single fractions in bits 51:29). Purely
// combinational.
`default_nettype none

module r3010_early #(
  parameter bit CMP_NAN_TRAPS = 1'b1
) (
  input  logic [4:0]   rs,
  input  logic [5:0]   fn,
  input  logic [4:0]   en,        // FCR31 enables V Z O U I
  input  logic         sa,
  input  logic [10:0]  ea,
  input  logic [51:0]  ma,        // fraction
  input  logic         sb,
  input  logic [10:0]  eb,
  input  logic [51:0]  mb,

  output logic         zero_a,
  output logic         zero_b,
  output logic         inf_a,     // exponent all ones (NaNs trap before use)
  output logic         inf_b,
  output logic         mag_lt,    // |a| < |b|

  output logic         done,      // decided now: one-cycle op, or a trap
  output logic         we,
  output logic         dbl,
  output logic [63:0]  data,
  output logic [5:0]   cause,     // E V Z O U I
  output logic         keep,      // MOV: Cause unchanged
  output logic         c_we,
  output logic         c,
  output logic         may_trap   // done: it traps; else: it might
);

  localparam logic [5:0] OP_ADD = 6'h00, OP_SUB = 6'h01, OP_MUL = 6'h02, OP_DIV = 6'h03,
                         OP_ABS = 6'h05, OP_MOV = 6'h06, OP_NEG = 6'h07,
                         OP_CVT_S = 6'h20, OP_CVT_D = 6'h21, OP_CVT_W = 6'h24;
  localparam logic [5:0] C_E = 6'b100000, C_V = 6'b010000;

  logic        sd, fd, fw;
  logic        nan_a, nan_b, snan_a, snan_b, dn_a, dn_b;
  logic        reserved, two, arith, cmp, toint, quick;
  logic        dn_any, nan_any, snan_any, invalid;
  logic [5:0]  inval;
  logic [10:0] emax;
  logic        eq, lt, mag_eq;
  logic        trap;

  assign sd = rs == 5'd16 || rs == 5'd17;
  assign fd = rs == 5'd17;
  assign fw = rs == 5'd20;
  assign emax = fd ? 11'h7ff : 11'h0ff;

  always_comb begin
    zero_a = ea == 11'd0 && ma == 52'd0;
    zero_b = eb == 11'd0 && mb == 52'd0;
    dn_a   = ea == 11'd0 && ma != 52'd0;
    dn_b   = eb == 11'd0 && mb != 52'd0;
    inf_a  = ea == emax;
    inf_b  = eb == emax;
    nan_a  = inf_a && ma != 52'd0;
    nan_b  = inf_b && mb != 52'd0;
    // legacy MIPS encoding: fraction MSB set marks a signalling NaN
    snan_a = nan_a && ma[51];
    snan_b = nan_b && mb[51];
  end

  // decode; reserved encodings trap E
  always_comb begin
    reserved = 1'b0;
    two      = 1'b0;
    arith    = 1'b0;
    cmp      = 1'b0;
    toint    = 1'b0;
    quick    = 1'b0;
    if (sd) begin
      if (fn <= OP_DIV) begin
        two = 1'b1; arith = 1'b1;
      end else if (fn == OP_ABS || fn == OP_NEG) begin
        arith = 1'b1; quick = 1'b1;
      end else if (fn == OP_MOV) begin
        quick = 1'b1;
      end else if (fn == OP_CVT_S) begin
        if (fd) arith = 1'b1; else reserved = 1'b1;
      end else if (fn == OP_CVT_D) begin
        if (!fd) begin arith = 1'b1; quick = 1'b1; end else reserved = 1'b1;
      end else if (fn == OP_CVT_W) begin
        toint = 1'b1;
      end else if (fn[5:4] == 2'b11) begin
        two = 1'b1; cmp = 1'b1;
      end else begin
        reserved = 1'b1;
      end
    end else if (fw) begin
      if (fn != OP_CVT_S && fn != OP_CVT_D) reserved = 1'b1;
    end else begin
      reserved = 1'b1;
    end
  end

  always_comb begin
    dn_any   = (dn_a && fn != OP_MOV) || (two && dn_b);
    nan_any  = nan_a || (two && nan_b);
    snan_any = snan_a || (two && snan_b);
    inval    = en[4] ? C_V : C_E;
    invalid  = (fn == OP_ADD && inf_a && inf_b && sa != sb) ||
               (fn == OP_SUB && inf_a && inf_b && sa == sb) ||
               (fn == OP_MUL && ((inf_a && zero_b) || (inf_b && zero_a))) ||
               (fn == OP_DIV && ((inf_a && inf_b) || (zero_a && zero_b)));
    mag_lt = {ea, ma} < {eb, mb};
    mag_eq = ea == eb && ma == mb;
    eq = (zero_a && zero_b) || (sa == sb && mag_eq);
    if (zero_a && zero_b)      lt = 1'b0;
    else if (sa != sb)         lt = sa;
    else if (sa)               lt = !mag_lt && !mag_eq;
    else                       lt = mag_lt;
  end

  // Priority: reserved, MOV, denormal, compare, CVT.W of inf/NaN, NaN,
  // invalid operation, one-cycle results.
  always_comb begin
    done  = 1'b0;
    we    = 1'b0;
    dbl   = fd;
    data  = fd ? {sa, ea, ma} : {32'd0, sa, ea[7:0], ma[51:29]};
    cause = 6'd0;
    keep  = 1'b0;
    c_we  = 1'b0;
    c     = 1'b0;
    if (reserved) begin
      done  = 1'b1;
      cause = C_E;
    end else if (fw) begin
      done  = 1'b0;
    end else if (fn == OP_MOV) begin
      done = 1'b1;
      we   = 1'b1;
      keep = 1'b1;
    end else if (dn_any) begin
      done  = 1'b1;
      cause = C_E;
    end else if (cmp) begin
      done = 1'b1;
      if (nan_any) begin
        if (CMP_NAN_TRAPS)            cause = C_E;
        else if (fn[3] || snan_any)   cause = inval;
        else begin
          c_we = 1'b1;
          c    = fn[0];
        end
      end else begin
        c_we = 1'b1;
        c    = (fn[1] && eq) || (fn[2] && lt);
      end
    end else if (toint && inf_a) begin
      done  = 1'b1;
      cause = inval;
    end else if (arith && nan_any) begin
      done  = 1'b1;
      cause = snan_any ? inval : C_E;
    end else if (invalid) begin
      done  = 1'b1;
      cause = inval;
    end else if (quick) begin
      done = 1'b1;
      we   = 1'b1;
      unique case (fn)
        OP_ABS:  data = fd ? {1'b0, ea, ma} : {32'd0, 1'b0, ea[7:0], ma[51:29]};
        OP_NEG:  data = fd ? {!sa, ea, ma} : {32'd0, !sa, ea[7:0], ma[51:29]};
        default: begin                                  // CVT.D.S
          dbl  = 1'b1;
          data = {sa, inf_a ? 11'h7ff : zero_a ? 11'd0 : ea + 11'd896, ma};
        end
      endcase
    end
  end

  // A multi-cycle operation that might trap holds the pipeline until it
  // knows (the R3010's stall mode). The windows are conservative: an
  // operation outside them cannot trap. Inexact enabled: every one holds.
  logic [12:0] bias, sum_ab, dif_ab;
  logic        fin_ab, uf, ov;

  always_comb begin
    bias   = fd ? 13'd1023 : 13'd127;
    sum_ab = {2'b00, ea} + {2'b00, eb};
    dif_ab = {2'b00, ea} - {2'b00, eb} + bias;
    fin_ab = !zero_a && !zero_b && !inf_a && !inf_b;
    uf     = 1'b0;
    ov     = 1'b0;
    if (fw) begin
      uf = 1'b0;                                       // exact, or Inexact only
    end else if (fn == OP_ADD || fn == OP_SUB) begin
      // cancellation to a tiny result needs close, small exponents
      uf = (sa ^ sb ^ fn[0]) && !zero_a && !zero_b && ea < 11'd64 && eb < 11'd64;
      ov = !inf_a && !inf_b && (ea >= emax - 11'd2 || eb >= emax - 11'd2);
    end else if (fn == OP_MUL) begin
      uf = fin_ab && $signed(sum_ab - bias) <= 13'sd1;
      ov = fin_ab && $signed(sum_ab - bias) >= $signed({2'b00, emax} - 13'd3);
    end else if (fn == OP_DIV) begin
      uf = fin_ab && $signed(dif_ab) <= 13'sd1;
      ov = fin_ab && $signed(dif_ab) >= $signed({2'b00, emax} - 13'd3);
    end else if (fn == OP_CVT_S) begin                 // from double
      uf = !zero_a && !inf_a && ea <= 11'd897;
      ov = !zero_a && !inf_a && ea >= 11'd1149;
    end else if (fn == OP_CVT_W) begin
      uf = !zero_a && {2'b00, ea} >= bias + 13'd30;    // might be out of range
    end
    trap     = cause[5] || (cause[4:0] & en) != 5'd0;
    may_trap = done ? trap
                    : (en[0] || uf || (en[2] && ov) ||
                       (fn == OP_DIV && !fw && en[3] && zero_b && !zero_a && !inf_a));
  end

endmodule
