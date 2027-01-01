// The parts of the second display: the NWB-512's copy into DDR3 against a
// byte model, the raster in core clocks and its hold, the boards' shared
// memory port, the scaler's settings and palette, the DDR3 masters with the
// copy among them, and the change of the board on HDMI with models of the
// boards' own rasters; with the two color boards, the scaler's two
// palettes and the change of board. Prints PASS or FAIL.
`timescale 1ns/1ps
`default_nettype none
module tb_dual;
  logic clk = 0; always #5 clk = !clk;
  int errs = 0, checks = 0;
  task automatic ck(input string what, input longint got, input longint want);
    checks++;
    if (got != want) begin errs++; if (errs < 20) $display("  %s: %0h, expected %0h", what, got, want); end
  endtask

  // ======================================================== copy
  logic        rst_n = 0, on = 0, t_we = 0, hold, we, busy = 0;
  logic [9:0]  t_line = 0;
  logic [4:0]  t_x = 0;
  logic [31:0] t_data = 0;
  logic [28:0] addr;
  logic [7:0]  burst;
  logic [63:0] din;
  news_monofb u_mf (.clk, .rst_n, .on, .t_we, .t_line, .t_x, .t_data, .hold,
    .ddr_we(we), .ddr_addr(addr), .ddr_burst(burst), .ddr_din(din), .ddr_busy(busy));

  // DDR3 as bytes of the copy's 1 MB; the burst's address and length held
  logic [7:0]  dmem [1048576];
  int          left = 0, nwr = 0, maxcnt = 0;
  logic [28:0] at, a0;
  logic [7:0]  b0;
  always_ff @(posedge clk) begin
    logic [28:0] cur;
    if (!rst_n) left <= 0;      // before the first reset clock the copy's registers hold anything
    else if (we && !busy) begin
      if (left == 0) begin
        if (burst != 8'd4) begin errs++; $display("  burst %0d", burst); end
        if (addr[28:17] != 12'h30C || addr[1:0] != 2'd0) begin errs++; $display("  address %h", addr); end
        cur = addr; a0 <= addr; b0 <= burst; left <= 3;
      end else begin
        if (addr != a0 || burst != b0) begin errs++; $display("  burst changed in flight %h %h", addr, a0); end
        cur = at + 1; left <= left - 1;
      end
      at <= cur;
      for (int k = 0; k < 8; k++) dmem[{cur[16:0], 3'(k)}] <= din[8*k +: 8];
      nwr <= nwr + 1;
    end
    if (rst_n && u_mf.cnt > 6'd32) begin errs++; $display("  fifo over: %0d", u_mf.cnt); end
    if (int'(u_mf.cnt) > maxcnt) maxcnt <= int'(u_mf.cnt);
  end

  // The board's line fetch: bursts of up to 8 longwords of a line, the next
  // only when hold is low, as news_nwb512 asks.
  logic [31:0] fmem [1024][26];
  task automatic fetch_line(input int y, input int gap);
    int x = 0;
    while (x < 26) begin
      int n; n = 26 - x < 8 ? 26 - x : 8;
      @(posedge clk); while (hold) @(posedge clk);
      repeat ($urandom_range(2, 8)) @(posedge clk);
      for (int i = 0; i < n; i++) begin
        t_we <= 1; t_line <= 10'(y); t_x <= 5'(x); t_data <= $urandom; fmem[y][x] = 0;
        @(posedge clk); fmem[y][x] = t_data; t_we <= 0; x++;
        repeat ($urandom_range(0, gap)) @(posedge clk);
      end
    end
  endtask

  task automatic check_lines(input int y0, input int y1, input string what);
    for (int y = y0; y < y1; y++)
      for (int x = 0; x < 816; x++) ck($sformatf("%s pixel %0d,%0d", what, x, y), dmem[y * 1024 + x], {7'd0, fmem[y][x / 32][31 - x % 32]});
  endtask

  // busy: random, now and then long
  logic busy_rand = 0; int busy_long = 0;
  always_ff @(posedge clk) begin
    if (busy_long > 0) begin busy <= 1; busy_long <= busy_long - 1; end
    else if (busy_rand && $urandom_range(0, 999) == 0) busy_long <= $urandom_range(50, 2000);
    else busy <= busy_rand && $urandom_range(0, 2) == 0;
  end

  // ======================================================== raster
  logic       v_on = 0, v_mono = 0, v_vs, v_hold = 0, v_at;
  logic [9:0] v_line;
  news_vtiming u_vt (.clk, .on(v_on), .mono(v_mono), .hold(v_hold), .line(v_line), .vs(v_vs), .at(v_at));

  // held at the end of the vsync: there, no vsync, line 0; let go, the
  // next vsync 1053 or 1063 lines later
  task automatic raster_hold(input logic mono);
    longint t0; int w;
    v_on <= 0; v_mono <= mono; repeat (4) @(posedge clk); v_on <= 1;
    repeat ($urandom_range(1000, 1500000)) @(posedge clk);
    v_hold <= 1;
    w = 0; while (!v_at && w < 2000000) begin @(posedge clk); w++; end
    ck("held", v_at, 1);
    ck("held at the end of the vsync", {u_vt.hc, u_vt.vc}, {11'd0, 11'd1030});
    repeat ($urandom_range(1, 50000)) begin @(posedge clk); ck("held: vsync", v_vs, 0); ck("held: line", v_line, 0); ck("held: at", v_at, 1); end
    v_hold <= 0; @(posedge clk); t0 = $time;
    @(posedge clk iff v_vs);
    w = int'(($time - t0) / 10) - (mono ? 1564 * (1066 - 1030 + 1027) : 1568 * (1056 - 1030 + 1027));
    if (w < -2 || w > 2) begin errs++; $display("  %s: vsync %0d clocks off after the hold", mono ? "NWB-512" : "NWB-225A", w); end
    checks++;
    ck("let go: at", v_at, 0);
  endtask

  task automatic raster(input logic mono);
    longint t0, t1, t2, tl; int lines, lmax; logic vq;
    v_on <= 0; v_mono <= mono; repeat (4) @(posedge clk); v_on <= 1;
    @(posedge clk iff v_vs); t0 = $time;
    @(posedge clk iff !v_vs); t1 = $time;
    @(posedge clk iff v_vs); t2 = $time;
    ck(mono ? "NWB-512 frame" : "NWB-225A frame", (t2 - t0) / 10, mono ? 1564 * 1066 : 1568 * 1056);
    ck(mono ? "NWB-512 vsync" : "NWB-225A vsync", (t1 - t0) / 10, mono ? 1564 * 3 : 1568 * 3);
    // vsync three lines after the last shown
    @(posedge clk iff v_line == 10'd1023); @(posedge clk iff v_line == 10'd0); tl = $time;
    @(posedge clk iff v_vs); ck("front porch", ($time - tl) / 10, mono ? 1564 * 3 : 1568 * 3);
    repeat (2000) begin @(posedge clk); ck("line in blanking", v_line, 0); end
    // the lines shown in order, 0 through blanking
    lines = 0; lmax = 0;
    @(posedge clk iff v_line == 10'd1); tl = $time;
    while (v_line != 10'd0) begin
      logic [9:0] l; l = v_line; @(posedge clk);
      if (v_line != l) begin
        lines++;
        if (v_line != 10'd0) ck("line step", v_line, l + 1);
        if (v_line == 10'd2) ck("line length", ($time - tl) / 10, mono ? 1564 : 1568);
      end
    end
    ck("lines", lines, 1023);
  endtask

  // ======================================================== memory port
  logic       g_rst_n = 0, g_both = 0, g_col = 0, mreq = 0, creq = 0, own;
  news_fgshare u_fg (.clk, .rst_n(g_rst_n), .both(g_both), .color(g_col), .m_req(mreq), .c_req(creq), .own);
  // n38_mem's side: a request seen on the port is taken after a few clocks
  logic       f_req, f_ack = 0;
  int         wait_n = 0, nm = 0, nc = 0, am = 0, ac = 0, mwait = 0, cwait = 0, maxw = 0;
  assign f_req = own ? creq : mreq;
  always_ff @(posedge clk) begin
    f_ack <= 0;
    if (f_req && !f_ack) begin
      if (wait_n == 0) begin f_ack <= 1; wait_n <= $urandom_range(1, 6); end
      else wait_n <= wait_n - 1;
    end
  end
  // the boards: a request held until its ack, then low for a clock
  always_ff @(posedge clk) begin
    if (mreq && f_ack && !own) begin mreq <= 0; am++; end
    else if (!mreq && g_rst_n && $urandom_range(0, 3) == 0 && (g_both || !g_col)) begin mreq <= 1; nm++; end
    if (creq && f_ack && own) begin creq <= 0; ac++; end
    else if (!creq && g_rst_n && $urandom_range(0, 3) == 0 && (g_both || g_col)) begin creq <= 1; nc++; end
    mwait <= mreq ? mwait + 1 : 0; cwait <= creq ? cwait + 1 : 0;
    if (mwait > maxw) maxw = mwait;
    if (cwait > maxw) maxw = cwait;
  end
  logic own_q, freq_q, ack_q;
  always_ff @(posedge clk) begin
    own_q <= own; freq_q <= f_req; ack_q <= f_ack;
    if (g_rst_n && own != own_q && freq_q && !ack_q) begin errs++; $display("  port changed hands under a request"); end
    if (g_rst_n && !g_both && own != g_col) begin errs++; $display("  one board: port not its own"); end
  end

  // ======================================================== scaler settings
  logic [1:0]  s_mode = 0;
  logic        s_col = 0, s_turn = 0, s_inter = 0, s_wide = 0, s_en, s_hc;
  logic [4:0]  s_fmt;
  logic [11:0] s_w, s_h;
  logic [31:0] s_base;
  logic [13:0] s_stride;
  news_fbsel u_sel (.clk, .fb_mode(s_mode), .color(s_col), .turn(s_turn), .inter(s_inter), .wide(s_wide), .en(s_en), .format(s_fmt), .width(s_w), .height(s_h),
    .base(s_base), .stride(s_stride), .hdmi_color(s_hc));

  // ======================================================== DDR3 masters
  // The network and the disks on news_ddr_share as before, and through the
  // copy's share with the copy quiet: the same, clock for clock. Then with
  // the copy writing: every master's bursts go through, the copy's waits short.
  logic        e_rst_n = 0, cp_on = 0;
  logic        na_rd, na_we, nb_rd, nb_we;
  logic [28:0] na_addr, nb_addr;
  logic [7:0]  na_burst, nb_burst;
  logic        ref_abusy, ref_ardy, ref_bbusy, ref_brdy, ref_rd, ref_we, ref_busy, ref_rdy;
  logic [28:0] ref_addr;
  logic [7:0]  ref_burst;
  logic [63:0] ref_din;
  logic        dut_abusy, dut_ardy, dut_bbusy, dut_brdy, dut_rd, dut_we, dut_busy, dut_rdy;
  logic [28:0] dut_addr;
  logic [7:0]  dut_burst;
  logic [63:0] dut_din;
  logic        c_we, c_busy, c_rdy, t_busy, t_rdy, t_rd, t_we2;
  logic [28:0] c_addr, t_addr;
  logic [7:0]  c_burst, t_burst;
  logic [63:0] c_din, t_din;

  news_ddr_share u_ref (.clk, .rst_n(e_rst_n),
    .a_rd(na_rd), .a_we(na_we), .a_addr(na_addr), .a_burst(na_burst), .a_din(64'd1), .a_busy(ref_abusy), .a_dout_ready(ref_ardy),
    .b_rd(nb_rd), .b_we(nb_we), .b_addr(nb_addr), .b_burst(nb_burst), .b_din(64'd2), .b_busy(ref_bbusy), .b_dout_ready(ref_brdy),
    .busy(ref_busy), .dout_ready(ref_rdy), .rd(ref_rd), .we(ref_we), .addr(ref_addr), .burst(ref_burst), .din(ref_din));
  news_ddr_share u_in (.clk, .rst_n(e_rst_n),
    .a_rd(na_rd), .a_we(na_we), .a_addr(na_addr), .a_burst(na_burst), .a_din(64'd1), .a_busy(dut_abusy), .a_dout_ready(dut_ardy),
    .b_rd(1'b0), .b_we(c_we), .b_addr(c_addr), .b_burst(c_burst), .b_din(c_din), .b_busy(c_busy), .b_dout_ready(c_rdy),
    .busy(t_busy), .dout_ready(t_rdy), .rd(t_rd), .we(t_we2), .addr(t_addr), .burst(t_burst), .din(t_din));
  news_ddr_share u_out (.clk, .rst_n(e_rst_n),
    .a_rd(t_rd), .a_we(t_we2), .a_addr(t_addr), .a_burst(t_burst), .a_din(t_din), .a_busy(t_busy), .a_dout_ready(t_rdy),
    .b_rd(nb_rd), .b_we(nb_we), .b_addr(nb_addr), .b_burst(nb_burst), .b_din(64'd2), .b_busy(dut_bbusy), .b_dout_ready(dut_brdy),
    .busy(dut_busy), .dout_ready(dut_rdy), .rd(dut_rd), .we(dut_we), .addr(dut_addr), .burst(dut_burst), .din(dut_din));

  // the copy's writer as a master: 4-beat bursts while cp_on
  logic [1:0] c_beat = 0;
  assign c_we = cp_on; assign c_addr = 29'h06180000; assign c_burst = 8'd4; assign c_din = {62'd0, c_beat};
  always_ff @(posedge clk) if (c_we && !c_busy) c_beat <= c_beat + 2'd1;

  // a port per bench, the same busy for both; reads answered in order
  logic        rdy_r = 0, rdy_d = 0, rbusy_src = 0;
  int          pr = 0, pd = 0, lr = 0, ld = 0;
  always_ff @(posedge clk) rbusy_src <= $urandom_range(0, 3) == 0;
  assign ref_busy = rbusy_src; assign dut_busy = rbusy_src;
  always_ff @(posedge clk) begin
    if (ref_rd && !ref_busy) pr += int'(ref_burst);
    if (rdy_r) pr--;
    rdy_r <= pr > 0 && lr % 3 != 0; lr++;
    if (dut_rd && !dut_busy) pd += int'(dut_burst);
    if (rdy_d) pd--;
    rdy_d <= pd > 0 && ld % 3 != 0; ld++;
  end
  assign ref_rdy = rdy_r; assign dut_rdy = rdy_d;

  int na_n, nb_n, na_w, nb_w, n_maxw = 0;
  tb_master #(.BASE(29'h06080000), .MAXB(16)) u_na (.clk, .rst_n(e_rst_n), .busy(dut_abusy), .rdy(dut_ardy),
    .rd(na_rd), .we(na_we), .addr(na_addr), .burst(na_burst), .done(na_n), .wait_n(na_w));
  tb_master #(.BASE(29'h06140000), .MAXB(32)) u_nb (.clk, .rst_n(e_rst_n), .busy(dut_bbusy), .rdy(dut_brdy),
    .rd(nb_rd), .we(nb_we), .addr(nb_addr), .burst(nb_burst), .done(nb_n), .wait_n(nb_w));
  always_ff @(posedge clk) begin
    if (na_w > n_maxw) n_maxw = na_w;
    if (nb_w > n_maxw) n_maxw = nb_w;
  end

  // with the copy quiet both benches see the same
  int diffs = 0;
  always_ff @(posedge clk) if (e_rst_n && !cp_on) begin
    if ({ref_rd, ref_we, ref_addr, ref_burst, ref_din, ref_abusy, ref_bbusy, ref_ardy, ref_brdy} !=
        {dut_rd, dut_we, dut_addr, dut_burst, dut_din, dut_abusy, dut_bbusy, dut_ardy, dut_brdy}) diffs++;
  end
  int c_bursts = 0, c_wmax = 0, c_w = 0;
  always_ff @(posedge clk) begin
    if (c_we && !c_busy && c_beat == 2'd3) c_bursts++;
    c_w <= (c_we && c_busy) ? c_w + 1 : 0;
    if (c_w > c_wmax) c_wmax = c_w;
  end

  // ======================================================== scaler's palette
  logic        p_rst_n = 0, p_mono = 0, p_col = 0, p_alt = 0, p_wide = 0, p_pb = 0, p_pwr = 0, p_wr;
  logic [1:0]  p_dim = 0;
  logic [7:0]  p_pa = 0;
  logic [8:0]  p_a;
  logic [23:0] p_pd = 0, p_d;
  news_fbpal u_pal (.clk, .rst_n(p_rst_n), .mono(p_mono), .color(p_col), .alt(p_alt), .wide(p_wide), .dim(p_dim), .pwr(p_pwr), .pb(p_pb),
    .pa(p_pa), .pd(p_pd), .wr(p_wr), .a(p_a), .d(p_d));
  logic [23:0] bt_m [256], bt_m2 [256], sc_m [512];
  int p_stray = 0;
  logic p_wide_q = 0;     // the write leaves a clock after its setting
  always_ff @(posedge clk) begin
    p_wide_q <= p_wide;
    if (p_pwr && !p_pb) bt_m[p_pa] <= p_pd;
    if (p_pwr && p_pb) bt_m2[p_pa] <= p_pd;
    if (p_wr) sc_m[p_a] <= p_d;
    if (p_rst_n && p_wr && !p_mono && !p_col) p_stray++;
    if (p_rst_n && p_wr && p_mono && p_a > 9'd1) p_stray++;
    if (p_rst_n && p_wr && !p_wide && !p_wide_q && p_a[8]) p_stray++;
  end
  // Bt458 writes: n of them, gap clocks apart at most, at addresses near
  // the replay's when near
  task automatic bt_wr(input int n, input int gap, input logic near);
    for (int i = 0; i < n; i++) begin
      p_pwr <= 1; p_pd <= {$urandom}[23:0];
      p_pa <= near ? 8'(u_pal.ra[7:0] + 8'($urandom_range(0, 2)) - 8'd1) : 8'($urandom);
      @(posedge clk); p_pwr <= 0;
      repeat ($urandom_range(0, gap)) @(posedge clk);
    end
  endtask
  task automatic pal_same(input string what);
    int bad; bad = 0;
    for (int k = 0; k < 256; k++) if (sc_m[k] !== (p_alt && !p_wide ? bt_m2[k] : bt_m[k])) bad++;
    if (p_wide) for (int k = 0; k < 256; k++) if (sc_m[256 + k] !== bt_m2[k]) bad++;
    ck(what, bad, 0);
  endtask
  // writes to both Bt458s at random
  task automatic bt_wr2(input int n, input int gap);
    for (int i = 0; i < n; i++) begin
      p_pb <= $urandom_range(0, 1) == 1; bt_wr(1, gap, $urandom_range(0, 3) == 0);
    end
    p_pb <= 0;
  endtask

  // ======================================================== two color boards
  // news_cswap: the video output follows at once, the scaler in HDMI's
  // blanking or after the time-out; nothing with one board.
  logic       x_rst_n = 0, x_on = 0, x_want = 0, x_vbl = 0, x_vidb, x_want_q = 0, x_on_q = 0;
  logic       x_wantw = 0, x_fw, x_fw_q;
  logic [1:0] x_fb, x_fb_q;
  int         x_vt = 0, x_bad = 0, x_fbn = 0, x_tmo = 0, x_late = 0;
  bit         x_hdmi = 1;
  news_cswap u_cs (.clk, .rst_n(x_rst_n), .on(x_on), .want_b(x_want), .want_w(x_wantw), .vbl(x_vbl), .vid_b(x_vidb),
    .fb_mode(x_fb), .fb_wide(x_fw));
  always_ff @(posedge clk) begin
    x_vt  <= x_vt == 1663000 ? 0 : x_vt + 1;
    x_vbl <= x_hdmi && x_vt >= 1600900;
    x_fb_q <= x_fb; x_want_q <= x_want; x_on_q <= x_on; x_fw_q <= x_fw;
    if (x_rst_n) begin
      if (!x_on && (x_fb != 2'd0 || x_vidb || x_fw)) begin x_bad++; $display("  one board: scaler %0d, video %0d", x_fb, x_vidb); end
      if (x_on && x_fb[1] != 1'b1) begin x_bad++; $display("  two color: scaler shows %0d", x_fb); end
      if (x_on && x_on_q && x_vidb != !x_want_q) begin x_bad++; $display("  video output not the other board"); end
      if (x_on && x_on_q && {x_fw, x_fb} != {x_fw_q, x_fb_q}) begin
        x_fbn++;
        if (x_hdmi && !x_vbl) begin x_bad++; $display("  scaler changed outside its blanking"); end
        if (!x_hdmi) x_tmo++;
      end
      // a change waits at most a frame of HDMI, or the time-out
      if (x_on && {x_fw, x_fb[0]} != {x_wantw, x_want}) x_late <= x_late + 1; else x_late <= 0;
      if (x_late > (x_hdmi ? 1700000 : 4300000)) begin x_bad++; x_late <= 0; $display("  scaler change waits too long"); end
    end
  end

  // ======================================================== change of board
  // news_swap with the two core-clock rasters, and models of the boards' own
  // rasters on the pixel clock: it runs at 70.7 or 86.748 MHz as the board
  // on the video output asks, and a change stops it 2000 clocks later for
  // 40000, or one time in three for 0.2 to 1.2 million (a slow PLL); pix_ok
  // is low from 20 clocks after the change to the end of that.
  // HDMI's blanking: 60.1 Hz, 42 lines of 1125.
  logic w_rst_n = 0, w_want = 0, w_vidc, w_mpark, w_cpark, w_mext, w_cext, w_mhold, w_chold, w_mat, w_cat;
  logic w_mxvs, w_cxvs, w_pixok = 1, w_vbl = 0;
  logic [1:0] w_fb;
  logic [1:0] o_park_s [2], o_vs_s [2], o_pk_s [2];
  logic [1:0] o_vs, o_parked, o_park;
  news_swap u_sw (.clk, .rst_n(w_rst_n), .dual(1'b1), .one_c(1'b0), .want_c(w_want),
    .m_vs(o_vs[0]), .c_vs(o_vs[1]), .m_parked(o_parked[0]), .c_parked(o_parked[1]), .m_park(w_mpark), .c_park(w_cpark),
    .m_ext(w_mext), .c_ext(w_cext), .m_at(w_mat), .c_at(w_cat), .m_xvs(w_mxvs), .m_hold(w_mhold), .c_hold(w_chold),
    .pix_ok(w_pixok), .vbl(w_vbl), .vid_c(w_vidc), .fb_mode(w_fb));
  news_vtiming u_vtm (.clk, .on(1'b1), .mono(1'b1), .hold(w_mhold), .line(), .vs(w_mxvs), .at(w_mat));
  news_vtiming u_vtc (.clk, .on(1'b1), .mono(1'b0), .hold(w_chold), .line(), .vs(w_cxvs), .at(w_cat));
  assign o_park = {w_cpark, w_mpark};

  int vbl_t = 0;
  always_ff @(posedge clk) begin
    vbl_t <= vbl_t == 1663000 ? 0 : vbl_t + 1;
    w_vbl <= vbl_t >= 1600900;
  end
  // the pixel clock
  logic [16:0] acc = 0;
  logic        pce = 0, rate86 = 1, vidc_q = 1;
  int          pt = 0, pt_end = 42000;
  always_ff @(posedge clk) begin
    vidc_q <= w_vidc;
    if (w_vidc != vidc_q) begin
      pt <= 1;
      pt_end <= $urandom_range(0, 2) == 0 ? $urandom_range(200000, 1200000) : 42000;
    end else if (pt != 0) pt <= pt == pt_end ? 0 : pt + 1;
    if (pt == pt_end) rate86 <= w_vidc;
    if (pt == 20) w_pixok <= 0; else if (pt == 0 && w_vidc == rate86) w_pixok <= 1;
    {pce, acc[15:0]} <= (pt > 2000) ? {1'b0, acc[15:0]} : {1'b0, acc[15:0]} + (rate86 ? 17'd56851 : 17'd46334);
  end
  // the own rasters: [0] 1106 x 1066, [1] 1360 x 1056; held at the end of
  // the vsync while park; vsync and parked into clk through 2 flops
  logic [11:0] o_hc [2], o_vc [2];
  logic [1:0]  o_at, o_vsr;
  always_comb for (int b = 0; b < 2; b++) o_at[b] = o_park_s[b][1] && o_hc[b] == 12'd0 && o_vc[b] == 12'd1030;
  always_ff @(posedge clk) for (int b = 0; b < 2; b++) begin
    o_park_s[b] <= {o_park_s[b][0], o_park[b]};
    if (!w_rst_n && $urandom_range(0, 1) == 0) begin o_hc[b] <= 12'($urandom_range(0, 1000)); o_vc[b] <= 12'($urandom_range(0, 1000)); end
    else if (pce && !o_at[b]) begin
      if (o_hc[b] == (b ? 12'd1359 : 12'd1105)) begin
        o_hc[b] <= 0; o_vc[b] <= o_vc[b] == (b ? 12'd1055 : 12'd1065) ? 12'd0 : o_vc[b] + 12'd1;
      end else o_hc[b] <= o_hc[b] + 12'd1;
    end
    if (pce) o_vsr[b] <= o_vc[b] >= 12'd1027 && o_vc[b] < 12'd1030;
    o_vs_s[b] <= {o_vs_s[b][0], o_vsr[b]};
    o_pk_s[b] <= {o_pk_s[b][0], o_at[b]};
  end
  always_comb for (int b = 0; b < 2; b++) begin o_vs[b] = o_vs_s[b][1]; o_parked[b] = o_pk_s[b][1]; end

  // each board's vsync, as its interrupt takes it, one a frame: 1.66 M
  // clocks, or 44000 more at a change of the pixel clock
  logic [1:0] w_vin, w_vin_q;
  assign w_vin = {w_cext ? w_cxvs : o_vs[1], w_mext ? w_mxvs : o_vs[0]};
  longint w_now = 0, w_last [2] = '{-1, -1}, w_lo = 64'h7FFFFFFF, w_hi = 0;
  int w_bad = 0, w_n [2] = '{0, 0}, w_swaps = 0, w_fbn = 0;
  bit w_on = 0;
  logic [1:0] w_fb_q = 0;
  logic w_vidc_q = 0;
  always_ff @(posedge clk) begin
    w_now <= w_now + 1; w_vin_q <= w_vin; w_fb_q <= w_fb; w_vidc_q <= w_vidc;
    for (int b = 0; b < 2; b++) if (w_on && w_vin[b] && !w_vin_q[b]) begin
      if (w_last[b] >= 0) begin
        longint d; d = w_now - w_last[b];
        if (d < w_lo) w_lo <= d;
        if (d > w_hi) w_hi <= d;
        if (d < 64'd1550000 || d > 64'd2960000) begin w_bad++; $display("  board %0d: vsyncs %0d clocks apart", b, d); end
      end
      w_last[b] <= w_now; w_n[b]++;
    end
    if (w_rst_n) begin
      if (!w_mext && !w_cext) begin w_bad++; $display("  both boards on their own rasters"); end
      if (u_sw.a_go) begin
        if (!(u_sw.a_m ? w_mat : w_cat)) begin w_bad++; $display("  A's raster not waiting"); end
        if (!(u_sw.a_m ? o_parked[1] : o_parked[0])) begin w_bad++; $display("  B not held at a change"); end
      end
      if (u_sw.st == 2'd0 && !u_sw.fb_pend && u_sw.fb_c != u_sw.cur_c) begin
        w_bad++; $display("  scaler not on the board on HDMI");
      end
      if (w_vidc != w_vidc_q && !u_sw.a_go && !$past(u_sw.a_go)) begin w_bad++; $display("  video output changed outside a change"); end
      if (u_sw.b_go) begin
        w_swaps++;
        if (rate86 != w_vidc || pt != 0) begin w_bad++; $display("  B let go before its pixel clock"); end
        if (!(u_sw.a_m ? o_at[1] : o_at[0])) begin w_bad++; $display("  B let go away from the end of its vsync"); end
        if (!(u_sw.a_m ? w_cat : w_mat)) begin w_bad++; $display("  B's core-clock raster not at the end of its vsync"); end
      end
      if (w_fb != w_fb_q) begin
        w_fbn++;
        if (!w_vbl) begin w_bad++; $display("  scaler changed outside its blanking"); end
      end
    end
  end

  // ======================================================== sequence
  int n0, n1, w;
  initial begin
    repeat (5) @(posedge clk);

    // copy: lines in order, then out of order and again, with busy
    rst_n <= 1; on <= 1; repeat (5) @(posedge clk);
    for (int y = 0; y < 64; y++) fetch_line(y, 0);
    repeat (2000) @(posedge clk);
    check_lines(0, 64, "copy");
    ck("beats", nwr, 64 * 26 * 4);
    busy_rand = 1;
    for (int i = 0; i < 300; i++) fetch_line($urandom_range(0, 1023), $urandom_range(0, 2));
    for (int y = 1000; y < 1024; y++) fetch_line(y, 0);
    for (int y = 0; y < 64; y++) fetch_line(y, 1);
    busy_rand = 0; repeat (5000) @(posedge clk);
    check_lines(0, 64, "copy with busy"); check_lines(1000, 1024, "last lines");
    ck("fifo empty", u_mf.cnt, 0);
    if (maxcnt < 20) begin errs++; $display("  hold never needed: fifo at most %0d", maxcnt); end
    // off: nothing taken, no hold
    on <= 0; repeat (2) @(posedge clk); nwr <= 0;
    for (int i = 0; i < 40; i++) begin @(posedge clk); t_we <= 1; end
    @(posedge clk); t_we <= 0; repeat (100) @(posedge clk);
    ck("off: nothing written", nwr, 0); ck("off: no hold", hold, 0);

    // raster
    raster(1); raster(0);
    for (int i = 0; i < 4; i++) raster_hold(i[0]);
    v_hold <= 0;
    v_on <= 0; repeat (3) @(posedge clk); ck("raster off: no vsync", v_vs, 0);

    // memory port: one board each way, then both
    for (int m = 0; m < 3; m++) begin
      g_rst_n <= 0; g_both <= m == 2; g_col <= m == 1; repeat (3) @(posedge clk);
      wait (!mreq && !creq);
      nm = 0; nc = 0; am = 0; ac = 0; maxw = 0;
      g_rst_n <= 1; repeat (20000) @(posedge clk); w = maxw; g_rst_n <= 0;
      repeat (40) @(posedge clk);
      ck($sformatf("port %0d: NWB-512 acks", m), am + int'(mreq), nm);
      ck($sformatf("port %0d: NWB-225A acks", m), ac + int'(creq), nc);
      if (m == 2 && (am < 1000 || ac < 1000)) begin errs++; $display("  port shared badly: %0d and %0d", am, ac); end
      if (w > 20) begin errs++; $display("  port %0d: a request waited %0d clocks", m, w); end
      mreq <= 0; creq <= 0;
    end

    // scaler settings
    for (int m = 0; m < 4; m++) for (int c = 0; c < 16; c++) begin
      if (c[3] && !c[2]) continue;
      s_mode <= 2'(m); s_col <= c[0]; s_turn <= c[1]; s_inter <= c[2]; s_wide <= c[3]; repeat (2) @(posedge clk);
      ck($sformatf("FB on %0d", m), s_en, m != 0);
      ck("format", s_fmt, 5'b00011); ck("height", s_h, m == 1 && c[1] ? 816 : 1024);
      if (m == 1) begin ck("NWB-512 width", s_w, c[1] ? 1024 : 816); ck("NWB-512 base", s_base, 32'h30C00000); ck("NWB-512 stride", s_stride, 1024); end
      if (m >= 2 && !c[2]) begin
        ck("color width", s_w, 1280); ck("color stride", s_stride, 2048);
        ck("color base", s_base, m == 2 ? 32'h30800000 : 32'h30E00000);
      end
      if (m >= 2 && c[2]) begin
        ck("interleaved width", s_w, c[3] ? 2560 : 1280); ck("interleaved stride", s_stride, 4096);
        ck("interleaved base", s_base, m == 3 && !c[3] ? 32'h31000500 : 32'h31000000);
      end
      ck($sformatf("HDMI board %0d %0d", m, c), s_hc, m >= 2 ? 1 : m == 1 ? 0 : 32'(c[0]));
    end

    // scaler's palette: the NWB-512's two colors, dimmed
    p_rst_n <= 1; p_mono <= 1; repeat (100) @(posedge clk);
    ck("NWB-512 white", sc_m[0], 24'hFFFFFF); ck("NWB-512 black", sc_m[1], 24'h000000);
    p_dim <= 2; repeat (10) @(posedge clk); ck("NWB-512 dimmed", sc_m[0], 24'h808080); p_dim <= 0;
    for (int k = 0; k < 256; k++) begin p_pwr <= 1; p_pa <= 8'(k); p_pd <= {$urandom}[23:0]; @(posedge clk); end
    p_pwr <= 0;
    bt_wr(300, 3, 0);
    ck("Bt458 written while the NWB-512 is shown: not sent", sc_m[2] === bt_m[2] && sc_m[200] === bt_m[200], 0);
    // to the NWB-225A: all 256 colors, writes going on while they go
    for (int r = 0; r < 6; r++) begin
      @(posedge clk); p_mono <= 0; p_col <= 1;
      if (r != 0) bt_wr(r == 1 ? 1 : 60, r < 3 ? 0 : 4, r > 3);
      repeat (1000) @(posedge clk);
      pal_same($sformatf("NWB-225A's colors at the scaler, %0d", r));
      bt_wr(50, 5, 0); repeat (3) @(posedge clk);
      pal_same($sformatf("NWB-225A's colors written later, %0d", r));
      p_col <= 0; p_mono <= 1; repeat (10) @(posedge clk);
      ck("back to the NWB-512 white", sc_m[0], 24'hFFFFFF); ck("back to the NWB-512 black", sc_m[1], 24'h000000);
      bt_wr(20, 2, 0);
    end
    ck("palette writes off their board", p_stray, 0);

    // two color boards: each one's colors when it is shown, the other's
    // writes not sent; changes during the replay
    p_mono <= 0; p_col <= 1; p_alt <= 0;
    for (int k = 0; k < 256; k++) begin p_pwr <= 1; p_pb <= 1; p_pa <= 8'(k); p_pd <= {$urandom}[23:0]; @(posedge clk); end
    p_pwr <= 0; p_pb <= 0; repeat (1000) @(posedge clk);
    pal_same("NWB-225A's colors beside the NWB-251's");
    for (int r = 0; r < 12; r++) begin
      @(posedge clk); p_alt <= !p_alt;
      if (r % 3 == 1) bt_wr2(80, 3);
      if (r % 3 == 2) begin repeat ($urandom_range(5, 200)) @(posedge clk); p_alt <= !p_alt; @(posedge clk); p_alt <= !p_alt; end
      repeat (1000) @(posedge clk);
      pal_same($sformatf("%s's colors at the scaler, %0d", p_alt ? "NWB-251" : "NWB-225A", r));
      bt_wr2(60, 4); repeat (3) @(posedge clk);
      pal_same($sformatf("%s's colors written later, %0d", p_alt ? "NWB-251" : "NWB-225A", r));
    end
    // side by side: both boards' colors, the NWB-251's at 256-511, all
    // writes sent; changes to and from it during the replay
    for (int r = 0; r < 12; r++) begin
      @(posedge clk); p_wide <= r % 2 == 0;
      if (r % 4 == 1) p_alt <= !p_alt;
      if (r % 3 == 1) bt_wr2(80, 3);
      if (r % 3 == 2) begin repeat ($urandom_range(5, 400)) @(posedge clk); p_wide <= !p_wide; @(posedge clk); p_wide <= !p_wide; end
      repeat (1200) @(posedge clk);
      pal_same($sformatf("side by side %0d: colors at the scaler, %0d", p_wide, r));
      bt_wr2(60, 4); repeat (3) @(posedge clk);
      pal_same($sformatf("side by side %0d: colors written later, %0d", p_wide, r));
    end
    ck("palette writes off their board, both color boards", p_stray, 0);
    p_col <= 0; p_alt <= 0; p_wide <= 0;

    // two color boards: the change of board; one board first, then without HDMI
    x_rst_n <= 1; repeat (100) @(posedge clk);
    x_want <= 1; x_wantw <= 1; repeat (2000) @(posedge clk);
    x_rst_n <= 0; x_on <= 1; repeat (3) @(posedge clk); x_rst_n <= 1;
    ck("two color: scaler as asked at reset", x_fb, 2'd3); ck("two color: side by side at reset", x_fw, 1); ck("two color: video output", x_vidb, 0);
    for (int i = 0; i < 20; i++) begin
      if (i == 16) x_hdmi = 0;
      repeat (i >= 16 ? 6000000 : i % 4 == 3 ? $urandom_range(1, 200000) : $urandom_range(1800000, 5000000)) @(posedge clk);
      if (i % 3 == 1) x_wantw <= !x_wantw; else x_want <= !x_want;
    end
    w = 0; while ({x_fw, x_fb[0]} != {x_wantw, x_want} && w < 10000000) begin @(posedge clk); w++; end
    repeat (100) @(posedge clk);
    ck("two color: settled", x_fb, {1'b1, x_want}); ck("two color: side by side settled", x_fw, x_wantw); ck("two color: rules", x_bad, 0);
    if (x_fbn < 5 || x_tmo < 1) begin errs++; $display("  two color: %0d scaler changes, %0d by time-out", x_fbn, x_tmo); end
    $display("  two color boards: %0d scaler changes, %0d by time-out", x_fbn, x_tmo);

    // the change of board: asked for at random, also while one is under way
    w_rst_n <= 0; w_want <= 0; repeat (10) @(posedge clk); w_rst_n <= 1;
    repeat (4000000) @(posedge clk); w_on = 1;
    for (int i = 0; i < 26; i++) begin
      if (i % 3 == 2) begin      // soon after a change ends
        w = 0; while (!u_sw.b_go && w < 10000000) begin @(posedge clk); w++; end   // none if it was taken back first
        repeat ($urandom_range(1, 400000)) @(posedge clk);
      end else repeat ($urandom_range(1, i < 14 ? 6000000 : 300000)) @(posedge clk);
      w_want <= !w_want;
      if ($test$plusargs("trace")) $display("  toggle %0d at %0t, st %0d", i, $time, u_sw.st);
    end
    w = 0; while (!(u_sw.st == 2'd0 && u_sw.cur_c == w_want && !u_sw.fb_pend) && w < 30000000) begin @(posedge clk); w++; end
    repeat (4000000) @(posedge clk);
    w_on = 0;
    ck("change: settled", u_sw.st == 2'd0 && u_sw.cur_c == w_want && !u_sw.fb_pend, 1);
    ck("change: video output", w_vidc, !w_want); ck("change: scaler", w_fb, w_want ? 2'd2 : 2'd1);
    ck("change: rules", w_bad, 0);
    if (w_swaps < 10 || w_fbn < 10) begin errs++; $display("  only %0d changes, %0d of the scaler", w_swaps, w_fbn); end
    $display("  change of board: %0d changes, vsyncs %0d and %0d, %0d to %0d clocks apart", w_swaps, w_n[0], w_n[1], w_lo, w_hi);

    // DDR3 masters
    e_rst_n <= 1; repeat (30000) @(posedge clk);
    ck("with the copy quiet, clocks that differ", diffs, 0);
    if (na_n < 300 || nb_n < 300) begin errs++; $display("  masters stalled: %0d %0d", na_n, nb_n); end
    n0 = na_n; n1 = nb_n; n_maxw = 0; cp_on <= 1; repeat (30000) @(posedge clk);
    @(posedge clk iff c_beat == 2'd0); cp_on <= 0;
    n0 = na_n - n0; n1 = nb_n - n1;
    if (n0 < 200 || n1 < 200) begin errs++; $display("  masters starved by the copy: %0d %0d", n0, n1); end
    if (c_bursts < 300 || 2 * c_bursts < n0) begin errs++; $display("  copy starved: %0d bursts", c_bursts); end
    if (n_maxw > 200) begin errs++; $display("  a master waited %0d clocks", n_maxw); end
    $display("  DDR3: network %0d, disks %0d, copy %0d bursts; longest waits %0d, copy %0d", n0, n1, c_bursts, n_maxw, c_wmax);

    $display("%s tb_dual: %0d checks, %0d errors", errs == 0 ? "PASS" : "FAIL", checks, errs);
    $finish;
  end
endmodule
`default_nettype wire

// A DDR3 master: a read or a write burst at random, held until taken; a
// read's beats come back before the next. done counts bursts, wait_n the
// clocks the one asked for has waited.
module tb_master #(parameter logic [28:0] BASE = 0, parameter int MAXB = 16) (
  input  wire clk, rst_n, busy, rdy,
  output logic rd = 0, we = 0, output logic [28:0] addr = 0, output logic [7:0] burst = 1,
  output int done = 0, wait_n = 0);
  int left = 0, beats = 0;
  always_ff @(posedge clk) begin
    if (!rst_n) begin rd <= 0; we <= 0; left = 0; beats = 0; end
    else if (rd) begin if (!busy) begin rd <= 0; left = int'(burst); end end
    else if (we) begin
      if (!busy) begin beats++; if (beats == int'(burst)) begin we <= 0; beats = 0; done++; end end
    end else if (left > 0) begin
      if (rdy) begin left--; if (left == 0) done++; end
    end else if ($urandom_range(0, 7) == 0) begin
      addr <= BASE + 29'($urandom_range(0, 255)); burst <= 8'($urandom_range(1, MAXB));
      if ($urandom_range(0, 1) == 0) rd <= 1; else we <= 1;
    end
    wait_n <= (rd || we) ? wait_n + 1 : 0;
  end
endmodule
