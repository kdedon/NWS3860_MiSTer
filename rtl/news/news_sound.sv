// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// Audio interface of the main board (equal to the NWA-033 kit): a 32 KB
// FIFO, straight PCM and CD-ROM XA ADPCM playback, two volumes, and the
// keyboard's bell. Recording gives silence at the chosen rate.
//
//   +0 R 03, W reset                +1 R whole KB in the FIFO, W set-up
//   +2 R status, W int enables      +3 R interrupt cause, W clear
//   +4 W {-, -, DMA, stop, -, -, start, audio on}
//   +5 FIFO, popped by any read     +6, +7 W volume: level, {-32 dB, 0 dB, on, which}
// Set-up takes four bytes after a reset:
//   0 {PCM, playback, stereo, 16 bits, rate}   1 threshold in KB
//   2 ADPCM coding                             3 ADPCM layout
//
// An ADPCM sound group stays in the FIFO while it is decoded, and leaves it
// after its last sample:
//
//   FIFO  | 16 parameters | 28 rows of 4 bytes | next group ...
//         rptr + 4 + unit   rptr + 16 + 4 * row + unit (or unit / 2)
//
// A frame that the data cuts short is padded with zeros; a group cut short
// is dropped after 256 samples without new data.
`default_nettype none

module news_sound #(
  parameter int CLK_HZ = 100000000
) (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        sel,
  input  logic        we,
  input  logic [2:0]  addr,
  input  logic [7:0]  wd,
  output logic [7:0]  rd,
  output logic        ack,
  output logic        irq,

  input  logic        beep,         // pulse
  input  logic        beep_high,    // the higher pitch

  output logic signed [15:0] aud_l,
  output logic signed [15:0] aud_r
);

  localparam int RATE_MOD = CLK_HZ / 50;        // accumulator steps are rate / 50
  localparam int RW       = $clog2(RATE_MOD);
  localparam int BEEP_DIV = CLK_HZ / 4000;      // half a period at 2 kHz
  localparam int BW       = $clog2(BEEP_DIV);

  typedef enum logic [3:0] {
    S_WAIT, S_PCM, S_REC, S_BYTE, S_PAR, S_DAT, S_SHR, S_PRED, S_EMPH, S_GAIN
  } state_e;
  typedef enum logic [1:0] { F_HEAD, F_SUB, F_DATA, F_TAIL } field_e;

  // ------------------------------------------------------------ registers
  // Justification: (reg-a) set-up bytes and their count, enables, run and
  // audio on, the held decoder stop, the volumes.
  logic [7:0] mode, info, layout;
  logic [4:0] thr, ien, cause;
  logic [2:0] seq;
  logic       run, aon, stopped, bad;
  logic [1:0] vol_sel;
  logic [5:0] vol_lvl [2];
  logic [2:0] vol_mode [2];       // {-32 dB, 0 dB, on}
  logic       go, wr, clr, h_rd, h_done;
  logic       da, pcm, full, empty;
  logic [15:0] count;             // bytes, 0 to 32768
  logic [4:0] kb;
  logic       starved, s_bad;

  assign h_rd  = sel && !ack && !we && addr == 3'd5;
  assign go    = sel && !ack && !(h_rd && !empty);
  assign wr    = go && we;
  assign clr   = wr && addr == 3'd0;
  assign da    = mode[6];
  assign pcm   = mode[7];
  assign full  = count[15];
  assign empty = count == 16'd0;
  assign kb    = full ? 5'd31 : count[14:10];

  always_ff @(posedge clk) begin
    if (!rst_n || clr) begin
      seq  <= 3'd0;
      mode <= 8'd0;
      ien  <= 5'd0;
      run  <= 1'b0;
      aon  <= 1'b0;
    end else if (wr) begin
      if (addr == 3'd1 && !seq[2]) begin
        seq <= seq + 3'd1;
        if (seq[1:0] == 2'd0) mode <= wd;
      end
      if (addr == 3'd2) ien <= wd[4:0];
      if (addr == 3'd4) begin
        aon <= wd[0];
        if (wd[4])      run <= 1'b0;
        else if (wd[1]) run <= 1'b1;
      end
    end
  end

  always_ff @(posedge clk) if (wr && addr == 3'd1) begin
    if (seq == 3'd1) thr    <= wd[4:0];
    if (seq == 3'd2) info   <= wd;
    if (seq == 3'd3) layout <= wd;
  end

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      for (int i = 0; i < 2; i++) begin
        vol_lvl[i]  <= 6'd63;
        vol_mode[i] <= 3'b001;
      end
    end else if (wr) begin
      if (addr == 3'd7 && !wd[1])      vol_mode[wd[0]]     <= wd[4:2];
      if (addr == 3'd6 && !vol_sel[1]) vol_lvl[vol_sel[0]] <= wd[5:0];
    end
  end
  always_ff @(posedge clk) if (wr && addr == 3'd7) vol_sel <= wd[1:0];

  // Levels, but for the decoder's stop: one that comes up while its enable
  // is off is still there when the enable returns.
  always_comb begin
    cause[4] = !da && kb > thr;
    cause[3] = da && kb < thr;
    cause[2] = stopped;
    cause[1] = da && empty && (!run || starved);
    cause[0] = !da && full;
    cause    = cause & ien;
  end

  always_ff @(posedge clk) begin
    irq <= rst_n && cause != 5'd0;
    if (!rst_n || clr) begin
      stopped <= 1'b0;
      bad     <= 1'b0;
    end else begin
      if (s_bad)                    stopped <= 1'b1;
      else if (wr && addr == 3'd3)  stopped <= 1'b0;
      if (s_bad)      bad <= 1'b1;
      else if (!run)  bad <= 1'b0;
    end
  end

  always_ff @(posedge clk) ack <= rst_n && (go || h_done);

  logic [7:0] q;
  logic       busy;
  assign busy = run && !bad && !pcm;
  always_ff @(posedge clk) begin
    if (h_done) rd <= q;
    else if (go) begin
      unique case (addr)
        3'd0:    rd <= 8'h03;
        3'd1:    rd <= {3'd0, kb};
        3'd2:    rd <= {da ? !full : !empty, da ? !empty : !full, busy, da && !pcm && !busy, 4'd0};
        3'd3:    rd <= {cause != 5'd0, 2'd0, cause};
        default: rd <= 8'd0;
      endcase
    end
  end

  // ------------------------------------------------------------ FIFO
  // Justification: (reg-a) pointers and fill; (reg-b) the write port, one
  // clock behind the fill, which the two clocks of a read cover.
  (* ramstyle = "M10K, no_rw_check" *) logic [7:0] fifo [32768];
  logic [14:0] rptr, wptr, w_addr, r_addr;
  logic [7:0]  w_data;
  logic        w_en, push, h_push, c_push;
  logic        pop1, pop128, drop;
  logic        c_req, c_done, own_h;
  logic [6:0]  c_off;
  logic [1:0]  rst;

  assign h_push = wr && addr == 3'd5 && !full;
  assign push   = h_push || c_push;

  always_ff @(posedge clk) begin
    if (!rst_n || clr || drop) begin
      rptr  <= 15'd0;
      wptr  <= 15'd0;
      count <= 16'd0;
    end else begin
      if (push)      wptr <= wptr + 15'd1;
      if (pop128)    rptr <= rptr + 15'd128;
      else if (pop1) rptr <= rptr + 15'd1;
      count <= count + {15'd0, push} - (pop128 ? 16'd128 : {15'd0, pop1});
    end
  end

  always_ff @(posedge clk) begin
    w_en   <= push;
    w_addr <= wptr;
    w_data <= h_push ? wd : 8'd0;
    if (w_en) fifo[w_addr] <= w_data;
    q <= fifo[r_addr];
  end

  // one reader for the processor and the converter: address, RAM, data
  always_ff @(posedge clk) begin
    if (!rst_n || clr) rst <= 2'd0;
    else begin
      unique case (rst)
        2'd0:    if ((h_rd || c_req) && !empty) rst <= 2'd1;
        2'd1:    rst <= 2'd2;
        default: rst <= 2'd0;
      endcase
    end
    if (rst == 2'd0) begin
      own_h  <= h_rd;
      r_addr <= rptr + (h_rd ? 15'd0 : {8'd0, c_off});
    end
  end
  assign h_done = rst == 2'd2 && own_h && h_rd;
  assign c_done = rst == 2'd2 && !own_h;

  // ------------------------------------------------------------ sample rate
  // Justification: (reg-a) the fraction of a sample carried on.
  logic [RW-1:0] acc, step;
  logic [6:0]    code;
  logic          tick;
  always_comb begin
    step = RW'(160);                                  // 8 kHz
    if (pcm) begin
      unique case (mode[3:1])
        3'd7:    step = RW'(756);
        3'd6:    step = RW'(378);
        3'd5:    step = RW'(189);
        default: ;
      endcase
    end else begin
      unique case (code[3:2])
        2'd0:    step = RW'(756);
        2'd1:    step = RW'(378);
        default: step = RW'(189);
      endcase
    end
  end
  always_ff @(posedge clk) begin
    tick <= rst_n && acc >= RW'(RATE_MOD) - step;
    if (!rst_n)                            acc <= '0;
    else if (acc >= RW'(RATE_MOD) - step)  acc <= acc - (RW'(RATE_MOD) - step);
    else                                   acc <= acc + step;
  end

  // ------------------------------------------------------------ converter
  // Justification: (reg-a) place in the stream (field, byte, group, row,
  // unit), decoder and de-emphasis history; (reg-d) the sample being made.
  state_e st;
  field_e fld;
  logic   pend, ch, have, stereo, eight;
  logic [4:0] n, n_last, row, grp;
  logic [2:0] unit;
  logic [7:0] age;
  logic [2:0] ph;
  logic [3:0] rng;
  logic [1:0] filt;
  logic signed [15:0] x, h1 [2], h2 [2], lp [2], smp [2];
  logic signed [16:0] ma;
  logic signed [15:0] mb;
  (* multstyle = "dsp" *) logic signed [32:0] mp;     // 1 DSP block
  logic signed [23:0] sum;
  logic signed [18:0] y;
  logic signed [15:0] y_sat, gl, g_now, mix [2];
  logic signed [15:0] out_l, out_r;
  logic signed [7:0]  k1, k2;
  logic signed [15:0] eg, eh, e_sum;
  logic [16:0] gain [2];
  logic masked, row_end, grp_end, starve;

  assign stereo = pcm ? mode[5] : code[0];
  assign eight  = pcm ? !mode[4] : code[4];
  assign have   = pcm || fld != F_DATA ? !empty : count >= 16'd128;

  always_comb begin
    unique case (fld)
      F_HEAD:  begin masked = layout[3]; n_last = 5'd3;  end
      F_SUB:   begin masked = layout[2]; n_last = 5'd7;  end
      F_TAIL:  begin masked = layout[0]; n_last = 5'd23; end
      default: begin masked = 1'b0;      n_last = 5'd0;  end
    endcase
    if (pcm) n_last = {3'd0, stereo && !eight, stereo || !eight};
  end

  // units go in pairs in stereo
  assign row_end = row == 5'd27;
  assign grp_end = row_end && (unit | {2'd0, stereo}) == {!eight, 2'b11};
  assign starve  = st == S_WAIT && run && da && !bad && pend && !have;

  always_comb begin
    c_req = 1'b0;
    c_off = 7'd0;
    unique case (st)
      S_PCM, S_BYTE: c_req = !empty;
      S_PAR: begin c_req = 1'b1; c_off = {4'd0, unit | {2'd0, ch}} + 7'd4; end
      S_DAT: begin
        c_req = 1'b1;
        c_off = {row + 5'd4, eight ? {unit[1], unit[0] | ch} : unit[2:1]};
      end
      default: ;
    endcase
    if (c_done) c_req = 1'b0;
  end

  assign c_push = st == S_REC && run && !full && !h_push;
  assign pop1   = h_done || (c_done && (st == S_PCM || st == S_BYTE));
  assign pop128 = run && st == S_GAIN && ph == 3'd3 && !pcm && grp_end;
  assign drop   = starve && !pcm && fld == F_DATA && !empty && age == 8'd255;
  // reserved bits of the coding byte, or its unused rate
  assign s_bad  = run && st == S_BYTE && c_done && fld == F_SUB && n == 5'd7 &&
                  (code[5] || code[1] || code[3:2] == 2'd3);

  always_ff @(posedge clk) begin
    if (!rst_n || !run || bad) begin
      st      <= S_WAIT;
      fld     <= F_HEAD;
      pend    <= 1'b0;
      starved <= 1'b0;
      n       <= 5'd0;
      grp     <= 5'd0;
      row     <= 5'd0;
      unit    <= 3'd0;
      ch      <= 1'b0;
      ph      <= 3'd0;
      code    <= info[6:0];
      out_l   <= 16'sd0;
      out_r   <= 16'sd0;
      for (int i = 0; i < 2; i++) begin
        h1[i] <= 16'sd0;
        h2[i] <= 16'sd0;
        lp[i] <= 16'sd0;
      end
    end else begin
      if (tick) pend <= 1'b1;
      ph <= ph + 3'd1;
      unique case (st)
        S_WAIT: begin
          n  <= 5'd0;
          ch <= 1'b0;
          ph <= 3'd0;
          if (!da) begin
            if (pend) begin pend <= 1'b0; st <= S_REC; end
          end else if (!pcm && fld != F_DATA && (masked || have)) begin
            if (masked) fld <= field_e'(fld + 2'd1);
            else        st  <= S_BYTE;
          end else if (pend) begin
            pend    <= 1'b0;
            starved <= !have;
            if (have) st <= pcm ? S_PCM : S_PAR;
          end
        end

        // one byte of a frame; zero when there is none
        S_PCM: if (c_done || (empty && rst == 2'd0)) begin
          n <= n + 5'd1;
          if (n == n_last) begin st <= S_GAIN; ph <= 3'd0; end
        end

        S_REC: if (!h_push) begin
          n <= n + 5'd1;
          if (n == n_last) st <= S_WAIT;
        end

        // header, subheader and tail, as fast as the data comes
        S_BYTE: if (c_done) begin
          n       <= n + 5'd1;
          starved <= 1'b0;
          if (fld == F_SUB && n == 5'd3) code <= q[6:0];
          if (n == n_last) begin
            fld <= field_e'(fld + 2'd1);
            st  <= S_WAIT;
          end
        end else if (pend && empty) begin
          pend    <= 1'b0;
          starved <= 1'b1;
        end

        S_PAR: if (c_done) st <= S_DAT;
        S_DAT: if (c_done) st <= S_SHR;
        S_SHR: if (rng == 4'd0) begin st <= S_PRED; ph <= 3'd0; end

        S_PRED: if (ph == 3'd5) begin
          h2[ch] <= h1[ch];
          h1[ch] <= y_sat;
          ph     <= 3'd0;
          st     <= S_EMPH;
        end

        S_EMPH: begin
          if (ph == 3'd2) lp[ch] <= e_sum;
          if (ph == 3'd5) begin
            ph <= 3'd0;
            ch <= 1'b1;
            st <= stereo && !ch ? S_PAR : S_GAIN;
          end
        end

        default: if (ph == 3'd3) begin                // S_GAIN
          out_l <= gl;
          out_r <= g_now;
          st    <= S_WAIT;
          if (!pcm) begin
            row <= row_end ? 5'd0 : row + 5'd1;
            if (row_end) unit <= grp_end ? 3'd0 : unit + (stereo ? 3'd2 : 3'd1);
            if (grp_end) begin
              grp <= grp == 5'd17 ? 5'd0 : grp + 5'd1;
              if (grp == 5'd17) fld <= F_TAIL;
            end
          end
        end
      endcase
    end
  end

  always_ff @(posedge clk) begin
    if (push || !run) age <= 8'd0;
    else if (starve)  age <= age + 8'd1;
  end

  // ------------------------------------------------------------ arithmetic
  // Prediction, the filters in 64ths:
  //   ph      0      1      2          3            4        5
  //   ma, mb         k1 h1  k2 h2
  //   mp                    k1 h1      k2 h2
  //   sum                              k1 h1        + k2 h2
  //   y                                                      x + sum, clamped
  // De-emphasis, 50 and 15 us, in 16384ths; off, eg is 1 and eh is 0:
  //   lp += eg * (h1 - lp)        ph 0 to 2
  //   smp = lp + eh * (h1 - lp)   ph 3 to 5
  // Volume goes through the same multiplier, left then right.
  always_comb begin
    unique case (filt)
      2'd0:    begin k1 = 8'sd0;   k2 = 8'sd0;   end
      2'd1:    begin k1 = 8'sd60;  k2 = 8'sd0;   end
      2'd2:    begin k1 = 8'sd115; k2 = -8'sd52; end
      default: begin k1 = 8'sd98;  k2 = -8'sd55; end
    endcase
    eg = 16'sd16384;
    eh = 16'sd0;
    if (code[6]) begin
      unique case (code[3:2])
        2'd0:    begin eg = 16'sd6917;  eh = 16'sd1813; end
        2'd1:    eg = 16'sd10330;
        default: begin eg = 16'sd13107; eh = 16'sd195;  end
      endcase
    end
    e_sum = lp[ch] + mp[29:14] + 16'(mp[13]);
    if (y > 19'sd32767)       y_sat = 16'sh7FFF;
    else if (y < -19'sd32768) y_sat = 16'sh8000;
    else                      y_sat = y[15:0];
    // left and right as the layout byte routes them
    mix[0] = !pcm && layout[7] ? 16'sd0 : smp[stereo && !pcm && layout[5]];
    mix[1] = !pcm && layout[6] ? 16'sd0 : smp[stereo && (pcm || !layout[4])];
    g_now  = mp[30:15];
  end

  always_ff @(posedge clk) begin
    if (st == S_PAR && c_done)           {filt, rng} <= q[5:0];
    else if (st == S_SHR && rng != 4'd0) rng <= rng - 4'd1;

    if (st == S_DAT && c_done)           x <= eight ? {q, 8'd0} : {unit[0] || ch ? q[7:4] : q[3:0], 12'd0};
    else if (st == S_SHR && rng != 4'd0) x <= x >>> 1;

    if (st == S_PCM) begin
      if (eight || !n[0]) smp[eight ? n[0] : n[1]] <= {c_done ? q : 8'd0, 8'd0};
      else                smp[n[1]][7:0] <= c_done ? q : 8'd0;
    end else if (st == S_EMPH && ph == 3'd5) smp[ch] <= e_sum;

    if (st == S_GAIN) begin
      ma <= gain[ph[0]];
      mb <= mix[ph[0]];
    end else if (st == S_EMPH) begin
      ma <= 17'(h1[ch]) - 17'(lp[ch]);
      mb <= ph[0] ? eh : eg;
    end else begin
      ma <= ph[0] ? 17'(k2) : 17'(k1);
      mb <= ph[0] ? h2[ch] : h1[ch];
    end
    mp <= ma * mb;
    if (ph == 3'd2) sum <= mp[23:0];
    if (ph == 3'd3) sum <= sum + mp[23:0];
    if (ph == 3'd4) y   <= 19'(x) + 19'((sum + (sum[23] ? 24'sd63 : 24'sd0)) >>> 6);
    if (ph == 3'd2) gl  <= g_now;
  end

  // 32768 * 10 ^ (-n / 40): n half decibels down
  function automatic logic [16:0] db(input logic [5:0] half);
    unique case (half)
      6'd0:  db = 17'd32768;  6'd1:  db = 17'd30935;  6'd2:  db = 17'd29205;  6'd3:  db = 17'd27571;
      6'd4:  db = 17'd26029;  6'd5:  db = 17'd24573;  6'd6:  db = 17'd23198;  6'd7:  db = 17'd21900;
      6'd8:  db = 17'd20675;  6'd9:  db = 17'd19519;  6'd10: db = 17'd18427;  6'd11: db = 17'd17396;
      6'd12: db = 17'd16423;  6'd13: db = 17'd15504;  6'd14: db = 17'd14637;  6'd15: db = 17'd13818;
      6'd16: db = 17'd13045;  6'd17: db = 17'd12315;  6'd18: db = 17'd11627;  6'd19: db = 17'd10976;
      6'd20: db = 17'd10362;  6'd21: db = 17'd9783;   6'd22: db = 17'd9235;   6'd23: db = 17'd8719;
      6'd24: db = 17'd8231;   6'd25: db = 17'd7771;   6'd26: db = 17'd7336;   6'd27: db = 17'd6925;
      6'd28: db = 17'd6538;   6'd29: db = 17'd6172;   6'd30: db = 17'd5827;   6'd31: db = 17'd5501;
      6'd32: db = 17'd5193;   6'd33: db = 17'd4903;   6'd34: db = 17'd4629;   6'd35: db = 17'd4370;
      6'd36: db = 17'd4125;   6'd37: db = 17'd3894;   6'd38: db = 17'd3677;   6'd39: db = 17'd3471;
      6'd40: db = 17'd3277;   6'd41: db = 17'd3093;   6'd42: db = 17'd2920;   6'd43: db = 17'd2757;
      6'd44: db = 17'd2603;   6'd45: db = 17'd2457;   6'd46: db = 17'd2320;   6'd47: db = 17'd2190;
      6'd48: db = 17'd2068;   6'd49: db = 17'd1952;   6'd50: db = 17'd1843;   6'd51: db = 17'd1740;
      6'd52: db = 17'd1642;   6'd53: db = 17'd1550;   6'd54: db = 17'd1464;   6'd55: db = 17'd1382;
      6'd56: db = 17'd1305;   6'd57: db = 17'd1232;   6'd58: db = 17'd1163;   6'd59: db = 17'd1098;
      6'd60: db = 17'd1036;   6'd61: db = 17'd978;    6'd62: db = 17'd924;    6'd63: db = 17'd872;
    endcase
  endfunction
  always_ff @(posedge clk) begin
    for (int i = 0; i < 2; i++) begin
      if (!vol_mode[i][0])     gain[i] <= 17'd0;
      else if (vol_mode[i][1]) gain[i] <= 17'd32768;
      else if (vol_mode[i][2]) gain[i] <= 17'd823;
      else                     gain[i] <= db(~vol_lvl[i]);
    end
  end

  // ------------------------------------------------------------ bell, output
  // 50 ms of 1 or 2 kHz, added to the sound.
  // Justification: (reg-a) half periods left, and the divider.
  logic [7:0]    b_left;
  logic [BW-1:0] b_div;
  logic          b_lvl;
  logic signed [16:0] s_l, s_r, b_val;
  always_ff @(posedge clk) begin
    if (!rst_n)                             b_left <= 8'd0;
    else if (beep)                          b_left <= 8'd200;
    else if (b_left != 8'd0 && b_div == '0) b_left <= b_left - 8'd1;
    if (b_left == 8'd0 || b_div == '0) b_div <= BW'(BEEP_DIV - 1);
    else                               b_div <= b_div - 1'b1;
  end

  function automatic logic signed [15:0] clamp(input logic signed [16:0] v);
    clamp = v[16] == v[15] ? v[15:0] : {v[16], {15{!v[16]}}};
  endfunction

  always_comb begin
    b_lvl = beep_high ? b_left[0] : b_left[1];
    b_val = b_left == 8'd0 ? 17'sd0 : b_lvl ? 17'sd4096 : -17'sd4096;
    s_l   = (aon ? 17'(out_l) : 17'sd0) + b_val;
    s_r   = (aon ? 17'(out_r) : 17'sd0) + b_val;
  end
  always_ff @(posedge clk) begin
    aud_l <= rst_n ? clamp(s_l) : 16'sd0;
    aud_r <= rst_n ? clamp(s_r) : 16'sd0;
  end

  logic unused;
  assign unused = ^{mp[32:31], info[7], mode[0], layout[1]};

endmodule
`default_nettype wire
