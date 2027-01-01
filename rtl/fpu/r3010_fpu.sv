// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer, rtl/fpu/r3010_fpu.sv, differs from 181dfb2 (MANIFEST).
// R3010 floating-point coprocessor (COP1, MIPS I) on the integer pipeline.
//
// Integer stages D, E, M, W with one global advance. All inputs are sampled
// on the rising edge; outputs other than cp1_d_stall are registers or
// decode registered state. Every register steps only with en, the
// machine's clock enable, and state other than reset only with ce, the
// CPU's pipeline enable (read only with en).
//
//   cp1_adv       the pipeline moves on this edge (E->M, M->W)
//   cp1_d_valid   cp1_d_instr is a COP1, LWC1, SWC1 or BC1x instruction in D
//                 (SR.CU1 already checked)
//   cp1_d_stall   comb: the D instruction must not enter E on this edge
//   cp1_d_busy    comb: cp1_d_stall without cp1_d_valid, for an instruction
//                 that is a COP1, LWC1, SWC1 or BC1x (the CPU's D hold)
//   cp1_e_start   the D instruction enters E on this edge (with cp1_adv);
//                 cp1_e_instr is that instruction
//   cp1_e_rt      GPR rt of the instruction in E, sampled as it leaves E
//   cp1_e_rdata   MFC1/CFC1/SWC1 data of the instruction in E
//   cp1_m_commit  the instruction in M retires on this edge
//   cp1_kill      the instructions in E and M are discarded on this edge
//   cp1_m_hold    the instruction in M must not advance
//   cp1_w_load    LWC1 data for FGR cp1_w_ft, after that LWC1 retired
//   cp1_cond      FCR31.C for a BC1T/BC1F in E, a compare in M included
//   fpu_int       Cause.E | (Cause & Enables), for Int5 (Cause.IP7)
//
// Timing follows the R3010 (IDT 79R3081 manual fig. 3.11). Operands are
// read as an instruction enters E (its RD stage); its first E cycle is
// cycle 0. Results are forwarded the cycle they appear, so a dependent
// instruction enters E `latency` cycles after its producer:
//   MOV ABS NEG CVT.D.S C.cond 1, ADD SUB CVT.S.D CVT.W 2, CVT.x.W 3,
//   MUL.S 4, MUL.D 5, DIV.S 12, DIV.D 19.
// Cycle 0 and the last cycles (all of ADD-class ops; the last 1 of a
// multiply, 3 of a divide) use the shared datapath exclusively; a
// reservation table delays an instruction whose cycles would collide. The
// multiply and divide units run in between, alongside other operations;
// a second multiply or divide waits for its unit.
//
// Precise traps: an operation that might trap (operand classes known in
// cycle 0, exponent windows, any multi-cycle operation with Inexact
// enabled) holds M until it knows; a trapping one sets Cause there, drops
// cp1_m_hold with fpu_int already high, and never writes. Any other
// operation commits at once and finishes in the background; Cause ends up
// as the youngest committed operation's, Flags collect all of them. CFC1
// and CTC1 wait until nothing is in flight.
`default_nettype none

module r3010_fpu #(
  parameter bit          CMP_NAN_TRAPS = 1'b1,
  parameter bit          LUTRAM_FWD    = 1'b1     // see ce_lutram
) (
  input  logic        clk,
  input  logic        en,           // clock enable for every register
  input  logic        rst_n,
  input  logic        ce,
  input  logic [15:0] cfg_fcr0,     // FCR0 as CFC1 reads it; static

  input  logic        cp1_adv,
  input  logic        cp1_d_valid,
  input  logic [31:0] cp1_d_instr,
  output logic        cp1_d_stall,
  output logic        cp1_d_busy,
  output logic        cp1_cond,

  input  logic        cp1_e_start,
  input  logic [31:0] cp1_e_instr,
  input  logic [31:0] cp1_e_rt,
  output logic [31:0] cp1_e_rdata,

  input  logic        cp1_m_commit,
  input  logic        cp1_kill,
  output logic        cp1_m_hold,

  input  logic        cp1_w_load,
  input  logic [4:0]  cp1_w_ft,
  input  logic [31:0] cp1_w_data,

  output logic        fpu_int
);

  typedef enum logic [3:0] {
    K_NONE, K_X, K_MFC1, K_CFC1, K_MTC1, K_CTC1, K_BC1, K_LWC1, K_SWC1
  } kind_e;

  // issue classes: one-cycle, ADD-like (2), CVT.x.W (3), MUL.S, MUL.D, DIV.S, DIV.D
  typedef enum logic [2:0] {
    C_Q, C_2, C_3, C_MS, C_MD, C_DS, C_DD
  } cls_e;

  // units with an operation in flight: main, multiply, divide (Q: none)
  localparam logic [1:0] U_Q = 2'd0, U_A = 2'd1, U_M = 2'd2, U_D = 2'd3;
  localparam logic [1:0] P_E = 2'd0, P_M = 2'd1, P_C = 2'd2;   // where it is
  localparam int         RW = 19;                              // reservation window

  localparam logic [31:0] FCR31_MASK = 32'h0083_FFFF;

  typedef struct packed {
    logic        done;
    logic        trap;
    logic        we;        // writes fd (never when trapping)
    logic        dbl;
    logic [63:0] data;
    logic [5:0]  cause;
    logic        keep;
    logic        c_we;
    logic        c;
  } rec_t;

  // ---------------------------------------------------------------- decode
  function automatic kind_e kind_of(input logic [31:17] i);
    kind_e k;
    k = K_NONE;
    if (i[31:26] == 6'h31)      k = K_LWC1;
    else if (i[31:26] == 6'h39) k = K_SWC1;
    else if (i[31:26] == 6'h11) begin
      unique case (i[25:21])
        5'd0:    k = K_MFC1;
        5'd2:    k = K_CFC1;
        5'd4:    k = K_MTC1;
        5'd6:    k = K_CTC1;
        5'd8:    k = (i[20:17] == 4'd0) ? K_BC1 : K_X;
        default: k = K_X;
      endcase
    end
    return k;
  endfunction

  function automatic cls_e cls_of(input logic [25:21] rs, input logic [5:0] fn);
    cls_e c;
    c = C_Q;
    if (rs == 5'd16 || rs == 5'd17) begin
      if (fn == 6'h00 || fn == 6'h01 || fn == 6'h24 || (fn == 6'h20 && rs[21])) c = C_2;
      else if (fn == 6'h02) c = rs[21] ? C_MD : C_MS;
      else if (fn == 6'h03) c = rs[21] ? C_DD : C_DS;
    end else if (rs == 5'd20 && (fn == 6'h20 || fn == 6'h21)) begin
      c = C_3;
    end
    return c;
  endfunction

  function automatic logic [1:0] unit_of(input cls_e c);
    unique case (c)
      C_2, C_3:   return U_A;
      C_MS, C_MD: return U_M;
      C_DS, C_DD: return U_D;
      default:    return U_Q;
    endcase
  endfunction

  function automatic logic [4:0] lat_of(input cls_e c);
    unique case (c)
      C_2:     return 5'd2;
      C_3:     return 5'd3;
      C_MS:    return 5'd4;
      C_MD:    return 5'd5;
      C_DS:    return 5'd12;
      C_DD:    return 5'd19;
      default: return 5'd1;
    endcase
  endfunction

  // cycles using the shared datapath, bit n = cycle n
  function automatic logic [RW-1:0] pat_of(input cls_e c);
    unique case (c)
      C_2:     return 19'h00003;
      C_3:     return 19'h00007;
      C_MS:    return 19'h00009;
      C_MD:    return 19'h00011;
      C_DS:    return 19'h00e01;
      C_DD:    return 19'h70001;
      default: return 19'h00001;
    endcase
  endfunction

  // result format of an arithmetic op is D
  function automatic logic res_dbl(input logic [25:21] rs, input logic [5:0] fn);
    return fn == 6'h21 || (rs == 5'd17 && fn != 6'h20 && fn != 6'h24);
  endfunction

  // One FGR, or both halves of its pair.
  function automatic logic [31:0] fgr(input logic [4:0] r, input logic dbl);
    return dbl ? (32'd3 << {r[4:1], 1'b0}) : (32'd1 << r);
  endfunction

  // FGRs read and written. fmtd: the fmt field is D.
  function automatic logic [31:0] src_regs(input kind_e k, input logic [4:0] ft,
                                           input logic [4:0] fs, input logic [5:0] fn,
                                           input logic fmtd);
    logic [31:0] m;
    m = 32'd0;
    unique case (k)
      K_X: begin
        m = fgr(fs, fmtd);
        if (fn <= 6'h03 || fn >= 6'h30) m = m | fgr(ft, fmtd);
      end
      K_MFC1:  m = fgr(fs, 1'b0);
      K_SWC1:  m = fgr(ft, 1'b0);
      default: m = 32'd0;
    endcase
    return m;
  endfunction

  function automatic logic [31:0] dst_regs(input kind_e k, input logic [4:0] ft,
                                           input logic [4:0] fs, input logic [4:0] fd,
                                           input logic [25:21] rs, input logic [5:0] fn);
    logic [31:0] m;
    m = 32'd0;
    unique case (k)
      K_X:     m = (fn < 6'h30) ? fgr(fd, res_dbl(rs, fn)) : 32'd0;
      K_MTC1:  m = fgr(fs, 1'b0);
      K_LWC1:  m = fgr(ft, 1'b0);
      default: m = 32'd0;
    endcase
    return m;
  endfunction

  // ---------------------------------------------------------------- state
  // Justification: (reg-a) instructions in E and M with their results
  logic        e_v_q, e_first_q, m_v_q, m_applied_q, e_mt_q, m_mt_q;
  kind_e       e_kind_q, m_kind_q;
  cls_e        e_cls_q, m_cls_q;
  logic [31:0] e_instr_q, m_instr_q, m_rt_q;
  rec_t        e_rec_q, m_rec_q;
  logic        e_v_d, e_first_d, m_v_d, m_applied_d, e_mt_d, m_mt_d;
  kind_e       e_kind_d, m_kind_d;
  cls_e        e_cls_d, m_cls_d;
  logic [31:0] e_instr_d, m_instr_d, m_rt_d;
  rec_t        e_rec_d, m_rec_d;

  // Justification: (reg-a) one operation per unit in flight: cycles until
  // its result, where its instruction is, destination
  logic [3:1]      t_busy_q, t_dead_q, t_busy_d, t_dead_d;
  logic [3:1][4:0] t_cnt_q, t_fd_q, t_cnt_d, t_fd_d;
  logic [3:1][1:0] t_pos_q, t_pos_d;
  logic [3:1]      t_dbl_q, t_dbl_d;

  // Justification: (reg-a) shared-datapath reservations, cycles n+1..n+19
  logic [RW-1:0] resv_q, resv_d;
  // Justification: (reg-b) issue checks for the D instruction, registered
  logic [31:0]   nrdy_q, nrdy_d;      // FGRs not readable at this edge
  logic [6:0]    blk_q, blk_d;        // per class: reserved cycle or unit busy
  logic [3:1]    u_pend_q;            // unit result still to come

  // Justification: (reg-a) architectural FCR31; unit whose result sets Cause
  logic [31:0]   fcr31_q, fcr31_d;
  logic [1:0]    owner_q, owner_d;
  // Justification: (reg-a) operands read as the instruction enters E
  logic          a_s_q, b_s_q;
  logic [10:0]   a_e_q, b_e_q;
  logic [52:0]   a_m_q, b_m_q;
  logic [31:0]   a_w_q, rdata_q;

  logic          hold_d, fpu_int_d, cond_d;

  // ---------------------------------------------------------------- cycle 0
  logic        x_c0;
  logic        ea_zero_a, ea_zero_b, ea_inf_a, ea_inf_b, ea_mag_lt;
  logic        ea_done, ea_we, ea_dbl, ea_keep, ea_c_we, ea_c, ea_mt;
  logic [63:0] ea_data;
  logic [5:0]  ea_cause;

  assign x_c0 = e_v_q && e_first_q && e_kind_q == K_X;

  r3010_early #(.CMP_NAN_TRAPS(CMP_NAN_TRAPS)) u_early (
    .rs       (e_instr_q[25:21]),
    .fn       (e_instr_q[5:0]),
    .en       (fcr31_q[11:7]),
    .sa       (a_s_q),
    .ea       (a_e_q),
    .ma       (a_m_q[51:0]),
    .sb       (b_s_q),
    .eb       (b_e_q),
    .mb       (b_m_q[51:0]),
    .zero_a   (ea_zero_a),
    .zero_b   (ea_zero_b),
    .inf_a    (ea_inf_a),
    .inf_b    (ea_inf_b),
    .mag_lt   (ea_mag_lt),
    .done     (ea_done),
    .we       (ea_we),
    .dbl      (ea_dbl),
    .data     (ea_data),
    .cause    (ea_cause),
    .keep     (ea_keep),
    .c_we     (ea_c_we),
    .c        (ea_c),
    .may_trap (ea_mt)
  );

  logic go, go_a, go_m, go_d;
  logic [5:0] e_fn;
  assign e_fn = e_instr_q[5:0];
  assign go   = x_c0 && !ea_done;
  assign go_a = go && unit_of(e_cls_q) == U_A;
  assign go_m = go && unit_of(e_cls_q) == U_M;
  assign go_d = go && unit_of(e_cls_q) == U_D;

  // ---------------------------------------------------------------- units
  logic        mu_req, mu_sign, mu_dbl, mu_spec;
  logic [56:0] mu_m;
  logic [12:0] mu_e;
  logic [1:0]  mu_rm;
  logic [63:0] mu_spec_val;
  logic        dv_req, dv_sign, dv_dbl, dv_spec, dv_spec_z;
  logic [56:0] dv_m;
  logic [12:0] dv_e;
  logic [1:0]  dv_rm;
  logic [63:0] dv_spec_val;
  logic        mn_v, mn_we;
  logic [1:0]  mn_unit;
  logic [63:0] mn_data;
  logic [5:0]  mn_cause;

  r3010_mul u_mul (
    .clk          (clk),
    .en           (en),
    .rst_n        (rst_n),
    .ce           (ce),
    .start        (go_m),
    .dbl          (e_instr_q[21]),
    .rm           (fcr31_q[1:0]),
    .sa           (a_s_q),
    .sb           (b_s_q),
    .ea           (a_e_q),
    .eb           (b_e_q),
    .ma           (a_m_q),
    .mb           (b_m_q),
    .zero_ab      (ea_zero_a || ea_zero_b),
    .inf_ab       (ea_inf_a || ea_inf_b),
    .req          (mu_req),
    .req_m        (mu_m),
    .req_e        (mu_e),
    .req_sign     (mu_sign),
    .req_dbl      (mu_dbl),
    .req_rm       (mu_rm),
    .req_spec     (mu_spec),
    .req_spec_val (mu_spec_val)
  );

  r3010_div u_div (
    .clk          (clk),
    .en           (en),
    .rst_n        (rst_n),
    .ce           (ce),
    .start        (go_d),
    .dbl          (e_instr_q[21]),
    .rm           (fcr31_q[1:0]),
    .sa           (a_s_q),
    .sb           (b_s_q),
    .ea           (a_e_q),
    .eb           (b_e_q),
    .ma           (a_m_q),
    .mb           (b_m_q),
    .zero_a       (ea_zero_a),
    .zero_b       (ea_zero_b),
    .inf_a        (ea_inf_a),
    .inf_b        (ea_inf_b),
    .req          (dv_req),
    .req_m        (dv_m),
    .req_e        (dv_e),
    .req_sign     (dv_sign),
    .req_dbl      (dv_dbl),
    .req_rm       (dv_rm),
    .req_spec     (dv_spec),
    .req_spec_val (dv_spec_val),
    .req_spec_z   (dv_spec_z)
  );

  r3010_main u_main (
    .clk          (clk),
    .en           (en),
    .rst_n        (rst_n),
    .ce           (ce),
    .st_add       (go_a && e_fn[5:1] == 5'd0),
    .st_sub       (e_fn[0]),
    .st_cds       (go_a && e_cls_q == C_2 && e_fn == 6'h20),
    .st_cw        (go_a && e_fn == 6'h24),
    .st_cxw       (go_a && e_cls_q == C_3),
    .op_cw        (e_fn == 6'h24),
    .op_cxw       (e_cls_q == C_3),
    .dbl          (e_cls_q == C_3 ? e_fn[0] : e_instr_q[21]),
    .src_dbl      (e_instr_q[21]),   // nws3860: source format of CVT
    .rm           (fcr31_q[1:0]),
    .ev           (fcr31_q[11]),
    .sa           (a_s_q),
    .ea           (a_e_q),
    .ma           (a_m_q),
    .sb           (b_s_q),
    .eb           (b_e_q),
    .mb           (b_m_q),
    .aw           (a_w_q),
    .zero_a       (ea_zero_a),
    .zero_b       (ea_zero_b),
    .inf_a        (ea_inf_a),
    .inf_b        (ea_inf_b),
    .a_lt         (ea_mag_lt),
    .mul_req      (mu_req),
    .mul_m        (mu_m),
    .mul_e        (mu_e),
    .mul_sign     (mu_sign),
    .mul_dbl      (mu_dbl),
    .mul_rm       (mu_rm),
    .mul_spec     (mu_spec),
    .mul_spec_val (mu_spec_val),
    .div_req      (dv_req),
    .div_m        (dv_m),
    .div_e        (dv_e),
    .div_sign     (dv_sign),
    .div_dbl      (dv_dbl),
    .div_rm       (dv_rm),
    .div_spec     (dv_spec),
    .div_spec_val (dv_spec_val),
    .div_spec_z   (dv_spec_z),
    .rb_v         (mn_v),
    .rb_unit      (mn_unit),
    .rb_we        (mn_we),
    .rb_data      (mn_data),
    .rb_cause     (mn_cause)
  );

  // ---------------------------------------------------------------- result bus
  // One result per cycle: a cycle-0 decision, or a unit's rounded result.
  logic       rb_v, rb_trap, rb_live, e_rb, m_rb, bg_rb;
  logic [1:0] rb_unit;
  logic [4:0] rb_fd;
  rec_t       rb;

  always_comb begin
    rb_v     = (x_c0 && ea_done) || mn_v;
    rb_unit  = U_Q;
    rb.done  = 1'b1;
    rb.dbl   = ea_dbl;
    rb.data  = ea_data;
    rb.cause = ea_cause;
    rb.keep  = ea_keep;
    rb.c_we  = ea_c_we;
    rb.c     = ea_c;
    rb.we    = ea_we;
    rb_fd    = e_instr_q[10:6];
    if (mn_v) begin
      rb_unit  = mn_unit;
      rb.dbl   = t_dbl_q[mn_unit];
      rb.data  = mn_data;
      rb.cause = mn_cause;
      rb.keep  = 1'b0;
      rb.c_we  = 1'b0;
      rb.c     = 1'b0;
      rb.we    = mn_we;
      rb_fd    = t_fd_q[mn_unit];
    end
    rb_trap = rb.cause[5] || (rb.cause[4:0] & fcr31_q[11:7]) != 5'd0;
    rb.trap = rb_trap;
    rb.we   = rb.we && !rb_trap;
    rb_live = rb_unit == U_Q || !t_dead_q[rb_unit];
    e_rb    = rb_v && rb_live && (rb_unit == U_Q || t_pos_q[rb_unit] == P_E);
    m_rb    = rb_v && rb_live && rb_unit != U_Q && t_pos_q[rb_unit] == P_M;
    bg_rb   = rb_v && rb_live && rb_unit != U_Q && t_pos_q[rb_unit] == P_C;
  end

  // ---------------------------------------------------------------- M stage
  logic  commit, m_x, m_done, apply;
  rec_t  m_now;
  assign commit = cp1_m_commit && m_v_q;
  assign m_x    = m_v_q && m_kind_q == K_X;
  always_comb begin
    m_now      = m_rec_q.done ? m_rec_q : rb;
    m_now.done = m_rec_q.done || m_rb;
  end
  assign m_done = m_now.done;
  assign apply  = m_x && !cp1_kill && m_done && m_now.trap && !m_applied_q;

  // ---------------------------------------------------------------- slots
  always_comb begin
    e_v_d       = e_v_q;
    e_kind_d    = e_kind_q;
    e_cls_d     = e_cls_q;
    e_instr_d   = e_instr_q;
    e_first_d   = 1'b0;
    e_rec_d     = e_rec_q;
    e_mt_d      = x_c0 ? ea_mt : e_mt_q;
    m_v_d       = m_v_q;
    m_kind_d    = m_kind_q;
    m_cls_d     = m_cls_q;
    m_instr_d   = m_instr_q;
    m_rt_d      = m_rt_q;
    m_rec_d     = m_rec_q;
    m_mt_d      = m_mt_q;
    m_applied_d = m_applied_q || apply;
    if (e_rb) e_rec_d = rb;
    if (m_rb) m_rec_d = rb;
    if (cp1_kill) begin
      e_v_d        = 1'b0;
      m_v_d        = 1'b0;
      e_rec_d.done = 1'b0;
      m_rec_d.done = 1'b0;
    end else if (cp1_adv) begin
      m_v_d       = e_v_q;
      m_kind_d    = e_kind_q;
      m_cls_d     = e_cls_q;
      m_instr_d   = e_instr_q;
      m_rt_d      = cp1_e_rt;
      m_rec_d     = e_rb ? rb : e_rec_q;
      m_mt_d      = x_c0 ? ea_mt : e_mt_q;
      m_applied_d = 1'b0;
      e_v_d        = cp1_e_start;
      e_rec_d.done = 1'b0;
      if (cp1_e_start) begin
        e_kind_d  = kind_of(cp1_e_instr[31:17]);
        e_cls_d   = cls_of(cp1_e_instr[25:21], cp1_e_instr[5:0]);
        e_instr_d = cp1_e_instr;
        e_first_d = 1'b1;
      end
    end
    hold_d = m_v_d && m_kind_d == K_X && m_mt_d &&
             !(m_rec_d.done && (!m_rec_d.trap || m_applied_d));
  end

  always_ff @(posedge clk) if (en) begin
    if (!rst_n) begin
      e_v_q        <= 1'b0;
      e_first_q    <= 1'b0;
      m_v_q        <= 1'b0;
      e_rec_q.done <= 1'b0;
      m_rec_q.done <= 1'b0;
      cp1_m_hold   <= 1'b0;
    end else if (ce) begin
      e_v_q      <= e_v_d;
      e_first_q  <= e_first_d;
      m_v_q      <= m_v_d;
      e_rec_q    <= e_rec_d;
      m_rec_q    <= m_rec_d;
      cp1_m_hold <= hold_d;
    end
  end

  always_ff @(posedge clk) if (en && ce) begin
    e_kind_q    <= e_kind_d;
    e_cls_q     <= e_cls_d;
    e_instr_q   <= e_instr_d;
    e_mt_q      <= e_mt_d;
    m_kind_q    <= m_kind_d;
    m_cls_q     <= m_cls_d;
    m_instr_q   <= m_instr_d;
    m_rt_q      <= m_rt_d;
    m_mt_q      <= m_mt_d;
    m_applied_q <= m_applied_d;
  end

  // ---------------------------------------------------------------- units in flight
  cls_e        s_cls;
  logic [1:0]  s_unit;
  logic        s_x;
  assign s_x    = kind_of(cp1_e_instr[31:17]) == K_X;
  assign s_cls  = cls_of(cp1_e_instr[25:21], cp1_e_instr[5:0]);
  assign s_unit = s_x ? unit_of(s_cls) : U_Q;

  always_comb begin
    for (int u = 1; u <= 3; u++) begin
      t_busy_d[u] = t_busy_q[u];
      t_cnt_d[u]  = t_cnt_q[u];
      t_pos_d[u]  = t_pos_q[u];
      t_dead_d[u] = t_dead_q[u];
      t_fd_d[u]   = t_fd_q[u];
      t_dbl_d[u]  = t_dbl_q[u];
      if (t_busy_q[u]) begin
        if (t_cnt_q[u] == 5'd0) t_busy_d[u] = 1'b0;
        else                    t_cnt_d[u]  = t_cnt_q[u] - 5'd1;
      end
      if (cp1_kill) begin
        if (t_pos_q[u] != P_C) t_dead_d[u] = 1'b1;
      end else if (cp1_adv) begin
        if (t_pos_q[u] == P_E)      t_pos_d[u] = P_M;
        else if (t_pos_q[u] == P_M) t_pos_d[u] = P_C;
      end
      // an operation decided in cycle 0 never starts its unit
      if (x_c0 && ea_done && unit_of(e_cls_q) == 2'(u)) t_dead_d[u] = 1'b1;
      if (cp1_e_start && s_unit == 2'(u)) begin
        t_busy_d[u] = 1'b1;
        t_cnt_d[u]  = lat_of(s_cls) - 5'd1;
        t_pos_d[u]  = P_E;
        t_dead_d[u] = 1'b0;
        t_fd_d[u]   = cp1_e_instr[10:6];
        t_dbl_d[u]  = res_dbl(cp1_e_instr[25:21], cp1_e_instr[5:0]);
      end
    end
  end

  always_ff @(posedge clk) if (en) begin
    if (!rst_n) begin
      t_busy_q <= 3'b000;
      t_pos_q  <= {3{P_C}};
      t_dead_q <= 3'b000;
    end else if (ce) begin
      t_busy_q <= t_busy_d;
      t_pos_q  <= t_pos_d;
      t_dead_q <= t_dead_d;
    end
  end

  always_ff @(posedge clk) if (en && ce) begin
    t_cnt_q <= t_cnt_d;
    t_fd_q  <= t_fd_d;
    t_dbl_q <= t_dbl_d;
  end

  // ---------------------------------------------------------------- issue state
  kind_e s_kind;
  assign s_kind = kind_of(cp1_e_instr[31:17]);

  always_comb begin
    logic [3:1] pend;
    resv_d = resv_q >> 1;
    if (cp1_e_start && s_x) resv_d = resv_d | (pat_of(s_cls) >> 1);

    for (int u = 1; u <= 3; u++) pend[u] = t_busy_d[u] && t_cnt_d[u] != 5'd0;
    for (int k = 0; k < 7; k++) blk_d[k] = (resv_d & pat_of(cls_e'(k))) != '0;
    blk_d[C_MS] = blk_d[C_MS] || pend[U_M];
    blk_d[C_MD] = blk_d[C_MD] || pend[U_M];
    blk_d[C_DS] = blk_d[C_DS] || pend[U_D];
    blk_d[C_DD] = blk_d[C_DD] || pend[U_D];

    nrdy_d = 32'd0;
    for (int u = 1; u <= 3; u++)
      if (pend[u]) nrdy_d = nrdy_d | fgr(t_fd_d[u], t_dbl_d[u]);
    // MTC1 data comes with it into M, LWC1 data in W
    if (!cp1_kill) begin
      if (cp1_adv) begin
        if (cp1_e_start && (s_kind == K_MTC1 || s_kind == K_LWC1))
          nrdy_d = nrdy_d | dst_regs(s_kind, cp1_e_instr[20:16], cp1_e_instr[15:11], 5'd0, 5'd0, 6'd0);
        if (e_v_q && e_kind_q == K_LWC1) nrdy_d = nrdy_d | fgr(e_instr_q[20:16], 1'b0);
      end else begin
        if (e_v_q && (e_kind_q == K_MTC1 || e_kind_q == K_LWC1))
          nrdy_d = nrdy_d | dst_regs(e_kind_q, e_instr_q[20:16], e_instr_q[15:11], 5'd0, 5'd0, 6'd0);
        if (m_v_q && m_kind_q == K_LWC1) nrdy_d = nrdy_d | fgr(m_instr_q[20:16], 1'b0);
      end
    end
  end

  always_ff @(posedge clk) if (en) begin
    if (!rst_n) begin
      resv_q   <= '0;
      blk_q    <= 7'd0;
      nrdy_q   <= 32'd0;
      u_pend_q <= 3'b000;
    end else if (ce) begin
      resv_q   <= resv_d;
      blk_q    <= blk_d;
      nrdy_q   <= nrdy_d;
      for (int u = 1; u <= 3; u++) u_pend_q[u] <= t_busy_d[u] && t_cnt_d[u] != 5'd0;
    end
  end

  // ---------------------------------------------------------------- FCR31
  always_comb begin
    fcr31_d = fcr31_q;
    owner_d = owner_q;
    if (bg_rb) begin
      fcr31_d[6:2] = fcr31_d[6:2] | rb.cause[4:0];
      if (owner_q == rb_unit) begin
        fcr31_d[17:12] = rb.cause;
        owner_d        = U_Q;
      end
    end
    if (apply) begin
      fcr31_d[17:12] = m_now.cause;
      owner_d        = U_Q;
    end
    if (commit && m_x) begin
      if (m_done) begin
        if (!m_now.trap) begin
          if (!m_now.keep) begin
            fcr31_d[17:12] = m_now.cause;
            owner_d        = U_Q;
          end
          fcr31_d[6:2] = fcr31_d[6:2] | m_now.cause[4:0];
          if (m_now.c_we) fcr31_d[23] = m_now.c;
        end
      end else begin
        // it cannot trap: no enabled bit until its own Cause arrives
        fcr31_d[17:12] = 6'd0;
        owner_d        = unit_of(m_cls_q);
      end
    end
    if (commit && m_kind_q == K_CTC1 && m_instr_q[15:11] == 5'd31) begin
      fcr31_d = m_rt_q & FCR31_MASK;
      owner_d = U_Q;
    end
    fpu_int_d = fcr31_d[17] || (fcr31_d[16:12] & fcr31_d[11:7]) != 5'd0;
    cond_d    = (m_v_d && m_kind_d == K_X && m_rec_d.done && m_rec_d.c_we) ? m_rec_d.c : fcr31_d[23];
  end

  always_ff @(posedge clk) if (en) begin
    if (!rst_n) begin
      fcr31_q <= 32'd0;
      owner_q <= U_Q;
      fpu_int  <= 1'b0;
      cp1_cond <= 1'b0;
    end else if (ce) begin
      fcr31_q  <= fcr31_d;
      owner_q  <= owner_d;
      fpu_int  <= fpu_int_d;
      cp1_cond <= cond_d;
    end
  end

  // ---------------------------------------------------------------- FGR writes
  // A: the instruction retiring from M (MTC1, or a finished result);
  // B: a retired operation finishing in the background; C: LWC1 from W.
  logic [2:0]  we_e, we_o;
  logic [3:0]  wa_a, wa_b, wa_c;
  logic [31:0] wd_ae, wd_ao, wd_be, wd_bo;
  logic [4:0]  m_fd;

  assign m_fd = m_instr_q[10:6];

  always_comb begin
    we_e  = 3'b000;
    we_o  = 3'b000;
    wa_a  = m_fd[4:1];
    wd_ae = m_now.data[31:0];
    wd_ao = m_now.dbl ? m_now.data[63:32] : m_now.data[31:0];
    // address and data follow the M instruction; only the enables wait
    // for the commit
    if (m_x && m_done && m_now.we) begin
      we_e[0] = m_now.dbl || !m_fd[0];
      we_o[0] = m_now.dbl ||  m_fd[0];
    end
    if (m_kind_q == K_MTC1) begin
      wa_a    = m_instr_q[15:12];
      we_e[0] = !m_instr_q[11];
      we_o[0] =  m_instr_q[11];
      wd_ae   = m_rt_q;
      wd_ao   = m_rt_q;
    end
    we_e[0] = we_e[0] && commit;
    we_o[0] = we_o[0] && commit;
    wa_b  = rb_fd[4:1];
    wd_be = rb.data[31:0];
    wd_bo = rb.dbl ? rb.data[63:32] : rb.data[31:0];
    if (bg_rb && rb.we) begin
      we_e[1] = rb.dbl || !rb_fd[0];
      we_o[1] = rb.dbl ||  rb_fd[0];
    end
    wa_c    = cp1_w_ft[4:1];
    we_e[2] = cp1_w_load && !cp1_w_ft[0];
    we_o[2] = cp1_w_load &&  cp1_w_ft[0];
  end

  logic [31:0] rs_e, rs_o, rt_e, rt_o;

  r3010_fgr #(.FWD(LUTRAM_FWD)) u_fgr (
    .clk      (clk),
    .en       (en),
    .we_e     (we_e & {3{ce}}),
    .we_o     (we_o & {3{ce}}),
    .waddr_a  (wa_a),
    .waddr_b  (wa_b),
    .waddr_c  (wa_c),
    .wdata_ae (wd_ae),
    .wdata_ao (wd_ao),
    .wdata_be (wd_be),
    .wdata_bo (wd_bo),
    .wdata_c  (cp1_w_data),
    .raddr_s  (cp1_d_instr[15:12]),
    .raddr_t  (cp1_d_instr[20:17]),
    .rs_e     (rs_e),
    .rs_o     (rs_o),
    .rt_e     (rt_e),
    .rt_o     (rt_o)
  );

  // ---------------------------------------------------------------- operand read
  // Values not yet in the FGRs, youngest first: the instruction in E, the
  // one in M (MTC1 included), LWC1 in W, a background result.
  logic [3:0]       fw_e, fw_o;          // per source, writes the even/odd bank
  logic [3:0][3:0]  fw_idx;
  logic [3:0][31:0] fw_de, fw_do;
  logic             e_has, m_has, e_dbl;
  logic [63:0]      e_data;

  always_comb begin
    e_has  = e_v_q && e_kind_q == K_X && (e_rb ? rb.we : e_rec_q.done && e_rec_q.we);
    e_dbl  = e_rb ? rb.dbl : e_rec_q.dbl;
    e_data = e_rb ? rb.data : e_rec_q.data;
    m_has = m_x && m_done && m_now.we;
    fw_idx[0] = e_instr_q[10:7];
    fw_e[0]   = e_has && (e_dbl || !e_instr_q[6]);
    fw_o[0]   = e_has && (e_dbl ||  e_instr_q[6]);
    fw_de[0]  = e_data[31:0];
    fw_do[0]  = e_dbl ? e_data[63:32] : e_data[31:0];
    fw_idx[1] = m_fd[4:1];
    fw_e[1]   = m_has && (m_now.dbl || !m_fd[0]);
    fw_o[1]   = m_has && (m_now.dbl ||  m_fd[0]);
    fw_de[1]  = m_now.data[31:0];
    fw_do[1]  = m_now.dbl ? m_now.data[63:32] : m_now.data[31:0];
    if (m_v_q && m_kind_q == K_MTC1) begin
      fw_idx[1] = m_instr_q[15:12];
      fw_e[1]   = !m_instr_q[11];
      fw_o[1]   =  m_instr_q[11];
      fw_de[1]  = m_rt_q;
      fw_do[1]  = m_rt_q;
    end
    fw_idx[2] = cp1_w_ft[4:1];
    fw_e[2]   = cp1_w_load && !cp1_w_ft[0];
    fw_o[2]   = cp1_w_load &&  cp1_w_ft[0];
    fw_de[2]  = cp1_w_data;
    fw_do[2]  = cp1_w_data;
    fw_idx[3] = rb_fd[4:1];
    fw_e[3]   = bg_rb && rb.we && (rb.dbl || !rb_fd[0]);
    fw_o[3]   = bg_rb && rb.we && (rb.dbl ||  rb_fd[0]);
    fw_de[3]  = wd_be;
    fw_do[3]  = wd_bo;
  end

  function automatic logic [31:0] fwd(input logic [3:0] idx, input logic [31:0] reg_val,
                                      input logic [3:0] hit, input logic [3:0][3:0] fidx,
                                      input logic [3:0][31:0] fdata);
    logic [31:0] v;
    v = reg_val;
    for (int i = 3; i >= 0; i--) if (hit[i] && fidx[i] == idx) v = fdata[i];
    return v;
  endfunction

  logic [31:0] s_ev, s_od, t_ev, t_od, a32, b32;
  logic        d_dbl;

  always_comb begin
    s_ev  = fwd(cp1_d_instr[15:12], rs_e, fw_e, fw_idx, fw_de);
    s_od  = fwd(cp1_d_instr[15:12], rs_o, fw_o, fw_idx, fw_do);
    t_ev  = fwd(cp1_d_instr[20:17], rt_e, fw_e, fw_idx, fw_de);
    t_od  = fwd(cp1_d_instr[20:17], rt_o, fw_o, fw_idx, fw_do);
    a32   = cp1_d_instr[11] ? s_od : s_ev;
    b32   = cp1_d_instr[16] ? t_od : t_ev;
    d_dbl = cp1_d_instr[25:21] == 5'd17;
  end

  always_ff @(posedge clk) if (en && ce && cp1_e_start) begin
    a_s_q   <= d_dbl ? s_od[31] : a32[31];
    a_e_q   <= d_dbl ? s_od[30:20] : {3'd0, a32[30:23]};
    a_m_q   <= d_dbl ? {s_od[30:20] != 11'd0, s_od[19:0], s_ev}
                     : {a32[30:23] != 8'd0, a32[22:0], 29'd0};
    b_s_q   <= d_dbl ? t_od[31] : b32[31];
    b_e_q   <= d_dbl ? t_od[30:20] : {3'd0, b32[30:23]};
    b_m_q   <= d_dbl ? {t_od[30:20] != 11'd0, t_od[19:0], t_ev}
                     : {b32[30:23] != 8'd0, b32[22:0], 29'd0};
    a_w_q   <= a32;
    rdata_q <= kind_of(cp1_d_instr[31:17]) == K_SWC1 ? b32 : a32;
  end

  // ---------------------------------------------------------------- D stage
  kind_e d_kind;
  cls_e  d_cls;
  logic  fcr_busy, ctc_em;

  assign d_kind = kind_of(cp1_d_instr[31:17]);
  assign d_cls  = cls_of(cp1_d_instr[25:21], cp1_d_instr[5:0]);

  // FGRs the D instruction reads or writes that are not ready: up to three
  // fields (fs, ft, fd), each a lookup of one FGR or its pair in nrdy_q.
  // Same as ((src_regs | dst_regs) & nrdy_q) != 0, with the instruction
  // fields as mux selects rather than decoded masks.
  logic [15:0] nrdy_pr;
  logic        d_cop1, d_use_s, d_use_t, d_use_d, d_dbl_t, d_dbl_d;
  logic        d_regs_busy;

  function automatic logic busy(input logic [31:0] nr, input logic [15:0] np,
                                input logic [4:0] r, input logic dbl);
    return dbl ? np[r[4:1]] : nr[r];
  endfunction

  always_comb begin
    for (int k = 0; k < 16; k++) nrdy_pr[k] = nrdy_q[2*k] | nrdy_q[2*k+1];
    d_cop1  = cp1_d_instr[31:26] == 6'h11;
    // K_X, MFC1, MTC1 (fs; MFC1 and MTC1 have bit 21 clear)
    d_use_s = d_cop1 && !(cp1_d_instr[25:21] == 5'd2 || cp1_d_instr[25:21] == 5'd6 ||
                          (cp1_d_instr[25:21] == 5'd8 && cp1_d_instr[20:17] == 4'd0));
    // K_X two-operand, LWC1, SWC1 (ft)
    d_use_t = (d_kind == K_X && (cp1_d_instr[5:0] <= 6'h03 || cp1_d_instr[5:0] >= 6'h30)) ||
              cp1_d_instr[31:26] == 6'h31 || cp1_d_instr[31:26] == 6'h39;
    d_dbl_t = d_kind == K_X && cp1_d_instr[21];
    // K_X with a result (fd)
    d_use_d = d_kind == K_X && cp1_d_instr[5:0] < 6'h30;
    d_dbl_d = res_dbl(cp1_d_instr[25:21], cp1_d_instr[5:0]);
    d_regs_busy = (d_use_s && busy(nrdy_q, nrdy_pr, cp1_d_instr[15:11], cp1_d_instr[21])) ||
                  (d_use_t && busy(nrdy_q, nrdy_pr, cp1_d_instr[20:16], d_dbl_t)) ||
                  (d_use_d && busy(nrdy_q, nrdy_pr, cp1_d_instr[10:6], d_dbl_d));
  end

  always_comb begin
    ctc_em   = (e_v_q && e_kind_q == K_CTC1) || (m_v_q && m_kind_q == K_CTC1);
    fcr_busy = (e_v_q && (e_kind_q == K_X || e_kind_q == K_CTC1)) ||
               (m_v_q && (m_kind_q == K_X || m_kind_q == K_CTC1)) || u_pend_q != 3'b000;
    cp1_d_busy  = d_regs_busy
                  || (d_kind == K_X && (blk_q[d_cls] || ctc_em))
                  || ((d_kind == K_CFC1 || d_kind == K_CTC1) && fcr_busy)
                  || (d_kind == K_BC1 && ctc_em);
    cp1_d_stall = cp1_d_valid && cp1_d_busy;
  end

  // ---------------------------------------------------------------- E stage
  always_comb begin
    if (e_kind_q == K_CFC1)
      cp1_e_rdata = (e_instr_q[15:11] == 5'd0)  ? {16'd0, cfg_fcr0} :
                    (e_instr_q[15:11] == 5'd31) ? fcr31_q : 32'd0;
    else
      cp1_e_rdata = rdata_q;
  end

  // ---------------------------------------------------------------- checks
  // synthesis translate_off
  logic lw_w_q;   // a retired LWC1 not yet loaded
  always_ff @(posedge clk) if (en) begin
    if (!rst_n) lw_w_q <= 1'b0;
    else if (ce) lw_w_q <= (lw_w_q && !cp1_w_load) || (commit && m_kind_q == K_LWC1);
  end

  always_ff @(posedge clk) if (en) begin
    if (rst_n && ce) begin
      if (cp1_e_start && (!cp1_adv || cp1_kill))
        $error("r3010: cp1_e_start without cp1_adv, or with cp1_kill");
      if (cp1_m_commit && !(cp1_adv && m_v_q))
        $error("r3010: cp1_m_commit without cp1_adv or an instruction in M");
      if (cp1_adv && cp1_m_hold && !cp1_kill)
        $error("r3010: pipeline advanced while cp1_m_hold");
      if (cp1_adv && m_v_q && !cp1_m_commit && !cp1_kill)
        $error("r3010: instruction left M without commit or kill");
      if (d_regs_busy != (((src_regs(d_kind, cp1_d_instr[20:16], cp1_d_instr[15:11],
                                      cp1_d_instr[5:0], cp1_d_instr[21]) |
                             dst_regs(d_kind, cp1_d_instr[20:16], cp1_d_instr[15:11],
                                      cp1_d_instr[10:6], cp1_d_instr[25:21],
                                      cp1_d_instr[5:0])) & nrdy_q) != 32'd0))
        $error("r3010: FGR busy lookup differs from the mask form");
      if (cp1_e_start && cp1_d_stall)
        $error("r3010: cp1_e_start while cp1_d_stall");
      if (cp1_w_load && !lw_w_q)
        $error("r3010: cp1_w_load with no retired LWC1");
      if (x_c0 && ea_done && mn_v)
        $error("r3010: two results in one cycle");
      if (mn_v && !(t_busy_q[mn_unit] && t_cnt_q[mn_unit] == 5'd0))
        $error("r3010: unit %0d result off schedule", mn_unit);
      if (cp1_e_start && s_unit != U_Q && t_busy_q[s_unit] && t_cnt_q[s_unit] != 5'd0)
        $error("r3010: unit %0d started while busy", s_unit);
      if (cp1_e_start && s_x && (resv_q & pat_of(s_cls)) != '0)
        $error("r3010: shared datapath reserved twice");
      if (bg_rb && rb_trap)
        $error("r3010: a retired operation trapped (cause %02x)", rb.cause);
      if (apply && !m_mt_q)
        $error("r3010: unpredicted trap (cause %02x)", m_now.cause);
      if ((we_e[0] && we_e[1] && wa_a == wa_b) || (we_e[0] && we_e[2] && wa_a == wa_c) ||
          (we_e[1] && we_e[2] && wa_b == wa_c) || (we_o[0] && we_o[1] && wa_a == wa_b) ||
          (we_o[0] && we_o[2] && wa_a == wa_c) || (we_o[1] && we_o[2] && wa_b == wa_c))
        $error("r3010: two writes to one FGR");
    end
  end
  // synthesis translate_on

endmodule
