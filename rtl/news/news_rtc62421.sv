// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// RTC62421 real-time clock: one BCD digit per register, on bits 3:0.
//   0-B  S1 S10 MI1 MI10 H1 H10 D1 D10 MO1 MO10 Y1 Y10
//   C    day of the week, 0 = Sunday
//   D    30 s adjust, interrupt flag, BUSY, HOLD
//   E    period (1/64 s, 1 s, 1 min, 1 h), ITRPT/STND, MASK
//   F    TEST, 24/12, STOP, RESET
// With HOLD set a second that passes is added when HOLD is released. BUSY
// always reads 0: the digits step in one clock. 24/12 changes only as
// RESET is released. In 12-hour mode H10 bit 2 is PM, and the hour must be
// set in 24-hour form.
//
// The battery keeps everything through a machine reset (rst_n); por_n is
// power-up. h_rtc is MiSTer's BCD time, loaded when bit 64 toggles:
// {toggle, -, weekday, year, month, day, hour, minute, second}.
`default_nettype none

module news_rtc62421 #(
  parameter int CLK_HZ = 100000000
) (
  input  logic        clk,
  input  logic        por_n,
  input  logic        rst_n,
  input  logic        sel,
  input  logic        we,
  input  logic [3:0]  addr,
  input  logic [7:0]  wd,
  output logic [7:0]  rd,
  output logic        ack,
  input  logic [64:0] h_rtc
);

  localparam int T128 = CLK_HZ / 128;
  localparam int TW   = $clog2(T128);

  // Justification: (reg-a) time digits (hour in 24-hour form), control
  // registers, prescaler, a second owed after HOLD, the host toggle.
  logic [7:0]    s, mi, h, d, mo, y;
  logic [2:0]    w;
  logic          hold, flag, h24, stop, reset, test, h_tog, owed;
  logic [3:0]    ce_r;
  logic [TW-1:0] pre;
  logic [6:0]    sub;

  function automatic logic [7:0] inc(input logic [7:0] v);
    return v[3:0] == 4'd9 ? {v[7:4] + 4'd1, 4'd0} : v + 8'd1;
  endfunction

  function automatic logic [7:0] last_day(input logic [7:0] m, input logic leap);
    unique case (m)
      8'h04, 8'h06, 8'h09, 8'h11: return 8'h30;
      8'h02:   return leap ? 8'h29 : 8'h28;
      default: return 8'h31;
    endcase
  endfunction

  logic go, wr, t128, sec, step, c_s, c_mi, c_h, c_d, c_mo, adj;
  assign go   = sel && !ack;
  assign wr   = go && we;
  assign t128 = pre == '0;
  assign sec  = t128 && sub == 7'd127;
  assign step = (sec || owed) && !hold;
  assign c_s  = s == 8'h59;
  assign c_mi = c_s && mi == 8'h59;
  assign c_h  = c_mi && h == 8'h23;
  assign c_d  = c_h && d >= last_day(mo, !y[0] && y[1] == y[4]);
  assign c_mo = c_d && mo == 8'h12;
  assign adj  = wr && addr == 4'hD && wd[3];

  always_ff @(posedge clk) begin
    if (!por_n || stop || reset || t128) pre <= TW'(T128 - 1);
    else                                 pre <= pre - 1'b1;
  end

  always_ff @(posedge clk) begin
    if (!por_n || reset || adj) sub <= 7'd0;
    else if (t128 && !stop)     sub <= sub + 7'd1;
  end

  always_ff @(posedge clk) begin
    if (!por_n || step) owed <= 1'b0;
    else if (sec)       owed <= 1'b1;
  end

  // the hour as 12-hour digits: {tens, units}
  logic       pm;
  logic [4:0] h12;
  assign pm = h >= 8'h12;
  always_comb begin
    unique case (h)
      8'h00, 8'h12: h12 = 5'h12;
      8'h20:        h12 = 5'h08;
      8'h21:        h12 = 5'h09;
      default:      h12 = pm ? 5'(h - 8'h12) : h[4:0];
    endcase
  end

  always_ff @(posedge clk) begin
    if (!por_n) begin
      h_tog <= 1'b0;
      s     <= 8'h00;
      mi    <= 8'h00;
      h     <= 8'h00;
      d     <= 8'h01;
      mo    <= 8'h01;
      y     <= 8'h91;
      w     <= 3'd2;
    end else begin
      h_tog <= h_rtc[64];
      if (h_tog != h_rtc[64]) begin
        {y, mo, d, h, mi, s} <= h_rtc[47:0];
        w <= h_rtc[50:48];
      end else if (wr && addr <= 4'hC) begin
        unique case (addr)
          4'h0: s[3:0]  <= wd[3:0];
          4'h1: s[7:4]  <= {1'b0, wd[2:0]};
          4'h2: mi[3:0] <= wd[3:0];
          4'h3: mi[7:4] <= {1'b0, wd[2:0]};
          4'h4: h[3:0]  <= wd[3:0];
          4'h5: h[7:4]  <= {2'b00, wd[1:0]};
          4'h6: d[3:0]  <= wd[3:0];
          4'h7: d[7:4]  <= {2'b00, wd[1:0]};
          4'h8: mo[3:0] <= wd[3:0];
          4'h9: mo[7:4] <= {3'b000, wd[0]};
          4'hA: y[3:0]  <= wd[3:0];
          4'hB: y[7:4]  <= wd[3:0];
          default: w    <= wd[2:0];
        endcase
      end else if (adj) begin
        s <= 8'h00;
        if (s >= 8'h30) mi <= mi == 8'h59 ? 8'h00 : inc(mi);
      end else if (step) begin
        s <= c_s ? 8'h00 : inc(s);
        if (c_s)  mi <= c_mi ? 8'h00 : inc(mi);
        if (c_mi) h  <= c_h ? 8'h00 : inc(h);
        if (c_h) begin
          d <= c_d ? 8'h01 : inc(d);
          w <= w == 3'd6 ? 3'd0 : w + 3'd1;
        end
        if (c_d)  mo <= c_mo ? 8'h01 : inc(mo);
        if (c_mo) y  <= y == 8'h99 ? 8'h00 : inc(y);
      end
    end
  end

  logic ev;
  always_comb begin
    unique case (ce_r[3:2])
      2'd0:    ev = t128 && sub[0];
      2'd1:    ev = sec;
      2'd2:    ev = sec && c_s;
      default: ev = sec && c_mi;
    endcase
  end

  always_ff @(posedge clk) begin
    if (!por_n) begin
      hold  <= 1'b0;
      flag  <= 1'b0;
      ce_r  <= 4'b0001;
      h24   <= 1'b1;
      stop  <= 1'b0;
      reset <= 1'b0;
      test  <= 1'b0;
    end else begin
      if (ev && !ce_r[0])                    flag <= 1'b1;
      else if (wr && addr == 4'hD && !wd[2]) flag <= 1'b0;
      else if (!ce_r[1] && t128 && !sub[0])  flag <= 1'b0;   // pulse mode: 1/128 s
      if (wr && addr == 4'hD) hold <= wd[0];
      if (wr && addr == 4'hE) ce_r <= wd[3:0];
      if (wr && addr == 4'hF) begin
        {test, stop, reset} <= {wd[3], wd[1:0]};
        if (reset && !wd[0]) h24 <= wd[2];
      end
    end
  end

  always_ff @(posedge clk) begin
    if (!rst_n) ack <= 1'b0;
    else        ack <= go;
  end

  logic [3:0] q;
  assign rd = {4'd0, q};
  always_ff @(posedge clk) if (go) begin
    unique case (addr)
      4'h0: q <= s[3:0];
      4'h1: q <= s[7:4];
      4'h2: q <= mi[3:0];
      4'h3: q <= mi[7:4];
      4'h4: q <= h24 ? h[3:0] : h12[3:0];
      4'h5: q <= h24 ? h[7:4] : {1'b0, pm, 1'b0, h12[4]};
      4'h6: q <= d[3:0];
      4'h7: q <= d[7:4];
      4'h8: q <= mo[3:0];
      4'h9: q <= mo[7:4];
      4'hA: q <= y[3:0];
      4'hB: q <= y[7:4];
      4'hC: q <= {1'b0, w};
      4'hD: q <= {1'b0, flag, 1'b0, hold};
      4'hE: q <= ce_r;
      default: q <= {test, h24, stop, reset};
    endcase
  end

  logic unused;
  assign unused = ^{h_rtc[63:51], wd[7:4], y[7:5], y[3:2]};

endmodule
`default_nettype wire
