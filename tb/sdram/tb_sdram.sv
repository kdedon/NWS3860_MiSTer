// r3000_sdram with the vendored controller against two timing-checking
// SDRAM models wired as the 128 MB MiSTer module (chip 1 selected by nCS
// High). Controller outputs reach the chips PAD_DLY ns late (clock
// included); read data comes back with the chips' tAC/tOH plus RET_DLY.
//
// Random word writes with random byte enables and reads of 1..8 words
// (mostly 1 and aligned 4), mostly from a pool of addresses (same row, row
// and bank edges, both chips), separated by random gaps including long idle
// runs; every word read is compared with a reference, and bus_last checked.
// The models check the command timing and the refresh interval.
`timescale 1ns/1ps
`default_nettype none
module tb_sdram;
  parameter int  N_OPS   = 60000;
  parameter int  POOL    = 256;
  parameter real PAD_DLY = 3.0;
  parameter real RET_DLY = 2.0;
  // tRCD is two clocks of the controller, 20 ns at 100 MHz: 1 ns under what a
  // -7 chip asks for, and the only limit of such a chip that is not kept
  parameter real T_RCD   = 20.0;
  parameter real T_RP    = 21.0;

  localparam real TH = 1000.0 / 100.0 / 2.0;

  logic clk = 1'b0;
  always #(TH) clk = ~clk;

  logic        rst_n = 1'b0;
  logic        req = 1'b0, we = 1'b0;
  logic [26:2] addr = '0;
  logic [3:0]  be = 4'hF;
  logic [31:0] wdata = '0;
  logic [5:0]  burst = 6'd1;
  logic        ready, ack, last;
  logic [31:0] rdata;

  wire         s_clk, s_cke, s_dqml, s_dqmh, s_ncs, s_nras, s_ncas, s_nwe;
  wire  [12:0] s_a;
  wire  [1:0]  s_ba;
  tri   [15:0] s_dq;

  r3000_sdram dut (
    .clk(clk), .rst_n(rst_n), .ready(ready),
    .bus_req(req), .bus_we(we), .bus_paddr(addr), .bus_be(be), .bus_wdata(wdata),
    .bus_burst(burst), .bus_ack(ack), .bus_last(last), .bus_rdata(rdata),
    .sdram_clk(s_clk), .sdram_cke(s_cke), .sdram_a(s_a), .sdram_ba(s_ba), .sdram_dq(s_dq),
    .sdram_dqml(s_dqml), .sdram_dqmh(s_dqmh), .sdram_ncs(s_ncs), .sdram_nras(s_nras),
    .sdram_ncas(s_ncas), .sdram_nwe(s_nwe)
  );

  logic        m_clk = 1'b0, m_cke = 1'b0, m_dqml = 1'b1, m_dqmh = 1'b1;
  logic        m_ncs = 1'b1, m_nras = 1'b1, m_ncas = 1'b1, m_nwe = 1'b1;
  logic [12:0] m_a = '0;
  logic [1:0]  m_ba = '0;
  always @(s_clk) m_clk <= #(PAD_DLY) s_clk;
  always @(s_cke or s_a or s_ba or s_dqml or s_dqmh or s_ncs or s_nras or s_ncas or s_nwe) begin
    m_cke  <= #(PAD_DLY) s_cke;
    m_a    <= #(PAD_DLY) s_a;
    m_ba   <= #(PAD_DLY) s_ba;
    m_dqml <= #(PAD_DLY) s_dqml;
    m_dqmh <= #(PAD_DLY) s_dqmh;
    m_ncs  <= #(PAD_DLY) s_ncs;
    m_nras <= #(PAD_DLY) s_nras;
    m_ncas <= #(PAD_DLY) s_ncas;
    m_nwe  <= #(PAD_DLY) s_nwe;
  end

  sdram_model #(.ROW_BITS(13), .COL_BITS(10), .T_RCD(T_RCD), .T_RP(T_RP),
                .T_AC2(6.0 + RET_DLY), .T_AC3(5.4 + RET_DLY), .T_OH(2.5 + RET_DLY)) chip0 (
    .clk(m_clk), .cke(m_cke), .a(m_a), .ba(m_ba), .dq(s_dq), .dqml(m_dqml), .dqmh(m_dqmh),
    .ncs(m_ncs), .nras(m_nras), .ncas(m_ncas), .nwe(m_nwe)
  );
  sdram_model #(.ROW_BITS(13), .COL_BITS(10), .T_RCD(T_RCD), .T_RP(T_RP),
                .T_AC2(6.0 + RET_DLY), .T_AC3(5.4 + RET_DLY), .T_OH(2.5 + RET_DLY)) chip1 (
    .clk(m_clk), .cke(m_cke), .a(m_a), .ba(m_ba), .dq(s_dq), .dqml(m_dqml), .dqmh(m_dqmh),
    .ncs(~m_ncs), .nras(m_nras), .ncas(m_ncas), .nwe(m_nwe)
  );

  logic [31:0] refmem [logic [26:2]];
  logic [26:2] pool [POOL];

  initial begin
    pool[0] = 25'h0000000;
    pool[1] = 25'h1FFFFFF;           // last word, chip 1
    pool[2] = 25'h00001FF;           // last column pair of row 0
    pool[3] = 25'h0000200;           // row 1
    pool[4] = 25'h0400000;           // bank 1
    pool[5] = 25'h0FFFFFF;           // last word, chip 0
    for (int i = 6; i < POOL; i++)
      pool[i] = (i % 8 != 0) ? pool[i - 1] + 25'h1 : 25'($urandom);
  end

  function automatic int pick_gap();
    int r;
    r = int'($urandom % 100);
    if (r < 40) return 0;
    if (r < 70) return 1 + int'($urandom % 4);
    if (r < 97) return 5 + int'($urandom % 30);
    return 500 + int'($urandom % 3000);
  endfunction

  function automatic logic [31:0] merge(input logic [31:0] old, input logic [31:0] d, input logic [3:0] m);
    logic [31:0] r;
    for (int i = 0; i < 4; i++) r[8*i +: 8] = m[i] ? d[8*i +: 8] : old[8*i +: 8];
    return r;
  endfunction

  function automatic int pick_burst();
    int r;
    r = int'($urandom % 100);
    if (r < 50) return 1;
    if (r < 85) return 4;
    return 2 + int'($urandom % 7);
  endfunction

  int n_rd = 0, n_wr = 0, n_part = 0, n_words = 0, mism = 0, bad_last = 0;
  int lat_min [9], lat_max [9], wr_min = 1 << 30, wr_max = 0;

  initial begin
    int lat, gap, nb, got;
    logic [31:0] exp;
    logic [26:2] a;
    for (int i = 0; i < 9; i++) begin lat_min[i] = 1 << 30; lat_max[i] = 0; end
    repeat (8) @(posedge clk);
    rst_n = 1'b1;
    wait (ready);
    @(posedge clk);
    for (int n = 0; n < N_OPS; n++) begin
      gap = pick_gap();
      repeat (gap) @(posedge clk);
      addr  <= ($urandom % 8 != 0) ? pool[$urandom % POOL] : 25'($urandom);
      @(posedge clk);
      nb = 1;
      if (!refmem.exists(addr) || $urandom % 3 != 0) begin
        we    <= 1'b1;
        be    <= (!refmem.exists(addr) || $urandom % 2) ? 4'hF : 4'($urandom);
        wdata <= $urandom;
        burst <= ($urandom % 4 == 0) ? 6'($urandom) : 6'd1;   // ignored
      end else begin
        nb = pick_burst();
        // aligned refill blocks most of the time
        if (nb == 4 && $urandom % 4 != 0) addr <= {addr[26:4], 2'b00};
        we    <= 1'b0;
        be    <= 4'hF;
        burst <= 6'(nb);
      end
      req <= 1'b1;
      @(posedge clk);
      lat = 1;
      got = 0;
      a = addr;
      forever begin
        while (!ack) begin @(posedge clk); lat++; end
        if (!we) begin
          if (refmem.exists(a)) begin
            exp = refmem[a];
            if (rdata != exp) begin
              if (mism < 10) $display("mismatch @%07h: %08h, want %08h", {a, 2'b00}, rdata, exp);
              mism++;
            end
            n_words++;
          end
        end
        got++;
        a = a + 25'd1;
        if (last != (got == nb)) begin
          if (bad_last < 10) $display("bus_last %0d at word %0d of %0d", last, got, nb);
          bad_last++;
        end
        if (last || got == nb) break;
        @(posedge clk);
        lat++;
      end
      req <= 1'b0;
      if (we) begin
        n_wr++;
        if (be != 4'hF) n_part++;
        if (lat > wr_max) wr_max = lat;
        if (lat < wr_min) wr_min = lat;
        refmem[addr] = merge(refmem.exists(addr) ? refmem[addr] : 32'h0, wdata, be);
      end else begin
        n_rd++;
        if (lat > lat_max[nb]) lat_max[nb] = lat;
        if (lat < lat_min[nb]) lat_min[nb] = lat;
      end
    end
    repeat (20) @(posedge clk);
    $display("  %0d reads (%0d words checked), %0d writes (%0d partial, %0d..%0d clocks)",
             n_rd, n_words, n_wr, n_part, wr_min, wr_max);
    for (int i = 1; i < 9; i++)
      if (lat_max[i] > 0) $display("  read of %0d: %0d..%0d clocks to the last word", i, lat_min[i], lat_max[i]);
    $display("  chip 0: ACT %0d READ %0d WRITE %0d REF %0d, max REF gap %0.1f ns, errors %0d",
             chip0.n_act, chip0.n_rd, chip0.n_wr, chip0.n_ref, chip0.max_ref_gap, chip0.errors);
    $display("  chip 1: ACT %0d REF %0d, max REF gap %0.1f ns, errors %0d",
             chip1.n_act, chip1.n_ref, chip1.max_ref_gap, chip1.errors);
    if (mism == 0 && bad_last == 0 && chip0.errors == 0 && chip1.errors == 0 && chip1.n_act > 0)
      $display("PASS sdram");
    else
      $display("FAIL sdram: %0d mismatches, %0d bad last, %0d chip errors", mism, bad_last, chip0.errors + chip1.errors);
    $finish;
  end
endmodule
`default_nettype wire
