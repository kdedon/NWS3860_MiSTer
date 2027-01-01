// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// The color boards' DDR3 addresses. With both color boards their frame
// memories are interleaved in 4 MB at REGION, lines of 4096 bytes, so that
// the scaler reads one 2560-pixel picture, the NWB-225A left:
//
//   byte 0       1280         2560         3328        4096
//        | A 0-1279 | B 0-1279 | A 1280-2047 | B 1280-2047 |
//
// Each board keeps its own addresses (BASE, BASE2) upstream. A burst must not
// cross pixel 1280 of a line.
`default_nettype none

module news_cmap #(
  parameter logic [28:0] BASE   = 29'h0610_0000,   // byte 0x30800000, the NWB-225A
  parameter logic [28:0] BASE2  = 29'h061C_0000,   // byte 0x30E00000, the NWB-251
  parameter logic [28:0] REGION = 29'h0620_0000    // byte 0x31000000
) (
  input  logic        inter,       // both color boards; steady
  input  logic [28:0] a,
  output logic [28:0] p
);

  // 64-bit words: a line is 256 of a board, 512 of the region
  logic       b, hit, tail;
  logic [8:0] col;
  always_comb begin
    b    = a[28:18] == BASE2[28:18];
    hit  = b || a[28:18] == BASE[28:18];
    tail = a[7:0] >= 8'd160;
    col  = {1'b0, a[7:0]} + (b ? (tail ? 9'd256 : 9'd160) : (tail ? 9'd160 : 9'd0));
    p    = inter && hit ? REGION | {10'd0, a[17:8], col} : a;
  end

endmodule
`default_nettype wire
