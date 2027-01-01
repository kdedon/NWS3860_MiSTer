// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// With the NWB-225A and the NWB-251 fitted: which one the video output shows
// and which one goes to HDMI through the scaler, or both side by side,
// changed while running.
//
// Both boards' pictures are in DDR3 and both run on the one color raster,
// so a change moves no vertical interrupt. The video output takes the other
// frame memory from its next frame (news_fbscan); the scaler takes it in
// HDMI's next vertical blanking (vbl), or after a time-out without HDMI.
`default_nettype none

module news_cswap (
  input  logic       clk,
  input  logic       rst_n,      // the machine's reset: the setting is taken as it is
  input  logic       on,         // both color boards; steady
  input  logic       want_b,     // the NWB-251 to HDMI, else the NWB-225A
  input  logic       want_w,     // both to HDMI, side by side
  input  logic       vbl,        // HDMI's vertical blanking
  output logic       vid_b,      // the video output shows the NWB-251
  output logic [1:0] fb_mode,    // the scaler shows: 0 nothing, 2 the NWB-225A, 3 the NWB-251
  output logic       fb_wide     // both, side by side
);

  localparam int TMO = 22;       // 42 ms

  // Justification: (reg-a) the board on HDMI as the scaler has it, or both;
  // (reg-c) vbl for its edge; clocks towards the time-out.
  logic           fb_b, fb_w, vbl_q, diff;
  logic [TMO-1:0] tmo;

  always_ff @(posedge clk) vbl_q <= vbl;

  always_ff @(posedge clk) begin
    if (!rst_n || !on)                         {fb_w, fb_b} <= {want_w, want_b};
    else if (diff && ((vbl && !vbl_q) || &tmo)) {fb_w, fb_b} <= {want_w, want_b};
  end
  assign diff = {want_w, want_b} != {fb_w, fb_b};
  always_ff @(posedge clk) begin
    if (!on || !diff) tmo <= '0;
    else                       tmo <= tmo + 1'b1;
  end

  always_ff @(posedge clk) begin
    vid_b   <= on && !want_b;
    fb_mode <= !on ? 2'd0 : {1'b1, fb_b};
    fb_wide <= on && fb_w;
  end

endmodule
`default_nettype wire
