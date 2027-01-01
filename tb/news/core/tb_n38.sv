// The whole machine on a memory with SDRAM-like latency, running the monitor
// EPROM. Prints the console, the LEDs and, with +v, the bus.
//   +rom= +idrom=   images          +clks=     clocks to run
//   +color         the NWB-225A in place of the NWB-512: +font= is its 1 MB font ROM,
//                   +screen= a PPM in the colors of its palette
//   +dual=1|2       both boards, the NWB-225A (1) or the NWB-512 (2) on the video output, the other
//                   through the scaler: +kanji= the NWB-512's ROM, +font= the NWB-225A's; +screen= the
//                   first, +screen2= the second as the scaler reads it from DDR3; checks of the copy
//   +nwb251         the color board is an NWB-251 (with +dual=2: the NWB-512 on the video output);
//                   +qlog= every access to its QPDMs, palette and control
//   +slottrace      every access to the color board, with the IOP pc
//   +rot=1|2        the NWB-512 turned clockwise (1) or the other way (2)
//   +data=          directory that holds roms/, for the images not named
//   +sw1=           switches (hex)  +type=     prompt=answer|... (~ is Return, ^ is Ctrl-D, *end matches the end of a line)
//   +ddrdisk        disk blocks through DDR3, as with a Main that knows how, not as bytes
//   +fast           EPROM patched: no checksum or memory test, short delays
//   +hd= +mo= +fd= +cd=  disk images (read only; writes are kept in memory);
//                   the CD-ROM's as 2048-byte sectors, one data track
//   +tp=            a tape (SIMH .tap), read only; +tplog shows its window fills
//   +con= +screen= +font=  console copy, frame memory at the end (PGM), kanji ROM
//   +until=          stop with PASS when a line reads so far, FAIL at +clks
//   +beat=           report the speed every so many clocks
//   +iot= +ctr=     IOP and R3000 device accesses: time_us PC R|W size address data,
//                   "* N" = the line before it N more times
//   +save= +every=   snapshot PREFIX.<clocks> every so many clocks, the last three kept
//   +restore=        go on from a snapshot; files are opened again, the rest of
//                    the options comes from the snapshot but for +clks and +until
//   +mem=           16, 32, 48 or 80 MB (80: MEM_AW 25)     +mhz=     R3000 at 20, 25, 33, 40 or 50
//   +iop25          68030 at 25 MHz
//   +net            network on: news_net and ddr_arb as in n38_top, a computer behind them (netpeer.h); +net, +type and +aud
//                   given with +restore take the place of the snapshot's     +pcap=    the peer's frames
//   +aud=           changes of the sound output and the sound board's register accesses
//   +v              bus log (console only in +con)         +pc=       print the PC every so many clocks
`default_nettype none
module tb_n38 (input logic clk, input logic reopen, output logic [63:0] n,
  input  logic ddr_busy, ddr_dout_ready, input logic [63:0] ddr_dout, output logic ddr_rd, ddr_we, output logic [28:0] ddr_addr,
  output logic [7:0] ddr_burstcnt, ddr_be, output logic [63:0] ddr_din,
  output logic net_on, net_tx_take, net_rx_take, net_tx_last, net_rx_last, output logic [7:0] net_tx_data, net_rx_data);
  parameter int PCLK_NUM = 6912;              // serial line 9 times faster
  parameter int MEM_AW   = 24;                // words of the memory module
  localparam int BIT = 100000000 / 100 * 8 / PCLK_NUM;

  initial n = 0;
  logic ce, ce_next, por_n, rst_n;
  logic color = 0, iop25 = 0, c251 = 0; logic [1:0] dual = 0, rot = 0;
  logic [2:0] bank = 0; int mb = 16, mhz = 20; logic [7:0] num = 1, den = 5;
  initial begin
    void'($value$plusargs("mem=%d", mb));
    bank = 3'(mb / 16 - 1);
    if (mb % 16 != 0 || mb > 80 || mb == 64 || (mb > 64 && MEM_AW < 25)) begin $display("FAIL +mem=%0d", mb); $finish; end
    color = $test$plusargs("color");
    void'($value$plusargs("dual=%d", dual));
    void'($value$plusargs("rot=%d", rot));
    if (dual == 1) color = 1; else if (dual == 2) color = 0;
    iop25 = $test$plusargs("iop25");
    c251 = $test$plusargs("nwb251");
    void'($value$plusargs("mhz=%d", mhz));
    case (mhz)
      20: {num, den} = {8'd1, 8'd5};
      25: {num, den} = {8'd1, 8'd4};
      33: {num, den} = {8'd1, 8'd3};
      40: {num, den} = {8'd2, 8'd5};
      50: {num, den} = {8'd1, 8'd2};
      default: begin $display("FAIL +mhz=%0d: not a speed of the core", mhz); $finish; end
    endcase
  end
  r3000_throttle u_thr (.clk, .num, .den, .ce, .ce_next);
  assign por_n = n > 20;
  initial rst_n = 0;
  always_ff @(posedge clk) n <= n + 1;
  always_ff @(posedge clk) if (ce) rst_n <= n > 1500;

  // ------------------------------------------------------------ images
  logic [31:0] mem [1 << MEM_AW];
  function automatic logic [23:0] top4();     // the top 4 MB of the first 32 or 64 MB
    int m; m = 16; void'($value$plusargs("mem=%d", m));
    return m == 16 ? 24'h700000 : 24'hF00000;
  endfunction
  wire  [23:0] hi = bank == 0 ? 24'h700000 : 24'hF00000;
  logic [7:0]  img [65536], idr [256];
  string s, d; integer f, r; logic [7:0] sw1 = 8'hFF; longint clks = 64'd200000000; logic v; longint pcn = 0, beat = 0;
  string until_s = "", keys = "", scr = ""; integer con;
  initial begin
    void'($value$plusargs("sw1=%h", sw1));
    void'($value$plusargs("clks=%d", clks));
    void'($value$plusargs("pc=%d", pcn));
    void'($value$plusargs("beat=%d", beat));
    void'($value$plusargs("type=%s", keys));
    void'($value$plusargs("until=%s", until_s));
    v = $test$plusargs("v");
    void'($value$plusargs("screen=%s", scr));
    if (!$value$plusargs("con=%s", s)) s = "/dev/null";
    con = $fopen(s, "w");
    if (!$value$plusargs("data=%s", d)) d = ".";
    if (!$value$plusargs("rom=%s", s)) s = {d, "/roms/nws3860/mpu_10__ver.1.6__1990_sony.ic159"};
    f = $fopen(s, "rb"); if (f == 0) begin $display("FAIL no EPROM %s", s); $finish; end
    r = $fread(img, f); $fclose(f);
    if (!$value$plusargs("idrom=%s", s)) s = {d, "/roms/nws3860/idrom.bin"};
    f = $fopen(s, "rb"); if (f != 0) begin r = $fread(idr, f); $fclose(f); end
    if ($test$plusargs("fast")) begin           // skip the checksum loop, shorten the delays
      {img['h2a70], img['h2a71], img['h2a72], img['h2a73]} = 32'd1000;
      {img['h4da2], img['h4da3], img['h4da4], img['h4da5]} = 32'h42804E75;
      {img['h5292], img['h5293], img['h5294], img['h5295]} = 32'd1000;
      {img['h134], img['h135], img['h136], img['h137]} = 32'h0;
      {img['h14a], img['h14b], img['h14c], img['h14d]} = 32'h4E714E71;
    end
    for (int i = 0; i < 16384; i++) mem[32'(top4()) + i] = {img[4*i], img[4*i+1], img[4*i+2], img[4*i+3]};
  end
  initial begin
    int kf, dd; logic big; dd = 0;
    void'($value$plusargs("dual=%d", dd)); big = $test$plusargs("color") || dd != 0;
    if ($value$plusargs("font=%s", s)) begin
      kf = $fopen(s, "rb");
      for (int i = 0; i < (big ? 262144 : 65536); i++) begin
        logic [31:0] w; r = $fread(w, kf);
        mem[32'(top4()) + (big ? 32'hC0000 : 32'hA0000) + i] = w;
      end
      $fclose(kf);
    end
    if (dd != 0 && $value$plusargs("kanji=%s", s)) begin
      kf = $fopen(s, "rb");
      for (int i = 0; i < 65536; i++) begin
        logic [31:0] w; r = $fread(w, kf); mem[32'(top4()) + 32'hA0000 + i] = w;
      end
      $fclose(kf);
    end
  end
  // the shown part of the frame memory, as a PGM
  logic pix_on = 0;                           // the raster runs only for +raster
  initial pix_on = $test$plusargs("raster");
  final if (scr != "" && color) begin
    int sf; logic [23:0] c; sf = $fopen(scr, "wb"); $fwrite(sf, "P6\n1280 1024\n255\n");
    for (int y = 0; y < 1024; y++) for (int x = 0; x < 1280; x++) begin
      c = u_core.u_fbc.u_dac.pal_pix[vmem[y * 256 + x / 8][8 * (x % 8) +: 8] & u_core.u_fbc.u_dac.mask];
      $fwrite(sf, "%c%c%c", c[23:16], c[15:8], c[7:0]);
    end
    $fclose(sf);
  end else if (scr != "") begin
    int sf; sf = $fopen(scr, "wb"); $fwrite(sf, "P5\n816 1024\n255\n");
    for (int y = 0; y < 1024; y++) for (int x = 0; x < 816; x++)
      $fwrite(sf, "%c", mem[32'(hi) + 32'h80000 + y * 64 + x / 32][31 - x % 32] ? 8'h00 : 8'hFF);
    $fclose(sf);
  end
  // the second board as the scaler shows it: the NWB-512's copy, or the
  // NWB-225A's memory, through the palette the scaler was given
  logic [7:0]  mcopy [1048576];
  logic [23:0] fbpal [256];
  logic [28:0] mf_addr, mf_at;
  logic [7:0]  mf_burst, fbp_a;
  logic [63:0] mf_din;
  logic [23:0] fbp_d;
  logic        mf_we, fbp_wr;
  int          mf_beat = 0, mf_n = 0;
  initial for (int i = 0; i < 1048576; i++) mcopy[i] = 8'hA5;
  always_ff @(posedge clk) begin
    if (fbp_wr) fbpal[fbp_a] <= fbp_d;
    if (mf_we) begin
      logic [28:0] a; a = mf_beat == 0 ? mf_addr : mf_at + 1;
      if (mf_beat == 0 && (mf_addr[28:17] != 12'h30C || mf_burst != 8'd4)) begin
        $display("FAIL copy address %h, burst %0d", mf_addr, mf_burst); $finish; end
      for (int k = 0; k < 8; k++) mcopy[{a[16:0], 3'(k)}] <= mf_din[8*k +: 8];
      mf_at <= a; mf_beat <= (mf_beat + 1) % 4; mf_n <= mf_n + 1;
    end
  end
  // accesses that each board answered
  longint acc_m = 0, acc_c = 0;
  always_ff @(posedge clk) begin
    if (u_core.u_fb.ack)  acc_m <= acc_m + 1;
    if (u_core.u_fbc.ack) acc_c <= acc_c + 1;
  end
  final $display("slot accesses: NWB-512 %0d, NWB-225A %0d", acc_m, acc_c);
  final if (dual != 0) begin
    string s2; int sf, bad; logic [23:0] c; bad = 0;
    if (dual == 1) begin
      // turned: copy pixel (X, Y) of 1024 x 816 is frame pixel (Y, 1023 - X), or (815 - Y, X)
      for (int y = 0; y < (rot != 0 ? 816 : 1024); y++) for (int x = 0; x < (rot != 0 ? 1024 : 816); x++) begin
        int sx, sy;
        sx = rot == 1 ? y : rot == 2 ? 815 - y : x;
        sy = rot == 1 ? 1023 - x : rot == 2 ? x : y;
        if (mcopy[y * 1024 + x] != {7'd0, mem[32'(hi) + 32'h80000 + sy * 64 + sx / 32][31 - sx % 32]}) bad++;
      end
      $display("copy of the NWB-512%s: %0d beats, %0d of 835584 pixels differ", rot != 0 ? ", turned" : "", mf_n, bad);
    end else begin
      for (int i = 0; i < 256; i++) if (fbpal[i] !== u_core.u_fbc.u_dac.pal_pix[i] && u_core.u_fbc.u_dac.pal_pix[i] !== 24'bx) bad++;
      $display("palette of the NWB-225A: %0d of 256 colors differ at the scaler", bad);
    end
    if ($value$plusargs("screen2=%s", s2)) begin
      sf = $fopen(s2, "wb");
      if (dual == 1) begin
        $fwrite(sf, rot != 0 ? "P6\n1024 816\n255\n" : "P6\n816 1024\n255\n");
        for (int y = 0; y < (rot != 0 ? 816 : 1024); y++) for (int x = 0; x < (rot != 0 ? 1024 : 816); x++) begin
          c = fbpal[mcopy[y * 1024 + x]]; $fwrite(sf, "%c%c%c", c[23:16], c[15:8], c[7:0]); end
      end else begin
        $fwrite(sf, "P6\n1280 1024\n255\n");
        for (int y = 0; y < 1024; y++) for (int x = 0; x < 1280; x++) begin
          c = fbpal[vmem[y * 256 + x / 8][8 * (x % 8) +: 8]]; $fwrite(sf, "%c%c%c", c[23:16], c[15:8], c[7:0]); end
      end
      $fclose(sf);
    end
  end
  wire       idrom_we = n >= 100 && n < 356;
  wire [7:0] idrom_addr = 8'(n - 100);

  // ------------------------------------------------------------ machine
  logic        fs_req, fs_ack, d0_req, d0_we, d0_ack, d1_req, d1_we, d1_ack;
  logic        im_req, im_we, im_tas, im_ack, fg_req, fg_we, fg_ack;
  logic [26:2] fs_addr, d0_addr, d1_addr, im_addr, fg_addr, r_addr;
  logic [3:0]  fs_burst, im_burst, fg_burst, r_burst, d0_be, d1_be, im_be, fg_be, r_be;
  logic [31:0] d0_wdata, d1_wdata, im_wdata, fg_wdata, r_wdata, r_rdata, mem_rdata;
  logic        r_req, r_we, r_tas, r_ack, r_last, r_rst_n, mem_last;
  logic        ser_txd, ser_rts, ser_rxd;
  logic [7:0]  leds;
  logic [64:0] rtc;
  assign rtc = {n > 1000, 13'd0, 3'd2, 48'h91_12_24_12_34_56};

  logic signed [15:0] aud_l, aud_r;

  // ------------------------------------------------------------ network
  logic        net_tx_valid, net_tx_abort, net_tx_ready, net_rx_valid, net_rx_ready, n_busy, n_rdy, n_rd, n_we;
  logic [47:0] net_mac;
  logic [7:0]  n_burst, n_be;
  logic [28:0] n_addr;
  logic [63:0] n_din;
  initial net_on = $test$plusargs("net");
  always_ff @(posedge reopen) if ($test$plusargs("net")) net_on = 1;
  always_comb for (int i = 0; i < 12; i++) net_mac[44 - 4 * i +: 4] = idr[16 + i][3:0];
  assign net_tx_take = net_tx_valid && net_tx_ready && rst_n;
  assign net_rx_take = net_rx_valid && net_rx_ready && rst_n;
  news_net u_net (.clk, .reset(!rst_n), .enable(net_on), .iface(net_on ? 3'd4 : 3'd0), .mac(net_mac),
    .tx_valid(net_tx_valid), .tx_data(net_tx_data), .tx_last(net_tx_last), .tx_abort(net_tx_abort), .tx_ready(net_tx_ready),
    .rx_valid(net_rx_valid), .rx_data(net_rx_data), .rx_last(net_rx_last), .rx_ready(net_rx_ready),
    .ddr_busy(n_busy), .ddr_burstcnt(n_burst), .ddr_addr(n_addr), .ddr_dout, .ddr_dout_ready(n_rdy),
    .ddr_rd(n_rd), .ddr_din(n_din), .ddr_be(n_be), .ddr_we(n_we));
  ddr_arb u_ddr (.clk, .rst_n(por_n), .m0_rd(1'b0), .m0_we(1'b0), .m0_addr(29'd0), .m0_burst(8'd1), .m0_din(64'd0),
    .m0_be(8'd0), .m0_busy(), .m0_dout_ready(), .m1_rd(n_rd), .m1_we(n_we), .m1_addr(n_addr), .m1_burst(n_burst),
    .m1_din(n_din), .m1_be(n_be), .m1_busy(n_busy), .m1_dout_ready(n_rdy),
    .ddr_busy, .ddr_dout_ready, .ddr_rd, .ddr_we, .ddr_addr, .ddr_burstcnt, .ddr_din, .ddr_be);

  // HDMI's vertical blanking: 60 Hz, 1.7 percent of it
  logic [20:0] vbl_n = '0;
  logic        vbl;
  always_ff @(posedge clk) vbl_n <= vbl_n == 21'd1666666 ? '0 : vbl_n + 21'd1;
  assign vbl = vbl_n >= 21'd1638000;

  n38_core #(.PCLK_NUM(PCLK_NUM)) u_core (
    .clk, .clk_pix(clk && pix_on), .pix_en(1'b1), .ce, .ce_next, .por_n, .rst_n, .cfg_sw1(sw1), .cfg_bank(bank), .cfg_iop25(iop25), .cfg_color(color),
    .cfg_c251(c251), .cfg_dual(dual), .cfg_hdmi(dual == 2'd2), .fb_vbl(vbl), .pix_ok(1'b1), .vid_color(), .fb_mode(),
    .cfg_rot(rot), .rot(), .cfg_vesa(1'b0), .mf_we, .mf_addr, .mf_burst, .mf_din, .mf_busy(1'b0), .fbp_wr, .fbp_a, .fbp_d,
    .fd_busy, .fd_dout_ready, .fd_dout, .fd_rd, .fd_we, .fd_addr, .fd_burst, .fd_din, .fd_be,
    .dk_busy, .dk_dout_ready, .dk_dout, .dk_rd, .dk_we, .dk_addr, .dk_burst, .dk_din,
    .fs_req, .fs_addr, .fs_burst, .fs_ack, .d0_req, .d0_we, .d0_addr, .d0_be, .d0_wdata, .d0_ack,
    .d1_req, .d1_we, .d1_addr, .d1_be, .d1_wdata, .d1_ack,
    .im_req, .im_we, .im_tas, .im_addr, .im_be, .im_wdata, .im_burst, .im_ack,
    .fg_req, .fg_we, .fg_addr, .fg_be, .fg_wdata, .fg_burst, .fg_ack, .mem_last, .mem_rdata,
    .r_req, .r_we, .r_tas, .r_addr, .r_be, .r_wdata, .r_burst, .r_ack, .r_last, .r_rdata, .r_rst_n,
    .idrom_we, .idrom_addr, .idrom_data(idr[idrom_addr]),
    .net_tx_valid, .net_tx_data, .net_tx_last, .net_tx_abort, .net_tx_ready, .net_rx_valid, .net_rx_data, .net_rx_last, .net_rx_ready,
    .img_mounted, .img_readonly(1'b0), .img_size, .sd_lba, .sd_blk_cnt, .sd_rd, .sd_wr,
    .sd_ack, .sd_buff_addr, .sd_buff_dout, .sd_buff_wr, .sd_buff_din,
    .rtc, .ps2_key(11'd0), .ps2_mouse(25'd0), .ser_rxd, .ser_cts(1'b1), .ser_txd, .ser_rts, .leds,
    .ce_pix(), .vid_hs(), .vid_vs(), .vid_de(), .vid_r(), .vid_g(), .vid_b(), .aud_l, .aud_r);

  // DDR3 behind the NWB-225A: 20 clocks to the first word, then one a clock
  logic [63:0] vmem [262144];
  logic        fd_busy, fd_dout_ready = 0, fd_rd, fd_we;
  logic [63:0] fd_dout, fd_din;
  logic [28:0] fd_addr;
  logic [7:0]  fd_burst, fd_be, fd_left = 0, fd_wait = 0, fd_w = 0;
  logic [17:0] fd_at;
  initial for (int i = 0; i < 262144; i++) vmem[i] = {8{8'h5A}};
  assign fd_busy = fd_left != 0;
  always_ff @(posedge clk) begin
    fd_dout_ready <= 0;
    if (fd_left != 0) begin
      if (fd_wait != 0) fd_wait <= fd_wait - 1;
      else begin fd_dout <= vmem[fd_at]; fd_dout_ready <= 1; fd_at <= fd_at + 1; fd_left <= fd_left - 1; end
    end else if (fd_rd) begin fd_at <= fd_addr[17:0]; fd_left <= fd_burst; fd_wait <= 8'd18; end
    else if (fd_we) begin                       // address and length with the first word
      for (int k = 0; k < 8; k++) if (fd_be[k]) vmem[fd_w != 0 ? fd_at : fd_addr[17:0]][8*k +: 8] <= fd_din[8*k +: 8];
      fd_at <= (fd_w != 0 ? fd_at : fd_addr[17:0]) + 1; fd_w <= (fd_w != 0 ? fd_w : fd_burst) - 1;
    end
    if ((fd_rd || fd_we) && !fd_busy && (fd_w == 0 ? fd_addr[28:18] != 11'h184 || fd_burst == 0 : fd_rd)) begin
      $display("FAIL DDR3 address %h, burst %0d", fd_addr, fd_burst); $finish; end
  end

  // the disks' area of DDR3, at the same speed
  logic [63:0] dkmem [1024], dk_dout, dk_din, drq;
  logic        dk_busy, dk_dout_ready = 0, dk_rd, dk_we, ddrdisk;
  logic [9:0]  dk_addr, dk_at;
  logic [7:0]  dk_burst, dk_left = 0, dk_wait = 0, dk_w = 0;
  int          n_ddr = 0;
  initial begin ddrdisk = $test$plusargs("ddrdisk"); for (int i = 0; i < 1024; i++) dkmem[i] = {8{8'hA5}}; end
  assign dk_busy = dk_left != 0;
  always_ff @(posedge clk) begin
    dk_dout_ready <= 0;
    if (dk_left != 0) begin
      if (dk_wait != 0) dk_wait <= dk_wait - 1;
      else begin dk_dout <= dkmem[dk_at]; dk_dout_ready <= 1; dk_at <= dk_at + 1; dk_left <= dk_left - 1; end
    end else if (dk_rd) begin dk_at <= dk_addr; dk_left <= dk_burst; dk_wait <= 8'd18; end
    else if (dk_we) begin
      dkmem[dk_w != 0 ? dk_at : dk_addr] = dk_din;
      dk_at <= (dk_w != 0 ? dk_at : dk_addr) + 1; dk_w <= (dk_w != 0 ? dk_w : dk_burst) - 1;
    end
  end

  logic        b_req, b_we, b_ack, m_req, m_we, m_ack, m_last;
  logic [26:2] b_addr, m_addr;
  logic [3:0]  b_be, m_be;
  logic [31:0] b_wdata, m_wdata, m_rdata;
  logic [5:0]  b_burst, m_burst;
  r3000_bus_ce u_bce (.clk, .ce, .ce_next, .rst_n(r_rst_n), .s_req(r_req), .s_take(1'b1), .s_we(r_we),
    .s_paddr(r_addr), .s_be(r_be), .s_wdata(r_wdata), .s_burst({2'b00, r_burst}), .s_ack(r_ack), .s_last(r_last),
    .s_rdata(r_rdata), .m_ready(1'b1), .m_req(b_req), .m_we(b_we), .m_paddr(b_addr), .m_be(b_be),
    .m_wdata(b_wdata), .m_burst(b_burst), .m_ack(b_ack), .m_last(mem_last), .m_rdata(mem_rdata));
  n38_mem u_mem (.clk, .rst_n(por_n), .mod32(bank == 0), .bank,
    .c_req({1'b0, fg_req, im_req, b_req, d1_req, d0_req, fs_req}),
    .c_we({1'b1, fg_we, im_we, b_we, d1_we, d0_we, 1'b0}), .c_tas({2'b00, im_tas, r_tas, 3'b000}),
    .c_addr({25'd0, fg_addr, im_addr, b_addr, d1_addr, d0_addr, fs_addr}),
    .c_be({4'hF, fg_be, im_be, b_be, d1_be, d0_be, 4'hF}),
    .c_wdata({32'd0, fg_wdata, im_wdata, b_wdata, d1_wdata, d0_wdata, 32'd0}),
    .c_burst({4'd1, fg_burst, im_burst, b_burst[3:0], 4'd1, 4'd1, fs_burst}),
    .c_ack({nc, fg_ack, im_ack, b_ack, d1_ack, d0_ack, fs_ack}), .c_last(mem_last), .c_rdata(mem_rdata),
    .m_req, .m_we, .m_addr, .m_be, .m_wdata, .m_burst, .m_ack, .m_last, .m_rdata);
  logic nc;

  // 10 clocks to the first word, then words in pairs 1 and 9 clocks apart
  logic [3:0] wait_n; logic [5:0] done_n;
  wire [MEM_AW-1:0] wa = MEM_AW'(m_addr) + MEM_AW'(done_n);
  always_ff @(posedge clk) begin
    m_ack <= 0;
    if (!m_req || (m_ack && m_last)) begin wait_n <= 4'd8; done_n <= 0; end
    else if (wait_n != 0) wait_n <= wait_n - 1;
    else begin
      m_ack  <= 1;
      m_last <= m_we || done_n + 1 >= m_burst;
      if (m_we) begin
        for (int k = 0; k < 4; k++) if (m_be[k]) mem[wa][8*k +: 8] <= m_wdata[8*k +: 8];
      end else m_rdata <= mem[wa];
      done_n <= done_n + 1;
      if (m_we || done_n + 1 >= m_burst) wait_n <= 4'd15;
      else wait_n <= done_n[0] ^ m_addr[2] ? 4'd8 : 4'd0;
    end
  end

  // ------------------------------------------------------------ images
  // +hd= +mo= +fd= +cd= +tp= name the files. They are opened to read; blocks
  // written are kept here.
  logic [4:0]       img_mounted = 0, sd_rd, sd_wr, sd_ack = 0;
  logic [63:0]      img_size = 0;
  logic [4:0][31:0] sd_lba;
  logic [4:0][5:0]  sd_blk_cnt;
  logic [4:0][7:0]  sd_buff_din;
  logic [13:0]      sd_buff_addr = 0;
  logic [7:0]       sd_buff_dout = 0, sbyte;
  logic             sd_buff_wr = 0, sd_we = 0;
  int               fh [5], sn = 0, sc = 0, sw = 0;
  longint           cd_len = 0;
  logic [7:0]       wrote [longint];
  longint           sa;
  bit               tplog = $test$plusargs("tplog");
  string            sopt [5] = '{"hd=%s", "mo=%s", "fd=%s", "cd=%s", "tp=%s"};
  // a byte of an image; the CD-ROM's windows above 8000_0000: the TOC of one
  // data track, no raw frames
  function automatic logic [7:0] img_get(int i, longint a);
    longint k;
    if (i != 3 || a < 64'h80000000 * 512) return 8'($fgetc(fh[i]));
    if (a < 64'hC0000000 * 512) return 8'h00;
    k = a - 64'hC0000000 * 512;
    case (k)
      0, 1, 2:  return 8'd1;
      4, 400:   return 8'h14;
      401:      return 8'(cd_len / 2048 >> 16);
      402:      return 8'(cd_len / 2048 >> 8);
      403:      return 8'(cd_len / 2048);
      default:  return 8'h00;
    endcase
  endfunction
  initial for (int i = 0; i < 5; i++) begin
    fh[i] = 0;
    if ($value$plusargs(sopt[i], s)) begin
      fh[i] = $fopen(s, "rb");
      if (fh[i] == 0) begin $display("FAIL no image %s", s); $finish; end
    end
  end
  always_ff @(posedge clk) begin
    img_mounted <= 0; sd_buff_wr <= 0;
    for (int i = 0; i < 5; i++) if (n == 400 + 10 * i && fh[i] != 0) begin
      r = $fseek(fh[i], 0, 2); img_size <= 64'($ftell(fh[i])); img_mounted[i] <= 1;
      if (i == 3) cd_len = 64'($ftell(fh[i]));
    end
    if (sd_ack == 0) begin
      if (sw != 0) sw <= sw - 1;
      else for (int i = 0; i < 5; i++) if (sd_rd[i] || sd_wr[i]) begin
        sd_ack <= 5'(1 << i); sc <= i; sd_we <= sd_wr[i]; sn <= (int'(sd_blk_cnt[i]) + 1) * 512 * 4; sd_buff_addr <= 0;
        sa = longint'(sd_lba[i]) * 512; if (!sd_lba[i][31]) r = $fseek(fh[i], int'(sa), 0);
        drq = dkmem[1];
        if (ddrdisk && i != 2 && (drq & ~(64'hFF << 48)) ==
            {8'hD5, 11'd0, sd_wr[i], 1'b0, 3'(i), sd_wr[i], sd_rd[i], sd_blk_cnt[i], sd_lba[i]}) begin
          for (int k = 0; k < (int'(sd_blk_cnt[i]) + 1) * 512; k++) begin
            if (sd_wr[i]) wrote[{30'(i), 34'(sa + k)}] = dkmem[512 + k / 8][8 * (k % 8) +: 8];
            else begin
              sbyte = img_get(i, sa + k);
              if (wrote.exists({30'(i), 34'(sa + k)})) sbyte = wrote[{30'(i), 34'(sa + k)}];
              dkmem[512 + k / 8][8 * (k % 8) +: 8] = sbyte;
            end
          end
          dkmem[0] = drq; sn <= 1; n_ddr <= n_ddr + 1;
        end
        if (i != 4 || tplog) $display("[%0d us] image %0d %s lba %0d x %0d", n / 100, i, sd_wr[i] ? "W" : "R", sd_lba[i], sd_blk_cnt[i] + 1);
      end
    end else if (sn == 0) begin sd_ack <= 0; sw <= 2000; end
    else begin                                      // a byte every 4 clocks
      sn <= sn - 1;
      if (sn[1:0] == 2'd0 && !sd_we) begin
        sbyte = img_get(sc, sa);
        if (wrote.exists({30'(sc), 34'(sa)})) sbyte = wrote[{30'(sc), 34'(sa)}];
        sd_buff_dout <= sbyte; sd_buff_wr <= 1;
      end
      if (sn == 1 && sd_buff_addr == 0) ;            // served through DDR3: an ack without bytes
      else if (sn[1:0] == 2'd1) begin
        if (sd_we) wrote[{30'(sc), 34'(sa)}] = sd_buff_din[sc];
        sa = sa + 1; sd_buff_addr <= sd_buff_addr + 1;
      end
    end
  end

  // ------------------------------------------------------------ console
  int rx_count = 0, rxn = 0, rxt = 0; logic [7:0] rxb; string line = "";
  always_ff @(posedge clk) begin
    if (rxn == 0) begin
      if (!ser_txd && rst_n) begin rxn <= 1; rxt <= BIT + BIT / 2; end
    end else if (rxt != 0) rxt <= rxt - 1;
    else if (rxn <= 8) begin rxb <= {ser_txd, rxb[7:1]}; rxn <= rxn + 1; rxt <= BIT; end
    else begin
      rxn <= 0; rx_count <= rx_count + 1;
      if (!v) $write("%c", rxb & 8'h7F); $fwrite(con, "%c", rxb & 8'h7F); $fflush; $fflush(con);
      if (until_s != "" && line.len() + 1 >= until_s.len() && rxb[6:0] == until_s[until_s.len() - 1] &&
          {line, string'(rxb & 8'h7F)} == until_s) begin
        $display("\nPASS reached '%s' on the serial line at %0d clocks, %0d disk requests through DDR3", until_s, n, n_ddr); $finish;
      end
      if (rxb[6:0] == 7'h0A) line = "";
      else if (rxb[6:0] != 7'h0D) line = {line, string'(rxb & 8'h7F)};
    end
  end
  // keys: "prompt=answer|prompt=answer", ~ is Return. The answer goes out when
  // the line reads like the prompt, a key after the echo of the one before.
  string want = "", ans = "", todo;
  int    txk = 0, txn = 0, txt = 0, sent_at = 0; logic [9:0] txsh = '1; logic typing = 0;
  assign ser_rxd = txsh[0];
  function automatic int find(input string a, input string c);
    for (int i = 0; i < a.len(); i++) if (a[i] == c[0]) return i;
    return -1;
  endfunction
  task automatic next_pair();
    int b, e;
    b = find(todo, "|"); ans = b < 0 ? todo : todo.substr(0, b - 1);
    todo = b < 0 || b == todo.len() - 1 ? "" : todo.substr(b + 1, todo.len() - 1);
    e = find(ans, "="); want = e < 1 ? "" : ans.substr(0, e - 1);
    ans = e < 0 ? "" : ans.substr(e + 1, ans.len() - 1);
  endtask
  always_ff @(posedge clk) begin
    if (n == 10) begin todo = keys; next_pair(); end
    if (txt != 0) txt <= txt - 1;
    else if (txn != 0) begin txsh <= {1'b1, txsh[9:1]}; txn <= txn - 1; txt <= BIT - 1; end
    else if (!typing) begin
      if (want != "" && (line == want || (want[0] == "*" && want.len() > 1 && line.len() >= want.len() - 1 &&
          line.substr(line.len() - want.len() + 1, line.len() - 1) == want.substr(1, want.len() - 1)))) begin typing <= 1; txk <= 0; txt <= 200000; end
    end else if (txk == ans.len()) begin typing <= 0; next_pair(); end
    else if (txk == 0 || rx_count != sent_at) begin
      txsh <= {1'b1, ans[txk] == "~" ? 8'h0D : ans[txk] == "^" ? 8'h04 : ans[txk], 1'b0}; sent_at <= rx_count;
      txk <= txk + 1; txn <= 10; txt <= BIT - 1;
    end
  end

  // ------------------------------------------------------------ logs
  integer tf [2]; string tlast [2]; int trep [2];
  initial begin
    tf[0] = 0; tf[1] = 0; trep[0] = 0; trep[1] = 0;
    if ($value$plusargs("iot=%s", s)) tf[0] = $fopen(s, "w");
    if ($value$plusargs("ctr=%s", s)) tf[1] = $fopen(s, "w");
  end
  task automatic tr(input int w, input logic [31:0] pc, input logic we, input logic [31:0] a, input logic [3:0] be,
                    input logic [31:0] d);
    string l; int sz, sh; logic [31:0] q;
    sz = 4; sh = 0;
    case (be)
      4'b1000: begin sz = 1; sh = 24; end
      4'b0100: begin sz = 1; sh = 16; a[1:0] = 2'd1; end
      4'b0010: begin sz = 1; sh = 8;  a[1:0] = 2'd2; end
      4'b0001: begin sz = 1; a[1:0] = 2'd3; end
      4'b1100: begin sz = 2; sh = 16; end
      4'b0011: begin sz = 2; a[1:0] = 2'd2; end
      default: ;
    endcase
    q = (d >> sh) & (sz == 1 ? 32'hFF : sz == 2 ? 32'hFFFF : '1);
    l = $sformatf("%h %s %0d %h %h", pc, we ? "W" : "R", sz, a, q);
    if (l == tlast[w]) trep[w]++;
    else begin
      if (trep[w] != 0) $fwrite(tf[w], "* %0d\n", trep[w]);
      $fwrite(tf[w], "%0d %s\n", n / 100, l); trep[w] = 0; tlast[w] = l;
    end
  endtask
  // a snapshot holds no open files
  always_ff @(posedge reopen) begin
    void'($value$plusargs("clks=%d", clks));
    void'($value$plusargs("until=%s", until_s));
    if ($value$plusargs("type=%s", keys)) begin todo = keys; next_pair(); typing <= 0; txn <= 0; txt <= 0; txsh <= '1; end
    if (!$value$plusargs("con=%s", s)) s = "/dev/null";
    con = $fopen(s, "w");
    for (int i = 0; i < 5; i++) if (fh[i] != 0) begin
      fh[i] = 0; if ($value$plusargs(sopt[i], s)) fh[i] = $fopen(s, "rb");
      if (fh[i] == 0) begin $display("FAIL image %0d missing", i); $finish; end
    end
    tf[0] = 0; tf[1] = 0;
    if ($value$plusargs("iot=%s", s)) tf[0] = $fopen(s, "w");
    if ($value$plusargs("ctr=%s", s)) tf[1] = $fopen(s, "w");
  end
  // sound: output changes (A) and register accesses (R, W)
  integer af = 0; logic [31:0] aq = 0;
  initial if ($value$plusargs("aud=%s", s)) af = $fopen(s, "w");
  always_ff @(posedge reopen) begin af = 0; if ($value$plusargs("aud=%s", s)) af = $fopen(s, "w"); end
  always_ff @(posedge clk) if (af != 0) begin
    aq <= {aud_l, aud_r};
    if (aq != {aud_l, aud_r}) $fwrite(af, "A %0d %0d %0d\n", n, aud_l, aud_r);
    if (u_core.d_sel[n38_pkg::D_SOUND] && u_core.d_ack[n38_pkg::D_SOUND])
      $fwrite(af, "%s %0d %0d %h\n", u_core.d_we ? "W" : "R", n, u_core.d_addr[2:0],
              u_core.d_we ? u_core.d_wd[7:0] : u_core.d_rd[n38_pkg::D_SOUND][7:0]);
    if (n[24:0] == 0) $fflush(af);
  end
  // NWB-251: I instruction word, B/b Input/Output Block word, A/D register
  // address/data, P o d palette and control, 1 o d one chip alone (o = 30-3E)
  integer qf = 0; longint q_n [4] = '{0, 0, 0, 0};
  initial if ($value$plusargs("qlog=%s", s)) qf = $fopen(s, "w");
  always_ff @(posedge reopen) begin qf = 0; if ($value$plusargs("qlog=%s", s)) qf = $fopen(s, "w"); end
  wire        q_on = u_core.u_fbc.q_acc && u_core.u_fbc.q_reg;
  wire [7:0]  q_off = {2'b00, u_core.d_addr[5:0]};
  wire [15:0] q_wd = u_core.u_fbc.wd16;
  always_ff @(posedge clk) if (qf != 0 && q_on && u_core.d_we && (!u_core.u_fbc.q_qp || u_core.u_fbc.q_qack)) begin
    // a QPDM port access is logged when the QPDMs take it
    case (q_off)
      8'h00:   begin $fwrite(qf, "I %h\n", q_wd); q_n[0]++; end
      8'h02:   begin $fwrite(qf, "B %h\n", q_wd); q_n[1]++; end
      8'h04:   $fwrite(qf, "A %h\n", q_wd);
      8'h06:   $fwrite(qf, "D %h\n", q_wd);
      8'h10, 8'h12, 8'h14, 8'h16, 8'h20: $fwrite(qf, "P %h %h\n", q_off, q_wd);
      default: $fwrite(qf, "1 %h %h\n", q_off, q_wd);
    endcase
  end
  // a device access of the IOP that has waited 100000 clocks
  int dev_wait = 0;
  always_ff @(posedge clk) begin
    dev_wait <= int'(u_core.u_iop_io.st) == 4 ? dev_wait + 1 : 0;
    if (dev_wait == 100000)
      $display("[%0d] IOP access waits: sel %b, %s %h, a20 %b, slot c %b, iop pc %h", n, u_core.d_sel,
               u_core.d_we ? "W" : "R", u_core.d_addr, u_core.d_a20, u_core.d_slotc, u_core.o_pc);
  end
  // +slottrace: every access to the color board, with the IOP's pc
  wire slot_tr = $test$plusargs("slottrace");
  always_ff @(posedge clk) if (slot_tr && u_core.u_fbc.sel && u_core.u_fbc.ack)
    $display("[%0d] slot %s %h %h pc %h", n, u_core.d_we ? "W" : "R", {u_core.d_a20, u_core.d_addr}, u_core.d_we ? u_core.u_fbc.wd16 : u_core.u_fbc.rd, u_core.o_pc);
  always_ff @(posedge clk) if (qf != 0 && u_core.u_fbc.q_acc && u_core.u_fbc.q_font && !u_core.d_we && u_core.u_fbc.font_hit) q_n[3]++;
  always_ff @(posedge clk) if (qf != 0 && u_core.u_fbc.qpdm && u_core.u_fbc.ack && !u_core.d_we && u_core.u_fbc.q_reg &&
                               u_core.d_addr[5:0] == 6'h02) begin
    $fwrite(qf, "b %h\n", u_core.u_fbc.rd); q_n[2]++;
  end
  always_ff @(posedge clk) if (qf != 0 && n[24:0] == 0) $fflush(qf);
  final if (c251) $display("NWB-251: %0d instruction words, %0d block words in, %0d out, %0d font reads", q_n[0], q_n[1], q_n[2], q_n[3]);
  logic run_q = 0, seen = 0;
  always_ff @(posedge clk) if (rst_n) begin
    if (tf[0] != 0 && (u_core.i_ack || u_core.i_berr) && u_core.i_fc != 3'd7 && u_core.i_addr[29] && u_core.i_addr[28:25] != 0)
      tr(0, u_core.o_pc, u_core.i_we, {2'b00, u_core.i_addr[29:2], 2'b00}, u_core.i_be,
         u_core.i_berr ? 32'd0 : u_core.i_we ? u_core.i_wdata : u_core.i_rdata);
    if (tf[1] != 0 && ce && (u_core.tr_mem_re || u_core.tr_mem_we) && u_core.tr_mem_addr[31:27] == 5'b00011 &&
        u_core.tr_mem_addr[26:24] != 3'd7)
      tr(1, u_core.tr_pc, u_core.tr_mem_we, u_core.tr_mem_addr, u_core.tr_mem_be,
         u_core.tr_mem_we ? u_core.tr_mem_wdata : u_core.tr_ld_data);
    run_q <= u_core.cpu_run;
    if (u_core.cpu_run != run_q) $display("[%0d us] R3000 %s, iop pc %h", n / 100, u_core.cpu_run ? "started" : "stopped", u_core.o_pc);
    if (ce && u_core.tr_valid && !seen) begin seen <= 1; $display("[%0d us] R3000 first instruction at %h", n / 100, u_core.tr_pc); end
    if (n[24:0] == 0) for (int i = 0; i < 2; i++) if (tf[i] != 0) $fflush(tf[i]);
  end
  logic [7:0] leds_q = 0;
  longint t_req = 0;
  always_ff @(posedge clk) if (rst_n) begin
    leds_q <= leds;
    if (leds != leds_q) $display("[%0d us] leds %b", n / 100, leds);
    if (v && (u_core.i_ack || u_core.i_berr || u_core.i_avec) && !u_core.u_iop_io.im_we | u_core.i_berr)
      if (u_core.u_iop_io.kind_q != 0)
      $display("[%0d] iop %s %h be %b = %h pc %h%s", n, u_core.i_we ? "W" : "R", {u_core.i_addr, 2'b00}, u_core.i_be,
        u_core.i_rdata, u_core.o_pc, u_core.i_berr ? " BERR" : u_core.i_avec ? " AVEC" : "");
    if (v && u_core.i_ack && u_core.i_we && u_core.u_iop_io.kind_q != 0)
      $display("[%0d] iop W %h be %b = %h pc %h", n, {u_core.i_addr, 2'b00}, u_core.i_be, u_core.i_wdata, u_core.o_pc);
    if (u_core.im_ack && u_core.im_we && u_core.im_addr == 25'(27'h7D3ED08 >> 2))
      $display("[%0d us] step %h", n / 100, u_core.im_wdata);
    if (pcn != 0 && n % pcn == 0) $display("[%0d] iop pc %h r3000 pc %h", n, u_core.o_pc, u_core.tr_pc);
    if (u_core.o_halted) begin $display("FAIL iop halted, pc %h", u_core.o_pc); $finish; end
    if (beat != 0 && n % beat == 0) begin $display("[clock %0d, iop pc %h, r3000 pc %h]", n, u_core.o_pc, u_core.tr_pc); $fflush; end
    if (u_core.off) begin $display("[%0d] POWER OFF", n); $finish; end
    if (n > clks) begin $display("\n%s at %0d clocks, iop pc %h", until_s == "" ? "end" : "FAIL: timeout", n, u_core.o_pc); $finish; end
  end
endmodule
`default_nettype wire
