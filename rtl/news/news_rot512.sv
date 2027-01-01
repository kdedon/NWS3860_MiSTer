// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// The NWB-512's picture turned a quarter: 1024 x 816 lines, for a monitor
// stood on its side. An output line is a column of the frame memory.
//
//   frame memory --> band RAM, 2 x 64 columns x 1024 lines ==> line maker
//                    (column order: 2 longwords of each line)   --> o_*
//
// Clockwise, output pixel (X, Y) is pixel (Y, 1023 - X) of the frame; the
// other way, (815 - Y, X). A band is the 64 columns of one aligned longword
// pair: one SDRAM read of each of 1024 lines, as many reads as a frame of
// lines takes. One bank holds the band of the line being made, the other
// is filled with the next.
//
// The line maker reads one pixel a clock, 1024 clocks a line, and gives
// longwords on o_*: line Y, x the longword (32 pixels, bit 31 leftmost).
// Like the line fetch it replaces, it stays up to 7 lines ahead of rd_line
// and jumps to the line after it when behind; it waits at each longword
// while hold, and drops a line that is no longer ahead there. A line whose
// band is not in yet waits for it.
`default_nettype none

module news_rot512 #(
  parameter int W = 816                     // source pixels a line: output lines
) (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        on,                   // low restarts: a request runs out
  input  logic        ccw,                  // changes only while off

  input  logic [9:0]  rd_line,              // output line shown, 0 in blanking

  output logic        fs_req,
  output logic [9:0]  fs_line,              // the frame memory line
  output logic [5:0]  fs_lw,                // its first longword
  input  logic        fs_ack,
  input  logic        mem_last,
  input  logic [31:0] mem_rdata,

  input  logic        hold,
  output logic        o_we,
  output logic [9:0]  o_line,
  output logic [4:0]  o_x,
  output logic [31:0] o_data
);

  localparam logic [9:0] LAST  = 10'(W - 1);
  localparam logic [3:0] BLAST = 4'((W - 1) / 64);

  function automatic logic [9:0] nxt(input logic [9:0] l);
    nxt = l == LAST ? 10'd0 : l + 10'd1;
  endfunction

  // ------------------------------------------------------------ bands
  // Justification: (reg-a) what each bank holds; the fill under way: its
  // bank, band, line and half of the pair.
  logic [1:0]       t_v;
  logic [1:0][3:0]  t_band;
  logic             f_busy, f_bank, half;
  logic [3:0]       f_band;
  logic [9:0]       sy;

  logic [9:0] p_line, col;
  logic [3:0] cb, nb;
  logic [1:0] hit_c, hit_n;
  logic       f_end;

  assign col   = ccw ? LAST - p_line : p_line;
  assign cb    = col[9:6];
  assign nb    = ccw ? (cb == 4'd0 ? BLAST : cb - 4'd1) : (cb == BLAST ? 4'd0 : cb + 4'd1);
  assign f_end = fs_ack && mem_last && sy == 10'd1023;

  always_comb
    for (int b = 0; b < 2; b++) begin
      hit_c[b] = t_v[b] && t_band[b] == cb;
      hit_n[b] = t_v[b] && t_band[b] == nb;
    end

  always_ff @(posedge clk) begin
    if (!rst_n || !on) begin
      f_busy <= 1'b0;
      t_v    <= 2'b00;
    end else if (f_busy) begin
      if (f_end) begin
        f_busy        <= 1'b0;
        t_v[f_bank]   <= 1'b1;
      end
    end else if (hit_c == 2'b00) begin
      f_busy        <= 1'b1;
      f_bank        <= hit_n[0];
      f_band        <= cb;
      t_v[hit_n[0]] <= 1'b0;
    end else if (hit_n == 2'b00) begin
      f_busy        <= 1'b1;
      f_bank        <= hit_c[0];
      f_band        <= nb;
      t_v[hit_c[0]] <= 1'b0;
    end
  end
  always_ff @(posedge clk) if (f_end) t_band[f_bank] <= f_band;

  always_ff @(posedge clk) begin
    if (!f_busy)                  sy <= 10'd0;
    else if (fs_ack && mem_last)  sy <= sy + 10'd1;
  end
  always_ff @(posedge clk) begin
    if (!f_busy || (fs_ack && mem_last)) half <= 1'b0;
    else if (fs_ack)                     half <= 1'b1;
  end

  always_ff @(posedge clk) begin
    if (!rst_n)      fs_req <= 1'b0;
    else if (fs_req) fs_req <= !(fs_ack && mem_last);
    else             fs_req <= f_busy && on;
  end
  always_ff @(posedge clk) if (!fs_req) fs_line <= sy;
  assign fs_lw = {1'b0, f_band, 1'b0};

  (* ramstyle = "M10K, no_rw_check" *) logic [31:0] band_ram [4096];
  logic [11:0] ra;
  logic [31:0] rq;
  always_ff @(posedge clk) if (fs_ack && f_busy) band_ram[{f_bank, sy, half}] <= mem_rdata;
  always_ff @(posedge clk) rq <= band_ram[ra];

  // ------------------------------------------------------------ line maker
  typedef enum logic [1:0] {P_IDLE, P_RUN, P_DRAIN} pst_e;
  pst_e pst;

  // Justification: (reg-a) the line made, the pixel issued, the bank and
  // bit in use, the longword being shifted; (reg-d) the read's valid and
  // place beside the RAM's output register.
  logic [9:0]  px, ahead;
  logic        p_bank, a_v, a_end;
  logic [4:0]  p_bit, a_x;
  logic [31:0] sr;
  logic        issue, ready, behind;

  assign ahead = p_line >= rd_line ? p_line - rd_line : p_line + 10'(W) - rd_line;
  assign ready = hit_c != 2'b00 && ahead != 10'd0 && ahead <= 10'd7;
  assign behind = ahead == 10'd0 || ahead > 10'd8;
  assign issue = pst == P_RUN && !(px[4:0] == 5'd0 && (hold || behind));
  assign ra    = {p_bank, ccw ? px : ~px, col[5]};

  always_ff @(posedge clk) begin
    if (!rst_n || !on) begin
      pst    <= P_IDLE;
      p_line <= 10'd0;
    end else begin
      unique case (pst)
        P_IDLE:
          if (behind)     p_line <= nxt(rd_line);
          else if (ready) pst <= P_RUN;
        P_RUN:
          if (issue && px == 10'd1023)        pst <= P_DRAIN;
          else if (px[4:0] == 5'd0 && behind) pst <= P_IDLE;
        P_DRAIN: if (o_we && o_x == 5'd31) begin
          pst    <= P_IDLE;
          p_line <= nxt(p_line);
        end
        default: pst <= P_IDLE;
      endcase
    end
  end

  always_ff @(posedge clk) begin
    if (pst == P_IDLE) begin
      px     <= 10'd0;
      p_bank <= hit_c[1];
      p_bit  <= ~col[4:0];
    end else if (issue) px <= px + 10'd1;
  end

  always_ff @(posedge clk) begin
    a_v   <= issue && rst_n && on;
    a_end <= px[4:0] == 5'd31;
    a_x   <= px[9:5];
  end

  always_ff @(posedge clk) if (a_v) sr <= {sr[30:0], rq[p_bit]};

  always_ff @(posedge clk) begin
    o_we   <= a_v && a_end && on;      // nothing once stopped
    o_x    <= a_x;
  end
  assign o_data = sr;                 // complete on o_we, shifted on after it
  assign o_line = p_line;             // moves only after the line's last longword

endmodule
`default_nettype wire
