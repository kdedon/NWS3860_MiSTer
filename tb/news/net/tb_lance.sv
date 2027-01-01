// The path from the LANCE's memory to Main and back through the whole of
// n38_top. The 68030 is a bus-cycle model that does what NEWS-OS's I/O
// processor does with the chip (mrx: lance_start, lance_init, lance_transmit,
// lance_receive, lance_intr): the same memory map, rings, initialisation
// block and register values. PASS or FAIL.   +seed=n
//   The hard disk is read and written all along, with blocks through the area
//   of DDR3 that CONF_STR names, by a Main at random speed. +repo= the source.
//   +color   the NWB-225A, which scans out of the same DDR3, not the NWB-512
`timescale 1ns/1ps
`default_nettype none
module tb_lance;
  localparam logic [28:0] BASE = 29'h0608_0000;
  logic clk = 1'b0; always #(1000.0 / 100.0 / 2.0) clk = ~clk;
  logic pll_locked = 1'b0, reset = 1'b0, ld_rom = 1'b0, ld_wr = 1'b0, ld_wait, rom_ok, running;
  logic [1:0] ld_file = 2'd0;
  logic [2:0]  cfg_net = 3'd0;
  logic        color;
  initial color = $test$plusargs("color");
  logic [26:0] ld_addr = '0;
  logic [7:0]  ld_data = '0;
  logic        ddr_busy, ddr_dout_ready, ddr_rd, ddr_we;
  logic [7:0]  ddr_burstcnt, ddr_be;
  logic [28:0] ddr_addr;
  logic [63:0] ddr_dout, ddr_din;
  wire         s_clk, s_cke, s_dqml, s_dqmh, s_ncs, s_nras, s_ncas, s_nwe;
  wire  [12:0] s_a;
  wire  [1:0]  s_ba;
  tri   [15:0] s_dq;

  n38_top u_top (
    .clk, .clk_pix(clk), .pix_en(1'b1), .pll_locked, .reset, .cfg_speed(3'd0), .cfg_sw1(8'hFF), .mem_fits(), .cfg_mem(2'd0), .cfg_iop25(1'b0), .cfg_color(color), .color(), .cfg_dual(2'd0), .cfg_rot(2'd0), .cfg_vesa(1'b0), .fb_mode(), .rot(), .fbp_wr(), .fbp_a(), .fbp_d(), .cfg_net,
    .cfg_three(1'b0), .cfg_wide(1'b0), .cfg_hdmi_b(1'b0), .ld_pick(1'b0),
    .sdram_sz(16'h8002), .ld_rom, .ld_file, .ld_wr, .ld_addr, .ld_data, .ld_wait,
    .img_mounted, .img_readonly(1'b0), .img_size(64'(512 * BLOCKS)), .sd_lba, .sd_blk_cnt, .sd_rd, .sd_wr,
    .sd_ack, .sd_buff_addr(14'd0), .sd_buff_dout(8'd0), .sd_buff_wr(1'b0), .sd_buff_din(),
    .rtc(65'd0), .ps2_key(11'd0), .ps2_mouse(25'd0),
    .uart_rxd(1'b1), .uart_cts_n(1'b0), .uart_txd(), .uart_rts_n(),
    .ce_pix(), .vid_hs(), .vid_vs(), .vid_de(), .vid_r(), .vid_g(), .vid_b(), .leds(), .rom_ok, .running,
    .ddr_busy, .ddr_burstcnt, .ddr_addr, .ddr_dout, .ddr_dout_ready, .ddr_rd, .ddr_din, .ddr_be, .ddr_we,
    .sdram_clk(s_clk), .sdram_cke(s_cke), .sdram_a(s_a), .sdram_ba(s_ba), .sdram_dq(s_dq), .sdram_dqml(s_dqml),
    .sdram_dqmh(s_dqmh), .sdram_ncs(s_ncs), .sdram_nras(s_nras), .sdram_ncas(s_ncas), .sdram_nwe(s_nwe));
  sdram_model #(.ROW_BITS(13), .COL_BITS(10), .T_RCD(20.0), .T_RP(20.0), .T_AC2(8.0), .T_AC3(7.4), .T_OH(4.5)) chip (
    .clk(s_clk), .cke(s_cke), .a(s_a), .ba(s_ba), .dq(s_dq), .dqml(s_dqml), .dqmh(s_dqmh), .ncs(s_ncs),
    .nras(s_nras), .ncas(s_ncas), .nwe(s_nwe));
  net_host #(.BASE(BASE)) host (.*);
  `define IOP u_top.u_core.u_iop
  `define SCSI u_top.u_core.g_scsi[0].u_scsi

  // ------------------------------------------------------------ the disk and its Main
  localparam int BLOCKS = 4096;
  logic [2:0]       img_mounted = '0, sd_rd, sd_wr, sd_ack = '0;
  logic [2:0][31:0] sd_lba;
  logic [2:0][5:0]  sd_blk_cnt;
  logic [28:0]      area;
  logic [7:0]       image [BLOCKS * 512], want [BLOCKS * 512];
  int               n_sd = 0, n_cmd = 0, n_cut = 0;
  logic             disk_on = 1'b0, sure [BLOCKS];
  // the area as Main reads it from the first line of CONF_STR
  initial begin
    int f, v; string s, repo;
    area = '0; f = 0;
    if ($value$plusargs("repo=%s", repo)) f = $fopen({repo, "/NWS3860.sv"}, "r");
    while (f != 0 && $fgets(s, f) != 0) begin
      for (int i = 0; i + 12 < s.len(); i++) if (area == '0 && s.substr(i, i + 3) == ";DSK") if ($sscanf(s.substr(i + 4, i + 11), "%h", v) == 1) area = 29'(v >> 3);
    end
    if (area == '0) host.bad("no DSK area in CONF_STR"); else $display("disk area %h", area);
  end
  function automatic logic [7:0] get(input int i); logic [63:0] w; w = host.rd64(area + 29'h200 + 29'(i / 8)); return w[8 * (i % 8) +: 8]; endfunction
  initial forever begin
    logic [63:0] rq, w; int n, l;
    @(posedge clk);
    // before the lock the outputs are the flops' random start, which the FPGA's are not
    if (pll_locked && (sd_rd[0] || sd_wr[0])) begin
      n = (int'(sd_blk_cnt[0]) + 1) * 512; l = int'(sd_lba[0]) * 512;
      // Main may look at once: the request is in DDR3 before it is asked for
      rq = host.rd64(area + 29'd1);
      if ({rq[63:56], rq[43:0]} != {8'hD5, 1'b0, 3'd0, sd_wr[0], sd_rd[0], sd_blk_cnt[0], sd_lba[0]})
        host.bad($sformatf("disk asked for before its request %h is in DDR3", rq));
      repeat ($urandom_range(29) == 0 ? $urandom_range(60000) : $urandom_range(3000)) @(posedge clk);
      rq = host.rd64(area + 29'd1);
      if ({rq[63:56], rq[43:0]} != {8'hD5, 1'b0, 3'd0, sd_wr[0], sd_rd[0], sd_blk_cnt[0], sd_lba[0]}) begin
        host.bad($sformatf("disk request %h at %h", rq, area)); n_sd++;
      end else if (sd_wr[0] && !rq[44]) host.bad("write without its data in DDR3");
      for (int i = 0; i < n; i++)
        if (sd_wr[0]) image[l + i] = get(i);
        else begin
          w = host.rd64(area + 29'h200 + 29'(i / 8)); w[8 * (i % 8) +: 8] = image[l + i]; host.mem[area + 29'h200 + 29'(i / 8)] = w;
        end
      host.mem[area] = rq; n_sd++;
      @(posedge clk); sd_ack[0] <= 1'b1; repeat (6) @(posedge clk); sd_ack[0] <= 1'b0; repeat (200) @(posedge clk);
    end
  end
  // the only words that the disks may write
  int w_left = 0; logic [28:0] w_at;
  always @(posedge clk) if (host.cyc > 3 && ddr_we && !ddr_busy) begin
    logic [28:0] a; a = w_left == 0 ? ddr_addr : w_at;
    w_left = w_left == 0 ? int'(ddr_burstcnt) - 1 : w_left - 1; w_at = a + 29'd1;
    if (!host.in_ring(a) && !(color && a[28:18] == 11'h184) && !(a[28:10] == area[28:10] && (a[9:0] < 10'd2 || a[9])))
      host.bad($sformatf("write to %h", a));
  end
  logic por = 1'b0;                 // the ROM is in, the machine has run
  // commands one after another; after a cut write the blocks are the old or the new ones
  initial begin
    logic [7:0] cdb [10], st; logic ok, w; int lba, n, e; logic first;
    for (int i = 0; i < BLOCKS * 512; i++) begin image[i] = 8'($urandom); want[i] = image[i]; end
    for (int i = 0; i < BLOCKS; i++) sure[i] = 1;
    wait (por); repeat (20) @(posedge clk); img_mounted <= 3'b001; @(posedge clk); img_mounted <= '0; first = 1;
    forever begin
      @(posedge clk);
      if (running && disk_on) begin
        w = !first && $urandom_range(1) == 1; first = 0;
        n = $urandom_range(5) == 0 ? $urandom_range(1, 100) : $urandom_range(1, 12); lba = $urandom_range(0, BLOCKS - n);
        cdb = '{w ? 8'h2A : 8'h28, 8'd0, 8'(lba >> 24), 8'(lba >> 16), 8'(lba >> 8), 8'(lba), 8'd0, 8'(n >> 8), 8'(n), 8'd0};
        if (w) for (int i = 0; i < n * 512; i++) `SCSI.data[i] = 8'($urandom);
        `SCSI.cmd(0, cdb, n * 512, ok, st);
        if (!ok && running) host.bad($sformatf("disk command %0d + %0d, write %0d: not finished", lba, n, w));
        else if (!ok) begin n_cut++; if (w) for (int i = 0; i < n; i++) sure[lba + i] = 0; end
        else begin
          n_cmd++; e = 0; if (st != 0) host.bad($sformatf("disk status %h", st));
          for (int i = 0; i < n * 512; i++) begin
            if (w) want[lba * 512 + i] = `SCSI.data[i];
            if (w ? image[lba * 512 + i] != want[lba * 512 + i] : `SCSI.data[i] != (sure[lba + i / 512] ? want[lba * 512 + i] : image[lba * 512 + i])) e++;
          end
          if (w) for (int i = 0; i < n; i++) sure[lba + i] = 1;
          if (e != 0) host.bad($sformatf("disk %s of %0d + %0d: %0d bytes wrong", w ? "write" : "read", lba, n, e));
        end
      end
    end
  end

  task automatic ck(input string what, input longint got, input longint want);
    if (got != want) host.bad($sformatf("%s: %0h, expected %0h", what, got, want));
  endtask

  // ------------------------------------------------------------ NEWS-OS's driver
  localparam logic [31:0] RAM = 32'hE6200000, RDP = 32'hE6300000, RAP = 32'hE6300002;
  logic [47:0] mac;
  int          rxi, txi, n_tint, n_irq;
  logic [7:0]  rf [$];
  logic [31:0] q;
  int          rmd3;

  task automatic csr(input int r, input logic [15:0] v);
    `IOP.wr(RAP, 2, 32'(r)); `IOP.wr(RDP, 2, 32'(v));
  endtask
  task automatic start();
    logic [15:0] ib [12];
    csr(0, 16'h4);
    for (int i = 0; i < 8; i++) begin
      `IOP.wr(RAM + 32'h100 + 8 * i, 2, 32'h300 + 32'h600 * i); `IOP.wr(RAM + 32'h102 + 8 * i, 2, 32'h8000);
      `IOP.wr(RAM + 32'h104 + 8 * i, 2, 32'hFA00);              `IOP.wr(RAM + 32'h106 + 8 * i, 2, 0);
    end
    for (int i = 0; i < 2; i++) begin
      `IOP.wr(RAM + 32'h200 + 8 * i, 2, 32'h3300 + 32'h600 * i); `IOP.wr(RAM + 32'h202 + 8 * i, 2, 0);
      `IOP.wr(RAM + 32'h204 + 8 * i, 2, 0);
    end
    rxi = 0; txi = 0;
    ib = '{16'h0, 16'h0, 16'h0, 16'h0, 16'h0, 16'h0, 16'h0, 16'h0, 16'h0100, 16'h6000, 16'h0200, 16'h2000};
    for (int i = 0; i < 12; i += 2) `IOP.wr(RAM + 2 * i, 4, {ib[i], ib[i + 1]});
    // the station address, the bytes of each word crossed
    for (int i = 0; i < 6; i++) `IOP.wr(RAM + 2 + i, 1, 32'(mac[8 * (5 - (i ^ 1)) +: 8]));
    csr(1, 0); csr(2, 0); csr(3, 5); csr(0, 16'h43);
    begin int t; t = 0; while (u_top.u_core.i_ipl != 4 && t < 20000) begin @(posedge clk); t++; end end
    intr();
    `IOP.rd(RDP, 2, q); ck("CSR0 after the start", q, 'h73);
  endtask
  task automatic intr();
    logic [31:0] d;
    `IOP.rd(RDP, 2, d); d &= 32'hFFBF;
    if (d[7]) begin
      `IOP.wr(RDP, 2, d); `IOP.wr(RDP, 2, 32'h40); n_irq++;
      if (d[9]) n_tint++;
      if (d[15]) host.bad($sformatf("CSR0 error bits %h", d));
    end
  endtask
  // the frame into the next buffer, when it is free
  task automatic transmit(input logic [7:0] f [$], output logic ok);
    logic [31:0] a, d1, w;
    int n, i;
    a = RAM + 32'h200 + 8 * txi;
    `IOP.rd(a + 2, 2, d1); ok = !d1[15];
    if (!ok) return;
    txi = (txi + 1) & 1;
    ck("TMD1 errors", d1 & 'h4000, 0);
    `IOP.rd(a, 2, q); q += RAM; i = 0;
    while (i < f.size()) begin
      n = $urandom_range(9) == 0 ? $urandom_range(1, 3) : 4; if (n > f.size() - i) n = f.size() - i;
      w = 0; for (int k = 0; k < n; k++) w = {w[23:0], f[i + k]};
      `IOP.wr(q + i, n, w); i += n;
    end
    `IOP.wr(a + 4, 2, 32'(-f.size())); `IOP.wr(a + 6, 2, 0);
    `IOP.wr(a + 2, 2, (d1 & 'hFF) | 'h8300);
    `IOP.wr(RAP, 2, 0); `IOP.wr(RDP, 2, 32'h48);
  endtask
  // the next received frame without its FCS, rf empty when there is none
  task automatic receive();
    logic [31:0] a, d1, b;
    int n;
    rf.delete();
    a = RAM + 32'h100 + 8 * rxi;
    `IOP.rd(a + 2, 2, d1);
    if (d1[15]) return;
    rxi = (rxi + 1) & 7;
    ck("RMD1", d1 & 'h7F00, 'h0300);
    `IOP.rd(a + 6, 2, q); rmd3 = int'(q); n = rmd3 - 4;
    `IOP.rd(a, 2, b); b += RAM;
    if (n <= 0 || n > 1514) begin host.bad($sformatf("received length %0d", n)); n = 1; end
    for (int i = 0; i < n; i += 4) begin
      `IOP.rd(b + i, 4, q);
      for (int k = 0; k < 4 && i + k < n; k++) rf.push_back(q[8 * (3 - k) +: 8]);
    end
    `IOP.wr(a + 6, 2, 0); `IOP.wr(a + 2, 2, (d1 & 'hFF) | 'h8000);
  endtask

  // ------------------------------------------------------------ frames
  localparam logic [47:0] PEER = 48'h02_11_22_33_44_55;
  function automatic logic [7:0] e_byte(input logic [47:0] dst, input logic [47:0] src, input int s, input int len, input int i);
    return i < 6 ? dst[8 * (5 - i) +: 8] : i < 12 ? src[8 * (11 - i) +: 8] : host.f_byte(s, len, i);
  endfunction
  typedef struct {logic [47:0] dst; int s; int len;} fr_t;
  fr_t out_x [$], in_x [$];
  int  n_tx = 0, n_rx = 0, seq = 100;

  task automatic peer(input logic [47:0] dst, input int len, input logic taken = 1);
    logic [7:0] f [$]; fr_t x;
    f.delete();
    for (int i = 0; i < len; i++) f.push_back(e_byte(dst, PEER, seq, len, i));
    host.wire_in.push_back(f); host.raw_len.push_back(64'd0);
    x.dst = dst; x.s = seq; x.len = len; if (taken) in_x.push_back(x);
    seq++;
  endtask
  task automatic check_rx();
    fr_t x; int e;
    if (in_x.size() == 0) begin host.bad("a frame too many received"); return; end
    x = in_x.pop_front(); e = 0;
    ck($sformatf("RX frame %0d: length", x.s), rf.size(), x.len < 60 ? 60 : x.len);
    for (int i = 0; i < rf.size(); i++) if (rf[i] != (i < x.len ? e_byte(x.dst, PEER, x.s, x.len, i) : 8'd0)) e++;
    ck($sformatf("RX frame %0d: wrong bytes", x.s), e, 0); n_rx++;
  endtask
  task automatic check_tx();
    fr_t x; int e; logic [7:0] f [$];
    while (host.out_f.size() != 0) begin
      f = host.out_f.pop_front();
      if (out_x.size() == 0) begin host.bad("a frame too many at Main"); return; end
      x = out_x.pop_front(); e = 0;
      ck($sformatf("TX frame %0d: length", x.s), f.size(), x.len);
      for (int i = 0; i < f.size(); i++) if (f[i] != e_byte(x.dst, mac, x.s, x.len, i)) e++;
      ck($sformatf("TX frame %0d: wrong bytes", x.s), e, 0); n_tx++;
    end
  endtask
  // send lens[], serve the chip, until all is through or nothing moves for a time
  task automatic traffic(input int lens [$], input logic lost = 0);
    logic ok; int t, moved; logic [7:0] f [$]; fr_t x;
    t = 0; moved = 0;
    while ((lens.size() != 0 || (!lost && out_x.size() != 0) || in_x.size() != 0 || host.wire_in.size() != 0) && t < 60000) begin
      if (n_tx + n_rx + lens.size() + host.wire_in.size() != moved) begin moved = n_tx + n_rx + lens.size() + host.wire_in.size(); t = 0; end
      if (u_top.u_core.i_ipl == 4) begin
        intr();
        do begin receive(); if (rf.size() != 0) check_rx(); end while (rf.size() != 0);
      end
      if (lens.size() != 0) begin
        f.delete(); for (int i = 0; i < lens[0]; i++) f.push_back(e_byte(PEER, mac, seq, lens[0], i));
        transmit(f, ok);
        if (ok) begin x.dst = PEER; x.s = seq; x.len = lens.pop_front(); seq++; if (!lost) out_x.push_back(x); end
      end
      check_tx(); repeat (20) @(posedge clk); t++;
    end
    if (t == 60000) host.bad($sformatf("time: %0d to send, %0d of ours and %0d of the peer's missing", lens.size(), out_x.size(), in_x.size()));
    repeat (3000) @(posedge clk); check_tx();
    if (u_top.u_core.i_ipl == 4) intr();
    receive(); if (rf.size() != 0) host.bad("a frame the filter should have dropped");
  endtask
  task automatic link();
    int t; t = 0; while (!(host.up && !host.fresh) && t < 100000) begin @(posedge clk); t++; end
    if (t == 100000) host.bad("no link");
  endtask
  task automatic done(input string what); $display("[%0d us] %s, errors so far %0d", $time / 1000, what, host.errors); endtask

  int seed = 1, L [$];
  initial begin
    void'($value$plusargs("seed=%d", seed)); void'($urandom(seed));
    mac = {16'($urandom), $urandom}; mac[40] = 1'b0;
    host.check_frames = 0; host.on = 1;
    #200 pll_locked = 1'b1; repeat (2000) @(posedge clk);
    ld_rom <= 1'b1; repeat (20) @(posedge clk);         // boot0.rom's last byte
    ld_addr <= 27'hFFFF; ld_data <= 8'hFF; ld_wr <= 1'b1; @(posedge clk); ld_wr <= 1'b0; repeat (6) @(posedge clk);
    while (ld_wait) @(posedge clk);
    ld_rom <= 1'b0; repeat (2) @(posedge clk);
    ld_rom <= 1'b1; ld_file <= 2'd1; repeat (20) @(posedge clk);   // boot1.rom, the ID ROM
    for (int i = 0; i < 256; i++) begin
      ld_addr <= 27'(i);
      ld_data <= {4'hF, i >= 'h10 && i < 'h1C ? mac[4 * ('h1B - i) +: 4] : 4'($urandom)};
      ld_wr <= 1'b1; @(posedge clk); ld_wr <= 1'b0; repeat (6) @(posedge clk);
    end
    ld_rom <= 1'b0; wait (running); repeat (100) @(posedge clk); done("running"); por = 1'b1;

    start(); n_tint = 0; n_irq = 0;
    L = '{60, 1514, 61, 200}; traffic(L, 1); repeat (30000) @(posedge clk); if (u_top.u_core.i_ipl == 4) intr();
    if (n_tint == 0) host.bad("None: no transmit interrupt");
    `IOP.rd(RAM + 32'h202, 2, q); ck("None: descriptor 0 handed back", q >> 8, 3);
    `IOP.rd(RAM + 32'h20A, 2, q); ck("None: descriptor 1 handed back", q >> 8, 3);
    disk_on = 1;
    ck("None: DDR3 commands", color ? host.n_net : host.n_cmd, 0); done("None: the chip sends, nothing leaves");

    cfg_net <= 3'd4; link();
    ck("configuration", host.rd64(BASE + 6), {mac[7:0], mac[15:8], mac[23:16], mac[31:24], mac[39:32], mac[47:40], 16'hC301});
    L = '{60, 61, 62, 63, 64, 65, 66, 67, 1513, 1514}; traffic(L); done("frames out");
    L.delete(); peer(mac, 60); peer(48'hFFFF_FFFF_FFFF, 42); peer(mac, 61); peer(mac ^ 48'h1, 100, 0);
    peer(48'h0100_5E00_0001, 100, 0); peer(mac, 1513); peer(mac, 1514); peer(mac, 46); peer({mac[39:32], mac[47:40], mac[31:0]}, 80, 0);
    peer(mac, 333); traffic(L); done("frames in: own address and broadcast taken, others not");
    for (int i = 0; i < 40; i++) begin L.push_back($urandom_range(3) == 0 ? 1514 : $urandom_range(60, 400)); end
    for (int i = 0; i < 40; i++) peer(mac, $urandom_range(3) == 0 ? 1514 : $urandom_range(14, 400));
    traffic(L); done("40 frames each way");

    for (int k = 0; k < 4; k++) begin
      logic [7:0] ep;
      for (int i = 0; i < 6; i++) peer(mac, $urandom_range(14, 1514));
      begin logic ok; logic [7:0] f [$]; f.delete(); for (int i = 0; i < 1514; i++) f.push_back(8'(i)); transmit(f, ok); end
      repeat ($urandom_range(60000)) @(posedge clk);
      ep = u_top.u_net.epoch;
      reset <= 1'b1; repeat (50) @(posedge clk); reset <= 1'b0; repeat (300) @(posedge clk); wait (running);
      repeat (200) @(posedge clk); wait (host.wire_in.size() == 0); repeat (20000) @(posedge clk);
      host.out_f.delete(); in_x.delete(); out_x.delete();
      start(); L = '{100, 1514}; peer(mac, 77); peer(mac, 1514); traffic(L);
      // the ring itself was reset: it starts again with a new epoch
      ck($sformatf("reset %0d: a new epoch", k), longint'(u_top.u_net.epoch), longint'(ep + 8'd1));
    end
    done("4 machine resets inside traffic");
    // frames each way while the disk works
    for (int k = 0; k < 30 && n_cmd < 80; k++) begin
      L.delete(); for (int i = 0; i < 20; i++) begin L.push_back($urandom_range(60, 1514)); peer(mac, $urandom_range(14, 1514)); end
      traffic(L);
    end
    done($sformatf("frames with %0d disk commands", n_cmd));
    if (n_cmd < 50 || n_cut == 0) host.bad("few disk commands");
    $display("%s tb_lance seed %0d: %0d frames out, %0d in, %0d interrupts; %0d disk commands, %0d cut by a reset, %0d requests; %0d errors", host.errors == 0 ? "PASS" : "FAIL", seed, n_tx, n_rx, n_irq, n_cmd, n_cut, n_sd, host.errors);
    $finish;
  end
  initial begin #2000ms; $display("FAIL tb_lance: time"); $finish; end
endmodule
`default_nettype wire
