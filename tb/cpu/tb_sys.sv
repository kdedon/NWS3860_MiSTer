// CPU bench top with main memory on the SDRAM path, all on one 100 MHz
// clock: r3000_r3010 stepped by the throttle's clock enable (en, num of
// every den clocks) -> r3000_bus_ce -> r3000_sdram -> the controller -> two
// timing-checking SDRAM models (128 MB module), pads delayed as in
// tb/sdram. The first RAM_BYTES of physical memory go to SDRAM, everything
// else to the bus_* ports, which the C++ bench serves on en clocks. The
// models keep no data of their own: they read and write the bench's RAM
// through DPI.
`timescale 1ns/1ps
`default_nettype none
module tb_sys #(
  parameter int  ICACHE_BITS = 16,
  parameter int  DCACHE_BITS = 16,
  parameter int  WB_DEPTH    = 4,
  parameter int  IREFILL     = 1,
  parameter int  DREFILL     = 1,
  parameter int  RAM_BITS    = 25,
  parameter real PAD_DLY     = 3.0,
  parameter real RET_DLY     = 2.0,
  parameter bit  REQ_REG     = 1'b0   // kmin_core: request registered before the port
) (
  input  logic        clk,
  input  logic [7:0]  num,
  input  logic [7:0]  den,
  output logic        en,             // the next rising edge steps the CPU
  input  logic        rst_board_n,    // memory path
  output logic        cpu_busy,       // the CPU has a bus transaction open
  output logic        ram_ready,
  input  logic        rst_n,
  input  logic        ce,             // pipeline enable, used with en
  input  logic [15:0] cfg_prid,
  input  logic [15:0] cfg_fcr0,
  input  logic        cfg_pws_inval,
  input  logic        cfg_refill1,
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

  logic        c_req, c_we, c_ifetch, c_cached, c_ack, c_last, c_berr;
  logic [31:2] c_paddr;
  logic [3:0]  c_be;
  logic [31:0] c_wdata, c_rdata;
  logic [5:0]  c_burst;
  logic        ram_sel, en_next;

  r3000_throttle u_thr (.clk(clk), .num(num), .den(den), .ce(en), .ce_next(en_next));

  logic en_q = 1'b0;
  always @(posedge clk) begin
    en_q <= en;
    if (en && en_q) begin
      $display("FAIL en on two clocks in a row");
      $finish;
    end
  end

  r3000_r3010 #(
    .ICACHE_BITS (ICACHE_BITS),
    .DCACHE_BITS (DCACHE_BITS),
    .WB_DEPTH    (WB_DEPTH),
    .IREFILL     (IREFILL),
    .DREFILL     (DREFILL)
  ) u_r3k (
    .*,
    .bus_req    (c_req),
    .bus_we     (c_we),
    .bus_paddr  (c_paddr),
    .bus_be     (c_be),
    .bus_wdata  (c_wdata),
    .bus_burst  (c_burst),
    .bus_ifetch (c_ifetch),
    .bus_cached (c_cached),
    .bus_ack    (c_ack),
    .bus_last   (c_last),
    .bus_rdata  (c_rdata),
    .bus_berr   (c_berr)
  );

  assign ram_sel    = c_paddr[31:RAM_BITS] == '0;
  assign cpu_busy   = c_req;
  assign bus_req    = c_req && !ram_sel;
  assign bus_we     = c_we;
  assign bus_paddr  = c_paddr;
  assign bus_be     = c_be;
  assign bus_wdata  = c_wdata;
  assign bus_burst  = c_burst;
  assign bus_ifetch = c_ifetch;
  assign bus_cached = c_cached;

  logic        b_ack, b_last;
  logic [31:0] b_rdata;
  assign c_ack   = ram_sel ? b_ack : bus_ack;
  assign c_last  = ram_sel ? b_last : bus_last;
  assign c_rdata = ram_sel ? b_rdata : bus_rdata;
  assign c_berr  = !ram_sel && bus_berr;

  logic        m_ready, m_req, m_we, m_ack, m_last;
  logic [26:2] m_paddr;
  logic [3:0]  m_be;
  logic [31:0] m_wdata, m_rdata;
  logic [5:0]  m_burst;

  logic        q_req, q_we;
  logic [26:2] q_paddr;
  logic [3:0]  q_be;
  logic [31:0] q_wdata;
  logic [5:0]  q_burst;
  if (REQ_REG) begin : g_rr
    always_ff @(posedge clk) begin
      q_req <= c_req && ram_sel; q_we <= c_we; q_paddr <= c_paddr[26:2];
      q_be <= c_be; q_wdata <= c_wdata; q_burst <= c_burst;
    end
  end else begin : g_nr
    assign q_req = c_req && ram_sel; assign q_we = c_we; assign q_paddr = c_paddr[26:2];
    assign q_be = c_be; assign q_wdata = c_wdata; assign q_burst = c_burst;
  end

  r3000_bus_ce u_bce (
    .clk     (clk),
    .ce      (en),
    .ce_next (en_next),
    .rst_n   (rst_board_n),
    .s_req   (q_req),
    .s_take  (1'b1),
    .s_we    (q_we),
    .s_paddr (q_paddr),
    .s_be    (q_be),
    .s_wdata (q_wdata),
    .s_burst (q_burst),
    .s_ack   (b_ack),
    .s_last  (b_last),
    .s_rdata (b_rdata),
    .m_ready (m_ready),
    .m_req   (m_req),
    .m_we    (m_we),
    .m_paddr (m_paddr),
    .m_be    (m_be),
    .m_wdata (m_wdata),
    .m_burst (m_burst),
    .m_ack   (m_ack),
    .m_last  (m_last),
    .m_rdata (m_rdata)
  );

  assign ram_ready = m_ready;

  wire         s_clk, s_cke, s_dqml, s_dqmh, s_ncs, s_nras, s_ncas, s_nwe;
  wire  [12:0] s_a;
  wire  [1:0]  s_ba;
  tri   [15:0] s_dq;

  r3000_sdram u_sdram (
    .clk(clk), .rst_n(rst_board_n), .ready(m_ready),
    .bus_req(m_req), .bus_we(m_we), .bus_paddr(m_paddr), .bus_be(m_be), .bus_wdata(m_wdata),
    .bus_burst(m_burst), .bus_ack(m_ack), .bus_last(m_last), .bus_rdata(m_rdata),
    .sdram_clk(s_clk), .sdram_cke(s_cke), .sdram_a(s_a), .sdram_ba(s_ba), .sdram_dq(s_dq),
    .sdram_dqml(s_dqml), .sdram_dqmh(s_dqmh), .sdram_ncs(s_ncs), .sdram_nras(s_nras),
    .sdram_ncas(s_ncas), .sdram_nwe(s_nwe)
  );

  logic        p_clk = 1'b0, p_cke = 1'b0, p_dqml = 1'b1, p_dqmh = 1'b1;
  logic        p_ncs = 1'b1, p_nras = 1'b1, p_ncas = 1'b1, p_nwe = 1'b1;
  logic [12:0] p_a = '0;
  logic [1:0]  p_ba = '0;
  always @(s_clk) p_clk <= #(PAD_DLY) s_clk;
  always @(s_cke or s_a or s_ba or s_dqml or s_dqmh or s_ncs or s_nras or s_ncas or s_nwe) begin
    p_cke  <= #(PAD_DLY) s_cke;
    p_a    <= #(PAD_DLY) s_a;
    p_ba   <= #(PAD_DLY) s_ba;
    p_dqml <= #(PAD_DLY) s_dqml;
    p_dqmh <= #(PAD_DLY) s_dqmh;
    p_ncs  <= #(PAD_DLY) s_ncs;
    p_nras <= #(PAD_DLY) s_nras;
    p_ncas <= #(PAD_DLY) s_ncas;
    p_nwe  <= #(PAD_DLY) s_nwe;
  end

  // tRCD and tRP at the -75 values, as in tb/sdram
  sdram_model #(.ROW_BITS(13), .COL_BITS(10), .T_RCD(20.0), .T_RP(20.0), .CHIP(0),
                .T_AC2(6.0 + RET_DLY), .T_AC3(5.4 + RET_DLY), .T_OH(2.5 + RET_DLY)) chip0 (
    .clk(p_clk), .cke(p_cke), .a(p_a), .ba(p_ba), .dq(s_dq), .dqml(p_dqml), .dqmh(p_dqmh),
    .ncs(p_ncs), .nras(p_nras), .ncas(p_ncas), .nwe(p_nwe)
  );
  sdram_model #(.ROW_BITS(13), .COL_BITS(10), .T_RCD(20.0), .T_RP(20.0), .CHIP(1),
                .T_AC2(6.0 + RET_DLY), .T_AC3(5.4 + RET_DLY), .T_OH(2.5 + RET_DLY)) chip1 (
    .clk(p_clk), .cke(p_cke), .a(p_a), .ba(p_ba), .dq(s_dq), .dqml(p_dqml), .dqmh(p_dqmh),
    .ncs(~p_ncs), .nras(p_nras), .ncas(p_ncas), .nwe(p_nwe)
  );

  // perf counters (simulation only), per CPU cycle (en). Stalls, exclusive,
  // first match: 2 irefill bus 3 drefill bus 4 color reread (I or D)
  //  5 read waits for wbuf drain 6 dmiss/uncached read wait 7 imiss wait
  //  8 wbuf full 9 mul/div 10 fpu 11 other.  0 cycles 1 adv
  //  12 retired 13 nops retired 14 stores pushed 15 irefills 16 drefills
  //  17 write bus cycles 18 refill bus cycles 19 wb nonempty cycles
  //  20 I reread (any) 21 D reread (any) 22 TLB wait 23 uncached
  longint cnt [24] /*verilator public_flat_rd*/;
  initial for (int i = 0; i < 24; i++) cnt[i] = 0;
  wire p_adv     = u_r3k.u_cpu.adv;
  wire p_refill  = u_r3k.u_cpu.refilling;
  wire [1:0] p_src = u_r3k.u_cpu.u_biu.src;
  wire p_breq    = u_r3k.u_cpu.u_biu.bus_req;
  wire p_bwe     = u_r3k.u_cpu.u_biu.bus_we;
  wire p_mwait   = u_r3k.u_cpu.m_need && !u_r3k.u_cpu.m_have;
  wire p_rwait   = u_r3k.u_cpu.r_req && !u_r3k.u_cpu.r_have;
  wire p_iwait   = u_r3k.u_cpu.d_valid && !u_r3k.u_cpu.d_iok;
  wire p_ire     = u_r3k.u_cpu.d_valid && u_r3k.u_cpu.d_cpend && !u_r3k.u_cpu.i_ok && !u_r3k.u_cpu.flush;
  wire p_dre     = u_r3k.u_cpu.m_cwait;
  wire p_wbblk   = (p_mwait || p_rwait) && !(p_breq && !p_bwe) && (!u_r3k.u_cpu.wb_empty || u_r3k.u_cpu.wb_push);
  wire p_wbfull  = u_r3k.u_cpu.m_st_go && u_r3k.u_cpu.wb_full;
  wire p_md      = u_r3k.u_cpu.e_hilo_wait;
  wire p_fpu     = u_r3k.u_cpu.cp1_m_hold || u_r3k.u_cpu.d_hold;
  always @(posedge clk) if (en) begin
    cnt[0] <= cnt[0] + 1;
    if (p_adv) cnt[1] <= cnt[1] + 1;
    else if (p_refill && p_src == 2'd1) cnt[2] <= cnt[2] + 1;
    else if (p_refill && p_src == 2'd0) cnt[3] <= cnt[3] + 1;
    else if (p_ire || p_dre) cnt[4] <= cnt[4] + 1;
    else if (p_wbblk) cnt[5] <= cnt[5] + 1;
    else if (p_mwait) cnt[6] <= cnt[6] + 1;
    else if (p_iwait) cnt[7] <= cnt[7] + 1;
    else if (p_wbfull) cnt[8] <= cnt[8] + 1;
    else if (p_md) cnt[9] <= cnt[9] + 1;
    else if (p_fpu) cnt[10] <= cnt[10] + 1;
    else cnt[11] <= cnt[11] + 1;
    if (tr_valid && !tr_exc) cnt[12] <= cnt[12] + 1;
    if (tr_valid && !tr_exc && tr_instr == 32'd0) cnt[13] <= cnt[13] + 1;
    if (u_r3k.u_cpu.wb_push) cnt[14] <= cnt[14] + 1;
    if (u_r3k.u_cpu.u_biu.start_r) cnt[15] <= cnt[15] + 1;
    if (u_r3k.u_cpu.u_biu.start_m && u_r3k.u_cpu.m_cacheable) cnt[16] <= cnt[16] + 1;
    if (p_breq && p_bwe) cnt[17] <= cnt[17] + 1;
    if (p_refill) cnt[18] <= cnt[18] + 1;
    if (!u_r3k.u_cpu.wb_empty) cnt[19] <= cnt[19] + 1;
    if (p_ire) cnt[20] <= cnt[20] + 1;
    if (p_dre) cnt[21] <= cnt[21] + 1;
    if (u_r3k.u_cpu.m_wait_x) cnt[22] <= cnt[22] + 1;
    if (u_r3k.u_cpu.u_biu.start_m && !u_r3k.u_cpu.m_cacheable || u_r3k.u_cpu.u_biu.start_f) cnt[23] <= cnt[23] + 1;
  end

  // model errors, for the bench to check
  int sdram_errors /*verilator public_flat_rd*/;
  always @(posedge clk) sdram_errors <= chip0.errors + chip1.errors;

endmodule
`default_nettype wire
