// PLLs and their reconfiguration, for lint.
/* verilator lint_off DECLFILENAME */
/* verilator lint_off UNUSEDSIGNAL */
module pll (input wire refclk, rst, output wire outclk_0, locked);
  assign {outclk_0, locked} = {refclk, !rst};
endmodule
module pll_vid (input wire refclk, rst, output wire outclk_0, locked, input wire [63:0] reconfig_to_pll, output wire [63:0] reconfig_from_pll);
  assign {outclk_0, locked, reconfig_from_pll} = {refclk, !rst, reconfig_to_pll};
endmodule
module pll_cfg_hdmi (
  input wire mgmt_clk, mgmt_reset, mgmt_write, input wire [5:0] mgmt_address, input wire [31:0] mgmt_writedata,
  output wire mgmt_waitrequest, output wire [63:0] reconfig_to_pll, input wire [63:0] reconfig_from_pll);
  assign {mgmt_waitrequest, reconfig_to_pll} = {1'b0, 64'd0};
endmodule
