// Every rate of the machine that is made from the core clock, measured in
// real time on n38_top with n38_core and compared with its nominal value.
// The clock has the frequency that rtl/pll/pll_0002.v asks for (MHZ).
`timescale 1ns/1ps
`default_nettype none
`define U u_top
`define C u_top.u_core
module tb_rates;
  parameter real MHZ = 0.0;
  localparam real T = 1000.0 / MHZ;
  logic clk = 1'b0, clk_pix = 1'b0;
  always #(T / 2.0) clk = ~clk;
  always #(1000.0 / 70.7 / 2.0) clk_pix = ~clk_pix;

  logic pll_locked = 1'b0, reset = 1'b0, ld_rom = 1'b0, ld_wr = 1'b0, ld_wait, rom_ok, running;
  logic [1:0] ld_file = 2'd0;
  logic [2:0]  speed = 3'd0;
  logic        iop25 = 1'b0;
  logic [26:0] ld_addr = '0;
  logic [7:0]  ld_data = '0;
  wire         s_clk, s_cke, s_dqml, s_dqmh, s_ncs, s_nras, s_ncas, s_nwe;
  wire  [12:0] s_a;
  wire  [1:0]  s_ba;
  tri   [15:0] s_dq;
  n38_top u_top (
    .clk, .clk_pix, .pix_en(1'b1), .pll_locked, .reset, .cfg_speed(speed), .cfg_sw1(8'hFF), .mem_fits(), .cfg_mem(2'd0), .cfg_iop25(iop25), .cfg_net(3'd0),
    .cfg_color(1'b0), .color(), .cfg_dual(2'd0), .fb_vbl(1'b0), .pix_ok(1'b1), .cfg_rot(2'd0), .cfg_vesa(1'b0), .fb_mode(), .rot(), .fbp_wr(), .fbp_a(), .fbp_d(), .ddr_busy(1'b0), .ddr_dout(64'd0), .ddr_dout_ready(1'b0), .ddr_rd(), .ddr_we(),
    .ddr_addr(), .ddr_burstcnt(), .ddr_din(), .ddr_be(),
    .sdram_sz(16'h8001), .ld_rom, .ld_file, .ld_wr, .ld_addr, .ld_data, .ld_wait,
    .img_mounted(4'd0), .img_readonly(1'b0), .img_size(64'd0), .sd_lba(), .sd_blk_cnt(), .sd_rd(), .sd_wr(),
    .sd_ack(4'd0), .sd_buff_addr(14'd0), .sd_buff_dout(8'd0), .sd_buff_wr(1'b0), .sd_buff_din(),
    .rtc(65'd0), .ps2_key(11'd0), .ps2_mouse(25'd0),
    .uart_rxd(1'b1), .uart_cts_n(1'b0), .uart_txd(), .uart_rts_n(),
    .ce_pix(), .vid_hs(), .vid_vs(), .vid_de(), .vid_r(), .vid_g(), .vid_b(), .leds(), .aud_l(), .aud_r(), .rom_ok, .running,
    .sdram_clk(s_clk), .sdram_cke(s_cke), .sdram_a(s_a), .sdram_ba(s_ba), .sdram_dq(s_dq), .sdram_dqml(s_dqml),
    .sdram_dqmh(s_dqmh), .sdram_ncs(s_ncs), .sdram_nras(s_nras), .sdram_ncas(s_ncas), .sdram_nwe(s_nwe)
  );
  assign s_dq = 'Z;

  // events, sampled between the edges
  localparam int N = 9;
  wire  [N-1:0] ev = {`C.u_fdc.us, `C.u_sound.b_left != 8'd0 && `C.u_sound.b_div == '0, `C.u_sound.tick, `C.u_rtc.t128,
                      `C.tick100, `C.pclk_lo, `C.pclk, `C.u_iop.ce, `U.ce};
  real  first [N], last [N];
  int   n [N];
  always @(negedge clk) for (int i = 0; i < N; i++) if (ev[i]) begin
    if (n[i] == 0) first[i] = $realtime;
    last[i] = $realtime; n[i]++;
  end
  int bad = 0, done = 0;
  task automatic judge(input string what, input real got, input real want, input real tol);
    bit ok;
    ok = got > want * (1.0 - tol) && got < want * (1.0 + tol);
    $display("%s %-28s %14.4f nominal %14.4f  %0.1f ppm", ok ? "  ok  " : "FAILED", what, got, want, (got / want - 1.0) * 1.0e6);
    done++; if (!ok) bad++;
  endtask
  // events of one kind over a time, in Hz
  task automatic rate(input int i, input string what, input real ns, input real want);
    real hz;
    @(posedge clk); n[i] = 0; #(ns);
    hz = n[i] < 2 ? 0.0 : real'(n[i] - 1) * 1.0e9 / (last[i] - first[i]);
    judge(what, hz, want, 3.0 * T / ns);
  endtask

  // the interval between refresh requests while the machine runs
  real ref_at = 0.0, ref_max = 0.0;
  always @(`U.u_sdram.ref_t) begin
    if (running && ref_at != 0.0 && $realtime - ref_at > ref_max) ref_max = $realtime - ref_at;
    ref_at = $realtime;
  end

  task automatic byte_in(input int a);
    while (ld_wait) @(posedge clk);
    ld_addr <= 27'(a); ld_data <= 8'h00; ld_wr <= 1'b1;
    @(posedge clk); ld_wr <= 1'b0; repeat (3) @(posedge clk);
  endtask

  string sp [5] = '{"R3000, 20 MHz", "R3000, 25 MHz", "R3000, 33.3 MHz", "R3000, 40 MHz", "R3000, 50 MHz"};
  real   sv [5] = '{20.0e6, 25.0e6, 100.0e6 / 3.0, 40.0e6, 50.0e6};
  initial begin
    #333 pll_locked = 1'b1;
    repeat (500) @(posedge clk);
    ld_rom <= 1'b1; repeat (20) @(posedge clk);               // the last bytes of boot0.rom and boot1.rom
    byte_in('hFFFF); ld_rom <= 1'b0; repeat (2) @(posedge clk);
    ld_rom <= 1'b1; ld_file <= 2'd1; repeat (20) @(posedge clk);
    byte_in('hFF); ld_rom <= 1'b0;
    wait (running);
    for (int i = 0; i < 5; i++) begin speed <= 3'(i); rate(0, sp[i], 1.0e5, sv[i]); end
    rate(1, "68030, 20 MHz", 1.0e5, 20.0e6);
    iop25 = 1'b1; rate(1, "68030, until the next reset", 1.0e5, 20.0e6);
    reset = 1'b1; #1000.0; reset = 1'b0; @(posedge running);
    rate(1, "68030, 25 MHz", 1.0e5, 25.0e6);
    iop25 = 1'b0; reset = 1'b1; #1000.0; reset = 1'b0; @(posedge running);
    rate(2, "serial clock", 2.0e6, 4915200.0);
    rate(3, "serial clock, falling edge", 2.0e6, 4915200.0);
    rate(8, "floppy microsecond", 1.0e5, 1.0e6);
    force `C.u_sound.mode = 8'h88;
    rate(6, "sound, 8 kHz", 2.0e6, 8000.0);
    force `C.u_sound.mode = 8'h8A;
    rate(6, "sound, 9.45 kHz", 2.0e6, 9450.0);
    force `C.u_sound.mode = 8'h8C;
    rate(6, "sound, 18.9 kHz", 2.0e6, 18900.0);
    force `C.u_sound.mode = 8'h8E;
    rate(6, "sound, 37.8 kHz", 2.0e6, 37800.0);
    release `C.u_sound.mode;
    @(negedge clk); force `C.beep = 1'b1; force `C.beep_len = 8'd1; @(negedge clk); release `C.beep; release `C.beep_len;
    rate(7, "bell, half periods", 3.0e6, 4000.0);
    fork
      rate(4, "100 Hz", 2.1e7, 100.0);
      rate(5, "clock chip, 128 Hz", 1.7e7, 128.0);
    join
    judge("empty slot, us",            T * `C.u_iop_io.BERR_CLK / 1000.0, 20.0, 1.0e-3);
    judge("network chip's poll, ms",   T * `C.u_lance.POLL_CLKS / 1.0e6, 1.6, 1.0e-3);
    judge("network ring's poll, us",   T * `U.u_net.POLL_CYCLES / 1000.0, 20.0, 0.1);
    judge("SCSI phase to REQ, ns",     T * `C.u_disk.D_PHASE, 500.0, 0.02);
    judge("SCSI bus settle, ns",       T * `C.g_scsi[0].u_scsi.T_SETTLE, 400.0, 0.02);
    judge("SCSI bus free, ns",         T * `C.g_scsi[0].u_scsi.T_FREE, 1200.0, 0.02);
    judge("SDRAM power-up, us, over 100", T * (`U.u_sdram.INIT_CYCLES - 128) / 1000.0, 120.0, 0.1);
    judge("refresh interval at most, us", ref_max / 1000.0, 7.1, 0.08);       // 7.81 allowed
    $display("%s %0d rates at %0.3f MHz, %0d wrong", bad == 0 ? "PASS" : "FAIL", done, MHZ, bad);
    $finish;
  end
endmodule
`default_nettype wire
