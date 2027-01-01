// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// The size on HDMI of the board at Original aspect, with the border round
// it (news_border_pkg, the window of picture and porches): the picture is
// given a size and the scaler's black is the border, so the video output
// itself is left as the board makes it.
//
//   Extended        the picture at the largest of 2, 3/2, 5/4 and 1 at
//                   which it fits the display, exactly; the porches, as
//                   much as is left. None fits: as Normal
//   integer scales  the most whole times the window fits the display;
//                   none fits: as Normal
//   Normal          the window fills the display's height; with no
//                   border, the ratio alone (abs low)
//
// The sizes are worked out over and over with one multiply-divide, about
// 70 clocks each; all inputs in clk, steady while a size is shown.
`default_nettype none

module news_fbsize (
  input  logic        clk,
  input  logic [1:0]  kind,      // 0 none, 1 NWB-512, 2 NWB-512 turned, 3 NWB-225A
  input  logic [1:0]  border,    // 0 off, 1 on, 2 or 3 extended
  input  logic        vesa,      // the NWB-512 in the VESA raster
  input  logic        integer_s, // an integer scale chosen
  input  logic [11:0] hdmi_w,
  input  logic [11:0] hdmi_h,
  output logic        abs = 1'b0,  // w and h are the size on HDMI
  output logic [11:0] w = '0,
  output logic [11:0] h = '0
);
  logic [11:0] pw, ph, ww, wh;
  logic [23:0] m;
  always_comb begin
    m = news_border_pkg::window(kind, vesa);
    unique case (kind)
      2'd1:    {pw, ph} = {12'd816, 12'd1024};
      2'd2:    {pw, ph} = {12'd1024, 12'd816};
      2'd3:    {pw, ph} = {12'd1280, 12'd1024};
      default: {pw, ph} = '0;
    endcase
    {ww, wh} = border != 2'd0 ? m : {pw, ph};
  end

  // the whole times it fits, 1 to 3
  // Justification: (reg-a) off the multiply-divide's path.
  logic [1:0] k;
  always_ff @(posedge clk) begin
    if (14'(wh) * 14'd3 <= {2'd0, hdmi_h} && 14'(ww) * 14'd3 <= {2'd0, hdmi_w}) k <= 2'd3;
    else if ({1'b0, wh, 1'b0} <= {2'd0, hdmi_h} && {1'b0, ww, 1'b0} <= {2'd0, hdmi_w}) k <= 2'd2;
    else if (wh <= hdmi_h && ww <= hdmi_w) k <= 2'd1;
    else k <= 2'd0;
  end

  // Extended: the factor n/d, 2 to 1, at which the picture fits; 0 none
  // Justification: (reg-a) off the multiply-divide's path.
  logic [2:0] e;
  function automatic logic fits(input logic [11:0] a, input logic [11:0] lim, input logic [2:0] n, input logic [2:0] d);
    return 16'(a) * 16'(n) <= 16'(lim) * 16'(d);
  endfunction
  always_ff @(posedge clk) begin
    if      (fits(pw, hdmi_w, 3'd2, 3'd1) && fits(ph, hdmi_h, 3'd2, 3'd1)) e <= 3'd4;
    else if (fits(pw, hdmi_w, 3'd3, 3'd2) && fits(ph, hdmi_h, 3'd3, 3'd2)) e <= 3'd3;
    else if (fits(pw, hdmi_w, 3'd5, 3'd4) && fits(ph, hdmi_h, 3'd5, 3'd4)) e <= 3'd2;
    else if (fits(pw, hdmi_w, 3'd1, 3'd1) && fits(ph, hdmi_h, 3'd1, 3'd1)) e <= 3'd1;
    else e <= 3'd0;
  end
  // the picture at that factor: exact for every board
  function automatic logic [11:0] by(input logic [11:0] a, input logic [2:0] f);
    unique case (f)
      3'd4:    by = {a[10:0], 1'b0};
      3'd3:    by = a + {1'b0, a[11:1]};
      3'd2:    by = a + {2'b0, a[11:2]};
      default: by = a;
    endcase
  endfunction

  // Normal: hdmi_h * ph / wh, then hdmi_h * pw / wh
  logic        start = 1'b0, busy, second = 1'b0, run = 1'b0;
  logic [23:0] res;
  logic [11:0] nh = '0, rem;
  sys_umuldiv #(12, 12, 12) u_md (
    .clk, .start, .busy, .mul1(hdmi_h), .mul2(second ? pw : ph), .div(wh == 12'd0 ? 12'd1 : wh),
    .result(res), .remainder(rem)
  );
  always_ff @(posedge clk) begin
    start <= 1'b0;
    if (!run) begin start <= 1'b1; run <= 1'b1; end
    else if (!start && !busy) begin
      if (!second) nh <= res[11:0];
      else begin
        abs <= kind != 2'd0 && (integer_s && k != 2'd0 || border != 2'd0);
        if (border[1] && e != 3'd0) begin
          w <= by(pw, e);
          h <= by(ph, e);
        end else if (integer_s && k != 2'd0) begin
          w <= 12'(pw * k);
          h <= 12'(ph * k);
        end else begin
          w <= res[11:0];
          h <= nh;
        end
      end
      second <= !second;
      run <= 1'b0;
    end
  end

  logic unused;
  assign unused = &{1'b0, rem, res[23:12]};
endmodule
`default_nettype wire
