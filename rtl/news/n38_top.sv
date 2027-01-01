// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// NWS-3860 behind the MiSTer shell: the machine (n38_core) with its clock
// enable, resets, ROM load and main memory in SDRAM.
//
//   ioctl --> loader --------+
//   core: R3000 -> bus_ce ---+--> n38_mem --> r3000_sdram --> SDRAM
//         other clients -----+
//
// The boot files, ld_file N for bootN.rom; bytes past a file's size are
// dropped:
//   0  EPROM, 64 KB, to 7C00000
//   1  ID ROM, 256 bytes, to the core
//   2  NWB-512 kanji ROM, 256 KB, to 7E80000; may be left out
//   3  NWB-225A font ROM, 1 MB, to 7F00000; may be left out
// The machine stays in reset while one loads, and until the SDRAM is up and
// files 0 and 1 are in whole. An ID ROM picked on the OSD (ld_pick) takes
// the place of file 1 until the core is loaded again: it resets the machine
// when it loads, and a file 1 load after it is dropped. The module size is taken when a load starts,
// so the ROMs stay where they were put. Its size is what Main reports.
`default_nettype none

module n38_top (
  input  logic        clk,          // 100 MHz
  input  logic        clk_pix,
  input  logic        pix_en,       // clk_pix: off while the pixel clock is set
  input  logic        pll_locked,
  input  logic        reset,        // request, synchronous to clk

  input  logic [2:0]  cfg_speed,    // R3000: 20, 25, 33.3, 40, 50 MHz
  input  logic [7:0]  cfg_sw1,
  input  logic [1:0]  cfg_mem,      // memory wanted: 16, 32, 48, 80 MB
  input  logic        cfg_iop25,    // 68030 at 25 MHz, not 20
  input  logic [2:0]  cfg_net,      // network: none, eth0, eth1, wlan0, tap0, macvlan
  input  logic        cfg_color,   // the color board wanted, not NWB-512
  input  logic        cfg_c251,     // the color board is an NWB-251
  input  logic [1:0]  cfg_dual,     // both boards: 1 NWB-225A on vid_*, NWB-512 through the
                                    // scaler; 2 the other way round; 3 NWB-225A and NWB-251;
                                    // 0 one board. Taken in reset, 1 and 2 also while running
  input  logic        cfg_hdmi_b,   // with 3: the NWB-251 through the scaler, else the NWB-225A
  input  logic        cfg_three,    // with 3: the NWB-512 too, on vid_*; taken in reset
  input  logic        cfg_wide,     // with 3: both color boards side by side through the scaler
  input  logic        fb_vbl,       // HDMI's vertical blanking, synchronised
  input  logic        pix_ok,       // the pixel clock is set as color asks, synchronised
  input  logic [1:0]  cfg_rot,      // NWB-512 turned: 0 no, 1 clockwise, 2 the other way
  input  logic        cfg_vesa,     // NWB-512 in the raster of VESA 1280x1024 at 108 MHz
  input  logic        cfg_guard,    // a changed hard disk image stops the machine until reset
  input  logic [1:0]  cfg_cdvol,    // CD audio: 0, -6, -12, -18 dB
  input  logic [15:0] sdram_sz,     // hps_io: 15 valid, 14 not a size, 1:0 1 32 MB, 2 64, 3 128
  output logic [1:0]  mem_fits,     // the module has 128 MB, 64 MB or more

  input  logic        ld_rom,       // high during a boot file's load
  input  logic [1:0]  ld_file,
  input  logic        ld_pick,      // high during a picked ID ROM's load
  input  logic        ld_wr,
  input  logic [26:0] ld_addr,
  input  logic [7:0]  ld_data,
  output logic        ld_wait,

  input  logic [4:0]       img_mounted,
  input  logic             img_readonly,
  input  logic [63:0]      img_size,
  output logic [4:0][31:0] sd_lba,
  output logic [4:0][5:0]  sd_blk_cnt,
  output logic [4:0]       sd_rd,
  output logic [4:0]       sd_wr,
  input  logic [4:0]       sd_ack,
  input  logic [13:0]      sd_buff_addr,
  input  logic [7:0]       sd_buff_dout,
  input  logic             sd_buff_wr,
  output logic [4:0][7:0]  sd_buff_din,

  input  logic [64:0] rtc,
  input  logic [10:0] ps2_key,
  input  logic [24:0] ps2_mouse,

  input  logic        uart_rxd,     // pins
  input  logic        uart_cts_n,
  output logic        uart_txd,
  output logic        uart_rts_n,

  input  logic        ddr_busy,     // DDRAM_*, on clk
  output logic [7:0]  ddr_burstcnt,
  output logic [28:0] ddr_addr,
  input  logic [63:0] ddr_dout,
  input  logic        ddr_dout_ready,
  output logic        ddr_rd,
  output logic [63:0] ddr_din,
  output logic [7:0]  ddr_be,
  output logic        ddr_we,

  output logic        color,       // the NWB-225A on vid_*; changes while running
  output logic [1:0]  fb_mode,      // the scaler's frame buffer: 0 off, 1 NWB-512, 2 NWB-225A, 3 NWB-251; ditto
  output logic        fb_wide,      // with 2 or 3: both color boards, 2560 x 1024
  output logic        fb_inter,     // the color boards' memories interleaved (news_cmap); steady
  output logic [1:0]  rot,          // cfg_rot as shown: taken as the NWB-512's blanking starts
  output logic        fbp_wr,       // its palette, on clk
  output logic [8:0]  fbp_a,
  output logic [23:0] fbp_d,
  output logic        ce_pix,       // clk_pix
  output logic        vid_hs,
  output logic        vid_vs,
  output logic        vid_de,
  output logic [7:0]  vid_r,
  output logic [7:0]  vid_g,
  output logic [7:0]  vid_b,

  output logic [7:0]  leds,
  output logic signed [15:0] aud_l, aud_r,
  output logic        rom_ok,
  output logic        running,
  output logic        disk_held,    // stopped so

  output logic        sdram_clk,
  output logic        sdram_cke,
  output logic [12:0] sdram_a,
  output logic [1:0]  sdram_ba,
  inout  wire  [15:0] sdram_dq,
  output logic        sdram_dqml,
  output logic        sdram_dqmh,
  output logic        sdram_ncs,
  output logic        sdram_nras,
  output logic        sdram_ncas,
  output logic        sdram_nwe
);

  // DDR3, by byte: the network's ring 30400000, the color board's picture
  // 30800000 to 309FFFFF, the disks' 8 KB, which CONF_STR names to Main, the
  // NWB-512's copy 30C00000 to 30CFFFFF; with the NWB-251 both color boards'
  // pictures 31000000 to 313FFFFF
  localparam logic [31:0] DSK_AREA = 32'h30A00000;

  // ------------------------------------------------------------ resets
  // Justification: (reg-c) PLL lock release synchronizer.
  logic [2:0] lock_s;
  always_ff @(posedge clk or negedge pll_locked) begin
    if (!pll_locked) lock_s <= 3'b000;
    else             lock_s <= {lock_s[1:0], 1'b1};
  end
  wire por_n = lock_s[2];

  // Justification: (reg-a) clocks since the last reason to be in reset.
  logic       want_rst, mem_up, ld_req;
  logic [7:0] rst_cnt;
  assign want_rst = reset || ld_rom || ld_pick || ld_req || !rom_ok || !mem_up;

  always_ff @(posedge clk) begin
    if (!por_n || want_rst)     rst_cnt <= 8'd0;
    else if (rst_cnt != 8'hFF)  rst_cnt <= rst_cnt + 8'd1;
  end

  // Justification: (reg-a) the machine reset, changing only with ce. It
  // falls on the first ce clock after the request, low from power-up.
  logic ce, ce_next, ce_rst_n;
  always_ff @(posedge clk) if (ce) ce_rst_n <= rst_cnt == 8'hFF;
  assign running = ce_rst_n;

  // ------------------------------------------------------------ speed
  logic [7:0] num, den;
  always_comb begin
    unique case (cfg_speed)
      3'd1:    {num, den} = {8'd1, 8'd4};    // 25 MHz
      3'd2:    {num, den} = {8'd1, 8'd3};    // 33.3
      3'd3:    {num, den} = {8'd2, 8'd5};    // 40
      3'd4:    {num, den} = {8'd1, 8'd2};    // 50
      default: {num, den} = {8'd1, 8'd5};    // 20
    endcase
  end

  r3000_throttle u_thr (.clk, .num, .den, .ce, .ce_next);

  // ------------------------------------------------------------ memory size
  // Justification: (reg-a) a module of 64 MB or more, and one of 128, as of
  // the last load; the last 16 MB of the memory fitted, taken in reset. A
  // size that the module does not hold gives 16 MB, as the menu then shows.
  logic       big, huge, ld_rom_q;
  logic [2:0] bank;
  assign mem_fits = {sdram_sz[0], 1'b1} & {2{sdram_sz[15] && !sdram_sz[14] && sdram_sz[1]}};
  always_ff @(posedge clk) begin
    if (!por_n)                   {huge, big} <= 2'b00;
    else if (ld_rom && !ld_rom_q) {huge, big} <= mem_fits;
  end
  always_ff @(posedge clk) ld_rom_q <= ld_rom;
  always_ff @(posedge clk) if (!ce_rst_n) begin
    unique case (cfg_mem)
      2'd1:    bank <= big  ? 3'd1 : 3'd0;
      2'd2:    bank <= big  ? 3'd2 : 3'd0;
      2'd3:    bank <= huge ? 3'd4 : 3'd0;
      default: bank <= 3'd0;
    endcase
  end

  // Justification: (reg-a) the display boards fitted and the 68030's speed,
  // taken in reset; the board on HDMI, kept while one board is asked for
  // until the reset takes it; (reg-b) the turn, the raster and the color
  // board on HDMI asked for, which the boards take at a frame's end, off
  // the OSD's register.
  logic       iop25, one_c, c251, two, three, hdmi_w, hdmi_b, vesa_w, wide_w;
  logic [1:0] rot_w, dual;
  always_ff @(posedge clk) if (!ce_rst_n) begin
    one_c <= cfg_color || cfg_dual == 2'd3;
    c251  <= cfg_c251;
    two   <= cfg_dual == 2'd3;
    three <= cfg_dual == 2'd3 && cfg_three;
    dual  <= cfg_dual == 2'd3 ? 2'd0 : cfg_dual;
    iop25 <= cfg_iop25;
  end
  always_ff @(posedge clk) begin
    rot_w  <= cfg_rot == 2'd3 ? 2'd0 : cfg_rot;
    if (cfg_dual == 2'd1 || cfg_dual == 2'd2) hdmi_w <= cfg_dual == 2'd2;
    vesa_w <= cfg_vesa;
    hdmi_b <= cfg_hdmi_b;
    wide_w <= cfg_wide;
  end

  // ------------------------------------------------------------ loader
  // Justification: (reg-a) the word being gathered, and the full word
  // waiting for the memory, so a byte that arrives meanwhile is safe.
  logic [23:0] ld_bytes;
  logic [31:0] ld_word;
  logic [21:2] ld_wa;               // in the top 4 MB
  logic [21:2] ld_va;               // where this byte's word goes
  logic        ld_in, ld_mem, ld_ack;
  logic        idrom_we;
  logic [7:0]  idrom_addr, idrom_data;

  // A byte of a boot file inside its file's size, and its word's place.
  always_comb begin
    ld_in = 1'b0;
    ld_va = {2'b00, ld_addr[19:2]};
    unique case (ld_file)
      2'd0: ld_in = ld_addr[26:16] == 11'd0;
      2'd1: ld_in = ld_addr[26:8] == 19'd0;
      2'd2: begin ld_in = ld_addr[26:18] == 9'd0; ld_va = {4'hA, ld_addr[17:2]}; end
      2'd3: begin ld_in = ld_addr[26:20] == 7'd0; ld_va = {2'b11, ld_addr[19:2]}; end
      default: ;
    endcase
  end
  assign ld_mem = ld_rom && ld_wr && ld_in && ld_file != 2'd1;

  always_ff @(posedge clk) if (ld_mem) ld_bytes <= {ld_bytes[15:0], ld_data};

  always_ff @(posedge clk) begin
    if (ld_mem && ld_addr[1:0] == 2'd3) begin
      ld_word <= {ld_bytes, ld_data};
      ld_wa   <= ld_va;
    end
  end

  always_ff @(posedge clk) begin
    if (!por_n)                              ld_req <= 1'b0;
    else if (ld_mem && ld_addr[1:0] == 2'd3) ld_req <= 1'b1;
    else if (ld_ack)                         ld_req <= 1'b0;
  end
  assign ld_wait = ld_req;

  // Justification: (reg-a) an ID ROM has been picked since power-on.
  logic picked, id_ld, id_ld_q;
  always_ff @(posedge clk)
    if (!por_n)       picked <= 1'b0;
    else if (ld_pick) picked <= 1'b1;
  assign id_ld = ld_pick || ld_rom && ld_file == 2'd1 && !picked;
  always_ff @(posedge clk) id_ld_q <= id_ld;

  // Justification: (reg-b) the ID ROM byte on its way to the core's RAM.
  always_ff @(posedge clk) begin
    idrom_we   <= id_ld && ld_wr && ld_addr[26:8] == 19'd0;
    idrom_addr <= ld_addr[7:0];
    idrom_data <= ld_data;
  end

  // Justification: (reg-a) files 0 and 1 have come in whole; a new load of
  // one clears its own.
  logic [1:0] got;
  always_ff @(posedge clk) begin
    if (!por_n || (ld_rom && !ld_rom_q && ld_file == 2'd0))                  got[0] <= 1'b0;
    else if (ld_rom && ld_wr && ld_file == 2'd0 && ld_addr == 27'hFFFF)      got[0] <= 1'b1;
    if (!por_n || (id_ld && !id_ld_q))                                       got[1] <= 1'b0;
    else if (id_ld && ld_wr && ld_addr == 27'hFF)                            got[1] <= 1'b1;
  end
  assign rom_ok = &got;

  // ------------------------------------------------------------ serial pins
  logic ser_rxd, ser_txd, ser_rts, cts_n;
  news_sync u_s_rxd (.clk, .d(uart_rxd),   .q(ser_rxd));
  news_sync u_s_cts (.clk, .d(uart_cts_n), .q(cts_n));
  assign uart_txd   = ser_txd;
  assign uart_rts_n = !ser_rts;

  // ------------------------------------------------------------ network
  // Justification: (reg-a) the station address, the 12 nibbles from 10 in
  // the ID ROM: what NEWS-OS gives the LANCE, for Main's receive filter.
  logic [47:0] net_mac;
  always_ff @(posedge clk)
    if (idrom_we && idrom_addr[7:4] == 4'h1 && idrom_addr[3:0] < 4'd12) net_mac <= {net_mac[43:0], idrom_data[3:0]};

  logic        net_tx_valid, net_tx_last, net_tx_abort, net_tx_ready, net_rx_valid, net_rx_last, net_rx_ready;
  logic [7:0]  net_tx_data, net_rx_data;
  logic        n_busy, n_dout_ready, n_rd, n_we;
  logic [7:0]  n_burst;
  logic [28:0] n_addr;
  logic [63:0] n_din;

  news_net u_net (
    .clk, .reset(!ce_rst_n), .enable(cfg_net != 3'd0), .iface(cfg_net), .mac(net_mac),
    .tx_valid(net_tx_valid), .tx_data(net_tx_data), .tx_last(net_tx_last), .tx_abort(net_tx_abort), .tx_ready(net_tx_ready),
    .rx_valid(net_rx_valid), .rx_data(net_rx_data), .rx_last(net_rx_last), .rx_ready(net_rx_ready),
    .ddr_busy(n_busy), .ddr_burstcnt(n_burst), .ddr_addr(n_addr), .ddr_dout, .ddr_dout_ready(n_dout_ready),
    .ddr_rd(n_rd), .ddr_din(n_din), .ddr_be(), .ddr_we(n_we)
  );

  // ------------------------------------------------------------ machine
  logic        fs_req, fs_ack, d0_req, d0_we, d0_ack, d1_req, d1_we, d1_ack;
  logic        im_req, im_we, im_tas, im_ack, fg_req, fg_we, fg_ack;
  logic [26:2] fs_addr, d0_addr, d1_addr, im_addr, fg_addr, r_addr;
  logic [3:0]  fs_burst, im_burst, fg_burst, r_burst;
  logic [3:0]  d0_be, d1_be, im_be, fg_be, r_be;
  logic [31:0] d0_wdata, d1_wdata, im_wdata, fg_wdata, r_wdata;
  logic        r_req, r_we, r_tas, r_ack, r_last, r_rst_n;
  logic [31:0] r_rdata, mem_rdata;
  logic        mem_last;

  logic        fd_busy, fd_dout_ready, fd_rd, fd_we;
  logic [28:0] fd_addr;
  logic [7:0]  fd_burst, fd_be;
  logic [63:0] fd_din;

  logic        dk_busy, dk_dout_ready, dk_rd, dk_we;
  logic [9:0]  dk_addr;
  logic [7:0]  dk_burst;
  logic [63:0] dk_din;

  logic        mf_we, mf_busy, mf_dout_ready;
  logic [28:0] mf_addr;
  logic [7:0]  mf_burst;
  logic [63:0] mf_din;

  n38_core u_core (
    .clk, .clk_pix, .pix_en, .ce, .ce_next, .por_n, .rst_n(ce_rst_n),
    .cfg_sw1, .cfg_bank(bank), .cfg_iop25(iop25), .cfg_color(one_c), .cfg_c251(c251), .cfg_two(two), .cfg_three(three), .cfg_wide(wide_w), .cfg_hdmi_b(hdmi_b), .cfg_dual(dual), .cfg_rot(rot_w), .rot, .cfg_vesa(vesa_w),
    .cfg_hdmi(hdmi_w), .fb_vbl, .pix_ok, .vid_color(color), .fb_mode, .fb_wide,
    .cfg_guard, .cfg_cdvol, .disk_held,
    .fs_req, .fs_addr, .fs_burst, .fs_ack,
    .d0_req, .d0_we, .d0_addr, .d0_be, .d0_wdata, .d0_ack,
    .d1_req, .d1_we, .d1_addr, .d1_be, .d1_wdata, .d1_ack,
    .im_req, .im_we, .im_tas, .im_addr, .im_be, .im_wdata, .im_burst, .im_ack,
    .fg_req, .fg_we, .fg_addr, .fg_be, .fg_wdata, .fg_burst, .fg_ack,
    .mem_last, .mem_rdata,
    .r_req, .r_we, .r_tas, .r_addr, .r_be, .r_wdata, .r_burst,
    .r_ack, .r_last, .r_rdata, .r_rst_n,
    .idrom_we, .idrom_addr, .idrom_data,
    .net_tx_valid, .net_tx_data, .net_tx_last, .net_tx_abort, .net_tx_ready,
    .net_rx_valid, .net_rx_data, .net_rx_last, .net_rx_ready,
    .img_mounted, .img_readonly, .img_size, .sd_lba, .sd_blk_cnt, .sd_rd, .sd_wr, .sd_ack,
    .sd_buff_addr, .sd_buff_dout, .sd_buff_wr, .sd_buff_din,
    .rtc, .ps2_key, .ps2_mouse,
    .ser_rxd, .ser_cts(!cts_n), .ser_txd, .ser_rts,
    .leds, .aud_l, .aud_r,
    .fd_busy, .fd_dout_ready, .fd_dout(ddr_dout), .fd_rd, .fd_we, .fd_addr, .fd_burst, .fd_din, .fd_be,
    .dk_busy, .dk_dout_ready, .dk_dout(ddr_dout), .dk_rd, .dk_we, .dk_addr, .dk_burst, .dk_din,
    .mf_we, .mf_addr, .mf_burst, .mf_din, .mf_busy, .fbp_wr, .fbp_a, .fbp_d,
    .ce_pix, .vid_hs, .vid_vs, .vid_de, .vid_r, .vid_g, .vid_b
  );

  assign fb_inter = two;

  // ------------------------------------------------------------ DDR3
  // m0, the color board, goes first, then the network or the NWB-512's
  // copy, and the disks, in turn. The reset is the power-up one, so that no
  // burst is cut.
  logic        s_busy, s_dout_ready, s_rd, s_we, t_busy, t_dout_ready, t_rd, t_we;
  logic [7:0]  s_burst, t_burst;
  logic [28:0] s_addr, t_addr;
  logic [63:0] s_din, t_din;

  news_ddr_share u_share_n (
    .clk, .rst_n(por_n),
    .a_rd(n_rd), .a_we(n_we), .a_addr(n_addr), .a_burst(n_burst), .a_din(n_din), .a_busy(n_busy), .a_dout_ready(n_dout_ready),
    .b_rd(1'b0), .b_we(mf_we), .b_addr(mf_addr), .b_burst(mf_burst), .b_din(mf_din), .b_busy(mf_busy), .b_dout_ready(mf_dout_ready),
    .busy(t_busy), .dout_ready(t_dout_ready), .rd(t_rd), .we(t_we), .addr(t_addr), .burst(t_burst), .din(t_din)
  );

  news_ddr_share #(.OUTREG(1'b1)) u_share (
    .clk, .rst_n(por_n),
    .a_rd(t_rd), .a_we(t_we), .a_addr(t_addr), .a_burst(t_burst), .a_din(t_din), .a_busy(t_busy), .a_dout_ready(t_dout_ready),
    .b_rd(dk_rd), .b_we(dk_we), .b_addr({DSK_AREA[31:13], dk_addr}), .b_burst(dk_burst), .b_din(dk_din),
    .b_busy(dk_busy), .b_dout_ready(dk_dout_ready),
    .busy(s_busy), .dout_ready(s_dout_ready), .rd(s_rd), .we(s_we), .addr(s_addr), .burst(s_burst), .din(s_din)
  );

  ddr_arb u_ddr (
    .clk, .rst_n(por_n),
    .m0_rd(fd_rd), .m0_we(fd_we), .m0_addr(fd_addr), .m0_burst(fd_burst), .m0_din(fd_din), .m0_be(fd_be),
    .m0_busy(fd_busy), .m0_dout_ready(fd_dout_ready),
    .m1_rd(s_rd), .m1_we(s_we), .m1_addr(s_addr), .m1_burst(s_burst), .m1_din(s_din), .m1_be(8'hFF),
    .m1_busy(s_busy), .m1_dout_ready(s_dout_ready),
    .ddr_busy, .ddr_dout_ready, .ddr_rd, .ddr_we, .ddr_addr, .ddr_burstcnt, .ddr_din, .ddr_be
  );

  // ------------------------------------------------------------ memory
  logic        b_req, b_we, b_ack;
  logic [26:2] b_addr;
  logic [3:0]  b_be;
  logic [31:0] b_wdata;
  logic [5:0]  b_burst;

  r3000_bus_ce u_bce (
    .clk, .ce, .ce_next, .rst_n(r_rst_n),
    .s_req(r_req), .s_take(1'b1), .s_we(r_we), .s_paddr(r_addr), .s_be(r_be), .s_wdata(r_wdata),
    .s_burst({2'b00, r_burst}), .s_ack(r_ack), .s_last(r_last), .s_rdata(r_rdata),
    .m_ready(1'b1), .m_req(b_req), .m_we(b_we), .m_paddr(b_addr), .m_be(b_be), .m_wdata(b_wdata),
    .m_burst(b_burst), .m_ack(b_ack), .m_last(mem_last), .m_rdata(mem_rdata)
  );

  logic        m_req, m_we, m_ack, m_last;
  logic [26:2] m_addr;
  logic [3:0]  m_be;
  logic [31:0] m_wdata, m_rdata;
  logic [5:0]  m_burst;

  n38_mem u_mem (
    .clk, .rst_n(por_n), .mod32(!big), .bank,
    .c_req   ({ld_req, fg_req, im_req, b_req, d1_req, d0_req, fs_req}),
    .c_we    ({1'b1, fg_we, im_we, b_we, d1_we, d0_we, 1'b0}),
    .c_tas   ({1'b0, 1'b0, im_tas, r_tas, 3'b000}),
    .c_addr  ({{5'h1F, ld_wa}, fg_addr, im_addr, b_addr, d1_addr, d0_addr, fs_addr}),
    .c_be    ({4'hF, fg_be, im_be, b_be, d1_be, d0_be, 4'hF}),
    .c_wdata ({ld_word, fg_wdata, im_wdata, b_wdata, d1_wdata, d0_wdata, 32'd0}),
    .c_burst ({4'd1, fg_burst, im_burst, b_burst[3:0], 4'd1, 4'd1, fs_burst}),
    .c_ack   ({ld_ack, fg_ack, im_ack, b_ack, d1_ack, d0_ack, fs_ack}),
    .c_last  (mem_last),
    .c_rdata (mem_rdata),
    .m_req, .m_we, .m_addr, .m_be, .m_wdata, .m_burst, .m_ack, .m_last, .m_rdata
  );

  r3000_sdram u_sdram (
    .clk, .rst_n(por_n), .ready(mem_up),
    .bus_req(m_req), .bus_we(m_we), .bus_paddr(m_addr), .bus_be(m_be), .bus_wdata(m_wdata),
    .bus_burst(m_burst), .bus_ack(m_ack), .bus_last(m_last), .bus_rdata(m_rdata),
    .sdram_clk, .sdram_cke, .sdram_a, .sdram_ba, .sdram_dq, .sdram_dqml, .sdram_dqmh,
    .sdram_ncs, .sdram_nras, .sdram_ncas, .sdram_nwe
  );

  logic unused;
  assign unused = ^{mf_dout_ready, b_burst[5:4], sdram_sz[13:2]};

endmodule
`default_nettype wire
