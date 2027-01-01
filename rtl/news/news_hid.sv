// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// NEWS keyboard and mouse receivers, 68030 register layout:
//   +0 R keyboard data (pops)   +5 R mouse data (pops)
//   +1 R status: 7 keyboard ready, 6 mouse ready, 5 keyboard full,
//        4 mouse full, 3 no keyboard data, 2 no mouse data,
//        1 keyboard interrupt enable, 0 mouse interrupt enable
//   +2 W keyboard int enable    +6 W mouse int enable
//   +3 W keyboard reset         +7 W mouse reset
//   +4 W buzzer length (beep pulses)
// A keyboard byte is the key number, with bit 7 set on release. A mouse
// report is {1, 0, 0, dy<0, dx<0, middle, right, left}, dx[6:0], dy[6:0]
// with y down; motion that finds no room is added to the next report.
//
// ps2_key and ps2_mouse are MiSTer's words: the top bit toggles on news.
`default_nettype none

module news_hid (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        sel,
  input  logic        we,
  input  logic [2:0]  addr,
  input  logic [7:0]  wd,
  output logic [7:0]  rd,
  output logic        ack,
  output logic        kb_irq,
  output logic        ms_irq,
  output logic        beep,
  output logic [7:0]  beep_len,
  input  logic [10:0] ps2_key,
  input  logic [24:0] ps2_mouse
);

  logic go, wr, rd_kb, rd_ms, rst_kb, rst_ms;
  assign go     = sel && !ack;
  assign wr     = go && we;
  assign rd_kb  = go && !we && addr == 3'd0;
  assign rd_ms  = go && !we && addr == 3'd5;
  assign rst_kb = wr && addr == 3'd3;
  assign rst_ms = wr && addr == 3'd7;

  // key number from a set 2 scan code; 0 = no such key
  // BEGIN made by scripts/gen_kbd_map.py
  function automatic logic [6:0] key_no(input logic ext, input logic [7:0] c);
    unique case ({ext, c})
      9'h001: return 7'd9;
      9'h003: return 7'd5;
      9'h004: return 7'd3;
      9'h005: return 7'd1;
      9'h006: return 7'd2;
      9'h009: return 7'd10;
      9'h00A: return 7'd8;
      9'h00B: return 7'd6;
      9'h00C: return 7'd4;
      9'h00D: return 7'd26;
      9'h00E: return 7'd52;
      9'h011: return 7'd67;
      9'h012: return 7'd54;
      9'h013: return 7'd73;
      9'h014: return 7'd40;
      9'h015: return 7'd27;
      9'h016: return 7'd12;
      9'h01A: return 7'd55;
      9'h01B: return 7'd42;
      9'h01C: return 7'd41;
      9'h01D: return 7'd28;
      9'h01E: return 7'd13;
      9'h021: return 7'd57;
      9'h022: return 7'd56;
      9'h023: return 7'd43;
      9'h024: return 7'd29;
      9'h025: return 7'd15;
      9'h026: return 7'd14;
      9'h029: return 7'd70;
      9'h02A: return 7'd58;
      9'h02B: return 7'd44;
      9'h02C: return 7'd31;
      9'h02D: return 7'd30;
      9'h02E: return 7'd16;
      9'h031: return 7'd60;
      9'h032: return 7'd59;
      9'h033: return 7'd46;
      9'h034: return 7'd45;
      9'h035: return 7'd32;
      9'h036: return 7'd17;
      9'h03A: return 7'd61;
      9'h03B: return 7'd47;
      9'h03C: return 7'd33;
      9'h03D: return 7'd18;
      9'h03E: return 7'd19;
      9'h041: return 7'd62;
      9'h042: return 7'd48;
      9'h043: return 7'd34;
      9'h044: return 7'd35;
      9'h045: return 7'd21;
      9'h046: return 7'd20;
      9'h049: return 7'd63;
      9'h04A: return 7'd64;
      9'h04B: return 7'd49;
      9'h04C: return 7'd50;
      9'h04D: return 7'd36;
      9'h04E: return 7'd22;
      9'h051: return 7'd65;
      9'h052: return 7'd51;
      9'h054: return 7'd37;
      9'h055: return 7'd23;
      9'h058: return 7'd68;
      9'h059: return 7'd66;
      9'h05A: return 7'd53;
      9'h05B: return 7'd38;
      9'h05D: return 7'd24;
      9'h064: return 7'd71;
      9'h066: return 7'd25;
      9'h067: return 7'd69;
      9'h069: return 7'd83;
      9'h06B: return 7'd79;
      9'h06C: return 7'd75;
      9'h070: return 7'd87;
      9'h071: return 7'd89;
      9'h072: return 7'd84;
      9'h073: return 7'd80;
      9'h074: return 7'd81;
      9'h075: return 7'd76;
      9'h076: return 7'd11;
      9'h079: return 7'd82;
      9'h07A: return 7'd85;
      9'h07B: return 7'd78;
      9'h07D: return 7'd77;
      9'h083: return 7'd7;
      9'h111: return 7'd67;
      9'h114: return 7'd40;
      9'h11F: return 7'd72;
      9'h127: return 7'd74;
      9'h14A: return 7'd64;
      9'h15A: return 7'd90;
      9'h16B: return 7'd91;
      9'h171: return 7'd39;
      9'h172: return 7'd92;
      9'h174: return 7'd93;
      9'h175: return 7'd88;
      9'h17C: return 7'd86;
      default: return 7'd0;
    endcase
  endfunction
  // END made by scripts/gen_kbd_map.py

  // ------------------------------------------------------------- keyboard
  // Justification: (reg-a) last toggle seen, the decoded event, the key held
  // last (drops auto-repeat), the FIFO.
  logic       k_tog, k_ev, k_dn;
  logic [6:0] k_no, k_last;
  logic [7:0] kf [8];
  logic [2:0] kf_w, kf_r;
  logic [3:0] kf_n;
  logic       k_push, k_pop;

  initial k_tog = 1'b0;
  always_ff @(posedge clk) begin
    k_tog <= ps2_key[10];
    k_ev  <= rst_n && k_tog != ps2_key[10];
    k_dn  <= ps2_key[9];
    k_no  <= key_no(ps2_key[8], ps2_key[7:0]);
  end

  assign k_push = k_ev && k_no != 7'd0 && !(k_dn && k_no == k_last) && !kf_n[3];
  assign k_pop  = rd_kb && kf_n != 4'd0;

  always_ff @(posedge clk) begin
    if (!rst_n)                             k_last <= 7'd0;
    else if (k_ev && k_dn)                  k_last <= k_no;
    else if (k_ev && k_no == k_last)        k_last <= 7'd0;
  end

  always_ff @(posedge clk) begin
    if (!rst_n || rst_kb) begin
      kf_w <= 3'd0;
      kf_r <= 3'd0;
      kf_n <= 4'd0;
    end else begin
      if (k_push) kf_w <= kf_w + 3'd1;
      if (k_pop)  kf_r <= kf_r + 3'd1;
      kf_n <= kf_n + {3'd0, k_push} - {3'd0, k_pop};
    end
  end
  always_ff @(posedge clk) if (k_push) kf[kf_w] <= {!k_dn, k_no};

  // ---------------------------------------------------------------- mouse
  // Justification: (reg-a) motion and buttons not yet reported, the report
  // being queued, the FIFO. (reg-b) in_*: a movement waits while a report
  // takes its part of the sum, so there is one adder a clock.
  //   m_ev     _/~\_________
  //   in_new   ___/~~~\_____   one clock, two if m_start comes
  //   m_start  ___/~\_______
  logic              m_tog, m_ev, in_new;
  logic signed [11:0] ax, ay, in_x, in_y;
  logic [2:0]        btn, btn_sent, in_btn;
  logic [1:0]        m_seq;
  logic [7:0]        dx, dy;
  logic [7:0]        mf [8];
  logic [2:0]        mf_w, mf_r;
  logic [3:0]        mf_n;
  logic              m_start, m_push, m_pop;
  logic [7:0]        m_byte;

  function automatic logic signed [7:0] clip(input logic signed [11:0] v);
    if (v > 12'sd127)  return 8'sd127;
    if (v < -12'sd127) return -8'sd127;
    return v[7:0];
  endfunction

  function automatic logic signed [11:0] satadd(input logic signed [11:0] a, input logic signed [11:0] b);
    logic signed [12:0] s;
    s = {a[11], a} + {b[11], b};
    if (s > 13'sd2047)  return 12'sd2047;
    if (s < -13'sd2047) return -12'sd2047;
    return s[11:0];
  endfunction

  initial m_tog = 1'b0;
  always_ff @(posedge clk) m_tog <= ps2_mouse[24];
  assign m_ev = rst_n && m_tog != ps2_mouse[24];

  assign m_start = m_seq == 2'd0 && mf_n <= 4'd5 && (ax != '0 || ay != '0 || btn != btn_sent);

  always_ff @(posedge clk) if (m_ev) begin
    in_x   <= {{4{ps2_mouse[4]}}, ps2_mouse[15:8]};
    in_y   <= -{{4{ps2_mouse[5]}}, ps2_mouse[23:16]};
    in_btn <= ps2_mouse[2:0];
  end

  always_ff @(posedge clk) begin
    if (!rst_n || rst_ms) begin
      ax       <= '0;
      ay       <= '0;
      btn      <= 3'd0;
      btn_sent <= 3'd0;
      m_seq    <= 2'd0;
      in_new   <= 1'b0;
    end else begin
      in_new <= m_ev || (in_new && m_start);
      if (m_start) begin
        ax       <= ax - 12'(clip(ax));
        ay       <= ay - 12'(clip(ay));
        btn_sent <= btn;
        m_seq    <= 2'd1;
      end else begin
        if (in_new) begin
          ax  <= satadd(ax, in_x);
          ay  <= satadd(ay, in_y);
          btn <= in_btn;
        end
        if (m_seq != 2'd0) m_seq <= m_seq + 2'd1;
      end
    end
  end

  always_ff @(posedge clk) if (m_start) begin
    dx <= clip(ax);
    dy <= clip(ay);
  end

  assign m_push = m_seq != 2'd0;
  assign m_pop  = rd_ms && mf_n != 4'd0;
  always_comb begin
    unique case (m_seq)
      2'd1:    m_byte = {3'b100, dy[7], dx[7], btn_sent};
      2'd2:    m_byte = {1'b0, dx[6:0]};
      default: m_byte = {1'b0, dy[6:0]};
    endcase
  end

  always_ff @(posedge clk) begin
    if (!rst_n || rst_ms) begin
      mf_w <= 3'd0;
      mf_r <= 3'd0;
      mf_n <= 4'd0;
    end else begin
      if (m_push) mf_w <= mf_w + 3'd1;
      if (m_pop)  mf_r <= mf_r + 3'd1;
      mf_n <= mf_n + {3'd0, m_push} - {3'd0, m_pop};
    end
  end
  always_ff @(posedge clk) if (m_push) mf[mf_w] <= m_byte;

  // ------------------------------------------------------------ registers
  // Justification: (reg-a) interrupt enables, beep length; (reg-d) the answer.
  logic kb_ien, ms_ien, k_rdy, m_rdy;
  assign k_rdy  = kf_n != 4'd0;
  assign m_rdy  = mf_n != 4'd0;
  assign kb_irq = k_rdy && kb_ien;
  assign ms_irq = m_rdy && ms_ien;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ack    <= 1'b0;
      kb_ien <= 1'b0;
      ms_ien <= 1'b0;
      beep   <= 1'b0;
    end else begin
      ack  <= go;
      beep <= wr && addr == 3'd4;
      if (wr && addr == 3'd2) kb_ien <= wd != 8'd0;
      if (wr && addr == 3'd6) ms_ien <= wd != 8'd0;
    end
  end

  always_ff @(posedge clk) begin
    if (wr && addr == 3'd4) beep_len <= wd;
    if (go) begin
      unique case (addr)
        3'd0:    rd <= k_rdy ? kf[kf_r] : 8'd0;
        3'd1:    rd <= {k_rdy, m_rdy, kf_n[3], mf_n[3], !k_rdy, !m_rdy, kb_ien, ms_ien};
        3'd5:    rd <= m_rdy ? mf[mf_r] : 8'd0;
        default: rd <= 8'd0;
      endcase
    end
  end

  logic unused;
  assign unused = ^{ps2_mouse[7:6], ps2_mouse[3]};

endmodule
`default_nettype wire
