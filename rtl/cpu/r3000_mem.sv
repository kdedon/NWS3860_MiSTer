// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer 181dfb2, rtl/cpu/r3000_mem.sv.
// Load/store lane logic: store lanes, byte enables, load alignment.
// Little-endian: byte lane i holds the byte at word address + i. Big-endian:
// lane 3 - i; every lane calculation below then takes address[1:0] ^ 3
// (BE LWL at offset a is LE LWL at 3 - a, and so on). The byte enables mark
// the bytes an access touches, for loads as for stores.
`default_nettype none

module r3000_mem
  import r3000_pkg::*;
#(
  parameter bit BIG_ENDIAN = 1'b0
) (
  input  ls_e         ls,
  input  logic [1:0]  ea,         // address[1:0]
  output logic [3:0]  be,
  // store side
  input  logic [31:0] st_val,     // rt
  output logic [31:0] st_data,
  // load side
  input  logic [31:0] ld_word,
  input  logic [31:0] ld_rt,      // old rt for LWL/LWR merge
  output logic [31:0] ld_val
);

  logic [1:0] a;                   // little-endian lane of the addressed byte
  logic [4:0] sh_l, sh_r;          // LWL/SWL and LWR/SWR shift counts
  assign a    = ea ^ {2{BIG_ENDIAN}};
  assign sh_l = {~a, 3'b000};
  assign sh_r = {a, 3'b000};

  always_comb begin
    unique case (ls)
      LS_SB, LS_LB, LS_LBU:  be = 4'b0001 << a;
      LS_SH, LS_LH, LS_LHU:  be = 4'b0011 << {a[1], 1'b0};
      LS_SWL, LS_LWL:        be = 4'b1111 >> ~a;
      LS_SWR, LS_LWR:        be = 4'b1111 << a;
      default:               be = 4'b1111;
    endcase
  end

  always_comb begin
    unique case (ls)
      LS_SB, LS_SWR: st_data = st_val << sh_r;
      LS_SH:         st_data = st_val << {a[1], 4'b0000};
      LS_SWL:        st_data = st_val >> sh_l;
      default:       st_data = st_val;
    endcase
  end

  logic [7:0]  w_b;
  logic [15:0] w_h;

  always_comb begin
    unique case (a)
      2'd0:    w_b = ld_word[7:0];
      2'd1:    w_b = ld_word[15:8];
      2'd2:    w_b = ld_word[23:16];
      default: w_b = ld_word[31:24];
    endcase
  end
  assign w_h = a[1] ? ld_word[31:16] : ld_word[15:0];

  always_comb begin
    unique case (ls)
      LS_LB:   ld_val = {{24{w_b[7]}}, w_b};
      LS_LBU:  ld_val = {24'd0, w_b};
      LS_LH:   ld_val = {{16{w_h[15]}}, w_h};
      LS_LHU:  ld_val = {16'd0, w_h};
      LS_LWL:  ld_val = (ld_rt & ~(32'hFFFF_FFFF << sh_l)) | (ld_word << sh_l);
      LS_LWR:  ld_val = (ld_rt & ~(32'hFFFF_FFFF >> sh_r)) | (ld_word >> sh_r);
      default: ld_val = ld_word;
    endcase
  end

endmodule
