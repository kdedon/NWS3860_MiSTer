// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// The raster of a frame buffer board whose picture goes to HDMI through the
// scaler, counted in core clocks: its vertical sync for the board's
// interrupt, and the line it would show, for the NWB-512's line fetch.
//
// NWB-512: 1106 pixels at 70.7 MHz, 1564 clocks a line, 1066 lines, 59.98 Hz.
// NWB-225A: 1360 pixels at 86.748 MHz, 1568 clocks, 1056 lines, 60.39 Hz.
// Both: 1024 lines shown, then 3 of front porch and 3 of sync.
//
// It starts at the end of the vertical sync, the place where a board's
// raster is handed over; with hold it stops there when it next comes to it
// (at, a clock later), and goes on from there when hold drops.
`default_nettype none

module news_vtiming (
  input  logic       clk,
  input  logic       on,          // steady while it counts
  input  logic       mono,        // the NWB-512's raster, else the NWB-225A's; steady
  input  logic       hold,
  output logic [9:0] line,        // the line shown; in blanking the first
  output logic       vs,
  output logic       at           // held at the end of the vertical sync
);

  localparam int V_ACT = 1024, V_FP = 3, V_SYNC = 3;
  localparam logic [10:0] V_END = 11'(V_ACT + V_FP + V_SYNC);

  // Justification: (reg-a) raster position.
  logic [10:0] hc, vc;
  logic        h_last, v_last, stay;

  assign h_last = hc == (mono ? 11'd1563 : 11'd1567);
  assign v_last = vc == (mono ? 11'd1065 : 11'd1055);
  assign stay   = hold && hc == 11'd0 && vc == V_END;

  always_ff @(posedge clk) begin
    if (!on || h_last)  hc <= 11'd0;
    else if (!stay)     hc <= hc + 11'd1;
  end
  always_ff @(posedge clk) begin
    if (!on)                 vc <= V_END;
    else if (h_last)         vc <= v_last ? 11'd0 : vc + 11'd1;
  end

  always_ff @(posedge clk) begin
    line <= vc < 11'(V_ACT) ? vc[9:0] : 10'd0;
    vs   <= on && vc >= 11'(V_ACT + V_FP) && vc < V_END;
    at   <= on && stay;
  end

endmodule
`default_nettype wire
