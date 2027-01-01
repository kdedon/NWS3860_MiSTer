// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer 181dfb2, rtl/cpu/r3000_pkg.sv.
// R3000A integer core: shared types.
`default_nettype none

package r3000_pkg;

  typedef enum logic [3:0] {
    ALU_ADD, ALU_SUB, ALU_AND, ALU_OR, ALU_XOR, ALU_NOR, ALU_SLT, ALU_SLTU, ALU_LUI
  } alu_op_e;

  typedef enum logic [2:0] {
    RES_ALU, RES_SHIFT, RES_LINK, RES_HI, RES_LO
  } res_sel_e;

  typedef enum logic [1:0] {
    SH_SLL, SH_SRL, SH_SRA
  } shift_op_e;

  typedef enum logic [3:0] {
    BR_NONE, BR_EQ, BR_NE, BR_LEZ, BR_GTZ, BR_LTZ, BR_GEZ, BR_J, BR_JR, BR_CPT, BR_CPF
  } br_e;

  typedef enum logic [3:0] {
    LS_NONE, LS_LB, LS_LBU, LS_LH, LS_LHU, LS_LW, LS_LWL, LS_LWR,
    LS_SB, LS_SH, LS_SW, LS_SWL, LS_SWR, LS_LWC1, LS_SWC1
  } ls_e;

  typedef enum logic [2:0] {
    MD_NONE, MD_MULT, MD_MULTU, MD_DIV, MD_DIVU, MD_MTHI, MD_MTLO
  } md_e;

  typedef enum logic [2:0] {
    C0_NONE, C0_MFC0, C0_MTC0, C0_RFE, C0_TLBR, C0_TLBWI, C0_TLBWR, C0_TLBP
  } c0_e;

  typedef enum logic [4:0] {
    EXC_INT  = 5'd0,  EXC_MOD  = 5'd1,  EXC_TLBL = 5'd2,  EXC_TLBS = 5'd3,
    EXC_ADEL = 5'd4,  EXC_ADES = 5'd5,  EXC_IBE  = 5'd6,  EXC_DBE  = 5'd7,
    EXC_SYS  = 5'd8,  EXC_BP   = 5'd9,  EXC_RI   = 5'd10, EXC_CPU  = 5'd11,
    EXC_OV   = 5'd12
  } exc_e;

  // Decoded instruction. Every field is consumed by the execute or memory stage.
  typedef struct packed {
    alu_op_e   alu;
    res_sel_e  res;
    logic      b_imm;     // operand B is the immediate
    logic      imm_zext;
    shift_op_e sh;
    logic      sh_var;    // shift amount from rs
    logic      ovf;       // ADD/ADDI/SUB trap on overflow
    br_e       br;
    ls_e       ls;
    md_e       md;
    c0_e       c0;
    logic      late;      // result produced in M (load, MFCz): not forwarded from M
    logic      cop;       // coprocessor instruction: CU checked at commit
    logic [1:0] cz;
    logic      cp1;       // goes to the FPU (COP1, LWC1, SWC1)
    logic      rd_we;
    logic [4:0] rd;
  } ctrl_t;

  localparam logic [31:0] VEC_RESET    = 32'hBFC0_0000;
  localparam logic [31:0] VEC_UTLB     = 32'h8000_0000;
  localparam logic [31:0] VEC_UTLB_BEV = 32'hBFC0_0100;
  localparam logic [31:0] VEC_GEN      = 32'h8000_0080;
  localparam logic [31:0] VEC_GEN_BEV  = 32'hBFC0_0180;

  function automatic logic ls_is_load(ls_e ls);
    return ls == LS_LB || ls == LS_LBU || ls == LS_LH || ls == LS_LHU || ls == LS_LW ||
           ls == LS_LWL || ls == LS_LWR || ls == LS_LWC1;
  endfunction

  function automatic logic ls_is_store(ls_e ls);
    return ls == LS_SB || ls == LS_SH || ls == LS_SW || ls == LS_SWL || ls == LS_SWR || ls == LS_SWC1;
  endfunction

  function automatic logic ls_misaligned(ls_e ls, logic [1:0] a);
    unique case (ls)
      LS_LH, LS_LHU, LS_SH: return a[0];
      LS_LW, LS_SW,
      LS_LWC1, LS_SWC1:     return a != 2'b00;
      default:              return 1'b0;
    endcase
  endfunction

endpackage
