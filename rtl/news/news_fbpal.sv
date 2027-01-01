// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// The scaler's palette for the board behind it. The NWB-512's two colors,
// written in turn; as the board's display, a dimmer step takes an eighth.
// A color board's Bt458 colors as they are written, and all 256 of them
// when the scaler starts to show it, from a copy kept here of each: the
// NWB-225A's and, with both color boards, the NWB-251's. Side by side the
// scaler has both: the NWB-251's at 256-511.
//
// A color written while the copy is replayed goes out at once; a replayed
// color read before that write is not sent, and is read again.
`default_nettype none

module news_fbpal (
  input  logic        clk,
  input  logic        rst_n,       // power-up
  input  logic        mono,        // the scaler shows the NWB-512
  input  logic        color,      // the scaler shows a color board
  input  logic        alt,         // that is the NWB-251
  input  logic        wide,        // both color boards
  input  logic [1:0]  dim,
  input  logic        pwr,         // a Bt458 color written
  input  logic        pb,          // the NWB-251's Bt458
  input  logic [7:0]  pa,
  input  logic [23:0] pd,
  output logic        wr,
  output logic [8:0]  a,
  output logic [23:0] d
);

  // Justification: (reg-a) the copies of the Bt458s' colors, the next to
  // replay (bit 9: all done), the one read, the entry the NWB-512 writes,
  // color, alt and wide for a change; (reg-b) the write, off the boards' paths.
  (* ramstyle = "M10K, no_rw_check" *) logic [23:0] pal [512];
  logic [9:0]  ra, a1;
  logic [7:0]  white;
  logic [23:0] q;
  logic        v1, ent, color_q, alt_q, wide_q, live;

  // one board: its 256 colors to 0-255, counted from 256
  function automatic logic [8:0] dst(input logic [8:0] r);
    return wide ? r[8:0] : {1'b0, r[7:0]};
  endfunction

  assign live  = color && pwr && (wide || pb == alt);
  assign white = dim == 2'd0 ? 8'hFF : {3'd4 - {1'b0, dim}, 5'd0} << 1;

  always_ff @(posedge clk) if (pwr) pal[{pb, pa}] <= pd;
  always_ff @(posedge clk) q <= pal[wide ? ra[8:0] : {alt, ra[7:0]}];

  always_ff @(posedge clk) begin
    color_q <= color;
    alt_q    <= alt;
    wide_q   <= wide;
  end
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ra <= 10'h200;
      v1 <= 1'b0;
    end else if (color && (!color_q || alt != alt_q || wide != wide_q)) begin
      ra <= wide ? 10'h000 : 10'h100;
      v1 <= 1'b0;
    end else if (live) begin
      if (v1) ra <= a1;
      v1 <= 1'b0;
    end else begin
      v1 <= color && !ra[9];
      if (color && !ra[9]) ra <= ra + 10'd1;
    end
  end
  always_ff @(posedge clk) if (!live) a1 <= ra;

  always_ff @(posedge clk) begin
    ent <= !ent;
    wr  <= mono || live || v1;
    if (live)    {a, d} <= {wide && pb, pa, pd};
    else if (v1) {a, d} <= {dst(a1[8:0]), q};
    else         {a, d} <= {8'd0, ent, ent ? 24'd0 : {3{white}}};
  end

endmodule
`default_nettype wire
