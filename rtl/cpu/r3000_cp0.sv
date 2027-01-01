// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer 181dfb2, rtl/cpu/r3000_cp0.sv.
// System control coprocessor: Index, Random, EntryLo, Context, BadVAddr,
// EntryHi, SR, Cause, EPC, PRId. Writes are commit events from the memory
// stage. EPC, BadVAddr and the TLB registers are undefined after reset.
`default_nettype none

module r3000_cp0
  import r3000_pkg::*;
(
  input  logic        clk,
  input  logic        en,           // clock enable for every register
  input  logic        rst_n,
  input  logic        ce,
  input  logic [15:0] cfg_prid,
  input  logic [5:0]  int_req,
  // exception commit
  input  logic        exc,
  input  exc_e        exc_code,
  input  logic [1:0]  exc_ce,
  input  logic        exc_bd,
  input  logic [31:0] exc_epc,
  input  logic        exc_badva_we,
  input  logic        exc_tlb,        // also load EntryHi.VPN and Context.BadVPN
  input  logic [31:0] exc_badva,
  // instruction commit
  input  logic        mtc0,
  input  logic        rfe,
  input  logic [4:0]  reg_w,
  input  logic [31:0] wdata,
  input  logic        tlbr,           // EntryHi/EntryLo <- TLB entry
  input  logic [31:6] tlbr_hi,
  input  logic [31:8] tlbr_lo,
  input  logic        tlbp,           // Index <- probe result
  input  logic        tlbp_miss,
  input  logic [5:0]  tlbp_idx,
  input  logic        ts_set,         // multiple TLB match
  input  logic        cm_we,          // isolated load: SR.CM <- miss
  input  logic        cm_miss,
  // the same commit, not qualified by the pipeline advancing
  input  logic        mtc0_pend,
  input  logic        rfe_pend,
  input  logic [4:0]  reg_r,
  output logic [31:0] rdata,
  output logic        irq_next,       // interrupt pending once the pending commit is done
  output logic [31:0] sr,
  output logic [31:0] cause,
  output logic [31:0] epc,
  output logic [31:0] badvaddr,
  output logic [31:0] entryhi,
  output logic [31:0] entrylo,
  output logic [31:0] index,
  output logic [31:0] ctx,
  output logic [5:0]  random
);

  // CU RE BEV CM PZ SwC IsC IM KU/IE. TS is read-only; PE is cleared by
  // writing 1 and never set (no parity), so it reads 0.
  localparam logic [31:0] SR_WMASK = 32'hF24F_FF3F;
  localparam logic [31:0] SR_RESET = 32'h0040_0000;   // BEV
  localparam int          SR_TS    = 21;
  localparam int          SR_CM    = 19;

  logic       c_bd;
  logic [1:0] c_ce;
  logic [5:0] c_iphw;
  logic [1:0] c_ipsw;
  exc_e       c_code;

  assign cause = {c_bd, 1'b0, c_ce, 12'd0, c_iphw, c_ipsw, 1'b0, c_code, 2'b00};

  // ------------------------------------------------------------ SR

  logic [31:0] sr_mtc0;
  assign sr_mtc0 = (wdata & SR_WMASK) | (sr & (32'd1 << SR_TS));

  always_ff @(posedge clk) if (en) begin
    if (!rst_n) sr <= SR_RESET;
    else begin
      if (exc)                         sr[5:0] <= {sr[3:0], 2'b00};
      else if (rfe)                    sr[3:0] <= sr[5:2];
      else if (mtc0 && reg_w == 5'd12) sr      <= sr_mtc0;
      if (ts_set)                      sr[SR_TS] <= 1'b1;
      if (cm_we)                       sr[SR_CM] <= cm_miss;
    end
  end

  // ------------------------------------------------------------ Cause

  always_ff @(posedge clk) if (en) begin
    if (!rst_n) c_iphw <= 6'd0;
    else        c_iphw <= int_req;
  end

  always_ff @(posedge clk) if (en) begin
    if (!rst_n) begin
      c_bd   <= 1'b0;
      c_ce   <= 2'd0;
      c_ipsw <= 2'd0;
      c_code <= EXC_INT;
    end else if (exc) begin
      c_bd   <= exc_bd;
      c_ce   <= exc_ce;
      c_code <= exc_code;
    end else if (mtc0 && reg_w == 5'd13) begin
      c_ipsw <= wdata[9:8];
    end
  end

  // Interrupt request as seen by the next instruction: SR and the software
  // bits after the memory-stage instruction commits.
  logic       ie_n;
  logic [7:0] im_n;
  logic [1:0] ipsw_n;

  always_comb begin
    ie_n = sr[0];
    im_n = sr[15:8];
    if (rfe_pend) ie_n = sr[2];
    else if (mtc0_pend && reg_w == 5'd12) begin
      ie_n = wdata[0];
      im_n = wdata[15:8];
    end
  end
  assign ipsw_n   = (mtc0_pend && reg_w == 5'd13) ? wdata[9:8] : c_ipsw;
  assign irq_next = ie_n && (({c_iphw, ipsw_n} & im_n) != 8'd0);

  // ------------------------------------------------------------ EPC, BadVAddr

  always_ff @(posedge clk) if (en) begin
    if (exc) epc <= exc_epc;
  end

  always_ff @(posedge clk) if (en) begin
    if (exc && exc_badva_we) badvaddr <= exc_badva;
  end

  // ------------------------------------------------------------ TLB registers

  logic [19:0] eh_vpn;
  logic [5:0]  eh_asid;
  logic [23:0] el;              // PFN N D V G
  logic        ix_p;
  logic [5:0]  ix_idx;
  logic [10:0] ctx_base;
  logic [18:0] ctx_vpn;

  assign entryhi = {eh_vpn, eh_asid, 6'd0};
  assign entrylo = {el, 8'd0};
  assign index   = {ix_p, 17'd0, ix_idx, 8'd0};
  assign ctx = {ctx_base, ctx_vpn, 2'b00};

  always_ff @(posedge clk) if (en) begin
    if (exc && exc_tlb)                    eh_vpn <= exc_badva[31:12];
    else if (tlbr)                         eh_vpn <= tlbr_hi[31:12];
    else if (mtc0 && reg_w == 5'd10)       eh_vpn <= wdata[31:12];
  end

  always_ff @(posedge clk) if (en) begin
    if (tlbr)                              eh_asid <= tlbr_hi[11:6];
    else if (mtc0 && reg_w == 5'd10)       eh_asid <= wdata[11:6];
  end

  always_ff @(posedge clk) if (en) begin
    if (tlbr)                              el <= tlbr_lo[31:8];
    else if (mtc0 && reg_w == 5'd2)        el <= wdata[31:8];
  end

  always_ff @(posedge clk) if (en) begin
    if (tlbp) begin
      ix_p   <= tlbp_miss;
      ix_idx <= tlbp_miss ? 6'd0 : tlbp_idx;
    end else if (mtc0 && reg_w == 5'd0) begin
      ix_p   <= wdata[31];
      ix_idx <= wdata[13:8];
    end
  end

  always_ff @(posedge clk) if (en) begin
    if (mtc0 && reg_w == 5'd4) ctx_base <= wdata[31:21];
  end

  always_ff @(posedge clk) if (en) begin
    if (exc && exc_tlb) ctx_vpn <= exc_badva[30:12];
  end

  // Decrements every cycle through 63..8; entries 0..7 are never chosen.
  always_ff @(posedge clk) if (en) begin
    if (!rst_n)                random <= 6'd63;
    else if (ce)               random <= (random == 6'd8) ? 6'd63 : random - 6'd1;
  end

  always_comb begin
    unique case (reg_r)
      5'd0:    rdata = index;
      5'd1:    rdata = {18'd0, random, 8'd0};
      5'd2:    rdata = entrylo;
      5'd4:    rdata = ctx;
      5'd8:    rdata = badvaddr;
      5'd10:   rdata = entryhi;
      5'd12:   rdata = sr;
      5'd13:   rdata = cause;
      5'd14:   rdata = epc;
      5'd15:   rdata = {16'd0, cfg_prid};
      default: rdata = 32'd0;
    endcase
  end

endmodule
