// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer 181dfb2, rtl/cpu/r3000_alu.sv.
// Integer ALU and branch condition.
`default_nettype none

module r3000_alu
  import r3000_pkg::*;
(
  input  alu_op_e     op,
  input  logic [31:0] a,
  input  logic [31:0] b,
  output logic [31:0] y,
  output logic        ovf,
  // branch condition on the register operands
  input  br_e         br,
  input  logic [31:0] ra,
  input  logic [31:0] rb,
  input  logic        cpcond,
  output logic        taken
);

  logic [31:0] sum;
  logic [32:0] dif;

  assign sum = a + b;
  assign dif = {1'b0, a} - {1'b0, b};

  always_comb begin
    y   = sum;
    ovf = 1'b0;
    unique case (op)
      ALU_ADD:  begin y = sum; ovf = (a[31] == b[31]) && (sum[31] != a[31]); end
      ALU_SUB:  begin y = dif[31:0]; ovf = (a[31] != b[31]) && (dif[31] != a[31]); end
      ALU_AND:  y = a & b;
      ALU_OR:   y = a | b;
      ALU_XOR:  y = a ^ b;
      ALU_NOR:  y = ~(a | b);
      // signed compare: borrow corrected by the operand signs
      ALU_SLT:  y = {31'd0, (a[31] != b[31]) ? a[31] : dif[31]};
      ALU_SLTU: y = {31'd0, dif[32]};
      ALU_LUI:  y = {b[15:0], 16'd0};
      default:  ;
    endcase
  end

  logic eq, ltz, lez;
  assign eq  = (ra == rb);
  assign ltz = ra[31];
  assign lez = ra[31] || (ra == 32'd0);

  always_comb begin
    unique case (br)
      BR_EQ:   taken = eq;
      BR_NE:   taken = !eq;
      BR_LEZ:  taken = lez;
      BR_GTZ:  taken = !lez;
      BR_LTZ:  taken = ltz;
      BR_GEZ:  taken = !ltz;
      BR_J,
      BR_JR:   taken = 1'b1;
      BR_CPT:  taken = cpcond;
      BR_CPF:  taken = !cpcond;
      default: taken = 1'b0;
    endcase
  end

endmodule
