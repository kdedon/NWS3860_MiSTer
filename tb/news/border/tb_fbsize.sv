// news_fbsize: sizes on HDMI of a board, against sums
// worked out by hand.
`default_nettype none
module tb_fbsize;
  logic clk = 0;
  always #1 clk = !clk;
  logic [1:0] kind, border;
  logic integer_s, vesa = 1'b0;
  logic [11:0] hdmi_w, hdmi_h, w, h;
  logic abs;
  news_fbsize dut (.*);
  int errs = 0;
  task automatic t(int k, int b, int i, int hw, int hh, int ea, int ew, int eh);
    kind = 2'(k); border = 2'(b); integer_s = i[0]; hdmi_w = 12'(hw); hdmi_h = 12'(hh);
    repeat (400) @(posedge clk);
    if (abs != ea[0] || (ea != 0 && (w != 12'(ew) || h != 12'(eh)))) begin
      errs++; $display("  kind %0d border %0d integer %0d on %0dx%0d: %0d %0dx%0d, expected %0d %0dx%0d", k, b, i, hw, hh, abs, w, h, ea, ew, eh);
    end
    // never larger than the display
    if (abs && (w > 12'(hw) || h > 12'(hh))) begin
      errs++; $display("  kind %0d border %0d on %0dx%0d: %0dx%0d, larger than the display", k, b, hw, hh, w, h);
    end
  endtask
  // Extended, whatever the scale: the picture at the factor, or Normal
  task automatic e(int k, int v, int hw, int hh, int ew, int eh);
    vesa = v[0];
    t(k, 2, 0, hw, hh, 1, ew, eh);
    t(k, 3, 1, hw, hh, 1, ew, eh);
    vesa = 1'b0;
  endtask
  initial begin
    // windows (news_border_pkg): 1010x1063, 1328x1053, 1328x1053; VESA 1576x1063
    t(1, 0, 1, 1920, 1080, 1, 816, 1024);
    t(1, 1, 1, 1920, 1080, 1, 816, 1024);
    t(1, 0, 0, 1920, 1080, 0, 0, 0);
    t(1, 1, 0, 1920, 1080, 1, 1080 * 816 / 1063, 1080 * 1024 / 1063);
    t(2, 0, 1, 1920, 1080, 1, 1024, 816);
    t(2, 1, 0, 1920, 1080, 1, 1080 * 1024 / 1053, 1080 * 816 / 1053);
    t(3, 1, 0, 1920, 1080, 1, 1080 * 1280 / 1053, 1080 * 1024 / 1053);
    t(3, 1, 1, 1920, 1080, 1, 1280, 1024);
    t(3, 1, 1, 1280, 1024, 1, 1024 * 1280 / 1053, 1024 * 1024 / 1053);
    t(1, 0, 1, 3840, 2160, 1, 1632, 2048);
    t(2, 1, 1, 3840, 2160, 1, 2048, 1632);
    // the window's width decides the whole times on a narrow display
    t(1, 1, 1, 1000, 1080, 1, 1080 * 816 / 1063, 1080 * 1024 / 1063);
    t(1, 1, 1, 1010, 1080, 1, 816, 1024);
    t(3, 1, 1, 1320, 1080, 1, 1080 * 1280 / 1053, 1080 * 1024 / 1053);
    t(3, 1, 1, 1328, 1080, 1, 1280, 1024);
    t(0, 1, 1, 1920, 1080, 0, 0, 0);
    t(0, 2, 1, 1920, 1080, 0, 0, 0);
    // VESA: On is the VESA raster's window
    vesa = 1'b1;
    t(1, 1, 0, 1920, 1080, 1, 1080 * 816 / 1063, 1080 * 1024 / 1063);
    t(1, 1, 1, 1920, 1080, 1, 816, 1024);
    t(1, 1, 1, 1570, 1080, 1, 1080 * 816 / 1063, 1080 * 1024 / 1063);
    t(2, 1, 0, 1920, 1080, 1, 1080 * 1024 / 1063, 1080 * 816 / 1063);
    t(2, 1, 1, 1576, 1080, 1, 1024, 816);
    t(3, 1, 0, 1920, 1080, 1, 1080 * 1280 / 1053, 1080 * 1024 / 1053);
    vesa = 1'b0;
    // Extended: the picture at 2, 3/2, 5/4 or 1, the most at which it fits,
    // on 720p, 1080p, 1200p, 1440p, 1600p and 2160p; VESA alike
    e(1, 0, 1280,  720,  552,  693);   // none: Normal
    e(1, 0, 1920, 1080,  816, 1024);   // x1
    e(1, 0, 1920, 1200,  816, 1024);   // x1
    e(1, 0, 2560, 1440, 1020, 1280);   // x5/4
    e(1, 0, 2560, 1600, 1224, 1536);   // x3/2
    e(1, 0, 3840, 2160, 1632, 2048);   // x2
    e(2, 0, 1280,  720,  700,  557);   // none: Normal
    e(2, 0, 1920, 1080, 1280, 1020);   // x5/4
    e(2, 0, 1920, 1200, 1280, 1020);   // x5/4
    e(2, 0, 2560, 1440, 1536, 1224);   // x3/2
    e(2, 0, 2560, 1600, 1536, 1224);   // x3/2
    e(2, 0, 3840, 2160, 2048, 1632);   // x2
    e(3, 0, 1280,  720,  875,  700);   // none: Normal
    e(3, 0, 1920, 1080, 1280, 1024);   // x1
    e(3, 0, 1920, 1200, 1280, 1024);   // x1
    e(3, 0, 2560, 1440, 1600, 1280);   // x5/4
    e(3, 0, 2560, 1600, 1920, 1536);   // x3/2
    e(3, 0, 3840, 2160, 2560, 2048);   // x2
    e(1, 1, 1280,  720,  552,  693);   // none: Normal
    e(1, 1, 1920, 1080,  816, 1024);   // x1
    e(1, 1, 1920, 1200,  816, 1024);   // x1
    e(1, 1, 2560, 1440, 1020, 1280);   // x5/4
    e(1, 1, 2560, 1600, 1224, 1536);   // x3/2
    e(1, 1, 3840, 2160, 1632, 2048);   // x2
    e(2, 1, 1280,  720,  693,  552);   // none: Normal
    e(2, 1, 1920, 1080, 1280, 1020);   // x5/4
    e(2, 1, 1920, 1200, 1280, 1020);   // x5/4
    e(2, 1, 2560, 1440, 1536, 1224);   // x3/2
    e(2, 1, 2560, 1600, 1536, 1224);   // x3/2
    e(2, 1, 3840, 2160, 2048, 1632);   // x2
    if (errs == 0) $display("PASS tb_fbsize"); else $display("FAIL tb_fbsize: %0d errors", errs);
    $finish;
  end
endmodule
