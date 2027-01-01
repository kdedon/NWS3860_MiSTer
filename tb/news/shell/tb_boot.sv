// n38_top with n38_core itself on a timing-checking SDRAM model: boot0-3.rom
// through ioctl, then the 68030 runs the monitor from the SDRAM.
// PASS at the monitor's first write to the SCC.
//   +boot=dir    boot0-3.rom; boot2-3.rom may be missing
//   +sz=1|2      32 or 64 MB module
//   +fast        EPROM without its checksum loop and memory test, short delays
//   +text=s      go on until the serial line has sent a line starting with s
//   +ms=n        time limit in ms of machine time, 400
//   +halt=n      a 68030 halt planted n us after reset, to check that it fails
`timescale 1ns/1ps
`default_nettype none
`define C u_top.u_core
module tb_boot;
  localparam real TH = 1000.0 / 100.0 / 2.0;
  localparam int  BIT = 10417;                     // 9600 baud
  localparam int  ROM_FULL = 'h160000;

  logic clk = 1'b0, clk_pix = 1'b0;
  always #(TH) clk = ~clk;
  always #(1000.0 / 70.703125 / 2.0) clk_pix = ~clk_pix;

  int sz = 2, ms = 400, halt_us = -1;
  string bootdir, text = "";
  logic pll_locked = 1'b0;
  logic ld_rom = 1'b0, ld_wr = 1'b0, ld_wait, rom_ok, running;
  logic [1:0]  ld_file = '0;
  logic [26:0] ld_addr = '0;
  logic [7:0]  ld_data = '0;

  wire         s_clk, s_cke, s_dqml, s_dqmh, s_ncs, s_nras, s_ncas, s_nwe;
  wire  [12:0] s_a;
  wire  [1:0]  s_ba;
  tri   [15:0] s_dq;
  logic [7:0]  leds, vr, vg, vb;
  logic        txd, rts, cep, hs, vs, de;
  logic [3:0][31:0] sd_lba;
  logic [3:0][5:0]  sd_bc;
  logic [3:0]       sd_rd, sd_wr;
  logic [3:0][7:0]  sd_din;

  n38_top u_top (
    .clk, .clk_pix, .pix_en(1'b1), .pll_locked, .reset(1'b0), .cfg_speed(3'd0), .cfg_sw1(8'hFF), .mem_fits(), .cfg_mem(2'd0), .cfg_iop25(1'b0), .cfg_net(3'd0), .cfg_color(1'b0), .color(), .cfg_dual(2'd0), .fb_vbl(1'b0), .pix_ok(1'b1), .cfg_rot(2'd0), .cfg_vesa(1'b0), .cfg_guard(1'b1), .cfg_cdvol(2'd0), .disk_held(), .fb_mode(), .rot(), .fbp_wr(), .fbp_a(), .fbp_d(),
    .ddr_busy(1'b0), .ddr_dout(64'd0), .ddr_dout_ready(1'b0), .ddr_rd(), .ddr_we(), .ddr_addr(), .ddr_burstcnt(),
    .ddr_din(), .ddr_be(),
    .sdram_sz(16'h8000 | 16'(sz)),
    .ld_rom, .ld_file, .ld_wr, .ld_addr, .ld_data, .ld_wait,
    .img_mounted(4'd0), .img_readonly(1'b0), .img_size(64'd0), .sd_lba, .sd_blk_cnt(sd_bc), .sd_rd, .sd_wr,
    .sd_ack(4'd0), .sd_buff_addr(14'd0), .sd_buff_dout(8'd0), .sd_buff_wr(1'b0), .sd_buff_din(sd_din),
    .rtc({1'b1, 13'd0, 3'd2, 48'h91_12_24_12_34_56}), .ps2_key(11'd0), .ps2_mouse(25'd0),
    .uart_rxd(1'b1), .uart_cts_n(1'b0), .uart_txd(txd), .uart_rts_n(rts),
    .ce_pix(cep), .vid_hs(hs), .vid_vs(vs), .vid_de(de), .vid_r(vr), .vid_g(vg), .vid_b(vb),
    .leds, .rom_ok, .running,
    .sdram_clk(s_clk), .sdram_cke(s_cke), .sdram_a(s_a), .sdram_ba(s_ba), .sdram_dq(s_dq), .sdram_dqml(s_dqml),
    .sdram_dqmh(s_dqmh), .sdram_ncs(s_ncs), .sdram_nras(s_nras), .sdram_ncas(s_ncas), .sdram_nwe(s_nwe)
  );

  // ---------------------------------------------------------- the module
  localparam real PAD = 3.0, RET = 2.0;
  logic        m_clk = 1'b0, m_cke = 1'b0, m_dqml = 1'b1, m_dqmh = 1'b1;
  logic        m_ncs = 1'b1, m_nras = 1'b1, m_ncas = 1'b1, m_nwe = 1'b1;
  logic [12:0] m_a = '0;
  logic [1:0]  m_ba = '0;
  always @(s_clk) m_clk <= #(PAD) s_clk;
  always @(s_cke or s_a or s_ba or s_dqml or s_dqmh or s_ncs or s_nras or s_ncas or s_nwe) begin
    m_cke  <= #(PAD) s_cke;  m_a    <= #(PAD) s_a;    m_ba   <= #(PAD) s_ba;
    m_dqml <= #(PAD) s_dqml; m_dqmh <= #(PAD) s_dqmh; m_ncs  <= #(PAD) s_ncs;
    m_nras <= #(PAD) s_nras; m_ncas <= #(PAD) s_ncas; m_nwe  <= #(PAD) s_nwe;
  end
  wire mod_32 = sz <= 1;

  sdram_model #(.ROW_BITS(13), .COL_BITS(10), .T_RCD(20.0), .T_RP(21.0), .T_AC2(6.0 + RET), .T_AC3(5.4 + RET),
                .T_OH(2.5 + RET)) chip0 (.clk(m_clk), .cke(m_cke), .a(m_a), .ba(m_ba), .dq(s_dq), .dqml(m_dqml),
    .dqmh(m_dqmh), .ncs(m_ncs || mod_32), .nras(m_nras), .ncas(m_ncas), .nwe(m_nwe));
  sdram_model #(.ROW_BITS(13), .COL_BITS(9), .T_RCD(20.0), .T_RP(21.0), .T_AC2(6.0 + RET), .T_AC3(5.4 + RET),
                .T_OH(2.5 + RET)) chips (.clk(m_clk), .cke(m_cke), .a(m_a), .ba(m_ba), .dq(s_dq), .dqml(m_dqml),
    .dqmh(m_dqmh), .ncs(m_ncs || !mod_32), .nras(m_nras), .ncas(m_ncas), .nwe(m_nwe));

  // ---------------------------------------------------------- boot0-3.rom
  localparam int OFF [4] = '{'h0, 'h10000, 'h20000, 'h60000};
  localparam int SIZE [4] = '{'h10000, 'h100, 'h40000, 'h100000};
  logic [7:0] image [ROM_FULL];
  int bytes = 0, got [4], n_waits = 0;
  real t_run = 0;
  logic armed = 1'b0;                              // reset released after the load: the checks count from here
  task automatic patch(input int a, input logic [31:0] d);
    {image[a], image[a+1], image[a+2], image[a+3]} = d;
  endtask
  initial begin
    int f;
    void'($value$plusargs("sz=%d", sz));
    void'($value$plusargs("ms=%d", ms));
    void'($value$plusargs("text=%s", text));
    void'($value$plusargs("halt=%d", halt_us));
    if (!$value$plusargs("boot=%s", bootdir)) begin $display("FAIL no +boot="); $finish; end
    for (int n = 0; n < 4; n++) begin
      logic [7:0] part ['h100000];
      f = $fopen($sformatf("%s/boot%0d.rom", bootdir, n), "rb");
      got[n] = f != 0 ? $fread(part, f) : 0;
      if (f != 0) $fclose(f);
      if (n < 2 && got[n] != SIZE[n] || got[n] > SIZE[n]) begin $display("FAIL %s/boot%0d.rom: %0d bytes", bootdir, n, got[n]); $finish; end
      for (int i = 0; i < got[n]; i++) image[OFF[n] + i] = part[i];
      bytes += got[n];
    end
    if ($test$plusargs("fast")) begin
      patch('h2a70, 32'd1000);
      patch('h4da2, 32'h42804E75);
      patch('h5292, 32'd1000);
      patch('h134, 32'h0);
      patch('h14a, 32'h4E714E71);
    end
    #200 pll_locked = 1'b1;
    repeat (2000) @(posedge clk);
    for (int k = 1; k <= 4; k++) begin              // Main's order: boot1-3.rom, then boot0.rom
      int n; n = k % 4;
      if (got[n] == 0) continue;
      ld_rom <= 1'b1; ld_file <= 2'(n);
      repeat (20) @(posedge clk);
      for (int i = 0; i < got[n]; i++) begin
        while (ld_wait) begin @(posedge clk); n_waits++; end
        ld_addr <= 27'(i); ld_data <= image[OFF[n] + i]; ld_wr <= 1'b1;
        @(posedge clk); ld_wr <= 1'b0;
        repeat (3 + $urandom % 4) @(posedge clk);
      end
      ld_rom <= 1'b0;
      @(posedge clk);
    end
    $display("[%0.3f ms] boot0-3.rom loaded: %0d bytes, %0d clocks in ioctl_wait", $realtime / 1e6, bytes, n_waits);
    fork
      begin
        @(posedge running); t_run = $realtime; armed = 1'b1;
        $display("[%0.3f ms] reset released", t_run / 1e6);
      end
      begin #1000000; if (!armed) begin $display("FAIL still in reset, rom_ok %b", rom_ok); $finish; end end
    join
  end

  // ---------------------------------------------------------- watch
  int n_rd = 0, n_wr = 0, n_eprom = 0, n_scc = 0;
  logic [7:0] leds_q = '0;
  wire iop_stop = `C.o_halted || (halt_us >= 0 && $realtime >= t_run + halt_us * 1e3);
  always @(posedge clk) if (armed && running) begin
    leds_q <= leds;
    if (leds != leds_q) $display("[%0.3f ms] leds %b", $realtime / 1e6, leds);
    if (`C.im_ack) begin
      if (`C.im_we) n_wr <= n_wr + 1; else n_rd <= n_rd + 1;
      if (`C.im_addr[26:16] == 11'h7C0) n_eprom <= n_eprom + 1;
    end
    if (iop_stop) begin $display("FAIL 68030 halted, pc %h", `C.o_pc); $finish; end
    if (`C.scc_sel && `C.scc_we && `C.scc_rdy) begin
      n_scc <= n_scc + 1;
      if (n_scc == 0) begin
        $display("[%0.3f ms] first SCC write: channel %s %s = %h, pc %h", $realtime / 1e6, `C.scc_ch ? "A" : "B",
                 `C.scc_dat ? "data" : "control", `C.scc_wd, `C.o_pc);
        $display("  68030 words read %0d (%0d from the EPROM), written %0d", n_rd, n_eprom, n_wr);
        if (text == "") begin $display("PASS"); $finish; end
      end
    end
    if ($realtime > t_run + ms * 1e6) begin
      $display("FAIL time limit, pc %h, 68030 words read %0d, written %0d, SCC writes %0d", `C.o_pc, n_rd, n_wr, n_scc);
      $finish;
    end
  end

  // ---------------------------------------------------------- serial line
  logic [7:0] ch;
  string line = "";
  initial forever begin
    @(negedge txd);
    if (armed && running) begin
      repeat (BIT + BIT / 2) @(posedge clk);
      for (int i = 0; i < 8; i++) begin ch[i] = txd; repeat (BIT) @(posedge clk); end
      ch[7] = 1'b0;
      if (ch == 8'h0D || ch == 8'h0A) begin
        if (line != "") $display("[%0.3f ms] serial: %s", $realtime / 1e6, line);
        line = "";
      end else line = {line, string'(ch)};
      if (text != "" && line == text) begin $display("[%0.3f ms] serial: %s\nPASS", $realtime / 1e6, line); $finish; end
    end
  end
endmodule
`default_nettype wire
