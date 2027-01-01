// The clock enables of n38_top with n38_core, both processors running and
// loading the memory: every speed, speed changes, resets, boot file loads,
// PLL lock losses. ce_watch checks the distances.
//   +fault   for the copy made by ce_mutate.py: plants each fault in each
//            part of the run, and passes if the check for it fails each time
`timescale 1ns/1ps
`default_nettype none
module tb_ce;
  localparam real TH = 1000.0 / 100.0 / 2.0;
  logic clk = 1'b0, clk_pix = 1'b0, clk_on = 1'b1;
  always #(TH) if (clk_on) clk = ~clk;
  always #(1000.0 / 70.703125 / 2.0) clk_pix = ~clk_pix;

  logic pll_locked = 1'b0, reset = 1'b0, ld_rom = 1'b0, ld_wr = 1'b0, ld_wait, rom_ok, running;
  logic [1:0] ld_file = 2'd0;
  logic [2:0]  speed = 3'd0;
  logic        iop25 = 1'b0;                   // changes at random, taken in reset
  logic [26:0] ld_addr = '0;
  logic [7:0]  ld_data = '0;
  logic [9:0]  flt = '0;                  // read by the mutated copy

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
    .clk, .clk_pix, .pix_en(1'b1), .pll_locked, .reset, .cfg_speed(speed), .cfg_sw1(8'hFF), .mem_fits(), .cfg_mem(2'd0), .cfg_iop25(iop25), .cfg_net(3'd0), .cfg_color(1'b0), .color(), .cfg_dual(2'd0), .cfg_rot(2'd0), .cfg_vesa(1'b0), .fb_mode(), .rot(), .fbp_wr(), .fbp_a(), .fbp_d(),
    .ddr_busy(1'b0), .ddr_dout(64'd0), .ddr_dout_ready(1'b0), .ddr_rd(), .ddr_we(), .ddr_addr(), .ddr_burstcnt(),
    .ddr_din(), .ddr_be(),
    .sdram_sz(16'h8001), .ld_rom, .ld_file, .ld_wr, .ld_addr, .ld_data, .ld_wait,
    .img_mounted(4'd0), .img_readonly(1'b0), .img_size(64'd0), .sd_lba, .sd_blk_cnt(sd_bc), .sd_rd, .sd_wr,
    .sd_ack(4'd0), .sd_buff_addr(14'd0), .sd_buff_dout(8'd0), .sd_buff_wr(1'b0), .sd_buff_din(sd_din),
    .rtc(65'd0), .ps2_key(11'd0), .ps2_mouse(25'd0),
    .uart_rxd(1'b1), .uart_cts_n(1'b0), .uart_txd(txd), .uart_rts_n(rts),
    .ce_pix(cep), .vid_hs(hs), .vid_vs(vs), .vid_de(de), .vid_r(vr), .vid_g(vg), .vid_b(vb),
    .leds, .rom_ok, .running,
    .sdram_clk(s_clk), .sdram_cke(s_cke), .sdram_a(s_a), .sdram_ba(s_ba), .sdram_dq(s_dq), .sdram_dqml(s_dqml),
    .sdram_dqmh(s_dqmh), .sdram_ncs(s_ncs), .sdram_nras(s_nras), .sdram_ncas(s_ncas), .sdram_nwe(s_nwe)
  );
  logic        m_clk = 1'b0, m_cke = 1'b0, m_dqml = 1'b1, m_dqmh = 1'b1;
  logic        m_ncs = 1'b1, m_nras = 1'b1, m_ncas = 1'b1, m_nwe = 1'b1;
  logic [12:0] m_a = '0;
  logic [1:0]  m_ba = '0;
  always @(s_clk) m_clk <= #3.0 s_clk;
  always @(s_cke or s_a or s_ba or s_dqml or s_dqmh or s_ncs or s_nras or s_ncas or s_nwe) begin
    m_cke  <= #3.0 s_cke;  m_a    <= #3.0 s_a;    m_ba   <= #3.0 s_ba;
    m_dqml <= #3.0 s_dqml; m_dqmh <= #3.0 s_dqmh; m_ncs  <= #3.0 s_ncs;
    m_nras <= #3.0 s_nras; m_ncas <= #3.0 s_ncas; m_nwe  <= #3.0 s_nwe;
  end
  // without lock the controller is in reset and does not refresh
  sdram_model #(.ROW_BITS(13), .COL_BITS(9), .T_REFI(1.0e6), .T_RCD(20.0), .T_RP(20.0), .T_AC2(8.0), .T_AC3(7.4), .T_OH(4.5))
    chips (.clk(m_clk), .cke(m_cke), .a(m_a), .ba(m_ba), .dq(s_dq), .dqml(m_dqml),
    .dqmh(m_dqmh), .ncs(m_ncs), .nras(m_nras), .ncas(m_ncas), .nwe(m_nwe));

  bit fault;
  ce_watch w (.clk, .quiet(fault));

  // ---------------------------------------------------------- programs
  // 68030: caches on, R3000 program to C00000, then RAM and the SCC in turn,
  // stopping and starting the R3000. R3000: cached and uncached loads and
  // stores, multiplies.
  logic [7:0] image [65792];
  int at;
  task automatic w16(input logic [15:0] d); image[at] = d[15:8]; image[at+1] = d[7:0]; at += 2; endtask
  task automatic w32(input logic [31:0] d); w16(d[31:16]); w16(d[15:0]); endtask
  task automatic program_rom();
    for (int i = 0; i < 65792; i++) image[i] = 8'h00;
    at = 0; w32(32'h18001000); w32(32'h00000400);
    at = 'h400;
    w32(32'h203C0000); w16(16'h0101); w32(32'h4E7B0002);     // caches on
    w32(32'h41F90000); w16(16'h0600);                        // lea 600,a0
    w32(32'h43F900C0); w16(16'h0000);                        // lea C00000,a1
    w32(32'h303C001F);                                       // 32 words
    w16(16'h22D8); w32(32'h51C8FFFC);
    w32(32'h13FC0001); w32(32'h22800000);                    // at 420: run the R3000
    w32(32'h363C0040);                                       // move.w #40,d3
    w32(32'h12392614); w16(16'h0000);                        // at 42C: move.b SCC,d1
    w32(32'h23C10010); w16(16'h0000);                        // move.l d1,100000
    w32(32'h24390010); w16(16'h0000);                        // move.l 100000,d2
    w32(32'h13C22614); w16(16'h0000);                        // move.b d2,SCC
    w32(32'h51CBFFE6);                                       // dbra d3,42C
    w32(32'h13FC0000); w32(32'h22800000);                    // stop it
    w16(16'h60CE);                                           // bra 420
    at = 'h600;
    w32(32'h3C08A020); w32(32'h3C098020); w32(32'h240A0000);
    w32(32'h254A0001); w32(32'hAD0A0000); w32(32'h8D0B0000); w32(32'h314C3FFC); w32(32'h012C6821);
    w32(32'hADAA0000); w32(32'h8DAE4000); w32(32'h014B0019); w32(32'h00007812); w32(32'h1000FFF6); w32(32'h0);
  endtask

  task automatic clocks(input int n);
    for (int i = 0; i < n; i++) @(posedge clk);
  endtask
  task automatic byte_in(input int a, input int i);
    while (ld_wait) @(posedge clk);
    ld_addr <= 27'(a); ld_data <= image[i]; ld_wr <= 1'b1;
    @(posedge clk); ld_wr <= 1'b0;
    clocks(3);
  endtask
  task automatic load();
    @(posedge clk); ld_rom <= 1'b1; ld_file <= 2'd0;     // boot0.rom: the program and its last byte
    clocks(20);
    for (int i = 0; i < 'h800; i++) byte_in(i, i);
    byte_in('hFFFF, 'hFFFF);
    clocks(5);
    ld_rom <= 1'b0;
    clocks(2);
    ld_rom <= 1'b1; ld_file <= 2'd1;                   // boot1.rom: its last byte
    clocks(20);
    byte_in('hFF, 'h100FF);
    clocks(5);
    ld_rom <= 1'b0;
  endtask
  task automatic until_running(input string what);
    int t; t = 0;
    while (!running && t < 60000) begin @(posedge clk); t++; end
    if (!running) begin $display("FAIL not running after %s", what); bad++; end
  endtask
  int bad = 0;

  // ---------------------------------------------------------- activity
  longint n_rce = 0, n_rins = 0, n_rwait = 0, n_rword = 0, n_iack = 0, n_scc = 0, n_rstart = 0;
  logic cr_q = 1'b0;
  always @(negedge clk) begin
    if (u_top.ce) begin
      n_rce++;
      if (u_top.u_core.tr_valid) n_rins++;
      if (u_top.u_core.bus_req && !u_top.u_core.bus_ack) n_rwait++;
      if (u_top.r_req && u_top.r_ack) n_rword++;
    end
    if (u_top.u_core.i_ack) n_iack++;
    if (u_top.u_core.scc_sel && u_top.u_core.scc_rdy) n_scc++;
    cr_q <= u_top.u_core.cpu_run;
    if (u_top.u_core.cpu_run && !cr_q) n_rstart++;
  end

  // ---------------------------------------------------------- faults
  // waits until the check fails, with the fault in place
  int caught = 0, planted = 0;
  int check_of [10] = '{0, 1, 2, 3, 4, 5, 6, 7, 8, 10};
  task automatic plant(input int k, input string part);
    int e, t;
    if (!fault) return;
    clocks(50);
    e = w.err[check_of[k]]; t = 0;
    flt[k] = 1'b1;
    // resets for the ones that show only there, at another phase each time:
    // a reset that falls on a ce clock anyway hides fault 6
    for (int i = 0; k >= 6 && k <= 8 && i < 12 && w.err[check_of[k]] == e; i++) begin
      @(posedge clk); reset <= 1'b1; clocks(20 + $urandom % 7); reset <= 1'b0;
      until_running(part);
      clocks(1500);
    end
    while (w.err[check_of[k]] == e && t < 60000) begin @(posedge clk); t++; end
    flt[k] = 1'b0;
    planted++;
    if (w.err[check_of[k]] != e) caught++;
    else begin $display("FAIL fault %0d not caught: %s", k, part); bad++; end
    clocks(50);
    e = w.err[check_of[k]];
    clocks(400);
    if (w.err[check_of[k]] != e) begin $display("FAIL check %0d fails without its fault: %s", k, part); bad++; end
  endtask
  task automatic plant_all(input string part, input int last);
    for (int k = 0; k <= last; k++) plant(k, part);
    plant(9, part);
  endtask
  task automatic show(input string part);
    $display("[%0.0f us] %-28s least distance: R3000 %0d, 68030 ce-ce %0d, ce-ce_f %0d, ce_f-next %0d, SCC %0d", $realtime / 1000.0,
             part, w.mn[0], w.mn[1], w.mn[2], w.mn[3], w.mn[4]);
    for (int i = 0; i < 11; i++) w.mn[i] = 999;
  endtask

  // ---------------------------------------------------------- the run
  initial begin
    int sum;
    fault = $test$plusargs("fault");
    program_rom();
    #333 pll_locked = 1'b1;
    clocks(500);
    load();
    until_running("the load");
    show("power-up and load");
    for (int s = 0; s < 8; s++) begin
      @(posedge clk); speed <= 3'(s);
      if (s == 4) begin                       // from here on at 25 MHz
        iop25 <= 1'b1; reset <= 1'b1; clocks(20); reset <= 1'b0; until_running("the 68030's speed");
      end
      clocks(10000);
      plant_all($sformatf("speed %0d", s), 5);
      if (!fault) show($sformatf("speed setting %0d", s));
    end
    if (n_rins < 1000) begin $display("FAIL the R3000 is not running, %0d instructions", n_rins); bad++; end

    // the speed changes at any moment while one fault after the other is planted
    for (int i = 0; i < 3000; i++) begin
      clocks(1 + $urandom % 60); speed <= 3'($urandom);
    end
    if (fault) begin
      bit go;
      go = 1'b1;
      fork
        while (go) begin clocks(1 + $urandom % 60); speed <= 3'($urandom); end
        begin plant_all("speed changing", 5); go = 1'b0; end
      join
    end else show("speed changing, 3000 times");

    for (int i = 0; i < 40; i++) begin
      speed <= 3'(i % 5); iop25 <= 1'($urandom);
      clocks(2000 + $urandom % 50); reset <= 1'b1;
      clocks(1 + $urandom % 400);   reset <= 1'b0;
      clocks(1 + $urandom % 300);                           // sometimes again before it is out
      if (i % 4 == 0) begin reset <= 1'b1; clocks(1); reset <= 1'b0; end
      until_running("a reset");
    end
    if (fault) begin
      for (int k = 0; k <= 4; k++) begin                    // in reset
        @(posedge clk); reset <= 1'b1; clocks(100);
        plant(k, "held in reset");
        reset <= 1'b0; until_running("a reset");
      end
      for (int s = 0; s < 5; s++) begin speed <= 3'(s); for (int k = 6; k <= 8; k++) plant(k, "reset"); end
    end else show("40 resets");

    for (int i = 0; i < 3; i++) begin load(); until_running("a load"); clocks(3000); end
    if (!fault) show("3 loads while running");

    // lock lost at any moment; the clock goes on, or stops and comes back
    for (int i = 0; i < 12; i++) begin
      speed <= 3'(i % 5);
      clocks(3000 + $urandom % 50);
      #(0.1 * ($urandom % 100));
      pll_locked = 1'b0;
      if (i % 3 == 1) begin clk_on = 1'b0; #(50.0 + $urandom % 1000); clk_on = 1'b1; end
      clocks(8);
      if (u_top.por_n || running) begin
        if (u_top.por_n) begin $display("FAIL por_n high without lock"); bad++; end
      end
      if (fault && i < 5) plant(i, "no lock");
      clocks(30 + $urandom % 500);
      if (running) begin $display("FAIL running without lock"); bad++; end
      #(0.1 * ($urandom % 100));
      pll_locked = 1'b1;
      clocks(1000);
      if (running || rom_ok) begin $display("FAIL running on lost boot files"); bad++; end
      load();
      until_running("a lock loss");
    end
    if (!fault) show("12 lock losses");
    clocks(5000);

    sum = 0;
    if (!fault) for (int i = 0; i < 11; i++) begin
      sum += w.err[i];
      $display("  check %0d: %0d times, %0d failed", i, w.n[i], w.err[i]);
      if (w.n[i] == 0) bad++;
    end
    $display("  R3000: %0d ce clocks, %0d instructions, %0d ce clocks waiting for the bus, %0d words, %0d starts", n_rce,
             n_rins, n_rwait, n_rword, n_rstart);
    $display("  68030: %0d accesses, %0d of the SCC", n_iack, n_scc);
    if (!fault && (n_rins < 3000 || n_rwait < 5000 || n_iack < 4000 || n_scc < 100 || n_rstart < 10)) begin
      $display("FAIL too little activity"); bad++;
    end
    if (fault) $display("%s %0d of %0d planted faults caught", bad == 0 && caught == planted ? "PASS" : "FAIL", caught, planted);
    else       $display("%s ce distances, %0d failures", bad == 0 && sum == 0 ? "PASS" : "FAIL", sum);
    $finish;
  end
endmodule
`default_nettype wire
