// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// Sets pll_vid for the display board: 86.748 MHz for the NWB-225A, as it
// comes up, 70.7 MHz for the NWB-512, or 108 MHz for VESA 1280x1024. All
// keep M = 19, N = 1 and the loop settings; C and the fraction K change.
// Runs on the 50 MHz clock.
//
// clk_pix is the PLL's output itself, as CLK_VIDEO must be. pix_en holds
// the pixel clock's logic from before the first write until the PLL has been
// locked for 2 ** LOCK clocks, and for 8 clocks more, so that its
// synchronisers are past any short pulse of the PLL being set. While held,
// pix_en and what it holds keep their inputs steady: a short pulse leaves
// them as they are.
//
//   color --> want, settled --> run ==> clk_pix: p_go, 8 clocks --> pix_en
//                                 ^                                  |
//                                 +-- held <=========================+     ==> news_sync
`default_nettype none

module news_pixclk #(
  parameter int SETTLE = 10,       // a choice counts after 2 ** SETTLE clocks: 20 us
  parameter int LOCK   = 14        // the PLL counts as settled after 2 ** LOCK clocks locked: 330 us
) (
  input  logic        clk50,
  input  logic        color,      // 1: NWB-225A; a level from another clock
  input  logic        fast,        // 1: 108 MHz, before color; the same
  input  logic        clk_pix,     // pll_vid's output
  input  logic        pll_locked,  // pll_vid's
  output logic        pix_en,      // clk_pix: the pixel logic runs
  output logic        ready,       // clk50: the PLL is set as color asks, and running
  input  logic        cfg_wait,    // pll_cfg's management port
  output logic        cfg_write,
  output logic [5:0]  cfg_addr,
  output logic [31:0] cfg_data
);

  // want and now: 0 70.7 MHz, 1 86.748, 2 108
  logic [1:0] want, pick;
  logic ena_b, lk;
  news_sync u_want (.clk(clk50),   .d(color),     .q(want[0]));
  news_sync u_fast (.clk(clk50),   .d(fast),       .q(want[1]));
  news_sync u_lock (.clk(clk50),   .d(pll_locked), .q(lk));
  news_sync u_ena  (.clk(clk50),   .d(pix_en),     .q(ena_b));

  // G_LOCK: held, waiting for the PLL; G_RUN: running; G_STOP: holding;
  // G_CFG: held, the writes.
  typedef enum logic [1:0] {G_LOCK, G_RUN, G_STOP, G_CFG} gst_e;

  // Justification: (reg-a) the setting in the PLL, the hold's state, the
  // step, and one write held until it is taken. A write fills the odd steps.
  gst_e       gst = G_LOCK;
  logic [1:0] want_q = 2'd1, now = 2'd1;
  logic       run = 1'b0;
  logic [3:0] step = 4'd0;
  logic [SETTLE-1:0] same = '0;
  logic [LOCK-1:0]   held = '0;
  logic       change, go, done;
  initial {cfg_write, cfg_addr, cfg_data} = '0;

  assign pick = want[1] ? 2'd2 : {1'b0, want[0]};
  always_ff @(posedge clk50) want_q <= pick;
  always_ff @(posedge clk50) begin
    if (pick != want_q) same <= '0;
    else if (!(&same))  same <= same + 1'b1;
  end
  always_ff @(posedge clk50) begin
    if (gst != G_LOCK || !lk) held <= '0;
    else if (!(&held))        held <= held + 1'b1;
  end

  assign change = &same && want_q != now;
  assign go     = !cfg_wait && ((gst == G_STOP && !ena_b) || (gst == G_LOCK && &held && change));
  assign done   = !cfg_wait && gst == G_CFG && step == 4'd0;   // the start write is taken

  always_ff @(posedge clk50) begin
    unique case (gst)
      G_LOCK:  if (go) gst <= G_CFG; else if (&held) gst <= G_RUN;
      G_RUN:   if (change) gst <= G_STOP;
      G_STOP:  if (go) gst <= G_CFG;
      G_CFG:   if (done) gst <= G_LOCK;
      default: gst <= G_LOCK;
    endcase
  end
  always_ff @(posedge clk50) run <= (gst == G_LOCK && &held && !change) || (gst == G_RUN && !change);
  always_ff @(posedge clk50) if (go) now <= want_q;
  // Justification: (reg-c) one register before the crossing.
  initial ready = 1'b0;
  always_ff @(posedge clk50) ready <= run && &same && want_q == now;

  always_ff @(posedge clk50) begin
    if (!cfg_wait) begin
      cfg_write <= step[0];
      if (step != 4'd0 || go) step <= step + 4'd1;
      unique case (step)
        4'd1:    {cfg_addr, cfg_data} <= {6'd0, 32'd0};                                  // wait for the end
        4'd3:    {cfg_addr, cfg_data} <= {6'd4, 32'h00020A09};                           // M 19
        4'd5:    {cfg_addr, cfg_data} <= {6'd3, 32'h00010000};                           // N 1
        4'd7:    {cfg_addr, cfg_data} <= {6'd5, now[1] ? 32'h00020504 : now[0] ? 32'h00020605 : 32'h00000707};  // C 9, 11, 14
        4'd9:    {cfg_addr, cfg_data} <= {6'd9, 32'd2};                                  // charge pump
        4'd11:   {cfg_addr, cfg_data} <= {6'd8, 32'd7};                                  // bandwidth
        4'd13:   {cfg_addr, cfg_data} <= {6'd7, now[1] ? 32'h70A3D70A : now[0] ? 32'h15A75B3C : 32'hCBC6A7F0};  // K 0.44, 0.0846, 0.796
        4'd15:   {cfg_addr, cfg_data} <= {6'd2, 32'd0};                                  // start
        default: ;
      endcase
    end
  end

  // ------------------------------------------------------------ the hold
  // run crosses as a level; pix_en goes back the same way.
  // Justification: (reg-a) the clocks since run came; (reg-c) the enable,
  // one register before the crossing back.
  logic       p_go;
  logic [2:0] p_n = '0;
  initial pix_en = 1'b0;
  news_sync u_run (.clk(clk_pix), .d(run), .q(p_go));
  always_ff @(posedge clk_pix) begin
    if (!p_go)        p_n <= '0;
    else if (!(&p_n)) p_n <= p_n + 3'd1;
    pix_en <= p_go && &p_n;
  end

endmodule

`default_nettype wire
