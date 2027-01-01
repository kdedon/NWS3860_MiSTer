// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer, rtl/cpu/r3000_r3010.sv, differs from 181dfb2 (MANIFEST).
// R3000A with the R3010 FPU on its coprocessor 1 port. FpInt drives
// Int<FPU_INT>. cfg_* are static (r3000_cpu);
// cfg_fcr0 is what CFC1 reads from FCR0.
`default_nettype none

module r3000_r3010
#(
  parameter int          ICACHE_BITS   = 16,
  parameter int          DCACHE_BITS   = 16,
  parameter int          WB_DEPTH      = 4,
  parameter int          IREFILL       = 1,
  parameter int          DREFILL       = 1,
  parameter bit          LUTRAM_FWD    = 1'b1,     // see ce_lutram
  parameter int          ICACHE_MIN_BITS = ICACHE_BITS,
  parameter int          DCACHE_MIN_BITS = DCACHE_BITS,
  parameter bit          BIG_ENDIAN    = 1'b0,
  parameter int          FPU_INT       = 5,
  parameter bit          CMP_NAN_TRAPS = 1'b1
) (
  input  logic        clk,
  input  logic        en,             // clock enable for every register
  input  logic        rst_n,          // acts only with en
  input  logic        ce,             // pipeline enable, read only with en
  input  logic [15:0] cfg_prid,
  input  logic [15:0] cfg_fcr0,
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

  logic        cp1_adv, cp1_d_valid, cp1_d_stall, cp1_d_busy, cp1_e_start, cp1_m_commit, cp1_kill;
  logic        cp1_m_hold, cp1_w_load, cp1_cond, fpu_int;
  logic [31:0] cp1_d_instr, cp1_e_instr, cp1_e_rt, cp1_e_rdata, cp1_w_data;
  logic [4:0]  cp1_w_ft;

  r3000_cpu #(
    .LUTRAM_FWD  (LUTRAM_FWD),
    .FPU         (1'b1),
    .ICACHE_BITS (ICACHE_BITS),
    .DCACHE_BITS (DCACHE_BITS),
    .WB_DEPTH    (WB_DEPTH),
    .IREFILL     (IREFILL),
    .DREFILL     (DREFILL),
    .ICACHE_MIN_BITS (ICACHE_MIN_BITS),
    .DCACHE_MIN_BITS (DCACHE_MIN_BITS),
    .BIG_ENDIAN  (BIG_ENDIAN),
    .FPU_INT     (FPU_INT)
  ) u_cpu (.*);

  r3010_fpu #(
    .CMP_NAN_TRAPS (CMP_NAN_TRAPS),
    .LUTRAM_FWD    (LUTRAM_FWD)
  ) u_fpu (.*);

endmodule
