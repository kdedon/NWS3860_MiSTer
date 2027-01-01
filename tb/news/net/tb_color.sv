// news_net and the NWB-225A on one DDR3 port, as in n38_top: the board scans
// out all the time and, in the second half, copies, fills and draws without a
// pause. Frames must get through both ways whole and in order, no line may
// come late, the frame memory must match a model. Then the same again with
// the disks' requests of 4 KB one after another, all through DDR3 (their
// worst), and the clocks that each master waits with and without them; then
// both on a calm DDR3. PASS or FAIL.
//   +seed=n  +frames=n each way and half
`timescale 1ns/1ps
`default_nettype none
module tb_color;
  localparam logic [28:0] FB = 29'h0610_0000;
  logic clk = 1'b0, clk_pix = 1'b0;
  always #5.0ns clk = !clk;
  always #5.764ns clk_pix = !clk_pix;
  logic por_n = 1'b0, reset = 1'b1, on = 1'b0;

  logic        tx_valid = 1'b0, tx_last = 1'b0, tx_ready, rx_valid, rx_last;
  logic [7:0]  tx_data = '0, rx_data;
  logic        n_busy, n_rdy, n_rd, n_we, c_busy, c_rdy, c_rd, c_we, s_busy, s_rdy, s_rd, s_we;
  logic [7:0]  s_burst;
  logic [28:0] s_addr;
  logic [63:0] s_din;
  logic [7:0]  n_burst, n_be, c_burst, c_be;
  logic [28:0] n_addr, c_addr;
  logic [63:0] n_din, c_din;
  logic        ddr_busy, ddr_dout_ready, ddr_rd, ddr_we;
  logic [7:0]  ddr_burstcnt, ddr_be;
  logic [28:0] ddr_addr;
  logic [63:0] ddr_dout, ddr_din;

  logic        sel = 1'b0, we = 1'b0, ack, under;
  logic [20:0] addr = '0;
  logic [15:0] wd = '0, rd;

  news_net #(.BYTE_CLKS(1)) u_net (
    .clk, .reset, .enable(1'b1), .iface(3'd4), .mac(48'h08_00_46_12_34_56),
    .tx_valid, .tx_data, .tx_last, .tx_abort(1'b0), .tx_ready, .rx_valid, .rx_data, .rx_last, .rx_ready(1'b1),
    .ddr_busy(n_busy), .ddr_burstcnt(n_burst), .ddr_addr(n_addr), .ddr_dout, .ddr_dout_ready(n_rdy),
    .ddr_rd(n_rd), .ddr_din(n_din), .ddr_be(n_be), .ddr_we(n_we));
  news_nwb225 u_col (
    .clk, .clk_pix, .por_n, .rst_n(!reset), .qpdm(1'b0), .both(1'b0), .alt(1'b0), .on, .ext(1'b0), .ext_vs(1'b0), .park(1'b0), .parked(), .own_vs(), .sel, .we, .addr, .be(2'b11), .wd, .rd, .ack, .nak(), .irq(),
    .fg_req(), .fg_addr(), .fg_ack(1'b0), .mem_rdata(32'd0),
    .ddr_busy(c_busy), .ddr_dout_ready(c_rdy), .ddr_dout, .ddr_rd(c_rd), .ddr_we(c_we), .ddr_addr(c_addr), .ddr_burst(c_burst),
    .ddr_din(c_din), .ddr_be(c_be), .under, .pal_wr(), .pal_b(), .pal_a(), .pal_d(),
    .vid_hs(), .vid_vs(), .vid_de(), .vid_r(), .vid_g(), .vid_b());
  ddr_arb arb (
    .clk, .rst_n(por_n),
    .m0_rd(c_rd), .m0_we(c_we), .m0_addr(c_addr), .m0_burst(c_burst), .m0_din(c_din), .m0_be(c_be),
    .m0_busy(c_busy), .m0_dout_ready(c_rdy),
    .m1_rd(s_rd), .m1_we(s_we), .m1_addr(s_addr), .m1_burst(s_burst), .m1_din(s_din), .m1_be(8'hFF),
    .m1_busy(s_busy), .m1_dout_ready(s_rdy),
    .ddr_busy, .ddr_dout_ready, .ddr_rd, .ddr_we, .ddr_addr, .ddr_burstcnt, .ddr_din, .ddr_be);
  net_host #(.BASE(29'h0608_0000)) host (.*);
  news_ddr_share u_share (
    .clk, .rst_n(por_n),
    .a_rd(n_rd), .a_we(n_we), .a_addr(n_addr), .a_burst(n_burst), .a_din(n_din), .a_busy(n_busy), .a_dout_ready(n_rdy),
    .b_rd(k_rd), .b_we(k_we), .b_addr({DSK[28:10], k_addr}), .b_burst(k_burst), .b_din(k_din), .b_busy(k_busy), .b_dout_ready(k_rdy),
    .busy(s_busy), .dout_ready(s_rdy), .rd(s_rd), .we(s_we), .addr(s_addr), .burst(s_burst), .din(s_din));

  // ------------------------------------------------------------ the disks
  // Requests of 8 blocks, reads and writes in turn, each answered by Main at
  // once: data in DDR3 and the reply, and the buffer checked.
  localparam logic [28:0] DSK = 29'h0614_0000;
  logic        k_rd, k_we, k_busy, k_rdy, k_pre = 1'b0, k_post = 1'b0, k_done, k_again, k_on, k_wr = 1'b0, disk = 1'b0;
  logic [9:0]  k_addr;
  logic [7:0]  k_burst, kb [4096], kq0, kq;
  logic [63:0] k_din;
  logic [11:0] x_addr;
  logic        x_we;
  logic [7:0]  x_d;
  logic [31:0] k_lba = '0;
  int          n_disk = 0, k_bad = 0;
  kmin_scsi_ddr u_dsk (
    .clk, .rst_n(por_n), .pre(k_pre), .post(k_post), .words(1'b0), .done(k_done), .again(k_again), .on(k_on),
    .wr(k_wr), .slot(3'd0), .lba(k_lba), .n(4'd8), .x_addr, .x_we, .x_d, .x_q(kq),
    .dk_act(), .dk_rd(k_rd), .dk_we(k_we), .dk_addr(k_addr), .dk_burst(k_burst), .dk_din(k_din),
    .dk_busy(k_busy), .dk_dout(ddr_dout), .dk_dout_ready(k_rdy));
  // x_we is only looked at out of reset: before it, the sequencer's state is
  // what Verilator's power-up gave it, where the FPGA's is 0, D_IDLE
  always @(posedge clk) begin
    kq0 <= kb[x_addr]; kq <= kq0;
    if (x_we && por_n) begin if (x_d != 8'(x_addr * 7 + k_lba)) k_bad++; kb[x_addr] = x_d; end
  end
  function automatic logic [7:0] kpat(input int i, input logic [31:0] l); return 8'(i * 7 + l); endfunction
  initial begin
    logic [63:0] rq, w;
    forever begin
      @(posedge clk);
      if (disk) begin
        k_lba <= k_lba + 32'd1; @(posedge clk);
        for (int i = 0; i < 4096; i++) kb[i] = k_wr ? kpat(i, k_lba) : 8'h00;
        k_pre <= 1'b1; do @(posedge clk); while (!k_done); k_pre <= 1'b0;
        rq = host.rd64(DSK + 29'd1);
        for (int i = 0; i < 512; i++) begin
          w = host.rd64(DSK + 29'h200 + 29'(i));
          for (int b = 0; b < 8; b++) if (k_wr && rq[44] && w[8 * b +: 8] != kpat(8 * i + b, k_lba)) k_bad++;
          if (!k_wr) begin for (int b = 0; b < 8; b++) w[8 * b +: 8] = kpat(8 * i + b, k_lba); host.mem[DSK + 29'h200 + 29'(i)] = w; end
        end
        host.mem[DSK] = rq;
        k_post <= 1'b1; do @(posedge clk); while (!k_done && !k_again); k_post <= 1'b0;
        if (k_again) k_bad++;
        n_disk++; k_wr <= k_on && !k_wr;
      end
    end
  end

  // clocks that a master waits: for the port to take a command, for a read's first beat
  longint tn [3], ts [3], tm [3], bn [3], bs [3], bm [3];
  int     w_take [3], w_beat [3];
  logic   r_on [3];
  initial for (int m = 0; m < 3; m++) begin tn[m] = 0; ts[m] = 0; tm[m] = 0; bn[m] = 0; bs[m] = 0; bm[m] = 0; w_take[m] = 0; r_on[m] = 0; end
  task automatic lat(input int m, input logic ask, input logic busy, input logic rd, input logic rdy);
    if (ask) begin
      w_take[m]++;
      if (!busy) begin
        tn[m]++; ts[m] += w_take[m]; if (w_take[m] > tm[m]) tm[m] = w_take[m];
        w_take[m] = 0; if (rd) begin r_on[m] = 1; w_beat[m] = 0; end
      end
    end
    if (r_on[m]) begin
      w_beat[m]++;
      if (rdy) begin
        r_on[m] = 0; bn[m]++; bs[m] += w_beat[m]; if (w_beat[m] > bm[m]) bm[m] = w_beat[m];
      end
    end
  endtask
  // the burst's first beat only: a master holds no second read while its first is under way
  logic c_first = 1'b1, n_first = 1'b1;
  always @(posedge clk) if (por_n) begin
    lat(0, c_rd || c_we, c_busy, c_rd, c_rdy && c_first);
    lat(1, n_rd || n_we, n_busy, n_rd, n_rdy && n_first);
    lat(2, k_rd || k_we, k_busy, k_rd, k_rdy);
  end
  function automatic string show(input string what, input int m);
    return $sformatf("%s: to the port %0.1f (at most %0d), to the first beat %0.1f (at most %0d)", what,
      real'(ts[m]) / real'(tn[m] > 0 ? tn[m] : 1), tm[m], real'(bs[m]) / real'(bn[m] > 0 ? bn[m] : 1), bm[m]);
  endfunction
  task automatic lat_report(input string what);
    $display("  %s, clocks", what);
    $display("    %s", show("color board", 0)); $display("    %s", show("network", 1));
    if (tn[2] != 0) $display("    %s", show("disks", 2));
    for (int m = 0; m < 3; m++) begin tn[m] = 0; ts[m] = 0; tm[m] = 0; bn[m] = 0; bs[m] = 0; bm[m] = 0; end
  endtask

  // ------------------------------------------------------------ the board's driver
  logic [7:0] model [2097152];
  int n_ops = 0, n_late = 0, c_beats = 0;
  always @(posedge clk) begin
    if (under && on) n_late++;
    if (c_rdy || (c_we && !c_busy)) c_beats++;
  end
  task automatic dev(input logic w, input logic [19:0] a, input logic [15:0] d, output logic [15:0] q);
    sel <= 1'b1; we <= w; addr <= {1'b1, a}; wd <= d;
    do @(posedge clk); while (!ack);
    q = rd; sel <= 1'b0; @(posedge clk); repeat ($urandom_range(6)) @(posedge clk);
  endtask
  task automatic wr(input logic [19:0] a, input int d); logic [15:0] q; dev(1'b1, a, 16'(d), q); endtask
  task automatic idle(); logic [15:0] q; do dev(1'b0, 20'h80000, 16'd0, q); while (q[1:0] != 0); endtask
  task automatic funcs(input logic [19:0] a, input logic [7:0] ones, input logic [3:0] f1, f0);
    idle(); for (int p = 0; p < 8; p++) wr(a + 20'(2 * p), ones[p] ? int'(f1) : int'(f0)); idle();
  endtask
  task automatic fill(input int x, y, w, h, input logic [7:0] c);
    funcs(20'h60730, c, 4'd12, 4'd3);
    wr(20'h603B0, 0); wr(20'h08000, 0); wr(20'h22000, 0); wr(20'h08000 + 20'(2 * y), x); wr(20'h54000 + 20'(2 * (h - 1)), x + w);
    for (int j = y; j < y + h; j++) for (int i = x; i < x + w; i++) model[j * 2048 + i] = c;
  endtask
  // upwards copy, or exclusive-or with it
  task automatic copy(input int sx, sy, w, h, dx, dy, input logic x);
    funcs(20'h60730, 8'hFF, x ? 4'd6 : 4'd15, 4'd0);
    wr(20'h60330, 0); wr(20'h08000 + 20'(2 * dy), dx); wr(20'h22000 + 20'(2 * sy), sx); wr(20'h54000 + 20'(2 * (h - 1)), dx + w);
    for (int j = 0; j < h; j++) for (int i = 0; i < w; i++)
      model[(dy + j) * 2048 + dx + i] = model[(sy + j) * 2048 + sx + i] ^ (x ? model[(dy + j) * 2048 + dx + i] : 8'd0);
  endtask
  task automatic glyph(input int x, y, input logic [7:0] fg);
    logic [15:0] v;
    funcs(20'h60630, fg, 4'd15, 4'd3);
    wr(20'h08000 + 20'(2 * y), x); wr(20'h22000, 0); wr(20'h44000 + 20'd46, x + 12);
    for (int j = 0; j < 24; j++) begin
      v = 16'($urandom); wr(20'h70230, int'(v));
      for (int i = 0; i < 12; i++) model[(y + j) * 2048 + x + i] = v[15 - i] ? fg : 8'd0;
    end
  endtask
  logic draw = 1'b0, drawing = 1'b0;
  initial begin
    int x, y, w, h;
    forever begin
      @(posedge clk); drawing <= draw;
      if (draw) begin
        drawing <= 1'b1; n_ops++;
        case ($urandom_range(3))
          0: begin w = $urandom_range(1, 900); h = $urandom_range(1, 60); fill($urandom_range(0, 1279 - w), $urandom_range(0, 1023 - h), w, h, 8'($urandom)); end
          1: begin y = $urandom_range(1, 60); h = $urandom_range(1, 120); x = $urandom_range(0, 1000); copy(x, 300 + y, 1280 - x, h, 0, 300, 1'b0); end
          2: begin h = $urandom_range(1, 60); copy($urandom_range(0, 300), 600, 900, h, $urandom_range(0, 300), 700, 1'b1); end
          default: repeat (4) glyph($urandom_range(0, 1200), $urandom_range(0, 990), 8'($urandom));
        endcase
      end
    end
  end

  // ------------------------------------------------------------ the chip's frames
  int   r_s [$], r_len [$];
  logic [7:0] cur [$];
  always @(posedge clk) begin
    if (reset) cur.delete();
    else if (rx_valid) begin
      cur.push_back(rx_data);
      if (rx_last) begin
        int s, len, e; s = int'({cur[0], cur[1]}); len = int'({cur[2], cur[3]}); e = 0;
        if (cur.size() != (len < 60 ? 60 : len)) host.bad($sformatf("RX frame %0d: %0d bytes, made with %0d", s, cur.size(), len));
        else for (int i = 4; i < cur.size(); i++) if (cur[i] != (i < len ? host.f_byte(s, len, i) : 8'd0)) e++;
        if (e != 0) host.bad($sformatf("RX frame %0d: %0d wrong", s, e));
        r_s.push_back(s); cur.delete();
      end
    end
  end
  logic [8:0] txq [$];
  always @(posedge clk) begin
    if (!reset && (!tx_valid || tx_ready)) begin
      tx_valid <= 1'b0;
      if (txq.size() != 0) begin logic [8:0] b; b = txq.pop_front(); tx_last <= b[8]; tx_data <= b[7:0]; tx_valid <= 1'b1; end
    end
  end

  task automatic run(input int frames, input int base, input string what);
    longint t0; int sum, len, b0, ops0;
    host.got_s.delete(); r_s.delete(); t0 = host.cyc; sum = 0; b0 = c_beats; ops0 = n_ops;
    for (int i = 0; i < frames; i++) begin
      len = i % 3 == 0 ? 1514 : $urandom_range(14, 1514); sum += len;
      for (int k = 0; k < len; k++) txq.push_back({k == len - 1, host.f_byte(base + i, len, k)});
      len = i % 3 == 1 ? 1514 : $urandom_range(14, 1514); sum += len; host.send(base + i, len);
    end
    while ((host.got_s.size() < frames || r_s.size() < frames) && host.cyc - t0 < 60000 * frames) @(posedge clk);
    if (host.got_s.size() != frames || r_s.size() != frames) host.bad($sformatf("%s: %0d out, %0d in of %0d", what, host.got_s.size(), r_s.size(), frames));
    else for (int i = 0; i < frames; i++) if (host.got_s[i] != base + i || r_s[i] != base + i) host.bad({what, ": order"});
    $display("%s: %0d frames each way, %0.1f Mbit/s together, board on the data lines %0d%% of the clocks, %0d operations, %0d late lines, errors %0d", what, frames,
             real'(sum) * 8.0 * 100.0 / real'(host.cyc - t0), longint'(c_beats - b0) * 100 / (host.cyc - t0), n_ops - ops0, n_late, host.errors);
  endtask

  int seed = 1, frames = 800, e = 0;
  logic [63:0] word;
  initial begin
    void'($value$plusargs("seed=%d", seed)); void'($urandom(seed)); void'($value$plusargs("frames=%d", frames));
    for (int i = 0; i < 2097152; i++) model[i] = 8'(i * 13 + (i >> 11));
    for (int i = 0; i < 262144; i++) begin
      for (int b = 0; b < 8; b++) word[8 * b +: 8] = model[i * 8 + b];
      host.mem[FB + 29'(i)] = word;
    end
    host.pass_max = 2000;
    repeat (20) @(posedge clk); por_n <= 1'b1; repeat (20) @(posedge clk); reset <= 1'b0; host.on = 1;
    repeat (200) @(posedge clk); wr(20'h80000, 0); wr(20'h80000, 1); wr(20'hA0000, 0);
    while (!(host.up && !host.fresh)) @(posedge clk);
    run(frames, 1000, "board not selected");
    on = 1'b1; repeat (40000) @(posedge clk); n_late = 0;
    run(frames, 2000, "picture only");
    draw = 1'b1; lat_report("before"); run(frames, 3000, "picture and drawing");
    lat_report("picture, drawing and network, the DDR3 of net_host");
    disk = 1'b1; run(frames, 4000, "picture, drawing and disks"); lat_report("the same and the disks");
    host.busy_pct = 2; host.long_pm = 0; host.lat_lo = 20; host.lat_hi = 24;
    disk = 1'b0; run(frames, 5000, "calm DDR3"); lat_report("picture, drawing and network, calm DDR3");
    disk = 1'b1; run(frames, 6000, "calm DDR3 and disks"); lat_report("the same and the disks");
    disk = 1'b0; draw = 1'b0; while (drawing) @(posedge clk); idle(); repeat (2000) @(posedge clk);
    while (k_pre || k_post) @(posedge clk);
    if (n_disk < 100 || k_bad != 0) host.bad($sformatf("disks: %0d requests, %0d bytes wrong", n_disk, k_bad));
    for (int i = 0; i < 262144; i++) begin
      word = host.rd64(FB + 29'(i));
      for (int b = 0; b < 8; b++) if (word[8 * b +: 8] != model[i * 8 + b]) e++;
    end
    if (e != 0) host.bad($sformatf("%0d pixels wrong", e));
    if (n_late != 0) host.bad($sformatf("%0d lines late", n_late));
    $display("%s tb_color seed %0d: %0d frames out, %0d in, %0d operations, %0d disk requests, %0d errors", host.errors == 0 ? "PASS" : "FAIL", seed,
             host.n_out, host.n_in, n_ops, n_disk, host.errors);
    $finish;
  end
  initial begin #900ms; $display("FAIL tb_color: time"); $finish; end
endmodule
`default_nettype wire
