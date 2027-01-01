// news_net behind ddr_arb, with another master ahead of it, against the
// DDR3 and the bridge of net_host. PASS or FAIL.
//   +seed=n  +frames=n of the mixed run  +resets=n
`timescale 1ns/1ps
`default_nettype none
module tb_ring;
  localparam logic [28:0] BASE = 29'h0608_0000;
  localparam int POLL = 200, STALL = 64, BYTE = 3;
  localparam logic [47:0] MAC = 48'h08_00_46_12_34_56;

  logic clk = 1'b0; always #5 clk = !clk;
  logic por_n = 1'b0, reset = 1'b1;
  logic [2:0] iface = 3'd0;

  logic        tx_valid = 1'b0, tx_last = 1'b0, tx_abort = 1'b0, tx_ready, rx_valid, rx_last, rx_ready = 1'b0;
  logic [7:0]  tx_data = '0, rx_data;
  logic        n_busy, n_rdy, n_rd, n_we, h_busy, h_rdy, h_rd = 1'b0, h_we = 1'b0;
  logic [7:0]  n_burst, n_be, h_burst = 8'd1;
  logic [28:0] n_addr, h_addr = '0;
  logic [63:0] n_din, h_din = '0;
  logic        ddr_busy, ddr_dout_ready, ddr_rd, ddr_we;
  logic [7:0]  ddr_burstcnt, ddr_be;
  logic [28:0] ddr_addr;
  logic [63:0] ddr_dout, ddr_din;

  news_net #(.POLL_CYCLES(POLL), .STALL_POLLS(STALL), .BYTE_CLKS(BYTE)) dut (
    .clk, .reset, .enable(iface != 3'd0), .iface, .mac(MAC),
    .tx_valid, .tx_data, .tx_last, .tx_abort, .tx_ready, .rx_valid, .rx_data, .rx_last, .rx_ready,
    .ddr_busy(n_busy), .ddr_burstcnt(n_burst), .ddr_addr(n_addr), .ddr_dout, .ddr_dout_ready(n_rdy),
    .ddr_rd(n_rd), .ddr_din(n_din), .ddr_be(n_be), .ddr_we(n_we));
  ddr_arb arb (
    .clk, .rst_n(por_n),
    .m0_rd(h_rd), .m0_we(h_we), .m0_addr(h_addr), .m0_burst(h_burst), .m0_din(h_din), .m0_be(8'hFF),
    .m0_busy(h_busy), .m0_dout_ready(h_rdy),
    .m1_rd(n_rd), .m1_we(n_we), .m1_addr(n_addr), .m1_burst(n_burst), .m1_din(n_din), .m1_be(n_be),
    .m1_busy(n_busy), .m1_dout_ready(n_rdy),
    .ddr_busy, .ddr_dout_ready, .ddr_rd, .ddr_we, .ddr_addr, .ddr_burstcnt, .ddr_din, .ddr_be);
  net_host #(.BASE(BASE)) host (.*);

  // ------------------------------------------------------------ the other master
  // Bursts in a memory of its own; reads come back as written.
  logic        m0_on = 1'b0;
  logic [63:0] h_mem [256];
  logic [63:0] h_exp [$];
  int          h_left = 0, h_beats = 0, h_wait = 0, h_worst = 0;
  logic [7:0]  h_wp;
  initial for (int i = 0; i < 256; i++) begin h_mem[i] = {$urandom, $urandom}; host.mem[29'h0500_0000 + 29'(i)] = h_mem[i]; end
  always @(posedge clk) begin
    if (h_rdy) begin
      if (h_exp.size() == 0) host.bad("m0: a beat not asked for");
      else begin
        if (ddr_dout != h_exp[0]) host.bad("m0: wrong data");
        void'(h_exp.pop_front()); h_beats++;
      end
    end
    h_wait <= (h_rd || h_we) && h_busy ? h_wait + 1 : 0;
    if (h_wait > h_worst) h_worst = h_wait;
    if ((h_rd || h_we) && !h_busy) begin
      if (h_rd) begin
        for (int i = 0; i < int'(h_burst); i++) h_exp.push_back(h_mem[8'(h_addr) + 8'(i)]);
        h_rd <= 1'b0;
      end else begin
        h_mem[h_wp] = h_din; h_wp++; h_din <= {$urandom, $urandom};
        h_left--; if (h_left == 0) h_we <= 1'b0;
      end
    end else if (m0_on && !h_rd && !h_we && $urandom_range(9) == 0) begin
      int n; n = $urandom_range(1, 64);
      h_wp = 8'($urandom_range(0, 255 - n)); h_addr <= 29'h0500_0000 + 29'(h_wp); h_burst <= 8'(n);
      if ($urandom_range(1) == 1) h_rd <= 1'b1;
      else begin h_we <= 1'b1; h_left = n; h_din <= {$urandom, $urandom}; end
    end
  end

  // ------------------------------------------------------------ chip side
  int   rdy_pct = 70, r_s [$], r_len [$];
  logic [7:0] cur [$];
  logic v_q = 1'b0; logic [8:0] d_q = '0;
  always @(posedge clk) begin
    rx_ready <= $urandom_range(99) < rdy_pct;
    if (v_q && !reset && (!rx_valid || {rx_last, rx_data} != d_q)) host.bad("rx byte not held");
    v_q <= rx_valid && !rx_ready && !reset; d_q <= {rx_last, rx_data};
    if (reset) cur.delete();
    else if (rx_valid && rx_ready) begin
      cur.push_back(rx_data);
      if (rx_last) begin
        int s, len, e; s = int'({cur[0], cur[1]}); len = int'({cur[2], cur[3]}); e = 0;
        if (cur.size() != (len < 60 ? 60 : len)) host.bad($sformatf("RX frame %0d: %0d bytes, made with %0d", s, cur.size(), len));
        else for (int i = 4; i < cur.size(); i++) if (cur[i] != (i < len ? host.f_byte(s, len, i) : 8'd0)) e++;
        if (e != 0) host.bad($sformatf("RX frame %0d of %0d bytes: %0d wrong", s, len, e));
        r_s.push_back(s); r_len.push_back(len); cur.delete();
      end
    end
  end

  // line speed: a byte BYTE clocks after the one before, 25 byte times after a frame's last
  longint t_pres = -1, n_paced = 0; logic v_any = 1'b0, took_q = 1'b0, last_q = 1'b0;
  always @(posedge clk) begin
    if (reset) t_pres = -1;
    else if (rx_valid && (!v_any || took_q)) begin
      if (t_pres >= 0) begin
        if ($time / 10 - t_pres < (last_q ? 25 * BYTE : BYTE))
          host.bad($sformatf("RX byte %0d clocks after the last, a line takes %0d", $time / 10 - t_pres, last_q ? 25 * BYTE : BYTE));
        n_paced++;
      end
      t_pres = $time / 10; last_q = rx_last;
    end
    v_any <= rx_valid && !reset; took_q <= rx_valid && rx_ready;
  end
  // the chip's transmit stream, from a queue of bytes with their last flag
  logic [8:0] txq [$];
  int tx_gap = 2, seq = 0, n_notready = 0;
  always @(posedge clk) begin
    if (!reset && !tx_ready) n_notready++;
    if (reset) begin txq.delete(); tx_valid <= 1'b0; end
    else if (!tx_valid || tx_ready) begin
      tx_valid <= 1'b0;
      if (txq.size() != 0 && $urandom_range(tx_gap) == 0) begin
        logic [8:0] b;
        b = txq.pop_front(); tx_last <= b[8]; tx_data <= b[7:0]; tx_valid <= 1'b1;
      end
    end
  end
  // one frame; ok 0 when a reset cut it
  task automatic tx(input int s, input int len, output logic ok);
    ok = 1;
    @(negedge clk);
    for (int i = 0; i < len; i++) txq.push_back({i == len - 1, host.f_byte(s, len, i)});
    do begin @(negedge clk); if (reset) ok = 0; end while (ok && (txq.size() != 0 || tx_valid));
  endtask

  task automatic ck(input string what, input longint got, input longint want);
    if (got != want) host.bad($sformatf("%s: %0d, expected %0d", what, got, want));
  endtask
  task automatic wait_up(input string what);
    int t; t = 0;
    while (!(host.up && !host.fresh) && t < 100000) begin @(posedge clk); t++; end
    if (t == 100000) host.bad({what, ": no link"});
  endtask
  task automatic wait_out(input int n, input string what);
    int t; t = 0;
    while (host.got_s.size() < n && t < 400000) begin @(posedge clk); t++; end
    ck({what, ", frames out"}, host.got_s.size(), n);
  endtask
  task automatic wait_in(input int n, input string what);
    int t; t = 0;
    while (r_s.size() < n && t < 400000) begin @(posedge clk); t++; end
    ck({what, ", frames in"}, r_s.size(), n);
  endtask
  task automatic clr(); host.got_s.delete(); host.got_len.delete(); r_s.delete(); r_len.delete(); endtask
  task automatic done(input string what); $display("[%0d clocks] %s, errors so far %0d", $time / 10, what, host.errors); endtask

  int n_mid = 0;
  int seed = 1, frames = 300, resets = 60, t0, a, b;
  logic ok;
  logic [63:0] e0;
  int good [18] = '{14, 15, 16, 17, 21, 22, 23, 24, 25, 59, 60, 61, 64, 1514, 1518, 1534, 1535, 1536};
  int wrong [6] = '{4, 13, 1537, 1544, 2048, 4200};
  initial begin
    void'($value$plusargs("seed=%d", seed)); void'($urandom(seed));
    void'($value$plusargs("frames=%d", frames)); void'($value$plusargs("resets=%d", resets));
    // what an earlier core may have left: a declared ring with frames in it
    host.mem[BASE + 7] = host.MAGIC; host.mem[BASE + 3] = 64'd5; host.mem[BASE + 4] = 64'd1; host.mem[BASE] = 64'd1;
    repeat (20) @(posedge clk); por_n <= 1'b1; repeat (20) @(posedge clk); reset <= 1'b0;

    // ---------------------------------------- off
    for (int i = 0; i < 12; i++) tx(seq++, 14 + i * 130, ok);
    repeat (20 * POLL) @(posedge clk);
    ck("off: DDR3 commands", host.n_cmd, 0); ck("off: clocks not ready", n_notready, 0); ck("off: frames in", r_s.size(), 0);
    done("off: silent, takes every frame");

    // ---------------------------------------- on
    iface <= 3'd4; host.on = 1; wait_up("on");
    ck("magic cleared by Main and written again", host.rd64(BASE + 7) == host.MAGIC, 1);
    // version 1, 8 slots, tap0, address given, 08:00:46:12:34:56 from bit 16 up
    if (host.rd64(BASE + 6) != 64'h5634_1246_0008_C301) host.bad($sformatf("configuration %h", host.rd64(BASE + 6)));
    repeat (3 * POLL) @(posedge clk); ck("on: stale frames in", r_s.size(), 0);
    clr();
    foreach (good[i]) begin tx(seq++, good[i], ok); host.send(1000 + i, good[i]); end
    wait_out(18, "lengths"); wait_in(18, "lengths");
    foreach (good[i]) begin ck("TX length", host.got_len[i], good[i]); ck("RX length", r_len[i], good[i]); ck("RX order", r_s[i], 1000 + i); end
    done("lengths 14 to 1536 both ways");

    clr();
    foreach (wrong[i]) tx(seq++, wrong[i], ok);
    a = seq++; tx(a, 60, ok);
    wait_out(1, "bad TX lengths"); ck("bad TX lengths: the good one", host.got_s[0], a);
    for (int i = 0; i < 5; i++) begin
      host.send(2000 + i, 100);
      host.raw_len[i] = i == 0 ? 64'd1537 : i == 1 ? 64'h1040 : i == 2 ? 64'hF000 : i == 3 ? 64'h8000 : 64'd0;
    end
    wait_in(1, "bad RX lengths"); ck("bad RX lengths: the good one", r_s[0], 2004);
    done("lengths outside the range skipped");

    // ---------------------------------------- ring full
    clr(); wait (host.wire_in.size() == 0); host.hold = 1; tx_gap = 0; a = seq; repeat (700) @(posedge clk);
    for (int i = 0; i < 9; i++) tx(seq++, 200, ok);
    repeat (2000) @(negedge clk);
    ck("ring full: not ready", tx_ready, 0); ck("ring full: posted", 32'(host.rd64(BASE + 1) - host.rd64(BASE + 2)), 8);
    host.hold = 0;
    wait_out(9, "ring full, then taken"); for (int i = 0; i < 9; i++) ck("ring full: order", host.got_s[i], a + i);
    clr(); host.hold = 1; a = seq; repeat (700) @(posedge clk);
    t0 = int'(host.cyc);
    for (int i = 0; i < 14; i++) begin tx(seq++, 200, ok); ck("dead bridge: frame accepted", ok, 1); end
    b = int'(host.cyc) - t0;
    if (b < POLL * STALL || b > 2 * POLL * STALL) ck("dead bridge: clocks for 14 frames", b, POLL * STALL);
    repeat (500) @(posedge clk); host.hold = 0; wait_out(8, "dead bridge"); repeat (3 * POLL) @(posedge clk);
    b = seq; for (int i = 0; i < 20; i++) tx(seq++, 60, ok);
    wait_out(28, "bridge back"); for (int i = 0; i < 28; i++) ck("bridge back: order", host.got_s[i], i < 8 ? a + i : b + i - 8);
    done("TX ring full: waits, drops after the limit, goes on");

    clr(); rdy_pct = 0;
    for (int i = 0; i < 30; i++) host.send(3000 + i, 14 + i * 50);
    repeat (40000) @(posedge clk); ck("RX ring full: left outside", host.wire_in.size(), 30 - 9); rdy_pct = 100;
    wait_in(30, "RX ring full"); for (int i = 0; i < 30; i++) ck("RX ring full: order", r_s[i], 3000 + i);
    done("RX ring full: nothing lost");

    // ---------------------------------------- both ways beside the other master
    clr(); m0_on = 1; rdy_pct = 60; tx_gap = 2; a = seq;
    for (int i = 0; i < frames; i++) host.send(4000 + i, $urandom_range(9) == 0 ? 1514 : $urandom_range(14, 300));
    for (int i = 0; i < frames; i++) tx(seq++, $urandom_range(9) == 0 ? 1514 : $urandom_range(14, 300), ok);
    wait_out(frames, "mixed"); wait_in(frames, "mixed");
    for (int i = 0; i < frames; i++) begin ck("mixed: TX order", host.got_s[i], a + i); ck("mixed: RX order", r_s[i], 4000 + i); end
    done($sformatf("%0d frames each way beside another master, %0d beats read, it waited %0d clocks at most", frames, h_beats, h_worst));

    // ---------------------------------------- resets at any time
    for (int k = 0; k < resets; k++) begin
      clr(); e0 = host.rd64(BASE);
      fork
        begin ok = 1; for (int i = 0; i < 6 && ok; i++) tx(seq++, $urandom_range(14, 1536), ok); end
        for (int i = 0; i < 6; i++) host.send(5000 + i, $urandom_range(14, 1536));
        begin repeat ($urandom_range(9000)) @(posedge clk); if (dut.state != 0) n_mid++; reset <= 1'b1; repeat ($urandom_range(1, 400)) @(posedge clk); reset <= 1'b0; end
      join
      // afterwards a frame each way gets through, and Main is at the new epoch
      a = 0; while (8'(host.rd64(BASE)) == 8'(e0) && a < 20000) begin @(posedge clk); a++; end
      if (a == 20000) host.bad("reset: the epoch is the same");
      a = 0; while ((host.epoch != {1'b0, 8'(host.rd64(BASE))} || host.wire_in.size() != 0 || !host.up) && a < 200000) begin @(posedge clk); a++; end
      if (a == 200000) host.bad("reset: the bridge did not follow");
      repeat (6000) @(posedge clk); clr();
      a = seq++; tx(a, 500, ok); host.send(6000 + k, 700);
      wait_out(1, "after a reset"); wait_in(1, "after a reset");
      if (host.got_s.size() != 0) ck("after a reset: TX", host.got_s[0], a);
      if (r_s.size() != 0) ck("after a reset: RX", r_s[0], 6000 + k);
    end
    if (n_mid * 10 < resets) host.bad("too few resets inside an access");
    done($sformatf("%0d resets during traffic, %0d inside a DDR3 access", resets, n_mid));

    // ---------------------------------------- Main restarts; interface changes
    clr(); host.purged = 0; host.tx_rd = 0; host.rx_wr = 0; wait (host.purged); wait_up("Main restarted");
    a = seq++; tx(a, 300, ok); host.send(7000, 300); wait_out(1, "Main restarted"); wait_in(1, "Main restarted");
    clr(); a = host.n_up; iface <= 3'd1; repeat (5000) @(posedge clk); wait_up("eth0");
    ck("interface changed: link opened again", host.n_up, a + 1); ck("interface changed", host.up_cfg[14:12], 1);
    iface <= 3'd0; repeat (3000) @(posedge clk);
    ck("switched off: magic", host.rd64(BASE + 7), 0); ck("switched off: link", host.up, 0);
    a = host.n_net; n_notready = 0;
    for (int i = 0; i < 12; i++) tx(seq++, 100, ok);
    repeat (20 * POLL) @(posedge clk); ck("switched off: DDR3 commands", host.n_net, a); ck("switched off: clocks not ready", n_notready, 0);
    iface <= 3'd5; repeat (1000) @(posedge clk); wait_up("on again"); clr();
    a = seq++; tx(a, 64, ok); host.send(7001, 64); wait_out(1, "on again"); wait_in(1, "on again");
    // a frame cut by the chip
    clr();
    for (int i = 0; i < 30; i++) txq.push_back({1'b0, host.f_byte(seq, 60, i)});
    seq++;
    while (txq.size() != 0 || tx_valid) @(negedge clk);
    tx_abort = 1'b1; @(negedge clk); tx_abort = 1'b0;
    a = seq++; tx(a, 60, ok);
    wait_out(1, "cut frame"); ck("cut frame: the next one whole", host.got_s[0], a); ck("cut frame: its length", host.got_len[0], 60);
    // switched off during a reset
    reset <= 1'b1; repeat (500) @(posedge clk); iface <= 3'd0; repeat (50) @(posedge clk); reset <= 1'b0; repeat (3000) @(posedge clk);
    ck("switched off in reset: magic", host.rd64(BASE + 7), 0);
    a = host.n_net; repeat (20 * POLL) @(posedge clk); ck("switched off in reset: DDR3 commands", host.n_net, a);
    done("Main restarted, interface changed, a cut frame, off, on");

    m0_on = 0; repeat (3000) @(posedge clk); ck("m0: beats pending", h_exp.size(), 0);
    if (n_paced < 1000) host.bad($sformatf("line speed: %0d bytes timed", n_paced));
    $display("%s tb_ring seed %0d: %0d frames out, %0d in, %0d errors", host.errors == 0 ? "PASS" : "FAIL", seed, host.n_out, host.n_in, host.errors);
    $finish;
  end
  initial begin #400ms; $display("FAIL tb_ring: time"); $finish; end
endmodule
`default_nettype wire
