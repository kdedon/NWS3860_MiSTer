// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer, rtl/cpu/r3000_cpu.sv, differs from 181dfb2 (MANIFEST).
// R3000A integer pipeline.
//
//   F  fetch      PC mux (vector / branch target / PC), I-side translation, bus fetch
//   D  decode     control struct, register file read
//   E  execute    forwarding, ALU, shifter, branch, effective address, interrupt sample
//   M  memory     D-side translation, load/store, CP0, commit point for exceptions
//   W  writeback  register file write
//
// One stall for the whole pipeline: it advances only when the fetch and the
// memory-stage access are both complete. D can hold for the FPU; E then gets
// a bubble. Late results (loads, MFCz) are produced in M and not forwarded
// from M, so the next instruction sees the old register (load delay slot).
//
// Exceptions are taken in M, where SR is exact for the instruction there:
// coprocessor usability and user-mode address checks are made in M, so a
// preceding MTC0 SR or RFE is always seen. An interrupt is sampled as an
// instruction moves from E to M, against SR as it will be once the M
// instruction commits, and is taken on that instruction ahead of its own
// exceptions. The vector is fetched the cycle after the exception commits,
// so no M-stage outcome reaches the fetch address.
//
// Fetch translates two candidates in parallel, the E-stage branch target
// and the other next address, and the branch outcome only selects.
//
// Caches are read with the virtual index (fetch at F -> D, data at E -> M)
// and checked against the physical address a cycle later; a wrong index
// reads again with the physical one. The index bits above the page offset
// (the color) of a mapped fetch are predicted: those of the previous
// fetch's physical address. A load or store is predicted from its base
// register: its virtual color XOR the difference (physical XOR virtual)
// of the last access through that register. An I-cache miss is
// refilled from D, a D-cache miss from M; the whole pipeline waits while a
// refill burst is on the bus, so SR cannot change under it. An MTC0 SR that
// changes SwC refetches the instructions behind it, and so does a write to
// the TLB or EntryHi.
//
// Every register, the bus interface's included, steps only with en, the
// machine's clock enable; ce, read only with en, also stalls the pipeline.
//
// Stores retire into the write buffer (a board chip on DECstations, kept
// here so the CPU has one bus port); wb_empty is meant to drive cpcond0.
//
// cfg_* inputs are static: they may change only while rst_n is low. Tied to
// constants, they cost nothing. cfg_pws_inval: a cached partial-word store
// invalidates the line it indexes, hit or miss (R2000), instead of merging
// into a hit (R3000). cfg_refill1: every refill is one word.
// cfg_icache_bits/cfg_dcache_bits: log2 bytes of each cache in use,
// *CACHE_MIN_BITS..*CACHE_BITS. cfg_wb_depth: write-buffer entries in use,
// 1..WB_DEPTH (0: all). cfg_wb_order: every read waits for the write buffer
// to drain, instead of only uncached reads and refills that match a queued
// write.
`default_nettype none

module r3000_cpu
  import r3000_pkg::*;
#(
  parameter bit LUTRAM_FWD = 1'b1,  // see ce_lutram
  parameter bit FPU = 1'b0,         // MFC1/CFC1 write a GPR
  parameter int ICACHE_BITS = 16,   // log2 bytes, 12..17
  parameter int DCACHE_BITS = 16,
  parameter int WB_DEPTH = 4,       // R2020: 4, R3220: 6
  parameter int IREFILL = 1,        // refill block, words: 1, 2, 4 or 8
  parameter int DREFILL = 1,
  parameter int ICACHE_MIN_BITS = ICACHE_BITS,   // smallest cfg_icache_bits
  parameter int DCACHE_MIN_BITS = DCACHE_BITS,
  parameter bit BIG_ENDIAN = 1'b0,
  parameter int FPU_INT = 5         // the interrupt the FPU drives, 0..5
) (
  input  logic        clk,
  input  logic        en,             // clock enable for every register
  input  logic        rst_n,          // acts only with en
  input  logic        ce,             // pipeline enable, read only with en
  input  logic [15:0] cfg_prid,
  input  logic        cfg_pws_inval,  // partial store invalidates (R2000)
  input  logic        cfg_refill1,    // one-word refills
  input  logic [4:0]  cfg_icache_bits,
  input  logic [4:0]  cfg_dcache_bits,
  input  logic [3:0]  cfg_wb_depth,
  input  logic        cfg_wb_order,   // every read waits for the write buffer
  input  logic [5:0]  int_req,
  input  logic        cpcond0,
  output logic        wb_empty,
  output logic        wb_berr,        // a buffered write got a bus error

  output logic        bus_req,
  output logic        bus_we,
  output logic [31:2] bus_paddr,
  output logic [3:0]  bus_be,
  output logic [31:0] bus_wdata,
  output logic [5:0]  bus_burst,
  output logic        bus_ifetch,
  output logic        bus_cached,
  input  logic        bus_ack,
  input  logic        bus_last,
  input  logic [31:0] bus_rdata,
  input  logic        bus_berr,

  // Coprocessor 1. The FPU follows the instruction stream:
  //   D  cp1_d_valid/instr: COP1, LWC1, SWC1, BC1x with SR.CU1 set;
  //      cp1_d_stall holds D (E gets a bubble). cp1_d_busy is the same
  //      condition without cp1_d_valid, for the D hold.
  //   E  cp1_e_start: the D instruction enters E on this edge. cp1_e_rt (the
  //      forwarded GPR for MTC1/CTC1) and cp1_e_rdata (MFC1/CFC1 result,
  //      SWC1 data) are sampled as it leaves E.
  //   M  cp1_m_commit: retires; cp1_m_hold freezes M and younger stages.
  //   W  cp1_w_load: LWC1 data.
  // cp1_adv: E, M and W advance. cp1_kill: E and M are dead (exception in M,
  // or a restart_pend refetch); held until the pipeline advances.
  output logic        cp1_d_valid,
  output logic [31:0] cp1_d_instr,
  input  logic        cp1_d_stall,
  input  logic        cp1_d_busy,
  output logic        cp1_adv,
  output logic        cp1_e_start,
  output logic [31:0] cp1_e_instr,
  output logic [31:0] cp1_e_rt,
  input  logic [31:0] cp1_e_rdata,
  output logic        cp1_m_commit,
  output logic        cp1_kill,
  input  logic        cp1_m_hold,
  output logic        cp1_w_load,
  output logic [4:0]  cp1_w_ft,
  output logic [31:0] cp1_w_data,
  input  logic        cp1_cond,
  input  logic        fpu_int,        // Int<FPU_INT>

  // One record per retired instruction or exception, registered.
  output logic        tr_valid,
  output logic [31:0] tr_pc,
  output logic [31:0] tr_instr,
  output logic        tr_exc,
  output logic        tr_irq,
  output logic        tr_fpirq,       // the interrupt came from an FP trap on this instruction
  output logic [4:0]  tr_exc_code,
  output logic        tr_rd_we,
  output logic [4:0]  tr_rd,
  output logic [31:0] tr_rd_data,
  output logic        tr_hi_we,
  output logic        tr_lo_we,
  output logic        tr_md_start,    // MULT/DIV unit started
  output logic        tr_md_div,
  output logic        tr_md_done,     // HI/LO of the last MULT/DIV now valid
  output logic [31:0] tr_hi,
  output logic [31:0] tr_lo,
  output logic        tr_mem_re,
  output logic        tr_mem_we,
  output logic [31:0] tr_mem_addr,
  output logic [31:0] tr_mem_wdata,
  output logic [3:0]  tr_mem_be,
  output logic [31:0] tr_ld_data,
  output logic        tr_uncached,
  output logic        tr_cpcond0,     // CpCond0 as seen by a BC0T/BC0F
  output logic [5:0]  tr_random,      // Random as seen by the instruction
  output logic [5:0]  tr_ip,          // Cause.IP[7:2] as seen by the instruction
  output logic [31:0] tr_sr,
  output logic [31:0] tr_cause,
  output logic [31:0] tr_epc,
  output logic [31:0] tr_badvaddr,
  output logic [31:0] tr_entryhi,
  output logic [31:0] tr_entrylo,
  output logic [31:0] tr_index,
  output logic [31:0] tr_context
);

  logic adv;          // E, M and W advance this cycle
  logic f_adv;        // F and D advance too
  logic flush;        // instruction in M takes an exception

  logic [31:0] sr;
  logic        sr_kuc, sr_bev;
  assign sr_kuc = sr[1];
  assign sr_bev = sr[22];

  // ---------------------------------------------------------------- stage regs

  // *_fts: the fetch translation matched more than one TLB entry (SR.TS)
  logic        d_valid, d_bd, d_fexc, d_frefill, d_fts;
  logic        d_cpend;       // instruction word comes from the I-cache
  exc_e        d_fcode;
  logic [31:0] d_pc, d_instr, d_instr_r;
  logic [31:2] d_pa;

  logic        e_valid, e_bd, e_fexc, e_frefill, e_fts, e_dexc;
  exc_e        e_fcode, e_dcode;
  logic [31:0] e_pc, e_instr, e_rs_v, e_rt_v;
  ctrl_t       e_ctrl;

  // Exceptions known before M travel with the instruction:
  //   m_fexc  fetch (AdEL alignment, TLBL, IBE), BadVAddr = PC
  //   m_xexc  decode/execute (RI, Sys, Bp, Ov, AdE alignment)
  logic        m_valid, m_bd, m_irq, m_fexc, m_frefill, m_fts, m_xexc, m_xbadva;
  exc_e        m_fcode, m_xcode;
  logic [31:0] m_pc, m_instr, m_res, m_ea, m_rt_v;
  ls_e         m_ls;
  md_e         m_md;
  c0_e         m_c0;
  logic        m_late, m_cop, m_cp1, m_rd_we, m_xlat;
  logic [1:0]  m_cz;
  logic [4:0]  m_rd;

  logic        w_we, w_lwc1;
  logic [4:0]  w_rd;
  logic [31:0] w_data;

  // ---------------------------------------------------------------- fetch

  logic [31:0] pc;            // next sequential fetch address
  logic [31:0] f_addr, vec;
  logic        e_redirect;
  logic [31:0] e_target;
  logic        br_pend;       // branch target still to fetch: D held when the branch left E
  logic [31:0] br_tgt;
  logic        f_adel, f_xok, f_xexc, f_ready, f_cached;
  logic        f_have, f_berr, f_flt, f_uk;
  logic [31:0] f_data;
  logic [31:2] f_pa;
  logic        exc_refill;
  logic        d_hold;
  logic        m_wait_x;
  logic        restart_pend;  // refetch behind M: MTC0 SR swaps the caches, or m_xlat
  logic [31:0] restart_pc;

  // per candidate: [0] f_alt, [1] e_target
  logic [1:0]       c_thit, c_tmiss, c_tn, c_tv, c_tmulti, c_peq, c_req;
  logic [1:0][19:0] c_tpfn, c_vpn;
  logic [1:0]       c_adel, c_mapped, c_xok, c_xexc, c_cached, c_have, c_ready;
  logic [1:0][31:2] c_pa;
  logic [31:0]      f_alt;
  logic             f_sel, f_got, f_tmulti, f_thit, f_kill;
  logic [31:2]      f_tag;
  // Justification: (reg-b) the exception vector, fetched the cycle after
  logic             exc_go;
  logic [31:0]      exc_vec;

  always_comb begin
    unique case ({exc_refill, sr_bev})
      2'b00:   vec = VEC_GEN;
      2'b01:   vec = VEC_GEN_BEV;
      2'b10:   vec = VEC_UTLB;
      default: vec = VEC_UTLB_BEV;
    endcase
  end

  always_ff @(posedge clk) if (en) begin
    if (!rst_n)   exc_go <= 1'b0;
    else if (adv) exc_go <= flush;
  end

  always_ff @(posedge clk) if (en) begin
    if (adv && flush) exc_vec <= vec;
  end

  // an exception in M squashes this fetch; the vector follows
  assign f_kill = flush;

  always_comb begin
    if (restart_pend)  f_alt = restart_pc;
    else if (exc_go)   f_alt = exc_vec;
    else if (br_pend)  f_alt = br_tgt;
    else               f_alt = pc;
  end

  assign f_sel  = e_redirect && !restart_pend;
  assign f_addr = f_sel ? e_target : f_alt;

  // kuseg and kseg2 are mapped; user access to kernel space is checked in M
  logic [1:0][31:0] c_va;
  assign c_va = {e_target, f_alt};

  always_comb begin
    for (int c = 0; c < 2; c++) begin
      c_vpn[c]    = c_va[c][31:12];
      c_adel[c]   = c_va[c][1:0] != 2'b00;
      c_mapped[c] = !c_va[c][31] || c_va[c][31:30] == 2'b11;
      c_req[c]    = !c_adel[c] && c_mapped[c];
    end
  end

  always_comb begin
    for (int c = 0; c < 2; c++) begin
      c_xok[c]    = !c_mapped[c] || (c_thit[c] && c_tv[c]);
      c_xexc[c]   = c_mapped[c] && (c_thit[c] ? !c_tv[c] : c_tmiss[c]);
      c_pa[c]     = c_mapped[c] ? {c_tpfn[c], c_va[c][11:2]} : {3'b000, c_va[c][28:2]};
      c_cached[c] = c_mapped[c] ? !c_tn[c] : c_va[c][31:29] == 3'b100;
      c_have[c]   = f_got && (!f_flt || c_va[c][31]) && f_tag[11:2] == c_va[c][11:2] &&
                    (c_mapped[c] ? c_peq[c] : f_tag[31:12] == {3'b000, c_va[c][28:12]});
      c_ready[c]  = c_adel[c] || c_xexc[c] || (c_xok[c] && (c_cached[c] || c_have[c]));
    end
  end

  assign f_adel   = c_adel[f_sel];
  assign f_xok    = c_xok[f_sel];
  assign f_xexc   = c_xexc[f_sel];
  assign f_pa     = c_pa[f_sel];
  assign f_cached = c_cached[f_sel];
  assign f_have   = c_have[f_sel];
  assign f_ready  = c_ready[f_sel];
  assign f_thit   = c_thit[f_sel];
  assign f_tmulti = c_tmulti[f_sel];

  always_ff @(posedge clk) if (en) begin
    if (!rst_n)     pc <= VEC_RESET;
    else if (f_adv) pc <= f_addr + 32'd4;
  end

  always_ff @(posedge clk) if (en) begin
    if (!rst_n)                 br_pend <= 1'b0;
    else if (f_adv)             br_pend <= 1'b0;
    else if (adv && e_redirect && !restart_pend) br_pend <= 1'b1;
  end

  always_ff @(posedge clk) if (en) begin
    if (adv && e_redirect) br_tgt <= e_target;
  end

  // ---------------------------------------------------------------- F -> D

  ctrl_t       d_ctrl;
  logic        d_dexc;
  exc_e        d_dcode;

  always_ff @(posedge clk) if (en) begin
    if (!rst_n) begin
      d_valid <= 1'b0;
      d_cpend <= 1'b0;
    end else if (f_adv) begin
      d_valid   <= !f_kill;
      d_pc      <= f_addr;
      d_pa      <= f_pa;
      d_cpend   <= !f_adel && !f_xexc && f_cached && !f_uk;
      d_fexc    <= f_adel || f_xexc || f_uk || (!f_cached && f_berr);
      d_instr_r <= (f_adel || f_xexc || f_uk || f_berr) ? 32'd0 : f_data;
      d_fcode   <= (f_adel || f_uk) ? EXC_ADEL : f_xexc ? EXC_TLBL : EXC_IBE;
      d_frefill <= !f_adel && f_xexc && !f_thit && !f_addr[31];
      d_fts     <= f_thit && f_tmulti;
      d_bd      <= !flush && !restart_pend && d_valid && (d_ctrl.br != BR_NONE);
    end else if (d_cpend && r_have) begin
      d_cpend   <= 1'b0;
      d_fexc    <= r_berr;
      d_instr_r <= r_berr ? 32'd0 : r_data;
    end
  end

  // ---------------------------------------------------------------- I-cache

  // Justification: (reg-a) the physical color of the last fetch, the
  // predicted color of a mapped one (kseg0 and kseg1 have their own).
  logic [16:12] i_col;
  logic [31:2]  f_ridx;
  always_ff @(posedge clk) if (en) begin
    if (!rst_n)     i_col <= '0;
    else if (f_adv) i_col <= f_pa[16:12];
  end
  assign f_ridx = {f_addr[31:17], f_addr[31:30] == 2'b10 ? f_addr[16:12] : i_col, f_addr[11:2]};

  logic        i_ok, i_hit, d_iok;
  logic [31:0] i_data;
  logic        r_req, r_have, r_berr;
  logic [31:0] r_data;

  // a refill writes the line before it ends; a bus error must still win
  assign d_iok   = !d_cpend || (i_hit && !(r_have && r_berr));
  assign d_instr = d_cpend ? i_data : d_instr_r;
  assign r_req   = d_valid && d_cpend && i_ok && !i_hit && !flush && !restart_pend;

  // ---------------------------------------------------------------- decode

  r3000_decode #(.FPU(FPU)) u_dec (
    .op       (d_instr[31:26]),
    .rs       (d_instr[25:21]),
    .rt       (d_instr[20:16]),
    .rd       (d_instr[15:11]),
    .fn       (d_instr[5:0]),
    .ctrl     (d_ctrl),
    .exc      (d_dexc),
    .exc_code (d_dcode)
  );

  logic [31:0] rf_a, rf_b;

  r3000_regfile #(.FWD(LUTRAM_FWD)) u_rf (
    .clk     (clk),
    .en      (en),
    .we      (adv && w_we),
    .waddr   (w_rd),
    .wdata   (w_data),
    .raddr_a (d_instr[25:21]),
    .rdata_a (rf_a),
    .raddr_b (d_instr[20:16]),
    .rdata_b (rf_b)
  );

  // A COP1 instruction waits in D while an MTC0 SR ahead of it can still
  // change CU1, so the FPU and the commit-time check agree.
  logic sr_wr_ahead;
  assign sr_wr_ahead = (e_valid && e_ctrl.c0 == C0_MTC0 && e_instr[15:11] == 5'd12) ||
                       (m_valid && m_c0 == C0_MTC0 && m_instr[15:11] == 5'd12);

  // A fetch from kernel space in user mode is an address error with no bus
  // cycle (m_fku raises it in M). The fetch is user mode when SR.KUc is,
  // or SR.KUp with one RFE ahead of it in D/E/M. While D is still being
  // read from the I-cache, a kernel-space fetch that may be user mode waits
  // (f_kwait). With an MTC0 SR or two RFEs ahead, the mode is not known
  // here and the fetch goes ahead. So does the refetch behind m_xlat,
  // ahead of any RFE in D or E.
  logic       rfe_d, rfe_e, rfe_m, f_ku_ok, f_ku, f_kwait;
  assign rfe_d   = d_valid && d_ctrl.c0 == C0_RFE;
  assign rfe_e   = e_valid && e_ctrl.c0 == C0_RFE;
  assign rfe_m   = m_valid && m_c0 == C0_RFE;
  assign f_ku_ok = !(d_valid && !d_iok) && !sr_wr_ahead && !(m_valid && m_xlat) &&
                   !(d_valid && d_ctrl.c0 == C0_MTC0 && d_instr[15:11] == 5'd12) &&
                   !(rfe_d && rfe_e) && !(rfe_d && rfe_m) && !(rfe_e && rfe_m);
  assign f_ku    = (rfe_d || rfe_e || rfe_m) ? sr[3] : sr_kuc;
  assign f_uk    = f_ku_ok && f_ku && f_addr[31];
  assign f_kwait = d_valid && !d_iok && f_addr[31] && (sr_kuc || sr[3]);

  assign cp1_d_valid = d_valid && d_iok && d_ctrl.cp1 && sr[29] && !sr_wr_ahead;
  assign cp1_d_instr = d_instr;
  // d_hold acts only with adv, which a D instruction still waiting for the
  // I-cache (!d_iok) blocks unless flush or restart_pend already decide;
  // so cp1_d_valid's d_iok and CU1 terms reduce to sr[29] here.
  assign d_hold      = !flush && d_valid && d_ctrl.cp1 && (sr_wr_ahead || (sr[29] && cp1_d_busy));

  // An instruction held in D in the delay slot of a load or MFCz must still
  // read the old register, as if the whole pipeline had stalled. The load
  // writes the register file on the third advance after D was loaded; the
  // value read on the second advance is the old one.
  // Justification: (reg-a) delay-slot register and its old values
  logic        d_sh_v, e_sh_v;
  logic [4:0]  d_sh_r, e_sh_r;
  logic [1:0]  d_sh_n;            // advances with D held, saturating
  logic [31:0] d_sh_a, d_sh_b, d_rs_v, d_rt_v;

  always_ff @(posedge clk) if (en) begin
    if (f_adv) begin
      d_sh_v <= d_valid && d_ctrl.late && d_ctrl.rd_we;
      d_sh_r <= d_ctrl.rd;
      d_sh_n <= 2'd0;
    end else if (adv && d_sh_n != 2'd3) begin
      d_sh_n <= d_sh_n + 2'd1;
    end
  end

  always_ff @(posedge clk) if (en) begin
    if (adv && !f_adv && d_sh_n == 2'd1) begin
      d_sh_a <= rf_a;
      d_sh_b <= rf_b;
    end
  end

  assign d_rs_v = (d_sh_v && d_sh_n[1] && d_instr[25:21] == d_sh_r) ? d_sh_a : rf_a;
  assign d_rt_v = (d_sh_v && d_sh_n[1] && d_instr[20:16] == d_sh_r) ? d_sh_b : rf_b;

  always_ff @(posedge clk) if (en) begin
    if (!rst_n) begin
      e_valid <= 1'b0;
    end else if (adv) begin
      e_valid   <= d_valid && !flush && !d_hold && !restart_pend;
      e_pc      <= d_pc;
      e_instr   <= d_instr;
      e_ctrl    <= d_ctrl;
      e_rs_v    <= d_rs_v;
      e_rt_v    <= d_rt_v;
      e_sh_v    <= d_sh_v && d_sh_n != 2'd0;
      e_sh_r    <= d_sh_r;
      e_bd      <= d_bd;
      e_fexc    <= d_fexc;
      e_fcode   <= d_fcode;
      e_frefill <= d_frefill;
      e_fts     <= d_fts;
      e_dexc    <= d_dexc;
      e_dcode   <= d_dcode;
    end
  end

  // ---------------------------------------------------------------- execute

  logic        m_fwd;       // M result is ready for forwarding
  logic [31:0] e_rs, e_rt;

  assign m_fwd = m_valid && m_rd_we && !m_late;

  function automatic logic [31:0] fwd(input logic [4:0] r, input logic [31:0] v,
                                      input logic mf, input logic [4:0] mr, input logic [31:0] mv,
                                      input logic wf, input logic [4:0] wr, input logic [31:0] wv);
    if (r == 5'd0)            return 32'd0;
    else if (mf && mr == r)   return mv;
    else if (wf && wr == r)   return wv;
    else                      return v;
  endfunction

  // a held delay-slot instruction already has the old value
  logic e_wfwd;
  assign e_wfwd = w_we && !(e_sh_v && w_rd == e_sh_r);
  assign e_rs = fwd(e_instr[25:21], e_rs_v, m_fwd, m_rd, m_res, e_wfwd, w_rd, w_data);
  assign e_rt = fwd(e_instr[20:16], e_rt_v, m_fwd, m_rd, m_res, e_wfwd, w_rd, w_data);

  logic [31:0] e_imm, e_b, e_alu, e_sh, e_res, e_ea;
  logic        e_ovf, e_taken, e_cpcond, m_cpcond0;
  logic [31:0] hi, lo, e_hi, e_lo;
  logic        md_busy, md_done, md_start;
  logic        irq_next, kuc_next;

  assign e_imm    = e_ctrl.imm_zext ? {16'd0, e_instr[15:0]} : {{16{e_instr[15]}}, e_instr[15:0]};
  assign e_b      = e_ctrl.b_imm ? e_imm : e_rt;
  assign e_ea     = e_rs + {{16{e_instr[15]}}, e_instr[15:0]};
  // a store in M has not reached the buffer yet
  assign e_cpcond = e_instr[26] ? cp1_cond : cpcond0 && !(m_valid && m_store);

  r3000_alu u_alu (
    .op     (e_ctrl.alu),
    .a      (e_rs),
    .b      (e_b),
    .y      (e_alu),
    .ovf    (e_ovf),
    .br     (e_ctrl.br),
    .ra     (e_rs),
    .rb     (e_rt),
    .cpcond (e_cpcond),
    .taken  (e_taken)
  );

  r3000_shift u_sh (
    .op  (e_ctrl.sh),
    .val (e_rt),
    .sa  (e_ctrl.sh_var ? e_rs[4:0] : e_instr[10:6]),
    .y   (e_sh)
  );

  // MTHI/MTLO in M has not committed yet
  assign e_hi = (m_valid && !flush && m_md == MD_MTHI) ? m_rt_v : hi;
  assign e_lo = (m_valid && !flush && m_md == MD_MTLO) ? m_rt_v : lo;

  always_comb begin
    unique case (e_ctrl.res)
      RES_SHIFT: e_res = e_sh;
      RES_LINK:  e_res = e_pc + 32'd8;
      RES_HI:    e_res = e_hi;
      RES_LO:    e_res = e_lo;
      default:   e_res = e_ctrl.cp1 ? cp1_e_rdata : e_alu;
    endcase
  end

  always_comb begin
    unique case (e_ctrl.br)
      BR_J:    e_target = {e_pc[31:28], e_instr[25:0], 2'b00};
      BR_JR:   e_target = e_rs;
      default: e_target = e_pc + 32'd4 + {{14{e_instr[15]}}, e_instr[15:0], 2'b00};
    endcase
  end

  logic e_pre, e_irq, e_go;
  assign e_pre      = e_fexc || e_dexc;
  assign e_redirect = e_valid && !e_pre && e_taken;
  assign e_irq      = e_valid && irq_next;
  // The E instruction will execute in M unless something not yet visible stops it
  assign e_go       = adv && e_valid && !e_pre && !flush && !restart_pend && !e_irq &&
                      !(kuc_next && e_pc[31]);

  logic e_st, e_ade;
  assign e_st  = ls_is_store(e_ctrl.ls);
  assign e_ade = ls_misaligned(e_ctrl.ls, e_ea[1:0]);

  assign md_start    = e_go && (e_ctrl.md == MD_MULT || e_ctrl.md == MD_MULTU || e_ctrl.md == MD_DIV || e_ctrl.md == MD_DIVU);
  assign cp1_adv     = adv;
  assign cp1_e_start = adv && cp1_d_valid && !cp1_d_stall && !flush && !restart_pend;
  assign cp1_e_instr = d_instr;
  assign cp1_e_rt    = e_rt;

  // MFHI/MFLO wait for a running multiply or divide
  logic e_hilo_wait;
  assign e_hilo_wait = e_valid && md_busy && (e_ctrl.res == RES_HI || e_ctrl.res == RES_LO);

  always_ff @(posedge clk) if (en) begin
    if (!rst_n) begin
      m_valid <= 1'b0;
    end else if (adv) begin
      m_valid   <= e_valid && !flush && !restart_pend;
      m_irq     <= e_irq;
      m_pc      <= e_pc;
      m_instr   <= e_instr;
      m_cpcond0 <= e_cpcond;
      m_ls      <= e_ctrl.ls;
      m_md      <= e_ctrl.md;
      m_c0      <= e_ctrl.c0;
      m_xlat    <= e_ctrl.c0 == C0_TLBWI || e_ctrl.c0 == C0_TLBWR || e_ctrl.c0 == C0_TLBR ||
                   (e_ctrl.c0 == C0_MTC0 && e_instr[15:11] == 5'd10);
      m_late    <= e_ctrl.late;
      m_cop     <= e_ctrl.cop;
      m_cz      <= e_ctrl.cz;
      m_cp1     <= e_ctrl.cp1;
      m_rd_we   <= e_ctrl.rd_we;
      m_rd      <= e_ctrl.rd;
      m_res     <= e_res;
      m_ea      <= e_ea;
      m_rt_v    <= (e_ctrl.md == MD_MTHI || e_ctrl.md == MD_MTLO) ? e_rs :
                   (e_ctrl.ls == LS_SWC1) ? cp1_e_rdata : e_rt;
      m_bd      <= e_bd;
      m_fexc    <= e_fexc;
      m_fcode   <= e_fcode;
      m_frefill <= e_frefill;
      m_fts     <= e_fts;
      m_xexc    <= e_dexc || (e_ctrl.ovf && e_ovf) || e_ade;
      m_xcode   <= e_dexc ? e_dcode : (e_ctrl.ovf && e_ovf) ? EXC_OV : e_st ? EXC_ADES : EXC_ADEL;
      m_xbadva  <= !e_dexc && !(e_ctrl.ovf && e_ovf);
    end
  end

  // ---------------------------------------------------------------- memory

  logic        m_fku, m_cpu, m_ldst, m_store, m_dku, m_pre, m_try, m_mapped;
  logic        m_xok, m_texc, m_need, m_st_go, m_have, m_berr, m_dbe, m_fpirq, m_int;
  logic        m_iso, m_load, m_full, m_cacheable, m_cwait;
  logic        dc_ok, dc_hit, dc_we, dc_wvalid, refilling, cw_i, cw_d;
  logic [31:2] cw_addr;
  logic [31:0] cw_data;
  logic [31:0] dc_data, dc_wdata, m_bdata, m_merge, m_bmask;
  logic        m_tlbop, m_opwait, m_cop_ok;
  exc_e        m_tcode;
  logic [31:0] m_data, m_ld_val, m_rt_cur, cp0_rdata, m_wdata, m_st;
  logic [31:2] m_pa;
  logic [3:0]  m_be;

  logic        d_thit, d_tmiss, d_tn, d_td, d_tv, d_tmulti;
  logic [19:0] d_tpfn;
  logic        op_done;

  always_comb begin
    unique case (m_cz)
      2'd0:    m_cop_ok = !sr_kuc || sr[28];
      2'd1:    m_cop_ok = sr[29];
      2'd2:    m_cop_ok = sr[30];
      default: m_cop_ok = sr[31];
    endcase
  end

  // Isolated (SR.IsC) loads and stores use the D-cache only, untranslated.
  assign m_iso    = sr[16];
  assign m_fku    = sr_kuc && m_pc[31];
  assign m_cpu    = m_cop && !m_cop_ok;
  assign m_ldst   = m_ls != LS_NONE;
  assign m_store  = ls_is_store(m_ls);
  assign m_load   = ls_is_load(m_ls);
  assign m_full   = m_ls == LS_SW || m_ls == LS_SWC1;
  assign m_dku    = m_ldst && sr_kuc && m_ea[31] && !m_iso;
  assign m_pre    = m_fexc || m_fku || m_cpu || m_xexc || m_dku;
  // FP exception on an FP instruction held in M
  assign m_fpirq  = m_cp1 && !m_ldst && fpu_int && sr[10 + FPU_INT] && sr[0];
  assign m_int    = m_irq || m_fpirq;
  assign m_try    = m_valid && !m_int && !m_pre && m_ldst;
  assign m_mapped = (!m_ea[31] || m_ea[31:30] == 2'b11) && !m_iso;
  assign m_xok    = !m_mapped || (d_thit && d_tv && !(m_store && !d_td));
  assign m_texc   = m_try && m_mapped && (d_thit ? (!d_tv || (m_store && !d_td)) : d_tmiss);
  assign m_tcode  = (d_thit && d_tv) ? EXC_MOD : m_store ? EXC_TLBS : EXC_TLBL;
  assign m_wait_x = m_try && m_mapped && !d_thit && !d_tmiss;
  assign m_cacheable = m_iso || (m_mapped ? !d_tn : m_ea[31:29] == 3'b100);
  // the line is needed by loads and partial stores
  assign m_cwait  = m_try && m_xok && m_cacheable && (m_load || !m_full) && !dc_ok;
  assign m_need   = m_try && m_xok && !m_iso && !m_store &&
                    (!m_cacheable || (dc_ok && !dc_hit) || m_have);
  assign m_st_go  = m_try && m_xok && !m_iso && m_store;
  assign m_dbe    = m_need && m_have && m_berr;
  assign m_pa     = m_mapped ? {d_tpfn, m_ea[11:2]} : {3'b000, m_ea[28:2]};

  // Justification: (reg-a) D-cache color prediction per base register:
  // physical XOR virtual color of the last translated access through it.
  // The table is read with E's rs field, beside the address adder, so
  // only an XOR on the adder's color bits reaches the cache index.
  logic [16:12] e_col;
  logic [31:2]  e_ridx;
  ce_lutram #(.AW(5), .W(5), .R(1), .B(1), .FWD(LUTRAM_FWD)) u_d_col (
    .clk, .en, .we(adv && m_try && m_xok), .waddr(m_instr[25:21]), .wdata(m_pa[16:12] ^ m_ea[16:12]),
    .raddr(e_instr[25:21]), .q(e_col));
  assign e_ridx = {e_ea[31:17], e_ea[16:12] ^ e_col, e_ea[11:2]};

  // A cached partial store reads the cache word, then writes it merged:
  // two cycles, hit or miss (R3000). Invalidating ones take one (R2000).
  logic m_pws, m_pread;
  assign m_pws = m_st_go && m_cacheable && !m_full && !cfg_pws_inval;

  always_ff @(posedge clk) if (en) begin
    if (!rst_n || adv)               m_pread <= 1'b0;
    else if (ce && m_pws && dc_ok)   m_pread <= 1'b1;
  end

  logic        wb_push, wb_full, wr_req, wr_ack, wb_mhit, wb_rhit;
  logic [31:2] wr_addr, wb_mmask, wb_rmask;
  logic [3:0]  wr_be;
  logic [31:0] wr_data;

  assign wb_push = commit && m_st_go;

  r3000_wbuf #(.DEPTH(WB_DEPTH), .FWD(LUTRAM_FWD)) u_wbuf (
    .clk       (clk),
    .en        (en),
    .rst_n     (rst_n),
    .depth     (cfg_wb_depth),
    .push      (wb_push),
    .push_addr (m_pa),
    .push_be   (m_be),
    .push_data (m_st),
    .full      (wb_full),
    .empty     (wb_empty),
    .m_addr    (m_pa),
    .m_mask    (wb_mmask),
    .m_hit     (wb_mhit),
    .r_addr    (d_pa),
    .r_mask    (wb_rmask),
    .r_hit     (wb_rhit),
    .wr_req    (wr_req),
    .wr_addr   (wr_addr),
    .wr_be     (wr_be),
    .wr_data   (wr_data),
    .wr_ack    (wr_ack),
    .wr_berr   (bus_berr),
    .berr      (wb_berr)
  );

  r3000_caches #(
    .ICB    (ICACHE_BITS),
    .DCB    (DCACHE_BITS),
    .ICBMIN (ICACHE_MIN_BITS),
    .DCBMIN (DCACHE_MIN_BITS)
  ) u_caches (
    .clk      (clk),
    .en       (en),
    .icb      (cfg_icache_bits),
    .dcb      (cfg_dcache_bits),
    .swap_rd  ((mtc0_pend && m_instr[15:11] == 5'd12) ? m_rt_v[17] : sr[17]),
    .swap_wr  (sr[17]),
    .i_raddr  (f_adv ? f_ridx : d_pa),
    .i_pa     (d_pa),
    .i_ok     (i_ok),
    .i_hit    (i_hit),
    .i_data   (i_data),
    .i_we     (cw_i),
    .i_waddr  (cw_addr),
    .i_wdata  (cw_data),
    .d_raddr  (adv ? e_ridx : m_pa),
    .d_pa     (m_pa),
    .d_ok     (dc_ok),
    .d_hit    (dc_hit),
    .d_data   (dc_data),
    .d_we     (dc_we || cw_d),
    .d_waddr  (cw_d ? cw_addr : m_pa),
    .d_wvalid (cw_d || dc_wvalid),
    .d_wdata  (cw_d ? cw_data : dc_wdata)
  );
  assign flush    = m_valid && (m_int || m_pre || m_texc || m_dbe);
  assign m_data   = m_have ? m_bdata : dc_data;

  // D-cache writes, at commit: word store; partial store merged on a hit,
  // or with cfg_pws_inval written invalid, hit or miss; isolated partial
  // store invalidates and keeps the data. Refills are written by the BIU
  // while the pipeline waits.
  always_comb begin
    m_bmask = 32'd0;
    for (int i = 0; i < 4; i++) if (m_be[i]) m_bmask[8*i +: 8] = 8'hFF;
  end
  assign m_merge   = (dc_data & ~m_bmask) | (m_st & m_bmask);
  assign dc_we     = commit && m_cacheable && m_store && (m_full || m_iso || dc_hit || cfg_pws_inval);
  assign dc_wvalid = !((m_iso || cfg_pws_inval) && m_store && !m_full);
  assign dc_wdata  = m_full ? m_st : m_iso ? dc_data : m_merge;

  assign m_tlbop  = m_valid && !m_int && !m_pre && (m_c0 == C0_TLBP || m_c0 == C0_TLBR);
  assign m_opwait = m_tlbop && !op_done;

  // LWL/LWR merge with a load still in W
  assign m_rt_cur = (w_we && w_rd == m_instr[20:16]) ? w_data : m_rt_v;

  r3000_mem #(.BIG_ENDIAN(BIG_ENDIAN)) u_mem (
    .ls      (m_ls),
    .ea      (m_ea[1:0]),
    .st_val  (m_rt_v),
    .st_data (m_st),
    .be      (m_be),
    .ld_word (m_data),
    .ld_rt   (m_rt_cur),
    .ld_val  (m_ld_val)
  );

  always_comb begin
    if (ls_is_load(m_ls))       m_wdata = m_ld_val;
    else if (m_c0 == C0_MFC0)   m_wdata = cp0_rdata;
    else                        m_wdata = m_res;
  end

  r3000_biu #(.IREFILL(IREFILL), .DREFILL(DREFILL)) u_biu (
    .clk        (clk),
    .en         (en),
    .rst_n      (rst_n),
    .refill1    (cfg_refill1),
    .f_adv      (f_adv),
    .m_adv      (adv),
    .f_req      (!f_adel && f_xok && !f_cached && !m_wait_x && !f_kill && !f_uk && !f_kwait),
    .f_fault    (!f_adel && f_xok && !f_cached && !f_kill && f_uk),
    .f_addr     (f_pa),
    .f_have     (f_have),
    .f_got      (f_got),
    .f_tag      (f_tag),
    .f_data     (f_data),
    .f_berr     (f_berr),
    .f_flt      (f_flt),
    .r_req      (r_req),
    .r_addr     (d_pa),
    .r_have     (r_have),
    .r_data     (r_data),
    .r_berr     (r_berr),
    .m_req      (m_need),
    .m_cached   (m_cacheable),
    .m_addr     (m_pa),
    .m_be       (m_be),
    .m_have     (m_have),
    .m_data     (m_bdata),
    .m_berr     (m_berr),
    .wb_order   (cfg_wb_order),
    .wb_push    (wb_push),
    .wb_mmask   (wb_mmask),
    .wb_rmask   (wb_rmask),
    .wb_mhit    (wb_mhit),
    .wb_rhit    (wb_rhit),
    .wr_req     (wr_req),
    .wr_addr    (wr_addr),
    .wr_be      (wr_be),
    .wr_data    (wr_data),
    .wr_ack     (wr_ack),
    .refilling  (refilling),
    .cw_i       (cw_i),
    .cw_d       (cw_d),
    .cw_addr    (cw_addr),
    .cw_data    (cw_data),
    .bus_req    (bus_req),
    .bus_we     (bus_we),
    .bus_paddr  (bus_paddr),
    .bus_be     (bus_be),
    .bus_wdata  (bus_wdata),
    .bus_burst  (bus_burst),
    .bus_ifetch (bus_ifetch),
    .bus_cached (bus_cached),
    .bus_ack    (bus_ack),
    .bus_last   (bus_last),
    .bus_rdata  (bus_rdata),
    .bus_berr   (bus_berr)
  );

  assign adv   = ce && (f_ready || f_kill) && (!d_valid || d_iok || flush || restart_pend) &&
                 (!m_need || m_have) && !(m_st_go && wb_full) && !m_cwait && !(m_pws && !m_pread) &&
                 !m_wait_x && !m_opwait &&
                 !e_hilo_wait && !(cp1_m_hold && !flush) && !refilling;
  assign f_adv = adv && (!d_hold || restart_pend);

  // ---------------------------------------------------------------- commit

  logic commit;
  assign commit = adv && m_valid && !flush;

  // exception cause, highest priority first
  exc_e        exc_code;
  logic [1:0]  exc_ce;
  logic        exc_badva_we, exc_tlb;
  logic [31:0] exc_badva;

  always_comb begin
    exc_code     = EXC_DBE;
    exc_ce       = 2'd0;
    exc_badva_we = 1'b0;
    exc_tlb      = 1'b0;
    exc_refill   = 1'b0;
    exc_badva    = m_ea;
    if (m_int) begin
      exc_code = EXC_INT;
    end else if (m_fku) begin
      exc_code     = EXC_ADEL;
      exc_badva_we = 1'b1;
      exc_badva    = m_pc;
    end else if (m_fexc) begin
      exc_code     = m_fcode;
      exc_badva_we = m_fcode != EXC_IBE;
      exc_tlb      = m_fcode == EXC_TLBL;
      exc_refill   = m_frefill;
      exc_badva    = m_pc;
    end else if (m_cpu) begin
      exc_code = EXC_CPU;
      exc_ce   = m_cz;
    end else if (m_xexc) begin
      exc_code     = m_xcode;
      exc_badva_we = m_xbadva;
    end else if (m_dku) begin
      exc_code     = m_store ? EXC_ADES : EXC_ADEL;
      exc_badva_we = 1'b1;
    end else if (m_texc) begin
      exc_code     = m_tcode;
      exc_badva_we = 1'b1;
      exc_tlb      = 1'b1;
      exc_refill   = !d_thit && !m_ea[31];
    end
  end

  logic [31:0] cause, epc, badvaddr, entryhi, entrylo, index, ctx;
  logic [5:0]  random;
  logic        mtc0_pend, rfe_pend;
  logic        probe_miss, probe_multi, ts_set;
  logic [5:0]  probe_idx;
  logic [31:0] tlb_rd_hi, tlb_rd_lo;
  logic        tlb_we, utlb_flush;

  // A CP0 operation can only be stopped by Int or a pre-M exception, so
  // these stay off the TLB and cache compares.
  assign mtc0_pend = m_valid && !m_irq && !m_pre && m_c0 == C0_MTC0;
  assign rfe_pend  = m_valid && !m_irq && !m_pre && m_c0 == C0_RFE;
  // TLB shutdown on a multiple match, by this instruction's own accesses only
  assign ts_set    = adv && m_valid && !m_int &&
                     ((m_fts && !m_fku) || (m_try && m_mapped && d_thit && d_tmulti) ||
                      (!flush && m_c0 == C0_TLBP && probe_multi));
  // m_xlat: M writes the TLB or EntryHi. The fetch in F was translated before
  // that takes effect. It may be the third instruction behind it (tlbwr;
  // jr k1; rfe), which must see the new entry or address space.
  assign restart_pend = (mtc0_pend && m_instr[15:11] == 5'd12 && m_rt_v[17] != sr[17]) ||
                        (m_valid && !m_irq && !m_pre && m_xlat);
  assign restart_pc   = e_valid ? e_pc : d_valid ? d_pc : br_pend ? br_tgt : pc;
  assign kuc_next  = rfe_pend ? sr[3] : (mtc0_pend && m_instr[15:11] == 5'd12) ? m_rt_v[1] : sr_kuc;

  r3000_cp0 u_cp0 (
    .clk          (clk),
    .en           (en),
    .rst_n        (rst_n),
    .ce           (ce),
    .cfg_prid     (cfg_prid),
    .int_req      (int_req | (6'(fpu_int) << FPU_INT)),
    .exc          (adv && flush),
    .exc_code     (exc_code),
    .exc_ce       (exc_ce),
    .exc_bd       (m_bd),
    .exc_epc      (m_bd ? m_pc - 32'd4 : m_pc),
    .exc_badva_we (exc_badva_we),
    .exc_tlb      (exc_tlb),
    .exc_badva    (exc_badva),
    .mtc0         (commit && m_c0 == C0_MTC0),
    .rfe          (commit && m_c0 == C0_RFE),
    .reg_w        (m_instr[15:11]),
    .wdata        (m_rt_v),
    .tlbr         (commit && m_c0 == C0_TLBR),
    .tlbr_hi      (tlb_rd_hi[31:6]),
    .tlbr_lo      (tlb_rd_lo[31:8]),
    .tlbp         (commit && m_c0 == C0_TLBP),
    .tlbp_miss    (probe_miss),
    .tlbp_idx     (probe_idx),
    .ts_set       (ts_set),
    .cm_we        (commit && m_iso && m_load),
    .cm_miss      (!dc_hit),
    .mtc0_pend    (mtc0_pend),
    .rfe_pend     (rfe_pend),
    .reg_r        (m_instr[15:11]),
    .rdata        (cp0_rdata),
    .irq_next     (irq_next),
    .sr           (sr),
    .cause        (cause),
    .epc          (epc),
    .badvaddr     (badvaddr),
    .entryhi      (entryhi),
    .entrylo      (entrylo),
    .index        (index),
    .ctx          (ctx),
    .random       (random)
  );

  assign tlb_we     = commit && (m_c0 == C0_TLBWI || m_c0 == C0_TLBWR);
  assign utlb_flush = tlb_we || (commit && (m_c0 == C0_TLBR ||
                      (m_c0 == C0_MTC0 && m_instr[15:11] == 5'd10)));

  r3000_mmu u_mmu (
    .clk        (clk),
    .en         (en),
    .rst_n      (rst_n),
    .asid       (entryhi[11:6]),
    .f_req      (c_req),
    .f_vpn      (c_vpn),
    .f_sel      (f_sel),
    .f_look     (!f_kill),
    .f_tag_pfn  (f_tag[31:12]),
    .f_hit      (c_thit),
    .f_pfn      (c_tpfn),
    .f_pfn_eq   (c_peq),
    .f_n        (c_tn),
    .f_v        (c_tv),
    .f_multi    (c_tmulti),
    .f_miss     (c_tmiss),
    .d_req      (m_try && m_mapped),
    .d_vpn      (m_ea[31:12]),
    .d_hit      (d_thit),
    .d_pfn      (d_tpfn),
    .d_n        (d_tn),
    .d_d        (d_td),
    .d_v        (d_tv),
    .d_multi    (d_tmulti),
    .d_miss     (d_tmiss),
    .clr_f      (f_adv),
    .clr_d      (adv),
    .op_probe   (m_tlbop && m_c0 == C0_TLBP),
    .op_read    (m_tlbop && m_c0 == C0_TLBR),
    .probe_vpn  (entryhi[31:12]),
    .rd_idx     (index[13:8]),
    .op_done    (op_done),
    .probe_miss (probe_miss),
    .probe_idx  (probe_idx),
    .rd_hi      (tlb_rd_hi),
    .rd_lo      (tlb_rd_lo),
    .we         (tlb_we),
    .widx       (m_c0 == C0_TLBWR ? random : index[13:8]),
    .whi        (entryhi[31:6]),
    .wlo        (entrylo[31:8]),
    .flush      (utlb_flush),
    .probe_multi(probe_multi)
  );

  r3000_muldiv u_md (
    .clk    (clk),
    .en     (en),
    .rst_n  (rst_n),
    .ce     (ce),
    .start  (md_start),
    .op     (e_ctrl.md),
    .a      (e_rs),
    .b      (e_rt),
    .mthi   (commit && m_md == MD_MTHI),
    .mtlo   (commit && m_md == MD_MTLO),
    .mt_val (m_rt_v),
    .hi     (hi),
    .lo     (lo),
    .busy   (md_busy),
    .done   (md_done)
  );

  assign cp1_m_commit = commit && m_cp1;
  assign cp1_kill     = flush || restart_pend;

  always_ff @(posedge clk) if (en) begin
    if (!rst_n) begin
      w_we   <= 1'b0;
      w_lwc1 <= 1'b0;
    end else if (adv) begin
      w_we   <= commit && m_rd_we;
      w_lwc1 <= commit && m_ls == LS_LWC1;
    end
  end

  always_ff @(posedge clk) if (en) begin
    if (adv) begin
      w_rd     <= m_rd;
      w_data   <= m_wdata;
      cp1_w_ft <= m_instr[20:16];
    end
  end

  assign cp1_w_load = adv && w_lwc1;
  assign cp1_w_data = w_data;

  // ---------------------------------------------------------------- trace

  logic tr_md;
  assign tr_md = m_md == MD_MULT || m_md == MD_MULTU || m_md == MD_DIV || m_md == MD_DIVU;

  always_ff @(posedge clk) if (en) begin
    if (!rst_n) begin
      tr_valid    <= 1'b0;
      tr_md_start <= 1'b0;
      tr_md_div   <= 1'b0;
      tr_md_done  <= 1'b0;
    end else begin
      tr_valid    <= adv && m_valid;
      tr_md_start <= md_start;
      tr_md_div   <= e_ctrl.md == MD_DIV || e_ctrl.md == MD_DIVU;
      tr_md_done  <= md_done;
    end
  end

  always_ff @(posedge clk) if (en) begin
    if (adv) begin
      tr_pc        <= m_pc;
      tr_instr     <= m_fku ? 32'd0 : m_instr;   // fetch faulted
      tr_exc       <= flush;
      tr_irq       <= flush && m_int;
      tr_fpirq     <= flush && m_fpirq && !m_irq;
      tr_exc_code  <= exc_code;
      tr_rd_we     <= commit && m_rd_we;
      tr_rd        <= m_rd;
      tr_rd_data   <= m_wdata;
      tr_hi_we     <= commit && (m_md == MD_MTHI || tr_md);
      tr_lo_we     <= commit && (m_md == MD_MTLO || tr_md);
      tr_mem_re    <= commit && ls_is_load(m_ls);
      tr_mem_we    <= commit && ls_is_store(m_ls);
      tr_mem_addr  <= {m_pa, 2'b00};
      tr_mem_wdata <= m_st;
      tr_mem_be    <= m_be;
      tr_ld_data   <= m_data;
      tr_uncached  <= !m_cacheable;
      tr_random    <= random;
      tr_cpcond0   <= m_cpcond0;
      tr_ip        <= cause[15:10];
    end
  end

  assign tr_hi       = hi;
  assign tr_lo       = lo;
  assign tr_sr       = sr;
  assign tr_cause    = cause;
  assign tr_epc      = epc;
  assign tr_badvaddr = badvaddr;
  assign tr_entryhi  = entryhi;
  assign tr_entrylo  = entrylo;
  assign tr_index    = index;
  assign tr_context  = ctx;

  logic unused;
  assign unused = ^{tlb_rd_hi[5:0], tlb_rd_lo[7:0]};

endmodule
