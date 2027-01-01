// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// The picture with its border on HDMI: the board's own raster without the
// syncs, the picture with its back and front porch across and down, as a
// CRT shows them. Extended takes the picture at the largest of 1, 5/4, 3/2
// and 2 at which it fits the display, the porches as much as is left. The
// scaler centres the picture; the porches' sides are not told apart.
//
//                 picture       H fp sync bp   V fp sync bp   window
//   NWB-512       816 x 1024    64   96   130  3    3    36   1010 x 1063
//   turned        1024 x 816    144  32   160  107  3    130  1328 x 1053
//   NWB-225A      1280 x 1024   16   32   32   3    3    26   1328 x 1053
//   VESA          1280 x 1024   48   112  248  1    3    38   1576 x 1063
// (the turned picture sits in the NWB-225A's raster, with 128 and 104 of
// black round it. With VGA timing VESA the NWB-512's picture, either way,
// sits in the middle of VESA 1280x1024, and the window is that raster's.)
`default_nettype none

package news_border_pkg;
  localparam int M_W = 816,  M_H = 1024, M_HB = 64 + 130,       M_VB = 3 + 36;
  localparam int T_W = 1024, T_H = 816,  T_HB = 144 + 160,      T_VB = 107 + 130;
  localparam int C_W = 1280, C_H = 1024, C_HB = 16 + 32,        C_VB = 3 + 26;
  localparam int V_W = 1280, V_H = 1024, V_HB = 48 + 248,       V_VB = 1 + 38;
  localparam logic [11:0] M_OW = 12'(M_W + M_HB), M_OH = 12'(M_H + M_VB);
  localparam logic [11:0] T_OW = 12'(T_W + T_HB), T_OH = 12'(T_H + T_VB);
  localparam logic [11:0] C_OW = 12'(C_W + C_HB), C_OH = 12'(C_H + C_VB);
  localparam logic [11:0] V_OW = 12'(V_W + V_HB), V_OH = 12'(V_H + V_VB);

  // kind: 1 NWB-512, 2 NWB-512 turned, 3 NWB-225A; vesa: the NWB-512 in the
  // VESA raster. Returns {width, height} of picture and porches; 0 for no kind.
  function automatic logic [23:0] window(input logic [1:0] kind, input logic vesa);
    unique case (kind)
      2'd1:    window = vesa ? {V_OW, V_OH} : {M_OW, M_OH};
      2'd2:    window = vesa ? {V_OW, V_OH} : {T_OW, T_OH};
      2'd3:    window = {C_OW, C_OH};
      default: window = '0;
    endcase
  endfunction
endpackage
`default_nettype wire
