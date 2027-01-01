// The emu's video output against Border and Scale: on every pixel VGA_* is
// the board's own signal, so analog is the same whatever the Border, while
// HDMI gets the border as the size the scaler draws at. VGA timing VESA
// sets the pixel clock to 108 MHz while the NWB-512 is on analog, and the
// border's window to the VESA raster's; greyed while the NWB-225A is.
`default_nettype none
`timescale 1ns/1ps
module tb_vout;
  logic clk = 1'b0;
  always #10 clk = !clk;

  wire        clk_vid, ce_pix, vga_hs, vga_vs, vga_de;
  wire  [7:0] vga_r, vga_g, vga_b;
  wire [12:0] arx, ary;
  logic [11:0] hw = 12'd1920;
  emu dut (
    .CLK_50M(clk), .RESET(1'b0), .HDMI_WIDTH(hw), .HDMI_HEIGHT(12'd1080),
    .CLK_VIDEO(clk_vid), .CE_PIXEL(ce_pix), .VIDEO_ARX(arx), .VIDEO_ARY(ary),
    .VGA_R(vga_r), .VGA_G(vga_g), .VGA_B(vga_b), .VGA_HS(vga_hs), .VGA_VS(vga_vs), .VGA_DE(vga_de)
  );

  int errs = 0, bad = 0, n = 0;
  logic [63:0] hash;
  logic        cap = 1'b0;
  // every pixel of a frame: the output against the board's, and a hash of it
  always @(posedge clk_vid) if (ce_pix && cap) begin
    n++;
    hash = {hash[62:0], hash[63]} ^ 64'({vga_r, vga_g, vga_b, vga_hs, vga_vs, vga_de}) * 64'h9E3779B97F4A7C15;
    if ({vga_r, vga_g, vga_b, vga_hs, vga_vs, vga_de} !=
        {dut.vid_r, dut.vid_g, dut.vid_b, dut.hs, dut.vs, dut.de}) bad++;
  end

  task automatic frame;
    @(posedge vga_vs);
    @(posedge clk_vid);
    hash = '0; n = 0; bad = 0; cap = 1'b1;
    @(posedge vga_vs);
    @(posedge clk_vid);
    cap = 1'b0;
  endtask

  // the PLL's divider C and fraction K as last written
  logic [31:0] pll_c = '0, pll_k = '0;
  always @(posedge clk) if (dut.cfg_write && !dut.cfg_wait) begin
    if (dut.cfg_addr == 6'd5) pll_c <= dut.cfg_data;
    if (dut.cfg_addr == 6'd7) pll_k <= dut.cfg_data;
  end

  logic [63:0] ref_hash;
  bit cur_color = 0;
  task automatic t(string what, int border, int scale, logic [12:0] ex, logic [12:0] ey, int aspect = 0,
                   bit vesa = 0, bit color = 0);
    logic [31:0] wc, wk;
    logic [127:0] st;
    st = 128'(border) << 32 | 128'(scale) << 34 | 128'(aspect) << 10 | 128'(vesa) << 36 | 128'(color) << 40;
    // the board is taken at a reset
    if (color != cur_color) begin
      force dut.status = st | 128'd1;
      repeat (5000) @(posedge clk);
      cur_color = color;
    end
    force dut.status = st;
    repeat (2) @(posedge vga_vs);
    frame();
    if (what == "off") ref_hash = hash;
    $display("  %-28s analog %016x, %0d pixels, %0d unlike the board; HDMI %04x %04x", what, hash, n, bad, arx, ary);
    if (bad != 0 || hash != ref_hash || n != 1106 * 1066) begin
      errs++; $display("FAILED %s: analog not the board's own", what);
    end
    // Border is greyed in the OSD unless the aspect is Original
    if (dut.hps_io.status_menumask[2] != (aspect != 0)) begin
      errs++; $display("FAILED %s: Border greyed %0d", what, dut.hps_io.status_menumask[2]);
    end
    // the pixel clock: 108 MHz for VESA with the NWB-512 on analog
    {wc, wk} = vesa && !color ? {32'h00020504, 32'h70A3D70A} : color ? {32'h00020605, 32'h15A75B3C}
                               : {32'h00000707, 32'hCBC6A7F0};
    if ({pll_c, pll_k} != {wc, wk}) begin
      errs++; $display("FAILED %s: PLL C %h K %h, expected %h %h", what, pll_c, pll_k, wc, wk);
    end
    // VGA timing is greyed while the NWB-225A is on analog
    if (dut.hps_io.status_menumask[3] != color) begin
      errs++; $display("FAILED %s: VGA timing greyed %0d", what, dut.hps_io.status_menumask[3]);
    end
    // Mono rotate is greyed with the NWB-225A alone
    if (dut.hps_io.status_menumask[4] != color) begin
      errs++; $display("FAILED %s: Mono rotate greyed %0d", what, dut.hps_io.status_menumask[4]);
    end
    if (aspect == 0 && (arx != ex || ary != ey)) begin
      errs++; $display("FAILED %s: HDMI size %04x %04x, expected %04x %04x", what, arx, ary, ex, ey);
    end
  endtask

  // Two boards: fitted at a reset, the board on HDMI changed live; a new
  // Boards waits for the reset. With direct_video HDMI shows VGA_*, so the
  // board named for HDMI is on the video output, the other in DDR3. Mono
  // rotate is greyed while the NWB-512 is shown nowhere.
  task automatic b(string what, int boards, int hdmi, bit dv, bit rst, logic [1:0] want_fb, bit want_m4);
    logic [127:0] st;
    st = 128'(boards) << 40 | 128'(hdmi) << 21;
    force dut.direct_video = dv;
    // the machine runs between resets, as it does with a ROM
    if (rst) begin
      force dut.status = st | 128'd1;
      force dut.u_top.want_rst = 1'b1;
      repeat (5000) @(posedge clk);
    end
    force dut.status = st;
    force dut.u_top.want_rst = 1'b0;
    repeat (2000) @(posedge clk);
    $display("  %-28s scaler shows %0d, Mono rotate greyed %0d", what, dut.fb_mode, dut.hps_io.status_menumask[4]);
    if (dut.fb_mode != want_fb) begin
      errs++; $display("FAILED %s: the scaler shows %0d, not %0d", what, dut.fb_mode, want_fb);
    end
    if (dut.hps_io.status_menumask[4] != want_m4) begin
      errs++; $display("FAILED %s: Mono rotate greyed %0d", what, dut.hps_io.status_menumask[4]);
    end
  endtask

  initial begin
    // Normal scale: border off is the ratio, on (porches, 1063 lines) and
    // extended: the picture at 1x, the most that fits 1080 lines; V-Integer
    // with a border: 1:1
    t("off",                  0, 0, 13'd51, 13'd64);
    t("on",                   1, 0, {1'b1, 12'(1080 * 816 / 1063)}, {1'b1, 12'(1080 * 1024 / 1063)});
    t("extended",             2, 0, {1'b1, 12'd816}, {1'b1, 12'd1024});
    t("on, V-Integer",        1, 1, {1'b1, 12'd816}, {1'b1, 12'd1024});
    t("extended, V-Integer",  3, 1, {1'b1, 12'd816}, {1'b1, 12'd1024});
    t("on, Full Screen",      1, 0, 13'd0, 13'd0, 1);
    // VESA: the window 1576 x 1063; on a display 1570 wide it does not fit once
    t("VESA, off",            0, 0, 13'd51, 13'd64, 0, 1);
    t("VESA, on",             1, 0, {1'b1, 12'(1080 * 816 / 1063)}, {1'b1, 12'(1080 * 1024 / 1063)}, 0, 1);
    hw = 12'd1570;
    t("on, V-Integer, 1570",  1, 1, {1'b1, 12'd816}, {1'b1, 12'd1024});
    t("VESA, on, V-Int, 1570", 1, 1, {1'b1, 12'(1080 * 816 / 1063)}, {1'b1, 12'(1080 * 1024 / 1063)}, 0, 1);
    hw = 12'd1920;
    t("VESA, NWB-225A analog", 0, 0, 13'd5, 13'd4, 0, 1, 1);
    t("NWB-225A analog",      0, 0, 13'd5, 13'd4, 0, 0, 1);
    t("off again",            0, 0, 13'd51, 13'd64);
    b("Color on HDMI",               3, 1, 0, 1, 2'd2, 0);
    b("the same, direct video",      3, 1, 1, 0, 2'd1, 1);
    b("Mono on HDMI, direct video",  3, 0, 1, 0, 2'd2, 0);
    b("Mono on HDMI",                3, 0, 0, 0, 2'd1, 0);
    b("Color on HDMI again",         3, 1, 0, 0, 2'd2, 0);
    b("NWB-225A while both run",     1, 1, 0, 0, 2'd2, 0);
    b("NWB-225A at a reset",         1, 1, 0, 1, 2'd0, 1);
    b("both before a reset",         3, 0, 0, 0, 2'd0, 1);
    b("both at a reset",             3, 0, 0, 1, 2'd1, 0);
    if (errs == 0) $display("PASS tb_vout"); else $display("FAIL tb_vout: %0d errors", errs);
    $finish;
  end
endmodule
