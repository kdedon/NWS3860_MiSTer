// RTC62421 with a short second and the keyboard/mouse block: rollovers,
// HOLD, resets, full FIFOs, clipping, every scan code. Prints PASS or FAIL.
`timescale 1ns/1ps
`default_nettype none
module tb_units;
  logic clk = 0; always #5 clk = !clk;
  logic por_n = 0, rst_n = 0, we = 0, r_sel = 0, h_sel = 0, r_ack, h_ack, kb_irq, ms_irq, beep;
  logic [3:0] addr = 0; logic [7:0] wd = 0, r_rd, h_rd, beep_len, q;
  logic [64:0] rtc = 0; logic [10:0] ps2_key = 0; logic [24:0] ps2_mouse = 0;
  localparam int SEC = 12800;
  `include "news_hid_keys_tb.svh"
  news_rtc62421 #(.CLK_HZ(SEC)) u_rtc (.clk, .por_n, .rst_n, .sel(r_sel), .we, .addr, .wd, .rd(r_rd), .ack(r_ack), .h_rtc(rtc));
  news_hid u_hid (.clk, .rst_n, .sel(h_sel), .we, .addr(addr[2:0]), .wd, .rd(h_rd), .ack(h_ack), .kb_irq, .ms_irq,
    .beep, .beep_len, .ps2_key, .ps2_mouse);

  int errs = 0, checks = 0;
  task automatic ck(input string w, input logic [47:0] g, input logic [47:0] e);
    checks++; if (g !== e) begin errs++; $display("  %s: %h, expected %h", w, g, e); end
  endtask
  task automatic acc(input logic hid, input logic w, input logic [3:0] a, input logic [7:0] d, output logic [7:0] r);
    @(posedge clk); we <= w; addr <= a; wd <= d; if (hid) h_sel <= 1; else r_sel <= 1;
    do @(posedge clk); while (!(hid ? h_ack : r_ack));
    r = hid ? h_rd : r_rd; h_sel <= 0; r_sel <= 0; @(posedge clk);
  endtask
  task automatic get(output logic [47:0] t);
    logic [7:0] r; t = 0; for (int i = 11; i >= 0; i--) begin acc(0, 0, 4'(i), 0, r); t = {t[43:0], r[3:0]}; end
  endtask
  task automatic set(input logic [47:0] t);
    logic [7:0] r; acc(0, 1, 13, 1, r); acc(0, 1, 15, 7, r); acc(0, 1, 15, 4, r);
    for (int i = 0; i < 12; i++) acc(0, 1, 4'(i), {4'hF, t[4*i +: 4]}, r);
    acc(0, 1, 13, 0, r);
  endtask
  logic [47:0] t;
  task automatic roll(input logic [47:0] a, input logic [47:0] b);
    set(a); repeat (SEC + 200) @(posedge clk); get(t); ck("rollover", t, b);
  endtask
  function automatic int mf_level(); return int'(u_hid.mf_n); endfunction
  task automatic mouse(input int x, input int y, input logic [2:0] b, input int gap = 3);
    logic [8:0] dx, dy; dx = 9'(x); dy = 9'(y);
    @(posedge clk); ps2_mouse <= {!ps2_mouse[24], dy[7:0], dx[7:0], 2'b00, dy[8], dx[8], 1'b1, b}; repeat (gap) @(posedge clk);
  endtask
  // hps_io toggles ps2_mouse[24] at most every second clock. cov[0]: an event in the clock of m_start;
  // cov[1]: the next event two clocks after one that waited for m_start; tight: events in consecutive clocks
  int cov [2] = '{0, 0}, tight = 0; logic ev_q = 0, held = 0;
  always @(posedge clk) begin
    ev_q <= u_hid.m_ev; held <= u_hid.in_new && u_hid.m_start;
    if (u_hid.m_ev && u_hid.m_start) cov[0]++;
    if (u_hid.m_ev && held) cov[1]++;
    if (u_hid.m_ev && ev_q) tight++;
  end

  initial begin
    repeat (4) @(posedge clk); por_n <= 1; rst_n <= 1;
    roll(48'h91_12_31_23_59_59, 48'h92_01_01_00_00_00);
    roll(48'h92_02_28_23_59_59, 48'h92_02_29_00_00_00);
    roll(48'h93_02_28_23_59_59, 48'h93_03_01_00_00_00);
    roll(48'h00_02_28_23_59_59, 48'h00_02_29_00_00_00);
    roll(48'h99_12_31_23_59_59, 48'h00_01_01_00_00_00);
    roll(48'h91_04_30_23_59_59, 48'h91_05_01_00_00_00);
    roll(48'h91_06_15_99_59_59, 48'h91_06_15_20_00_00);     // hour tens 1 + 8
    set(48'h91_06_15_10_00_00); acc(0, 1, 13, 1, q); repeat (SEC + 200) @(posedge clk);
    get(t); ck("held", t, 48'h91_06_15_10_00_00);
    acc(0, 1, 13, 0, q); repeat (8) @(posedge clk); get(t); ck("second owed", t, 48'h91_06_15_10_00_01);
    rst_n <= 0; repeat (8) @(posedge clk); rst_n <= 1; get(t); ck("kept through reset", t, 48'h91_06_15_10_00_01);
    @(posedge clk); rtc <= {1'b1, 13'd0, 3'd4, 48'h24_05_06_07_08_09}; repeat (3) @(posedge clk);
    get(t); ck("host time", t, 48'h24_05_06_07_08_09); acc(0, 0, 12, 0, q); ck("weekday", q, 4);

    // keyboard: repeats dropped, eight held, the rest lost
    for (int i = 0; i < 3; i++) begin @(posedge clk); ps2_key <= {!ps2_key[10], 10'h21C}; repeat (3) @(posedge clk); end
    acc(1, 0, 0, 0, q); ck("make", q[7], 0); acc(1, 0, 1, 0, q); ck("no repeats", q & 8'h88, 8'h08);
    for (int i = 0; i < 6; i++) begin
      @(posedge clk); ps2_key <= {!ps2_key[10], 10'h232}; repeat (3) @(posedge clk);
      ps2_key <= {!ps2_key[10], 10'h032}; repeat (3) @(posedge clk);
    end
    acc(1, 0, 1, 0, q); ck("full", q & 8'hA0, 8'hA0);
    for (int i = 0; i < 8; i++) begin acc(1, 0, 0, 0, q); ck("order", q[7], 48'(i & 1)); end
    acc(1, 0, 1, 0, q); ck("drained", q & 8'h88, 8'h08);
    acc(1, 1, 4, 8'h20, q); ck("bell", beep_len, 8'h20);

    // every code: make and break of its key number, or nothing
    for (int i = 0; i < 512; i++) begin
      @(posedge clk); ps2_key <= {!ps2_key[10], 1'b1, 9'(i)}; repeat (3) @(posedge clk);
      ps2_key <= {!ps2_key[10], 1'b0, 9'(i)}; repeat (3) @(posedge clk);
      if (KEY_EXP[i] != 0) begin
        acc(1, 0, 0, 0, q); ck($sformatf("make %h", i), q, {1'b0, KEY_EXP[i]});
        acc(1, 0, 0, 0, q); ck($sformatf("break %h", i), q, {1'b1, KEY_EXP[i]});
      end
      acc(1, 0, 1, 0, q); ck($sformatf("no more %h", i), q & 8'h88, 8'h08);
    end

    // mouse: motion beyond one report is carried into the next ones
    mouse(200, -200, 0); mouse(100, -100, 3'b001);
    begin
      int sx, sy; logic [7:0] b0, b1, b2; sx = 0; sy = 0;
      forever begin
        acc(1, 0, 1, 0, q); if (!q[6]) break;
        acc(1, 0, 5, 0, b0); acc(1, 0, 5, 0, b1); acc(1, 0, 5, 0, b2);
        ck("sync", b0 & 8'hE0, 8'h80); ck("not sync", {b1[7], b2[7]}, 0);
        sx += int'(b1[6:0]) - (b0[3] ? 128 : 0); sy += int'(b2[6:0]) - (b0[4] ? 128 : 0);
        repeat (8) @(posedge clk);
      end
      ck("motion x", 48'(sx), 300); ck("motion y", 48'(sy), 300);
    end
    // movements while reports are built and read: nothing is lost, the last buttons arrive
    begin
      int sx, sy, wx, wy; logic stop; logic [2:0] btn; logic [7:0] b0, b1, b2; sx = 0; sy = 0; wx = 0; wy = 0; stop = 0; btn = 0;
      fork
        begin
          for (int i = 0; i < 2000; i++) begin
            int x, y; x = int'($urandom_range(6)) - 2; y = int'($urandom_range(6)) - 4; wx += x; wy -= y;
            mouse(x, y, i == 1999 ? 3'b101 : 3'($urandom), $urandom_range(3) ? 3 : 1); repeat ($urandom_range(3) ? $urandom_range(20) : 0) @(posedge clk);
          end
          repeat (200) @(posedge clk); stop = 1;
        end
        forever begin
          acc(1, 0, 1, 0, q); if (!q[6]) begin if (stop) break; continue; end
          do acc(1, 0, 1, 0, q); while (mf_level() < 3);
          acc(1, 0, 5, 0, b0); acc(1, 0, 5, 0, b1); acc(1, 0, 5, 0, b2); btn = b0[2:0];
          sx += int'(b1[6:0]) - (b0[3] ? 128 : 0); sy += int'(b2[6:0]) - (b0[4] ? 128 : 0);
        end
      join
      ck("sum x", 48'(sx), 48'(wx)); ck("sum y", 48'(sy), 48'(wy)); ck("last buttons", btn, 3'b101);
      $display("mouse: %0d events with a report's start, %0d just after a wait for one, %0d in consecutive clocks", cov[0], cov[1], tight);
      ck("cases not met", 48'(cov[0] == 0 || cov[1] == 0), 0); ck("events closer than hps_io's", 48'(tight), 0);
    end
    mouse(5, 0, 1); acc(1, 1, 7, 1, q); acc(1, 0, 1, 0, q); ck("mouse reset", q & 8'h44, 8'h04);
    $display("%s tb_units: %0d checks, %0d errors", errs == 0 ? "PASS" : "FAIL", checks, errs);
    $finish;
  end
  initial begin #50ms; $display("FAIL tb_units: timeout"); $finish; end
endmodule
`default_nettype wire
