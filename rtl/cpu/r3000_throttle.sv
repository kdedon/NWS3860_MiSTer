// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer 181dfb2, rtl/cpu/r3000_throttle.sv.
// Machine clock enable: ce is high on num of every den clocks, spread evenly
// (fractional accumulator), and never on two clocks in a row, so that every
// path between registers stepped by it has two clocks. num <= den / 2; at
// 100 MHz: 1/8 = 12.5 MHz, 1/6 = 16.67, 1/5 = 20, 1/4 = 25, 1/3 = 33.3,
// 2/5 = 40, 1/2 = 50.
//
// With num <= den / 2 the accumulator cannot step on two clocks in a row:
// after a step it holds less than num, and less than 2 num <= den after the
// next add. The !ce term enforces it for any num and den. No reset: ce runs
// from power-up, so that registers reset with ce see the reset. ce_next is
// ce one clock early, for registers that must hold before a ce clock.
`default_nettype none

module r3000_throttle (
  input  logic       clk,
  input  logic [7:0] num,
  input  logic [7:0] den,
  output logic       ce,
  output logic       ce_next      // ce is high on the next clock
);

  // Justification: (reg-a) acc is the fraction carried between clocks; ce
  // is registered for its fan-out into every machine register.
  logic [7:0] acc;
  logic [8:0] sum;
  logic       step, over;

  assign over = acc >= den;        // left from a larger den
  assign sum  = {1'b0, acc} + {1'b0, num};
  assign step = sum >= {1'b0, den};

  always_ff @(posedge clk) begin
    if (over)      acc <= 8'd0;
    else if (step) acc <= 8'(sum - {1'b0, den});
    else           acc <= sum[7:0];
  end

  assign ce_next = step && !over && !ce;

  always_ff @(posedge clk) ce <= ce_next;

  logic ce_q;
  initial ce_q = 1'b0;             // no check against the power-up ce
  always_ff @(posedge clk) begin
    ce_q <= ce;
    if (ce && ce_q) $error("r3000_throttle: ce on two clocks in a row");
  end

endmodule
`default_nettype wire
