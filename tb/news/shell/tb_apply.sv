// Apply and reset: for every status bit, from three starting settings, a
// change while the machine runs must turn menumask 15 on exactly when the
// next reset changes something the machine takes at reset (the boards, the
// memory bank, the 68030's speed, SW1); changing it back, or the reset,
// turns it off again. A bit in RESET_MASK must change something from at
// least one start.
`default_nettype none
`timescale 1ns/1ps
module tb_apply;
  logic clk = 1'b0;
  always #10 clk = !clk;

  wire        clk_vid, ce_pix, vga_hs, vga_vs, vga_de;
  wire  [7:0] vga_r, vga_g, vga_b;
  wire [12:0] arx, ary;
  emu dut (
    .CLK_50M(clk), .RESET(1'b0), .HDMI_WIDTH(12'd1920), .HDMI_HEIGHT(12'd1080),
    .CLK_VIDEO(clk_vid), .CE_PIXEL(ce_pix), .VIDEO_ARX(arx), .VIDEO_ARY(ary),
    .VGA_R(vga_r), .VGA_G(vga_g), .VGA_B(vga_b), .VGA_HS(vga_hs), .VGA_VS(vga_vs), .VGA_DE(vga_de)
  );

  int errs = 0;
  logic [63:0] seen = '0;   // bits that changed what a reset takes

  // what the machine takes at reset
  function automatic logic [31:0] taken();
    return {dut.u_top.bank, dut.u_top.one_c, dut.u_top.c251, dut.u_top.two, dut.u_top.three,
            dut.u_top.dual != 2'd0, dut.u_top.iop25, dut.sw1, dut.fit};
  endfunction

  wire pend = dut.hps_io.status_menumask[15];

  task automatic machine_reset(logic [127:0] st);
    force dut.status = st;
    force dut.u_top.want_rst = 1'b1;
    repeat (50) @(posedge clk);
    force dut.u_top.want_rst = 1'b0;
    wait (dut.running);
    repeat (20) @(posedge clk);
  endtask

  task automatic from(string what, logic [127:0] base);
    logic [31:0] t0, t1;
    logic p;
    machine_reset(base);
    t0 = taken();
    if (pend) begin errs++; $display("FAILED %s: marker after reset", what); end
    for (int b = 1; b < 64; b++) begin
      force dut.status = base ^ (128'd1 << b);
      repeat (20) @(posedge clk);
      p = pend;
      // changed back: no marker
      force dut.status = base;
      repeat (20) @(posedge clk);
      if (pend) begin errs++; $display("FAILED %s, bit %0d: marker after changing back", what, b); end
      machine_reset(base ^ (128'd1 << b));
      t1 = taken();
      if (pend) begin errs++; $display("FAILED %s, bit %0d: marker after the reset", what, b); end
      if (t1 != t0) seen[b] = 1'b1;
      if (t1 != t0 && !p) begin
        errs++; $display("FAILED %s, bit %0d: taken at reset (%h -> %h), no marker", what, b, t0, t1);
      end
      if (p && t1 == t0) $display("  %s, bit %0d: marker, nothing taken from this start", what, b);
      machine_reset(base);
      if (taken() != t0) begin errs++; $display("FAILED %s, bit %0d: start not restored", what, b); end
    end
  endtask

  initial begin
    force dut.u_top.big  = 1'b1;
    force dut.u_top.huge = 1'b1;
    repeat (2000) @(posedge clk);
    from("all zero", 128'd0);
    from("NWB-225A + NWB-251", 128'd5 << 40);
    from("all three, NWB-251 on HDMI", 128'd6 << 40 | 128'd2 << 21);
    from("NWB-512 + NWB-251, VGA NWB-512", 128'd4 << 40 | 128'd1 << 43);
    for (int b = 0; b < 64; b++)
      if (dut.RESET_MASK[b] && !seen[b]) begin
        errs++; $display("FAILED RESET_MASK bit %0d changes nothing a reset takes", b);
      end
    if (errs == 0) $display("PASS tb_apply"); else $display("FAIL tb_apply: %0d errors", errs);
    $finish;
  end
endmodule
