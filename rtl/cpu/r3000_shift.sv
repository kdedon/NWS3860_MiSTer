// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer 181dfb2, rtl/cpu/r3000_shift.sv.
// Barrel shifter. Logical and arithmetic right shifts share one 33-bit shifter.
`default_nettype none

module r3000_shift
  import r3000_pkg::*;
(
  input  shift_op_e   op,
  input  logic [31:0] val,
  input  logic [4:0]  sa,
  output logic [31:0] y
);

  logic signed [32:0] r_in;

  assign r_in = {(op == SH_SRA) && val[31], val};
  assign y    = (op == SH_SLL) ? (val << sa) : 32'(r_in >>> sa);

endmodule
