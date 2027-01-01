// news_rot512 against a reference turn of the frame memory: every longword
// it gives, each line complete before it is shown and never into the slot
// of the line on the screen, hold obeyed, the requests held still. The
// bench turns it on, off and the other way as news_nwb512 does: where the
// vertical blanking starts, after the request under way, the first lines
// made with the last line of the frame taken as shown.
//   +ccw   the other way round      +seed=  stimulus
`timescale 1ns/1ps
`default_nettype none
module tb_rot;
  localparam int W = 816, LP = 1564, VT = 1066;

  logic clk = 0, rst_n = 0, on, ccw;
  always #5 clk = !clk;

  logic [9:0]  rd_line = 0, fs_line, o_line;
  logic [5:0]  fs_lw;
  logic [4:0]  o_x;
  logic        fs_req, fs_ack = 0, mem_last = 0, hold = 0, o_we;
  logic [31:0] mem_rdata = 0, o_data;

  news_rot512 #(.W(W)) dut (.*);

  // frame memory: 1024 lines of 64 longwords, bit 31 leftmost
  logic [31:0] fbm [1024][64];
  int unsigned rs = 1;
  function automatic int unsigned rnd();
    rs ^= rs << 13; rs ^= rs >> 17; rs ^= rs << 5; return rs;
  endfunction
  function automatic int rr(int lo, int hi); return lo + int'(rnd() % unsigned'(hi - lo + 1)); endfunction
  task automatic new_picture();
    for (int y = 0; y < 1024; y++) for (int x = 0; x < 64; x++) fbm[y][x] = rnd();
  endtask

  // what output line l, pixels 32 xo .. 32 xo + 31, should be
  function automatic logic [31:0] want(int l, int xo);
    logic [31:0] w;
    for (int i = 0; i < 32; i++) begin
      int X = 32 * xo + i, sx, sy;
      sx = ccw ? W - 1 - l : l;
      sy = ccw ? X : 1023 - X;
      w[31 - i] = fbm[sy][sx / 32][31 - sx % 32];
    end
    return w;
  endfunction

  // ---------------------------------------------------------------- memory
  int lat_lo = 6, lat_hi = 40, gap = 10, steal = 20;
  int wait_n = -1, left = 0, n_req = 0;
  logic [9:0] h_line; logic [5:0] h_lw; logic pend = 0;
  always @(posedge clk) begin
    fs_ack <= 0; mem_last <= 0; mem_rdata <= rnd();
    if (pend && !(fs_ack && mem_last) && (!fs_req || fs_line != h_line || fs_lw != h_lw))
      $fatal(1, "FAIL request moved");
    if (rst_n && fs_req && !pend) begin
      pend <= 1; h_line <= fs_line; h_lw <= fs_lw; left <= 2; n_req++;
      wait_n <= rr(lat_lo, lat_hi) + (rr(0, 99) < steal ? rr(1, 60) : 0);
    end else if (pend && !(fs_ack && mem_last)) begin
      if (wait_n > 0) wait_n <= wait_n - 1;
      else if (!(left == 1 && rr(0, 99) < gap)) begin
        fs_ack <= 1; mem_last <= left == 1;
        mem_rdata <= fbm[h_line][h_lw + 6'(2 - left)];
        left <= left - 1;
      end
    end else if (fs_ack && mem_last) pend <= 0;
  end

  // ---------------------------------------------------------------- raster
  int hc = 0, vc = 0;
  longint frames = 0;
  logic [9:0] raw;
  assign raw = vc < W ? 10'(vc) : 10'd0;
  always @(posedge clk) begin
    if (hc == LP - 1) begin
      hc <= 0;
      if (vc == VT - 1) begin vc <= 0; frames++; end else vc <= vc + 1;
    end else hc <= hc + 1;
  end

  // ---------------------------------------------------------------- turning, as the board does
  // ask: 0 off, 1 clockwise, 2 the other way; app: as made
  int ask = 0, app = 0, n_sw = 0;
  typedef enum {SW_RUN, SW_DRAIN, SW_SET} sw_e;
  sw_e sw = SW_RUN;
  logic fresh = 0, shown_q = 0, on_q = 0, kick = 0;
  event applied;
  assign on  = app != 0 && sw == SW_RUN;
  assign ccw = app == 2;
  always @(posedge clk) begin
    shown_q <= raw != 0;
    on_q <= on;
    rd_line <= fresh ? 10'(W - 1) : raw;
    if (fresh && raw != 0) fresh <= 0;
    case (sw)
      SW_RUN:   if (shown_q && raw == 0 && ask != app) sw <= SW_DRAIN;
                else if (kick && vc >= W && dut.issue && dut.px[4:0] == 5'd31) begin sw <= SW_DRAIN; kick <= 0; end
      SW_DRAIN: if (!fs_req) begin sw <= SW_SET; app <= ask; fresh <= 1; n_sw++; ->applied; end
      default:  sw <= SW_RUN;
    endcase
  end

  // ---------------------------------------------------------------- hold
  int hold_pct = 0, hold_run = 0, hold_high = 0;
  always @(posedge clk) begin
    if (hold_run > 0) hold_run <= hold_run - 1;
    else begin hold <= hold_pct > 0 && rr(0, 99) < hold_pct; hold_run <= rr(1, 60); end
    hold_high <= hold ? hold_high + 1 : 0;
  end

  // ---------------------------------------------------------------- checks
  logic [31:0] got [W];
  int checking = 0;
  longint words = 0, bad = 0, late = 0, shown = 0;
  int vc_q = -1;
  logic req_q = 0;
  always @(applied) for (int i = 0; i < W; i++) got[i] = '0;
  always @(posedge clk) begin
    req_q <= fs_req;
    if (rst_n && fs_req && !req_q && !on_q) $fatal(1, "FAIL a request while off");
    if (o_we && rst_n) begin
      words++;
      if (!on_q) $fatal(1, "FAIL a longword while off");
      if (o_line >= 10'(W)) $fatal(1, "FAIL line %0d", o_line);
      if (hold_high > 40) $fatal(1, "FAIL a longword while held for %0d clocks", hold_high);
      if (o_line != rd_line && o_line[2:0] == rd_line[2:0])
        $fatal(1, "FAIL line %0d into the slot of line %0d on the screen", o_line, rd_line);
      if (vc < W && o_line == 10'(vc)) late++;
      if (checking > 0 && o_data != want(int'(o_line), int'(o_x))) begin
        bad++;
        if (bad < 5) $display("  line %0d longword %0d: %h, want %h", o_line, o_x, o_data, want(int'(o_line), int'(o_x)));
      end
      got[o_line][o_x] = 1'b1;
    end
    // a line as it starts to be shown: complete, and to be made again
    vc_q <= vc;
    if (vc != vc_q && vc < W && app != 0 && sw == SW_RUN) begin
      if (checking > 0) begin
        shown++;
        if (got[vc] != '1) late++;
      end
      got[vc] = '0;
    end
  end

  task automatic phase(string what, int nframes, bit expect_late);
    longint f, b0, l0, w0, s0;
    f = frames; while (frames < f + 2) @(posedge clk);
    checking = 1; b0 = bad; l0 = late; w0 = words; s0 = shown; f = frames;
    while (frames < f + nframes) @(posedge clk);
    checking = 0;
    if (bad != b0) $fatal(1, "FAIL %s: %0d wrong longwords", what, bad - b0);
    if (expect_late && late == l0) $fatal(1, "FAIL %s: starved, yet no line late", what);
    if (!expect_late && late != l0) $fatal(1, "FAIL %s: %0d lines late", what, late - l0);
    if (!expect_late && words - w0 != longint'(nframes) * W * 32) $fatal(1, "FAIL %s: %0d longwords, want %0d",
                                                                      what, words - w0, nframes * W * 32);
    $display("  %-40s %0d frames, %0d lines shown, %0d late", what, nframes, shown - s0, late - l0);
  endtask

  // Asked for at a random clock of a frame, mid-band or held among them;
  // every line shown from the change on must be right, none late, and the
  // frame after it whole.
  int at_hold = 0, at_band = 0;
  task automatic live(int n);
    int to;
    for (int i = 0; i < n; i++) begin
      longint b0, l0, w0, f;
      int k = rr(0, 2);
      to = (app + 1 + k % 2) % 3;
      if (i == n - 1 || (i % 5 == 4)) to = app == 0 ? 1 + int'(rnd() % 2) : 0;
      hold_pct = 12;
      repeat (rr(1, LP * VT)) @(posedge clk);
      if (i % 3 == 0) while (!hold) @(posedge clk);
      if (i % 3 == 1 && app != 0) while (!dut.f_busy || dut.sy < 10'd100) @(posedge clk);
      if (hold) at_hold++;
      if (dut.f_busy) at_band++;
      ask = to;
      checking = 1; b0 = bad; l0 = late;
      @(applied); #1;
      hold_pct = 0;
      if (app == 0) begin
        repeat (3) @(posedge clk);
        repeat (LP * 20) begin
          @(posedge clk);
          if (fs_req || o_we) $fatal(1, "FAIL works while turned off");
        end
      end else begin
        // the frame the change is in; the next makes line 7 too, which the
        // first lines did not; then whole frames
        f = frames; while (frames < f + 1) @(posedge clk);
        w0 = words; f = frames; while (frames < f + 1) @(posedge clk);
        if (words - w0 != longint'(W + 1) * 32) $fatal(1, "FAIL switch %0d: %0d longwords in the frame after", i, words - w0);
        w0 = words; f = frames; while (frames < f + 1) @(posedge clk);
        if (words - w0 != longint'(W) * 32) $fatal(1, "FAIL switch %0d: %0d longwords in the second frame", i, words - w0);
      end
      checking = 0;
      if (bad != b0) $fatal(1, "FAIL switch %0d to %0d: %0d wrong longwords", i, app, bad - b0);
      if (late != l0) $fatal(1, "FAIL switch %0d to %0d: %0d lines late", i, app, late - l0);
    end
    $display("  %-40s %0d changes, %0d asked while held, %0d mid-band", "changed while running", n, at_hold, at_band);
  endtask

  initial begin
    int unsigned seed = 1;
    void'($value$plusargs("seed=%d", seed));
    rs = seed * 32'h9E3779B9 | 1;
    for (int i = 0; i < W; i++) got[i] = '0;
    new_picture();
    repeat (10) @(posedge clk);
    rst_n = 1;
    repeat (5) @(posedge clk);
    if (fs_req || o_we) $fatal(1, "FAIL works while off");
    ask = $test$plusargs("ccw") ? 2 : 1;
    @(applied); #1;
    phase("6 to 40 clocks an access", 3, 0);
    hold_pct = 12;
    phase("hold now and then", 3, 0);
    hold_pct = 0; new_picture();
    lat_lo = 20; lat_hi = 70; steal = 40;
    phase("new picture, 20 to 130 clocks", 2, 0);
    lat_lo = 600; lat_hi = 600; steal = 0; gap = 0;
    phase("600 clocks an access", 1, 1);
    lat_lo = 6; lat_hi = 40; steal = 20; gap = 10;
    phase("after starvation", 2, 0);
    hold_pct = 100;
    begin longint f, w; f = frames; while (frames < f + 1) @(posedge clk); w = words;
      while (frames < f + 2) @(posedge clk);
      if (words != w) $fatal(1, "FAIL %0d longwords while held", words - w); end
    $display("  held a frame: no longword");
    hold_pct = 0;
    phase("hold let go", 2, 0);
    // stopped and started again the same way round as the last pixel of a
    // longword goes in, in the blanking, where the next frame's first lines
    // are made
    for (int i = 0; i < 10; i++) begin
      longint b0, l0, f;
      checking = 1; b0 = bad; l0 = late;
      kick = 1; @(applied); #1;
      f = frames; while (frames < f + 2) @(posedge clk);
      checking = 0;
      if (bad != b0 || late != l0) $fatal(1, "FAIL stopped mid-longword: %0d wrong, %0d late", bad - b0, late - l0);
    end
    $display("  %-40s %0d times", "stopped as a longword ends", 10);
    live(12);
    lat_lo = 20; lat_hi = 70; steal = 40;
    live(6);
    lat_lo = 6; lat_hi = 40; steal = 20;
    if (at_hold == 0 || at_band == 0) $fatal(1, "FAIL no change asked while held or mid-band");
    ask = 0; @(applied); #1; repeat (100) @(posedge clk);
    if (fs_req || o_we) $fatal(1, "FAIL works while off");
    $display("PASS %0s, %0d accesses, %0d longwords, %0d changes", $test$plusargs("ccw") ? "anticlockwise" : "clockwise",
             n_req, words, n_sw);
    $finish;
  end
endmodule
`default_nettype wire
