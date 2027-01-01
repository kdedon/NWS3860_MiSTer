// Boards, HDMI shows and VGA shows: for every value of each, with and
// without direct_video, the boards the machine takes at reset, the board on
// HDMI and on VGA, SW1's console and the OSD's greying, against a table of
// what the menu promises. The machine's side is read from n38_top's
// registers and the frame buffer the scaler gets.
`default_nettype none
`timescale 1ns/1ps
module tb_boards;
  logic clk = 1'b0;
  always #10 clk = !clk;
  logic vbl = 1'b0;
  always begin repeat (1000) @(posedge clk); vbl = !vbl; end

  wire        clk_vid, ce_pix, vga_hs, vga_vs, vga_de;
  wire  [7:0] vga_r, vga_g, vga_b;
  wire [12:0] arx, ary;
  emu dut (
    .CLK_50M(clk), .RESET(1'b0), .HDMI_WIDTH(12'd1920), .HDMI_HEIGHT(12'd1080), .FB_VBL(vbl),
    .CLK_VIDEO(clk_vid), .CE_PIXEL(ce_pix), .VIDEO_ARX(arx), .VIDEO_ARY(ary),
    .VGA_R(vga_r), .VGA_G(vga_g), .VGA_B(vga_b), .VGA_HS(vga_hs), .VGA_VS(vga_vs), .VGA_DE(vga_de)
  );

  // boards: M NWB-512, A NWB-225A, B NWB-251, W both color boards side by side
  typedef enum int {M, A, B, W, AUTO, NONE} brd_e;
  int errs = 0, checks = 0;

  // the menu: Boards, then per set the HDMI and VGA lists
  function automatic void lists(int s, output brd_e fit[$], output brd_e hl[$], output brd_e vl[$]);
    case (s)
      1: begin fit = '{A};       hl = '{A};          vl = '{}; end
      2: begin fit = '{B};       hl = '{B};          vl = '{}; end
      3: begin fit = '{M, A};    hl = '{M, A};       vl = '{AUTO, M, A}; end
      4: begin fit = '{M, B};    hl = '{M, B};       vl = '{AUTO, M, B}; end
      5: begin fit = '{A, B};    hl = '{A, B, W};    vl = '{AUTO, A, B}; end
      6: begin fit = '{M, A, B}; hl = '{M, A, B, W}; vl = '{}; end
      default: begin fit = '{M}; hl = '{M};          vl = '{}; end   // 0, and 7 as 0
    endcase
  endfunction

  function automatic bit has(brd_e l[$], brd_e b);
    foreach (l[i]) if (l[i] == b) return 1'b1;
    return 1'b0;
  endfunction

  function automatic bit same_l(brd_e a[$], brd_e b[$]);
    if (a.size() != b.size()) return 1'b0;
    foreach (a[i]) if (a[i] != b[i]) return 1'b0;
    return 1'b1;
  endfunction

  // what the machine took and shows, from n38_top
  function automatic void machine(output brd_e fit[$], output brd_e vid, output brd_e fb);
    brd_e c = dut.u_top.c251 ? B : A;
    fb = NONE;
    if (dut.u_top.three) begin
      fit = '{M, A, B}; vid = M; fb = dut.u_top.wide_w ? W : dut.u_top.hdmi_b ? B : A;
    end else if (dut.u_top.two) begin
      fit = '{A, B}; vid = dut.u_top.hdmi_b ? A : B; fb = dut.u_top.wide_w ? W : dut.u_top.hdmi_b ? B : A;
    end else if (dut.u_top.dual != 2'd0) begin
      fit = '{M, c}; vid = dut.u_top.hdmi_w ? M : c; fb = dut.u_top.hdmi_w ? c : M;
    end else begin
      vid = dut.u_top.one_c ? c : M; fit = '{vid};
    end
  endfunction

  task automatic boards_reset(int s);
    force dut.status = 128'(s) << 40 | 128'd1;
    force dut.u_top.want_rst = 1'b1;
    repeat (5000) @(posedge clk);
    force dut.status = 128'(s) << 40;
    force dut.u_top.want_rst = 1'b0;
    wait (dut.running);
    repeat (100) @(posedge clk);
  endtask

  function automatic string nm(brd_e b);
    return b == M ? "NWB-512" : b == A ? "NWB-225A" : b == B ? "NWB-251" : b == W ? "side by side" : "none";
  endfunction

  task automatic one(int s, int h, int v, bit dv);
    brd_e fit[$], hl[$], vl[$], mfit[$], hdmi, vga, vid, fb, shown;
    logic [15:0] mm;
    bit g_border, g_vt, g_rot;
    lists(s, fit, hl, vl);
    force dut.status = 128'(s) << 40 | 128'(h) << 21 | 128'(v) << 43;
    force dut.direct_video = dv;
    repeat (3000) @(posedge clk);
    // the table
    hdmi = h < hl.size() ? hl[h] : hl[0];
    if (vl.size() == 0) vga = fit.size() == 1 ? fit[0] : M;
    else begin
      vga = v < vl.size() ? vl[v] : AUTO;
      if (vga == AUTO) vga = hdmi == W ? B : has(fit, M) && hdmi != M ? M : has(fit, A) && hdmi != A ? A : B;
    end
    if (dv) begin
      vga = s == 6 ? M : hdmi == W ? A : hdmi;
      hdmi = vga;
    end
    g_border = hdmi == W;
    g_vt     = vga != M;
    g_rot    = hdmi != M && vga != M;
    // the machine
    machine(mfit, vid, fb);
    shown = dv || !dut.FB_EN ? vid : fb;
    mm = dut.hps_io.status_menumask;
    checks++;
    if (!same_l(mfit, fit) || shown != hdmi || vid != vga || dut.FB_EN && ((dut.FB_WIDTH == 12'd2560) != (fb == W)) ||
        mm[2] != g_border || mm[3] != g_vt || mm[4] != g_rot ||
        mm[8:5] != {s != 6, s != 5, s != 4, s != 3}) begin
      errs++;
      $display("FAILED Boards %0d, HDMI shows %0d, VGA shows %0d, direct video %0d: HDMI %s (want %s), VGA %s (want %s), %0d boards (want %0d), greyed border %0d vga timing %0d rotate %0d (want %0d %0d %0d), rows %b",
               s, h, v, dv, nm(shown), nm(hdmi), nm(vid), nm(vga), mfit.size(), fit.size(), mm[2], mm[3], mm[4],
               g_border, g_vt, g_rot, mm[8:5]);
    end
  endtask

  initial begin
    repeat (2000) @(posedge clk);
    for (int s = 0; s < 8; s++) begin
      brd_e fit[$], hl[$], vl[$];
      int sv = s == 7 ? 0 : s;
      boards_reset(s);
      lists(sv, fit, hl, vl);
      // SW1's console: Autoselect, Display, Serial port
      for (int c = 0; c < 3; c++) begin
        logic [2:0] want;
        force dut.status = 128'(s) << 40 | 128'(c) << 5;
        repeat (100) @(posedge clk);
        want = c == 2 ? 3'd7 : has(fit, M) ? (c == 0 ? 3'd0 : 3'd3) : has(fit, A) ? 3'd6 : 3'd7;
        checks++;
        if (dut.sw1[2:0] != want) begin
          errs++; $display("FAILED Boards %0d, console %0d: SW1 %0d, want %0d", s, c, dut.sw1[2:0], want);
        end
      end
      for (int h = 0; h < 4; h++)
        for (int v = 0; v < 4; v++)
          for (int dv = 0; dv < 2; dv++)
            one(s, h, v, dv[0]);
      // a new Boards waits for the reset
      force dut.status = 128'((s + 1) % 7) << 40;
      repeat (3000) @(posedge clk);
      begin
        brd_e mfit[$], vid, fb;
        machine(mfit, vid, fb);
        checks++;
        if (!same_l(mfit, fit) || !dut.hps_io.status_menumask[15]) begin
          errs++; $display("FAILED Boards %0d: changed while running, taken at once or no Apply and reset", s);
        end
      end
    end
    if (checks != 8 * (3 + 32 + 1)) begin errs++; $display("FAILED %0d checks", checks); end
    if (errs == 0) $display("PASS tb_boards: %0d checks", checks);
    else           $display("FAIL tb_boards: %0d of %0d checks", errs, checks);
    $finish;
  end
endmodule
