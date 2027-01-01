  // ------------------------------------------------------------ swap checks
  // The NWB-225A's DDR3 port: reads answered in order after 20 to 60
  // clocks with gaps, each word a function of its address and of fd_gen,
  // which the guest's drawing changes while the board is behind the scaler;
  // busy at random. A command must hold while busy, and read and write never
  // come together.
  logic fd_gen = 0;
  function automatic logic [63:0] dword(input logic [28:0] a);
    return {32'(a) * 32'h9E3779B1, (32'(a) ^ 32'hA5A50000) * 32'h85EBCA6B} ^ {64{fd_gen}};
  endfunction
  typedef struct {longint due; logic [28:0] a; int n;} rq_t;
  rq_t fdq [$];
  longint fd_now = 0;
  int ddr_bad = 0, fd_wbeats = 0, mf_left = 0;
  logic        fd_wait = 0, mf_wait = 0;
  logic [110:0] fd_cmd_q;
  logic [101:0] mf_cmd_q;
  always_ff @(posedge clk) begin
    fd_now <= fd_now + 1;
    fd_dout_ready <= 0;
    fd_busy <= !por_n || $urandom_range(0, 3) == 0;
    mf_busy <= $urandom_range(0, 4) == 0;
    if (por_n) begin
      if (fd_wait && {fd_rd, fd_we, fd_addr, fd_burst, fd_din, fd_be} != fd_cmd_q) begin ddr_bad++; $display("  NWB-225A DDR3 command changed while busy"); end
      fd_wait  <= (fd_rd || fd_we) && fd_busy;
      fd_cmd_q <= {fd_rd, fd_we, fd_addr, fd_burst, fd_din, fd_be};
      if (fd_rd && fd_we) begin ddr_bad++; $display("  NWB-225A DDR3 read and write together"); end
      if (fd_rd && !fd_busy) begin
        rq_t one;
        if (fd_burst == 0 || fd_addr < 29'h06100000 || fd_addr + 29'(fd_burst) > 29'h06140000) begin
          ddr_bad++; $display("  NWB-225A DDR3 read at %h, %0d", fd_addr, fd_burst);
        end
        one.due = fd_now + 20 + longint'($urandom_range(0, 40)); one.a = fd_addr; one.n = int'(fd_burst);
        fdq.push_back(one);
      end
      if (fd_we && !fd_busy) fd_wbeats++;
      if (fdq.size() != 0 && fdq[0].due <= fd_now && $urandom_range(0, 7) != 0) begin
        fd_dout_ready <= 1; fd_dout <= dword(fdq[0].a);
        fdq[0].a++; fdq[0].n--;
        if (fdq[0].n == 0) void'(fdq.pop_front());
      end
      // the copy's port: a 4-beat burst at one address, we held through it
      if (mf_wait && {mf_we, mf_addr, mf_burst} != mf_cmd_q[101:64]) begin ddr_bad++; $display("  copy command changed while busy"); end
      mf_wait  <= mf_we && mf_busy;
      mf_cmd_q <= {mf_we, mf_addr, mf_burst, mf_din};
      if (mf_left != 0 && !mf_we) begin ddr_bad++; $display("  copy burst cut off"); end
      if (mf_we && !mf_busy) mf_left <= mf_left == 0 ? 3 : mf_left - 1;
    end
  end

  // The SDRAM clients of the boards: a request holds, with its address and
  // length, until its last word.
  int mem_bad = 0;
  logic        fs_on = 0, fg_on = 0;
  logic [29:0] fs_q;
  logic [29:0] fg_q;
  always_ff @(posedge clk) if (por_n && rst_n) begin
    if (fs_on && (!fs_req || {fs_addr, fs_burst} != fs_q[28:0])) begin mem_bad++; $display("  line fetch request changed before its end, %0t", $time); end
    if (fg_on && (!fg_req || {fg_addr, fg_burst} != fg_q[28:0])) begin mem_bad++; $display("  board memory request changed before its end, %0t", $time); end
    fs_on <= fs_req && !(fs_ack && mem_last); fs_q <= {1'b0, fs_addr, fs_burst};
    fg_on <= fg_req && !(fg_ack && mem_last); fg_q <= {1'b0, fg_addr, fg_burst};
  end else {fs_on, fg_on} <= 2'b00;

  // The Bt458 as written, and the scaler's palette as fbp_* write it.
  logic [23:0] bt [256], spal [256];
  int bt_wr_n = 0;
  always_ff @(posedge clk) begin
    if (fbp_wr) spal[fbp_a] <= fbp_d;
    if (u_core.c_pwr) begin bt[u_core.c_pa] <= u_core.c_pd; bt_wr_n++; end
  end
  task automatic bt_write(input int first, input int n);
    u_core.u_iop.wr(32'hEE7C0000, 2, 32'(first));
    for (int i = 0; i < 3 * n; i++) u_core.u_iop.wr(32'hEE7C0002, 2, $urandom_range(0, 255));
  endtask

  // Each board's vertical interrupt: one a frame, whatever raster it comes
  // from: own 1106 x 1066, 1360 x 1056, behind the scaler 1564 x 1066,
  // 1568 x 1056 clocks; a change of the pixel clock adds its hold.
  longint bv_last [2] = '{-1, -1}, bv_lo [2] = '{64'h7FFFFFFF, 64'h7FFFFFFF}, bv_hi [2] = '{0, 0}, bv_n [2] = '{0, 0};
  int bv_bad = 0;
  bit bv_on = 0;
  logic [1:0] bv_e;
  assign bv_e = {u_core.u_fbc.vs_in && !u_core.u_fbc.vs_q, u_core.u_fb.vs_in && !u_core.u_fb.vs_q};
  always_ff @(posedge clk) for (int b = 0; b < 2; b++) begin
    if (!bv_on) bv_last[b] <= -1;
    else if (bv_e[b]) begin
      if (bv_last[b] >= 0) begin
        longint d; d = now_clk - bv_last[b];
        if (d < bv_lo[b]) bv_lo[b] <= d;
        if (d > bv_hi[b]) bv_hi[b] <= d;
        if (d < 64'd1000000 || d > 64'd1850000 + 64'(hold_len - 100000)) begin bv_bad++; $display("  %s: vsyncs %0d clocks apart", b ? "NWB-225A" : "NWB-512", d); end
      end
      bv_last[b] <= now_clk; bv_n[b] <= bv_n[b] + 1;
    end
  end

  // The scaler's frame buffer changes only in HDMI's vertical blanking.
  int fbm_bad = 0, fbm_n = 0;
  logic [1:0] fbm_q = 0;
  always_ff @(posedge clk) begin
    fbm_q <= fb_mode;
    if (rst_n && dual != 0 && fb_mode != fbm_q) begin
      fbm_n++;
      if (!fb_vbl) begin fbm_bad++; $display("  scaler's frame buffer changed outside its blanking"); end
    end
  end

  // The video output frame by frame, from vsync to vsync, against the frame
  // memories: the board it shows, its turn, pixels and wrong ones, whether
  // the board changed in it or the Bt458 was written.
  int vf_x = 0, vf_y = 0, vf_err = 0, vf_pix = 0, vf_n = 0;
  logic vf_c = 0, vf_mixed = 1, vf_dirty = 0, vf_vsq = 0, vf_deq = 0;
  logic [1:0] vf_rot = 0;
  int lf_err, lf_pix, lf_n = -1; logic lf_c, lf_mixed, lf_dirty; logic [1:0] lf_rot;
  function automatic logic [23:0] want_pix(input logic c, input logic [1:0] r, input int x, input int y);
    if (c) begin
      logic [63:0] w; logic [7:0] k;
      w = dword(29'h06100000 + 29'(y * 256 + x / 8)); k = w[8 * (x % 8) +: 8];
      return bt[k];
    end else begin
      int sx, sy; logic [31:0] w;
      sx = r == 1 ? y : r == 2 ? 815 - y : x;
      sy = r == 1 ? 1023 - x : r == 2 ? x : y;
      w = mem[(32'h1E00000 >> 2) + 32'(sy) * 64 + 32'(sx / 32)];
      return w[31 - sx % 32] ? 24'h000000 : 24'hFFFFFF;
    end
  endfunction
  always_ff @(posedge clk) begin
    vf_vsq <= vid_vs; vf_deq <= vid_de;
    if (vid_vs && !vf_vsq) begin
      {lf_err, lf_pix, lf_c, lf_mixed, lf_dirty, lf_rot} <= {vf_err, vf_pix, vf_c, vf_mixed, vf_dirty, vf_rot};
      lf_n <= vf_n; vf_n++;
      vf_x = 0; vf_y = 0; vf_err = 0; vf_pix = 0; vf_c = u_core.p_color; vf_rot = u_core.u_fb.rot_q; vf_mixed = 0; vf_dirty = 0;
    end
    if (u_core.p_color != vf_c || !rst_n) vf_mixed = 1;
    if (u_core.c_pwr) vf_dirty = 1;
    if (vid_de) begin
      if ({vid_r, vid_g, vid_b} !== want_pix(vf_c, vf_rot, vf_x, vf_y)) vf_err++;
      vf_x++; vf_pix++;
    end else if (vf_deq) begin
      vf_x = 0; vf_y++;
    end
  end

  // The first whole frame on the video output after each change: every
  // pixel right (the NWB-225A's frames only when the Bt458 was not written
  // in them).
  int fw_idx = -1, fw_n = 0, fw_bad = 0, fw_dirty = 0;
  always_ff @(posedge clk) begin
    if (u_core.u_swap.b_go) fw_idx <= vf_n + 1;
    if (vid_vs && !vf_vsq && vf_n == fw_idx) begin
      fw_n++;
      if (vf_mixed || vf_pix != (vf_c ? 1310720 : 835584) || (vf_err != 0 && (!vf_c || !vf_dirty))) begin
        fw_bad++; $display("  first frame after a change, %s%s: %0d pixels, %0d wrong", vf_c ? "NWB-225A" : "NWB-512",
                           vf_mixed ? ", mixed" : "", vf_pix, vf_err);
      end
      if (vf_dirty) fw_dirty++;
    end
  end

  // The frame B shows as it goes on from the end of its vsync, the first
  // after its hold: whole and right from its first line, made while it was
  // held (the NWB-225A's only when the Bt458 was not written in it).
  int pf_x = 0, pf_y = 0, pf_err = 0, pf_pix = 0, pf_n = 0, pf_bad = 0;
  int bl_n = 0;
  logic pf_on = 0, pf_c = 0, pf_dirty = 0;
  logic [1:0] pf_rot = 0;
  always_ff @(posedge clk) begin
    if (u_core.u_swap.b_go) begin
      pf_on = 1; pf_x = 0; pf_y = 0; pf_err = 0; pf_pix = 0; pf_dirty = 0;
      pf_c = u_core.u_swap.a_m; pf_rot = u_core.u_fb.rot_q;
    end else if (pf_on) begin
      if (u_core.c_pwr) pf_dirty = 1;
      if (vid_vs && !vf_vsq) begin
        pf_n++; pf_on = 0;
        if (pf_pix != (pf_c ? 1310720 : 835584) || (pf_err != 0 && (!pf_c || !pf_dirty))) begin
          pf_bad++; $display("  %s on again after its hold: %0d pixels, %0d wrong", pf_c ? "NWB-225A" : "NWB-512", pf_pix, pf_err);
        end
      end else if (vid_de) begin
        if ({vid_r, vid_g, vid_b} !== want_pix(pf_c, pf_rot, pf_x, pf_y)) pf_err++;
        pf_x++; pf_pix++;
      end else if (vf_deq) begin
        pf_x = 0; pf_y++;
      end
    end
  end

  // B leaves its core-clock raster for its own only once the pixel clock is
  // set for it and its pixel logic runs.
  int po_bad = 0, po_n = 0;
  logic po_m = 0, po_c = 0;
  always_ff @(posedge clk) begin
    {po_m, po_c} <= {u_core.m_ext, u_core.c_ext};
    if (rst_n && dual != 0 && ((po_m && !u_core.m_ext) || (po_c && !u_core.c_ext))) begin
      po_n++;
      if (!pix_ok || !pix_en) begin po_bad++; $display("  %s on its own raster before the pixel clock is set", po_m ? "NWB-512" : "NWB-225A"); end
    end
  end

  // Behind the scaler, as it takes the board: the NWB-512's copy whole
  // since that board went there (unless turned meanwhile), its two colors;
  // or all of the Bt458's colors.
  bit sw_line [1024];
  int hd_bad = 0, hd_n = 0, hd_t = 0;
  logic sw_rot = 0;
  always_ff @(posedge clk) begin
    if (u_core.u_swap.a_go && u_core.u_swap.a_m) begin
      foreach (sw_line[y]) sw_line[y] = 0;
      sw_rot = 0;
    end
    if (rot_on != rot_q) sw_rot = 1;
    if (mf_we && !mf_busy && cp_skip == 0 && cp_beat == 0) sw_line[mf_addr[16:7]] = 1;
    if (rst_n && dual != 0 && fb_mode != fbm_q && fb_mode == 2'd1 && fbm_q != 2'd0 && !sw_rot) begin
      int n; n = 0; foreach (sw_line[y]) n += int'(sw_line[y]);
      if (n != (rot_on != 0 ? 816 : 1024)) begin hd_bad++; $display("  NWB-512 to HDMI: %0d lines copied", n); end
    end
    if (rst_n && dual != 0 && fb_mode != fbm_q) hd_t <= 1000;
    else if (hd_t != 0) hd_t <= hd_t - 1;
    if (hd_t == 1) begin
      hd_n++;
      if (fb_mode == 2'd1 && (spal[0] != 24'hFFFFFF || spal[1] != 24'h000000)) begin hd_bad++; $display("  NWB-512's colors not at the scaler"); end
      if (fb_mode == 2'd2) for (int k = 0; k < 256; k++)
        if (spal[k] != bt[k]) begin hd_bad++; $display("  color %0d at the scaler %h, %h written", k, spal[k], bt[k]); break; end
    end
  end
