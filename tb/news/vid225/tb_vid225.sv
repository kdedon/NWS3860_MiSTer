// Picture path of the NWB-225A: every pixel of whole frames against a model,
// on a DDR3 model with random latency and waits, beside random traffic.
//   +seed=n +frames=n   +stall=1  also long stalls: late lines must be
//   reported, be the only wrong ones, and the picture must recover
//   +park=n  n times the raster held at the end of its vsync at a random
//   point, every second time with the scan-out off and the line RAM spoilt
//   meanwhile: nothing out while held, the next vsync a frame after, the
//   first whole frame after it right
`timescale 1ns/1ps
module tb_vid225;
  logic clk = 0, clk_pix = 0, rst_n = 0, clear = 0, low = 0, skip = 0, scan = 1, park = 0, parked, pk = 0, held = 0;
  always #5.0 clk = !clk;
  always #5.764 clk_pix = !clk_pix;

  int seed = 1, frames = 2, stall = 0, parks = 0;
  longint errors = 0, pixels = 0, late = 0, bad_rows = 0, latency_max = 0;

  logic filled, bad_data, bad_line, hs, vs, de;
  logic [7:0] r, g, b;
  logic busy, rdy, rd, we;
  logic [63:0] dout, din;
  logic [28:0] addr;
  logic [7:0] burst, be;

  vid225_test dut (.clk, .rst_n, .clk_pix, .traffic(1'b1), .clear, .low, .scan, .park, .parked, .vsync(), .filled, .bad_data, .bad_line,
    .ddr_busy(busy), .ddr_dout_ready(rdy), .ddr_dout(dout), .ddr_rd(rd), .ddr_we(we), .ddr_addr(addr),
    .ddr_burstcnt(burst), .ddr_din(din), .ddr_be(be), .r, .g, .b, .hs, .vs, .de);

  // ------------------------------------------------------------ DDR3 model
  // Commands are taken when busy is low; reads come back in order after 20
  // to 60 clocks, with gaps; every so often the port stops for longer.
  localparam logic [28:0] BASE = 29'h0610_0000;
  logic [63:0] mem [1 << 18];
  typedef struct {longint due; logic [17:0] a; int n;} rq_t;
  rq_t q [$], one;
  longint now = 0;
  int wleft = 0, hold = 0, hush = 0;
  logic [17:0] wa;
  // the arbiter's command must not change while it waits
  logic [110:0] cmd_q;
  logic         waiting = 0;

  always @(posedge clk) begin
    now <= now + 1;
    rdy <= 0;
    dout <= {$urandom, $urandom};
    if (rst_n) begin
      if (waiting && {rd, we, addr, burst, din, be} != cmd_q) begin
        errors++; $display("a command changed while it waited");
      end
      waiting <= (rd || we) && busy;
      cmd_q   <= {rd, we, addr, burst, din, be};
      if (rd && we) begin errors++; $display("read and write together"); end
      if ((rd || we) && !busy) begin
        if (rd) begin
          if (wleft != 0) begin errors++; $display("a read inside a write burst"); end
          if (addr < BASE || addr + 29'(burst) > BASE + (1 << 18) || burst == 0) begin
            errors++; $display("read outside the frame memory: %h %0d", addr, burst);
          end
          one.due = now + 20 + longint'($urandom % 41); one.a = 18'(addr - BASE); one.n = int'(burst);
          q.push_back(one);
        end else begin
          if (wleft == 0) begin
            if (addr < BASE || addr + 29'(burst) > BASE + (1 << 18) || burst == 0) begin
              errors++; $display("write outside the frame memory: %h %0d", addr, burst);
            end
            wa = 18'(addr - BASE); wleft = int'(burst);
          end
          for (int i = 0; i < 8; i++) if (be[i]) mem[wa][8*i +: 8] = din[8*i +: 8];
          wa++; wleft--;
        end
      end
      if (hush != 0) hush--;
      else if (q.size() != 0 && q[0].due <= now && $urandom % 8 != 0) begin
        rdy  <= 1;
        dout <= mem[q[0].a];
        q[0].a++; q[0].n--;
        if (q[0].n == 0) void'(q.pop_front());
      end
      if (hold != 0) hold--;
      else if ($urandom % 2000 == 0) hold = int'($urandom % 400);           // a refresh, the scaler
      if (stall != 0 && filled && $urandom % 400000 == 0) begin hush = 12000; $display("long stall at %0t", $time); end
    end
    busy <= hold != 0 || hush != 0 || $urandom % 4 == 0;
  end

  // ------------------------------------------------------------ the picture
  function automatic logic [23:0] model(int x, int y);
    logic [7:0] c;
    if (x == 0 || y == 0 || x == 1279 || y == 1023) c = 8'd254;
    else if (y < 256)      c = 8'((x / 64) * 8 + 7);
    else if (y < 512) c = 8'(((y - 256) / 16) * 16 + (x % 1024) / 64);
    else if (y < 768) c = (x < 640 ? (x + y) % 2 : x % 2) != 0 ? 8'd255 : 8'd0;
    else              c = 8'((x % 1024) / 4 + y);
    if (low) c &= 8'h0F;
    if (c == 8'd254) return 24'h00FF00;
    return {{2{c[7:5]}}, c[7:6], {2{c[4:2]}}, c[4:3], {4{c[1:0]}}};
  endfunction

  // the board's line: 1696 pixels at 108.18 MHz, here within 100 ppm
  localparam real LINE = 1696.0 * 1000.0 / 108.18;
  real t_line = 0, t_frame = 0;
  function automatic logic off(real part); return part < 0.9999 || part > 1.0001; endfunction

  int x = 0, y = 0, frame = -1, hclk = 0, vclk = 0, hwide = 0, row_errors = 0, since_late = 100;
  logic hs_q = 0, vs_q = 0, de_q = 0, seen = 0;
  int img;
  string image = "";
  always @(posedge clk_pix) begin
    hs_q <= hs; vs_q <= vs; de_q <= de;
    hclk++; vclk++;
    if (hs && !hs_q) begin
      if (frame >= 0 && !pk && hclk != 1360) begin errors++; $display("line of %0d clocks", hclk); end
      if (frame >= 0 && !pk && off(($realtime - t_line) / LINE)) begin errors++; $display("line of %0.1f ns", $realtime - t_line); end
      hclk = 0; t_line = $realtime;
    end
    if (!hs && hs_q && frame >= 0 && hclk != 32) begin errors++; $display("hsync of %0d clocks", hclk); end
    if (de && !de_q && frame >= 0 && hclk != 64) begin errors++; $display("picture %0d clocks after hsync", hclk); end
    if (vs && !vs_q && rst_n) begin
      if (frame >= 0 && !pk && vclk != 1360 * 1056) begin errors++; $display("frame of %0d clocks", vclk); end
      if (frame >= 1 && !pk && y != 1024) begin errors++; $display("%0d lines", y); end
      if (frame >= 0 && !pk && off(($realtime - t_frame) / (LINE * 1056))) begin errors++; $display("frame of %0.1f ns", $realtime - t_frame); end
      vclk = 0; y = 0; t_frame = $realtime;
      if (filled && bad_start == 0) frame++;
    end
    if (frame >= 0 && !de && (r | g | b) != 0) begin errors++; $display("color in the blanking"); end
    if (held && (hs || vs || de)) begin errors++; $display("output while held"); end
    if (de) begin
      if (frame >= 1 && !skip) begin
        pixels++;
        if ({r, g, b} !== model(x, y) && !(dut.bad_line && model(x, y) == 24'h00FF00 && {r, g, b} === 24'hFFFF00)) begin
          row_errors++;
          if (stall == 0 && errors < 10) $display("frame %0d (%0d,%0d): %h, %h expected", frame, x, y, {r, g, b}, model(x, y));
          if (stall == 0) errors++;
        end
        if (image != "" && frame == 1) begin
          if (x == 0 && y == 0) begin img = $fopen(image, "wb"); $fwrite(img, "P6\n1280 1024\n255\n"); end
          $fwrite(img, "%c%c%c", r, g, b);
          if (x == 1279 && y == 1023) $fclose(img);
        end
      end
      x++;
    end else if (de_q) begin
      if (frame >= 0 && x != 1280) begin errors++; $display("row of %0d pixels", x); end
      if (row_errors != 0) begin
        bad_rows++;
        if (since_late > 3) begin errors++; $display("row %0d wrong without a report", y); end
      end
      since_late++;
      row_errors = 0; x = 0; y++;
    end
  end
  int bad_start = 1;
  always @(posedge clk) if (rst_n && dut.under) begin late++; since_late = 0; end

  initial begin
    void'($value$plusargs("seed=%d", seed));
    void'($value$plusargs("frames=%d", frames));
    void'($value$plusargs("stall=%d", stall));
    void'($value$plusargs("park=%d", parks));
    void'($value$plusargs("image=%s", image));
    void'($urandom(seed));
    repeat (20) @(posedge clk);
    rst_n <= 1;
    wait (filled);
    $display("filled at %0t", $time);
    // past the first border color
    #11ms bad_start = 0;
    wait (frame == frames + 1);
    for (int i = 0; i < parks; i++) begin
      int c, h; logic off_scan; real t_un;
      c = $urandom_range(1, 17000); repeat (c) #1us;
      off_scan = i % 2 == 0;
      skip = 1; pk = 1;
      @(posedge clk); park <= 1; if (off_scan) scan <= 0;
      wait (parked); repeat (20) @(posedge clk_pix);
      if (dut.u_scan.vc != 12'd1030 || dut.u_scan.hc != 12'd0) begin errors++; $display("held at %0d,%0d", dut.u_scan.hc, dut.u_scan.vc); end
      held = 1;
      h = $urandom_range(0, 2);
      #(h == 0 ? 1us : h == 1 ? 300us : 3ms);
      // the frame memory drawn on meanwhile: the lines fetched before are stale
      if (off_scan) foreach (dut.u_scan.line_ram[k]) dut.u_scan.line_ram[k] = {$urandom, $urandom};
      if (off_scan) begin scan <= 1; #(h == 2 ? 1us : 200us); end
      held = 0;
      @(posedge clk); park <= 0; t_un = $realtime; skip = 0;     // the first frame after it, whole
      // the end of the vsync to the next vsync: 26 lines of blanking, 1027 lines,
      // and the synchroniser
      @(posedge vs); c = int'(($realtime - t_un) / 11.528);
      if (c < 1053 * 1360 || c > 1053 * 1360 + 12) begin errors++; $display("vsync %0d clocks after the hold", c); end
      @(posedge vs); pk = 0; @(posedge vs);
      $display("held %0d: %s, scan-out %s, vsync %0d clocks after", i, h == 0 ? "1 us" : h == 1 ? "300 us" : "3 ms", off_scan ? "off" : "on", c);
    end
    // the read mask
    skip = 1; low = 1;
    #30ms skip = 0;
    @(posedge vs); @(posedge vs);
    if (bad_data) begin errors++; $display("a word or color read back wrong"); end
    if (stall == 0) begin
      if (bad_line || late != 0) begin errors++; $display("%0d late lines", late); end
    end else begin
      if (late == 0 || bad_rows == 0) begin errors++; $display("the stalls did no harm"); end
      // a stall of 125 us covers 8 lines: the ones it hits are late, and one more may be skipped for each
      if (bad_rows > late + 1) begin errors++; $display("%0d rows wrong but %0d reported", bad_rows, late); end
      $display("%0d lines late, %0d rows wrong", late, bad_rows);
    end
    if (pixels < longint'(frames) * 1280 * 1024) begin errors++; $display("%0d pixels compared", pixels); end
    $display("%s vid225 seed %0d: %0d pixels, %0d errors", errors == 0 ? "PASS" : "FAIL", seed, pixels, errors);
    $finish;
  end
  initial #900ms begin $display("FAIL vid225: time over"); $finish; end
endmodule
