// news_pixclk: what reaches the PLL's reconfiguration port, the two
// frequencies it amounts to, and the hold of the pixel logic. Every write
// must be taken exactly once, and only while the pixel logic is held. The
// PLL model gives pulses of any length from the start write until it locks
// again, and drops lock a while after the start, all on clk_pix. While it
// does, every register of the hold must keep its input as its output, and
// a counter held by pix_en must stand; once running, the clock must have
// no phase shorter than half a period of the faster setting and the new
// frequency.
`timescale 1ns/1ps
module tb_pixclk;
  localparam int SETTLE = 8, LOCK = 8;
  logic clk = 0, color = 1, fast = 0, busy = 0, write, pix_en;
  logic [5:0] addr;
  logic [31:0] data;
  always #10 clk = !clk;

  logic clk_pix = 0, locked = 0;
  bit   garbage = 1;
  real  per = 1000.0 / 86.748113;
  news_pixclk #(.SETTLE(SETTLE), .LOCK(LOCK)) dut (.clk50(clk), .color, .fast, .clk_pix, .pll_locked(locked), .pix_en,
    .cfg_wait(busy), .cfg_write(write), .cfg_addr(addr), .cfg_data(data));

  real stop_t = 0;
  always @(negedge pix_en) stop_t = $realtime;
  logic [31:0] regs [64];
  int n = 0, starts = 0, errors = 0, hold = 0;
  function automatic int div(logic [31:0] r);
    return r[16] ? 1 : int'(r[15:8]) + int'(r[7:0]);
  endfunction
  function automatic real mhz_set();
    return 50.0 * (div(regs[4]) + real'(regs[7]) / 4294967296.0) / div(regs[3]) / div(regs[5]);
  endfunction
  task automatic err(string s);
    errors++; if (errors < 20) $display("  %0.1f ns: %s", $realtime, s);
  endtask

  // ---------------------------------------------------------------- PLL
  function automatic real ur(int lo, int hi); int unsigned r; r = $urandom % unsigned'(hi - lo + 1); return real'(lo) + real'(r); endfunction
  always begin
    real d;
    d = garbage ? ur(200, 4000) / 1000.0 : per / 2;
    #(d) clk_pix = !clk_pix;
  end
  task automatic relock(real mhz);
    real d;
    garbage = 1;
    d = ur(20, 900); #(d);          // lock goes a while after the start
    locked = 0;
    d = ur(2000, 6000); #(d);
    per = 1000.0 / mhz; garbage = 0;
    d = ur(0, 400); #(d);
    locked = 1;
  endtask
  event start;
  initial relock(86.748113);
  always @(start) relock(mhz_set());

  always @(posedge clk) begin
    if (write && !busy) begin
      if (pix_en !== 1'b0 || dut.p_go !== 1'b0) err("a write while the pixel logic runs");
      else if ($realtime - stop_t < 40.0) err("a write before the hold is seen");
      regs[addr] = data; n++;
      if (addr == 2) begin starts++; hold = 300; ->start; end
    end
    if (hold != 0) hold--;
    busy <= hold != 0 || $urandom % 3 == 0;
  end

  // ---------------------------------------------------------------- the pixel logic
  // a counter held as the raster is; the hold's own registers
  real last = 0, low_ns = 1000.0 / 108.0 / 2 - 0.01;
  longint edges = 0, held_edges = 0, cnt = 0;
  always @(posedge clk_pix) if (pix_en) cnt <= cnt + 1;
  always @(clk_pix) begin
    if (pix_en && last != 0 && $realtime - last < low_ns) err($sformatf("a phase of %0.3f ns", $realtime - last));
    if ((garbage || !locked) && $realtime > 0) begin
      held_edges++;
      if (pix_en !== 1'b0) err("the pixel logic runs while the PLL is not locked");
      if (dut.run !== 1'b0 || dut.u_run.s !== 2'b00 || dut.p_n !== 3'd0)
        err("a register of the hold changes while the PLL is not locked");
    end
    last = $realtime; edges++;
  end
  longint cnt_held;
  always @(negedge pix_en) cnt_held = cnt;
  always @(posedge clk_pix) if (!pix_en && $realtime > 0 && cnt != cnt_held && cnt_held != 0) err("the held counter moved");

  task automatic measure(real mhz, string what);
    real t0; int k = 0;
    while (!(dut.gst == 2'd1 && pix_en) && k < 100000) begin @(posedge clk); k++; end
    if (k == 100000) begin err($sformatf("%s: the pixel logic does not run again", what)); $display("FAIL pixclk"); $finish; end
    repeat (20) @(posedge clk_pix iff pix_en);
    t0 = $realtime;
    repeat (2000) @(posedge clk_pix iff pix_en);
    if ($realtime - t0 < 2000.0 * 1000.0 / mhz * 0.9999 || $realtime - t0 > 2000.0 * 1000.0 / mhz * 1.0001)
      err($sformatf("%s: clk_pix %0.5f MHz", what, 2000.0 * 1000.0 / ($realtime - t0)));
  endtask

  task automatic check(real mhz);
    real got, t0; longint e0;
    t0 = $realtime; e0 = edges;
    // held within the settling time and the crossings of the change
    while (dut.gst != 2'd3 && $realtime - t0 < 20.0 * (2 ** SETTLE + 400)) @(posedge clk);
    if (dut.gst != 2'd3) err("no writes");
    if (stop_t - t0 > 20.0 * (2 ** SETTLE + 12)) err($sformatf("held %0.0f ns after the change", stop_t - t0));
    measure(mhz, "after the change");
    got = mhz_set();
    if (got < mhz - 0.00001 || got > mhz + 0.00001 || n != 8 || starts != 1) err("setting");
    // an odd divider has the longer half first and says so
    if (regs[5][17] != (regs[5][15:8] != regs[5][7:0]) || regs[4][17] != (regs[4][15:8] != regs[4][7:0])) err("odd divider");
    $display("%0.5f MHz, %0.5f wanted, %0d writes, %0d start", got, mhz, n, starts);
    n = 0; starts = 0;
  endtask

  initial begin #20ms; $display("FAIL pixclk: time over"); $finish; end
  initial begin
    longint e;
    measure(86.748113, "power-up");
    if (n != 0) err("a write without a change");
    color = 0; check(70.7);
    color = 1; check(108.18 * 1360 / 1696);
    fast = 1; check(108.0);                                     // VESA, before the color board's
    color = 0; repeat (3000) @(posedge clk);
    if (n != 0) err("color taken under fast");
    fast = 0; check(70.7);
    fast = 1; check(108.0);
    color = 1; fast = 0; check(108.18 * 1360 / 1696);
    color = 0; repeat (100) @(posedge clk); color = 1;      // too short to count
    repeat (3000) @(posedge clk);
    if (n != 0) err("a glitch was taken");
    color = 0; repeat (290) @(posedge clk); color = 1;      // changed back on the way
    repeat (100) @(posedge clk);
    for (int k = 0; k < 100000 && (dut.gst != 2'd1 || dut.now != 2'd1); k++) @(posedge clk);
    if (starts != 2 || regs[5] != 32'h00020605) err($sformatf("ended at the wrong setting: %0d starts, C %h", starts, regs[5]));
    measure(86.748113, "changed back on the way");
    // many in turn
    for (int i = 0; i < 6; i++) begin
      color = !color; n = 0; starts = 0;
      check(color ? 86.748113 : 70.7);
    end
    if (held_edges < 1000) err($sformatf("%0d edges while the PLL is set", held_edges));
    $display("%s pixclk, %0d clock edges, %0d while the PLL is set", errors == 0 ? "PASS" : "FAIL", edges, held_edges);
    $finish;
  end
endmodule
