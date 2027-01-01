// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// The scaler's frame buffer for the board not on the video output: the
// NWB-512's copy at 30C00000, 816 x 1024, 1024 bytes a line, or the
// NWB-225A's frame memory at 30800000, 1280 x 1024 of 2048 bytes, or with
// both color boards the NWB-251's at 30E00000, as large; 8 bits a pixel
// through the palette. Off with one board. hdmi_color: the board that
// HDMI shows is a color board. Turned, the NWB-512's copy is 1024 x 816.
// With both color boards their memories are interleaved at 31000000, lines
// of 4096 bytes (news_cmap): one board is 1280 wide there, both 2560.
// fb_mode changes in the scaler's vertical blanking, before its vsync.
`default_nettype none

module news_fbsel (
  input  logic        clk,
  input  logic [1:0]  fb_mode,     // 0 off, 1 NWB-512, 2 NWB-225A, 3 NWB-251
  input  logic        color,      // the board on the video output
  input  logic        turn,        // the NWB-512 turned; steady
  input  logic        inter,       // both color boards; steady
  input  logic        wide,        // with 2 or 3: both, side by side
  output logic        en,
  output logic [4:0]  format,
  output logic [11:0] width,
  output logic [11:0] height,
  output logic [31:0] base,
  output logic [13:0] stride,
  output logic        hdmi_color
);

  // Justification: (reg-b) off n38_top's registers, to the framework's.
  always_ff @(posedge clk) begin
    en          <= fb_mode != 2'd0;
    width       <= wide && fb_mode[1] ? 12'd2560 : fb_mode != 2'd1 ? 12'd1280 : turn ? 12'd1024 : 12'd816;
    height      <= fb_mode == 2'd1 && turn ? 12'd816 : 12'd1024;
    base        <= fb_mode == 2'd1 ? 32'h30C00000 : inter ? (fb_mode == 2'd3 && !wide ? 32'h31000500 : 32'h31000000) :
                   fb_mode == 2'd3 ? 32'h30E00000 : 32'h30800000;
    stride      <= fb_mode == 2'd1 ? 14'd1024 : inter ? 14'd4096 : 14'd2048;
    hdmi_color <= fb_mode[1] || (fb_mode == 2'd0 && color);
  end
  assign format = 5'b00011;

endmodule
`default_nettype wire
