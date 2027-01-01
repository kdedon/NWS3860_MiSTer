// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// The NWB-512's picture as bytes in DDR3, for the scaler's frame buffer
// mode: each longword the board's line fetch reads (bit 31 the leftmost
// pixel, 1 black) becomes 32 bytes of 0 or 1, the pixel at byte
// BASE * 8 + 1024 y + x. Every line shown is copied once a frame.
//
//   line fetch --> fifo, 32 longwords with their place --> 4-beat bursts
//
// hold stops the next fetch burst, of 8 longwords at most, while the fifo
// may not have room for it; a line not fetched in time is copied a frame
// later. One master's port of news_ddr_share; rst_n is the power-up reset,
// so that no burst is cut.
`default_nettype none

module news_monofb #(
  parameter logic [28:0] BASE = 29'h0618_0000     // byte 0x30C00000, 1 MB
) (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        on,          // changes while no fetch is under way

  input  logic        t_we,        // a longword of the line fetch
  input  logic [9:0]  t_line,
  input  logic [4:0]  t_x,         // longword in the line
  input  logic [31:0] t_data,
  output logic        hold,

  output logic        ddr_we,
  output logic [28:0] ddr_addr,
  output logic [7:0]  ddr_burst,
  output logic [63:0] ddr_din,
  input  logic        ddr_busy
);

  localparam int  DEPTH = 32;
  localparam logic [5:0] FULL_AT = 6'd20;   // + 1 in the tap + 8 of a burst < DEPTH

  // Justification: (reg-b) the tap, off the board's memory path. (reg-a)
  // the fifo, its pointers and count; the longword on the port, its beat.
  logic        q_we;
  logic [46:0] q_d;
  always_ff @(posedge clk) begin
    q_we <= rst_n && on && t_we;
    q_d  <= {t_line, t_x, t_data};
  end

  (* ramstyle = "MLAB, no_rw_check" *) logic [46:0] mem [DEPTH];
  logic [4:0]  wp, rp;
  logic [5:0]  cnt;
  logic        h_v, pop, beat_go;
  logic [1:0]  beat;
  logic [9:0]  h_line;
  logic [4:0]  h_x;
  logic [31:0] h_d;

  assign beat_go = h_v && !ddr_busy;
  assign pop     = cnt != 6'd0 && (!h_v || (beat_go && beat == 2'd3));

  always_ff @(posedge clk) if (q_we) mem[wp] <= q_d;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      wp  <= '0;
      rp  <= '0;
      cnt <= '0;
    end else begin
      if (q_we) wp <= wp + 5'd1;
      if (pop)  rp <= rp + 5'd1;
      cnt <= cnt + 6'(q_we) - 6'(pop);
    end
  end
  assign hold = on && cnt >= FULL_AT;

  always_ff @(posedge clk) begin
    if (!rst_n)                          h_v <= 1'b0;
    else if (pop)                        h_v <= 1'b1;
    else if (beat_go && beat == 2'd3)    h_v <= 1'b0;
  end
  always_ff @(posedge clk) if (pop) {h_line, h_x, h_d} <= mem[rp];
  always_ff @(posedge clk) begin
    if (!rst_n || pop) beat <= 2'd0;
    else if (beat_go)  beat <= beat + 2'd1;
  end

  // byte lane k of beat b: pixel 8b + k, bit 31 - 8b - k
  logic [7:0] row;
  always_comb begin
    unique case (beat)
      2'd0:    row = h_d[31:24];
      2'd1:    row = h_d[23:16];
      2'd2:    row = h_d[15:8];
      default: row = h_d[7:0];
    endcase
    for (int k = 0; k < 8; k++) ddr_din[8*k +: 8] = {7'd0, row[7 - k]};
  end

  assign ddr_we    = h_v;
  assign ddr_addr  = BASE + {12'd0, h_line, h_x, 2'b00};
  assign ddr_burst = 8'd4;

endmodule
`default_nettype wire
