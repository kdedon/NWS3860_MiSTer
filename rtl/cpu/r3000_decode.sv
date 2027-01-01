// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer, rtl/cpu/r3000_decode.sv, differs from 181dfb2 (MANIFEST).
// R3000A instruction decode: instruction word -> control struct.
// RI, SYSCALL and BREAK are decode-time exceptions. Coprocessor instructions
// are decoded as if usable and flagged; usability (SR.CU, KUc) is checked at
// commit so that a preceding MTC0 SR or RFE is always seen.
`default_nettype none

module r3000_decode
  import r3000_pkg::*;
#(
  parameter bit FPU = 1'b0      // MFC1/CFC1 write a GPR
) (
  input  logic [5:0]  op,
  input  logic [4:0]  rs,
  input  logic [4:0]  rt,
  input  logic [4:0]  rd,
  input  logic [5:0]  fn,
  output ctrl_t       ctrl,
  output logic        exc,
  output exc_e        exc_code
);

  logic [1:0] cz;
  assign cz = op[1:0];

  always_comb begin
    logic       wr;
    logic [4:0] dst;
    logic       ri;

    ctrl          = '0;
    exc           = 1'b0;
    ctrl.alu      = ALU_ADD;
    ctrl.res      = RES_ALU;
    ctrl.sh       = SH_SLL;
    ctrl.br       = BR_NONE;
    ctrl.ls       = LS_NONE;
    ctrl.md       = MD_NONE;
    ctrl.c0       = C0_NONE;
    exc_code = EXC_RI;
    wr  = 1'b0;
    dst = rt;
    ri  = 1'b0;

    unique case (op)
      6'h00: begin
        dst = rd;
        unique case (fn)
          6'h00: begin wr = 1'b1; ctrl.res = RES_SHIFT; ctrl.sh = SH_SLL; end
          6'h02: begin wr = 1'b1; ctrl.res = RES_SHIFT; ctrl.sh = SH_SRL; end
          6'h03: begin wr = 1'b1; ctrl.res = RES_SHIFT; ctrl.sh = SH_SRA; end
          6'h04: begin wr = 1'b1; ctrl.res = RES_SHIFT; ctrl.sh = SH_SLL; ctrl.sh_var = 1'b1; end
          6'h06: begin wr = 1'b1; ctrl.res = RES_SHIFT; ctrl.sh = SH_SRL; ctrl.sh_var = 1'b1; end
          6'h07: begin wr = 1'b1; ctrl.res = RES_SHIFT; ctrl.sh = SH_SRA; ctrl.sh_var = 1'b1; end
          6'h08: ctrl.br = BR_JR;
          6'h09: begin ctrl.br = BR_JR; wr = 1'b1; ctrl.res = RES_LINK; end
          6'h0c: begin exc = 1'b1; exc_code = EXC_SYS; end
          6'h0d: begin exc = 1'b1; exc_code = EXC_BP; end
          6'h10: begin wr = 1'b1; ctrl.res = RES_HI; end
          6'h11: ctrl.md = MD_MTHI;
          6'h12: begin wr = 1'b1; ctrl.res = RES_LO; end
          6'h13: ctrl.md = MD_MTLO;
          6'h18: ctrl.md = MD_MULT;
          6'h19: ctrl.md = MD_MULTU;
          6'h1a: ctrl.md = MD_DIV;
          6'h1b: ctrl.md = MD_DIVU;
          6'h20: begin wr = 1'b1; ctrl.alu = ALU_ADD; ctrl.ovf = 1'b1; end
          6'h21: begin wr = 1'b1; ctrl.alu = ALU_ADD; end
          6'h22: begin wr = 1'b1; ctrl.alu = ALU_SUB; ctrl.ovf = 1'b1; end
          6'h23: begin wr = 1'b1; ctrl.alu = ALU_SUB; end
          6'h24: begin wr = 1'b1; ctrl.alu = ALU_AND; end
          6'h25: begin wr = 1'b1; ctrl.alu = ALU_OR;  end
          6'h26: begin wr = 1'b1; ctrl.alu = ALU_XOR; end
          6'h27: begin wr = 1'b1; ctrl.alu = ALU_NOR; end
          6'h2a: begin wr = 1'b1; ctrl.alu = ALU_SLT; end
          6'h2b: begin wr = 1'b1; ctrl.alu = ALU_SLTU; end
          default: ri = 1'b1;
        endcase
      end
      // REGIMM ignores rt[1]
      6'h01: begin
        dst = 5'd31;
        unique case ({rt[4], rt[0]})
          2'b00: ctrl.br = BR_LTZ;
          2'b01: ctrl.br = BR_GEZ;
          2'b10: begin ctrl.br = BR_LTZ; wr = 1'b1; ctrl.res = RES_LINK; end
          2'b11: begin ctrl.br = BR_GEZ; wr = 1'b1; ctrl.res = RES_LINK; end
          default: ;
        endcase
        if (rt[3:2] != 2'b00) begin
          ri = 1'b1;
          wr = 1'b0;
        end
      end
      6'h02: ctrl.br = BR_J;
      6'h03: begin ctrl.br = BR_J; wr = 1'b1; ctrl.res = RES_LINK; dst = 5'd31; end
      6'h04: ctrl.br = BR_EQ;
      6'h05: ctrl.br = BR_NE;
      6'h06: ctrl.br = BR_LEZ;
      6'h07: ctrl.br = BR_GTZ;
      6'h08: begin wr = 1'b1; ctrl.b_imm = 1'b1; ctrl.alu = ALU_ADD; ctrl.ovf = 1'b1; end
      6'h09: begin wr = 1'b1; ctrl.b_imm = 1'b1; ctrl.alu = ALU_ADD; end
      6'h0a: begin wr = 1'b1; ctrl.b_imm = 1'b1; ctrl.alu = ALU_SLT; end
      6'h0b: begin wr = 1'b1; ctrl.b_imm = 1'b1; ctrl.alu = ALU_SLTU; end
      6'h0c: begin wr = 1'b1; ctrl.b_imm = 1'b1; ctrl.imm_zext = 1'b1; ctrl.alu = ALU_AND; end
      6'h0d: begin wr = 1'b1; ctrl.b_imm = 1'b1; ctrl.imm_zext = 1'b1; ctrl.alu = ALU_OR;  end
      6'h0e: begin wr = 1'b1; ctrl.b_imm = 1'b1; ctrl.imm_zext = 1'b1; ctrl.alu = ALU_XOR; end
      6'h0f: begin wr = 1'b1; ctrl.b_imm = 1'b1; ctrl.alu = ALU_LUI; end
      6'h10, 6'h11, 6'h12, 6'h13: begin
        ctrl.cop = 1'b1;
        ctrl.cz  = cz;
        if (cz == 2'd0) begin
          unique case (rs)
            // CFC0 reads like MFC0: the R3000 raises RI only for an undefined
            // opcode or SPECIAL function, and Ultrix's FP emulator reads EPC so
            5'h00, 5'h02: begin ctrl.c0 = C0_MFC0; wr = 1'b1; ctrl.late = 1'b1; end
            5'h04: ctrl.c0 = C0_MTC0;
            5'h08: begin
              if (rt == 5'd0)      ctrl.br = BR_CPF;
              else if (rt == 5'd1) ctrl.br = BR_CPT;
              else                 ri = 1'b1;
            end
            5'h10, 5'h11, 5'h12, 5'h13, 5'h14, 5'h15, 5'h16, 5'h17,
            5'h18, 5'h19, 5'h1a, 5'h1b, 5'h1c, 5'h1d, 5'h1e, 5'h1f: begin
              unique case (fn)
                6'h01: ctrl.c0 = C0_TLBR;
                6'h02: ctrl.c0 = C0_TLBWI;
                6'h06: ctrl.c0 = C0_TLBWR;
                6'h08: ctrl.c0 = C0_TLBP;
                6'h10: ctrl.c0 = C0_RFE;
                default: ri = 1'b1;
              endcase
            end
            default: ri = 1'b1;
          endcase
        end else if (cz == 2'd1) begin
          ctrl.cp1 = 1'b1;
          if (rs == 5'h08) begin
            if (rt[4:1] == 4'd0) ctrl.br = rt[0] ? BR_CPT : BR_CPF;
          end
          else if (FPU && (rs == 5'h00 || rs == 5'h02)) begin
            wr = 1'b1;
            ctrl.late = 1'b1;
          end
        end
      end
      6'h20: begin wr = 1'b1; ctrl.late = 1'b1; ctrl.ls = LS_LB;  end
      6'h21: begin wr = 1'b1; ctrl.late = 1'b1; ctrl.ls = LS_LH;  end
      6'h22: begin wr = 1'b1; ctrl.late = 1'b1; ctrl.ls = LS_LWL; end
      6'h23: begin wr = 1'b1; ctrl.late = 1'b1; ctrl.ls = LS_LW;  end
      6'h24: begin wr = 1'b1; ctrl.late = 1'b1; ctrl.ls = LS_LBU; end
      6'h25: begin wr = 1'b1; ctrl.late = 1'b1; ctrl.ls = LS_LHU; end
      6'h26: begin wr = 1'b1; ctrl.late = 1'b1; ctrl.ls = LS_LWR; end
      6'h28: ctrl.ls = LS_SB;
      6'h29: ctrl.ls = LS_SH;
      6'h2a: ctrl.ls = LS_SWL;
      6'h2b: ctrl.ls = LS_SW;
      6'h2e: ctrl.ls = LS_SWR;
      6'h31: begin ctrl.cop = 1'b1; ctrl.cz = 2'd1; ctrl.cp1 = 1'b1; ctrl.ls = LS_LWC1; end
      6'h39: begin ctrl.cop = 1'b1; ctrl.cz = 2'd1; ctrl.cp1 = 1'b1; ctrl.ls = LS_SWC1; end
      6'h32, 6'h33, 6'h3a, 6'h3b: begin ctrl.cop = 1'b1; ctrl.cz = op[1:0]; end
      default: ri = 1'b1;
    endcase

    if (ri) begin
      exc      = 1'b1;
      exc_code = EXC_RI;
    end
    if (exc) begin
      wr      = 1'b0;
      ctrl.br = BR_NONE;
      ctrl.ls = LS_NONE;
      ctrl.md = MD_NONE;
      ctrl.c0 = C0_NONE;
    end
    ctrl.rd    = dst;
    ctrl.rd_we = wr && (dst != 5'd0);
  end

endmodule
