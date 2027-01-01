// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: DECStation_MiSTer 181dfb2, rtl/cpu/ce_ram.sv.
// Simple dual-port block RAM whose ports load only with en, registered read.
// Address, data and write enable may move between enables: the enable gates
// the RAM's input registers, not just the access.
//
// q holds until the next enabled clock. Read and write of the same address
// in one cycle give an undefined q; in simulation +ce_ram_garbage makes it
// random. Contents are 0 at power-up, and keep through reset.
`default_nettype none

module ce_ram #(
  parameter int AW = 3,
  parameter int W  = 8
) (
  input  logic          clk,
  input  logic          en,
  input  logic          we,
  input  logic [AW-1:0] waddr,
  input  logic [W-1:0]  wdata,
  input  logic [AW-1:0] raddr,
  output logic [W-1:0]  q
);

`ifdef VERILATOR
  (* ramstyle = "M10K, no_rw_check" *) logic [W-1:0] mem [2**AW] /*verilator public_flat_rw*/;
  logic garbage;
  initial garbage = $test$plusargs("ce_ram_garbage") != 0;

  always_ff @(posedge clk) if (en) begin
    if (we) mem[waddr] <= wdata;
    q <= (garbage && we && waddr == raddr) ? W'({(W + 31) / 32{$urandom}}) : mem[raddr];
  end
`else
  altsyncram #(
    .intended_device_family             ("Cyclone V"),
    .lpm_type                           ("altsyncram"),
    .operation_mode                     ("DUAL_PORT"),
    .ram_block_type                     ("M10K"),
    .width_a                            (W),
    .widthad_a                          (AW),
    .numwords_a                         (2**AW),
    .width_b                            (W),
    .widthad_b                          (AW),
    .numwords_b                         (2**AW),
    .width_byteena_a                    (1),
    .address_reg_b                      ("CLOCK0"),
    .outdata_reg_b                      ("UNREGISTERED"),
    .clock_enable_input_a               ("NORMAL"),
    .clock_enable_input_b               ("NORMAL"),
    .clock_enable_output_b              ("BYPASS"),
    .read_during_write_mode_mixed_ports ("DONT_CARE"),
    .power_up_uninitialized             ("FALSE")
  ) mem (
    .clock0    (clk),
    .clocken0  (en),
    .wren_a    (we),
    .address_a (waddr),
    .data_a    (wdata),
    .address_b (raddr),
    .q_b       (q)
  );
`endif

endmodule
`default_nettype wire
