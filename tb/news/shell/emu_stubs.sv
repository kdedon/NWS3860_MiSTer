// altera_pll for lint.
/* verilator lint_off DECLFILENAME */
/* verilator lint_off UNUSEDPARAM */
`timescale 1ps/1ps
module altera_pll #(
  parameter fractional_vco_multiplier = "", reference_clock_frequency = "", operation_mode = "",
  parameter int number_of_clocks = 1,
  parameter output_clock_frequency0 = "", phase_shift0 = "", parameter int duty_cycle0 = 50,
  parameter output_clock_frequency1 = "", phase_shift1 = "", parameter int duty_cycle1 = 50,
  parameter output_clock_frequency2 = "", phase_shift2 = "", parameter int duty_cycle2 = 50,
  parameter output_clock_frequency3 = "", phase_shift3 = "", parameter int duty_cycle3 = 50,
  parameter output_clock_frequency4 = "", phase_shift4 = "", parameter int duty_cycle4 = 50,
  parameter output_clock_frequency5 = "", phase_shift5 = "", parameter int duty_cycle5 = 50,
  parameter output_clock_frequency6 = "", phase_shift6 = "", parameter int duty_cycle6 = 50,
  parameter output_clock_frequency7 = "", phase_shift7 = "", parameter int duty_cycle7 = 50,
  parameter output_clock_frequency8 = "", phase_shift8 = "", parameter int duty_cycle8 = 50,
  parameter output_clock_frequency9 = "", phase_shift9 = "", parameter int duty_cycle9 = 50,
  parameter output_clock_frequency10 = "", phase_shift10 = "", parameter int duty_cycle10 = 50,
  parameter output_clock_frequency11 = "", phase_shift11 = "", parameter int duty_cycle11 = 50,
  parameter output_clock_frequency12 = "", phase_shift12 = "", parameter int duty_cycle12 = 50,
  parameter output_clock_frequency13 = "", phase_shift13 = "", parameter int duty_cycle13 = 50,
  parameter output_clock_frequency14 = "", phase_shift14 = "", parameter int duty_cycle14 = 50,
  parameter output_clock_frequency15 = "", phase_shift15 = "", parameter int duty_cycle15 = 50,
  parameter output_clock_frequency16 = "", phase_shift16 = "", parameter int duty_cycle16 = 50,
  parameter output_clock_frequency17 = "", phase_shift17 = "", parameter int duty_cycle17 = 50,
  parameter pll_type = "", pll_subtype = ""
) (
  input  wire rst, refclk, fbclk,
  output wire [number_of_clocks-1:0] outclk,
  output wire locked, fboutclk
);
  assign outclk = {number_of_clocks{refclk}};
  assign locked = !rst;
  assign fboutclk = fbclk;
endmodule

module pll_vid (input wire refclk, rst, output wire outclk_0, locked, input wire [63:0] reconfig_to_pll, output wire [63:0] reconfig_from_pll);
  assign {outclk_0, locked, reconfig_from_pll} = {refclk, !rst, reconfig_to_pll};
endmodule
module pll_cfg_hdmi (
  input wire mgmt_clk, mgmt_reset, mgmt_write, input wire [5:0] mgmt_address, input wire [31:0] mgmt_writedata,
  output wire mgmt_waitrequest, output wire [63:0] reconfig_to_pll, input wire [63:0] reconfig_from_pll);
  assign {mgmt_waitrequest, reconfig_to_pll} = 65'd0;
endmodule
