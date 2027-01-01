// n38_top on timing-checking SDRAM models: boot0-3.rom through ioctl, each
// checked where it lands, an ID ROM picked on the OSD in boot1.rom's place and read back on the R3000 and IOP ports under
// traffic, then memory tests for every client, test-and-set, dropped
// accesses, resets, bandwidth and latency.
//   +sz=0..3     module as hps_io reports it: unknown, 32, 64, 128 MB
//   +speed=n     R3000 speed setting
//   +boot=dir    real boot0-3.rom, else made-up ones
//   +bootn       only the boot file part
//   +bw          only the bandwidth part
`timescale 1ns/1ps
`default_nettype none
`define C u_top.u_core
module tb_shell;
  localparam real TH = 1000.0 / 100.0 / 2.0;
  localparam int  ROM_FULL  = 'h160000;            // the four files, one after the other
  // bootN.rom: where it is in image[], its size
  localparam int  OFF [4] = '{'h0, 'h10000, 'h20000, 'h60000};
  localparam int  SIZE [4] = '{'h10000, 'h100, 'h40000, 'h100000};

  logic clk = 1'b0, clk_pix = 1'b0;
  always #(TH) clk = ~clk;
  always #(1000.0 / 70.714 / 2.0) clk_pix = ~clk_pix;

  int sz = 2, speed = 0;
  int mem = 1;                  // memory wanted: 0 to 3, 16, 32, 48, 80 MB
  string bootdir;
  logic pll_locked = 1'b0, reset = 1'b0;
  logic ld_rom = 1'b0, ld_pick = 1'b0, ld_wr = 1'b0, ld_wait, rom_ok, running;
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
    .clk, .clk_pix, .pix_en(1'b1), .pll_locked, .reset, .cfg_speed(3'(speed)), .cfg_sw1(8'hFF), .cfg_mem(2'(mem)), .cfg_iop25(1'b0), .mem_fits(), .cfg_net(3'd0), .cfg_color(1'b0), .color(), .cfg_dual(2'd0), .fb_vbl(1'b0), .pix_ok(1'b1), .cfg_rot(2'd0), .cfg_vesa(1'b0), .cfg_guard(1'b1), .cfg_cdvol(2'd0), .disk_held(), .fb_mode(), .rot(), .fbp_wr(), .fbp_a(), .fbp_d(),
    .ddr_busy(1'b0), .ddr_dout(64'd0), .ddr_dout_ready(1'b0), .ddr_rd(), .ddr_we(), .ddr_addr(), .ddr_burstcnt(),
    .ddr_din(), .ddr_be(),
    .sdram_sz(sz == 0 ? 16'h0000 : 16'h8000 | 16'(sz)),
    .ld_rom, .ld_file, .ld_pick, .ld_wr, .ld_addr, .ld_data, .ld_wait,
    .img_mounted(4'd0), .img_readonly(1'b0), .img_size(64'd0), .sd_lba, .sd_blk_cnt(sd_bc), .sd_rd, .sd_wr,
    .sd_ack(4'd0), .sd_buff_addr(14'd0), .sd_buff_dout(8'd0), .sd_buff_wr(1'b0), .sd_buff_din(sd_din),
    .rtc(65'd0), .ps2_key(11'd0), .ps2_mouse(25'd0),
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
  wire mod_32 = sz <= 1;  // unknown is tried on a 32 MB module

  sdram_model #(.ROW_BITS(13), .COL_BITS(10), .T_RCD(20.0), .T_RP(20.0), .T_AC2(6.0 + RET), .T_AC3(5.4 + RET),
                .T_OH(2.5 + RET)) chip0 (.clk(m_clk), .cke(m_cke), .a(m_a), .ba(m_ba), .dq(s_dq), .dqml(m_dqml),
    .dqmh(m_dqmh), .ncs(m_ncs || mod_32), .nras(m_nras), .ncas(m_ncas), .nwe(m_nwe));
  sdram_model #(.ROW_BITS(13), .COL_BITS(10), .T_RCD(20.0), .T_RP(20.0), .T_AC2(6.0 + RET), .T_AC3(5.4 + RET),
                .T_OH(2.5 + RET)) chip1 (.clk(m_clk), .cke(m_cke), .a(m_a), .ba(m_ba), .dq(s_dq), .dqml(m_dqml),
    .dqmh(m_dqmh), .ncs(!m_ncs || sz != 3), .nras(m_nras), .ncas(m_ncas), .nwe(m_nwe));
  sdram_model #(.ROW_BITS(13), .COL_BITS(9), .T_RCD(20.0), .T_RP(20.0), .T_AC2(6.0 + RET), .T_AC3(5.4 + RET),
                .T_OH(2.5 + RET)) chips (.clk(m_clk), .cke(m_cke), .a(m_a), .ba(m_ba), .dq(s_dq), .dqml(m_dqml),
    .dqmh(m_dqmh), .ncs(m_ncs || !mod_32), .nras(m_nras), .ncas(m_ncas), .nwe(m_nwe));

  // ---------------------------------------------------------- checks
  int errors = 0;
  task automatic check(input bit ok, input string m);
    if (!ok) begin errors++; $display("  FAILED: %s", m); end
    else $display("  ok: %s", m);
  endtask
  // no client has found an error since the last call
  int err_seen = 0;
  task automatic clean(input string m);
    int e;
    e = `C.c_fs.errors + `C.c_d0.errors + `C.c_d1.errors + `C.c_r.errors + `C.c_im.errors + `C.c_fg.errors;
    check(e == err_seen, m);
    err_seen = e;
  endtask

  // a test-and-set's two halves are neighbours at the SDRAM port
  logic        tr_v = 1'b0;
  logic [26:2] tr_a;
  int          n_tas = 0, bad_tas = 0;
  always @(posedge clk) begin
    if (u_top.u_mem.m_req && u_top.u_mem.m_ack && u_top.u_mem.m_last) begin
      if (tr_v) begin
        n_tas <= n_tas + 1;
        if (!u_top.u_mem.m_we || u_top.u_mem.m_addr != tr_a || u_top.u_mem.m_wdata[31:24] != 8'h80 ||
            u_top.u_mem.m_be != 4'b1000) bad_tas <= bad_tas + 1;
      end
      tr_v <= !tr_v && u_top.u_mem.tas_rd;
      tr_a <= u_top.u_mem.m_addr;
    end
    // every 4 MB of the module belongs to one 4 MB of the machine's map, which
    // is main memory that is fitted or the top, and lies inside the module; the
    // module's size is known from the first load on, and registers start at random
    if (u_top.u_mem.m_req && rom_ok && $time > 1us) begin
      logic [4:0] from, to;
      from = u_top.u_mem.addr[26:22]; to = u_top.u_mem.m_addr[26:22];
      if (own[to] == -1) own[to] <= int'(from);
      else if (own[to] != int'(from)) bad_addr <= bad_addr + 1;
      if (int'(to) >= (sz == 3 ? 32 : sz == 2 ? 16 : 8)) bad_addr <= bad_addr + 1;
      if (from != 5'h1F && int'(from) >= fitted / 4) bad_addr <= bad_addr + 1;
    end
  end
  int own [32] = '{default: -1};
  int bad_addr = 0, fitted;

  // an access that ran to its end was still asked for at the last ack
  int early = 0;
  always @(negedge clk)
    if (chk_req && (u_top.u_mem.c_ack & ~u_top.u_mem.c_req) != '0) early++;
  bit chk_req = 1'b0;

  // ---------------------------------------------------------- the ROM
  logic [7:0] image [ROM_FULL];
  bit kanji;
  int n_waits = 0;
  // bootN.rom, its first bytes, or with junk past its size, as Main sends it
  task automatic load_file(input int n, input int bytes);
    @(posedge clk); ld_rom <= 1'b1; ld_file <= 2'(n);
    repeat (20) @(posedge clk);
    for (int i = 0; i < bytes; i++) begin
      while (ld_wait) begin @(posedge clk); n_waits++; end
      ld_addr <= 27'(i); ld_data <= i < SIZE[n] ? image[OFF[n] + i] : 8'(~i); ld_wr <= 1'b1;
      @(posedge clk); ld_wr <= 1'b0;
      repeat (3 + $urandom % 4) @(posedge clk);
    end
    ld_rom <= 1'b0;
    @(posedge clk);
  endtask
  // Main's order: boot1-3.rom, then boot0.rom
  task automatic load_rom();
    load_file(1, SIZE[1]);
    if (kanji) begin load_file(2, SIZE[2]); load_file(3, SIZE[3]); end
    load_file(0, SIZE[0]);
  endtask
  task automatic idrom_check(input string m);
    bit ok = 1'b1;
    for (int i = 0; i < 256; i++) if (`C.idrom[i] != image[OFF[1] + i]) ok = 1'b0;
    check(ok, m);
  endtask

  // the ID ROM picked on the OSD: boot1.rom with every byte inverted, sent at
  // F index 1, where the top level gives ld_file 0
  function automatic logic [7:0] pick(input int i);
    return ~image[OFF[1] + i];
  endfunction
  task automatic load_pick(input int bytes);
    @(posedge clk); ld_pick <= 1'b1; ld_file <= 2'd0;
    repeat (20) @(posedge clk);
    for (int i = 0; i < bytes; i++) begin
      ld_addr <= 27'(i); ld_data <= i < SIZE[1] ? pick(i) : 8'(~i); ld_wr <= 1'b1;
      @(posedge clk); ld_wr <= 1'b0;
      repeat (3 + $urandom % 4) @(posedge clk);
    end
    ld_pick <= 1'b0;
    @(posedge clk);
  endtask
  // running again within 2 ms, else the bench ends
  task automatic wait_run(input string m);
    for (int t = 0; t < 200_000 && !running; t++) @(posedge clk);
    if (!running) begin
      check(1'b0, m);
      $display("FAIL boot files sz=%0d", sz);
      $finish;
    end
  endtask
  task automatic pick_check(input string m);
    bit ok = 1'b1, ser = 1'b1;
    for (int i = 0; i < 256; i++) if (`C.idrom[i] != pick(i)) ok = 1'b0;
    // the serial number, bytes 14-17 in nibbles
    for (int i = 'h28; i < 'h30; i++) if (`C.idrom[i] != pick(i) || `C.idrom[i] == image[OFF[1] + i]) ser = 1'b0;
    check(ok && ser, m);
  endtask

  function automatic logic [31:0] word(input int i);
    return {image[4*i], image[4*i+1], image[4*i+2], image[4*i+3]};
  endfunction

  localparam logic [26:2] EPROM = 25'h1F00000, IOPRAM = 25'h1F40000, FBMEM = 25'h1F80000,
                          KANJI = 25'h1FA0000, FONTS = 25'h1FC0000;

  // the kanji ROM on the raster engine's port, beside the DMACs
  task automatic kanji_check();
    for (int i = 0; i < 65536; i++) `C.c_fg.refmem[KANJI + 25'(i)] = word('h8000 + i);
    for (int i = 0; i < 65536; i += 8) `C.c_fg.rd_check(KANJI + 25'(i), 8);
    for (int i = 0; i < 262144; i += 37) `C.c_fg.refmem[FONTS + 25'(i)] = word('h18000 + i);
    for (int i = 0; i < 262144; i += 37) `C.c_fg.rd_check(FONTS + 25'(i), 1);
  endtask

  task automatic readback();
    for (int i = 0; i < 16384; i++) begin
      `C.c_r.refmem[EPROM + 25'(i)] = word(i);
      `C.c_im.refmem[EPROM + 25'(i)] = word(i);
    end
    fork
      for (int i = 0; i < 16384; i += 4) `C.c_r.rd_check(EPROM + 25'(i), 4);
      for (int i = 0; i < 8192; i++) `C.c_im.rd_check(EPROM + 25'(2 * i), 2);
      `C.c_d0.traffic(25'h0100000, 256, 6000, 1, 50, 0);
      `C.c_d1.traffic(25'h0200000, 256, 6000, 1, 50, 0);
      `C.c_fs.traffic_ro(FBMEM, 3000);
      `C.c_fg.traffic(FBMEM, 512, 4000, 8, 50, 0);
    join
  endtask

  // ---------------------------------------------------------- mailboxes
  // Bits 31:24 are the flag: 80 empty, 00 full; the value is in 23:0. Two
  // writers fill a mailbox when it is empty; both CPUs empty them by
  // test-and-set. Every value must come out once, and stay in 23:0.
  localparam logic [26:2] MBOX0 = 25'h0000400, MBOX1 = 25'h0000402, LOCKW = 25'h0000404, COUNT = 25'h0000500;
  int seen [2][logic [31:0]];
  bit mb_run;
  int n_mail = 1500, bad_low = 0;

  task automatic drain(input bit iop);
    int k;
    logic [31:0] v;
    while (mb_run) begin
      k = int'($urandom % 2);
      if (iop) begin `C.c_im.xfer(0, 1, k != 0 ? MBOX1 : MBOX0, 4'hF, 0, 1); v = `C.c_im.buf8[0]; end
      else     begin `C.c_r.xfer(0, 1, k != 0 ? MBOX1 : MBOX0, 4'hF, 0, 1);  v = `C.c_r.buf8[0];  end
      if (!v[31]) begin
        if (seen[k].exists(v)) seen[k][v]++;
        else seen[k][v] = 1;
      end
      if (iop) for (int j = int'($urandom % 12); j > 0; j--) `C.c_im.step();
    end
  endtask

  localparam logic [31:0] LOW = 32'h00ABCDEF;       // the lock word's other bytes
  task automatic locked_count(input bit iop, input int n);
    logic [31:0] v;
    for (int i = 0; i < n; i++) begin
      if (iop) begin
        do begin
          `C.c_im.xfer(0, 1, LOCKW, 4'hF, 0, 1);
          if (`C.c_im.buf8[0][23:0] != LOW[23:0]) bad_low++;
        end while (`C.c_im.buf8[0][31]);
        `C.c_im.xfer(0, 0, COUNT, 4'hF, 0, 1); v = `C.c_im.buf8[0];
        `C.c_im.xfer(1, 0, COUNT, 4'hF, v + 1, 1);
        `C.c_im.xfer(1, 1, LOCKW, 4'hF, 0, 1);
      end else begin
        do begin
          `C.c_r.xfer(0, 1, LOCKW, 4'hF, 0, 1);
          if (`C.c_r.buf8[0][23:0] != LOW[23:0]) bad_low++;
        end while (`C.c_r.buf8[0][31]);
        `C.c_r.xfer(0, 0, COUNT, 4'hF, 0, 1); v = `C.c_r.buf8[0];
        `C.c_r.xfer(1, 0, COUNT, 4'hF, v + 1, 1);
        `C.c_r.xfer(1, 1, LOCKW, 4'hF, 0, 1);
      end
    end
  endtask

  task automatic fill0();
    for (int i = 1; i <= n_mail; i++) begin
      do `C.c_d0.xfer(0, 0, MBOX0, 4'hF, 0, 1); while (`C.c_d0.buf8[0][31:24] != 8'h80);
      if (int'(`C.c_d0.buf8[0][23:0]) != i - 1) bad_low++;
      `C.c_d0.xfer(1, 0, MBOX0, 4'hF, i, 1);
    end
  endtask
  task automatic fill1();
    for (int i = 1; i <= n_mail; i++) begin
      do `C.c_fg.xfer(0, 0, MBOX1, 4'hF, 0, 1); while (`C.c_fg.buf8[0][31:24] != 8'h80);
      if (int'(`C.c_fg.buf8[0][23:0]) != i - 1) bad_low++;
      `C.c_fg.xfer(1, 0, MBOX1, 4'hF, i, 1);
    end
  endtask

  // a lock whose release is lost would be waited for for ever
  realtime lock_end = 0.0;
  always @(posedge clk) if (lock_end != 0.0 && $realtime > lock_end) begin
    $display("  FAILED: the lock comes free");
    $display("FAIL shell sz=%0d speed=%0d", sz, speed);
    $finish;
  end

  task automatic test_tas();
    int lost;
    logic [31:0] o, p, q, t;
    `C.c_d0.xfer(1, 0, LOCKW, 4'hF, 32'h12345678, 1);
    `C.c_im.xfer(0, 1, LOCKW, 4'hF, 0, 1);            o = `C.c_im.buf8[0];
    `C.c_im.xfer(0, 0, LOCKW, 4'hF, 0, 1);            p = `C.c_im.buf8[0];
    `C.c_r.xfer(1, 1, LOCKW, 4'hF, 32'h05FFFFFF, 1);
    `C.c_r.xfer(0, 1, LOCKW, 4'hF, 0, 1);             q = `C.c_r.buf8[0];
    `C.c_im.xfer(1, 1, LOCKW, 4'h7, 32'h00000000, 1);
    `C.c_r.xfer(0, 1, LOCKW, 4'hF, 0, 4);             // a burst is a plain read
    `C.c_r.xfer(0, 0, LOCKW, 4'hF, 0, 1);             t = `C.c_r.buf8[0];
    check(o == 32'h12345678 && p == 32'h80345678 && q == 32'h05345678 && t == 32'h80345678,
          $sformatf("test-and-set acts on bits 31:24 only (%08h %08h %08h %08h)", o, p, q, t));

    `C.c_d0.xfer(1, 0, MBOX0, 4'hF, 32'h80000000, 1);
    `C.c_d0.xfer(1, 0, MBOX1, 4'hF, 32'h80000000, 1);
    mb_run = 1'b1;
    fork
      begin
        fork fill0(); fill1(); join
        #40000;
        mb_run = 1'b0;
      end
      drain(0);
      drain(1);
      while (mb_run) `C.c_fs.xfer(0, 0, MBOX0, 4'hF, 0, 1 + int'($urandom % 8));
      while (mb_run) begin
        `C.c_d1.xfer(0, 0, MBOX1, 4'hF, 0, 1);
        for (int j = int'($urandom % 40); j > 0; j--) @(posedge clk);
      end
    join
    lost = 0;
    for (int k = 0; k < 2; k++)
      for (int i = 1; i <= n_mail; i++)
        if (!seen[k].exists(i) || seen[k][i] != 1) lost++;
    check(lost == 0, $sformatf("%0d values through two mailboxes, each once (%0d wrong)", 2 * n_mail, lost));
    if (lost != 0) begin             // the lock test could wait for ever
      $display("FAIL shell sz=%0d speed=%0d", sz, speed);
      $finish;
    end

    `C.c_d0.xfer(1, 0, LOCKW, 4'hF, LOW, 1);
    `C.c_d0.xfer(1, 0, COUNT, 4'hF, 0, 1);
    lock_end = $realtime + 20ms;
    fork
      locked_count(0, 800);
      locked_count(1, 800);
      `C.c_fg.traffic(25'h0300000, 64, 8000, 8, 50, 0);
      `C.c_d1.traffic(25'h0200000, 64, 4000, 1, 50, 0);
    join
    lock_end = 0.0;
    `C.c_d0.xfer(0, 0, COUNT, 4'hF, 0, 1);
    check(`C.c_d0.buf8[0] == 1600, $sformatf("counter under the lock: %0d of 1600", `C.c_d0.buf8[0]));
    check(bad_low == 0, $sformatf("bits 23:0 survive locking and release (%0d wrong)", bad_low));
    check(bad_tas == 0 && n_tas > 3000, $sformatf("%0d test-and-sets, %0d split", n_tas, bad_tas));
  endtask

  // ---------------------------------------------------------- bandwidth
  bit bw;
  localparam int NS = 1000;
  real t0;
  int lines, late, worst_line;

  task automatic clear_all();
    `C.c_fs.clear_stats(); `C.c_d0.clear_stats(); `C.c_d1.clear_stats();
    `C.c_r.clear_stats();  `C.c_im.clear_stats(); `C.c_fg.clear_stats();
    t0 = $realtime; lines = 0; late = 0; worst_line = 0;
  endtask

  task automatic show1(input string nm, input int words, input int acc, input int mx, input longint sum, input int bpa);
    if (acc > 0)
      $display("    %-12s %6.2f MB/s  latency mean %5.1f max %4d clocks (%0.2f us)", nm,
               real'(words) * real'(bpa) / ($realtime - t0) * 1000.0, real'(sum) / real'(acc), mx, real'(mx) / 100.0);
  endtask
  task automatic show(input string nm);
    $display("  %s", nm);
    show1("scan-out", `C.c_fs.n_words, `C.c_fs.n_acc, `C.c_fs.lat_max, `C.c_fs.lat_sum, 4);
    show1("DMAC 0", `C.c_d0.n_words, `C.c_d0.n_acc, `C.c_d0.lat_max, `C.c_d0.lat_sum, 1);
    show1("DMAC 1", `C.c_d1.n_words, `C.c_d1.n_acc, `C.c_d1.lat_max, `C.c_d1.lat_sum, 1);
    show1("R3000", `C.c_r.n_words, `C.c_r.n_acc, `C.c_r.lat_max, `C.c_r.lat_sum, 4);
    show1("IOP", `C.c_im.n_words, `C.c_im.n_acc, `C.c_im.lat_max, `C.c_im.lat_sum, 4);
    show1("raster", `C.c_fg.n_words, `C.c_fg.n_acc, `C.c_fg.lat_max, `C.c_fg.lat_sum, 4);
  endtask

  // loads, each until bw drops. gap: clocks between accesses
  task automatic l_r(input int nb, input int gap);
    while (bw) begin
      `C.c_r.xfer($urandom % 4 == 0, 0, {5'd0, 20'($urandom)} & ~25'h3, 4'hF, $urandom, nb);
      for (int j = 0; j < gap; j++) `C.c_r.step();
    end
  endtask
  task automatic l_im(input int nb, input int gap);
    while (bw) begin
      `C.c_im.xfer($urandom % 4 == 0, 0, IOPRAM + 25'($urandom % 65536), 4'hF, $urandom, nb);
      for (int j = 0; j < gap; j++) @(posedge clk);
    end
  endtask
  task automatic l_fg(input int nb, input int gap);
    while (bw) begin
      `C.c_fg.xfer($urandom % 2 == 0, 0, FBMEM + 25'($urandom % 65536), 4'hF, $urandom, nb);
      for (int j = 0; j < gap; j++) @(posedge clk);
    end
  endtask
  task automatic l_d(input bit one, input int gap);
    while (bw) begin
      if (one) `C.c_d1.xfer(1, 0, 25'h0040000 + 25'($urandom % 4096), 4'h8, $urandom, 1);
      else     `C.c_d0.xfer(1, 0, 25'h0050000 + 25'($urandom % 4096), 4'h8, $urandom, 1);
      for (int j = 0; j < gap; j++) @(posedge clk);
    end
  endtask
  // 26 words a line of 1500 clocks (1106 pixels at 70.714 MHz)
  task automatic l_fs();
    longint c0;
    while (bw) begin
      c0 = `C.c_fs.cyc;
      for (int i = 0; i < 4; i++) `C.c_fs.xfer(0, 0, FBMEM + 25'(64 * (lines % 1024) + 8 * i), 4'hF, 0, i == 3 ? 2 : 8);
      lines++;
      if (int'(`C.c_fs.cyc - c0) > worst_line) worst_line = int'(`C.c_fs.cyc - c0);
      if (`C.c_fs.cyc - c0 > 1500) late++;
      while (`C.c_fs.cyc - c0 < 1500 && bw) @(posedge clk);
    end
  endtask
  task automatic timed(input real us);
    clear_all();
    bw = 1'b1;
    fork begin #(us * 1000.0); bw = 1'b0; end join_none
    #1;
  endtask

  task automatic bandwidth();
    timed(300.0); l_r(4, 0);                show("R3000 alone, 4-word refills and writes");
    timed(300.0); l_im(1, 0);               show("IOP alone, one word at a time");
    timed(300.0); while (bw) `C.c_fs.xfer(0, 0, FBMEM + 25'(8 * ($urandom % 1024)), 4'hF, 0, 8);
                                            show("8-word reads alone: the port's limit");
    timed(300.0); l_d(0, 0);                show("DMAC alone, one byte at a time");
    timed(1500.0);
    fork l_fs(); l_d(0, 10); l_d(1, 60); l_r(4, 8); l_im(1, 12); l_fg(1, 60); join
    show("a busy machine");
    $display("    scan-out line fetch at worst %0d of 1500 clocks, %0d late of %0d", worst_line, late, lines);
    check(late == 0, "no late scan-out line");
    timed(1500.0);
    fork l_fs(); l_d(0, 0); l_d(1, 0); l_r(4, 0); l_im(1, 0); l_fg(8, 0); join
    show("every client asking all the time");
    $display("    scan-out line fetch at worst %0d of 1500 clocks, %0d late of %0d", worst_line, late, lines);
    check(late == 0, "no late scan-out line");
    check(`C.c_r.lat_max < 400 && `C.c_im.lat_max < 400 && `C.c_fg.lat_max < 400 &&
          `C.c_d0.lat_max < 400 && `C.c_d1.lat_max < 400, "no client waits 400 clocks");
    check(`C.c_r.n_acc * 2 > `C.c_im.n_acc && `C.c_im.n_acc * 2 > `C.c_r.n_acc, "the CPUs get like shares");
  endtask

  // ---------------------------------------------------------- main
  int cl_err, ch_err, acts;
  longint k0;
  logic [15:0] h0, h1;
  initial begin
    void'($value$plusargs("sz=%d", sz));
    void'($value$plusargs("speed=%d", speed));
    void'($value$plusargs("mem=%d", mem));
    fitted = mem == 1 && sz >= 2 ? 32 : mem == 2 && sz >= 2 ? 48 : mem == 3 && sz == 3 ? 80 : 16;
    void'($value$plusargs("mail=%d", n_mail));
    kanji = sz == 1 || sz == 2;
    for (int i = 0; i < ROM_FULL; i++) image[i] = 8'((i * 73) ^ (i >> 8) ^ (i >> 5));
    if ($value$plusargs("boot=%s", bootdir)) begin
      logic [7:0] part ['h100000];
      for (int n = 0; n < 4; n++) begin
        int fd, got;
        fd = $fopen($sformatf("%s/boot%0d.rom", bootdir, n), "rb");
        got = fd != 0 ? $fread(part, fd) : 0;
        if (fd != 0) $fclose(fd);
        if (n < 2 && got != SIZE[n]) $fatal(1, "cannot read %s/boot%0d.rom", bootdir, n);
        if (n == 2) kanji = got == SIZE[n];
        else if (n == 3 && kanji && got != SIZE[n]) $fatal(1, "boot2.rom without boot3.rom");
        for (int i = 0; i < got; i++) image[OFF[n] + i] = part[i];
      end
    end
    repeat (10) @(posedge clk);
    pll_locked = 1'b1;
    repeat (50) @(posedge clk);

    load_file(0, SIZE[0]);
    repeat (2000) @(posedge clk);
    check(!rom_ok && !running, "boot0.rom without boot1.rom leaves the machine in reset");
    load_file(1, SIZE[1] - 1);
    repeat (2000) @(posedge clk);
    check(!rom_ok && !running, "boot1.rom one byte short leaves the machine in reset");
    load_file(1, SIZE[1]);
    check(rom_ok, "boot0.rom and boot1.rom are in");
    load_file(0, SIZE[0] - 1);
    repeat (2000) @(posedge clk);
    check(!rom_ok && !running, "boot0.rom one byte short leaves the machine in reset");
    load_rom();
    check(rom_ok, kanji ? "boot0-3.rom" : "boot0.rom and boot1.rom, no kanji and font ROMs");
    wait (running);
    check(16 * (int'(u_top.bank) + 1) == fitted, $sformatf("size %0d asked, module %0d: fitted %0d MB, %0d expected",
                                                           mem, sz, 16 * (int'(u_top.bank) + 1), fitted));
    idrom_check("boot1.rom is the ID ROM");
    // the second word of the EPROM, where the chips hold it: base + 4
    if (mod_32) begin
      k0 = {38'd0, 2'd3, 13'h1000, 9'd2};
      h0 = chips.mem[k0]; h1 = chips.mem[k0 + 1];
    end else begin
      k0 = {38'd0, 2'd3, 13'h1000, 1'b1, 9'd2} & 64'h1FFFFFF;
      h0 = chip0.mem[k0]; h1 = chip0.mem[k0 + 1];
    end
    check({h1, h0} == word(1), $sformatf("the EPROM is at %s in the module", mod_32 ? "1C00000" : "3C00000"));
    $display("  %0d clocks of ioctl_wait", n_waits);

    if (!$test$plusargs("bw")) begin
      readback();
      clean("boot0.rom: the EPROM read on both CPU ports under traffic");
      if (kanji) begin kanji_check(); clean("boot2.rom: kanji ROM at 7E80000, boot3.rom: fonts at 7F00000"); end

      // each file again with 1 KB of junk past its size: only its own region changes,
      // and the machine is reset by each load. boot0.rom last: its junk lies where
      // boot.rom had the ID ROM.
      for (int k = 1; k <= 4; k++) begin
        int n; n = k % 4;
        if (n >= 2 && !kanji) continue;
        load_file(n, SIZE[n] + 'h400);
        check(!running, $sformatf("a boot%0d.rom load resets the machine", n));
        wait (running);
      end
      idrom_check("ID ROM after loads with junk past each file's size");

      // a picked ID ROM: it resets the machine and is the ID ROM, a boot1.rom
      // load after it changes nothing, one byte short holds the machine in reset
      load_pick(SIZE[1] + 'h400);
      check(!running, "a picked ID ROM resets the machine");
      wait_run("running after a picked ID ROM");
      pick_check("the picked ID ROM, its serial number too, with junk past its size");
      load_file(1, SIZE[1]);
      wait_run("running after boot1.rom");
      pick_check("boot1.rom after a picked ID ROM leaves it");
      load_pick(SIZE[1] - 1);
      repeat (2000) @(posedge clk);
      check(!rom_ok && !running, "a picked ID ROM one byte short leaves the machine in reset");
      load_pick(SIZE[1]);
      wait_run("running after the picked ID ROM in whole");
      pick_check("the picked ID ROM loaded again");
      readback();
      clean("EPROM after a picked ID ROM");
      readback();
      clean("EPROM after loads with junk past each file's size");
      if (kanji) begin kanji_check(); clean("kanji and font ROMs after loads with junk past each file's size"); end
      if ($test$plusargs("bootn")) begin
        // core loads again, in Main's order: a remembered pick, then boot1-3.rom
        // and boot0.rom; the next load without a pick has boot1.rom's ID ROM
        for (int k = 0; k < 2; k++) begin
          pll_locked = 1'b0;
          repeat (20) @(posedge clk);
          // the chips start again, as at a core load: init, no refresh owed
          chip0.init_done = 1'b0; chip0.pall_done = 1'b0; chip0.init_refs = 0; chip0.mode_set = 1'b0;
          chip1.init_done = 1'b0; chip1.pall_done = 1'b0; chip1.init_refs = 0; chip1.mode_set = 1'b0;
          chips.init_done = 1'b0; chips.pall_done = 1'b0; chips.init_refs = 0; chips.mode_set = 1'b0;
          pll_locked = 1'b1;
          repeat (20) @(posedge clk);
          if (k == 0) load_pick(SIZE[1]);
          load_rom();
          wait_run("running after a core load");
          if (k == 0) pick_check("a pick sent before boot1.rom at a core load is kept");
          else        idrom_check("boot1.rom is the ID ROM at a core load without a pick");
        end
        if (errors == 0) $display("PASS boot files sz=%0d", sz);
        else             $display("FAIL boot files sz=%0d: %0d checks", sz, errors);
        $finish;
      end

      // every client over its own block, main memory and the top 4 MB
      fork
        begin `C.c_r.traffic(25'h0000800, 600, 3000, 8, 40, 0); `C.c_r.traffic({u_top.bank, 22'h3FFF00}, 256, 1500, 8, 40, 9); end
        begin `C.c_im.traffic(25'h0000C00, 600, 3000, 8, 40, 0); `C.c_im.traffic(IOPRAM, 600, 3000, 8, 40, 9);
              if (fitted == 80) `C.c_im.traffic(25'h0F00000, 600, 3000, 8, 40, 9); end
        `C.c_d0.traffic(25'h0001000, 600, 6000, 1, 40, 5);
        `C.c_d1.traffic(25'h0001400, 600, 6000, 1, 40, 5);
        `C.c_fg.traffic(FBMEM + 25'h4000, 600, 6000, 8, 40, 5);
        `C.c_fs.traffic_ro(FBMEM, 4000);
      join

      // past the fitted memory: ones, nothing written, no SDRAM access
      repeat (50) @(posedge clk);
      begin
        logic [26:2] a [6];
        bit ones;
        a[0] = {u_top.bank + 3'd1, 22'd0};
        a[1] = {u_top.bank + 3'd1, 22'h3FFFF0};
        a[2] = fitted < 64 ? 25'h0F00000 : 25'h1800000;        // where the EPROM is in a large module
        a[3] = fitted < 64 ? 25'h0FC0000 : 25'h1BFFFF0;
        a[4] = 25'h1700000;
        a[5] = 25'h1EFFFFF;
        ones = 1'b1;
        acts = chip0.n_act + chip1.n_act + chips.n_act;
        for (int i = 0; i < 6; i++) begin
          `C.c_im.xfer(1, 0, a[i], 4'hF, 32'h12345678, 1);
          `C.c_im.xfer(0, 0, a[i], 4'hF, 0, 5);
          for (int j = 0; j < 5; j++) if (`C.c_im.buf8[j] != '1) ones = 1'b0;
          `C.c_im.xfer(0, 1, a[i], 4'hF, 0, 1);
          if (`C.c_im.buf8[0] != '1) ones = 1'b0;
        end
        check(ones, "past the fitted memory: ones");
        check(acts == chip0.n_act + chip1.n_act + chips.n_act, "and no SDRAM access");
      end
      // main memory that lies beside the EPROM in a 128 MB module
      if (fitted == 80) begin
        `C.c_im.xfer(1, 0, 25'h0F00001, 4'hF, 32'h89ABCDEF, 1);
        repeat (50) @(posedge clk);
        check({chip1.mem[k0 + 1], chip1.mem[k0]} == 32'h89ABCDEF, "3C00004 is at 7C00004 in the module");
        check(own[5'h1F] == 5'h0F && own[5'h0F] == 5'h1F, "the two 4 MB blocks have changed places");
      end
      begin
        int lost;
        lost = 0;
        `C.c_im.xfer(1, 0, 25'h0020000, 4'hF, 32'h0BADCAFE, 1);
        for (int i = 4; i < fitted; i += 4) `C.c_im.xfer(1, 0, 25'((i << 18) + 'h20000), 4'hF, 32'h5EED0000 + i, 1);
        for (int i = 4; i < fitted; i += 4) begin
          `C.c_im.xfer(0, 0, 25'((i << 18) + 'h20000), 4'hF, 0, 1);
          if (`C.c_im.buf8[0] != 32'h5EED0000 + i) lost++;
        end
        `C.c_im.xfer(0, 0, 25'h0020000, 4'hF, 0, 1);
        check(lost == 0 && `C.c_im.buf8[0] == 32'h0BADCAFE, "each 4 MB of main memory keeps its own word");
      end
      readback();
      clean("the EPROM is unchanged");
      if (kanji) begin kanji_check(); clean("the kanji ROM is unchanged"); end

      test_tas();

      // accesses dropped part way, then the same clients check data
      for (int i = 0; i < 400; i++) begin
        `C.r_stop = 1'b1;
        fork
          `C.c_r.abandon(EPROM + 25'($urandom % 16000), 4, 1 + int'($urandom % 6));
          `C.c_im.abandon(IOPRAM + 25'($urandom % 500), 1 + int'($urandom % 8), 1 + int'($urandom % 30));
          `C.c_fg.abandon(FBMEM + 25'h4000 + 25'($urandom % 500), 8, 1 + int'($urandom % 30));
          `C.c_d0.traffic(25'h0001000, 600, 5, 1, 40, 5);
        join
        `C.r_stop = 1'b0;
        repeat (2) `C.c_r.step();
        fork
          `C.c_r.rd_check(EPROM + 25'(4 * ($urandom % 4000)), 4);
          `C.c_im.rd_check(IOPRAM + 25'($urandom % 500), 8);
          `C.c_fg.rd_check(FBMEM + 25'h4000 + 25'($urandom % 500), 8);
        join
      end
      clean("dropped accesses");

      // resets: a short request, then another load; memory stays
      @(posedge clk); reset <= 1'b1; @(posedge clk); reset <= 1'b0;
      repeat (20) @(posedge clk);
      check(!running, "a one-clock reset request resets");
      wait (running);
      load_file(0, SIZE[0]);
      wait (running);
      `C.c_r.traffic(25'h0000800, 600, 500, 8, 0, 0);
      `C.c_im.traffic(25'h0000C00, 600, 500, 8, 0, 0);
      clean("memory kept through a reset and a load");
    end

    chk_req = 1'b1;
    bandwidth();
    chk_req = 1'b0;
    check(early == 0, $sformatf("clients hold their request to the last ack (%0d not)", early));

    repeat (50) @(posedge clk);
    cl_err = `C.c_fs.errors + `C.c_d0.errors + `C.c_d1.errors + `C.c_r.errors + `C.c_im.errors + `C.c_fg.errors;
    ch_err = chip0.errors + chip1.errors + chips.errors;
    check(cl_err == 0, $sformatf("client data and last flags (%0d errors)", cl_err));
    check(ch_err == 0, $sformatf("SDRAM timing (%0d errors)", ch_err));
    check(bad_addr == 0, $sformatf("addresses at the SDRAM port (%0d bad)", bad_addr));
    if (errors == 0) $display("PASS shell sz=%0d speed=%0d", sz, speed);
    else             $display("FAIL shell sz=%0d speed=%0d: %0d checks", sz, speed, errors);
    $finish;
  end
endmodule
`default_nettype wire
