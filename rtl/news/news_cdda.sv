// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// CD-DA player of the CD-ROM drive: the drive plays the disc itself and its
// analog output is heard as if cabled to LINE IN.
//
// Frames of 2352 bytes (588 stereo samples, 16-bit little-endian, left
// first) come through the disk engine, 75 a second, into three slots of
// 2560 bytes. Play begins with two frames in hand.
//
//   fetch: f_req, f_frame held  ->  f_we bytes  ->  f_done or f_drop
//
// The 44.1 kHz samples are interpolated linearly every 64 clocks, routed by
// port select (1 left, 2 right, 3 both, 0 none) and scaled by vol / 1024: a
// full-scale disc at volume FFh peaks at -12 dBFS.
`default_nettype none

module news_cdda #(
  parameter int CLK_HZ = 100000000
) (
  input  logic        clk,
  input  logic        por_n,
  input  logic        rst_n,

  // one-clock commands
  input  logic        c_play,       // frames c_start up to c_end
  input  logic [18:0] c_start,
  input  logic [18:0] c_end,
  input  logic        c_pause,
  input  logic        c_resume,
  input  logic        c_stop,       // to DONE
  input  logic        c_seen,       // DONE or ERROR reported: to NONE

  input  logic [1:0]  sel0, sel1,
  input  logic [7:0]  vol0, vol1,

  output logic [2:0]  status,
  output logic [18:0] pos,          // the frame heard, or the last one

  output logic        f_req,
  output logic [18:0] f_frame,
  input  logic        f_go,         // the access has begun: f_frame is taken
  input  logic        f_we,
  input  logic [11:0] f_addr,
  input  logic [7:0]  f_d,
  input  logic        f_done,
  input  logic        f_drop,

  output logic signed [15:0] aud_l,
  output logic signed [15:0] aud_r
);

  localparam logic [2:0] A_NONE = 3'd0, A_PLAY = 3'd1, A_PAUSE = 3'd2, A_DONE = 3'd3, A_ERROR = 3'd4;
  localparam logic [31:0] STEP = 32'((64'd44100 * 64'd64 << 32) / 64'(CLK_HZ));   // per 64 clocks
  localparam logic [9:0]  SPF  = 10'd588;

  // ------------------------------------------------------------ frame slots
  (* ramstyle = "M10K, no_rw_check" *) logic [7:0] ram [8192];
  logic [12:0] ra, wa;
  logic [7:0]  rq;
  logic [1:0]  ws, rs;               // slot being filled, slot being heard
  always_comb wa = {ws, 11'd0} + {2'd0, ws, 9'd0} + {1'd0, f_addr};
  always_ff @(posedge clk) begin
    if (f_we && fetching && !stale && f_addr < 12'd2352) ram[wa] <= f_d;
    rq <= ram[ra];
  end

  // ------------------------------------------------------------ fetch
  // Justification: (reg-a) state; frames in hand, next to fetch, end; an
  // access under way and whether it is still wanted; samples heard of the frame.
  logic [2:0]  st;
  logic [1:0]  held;
  logic [18:0] next, last;
  logic        fetching, stale, primed;
  logic [9:0]  si;
  logic        f_ok, used;            // a frame comes in, the heard one is used up

  assign f_req   = (st == A_PLAY || st == A_PAUSE) && !fetching && held != 2'd3 && next != last;
  assign f_frame = next;
  assign f_ok    = fetching && f_done && !stale;
  assign status  = st;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      st       <= A_NONE;
      held     <= 2'd0;
      ws       <= 2'd0;
      rs       <= 2'd0;
      pos      <= 19'd0;
      primed   <= 1'b0;
    end else begin
      if (f_ok) begin
        ws   <= ws == 2'd2 ? 2'd0 : ws + 2'd1;
        next <= next + 19'd1;
      end
      held <= held + {1'b0, f_ok} - {1'b0, used};
      if (used) begin
        rs  <= rs == 2'd2 ? 2'd0 : rs + 2'd1;
        pos <= pos + 19'd1;
        if (pos + 19'd1 == last) st <= A_DONE;
      end
      if (held >= 2'd2 || (held == 2'd1 && next == last)) primed <= 1'b1;
      if (fetching && f_drop && !stale) st <= A_ERROR;

      if (c_play) begin
        st     <= A_PLAY;
        next   <= c_start;
        last   <= c_end;
        pos    <= c_start;
        held   <= 2'd0;
        ws     <= 2'd0;
        rs     <= 2'd0;
        primed <= 1'b0;
      end
      if (c_pause && st == A_PLAY)   st <= A_PAUSE;
      if (c_resume && st == A_PAUSE) st <= A_PLAY;
      if (c_stop && (st == A_PLAY || st == A_PAUSE)) st <= A_DONE;
      if (c_seen && (st == A_DONE || st == A_ERROR)) st <= A_NONE;
    end
  end

  // an access outlives a reset or a new play; its data is then not wanted
  always_ff @(posedge clk) begin
    if (!por_n) fetching <= 1'b0;
    else if (f_go) fetching <= 1'b1;
    else if (f_done || f_drop) fetching <= 1'b0;
    if (f_go)                                     stale <= 1'b0;
    else if (!rst_n || c_play || c_stop)          stale <= 1'b1;
  end

  // ------------------------------------------------------------ samples
  // Justification: (reg-a) rate accumulator, the slot clock, the two samples
  // interpolated between and the next one, the byte fetch.
  logic [31:0] acc;
  logic [5:0]  cyc;
  logic        carry, run;
  logic signed [15:0] a_l, a_r, b_l, b_r, n_l, n_r;
  logic        n_ok;
  logic [2:0]  nb;                    // byte of the next sample addressed, 4: none
  logic [7:0]  lo;

  assign run = st == A_PLAY && primed;

  always_ff @(posedge clk) begin
    cyc <= cyc + 6'd1;
    if (cyc == 6'd63) {carry, acc} <= {1'b0, acc} + {1'b0, STEP};
    else              carry <= 1'b0;
  end

  // the next sample, 4 bytes from the slot heard: byte k is addressed with
  // nb == k and arrives a clock later
  logic       g_v;
  logic [1:0] g_i;
  assign used = run && carry && n_ok && si == SPF - 10'd1;
  always_ff @(posedge clk) begin
    g_v <= nb != 3'd4;
    g_i <= nb[1:0];
    if (!rst_n || c_play) begin
      n_ok <= 1'b0;
      nb   <= 3'd4;
      si   <= 10'd0;
      {a_l, a_r, b_l, b_r} <= '0;
    end else begin
      if (run && carry && n_ok) begin
        {a_l, a_r} <= {b_l, b_r};
        {b_l, b_r} <= {n_l, n_r};
        n_ok <= 1'b0;
        si   <= si == SPF - 10'd1 ? 10'd0 : si + 10'd1;
      end else if (g_v && g_i == 2'd3) n_ok <= 1'b1;
      if (nb != 3'd4)                                                 nb <= nb + 3'd1;
      else if (!n_ok && !g_v && held != 2'd0 && !(run && carry))      nb <= 3'd0;
    end
    if (g_v) begin
      unique case (g_i)
        2'd1:    n_l <= {rq, lo};
        2'd3:    n_r <= {rq, lo};
        default: lo <= rq;
      endcase
    end
  end
  always_comb ra = {rs, 11'd0} + {2'd0, rs, 9'd0} + {1'b0, si, 2'b00} + {11'd0, nb[1:0]};

  // ------------------------------------------------------------ interpolate, route, scale
  // one multiplier: expect 1 DSP, registered in and out
  logic signed [17:0] mx;
  logic signed [17:0] my;
  logic signed [35:0] mp;
  logic signed [17:0] i_l, i_r;
  logic signed [15:0] o_l, o_r;          // at most 32767 * 255 / 1024
  logic [15:0] frac;
  always_ff @(posedge clk) begin
    mp <= mx * my;
  end
  assign frac = acc[31:16];

  function automatic logic signed [17:0] route(input logic [1:0] s, input logic signed [17:0] l,
                                               input logic signed [17:0] r);
    unique case (s)
      2'd1:    route = l;
      2'd2:    route = r;
      2'd3:    route = (l + r) >>> 1;
      default: route = 18'sd0;
    endcase
  endfunction

  always_ff @(posedge clk) begin
    // a and b change at slot clock 0 only
    unique case (cyc)
      6'd2: begin mx <= 18'(b_l) - 18'(a_l); my <= $signed({2'b00, frac}); end
      6'd3: begin mx <= 18'(b_r) - 18'(a_r); my <= $signed({2'b00, frac}); end
      default: ;
    endcase
    if (cyc == 6'd4) i_l <= 18'(a_l) + 18'(mp >>> 16);
    if (cyc == 6'd5) i_r <= 18'(a_r) + 18'(mp >>> 16);
    if (cyc == 6'd6) begin mx <= route(sel0, i_l, i_r); my <= $signed({10'd0, vol0}); end
    if (cyc == 6'd7) begin mx <= route(sel1, i_l, i_r); my <= $signed({10'd0, vol1}); end
    if (cyc == 6'd8) o_l <= 16'(mp >>> 10);
    if (cyc == 6'd9) o_r <= 16'(mp >>> 10);
    if (cyc == 6'd10) begin
      aud_l <= run ? o_l : 16'sd0;
      aud_r <= run ? o_r : 16'sd0;
    end
  end

endmodule
`default_nettype wire
