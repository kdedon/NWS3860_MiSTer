// n38_core with bus cycles in place of the 68030, the R3000 running boot.S,
// on the shared memory. Prints PASS or FAIL.
`timescale 1ns/1ps
`default_nettype none
module tb_core;
  int n_idon = 0;
  always @(posedge u_core.clk) if (u_core.u_lance.ev_idon) n_idon++;
  logic clk = 0; always #5 clk = !clk;
  logic ce, ce_next, por_n = 0, rst_n = 0;
  r3000_throttle u_thr (.clk, .num(8'd25), .den(8'd72), .ce, .ce_next);

  logic        fs_req, fs_ack, d0_req, d0_we, d0_ack, d1_req, d1_we, d1_ack;
  logic        im_req, im_we, im_tas, im_ack, fg_req, fg_we, fg_ack;
  logic [26:2] fs_addr, d0_addr, d1_addr, im_addr, fg_addr, r_addr;
  logic [3:0]  fs_burst, im_burst, fg_burst, r_burst, d0_be, d1_be, im_be, fg_be, r_be;
  logic [31:0] d0_wdata, d1_wdata, im_wdata, fg_wdata, r_wdata, r_rdata, mem_rdata;
  logic        r_req, r_we, r_tas, r_ack, r_last, r_rst_n, mem_last, ser_txd, ser_rts;
  logic [7:0]  leds;
  logic        idrom_we = 0; logic [7:0] idrom_addr = 0, idrom_data = 0;
  logic [64:0] rtc = 0; logic [10:0] ps2_key = 0; logic [24:0] ps2_mouse = 0;

  logic        color = 0, hdmi = 0, vid_color, fb_vbl = 0, c251 = 0, two = 0, three = 0, wide = 0, fb_wide;
  logic [1:0]  dual = 0, rot = 0, rot_on, fb_mode;
  logic        guard = 1, held;
  logic [3:0]  img_mnt = 0;
  logic [63:0] img_sz = 0;

  // news_pixclk's hold: a change of the rate asked for (the NWB-225A or the
  // NWB-512 turned on the video output, or the NWB-512 upright) holds the
  // pixel logic 2000 clocks later, for hold_len clocks (100000, or longer
  // for a slow PLL), as the pixel clock is set; pix_ok is low from the
  // change until the hold ends
  logic pix_en = 1, pix_ok = 1, pix86;
  int   hold_t = 0, hold_n = 0, hold_len = 100000;
  logic hold_tq = 0;
  assign pix86 = vid_color || rot_on != 0;
  always_ff @(posedge clk) begin
    hold_tq <= pix86;
    if (pix86 != hold_tq) hold_t <= hold_len + 2000;
    else if (hold_t != 0) hold_t <= hold_t - 1;
    pix_en <= !(hold_t != 0 && hold_t <= hold_len);
    pix_ok <= hold_t == 0 && pix86 == hold_tq;
    if (hold_t == hold_len) hold_n <= hold_n + 1;
  end
  // HDMI's vertical blanking: 60.1 Hz, 42 lines of 1125
  int vbl_t = 0;
  always_ff @(posedge clk) begin
    vbl_t  <= vbl_t == 1663000 ? 0 : vbl_t + 1;
    fb_vbl <= vbl_t >= 1600900;
  end
  wire x_vs = fb_mode == 2'd2 ? u_core.c_xvs : u_core.m_xvs;
  logic        mf_we, mf_busy = 0, fbp_wr;
  logic        fd_busy = 1, fd_dout_ready = 0, fd_rd, fd_we, vid_hs, vid_vs, vid_de;
  logic [63:0] fd_dout = 0, fd_din;
  logic [28:0] fd_addr;
  logic [7:0]  fd_burst, fd_be, vid_r, vid_g, vid_b;
  logic [28:0] mf_addr;
  logic [7:0]  mf_burst;
  logic [8:0]  fbp_a;
  logic [63:0] mf_din;
  logic [23:0] fbp_d;
  n38_core u_core (
    .clk, .clk_pix(clk), .pix_en, .ce, .ce_next, .por_n, .rst_n, .cfg_sw1(8'hA5), .cfg_bank(3'd0), .cfg_iop25(1'b0), .cfg_color(color), .cfg_c251(c251),
    .cfg_two(two), .cfg_three(three), .cfg_wide(wide), .cfg_hdmi_b(1'b0), .fb_wide,
    .cfg_dual(dual), .cfg_hdmi(hdmi), .fb_vbl, .pix_ok, .vid_color, .fb_mode, .cfg_rot(rot), .rot(rot_on), .cfg_vesa(1'b0), .cfg_guard(guard), .cfg_cdvol(2'd0), .disk_held(held), .mf_we, .mf_addr, .mf_burst, .mf_din, .mf_busy, .fbp_wr, .fbp_a, .fbp_d,
    .fd_busy, .fd_dout_ready, .fd_dout, .fd_rd, .fd_we, .fd_addr, .fd_burst, .fd_din, .fd_be,
    .dk_busy(1'b0), .dk_dout_ready(1'b0), .dk_dout(64'd0), .dk_rd(), .dk_we(), .dk_addr(), .dk_burst(), .dk_din(),
    .fs_req, .fs_addr, .fs_burst, .fs_ack, .d0_req, .d0_we, .d0_addr, .d0_be, .d0_wdata, .d0_ack,
    .d1_req, .d1_we, .d1_addr, .d1_be, .d1_wdata, .d1_ack,
    .im_req, .im_we, .im_tas, .im_addr, .im_be, .im_wdata, .im_burst, .im_ack,
    .fg_req, .fg_we, .fg_addr, .fg_be, .fg_wdata, .fg_burst, .fg_ack, .mem_last, .mem_rdata,
    .r_req, .r_we, .r_tas, .r_addr, .r_be, .r_wdata, .r_burst, .r_ack, .r_last, .r_rdata, .r_rst_n,
    .idrom_we, .idrom_addr, .idrom_data,
    .net_tx_valid(), .net_tx_data(), .net_tx_last(), .net_tx_abort(), .net_tx_ready(1'b1),
    .net_rx_valid(1'b0), .net_rx_data(8'd0), .net_rx_last(1'b0), .net_rx_ready(),
    .img_mounted(img_mnt), .img_readonly(1'b0), .img_size(img_sz), .sd_lba(), .sd_blk_cnt(), .sd_rd(), .sd_wr(),
    .sd_ack(4'd0), .sd_buff_addr(14'd0), .sd_buff_dout(8'd0), .sd_buff_wr(1'b0), .sd_buff_din(),
    .rtc, .ps2_key, .ps2_mouse, .ser_rxd(1'b1), .ser_cts(1'b1), .ser_txd, .ser_rts, .leds,
    .ce_pix(), .vid_hs, .vid_vs, .vid_de, .vid_r, .vid_g, .vid_b);

  logic        b_req, b_we, b_ack, m_req, m_we, m_ack, m_last, nc;
  logic [26:2] b_addr, m_addr;
  logic [3:0]  b_be, m_be;
  logic [31:0] b_wdata, m_wdata, m_rdata;
  logic [5:0]  b_burst, m_burst;
  r3000_bus_ce u_bce (.clk, .ce, .ce_next, .rst_n(r_rst_n), .s_req(r_req), .s_take(1'b1), .s_we(r_we),
    .s_paddr(r_addr), .s_be(r_be), .s_wdata(r_wdata), .s_burst({2'b00, r_burst}), .s_ack(r_ack), .s_last(r_last),
    .s_rdata(r_rdata), .m_ready(1'b1), .m_req(b_req), .m_we(b_we), .m_paddr(b_addr), .m_be(b_be),
    .m_wdata(b_wdata), .m_burst(b_burst), .m_ack(b_ack), .m_last(mem_last), .m_rdata(mem_rdata));
  n38_mem u_mem (.clk, .rst_n(por_n), .mod32(1'b1), .bank(3'd0),
    .c_req({1'b0, fg_req, im_req, b_req, d1_req, d0_req, fs_req}),
    .c_we({1'b1, fg_we, im_we, b_we, d1_we, d0_we, 1'b0}), .c_tas({2'b00, im_tas, r_tas, 3'b000}),
    .c_addr({25'd0, fg_addr, im_addr, b_addr, d1_addr, d0_addr, fs_addr}),
    .c_be({4'hF, fg_be, im_be, b_be, d1_be, d0_be, 4'hF}),
    .c_wdata({32'd0, fg_wdata, im_wdata, b_wdata, d1_wdata, d0_wdata, 32'd0}),
    .c_burst({4'd1, fg_burst, im_burst, b_burst[3:0], 4'd1, 4'd1, fs_burst}),
    .c_ack({nc, fg_ack, im_ack, b_ack, d1_ack, d0_ack, fs_ack}), .c_last(mem_last), .c_rdata(mem_rdata),
    .m_req, .m_we, .m_addr, .m_be, .m_wdata, .m_burst, .m_ack, .m_last, .m_rdata);

  logic [31:0] mem [8388608];
  logic [3:0] wn = 8; logic [5:0] dn = 0;
  wire [22:0] wa = 23'(m_addr) + 23'(dn);
  always_ff @(posedge clk) begin
    m_ack <= 0;
    if (!m_req || (m_ack && m_last)) begin wn <= 4'd8; dn <= 0; end
    else if (wn != 0) wn <= wn - 1;
    else begin
      m_ack <= 1; m_last <= m_we || dn + 1 >= m_burst; dn <= dn + 1; wn <= 4'd2;
      if (m_we) begin for (int k = 0; k < 4; k++) if (m_be[k]) mem[wa][8*k +: 8] <= m_wdata[8*k +: 8]; end
      else m_rdata <= mem[wa];
    end
  end

  // ------------------------------------------------------------ checks
  // the scaler's palette and the NWB-512's copy, as n38_core gives them
  // Beats are checked against the turn the board shows; the copy's fifo
  // still holds lines of the other for a while after a change (cp_skip).
  int pal_seen = 0, pal_n0 = 0, pal_n1 = 0, cp_n = 0, cp_bad = 0, cp_beat = 0, cp_on_one = 0, cp_skip = 0, cp_off = 0;
  logic [28:0] cp_a;
  bit cp_line [1024];
  logic [1:0] rot_q = 0;
  always_ff @(posedge clk) begin
    rot_q <= rot_on;
    if (rot_on != rot_q) cp_skip <= 3000; else if (cp_skip != 0) cp_skip <= cp_skip - 1;
  end
  always_ff @(posedge clk) begin
    if (fbp_wr && fb_mode == 2 && fbp_a == 8'd5 && fbp_d == 24'h123456) pal_seen++;
    if (fbp_wr && fb_mode == 1 && fbp_a == 8'd0 && fbp_d == 24'hFFFFFF) pal_n0++;
    if (fbp_wr && fb_mode == 1 && fbp_a == 8'd1 && fbp_d == 24'h000000) pal_n1++;
    if (fbp_wr && fb_mode == 1 && fbp_a > 8'd1) cp_bad++;
    if (mf_we && dual == 0) cp_on_one++;
    if (mf_we && !u_core.m_copy && cp_beat == 0) cp_off++;
    if (mf_we && !mf_busy) begin
      logic [28:0] a; logic [31:0] w; logic [7:0] e;
      a = cp_beat == 0 ? mf_addr : cp_a + 1;
      if (cp_beat == 0 && (mf_burst != 8'd4 || mf_addr[28:17] != 12'h30C)) cp_bad++;
      // byte 1024 y + x of the copy: pixel x of line y, bit 31 the leftmost;
      // turned, frame pixel (y, 1023 - x), or (815 - y, x)
      for (int k = 0; k < 8; k++) begin
        int x, y, sx, sy;
        x = 8 * int'(a[6:0]) + k; y = int'(a[16:7]);
        sx = rot_on == 1 ? y : rot_on == 2 ? 815 - y : x;
        sy = rot_on == 1 ? 1023 - x : rot_on == 2 ? x : y;
        w = mem[(32'h1E00000 >> 2) + 32'(sy) * 64 + 32'(sx / 32)];
        e = {7'd0, w[31 - sx % 32]};
        if (cp_skip == 0 && (mf_din[8*k +: 8] != e || (rot_on != 0 && y >= 816))) cp_bad++;
      end
      if (cp_skip == 0) cp_line[a[16:7]] = 1'b1;
      cp_a <= a; cp_beat <= (cp_beat + 1) % 4; cp_n++;
    end
  end
  // vsyncs the NWB-512 takes, and their spacing in clocks; where its
  // raster is when a change of turn is taken
  longint vs_n = 0, vs_last = -1, vs_lo = 64'h7FFFFFFF, vs_hi = 0, now_clk = 0;
  int vs_bad = 0, sw_bad = 0, sw_n = 0, vs_held = 0;
  bit vs_on = 0;
  always_ff @(posedge clk) begin
    now_clk <= now_clk + 1;
    if (vs_on && u_core.u_fb.vs_in && !u_core.u_fb.vs_q) begin
      if (!pix_en) vs_held++;
      if (vs_last >= 0) begin
        longint d; d = now_clk - vs_last;
        if (d < vs_lo) vs_lo <= d;
        if (d > vs_hi) vs_hi <= d;
        // 1106 x 1066 or 1360 x 1056 clocks a frame, one clock a pixel here
        if (d < 64'd1000000 || d > 64'd1700000) begin vs_bad++; $display("  vsyncs %0d clocks apart", d); end
      end
      vs_last <= now_clk; vs_n <= vs_n + 1;
    end
    if (rst_n && rot_on != rot_q && !dual[0]) begin
      sw_n++;
      if (u_core.u_fb.vc < u_core.u_fb.r_vact) begin sw_bad++; $display("  turn taken at line %0d", u_core.u_fb.vc); end
    end
  end
  int errs = 0, checks = 0; logic [31:0] q, sum; int n, cnt [13];
`include "swap_checks.svh"

  task automatic ck(input string what, input logic [31:0] got, input logic [31:0] want);
    checks++;
    if (got !== want) begin errs++; $display("  %s: %h, expected %h", what, got, want); end
  endtask
  always_ff @(posedge clk) for (int k = 0; k < 13; k++) if (u_core.d_ack[k] || (k == 0 && u_core.u_iop_io.p_ack)) cnt[k]++;
  logic [37:0] fbq [$];
  always_ff @(posedge clk) if (u_core.d_sel[12] && u_core.d_ack[12] && u_core.d_we)
    fbq.push_back({u_core.d_addr, u_core.d_be, u_core.d_wd});
  task automatic waitw(input logic [31:0] a, input logic [31:0] v, input string what);
    int t = 0; q = ~v;
    while (q != v && t < 200000) begin u_core.u_iop.rd(a, 4, q); t++; end
    ck(what, q, v);
  endtask
  // a new hard disk image, of n blocks; 0 ejects it
  task automatic mount0(input int n);
    @(posedge clk); img_mnt <= 4'b0001; img_sz <= 64'(n) * 512; @(posedge clk); img_mnt <= 4'b0000; img_sz <= 0;
    repeat (4) @(posedge clk);
  endtask
  // instructions the R3000 retires, and its bus requests, in n clocks
  int n_ret, n_req;
  task automatic watch(input int n);
    n_ret = 0; n_req = 0;
    repeat (n) begin @(posedge clk); n_ret += int'(u_core.tr_valid && ce); n_req += int'(r_req); end
  endtask
  task automatic key(input logic [7:0] c, input logic down);
    @(posedge clk); ps2_key <= {!ps2_key[10], down, 1'b0, c}; repeat (4) @(posedge clk);
  endtask

  // every size, alignment and data against a byte model
  logic [7:0] model [256];
  task automatic sweep(input logic [31:0] base, input string what);
    logic [31:0] d;
    for (int i = 0; i < 64; i++) begin
      d = $urandom; u_core.u_iop.wr(base + 4*i, 4, d);
      for (int k = 0; k < 4; k++) model[4*i + k] = d[8*(3-k) +: 8];
    end
    for (int i = 0; i < 400; i++) begin
      int sz, a; logic [31:0] w; sz = 1 << $urandom_range(0, 2); a = $urandom_range(0, 256 - sz);
      if ($urandom_range(0, 1) == 1) begin
        d = $urandom; u_core.u_iop.wr(base + a, sz, d);
        for (int k = 0; k < sz; k++) model[a + k] = d[8*(sz-1-k) +: 8];
      end else begin
        w = 0; for (int k = 0; k < sz; k++) w = {w[23:0], model[a + k]};
        u_core.u_iop.rd(base + a, sz, q); ck(what, q, w);
      end
    end
  endtask

  string fn; int f, r; logic [7:0] prog [4096];
  logic [1:0] seq_ext [5] = '{2'd1, 2'd2, 2'd0, 2'd2, 2'd0};
  logic [1:0] seq_own [6] = '{2'd1, 2'd2, 2'd0, 2'd2, 2'd1, 2'd0};
  initial begin
    for (int i = 0; i < 16384; i++) mem[(32'h1C00000 >> 2) + i] = 32'hE0000000 + i;
    repeat (20) @(posedge clk); por_n = 1;
    for (int i = 0; i < 256; i++) begin @(posedge clk); idrom_we <= 1; idrom_addr <= 8'(i); idrom_data <= 8'(i * 7 + 3); end
    @(posedge clk); idrom_we <= 0;
    repeat (100) @(posedge clk); @(posedge clk iff ce); rst_n <= 1; repeat (20) @(posedge clk);

    // ROM overlay, then RAM
    u_core.u_iop.rd(32'h0, 4, q);         ck("overlay", q, 32'hE0000000);
    u_core.u_iop.rd(32'hE0000104, 4, q);  ck("EPROM", q, 32'hE0000041);
    u_core.u_iop.wr(32'hE0000104, 4, 32'h0); u_core.u_iop.rd(32'hE0010104, 4, q); ck("EPROM after a write", q, 32'hE0000041);
    u_core.u_iop.wr(32'hE2000001, 1, 32'hFF);
    u_core.u_iop.wr(32'h0, 4, 32'hCAFEF00D); u_core.u_iop.rd(32'h0, 4, q); ck("RAM at 0", q, 32'hCAFEF00D);
    sweep(32'h00010000, "RAM"); sweep(32'hD8001000, "IOP RAM"); sweep(32'hE6200100, "LANCE RAM");
    u_core.u_iop.rd(32'h01000000, 4, q);  ck("unfitted RAM", {31'd0, u_core.u_iop.berr}, 0); ck("unfitted RAM", q, '1);
    // ROM's sizing pattern
    u_core.u_iop.wr(32'h0, 1, 32'h55); u_core.u_iop.wr(32'h01000000, 1, 32'hAA);
    u_core.u_iop.rd(32'h0, 1, q); ck("no wrap", q, 32'h55);

    // bus errors
    u_core.u_iop.rd(32'hEE700000, 1, q); ck("empty slot", {31'd0, u_core.u_iop.berr}, 1);
    if (u_core.u_iop.took < 1980 || u_core.u_iop.took > 2040) ck("bus timer", u_core.u_iop.took, 2000);
    u_core.u_iop.wr(32'hEE700000, 2, 0); ck("empty slot W", {31'd0, u_core.u_iop.berr}, 1);
    u_core.u_iop.rd(32'hEEF80000, 2, q); ck("NWB-512 there", {31'd0, u_core.u_iop.berr}, 0);
    u_core.u_iop.rd(32'hE62C0000, 1, q); ck("audio acked", {31'd0, u_core.u_iop.berr}, 0);

    // frame buffer accesses as it sees them: halfwords in order, a lone byte in its lane
    for (int i = 0; i < 60; i++) begin
      int sz, a; logic [31:0] d; logic [31:0] e; sz = i % 3 == 0 ? 4 : i % 3; a = $urandom_range(0, 255) & ~(sz - 1);
      if (sz == 4 && i[0]) a = a | 2;                              // longword on a halfword boundary
      d = $urandom; fbq.delete(); u_core.u_iop.wr(32'hEEF90000 + a, sz, d);
      ck("slot accesses", fbq.size(), sz == 4 ? 2 : 1);
      for (int k = 0; k < fbq.size(); k++) begin
        ck("slot address", {12'd0, fbq[k][37:18]} & 32'hFFFFE, (32'h90000 + a + 2 * k) & 32'hFFFFE);
        ck("slot lanes", {30'd0, fbq[k][17:16]}, sz == 1 ? (a[0] ? 1 : 2) : 3);
        e = sz == 4 ? (k == 0 ? d[31:16] : d[15:0]) : sz == 2 ? d[15:0] : a[0] ? d[7:0] : {d[7:0], 8'd0};
        ck("slot data", {16'd0, fbq[k][15:0] & {{8{fbq[k][17]}}, {8{fbq[k][16]}}}}, e);
      end
    end
    for (int i = 0; i < 15; i++) begin
      u_core.u_iop.rd(32'hEE000000 + (i << 20) + 32'h80000, 2, q); ck("empty slot area", {31'd0, u_core.u_iop.berr}, 1);
    end

    // ID ROM and switches: one access per byte
    for (int i = 0; i < 64; i++) begin
      int sz, a; logic [31:0] w; sz = 1 << $urandom_range(0, 2); a = $urandom_range(0, 256 - sz); w = 0;
      for (int k = 0; k < sz; k++) w = {w[23:0], 8'((a + k) * 7 + 3)};
      n = cnt[11]; u_core.u_iop.rd(32'hEC000000 + a, sz, q); ck("ID ROM", q, w); ck("ID ROM count", cnt[11] - n, sz);
    end
    u_core.u_iop.rd(32'hEC000100, 1, q); ck("switches", q, 32'hA5);

    // RTC: set, wide accesses, hour tens with bit 3
    u_core.u_iop.wr(32'hE618000F, 1, 4); n = cnt[6];
    u_core.u_iop.wr(32'hE6180000, 4, 32'h05040302); ck("RTC writes", cnt[6] - n, 4);
    u_core.u_iop.wr(32'hE6180004, 2, 32'h030A);     // hour 23, tens + 8
    u_core.u_iop.rd(32'hE6180001, 2, q); ck("RTC s10, m1", q & 32'h0F0F, 32'h0403);
    u_core.u_iop.rd(32'hE6180004, 2, q); ck("RTC hour", q & 32'h0F03, 32'h0302);

    // keyboard: a pop per read, level 5, autovector
    key(8'h1C, 1); key(8'h1C, 0);
    u_core.u_iop.rd(32'hE6100001, 1, q); ck("key status", q & 32'h88, 32'h80); ck("no level", {29'd0, u_core.i_ipl}, 0);
    u_core.u_iop.wr(32'hE6100002, 1, 1); repeat (4) @(posedge clk); ck("level 5", {29'd0, u_core.i_ipl}, 5);
    u_core.u_iop.iack(5, q); ck("autovector 5", {31'd0, u_core.u_iop.avec}, 1);
    u_core.u_iop.rd(32'hE6100000, 1, sum); u_core.u_iop.rd(32'hE6100000, 1, q); ck("release", q, sum | 32'h80);
    u_core.u_iop.rd(32'hE6100001, 1, q); ck("key empty", q & 32'h88, 32'h08);
    repeat (4) @(posedge clk); ck("level gone", {29'd0, u_core.i_ipl}, 0);
    u_core.u_iop.wr(32'hE6100002, 1, 0);

    // mouse: right 5, up 3, left button; y is down on the NEWS side
    @(posedge clk); ps2_mouse <= {!ps2_mouse[24], 8'd3, 8'd5, 8'h09}; repeat (8) @(posedge clk);
    u_core.u_iop.rd(32'hE6100001, 1, q); ck("mouse status", q & 32'h44, 32'h40);
    u_core.u_iop.rd(32'hE6100005, 1, q); ck("mouse sync", q, 32'h91);
    u_core.u_iop.rd(32'hE6100005, 1, q); ck("mouse dx", q, 5);
    u_core.u_iop.rd(32'hE6100005, 1, q); ck("mouse dy", q, 32'h7D);
    u_core.u_iop.rd(32'hE6100001, 1, q); ck("mouse empty", q & 32'h44, 32'h04);

    // SOFTINTR, timer
    u_core.u_iop.wr(32'hE2000004, 1, 1); repeat (4) @(posedge clk); ck("level 2", {29'd0, u_core.i_ipl}, 2);
    u_core.u_iop.wr(32'hE2000004, 1, 0);
    u_core.u_iop.wr(32'hE2000003, 1, 1);
    wait (u_core.i_ipl == 6); u_core.u_iop.wr(32'hE2000003, 1, 0); repeat (4) @(posedge clk);
    ck("timer off", {29'd0, u_core.i_ipl}, 0);

    // SCC: WR2 = 80 with the vector read while the channel B pointer is set
    u_core.u_iop.wr(32'hE6140002, 1, 2); u_core.u_iop.wr(32'hE6140002, 1, 32'h80);
    u_core.u_iop.wr(32'hE6140000, 1, 32'h0C); u_core.u_iop.wr(32'hE6140000, 1, 32'h5A);   // WR12 B
    u_core.u_iop.wr(32'hE6140000, 1, 32'h0C);
    force u_core.irq_scc = 1; repeat (4) @(posedge clk); ck("SCC level", {29'd0, u_core.i_ipl}, 5);
    u_core.u_iop.iack(5, q); ck("SCC vector", q & 32'hF1, 32'h80); ck("not auto", {31'd0, u_core.u_iop.avec}, 0);
    release u_core.irq_scc;
    u_core.u_iop.rd(32'hE6140000, 1, q); ck("pointer kept", q, 32'h5A);

    // LANCE: RAP and a CSR
    u_core.u_iop.wr(32'hE6300002, 2, 3); u_core.u_iop.wr(32'hE6300000, 2, 6);
    u_core.u_iop.rd(32'hE6300000, 2, q); ck("CSR3", q & 7, 6);
    u_core.u_iop.wr(32'hE6300002, 2, 1); u_core.u_iop.rd(32'hE6300002, 2, q); ck("RAP", q, 1);
    // INIT with STRT as the LANCE driver does it: INIT stays 1 and the block is read once
    for (int i = 0; i < 12; i++) u_core.u_iop.wr(32'hE6200000 + 2*i, 2, i == 8 ? 32'h100 : i == 10 ? 32'h200 : 0);
    u_core.u_iop.wr(32'hE6200102, 2, 0); u_core.u_iop.wr(32'hE6200202, 2, 0);      // no descriptor owned
    for (int i = 0; i < 4; i++) begin
      u_core.u_iop.wr(32'hE6300002, 2, (i + 1) & 3);
      u_core.u_iop.wr(32'hE6300000, 2, i == 2 ? 5 : i == 3 ? 32'h43 : 0);
    end
    n_idon = 0; repeat (4000) @(posedge clk);
    u_core.u_iop.rd(32'hE6300000, 2, q); ck("CSR0 after INIT, STRT", q, 32'h01F3);
    u_core.u_iop.wr(32'hE6300000, 2, q & 32'hFFBF); u_core.u_iop.wr(32'hE6300000, 2, 32'h40);
    u_core.u_iop.rd(32'hE6300000, 2, q); ck("CSR0 acknowledged", q, 32'h0073);
    repeat (4000) @(posedge clk); ck("one initialisation", n_idon, 1);
    u_core.u_iop.wr(32'hE6300000, 2, 4); u_core.u_iop.rd(32'hE6300000, 2, q); ck("CSR0 after STOP", q, 4);

    // ------------------------------------------------------------ R3000
    u_core.u_iop.rd(32'hE3000000, 1, q); ck("INTST bit 4", q & 32'h10, 0);
    if (!$value$plusargs("prog=%s", fn)) fn = "boot.bin";
    f = $fopen(fn, "rb"); if (f == 0) begin $display("FAIL no %s", fn); $finish; end
    r = $fread(prog, f); $fclose(f);
    for (int i = 0; i < (r + 3) / 4; i++)
      u_core.u_iop.wr(32'h00C00000 + 4*i, 4, {prog[4*i], prog[4*i+1], prog[4*i+2], prog[4*i+3]});
    sum = 0;
    for (int i = 0; i < 1024; i++) begin q = $urandom; sum += q; u_core.u_iop.wr(32'h4000 + 4*i, 4, q); end
    for (int i = 0; i < 16; i++) u_core.u_iop.wr(32'h2000 + 4*i, 4, 0);
    u_core.u_iop.wr(32'h3000, 4, 32'h00000001);       // semaphore word with another flag in it
    u_core.u_iop.wr(32'h3004, 4, 0);
    ck("R3000 stopped", {31'd0, leds[6]}, 0);
    u_core.u_iop.wr(32'hE2800010, 1, 1);
    u_core.u_iop.wr(32'hE2800000, 1, 1);
    waitw(32'h2028, 1, "R3000 ready");
    u_core.u_iop.rd(32'h2000, 4, q); ck("alive", q, 32'h12345678);
    u_core.u_iop.rd(32'h2004, 4, q); ck("big-endian", q, 32'h34);
    u_core.u_iop.rd(32'h2008, 4, q); ck("window closed", q, 1);
    u_core.u_iop.rd(32'h200C, 4, q); ck("cause DBE", q & 32'h7C, 32'h1C);
    u_core.u_iop.rd(32'h2010, 4, q); ck("UBUS read", q, 2);
    u_core.u_iop.rd(32'h2014, 4, q); ck("Int4", q & 32'hFC00, 32'h4000);
    u_core.u_iop.rd(32'h2018, 4, q); ck("error address", q, 32'h10123458);
    u_core.u_iop.rd(32'h201C, 4, q); ck("Int4 cleared", q & 32'hFC00, 0);
    u_core.u_iop.rd(32'h2020, 4, q); ck("timer", q, 32'h1000);
    u_core.u_iop.rd(32'h2024, 4, q); ck("timer cleared", q, 0);
    ck("LED", {30'd0, leds[1:0]}, 2);
    for (int i = 0; i < 8; i++) begin
      u_core.u_iop.wr(32'hE2800008, 1, 1);
      n = 0; while (u_core.i_ipl != 4 && n < 20000) begin @(posedge clk); n++; end
      ck("level 4 from the R3000", {29'd0, u_core.i_ipl}, 4);
      u_core.u_iop.rd(32'hE3000000, 1, q); ck("INTST", q & 32'h10, 32'h10);
      u_core.u_iop.rd(32'hE3800000, 1, q); ck("IPC INTST", q, 1);
      u_core.u_iop.wr(32'hE2800018, 1, 0); repeat (4) @(posedge clk); ck("cleared", {29'd0, u_core.i_ipl}, 0);
    end
    for (int i = 0; i < 100; i++) begin
      do u_core.u_iop.rd(32'h08003000, 4, q); while (q[31]);
      u_core.u_iop.rd(32'h3004, 4, q); repeat ($urandom_range(0, 60)) @(posedge clk);
      u_core.u_iop.wr(32'h3004, 4, q + 1); u_core.u_iop.wr(32'h08003000, 4, 0);
    end
    waitw(32'h2034, 1, "R3000 done");
    u_core.u_iop.rd(32'h202C, 4, q); ck("interrupt clears", q, 0);
    u_core.u_iop.rd(32'h2038, 4, q); ck("FPU on Int3", q, 32'h2000);
    u_core.u_iop.rd(32'h2030, 4, q); ck("cached sum", q, sum);
    u_core.u_iop.rd(32'h3004, 4, q); ck("lock count", q, 200);
    u_core.u_iop.rd(32'h3000, 4, q); ck("semaphore word", q, 32'h00000001);

    // the disk swap guard: the R3000 spins, the disk has seen no data command
    watch(3000); ck("spins", n_ret > 100, 1);
    mount0(4000); ck("held by a disk in an empty slot", held, 0);
    mount0(5000); ck("held by an unused disk", held, 0);
    force u_core.u_disk.used = 1'b1; @(posedge clk); release u_core.u_disk.used;   // a data command
    guard <= 0; mount0(6000); ck("held with the guard off", held, 0);
    watch(3000); ck("spins with the guard off", n_ret > 100, 1);
    guard <= 1; @(posedge clk); ck("held as the guard comes on", held, 0);
    mount0(7000); ck("not held by a changed disk", held, 1);
    ck("68030 not held", u_core.u_iop.hold, 1);
    repeat (200) @(posedge clk);                                           // a bus cycle under way ends
    watch(20000); ck("R3000 retires while held", n_ret, 0); ck("R3000 bus while held", n_req, 0);
    ck("still held", held, 1);
    guard <= 0; watch(5000); ck("let go by the guard off", held, 1); ck("R3000 retires, guard off", n_ret, 0);
    guard <= 1;
    mount0(0); ck("ejected: still held", held, 1);
    mount0(7000);
    // reset: running again, the guard clear
    @(posedge clk iff ce); rst_n <= 0; repeat (20) @(posedge clk); @(posedge clk iff ce); rst_n <= 1; repeat (20) @(posedge clk);
    ck("held after reset", held, 0); ck("68030 held after reset", u_core.u_iop.hold, 0);
    mount0(7000); ck("held by a disk unused since the reset", held, 0);
    u_core.u_iop.wr(32'hE2000001, 1, 32'hFF);                                // the ROM overlay off
    u_core.u_iop.wr(32'h2028, 4, 0);
    u_core.u_iop.wr(32'hE2800010, 1, 1); u_core.u_iop.wr(32'hE2800000, 1, 1);
    waitw(32'h2028, 1, "R3000 ready after the reset");
    watch(3000); ck("R3000 runs after the reset", n_ret > 100, 1);
    ck("cycles of a held 68030", u_core.u_iop.held_cycles, 0);
    u_core.u_iop.wr(32'hE2800000, 1, 0); repeat (20) @(posedge clk); ck("R3000 stopped again", {31'd0, leds[6]}, 0);
    // the other display board: its addresses, and a bus error from the first one
    @(posedge clk iff ce); rst_n <= 0; repeat (20) @(posedge clk); color <= 1; repeat (20) @(posedge clk);
    @(posedge clk iff ce); rst_n <= 1; repeat (50) @(posedge clk);
    for (int i = 0; i < 16; i++) begin
      u_core.u_iop.rd(32'hEE000000 + (i << 20) + 32'h80000, 2, q);
      ck($sformatf("slot area %0h, NWB-225A", i), {31'd0, u_core.u_iop.berr}, i != 6 && i != 7);
      u_core.u_iop.rd(32'hFE000000 + (i << 20) + 32'h80000, 2, q);
      ck("the other image", {31'd0, u_core.u_iop.berr}, i != 6 && i != 7);
    end
    u_core.u_iop.rd(32'hEE780000, 2, q); ck("NWB-225A status", q & 32'hFFE3, 32'h0040);
    for (int i = 0; i < 64; i++) mem[(32'h1F00000 >> 2) + i * 4099] = $urandom;
    for (int i = 0; i < 64; i++) begin
      u_core.u_iop.rd(32'hEE600000 + i * 4099 * 4, 4, q); ck("font word", q, mem[(32'h1F00000 >> 2) + i * 4099]);
      u_core.u_iop.rd(32'hEE600002 + i * 4099 * 4, 2, q); ck("font halfword", q, {16'd0, mem[(32'h1F00000 >> 2) + i * 4099][15:0]});
    end
    @(posedge clk iff ce); rst_n <= 0; repeat (20) @(posedge clk); color <= 0; repeat (20) @(posedge clk);
    @(posedge clk iff ce); rst_n <= 1; repeat (50) @(posedge clk);
    u_core.u_iop.rd(32'hEE780000, 2, q); ck("NWB-225A gone", {31'd0, u_core.u_iop.berr}, 1);
    u_core.u_iop.rd(32'hEEF80000, 2, q); ck("NWB-512 back", {31'd0, u_core.u_iop.berr}, 0);

    // NWB-251: its ROM and registers; anything else a bus error, as late as at an empty slot
    begin
      longint t_empty, t_nak;
      t_empty = longint'($time); u_core.u_iop.rd(32'hEE780000, 2, q); t_empty = longint'($time) - t_empty;
      @(posedge clk iff ce); rst_n <= 0; repeat (20) @(posedge clk); color <= 1; c251 <= 1; repeat (20) @(posedge clk);
      @(posedge clk iff ce); rst_n <= 1; repeat (50) @(posedge clk);
      u_core.u_iop.rd(32'hEE600000, 4, q); ck("NWB-251 ROM", q, 32'h00000107); ck("NWB-251 ROM acked", {31'd0, u_core.u_iop.berr}, 0);
      u_core.u_iop.rd(32'hEE600020, 4, q); ck("NWB-251 ID", q, 32'h00000001);
      u_core.u_iop.rd(32'hEE600024, 4, q); ck("NWB-251 no monitor module", q, 32'h80000000);
      u_core.u_iop.rd(32'hEE610038, 2, q); ck("NWB-251 status acked", {31'd0, u_core.u_iop.berr}, 0);
      ck("NWB-251 status: room, idle", q & 32'h4400, 32'h4400);
      t_nak = longint'($time); u_core.u_iop.rd(32'hEE780000, 2, q); t_nak = longint'($time) - t_nak;
      ck("NWB-251 font ROM out of view", {31'd0, u_core.u_iop.berr}, 1);
      $display("bus error after %0d at an empty slot, %0d at the NWB-251", t_empty, t_nak);
      ck("NWB-251 bus error as late as at an empty slot", t_nak == t_empty, 1);
      u_core.u_iop.wr(32'hEE6A0000, 2, 0); ck("NWB-251 W elsewhere", {31'd0, u_core.u_iop.berr}, 1);
      u_core.u_iop.rd(32'hEEF80000, 2, q); ck("NWB-251 alone: no NWB-512", {31'd0, u_core.u_iop.berr}, 1);
      @(posedge clk iff ce); rst_n <= 0; repeat (20) @(posedge clk); color <= 0; c251 <= 0; repeat (20) @(posedge clk);
      @(posedge clk iff ce); rst_n <= 1; repeat (50) @(posedge clk);
      u_core.u_iop.rd(32'hEEF80000, 2, q); ck("NWB-512 back after the NWB-251", {31'd0, u_core.u_iop.berr}, 0);
    end

    // two boards, each way round
    for (int i = 0; i < 65536; i++) mem[(32'h1E00000 >> 2) + i] = $urandom;
    for (int d = 1; d < 3; d++) begin
      @(posedge clk iff ce); rst_n <= 0; repeat (20) @(posedge clk); color <= d == 2; dual <= 2'(d); hdmi <= d == 2; repeat (20) @(posedge clk);
      @(posedge clk iff ce); rst_n <= 1; repeat (50) @(posedge clk);
      for (int i = 0; i < 16; i++) begin
        u_core.u_iop.rd(32'hEE000000 + (i << 20) + 32'h80000, 2, q);
        ck($sformatf("slot area %0h, both", i), {31'd0, u_core.u_iop.berr}, i != 6 && i != 7 && i != 15);
      end
      u_core.u_iop.rd(32'hEE780000, 2, q); ck("both: NWB-225A status", q & 32'hFFE3, 32'h0040);
      u_core.u_iop.rd(32'hEEF80000, 2, q); ck("both: NWB-512 status", q & 32'hFFE3, 32'h0020);
      cp_n = 0; cp_bad = 0;
      for (int i = 0; i < 32; i++) begin
        u_core.u_iop.rd(32'hEE600000 + i * 4099 * 4, 4, q); ck("both: NWB-225A font", q, mem[(32'h1F00000 >> 2) + i * 4099]);
        u_core.u_iop.rd(32'hEEFC0000 + (i * 1031 % 65536) * 4, 4, q);
        ck("both: NWB-512 font", q, mem[(32'h1E80000 >> 2) + i * 1031 % 65536]);
      end
      // vsync of the board behind the scaler, in its status, from the raster in core clocks
      @(posedge clk iff x_vs); repeat (10) @(posedge clk);
      for (int i = 0; i < 20; i++) begin
        u_core.u_iop.rd(d == 1 ? 32'hEEF80000 : 32'hEE780000, 2, q); ck("vsync in the status", {31'd0, q[2]}, 1);
      end
      @(posedge clk iff !x_vs); repeat (10) @(posedge clk);
      for (int i = 0; i < 20; i++) begin
        u_core.u_iop.rd(d == 1 ? 32'hEEF80000 : 32'hEE780000, 2, q); ck("no vsync in the status", {31'd0, q[2]}, 0);
      end
      if (d == 2) begin
        // a color of the palette, as the scaler gets it
        fbq.delete();
        u_core.u_iop.wr(32'hEE7C0000, 2, 32'h0005);
        u_core.u_iop.wr(32'hEE7C0002, 2, 32'h0012); u_core.u_iop.wr(32'hEE7C0002, 2, 32'h0034);
        pal_seen = 0; u_core.u_iop.wr(32'hEE7C0002, 2, 32'h0056); repeat (5) @(posedge clk);
        ck("palette to the scaler", pal_seen, 1);
      end else begin
        repeat (5) @(posedge clk);
        ck("NWB-512 palette written", pal_n0 > 0 && pal_n1 > 0, 1);
        // the copy: lines as the board fetches them
        while (cp_n < 26 * 4 * 40) @(posedge clk);
        ck("copied beats wrong", cp_bad, 0);
      end
    end
    // three boards: the NWB-512 on the video output on its own raster, both
    // color boards behind the scaler on the core-clock raster, side by side
    @(posedge clk iff ce); rst_n <= 0; repeat (20) @(posedge clk);
    color <= 1; dual <= 0; hdmi <= 0; two <= 1; three <= 1; wide <= 1; repeat (20) @(posedge clk);
    @(posedge clk iff ce); rst_n <= 1; repeat (50) @(posedge clk);
    for (int i = 0; i < 16; i++) begin
      u_core.u_iop.rd(32'hEE000000 + (i << 20) + 32'h80000, 2, q);
      ck($sformatf("slot area %0h, three", i), {31'd0, u_core.u_iop.berr}, i != 6 && i != 7 && i != 15);
    end
    u_core.u_iop.rd(32'hEE780000, 2, q); ck("three: NWB-225A status", q & 32'hFFE3, 32'h0040);
    u_core.u_iop.rd(32'hEEF80000, 2, q); ck("three: NWB-512 status", q & 32'hFFE3, 32'h0020);
    u_core.u_iop.rd(32'hEE6E0000, 4, q); ck("three: NWB-251 ROM", q, 32'h00000107);
    u_core.u_iop.rd(32'hEE6F0038, 2, q); ck("three: NWB-251 status", q & 32'h4400, 32'h4400);
    for (int i = 0; i < 16; i++) begin
      u_core.u_iop.rd(32'hEEFC0000 + (i * 1031 % 65536) * 4, 4, q);
      ck("three: NWB-512 font", q, mem[(32'h1E80000 >> 2) + i * 1031 % 65536]);
    end
    ck("three: the NWB-512 on the video output", {31'd0, vid_color}, 0);
    ck("three: no color scan-out", {31'd0, u_core.c_scan}, 0);
    ck("three: color boards on the core-clock raster", {31'd0, u_core.c_ext}, 1);
    n = 0; while (!(fb_mode == 2'd2 && fb_wide) && n < 4000000) begin @(posedge clk); n++; end
    ck("three: the scaler shows both side by side", {29'd0, fb_wide, fb_mode}, 32'h6);
    @(posedge clk iff u_core.c_xvs); repeat (10) @(posedge clk);
    for (int i = 0; i < 10; i++) begin
      u_core.u_iop.rd(32'hEE780000, 2, q); ck("three: NWB-225A vsync from the core-clock raster", {31'd0, q[2]}, 1);
    end
    @(posedge clk iff !u_core.c_xvs); repeat (10) @(posedge clk);
    u_core.u_iop.rd(32'hEE780000, 2, q); ck("three: NWB-225A vsync ends", {31'd0, q[2]}, 0);
    @(posedge clk iff u_core.u_fb.vs_in); repeat (10) @(posedge clk);
    u_core.u_iop.rd(32'hEEF80000, 2, q); ck("three: NWB-512 vsync from its own raster", {31'd0, q[2]}, 1);
    two <= 0; three <= 0; wide <= 0;

    // the NWB-512 turned behind the scaler, each way: lines 1024 pixels long
    for (int r = 1; r < 3; r++) begin
      @(posedge clk iff ce); rst_n <= 0; repeat (20) @(posedge clk); color <= 0; dual <= 2'd1; hdmi <= 0; rot <= 2'(r);
      repeat (20) @(posedge clk);
      @(posedge clk iff ce); rst_n <= 1; repeat (50) @(posedge clk);
      cp_n = 0; cp_bad = 0;
      while (cp_n < 32 * 4 * 900) @(posedge clk);     // past the end of a frame
      ck($sformatf("turned %0d: copied beats wrong", r), cp_bad, 0);
      ck($sformatf("turned %0d: as shown", r), {30'd0, rot_on}, r);
    end
    // changed while running, behind the scaler: from the first whole frame
    // after the change every line is copied, and right
    @(posedge clk iff ce); rst_n <= 0; repeat (20) @(posedge clk); color <= 0; dual <= 2'd1; hdmi <= 0; rot <= 2'd0;
    repeat (20) @(posedge clk);
    @(posedge clk iff ce); rst_n <= 1; repeat (50) @(posedge clk);
    foreach (seq_ext[i]) begin
      repeat ($urandom_range(1, 1500000)) @(posedge clk);
      cp_bad = 0;
      rot <= seq_ext[i];
      n = 0; while (rot_on != seq_ext[i] && n < 3000000) begin @(posedge clk); n++; end
      ck($sformatf("behind the scaler, change %0d taken", i), {30'd0, rot_on}, {30'd0, seq_ext[i]});
      @(posedge clk iff x_vs); @(posedge clk iff !x_vs);    // the vsync of the change
      ck($sformatf("behind the scaler, change %0d to %0d: beats wrong before it", i, seq_ext[i]), cp_bad, 0);
      cp_bad = 0; cp_n = 0; foreach (cp_line[y]) cp_line[y] = 0;
      @(posedge clk iff x_vs); @(posedge clk iff !x_vs);
      n = 0; foreach (cp_line[y]) n += int'(cp_line[y]);
      ck($sformatf("behind the scaler, change %0d to %0d: copied beats wrong", i, seq_ext[i]), cp_bad, 0);
      ck($sformatf("behind the scaler, change %0d to %0d: lines copied", i, seq_ext[i]), n, seq_ext[i] != 0 ? 816 : 1024);
    end

    // changed while running on the board's own raster: one vsync a frame
    // throughout, the turn taken in the blanking
    @(posedge clk iff ce); rst_n <= 0; repeat (20) @(posedge clk); color <= 0; dual <= 0; hdmi <= 0; rot <= 0; repeat (20) @(posedge clk);
    @(posedge clk iff ce); rst_n <= 1; repeat (50) @(posedge clk);
    wait (hold_t == 0); sw_n = 0; vs_on = 1; vs_last = -1; hold_n = 0;
    foreach (seq_own[i]) begin
      repeat ($urandom_range(1, 1500000)) @(posedge clk);
      rot <= seq_own[i];
      n = 0; while (rot_on != seq_own[i] && n < 3000000) begin @(posedge clk); n++; end
      ck($sformatf("own raster, change %0d taken", i), {30'd0, rot_on}, {30'd0, seq_own[i]});
      repeat (2) @(posedge clk iff u_core.u_fb.vs_in && !u_core.u_fb.vs_q);
    end
    vs_on = 0;
    ck("own raster: vsyncs too close or too far apart", vs_bad, 0);
    ck("own raster: turn taken outside the blanking", sw_bad, 0);
    ck("own raster: changes", sw_n, $size(seq_own));
    ck("own raster: holds", hold_n, 4);
    ck("own raster: a vsync while held", vs_held, 0);
    $display("  own raster: %0d vsyncs, %0d to %0d clocks apart", vs_n, vs_lo, vs_hi);

`include "swap_seq.svh"

    u_core.u_iop.rd(32'hEE780000, 2, q); ck("one board again: NWB-225A gone", {31'd0, u_core.u_iop.berr}, 1);
    repeat (1000) @(posedge clk); ck("one board again: no copy", cp_on_one, 0);

    $display("%s tb_core: %0d checks, %0d errors", errs == 0 ? "PASS" : "FAIL", checks, errs);
    $finish;
  end
endmodule
`default_nettype wire
