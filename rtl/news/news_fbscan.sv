// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// Scan-out of the NWB-225A's frame memory from DDR3: 2048 x 1024 pixels of a
// byte, 1280 x 1024 shown.
//
//   DDR3 --> line RAM, 4 lines ==> clk_pix: raster counters, pixel --> RAMDAC
//
// The pixel (x, y) is byte BASE * 8 + 2048 y + x, bit p its plane p; so byte
// lane 0 of a 64-bit word is the leftmost of its 8 pixels.
//
// The line shown comes over as a Gray code. Line n is kept in slot n mod 4;
// the fetcher stays up to three lines ahead and, when it falls behind or
// starts up, goes on with the line after the one shown. under pulses for
// every line whose display began before it was complete.
// One master's port of ddr_arb: a command is held while ddr_busy. rst_n is
// the power-up reset, so that no beat comes for a burst before it; on only
// stops new lines. Turned on while line 0 is shown or in the blanking, the
// fetcher takes the last line as the one shown until line 1 is (fresh), so
// that line 0 is fetched.
// With park the raster runs to the end of its vertical sync and stays there
// (parked).
// With alt the frame memory at BASE2 is shown instead: the fetch takes it as
// it starts line 0, the picture as its vertical sync ends (alt_pix), so a
// change shows from a frame's first line.
// Crossings: the Gray line number, vsync, park, parked and the base in force through
// news_sync, the pixels through the line RAM, whose slots are never written
// and read together.
`default_nettype none

module news_fbscan #(
  parameter logic [28:0] BASE  = 29'h0610_0000,  // byte 0x30800000
  parameter logic [28:0] BASE2 = 29'h061C_0000,  // byte 0x30E00000
  // Pixels and lines: shown, front porch, sync, total. The board has 32, 192
  // and 1696 pixels at 108.18 MHz; 1360 at 86.748 MHz take the same time, at
  // a rate the framework's scaler can follow: 63.79 kHz, 60.40 Hz.
  parameter int H_ACT = 1280, H_FP = 16, H_SYNC = 32, H_TOT = 1360,
  parameter int V_ACT = 1024, V_FP = 3, V_SYNC = 3, V_TOT = 1056
) (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        on,
  input  logic        park,
  output logic        parked,
  output logic        under,
  output logic        vsync,
  input  logic        alt,         // show BASE2

  output logic        ddr_rd,
  output logic [28:0] ddr_addr,
  output logic [7:0]  ddr_burst,
  input  logic        ddr_busy,
  input  logic        ddr_dout_ready,
  input  logic [63:0] ddr_dout,

  input  logic        clk_pix,
  output logic [7:0]  pix,
  output logic        hs,
  output logic        vs,
  output logic        de,
  output logic        alt_pix      // clk_pix: the picture is BASE2's
);

  localparam logic [7:0] BURST = 8'd32;
  localparam logic [7:0] WORDS = 8'(H_ACT / 8);     // a multiple of BURST

  function automatic logic [9:0] gray2bin(input logic [9:0] gray);
    for (int i = 0; i < 10; i++) gray2bin[i] = ^(gray >> i);
  endfunction

  // ------------------------------------------------------------ line fetch
  // Justification: (reg-a) the line and the place in it, asked for and
  // received, the bursts under way. (reg-c) the line shown.
  logic [9:0] wr_line, rd_gray_s, rd_line, rd_line_q, ahead, rd_bin;
  logic [7:0] ask, got;
  logic [1:0] open;
  logic       run, armed, taken, burst_end, line_end, behind, late, fresh;

  assign ahead     = wr_line - rd_line;
  assign behind    = ahead == 10'd0 || ahead > 10'd4;
  assign taken     = ddr_rd && !ddr_busy;
  assign burst_end = ddr_dout_ready && got[4:0] == 5'd31;
  assign line_end  = ddr_dout_ready && got == WORDS - 8'd1;

  assign rd_bin = gray2bin(rd_gray_s);
  always_ff @(posedge clk) begin
    if (!rst_n || !on)       fresh <= 1'b1;
    else if (rd_bin != 10'd0) fresh <= 1'b0;
  end
  always_ff @(posedge clk) rd_line <= fresh ? 10'(V_ACT - 1) : rd_bin;

  always_ff @(posedge clk) begin
    if (!rst_n)                       wr_line <= '0;
    else if (line_end)                wr_line <= wr_line + 10'd1;
    else if (!run && (behind || !on)) wr_line <= rd_line + 10'd1;
  end

  always_ff @(posedge clk) begin
    if (!rst_n || line_end) run <= 1'b0;
    else if (!run)          run <= on && !behind && ahead != 10'd4;
  end

  always_ff @(posedge clk) begin
    if (!rst_n || line_end) ask <= '0;
    else if (taken)         ask <= ask + BURST;
  end
  always_ff @(posedge clk) begin
    if (!rst_n || line_end)  got <= '0;
    else if (ddr_dout_ready) got <= got + 8'd1;
  end
  always_ff @(posedge clk) begin
    if (!rst_n) open <= '0;
    else        open <= open + 2'(taken) - 2'(burst_end);
  end

  // at most two bursts under way, so that the port's read queue keeps room
  always_ff @(posedge clk) begin
    if (!rst_n)                                ddr_rd <= 1'b0;
    else if (ddr_rd)                           ddr_rd <= ddr_busy;
    else                                       ddr_rd <= run && !line_end && ask != WORDS && !open[1];
  end
  // Justification: (reg-a) the base of the frame being fetched.
  logic alt_f;
  always_ff @(posedge clk) begin
    if (!rst_n)                               alt_f <= 1'b0;
    else if (wr_line == 10'd0 && ask == 8'd0) alt_f <= alt;
  end
  always_ff @(posedge clk) if (!ddr_rd) ddr_addr <= (alt_f ? BASE2 : BASE) + {11'd0, wr_line, ask};
  assign ddr_burst = BURST;

  (* ramstyle = "M10K, no_rw_check" *) logic [63:0] line_ram [1024];
  always_ff @(posedge clk) if (ddr_dout_ready) line_ram[{wr_line[1:0], got}] <= ddr_dout;

  // a line shown while it is the next to be fetched; from the second frame
  assign late = rd_line != rd_line_q && behind;
  always_ff @(posedge clk) rd_line_q <= rd_line;
  always_ff @(posedge clk) begin
    if (!rst_n || !on)                               armed <= 1'b0;
    else if (rd_line == 10'd1 && rd_line_q != 10'd1) armed <= 1'b1;
  end
  always_ff @(posedge clk) under <= rst_n && on && armed && late;

  // ------------------------------------------------------------ pixel clock
  // No reset: the counters find their range within a frame, and the fetcher
  // follows whatever line is shown.
  // Justification: (reg-a) raster position; (reg-b) the RAM's output;
  // (reg-d) sync and blanking beside it.
  logic [11:0] hc = '0, vc = '0;
  logic [9:0]  rd_gray = '0, nx_line;
  logic        h_last, v_last;
  // Justification: (reg-c) one register before the crossing back.
  logic        p_park, p_at, p_parked;
  logic [63:0] ram_q, ram_q2;
  logic [2:0]  sel1, sel2, d_hs, d_vs, d_de;
  logic        alt_s;

  assign h_last = hc >= 12'(H_TOT - 1);
  assign v_last = vc >= 12'(V_TOT - 1);

  // parked, the counters' inputs are their outputs
  assign p_at = p_park && hc == 12'd0 && vc == 12'(V_ACT + V_FP + V_SYNC);
  always_ff @(posedge clk_pix) if (!p_at) hc <= h_last ? 12'd0 : hc + 12'd1;
  always_ff @(posedge clk_pix) if (h_last && !p_at) vc <= v_last ? 12'd0 : vc + 12'd1;
  always_ff @(posedge clk_pix) p_parked <= p_at;
  always_ff @(posedge clk_pix) if (hc == 12'd0 && vc == 12'(V_ACT + V_FP + V_SYNC)) alt_pix <= alt_s;

  // during blanking the line shown is already the next frame's first
  assign nx_line = vc < 12'(V_ACT) ? vc[9:0] : 10'd0;
  always_ff @(posedge clk_pix) rd_gray <= nx_line ^ (nx_line >> 1);

  always_ff @(posedge clk_pix) ram_q <= line_ram[{vc[1:0], hc[10:3]}];

  always_ff @(posedge clk_pix) begin
    ram_q2 <= ram_q;
    sel1   <= hc[2:0];
    sel2   <= sel1;
    pix    <= ram_q2[{sel2, 3'd0} +: 8];
    d_de   <= {d_de[1:0], hc < 12'(H_ACT) && vc < 12'(V_ACT)};
    d_hs   <= {d_hs[1:0], hc >= 12'(H_ACT + H_FP) && hc < 12'(H_ACT + H_FP + H_SYNC)};
    d_vs   <= {d_vs[1:0], vc >= 12'(V_ACT + V_FP) && vc < 12'(V_ACT + V_FP + V_SYNC)};
  end
  assign {hs, vs, de} = {d_hs[2], d_vs[2], d_de[2]};

  // ------------------------------------------------------------ crossings
  genvar i;
  generate
    for (i = 0; i < 10; i++) begin : g_rd
      news_sync u (.clk, .d(rd_gray[i]), .q(rd_gray_s[i]));
    end
  endgenerate
  news_sync u_vs (.clk, .d(vs), .q(vsync));
  news_sync u_park (.clk(clk_pix), .d(park), .q(p_park));
  news_sync u_parked (.clk, .d(p_parked), .q(parked));
  news_sync u_alt (.clk(clk_pix), .d(alt_f), .q(alt_s));

endmodule

`default_nettype wire
